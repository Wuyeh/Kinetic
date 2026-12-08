import CryptoKit
import Foundation
import Metal
import simd

/// Immutable MDL data is shared while live renderers hold it. Cache entries themselves are weak.
final class SceneMeshResource {
    private struct Key: Hashable {
        let digest: Data, device: UInt64, budgets: [Int]
    }
    private final class Entry { weak var resource: SceneMeshResource?; init(_ resource: SceneMeshResource) { self.resource = resource } }
    private static let lock = NSLock()
    private static var cache = [Key:Entry]()
    private let meshLock = NSLock()
    private let key: Key
    let model: SceneModelFile
    let indices: [MTLBuffer]
    private var buffers = [Int:[[String]:MTLBuffer]]()
    private var bytes: Int
    var residentSize: Int { meshLock.lock(); defer { meshLock.unlock() }; return bytes }
    let inverseBind: [simd_float4x4]

    static func load(_ data: Data, device: MTLDevice, limits: SceneLimits) throws -> SceneMeshResource {
        let key = Key(digest: Data(SHA256.hash(data:data)),device:device.registryID,budgets:[limits.maximumAssetBytes,limits.maximumObjects,
                      limits.maximumResidentBytes,limits.maximumPuppetVertices,limits.maximumPuppetBones,limits.maximumPuppetKeys])
        lock.lock(); let live = cache[key]?.resource; lock.unlock()
        if let live { return live }
        let fresh = try SceneMeshResource(data,device:device,limits:limits,key:key)
        lock.lock(); defer { lock.unlock() }
        if let live = cache[key]?.resource { return live }
        cache[key] = Entry(fresh)
        return fresh
    }
    private init(_ data: Data, device: MTLDevice, limits: SceneLimits, key: Key) throws {
        self.key = key
        model = try SceneModelFile.read(data,limits:limits)
        var size = data.count
        indices = try model.meshes.map { mesh in
            let length = mesh.indices.count*4
            guard length > 0, length <= limits.maximumResidentBytes-size else { throw SceneRuntimeError.budgetExceeded("mesh indices") }
            size += length
            guard let buffer = mesh.indices.withUnsafeBytes({ device.makeBuffer(bytes:$0.baseAddress!,length:length,options:.storageModeShared) })
            else { throw SceneRuntimeError.graphics("mesh index buffer") }
            return buffer
        }
        bytes = size
        var bind = [simd_float4x4]()
        for b in model.rig.bones {
            let world = b.worldBind ?? ((b.parent.map { bind[$0] } ?? matrix_identity_float4x4)*b.bind)
            guard abs(simd_determinant(world)) > 1e-10 else { throw SceneRuntimeError.malformed("mesh bind transform") }
            bind.append(world)
        }
        inverseBind = bind.map(simd_inverse)
    }
    deinit {
        Self.lock.lock(); defer { Self.lock.unlock() }
        if Self.cache[key]?.resource == nil { Self.cache.removeValue(forKey:key) }
    }

    func pose(time: Double, layers: [SceneFile.AnimationLayer], inputs: SceneFrameInputs, object: Int) throws -> [simd_float4x4] {
        let rig = model.rig
        var locals = rig.bones.map(\.bind)
        for layer in layers where inputs.read(layer.visible,key:"\(object).animation\(layer.id ?? layer.animation)",as:SceneField.flag) {
            guard let clip = rig.clips.first(where:{ $0.id == layer.animation }), layer.blend != 0 else { continue }
            let cursor = time*Double(layer.rate)*Double(clip.fps)
            guard cursor.isFinite else { throw SceneRuntimeError.malformed("model animation time") }
            let length = Double(clip.frameCount)
            let loop = (cursor.truncatingRemainder(dividingBy:length)+length).truncatingRemainder(dividingBy:length)
            let t = clip.mode.lowercased().contains("once") ? min(length,max(0,cursor)) : loop
            let frame = Int(t), fraction = Float(t-Double(frame)), weight = max(0,min(1,layer.blend))
            for (bone,track) in clip.tracks.enumerated() {
                let a = track[frame], b = track[min(track.count-1,frame+1)]
                func rotation(_ v: SIMD3<Float>) -> simd_quatf {
                    simd_quatf(angle:v.z,axis:SIMD3(0,0,1))*simd_quatf(angle:v.y,axis:SIMD3(0,1,0))*simd_quatf(angle:v.x,axis:SIMD3(1,0,0))
                }
                let pos = a.translation+(b.translation-a.translation)*fraction
                let scale = a.scale+(b.scale-a.scale)*fraction
                let rot = simd_slerp(rotation(a.euler),rotation(b.euler),fraction)
                let sampled = SceneProjection.translation(pos)*simd_float4x4(rot)*SceneProjection.scale(scale)
                let target = layer.additive ? locals[bone]*simd_inverse(rig.bones[bone].bind)*sampled : sampled
                locals[bone] = locals[bone]+(target-locals[bone])*weight
            }
        }
        var world = [simd_float4x4]()
        for (i,b) in rig.bones.enumerated() {
            world.append(try checkedSceneMatrix((b.parent.map { world[$0] } ?? matrix_identity_float4x4)*locals[i],context:"mesh pose"))
        }
        return world
    }

    func vertexBuffer(mesh index: Int, attributes: [String], skin: [simd_float4x4], device: MTLDevice, limits: SceneLimits) throws -> MTLBuffer {
        let mesh = model.meshes[index]
        let dynamic = mesh.offsets[.weights] != nil && !skin.isEmpty
        meshLock.lock(); defer { meshLock.unlock() }
        if !dynamic, let buffer = buffers[index]?[attributes] { return buffer }
        let size = attributes.count*16*mesh.vertexCount
        guard size > 0, size <= limits.maximumResidentBytes-bytes,
              let buffer = device.makeBuffer(length:size,options:.storageModeShared) else { throw SceneRuntimeError.budgetExceeded("mesh vertices") }
        let data = buffer.contents().bindMemory(to:SIMD4<Float>.self,capacity:size/16)
        try mesh.vertices.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for i in 0..<mesh.vertexCount {
                func field(_ attribute: SceneModelFile.Attribute, fallback: SIMD4<Float>) -> SIMD4<Float> {
                    guard let offset = mesh.offsets[attribute] else { return fallback }
                    var result = fallback
                    for j in 0..<attribute.channel.bytes/4 {
                        result[j] = Float(bitPattern:UInt32(littleEndian:raw.loadUnaligned(fromByteOffset:i*mesh.stride+offset+4*j,as:UInt32.self)))
                    }
                    return result
                }
                var pos = field(.position,fallback:[0,0,0,1]), normal = field(.normal,fallback:[0,0,1,0])
                var tangent = field(.tangent,fallback:[1,0,0,1])
                if dynamic, let offset = mesh.offsets[.joints] {
                    let weights = field(.weights,fallback:.zero)
                    var joint = simd_float4x4(diagonal:.zero), sum: Float = 0
                    for j in 0..<4 where weights[j] > 0 {
                        let bone = Int(UInt32(littleEndian:raw.loadUnaligned(fromByteOffset:i*mesh.stride+offset+4*j,as:UInt32.self)))
                        guard skin.indices.contains(bone) else { throw SceneRuntimeError.malformed("mesh skin index") }
                        joint = joint+skin[bone]*weights[j]; sum += weights[j]
                    }
                    if sum > 0 {
                        pos = joint*pos/sum; normal = joint*normal/sum
                        let t = joint*SIMD4(tangent.x,tangent.y,tangent.z,0)/sum
                        tangent = SIMD4(t.x,t.y,t.z,tangent.w)
                    }
                }
                for (j,name) in attributes.enumerated() {
                    let value: SIMD4<Float>
                    switch name {
                    case "a_Position","a_PositionVec4": value = pos
                    case "a_Normal": value = normal
                    case "a_Tangent4","a_Tangent": value = tangent
                    case "a_TexCoord","a_TexCoordVec4": value = field(.uv,fallback:.zero)
                    case "a_TexCoordC1": value = field(.secondUV,fallback:.zero)
                    case "a_Color","a_Color4u":
                        if let k = mesh.offsets[.color] {
                            let at = i*mesh.stride+k
                            value = SIMD4(Float(raw[at]),Float(raw[at+1]),Float(raw[at+2]),Float(raw[at+3]))/255
                        } else { value = .one }
                    default: value = .zero
                    }
                    data[i*attributes.count+j] = value
                }
            }
        }
        if !dynamic { buffers[index,default:[:]][attributes] = buffer; bytes += size }
        return buffer
    }
}
