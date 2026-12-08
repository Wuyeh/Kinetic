import Foundation
import Metal
import simd

final class SceneTargetPool {
    private struct Key: Hashable { let w: Int, h: Int, format: UInt }
    private var idle = [Key:[MTLTexture]]()
    private var charges = [ObjectIdentifier:Int]()
    private let assets: SceneDeviceAssets
    init(_ assets: SceneDeviceAssets) { self.assets = assets }

    func take(_ size: SIMD2<Int>, format: MTLPixelFormat) throws -> MTLTexture {
        let key = Key(w: size.x,h: size.y,format: format.rawValue)
        if let texture = idle[key]?.popLast() { return texture }
        guard size.x > 0, size.y > 0, max(size.x,size.y) <= assets.limits.maximumTextureEdge else {
            throw SceneRuntimeError.budgetExceeded("render target dimensions")
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format,width: size.x,height: size.y,mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = [.renderTarget,.shaderRead]
        let cost = assets.device.heapTextureSizeAndAlign(descriptor: descriptor).size
        guard cost > 0, cost <= assets.limits.maximumTextureBytes else { throw SceneRuntimeError.budgetExceeded("render target bytes") }
        if cost > assets.limits.maximumResidentBytes - assets.residentBytes { trim() }
        try assets.charge(cost)
        guard let texture = assets.device.makeTexture(descriptor: descriptor) else {
            assets.release(cost)
            throw SceneRuntimeError.graphics("render target")
        }
        charges[ObjectIdentifier(texture)] = cost
        return texture
    }

    var allocatedBytes: Int { charges.values.reduce(0,+) }

    func recycle(_ texture: MTLTexture) {
        let key = Key(w: texture.width,h: texture.height,format: texture.pixelFormat.rawValue)
        idle[key,default:[]].append(texture)
    }
    func trim() {
        for list in idle.values {
            for texture in list { if let bytes = charges.removeValue(forKey: ObjectIdentifier(texture)) { assets.release(bytes) } }
        }
        idle.removeAll()
    }
    deinit { for bytes in charges.values { assets.release(bytes) } }
}

private final class SceneFrameDepths {
    var attachments = [ObjectIdentifier:MTLTexture]()
    /// Finished pictures of image layers that later layers sample by name this frame.
    var layers = [Int:MTLTexture]()
}

struct SceneFrameEncoder {
    private let depths = SceneFrameDepths()
    func finish() {
        for target in depths.attachments.values { pool.recycle(target) }
        depths.attachments.removeAll()
        for target in depths.layers.values { pool.recycle(target) }
        depths.layers.removeAll()
    }
    func layerOutput(_ id: Int) -> MTLTexture? { depths.layers[id] }
    /// Takes ownership of `texture` until the end of the frame.
    func keepLayerOutput(_ texture: MTLTexture, for id: Int) {
        if let old = depths.layers.updateValue(texture,forKey: id), old !== texture { pool.recycle(old) }
    }
    let command: MTLCommandBuffer
    let assets: SceneDeviceAssets
    let pool: SceneTargetPool
    let sampler: MTLSamplerState
    let fallback: SceneSample
    let time: Double
    let pointer: SIMD2<Float>
    let spectrum: SceneAudioSpectrum
    /// Where the pointer sits for effects that lean with it: the centre at rest, upward positive.
    var parallax = SIMD2<Float>(repeating: 0.5)
    /// Seconds since the frame before, and where the pointer was then. Effects that simulate step by them.
    var elapsed: Float = 0
    var pointerBefore: SIMD2<Float>?

    func clear(_ texture: MTLTexture, color: MTLClearColor = MTLClearColorMake(0,0,0,0)) throws {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = color
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { throw SceneRuntimeError.graphics("scene clear pass") }
        encoder.endEncoding()
    }

    func quad(_ program: SceneSurfaceProgram, target: MTLTexture, inputs: [Int:SceneSample], clear: Bool,
              matrix: simd_float4x4 = matrix_identity_float4x4, values: [String:[Float]] = [:],
              cull: String = "nocull", depthTest: Bool = false, depthWrite: Bool = false) throws {
        let primary = inputs[0] ?? fallback
        let quad = [SIMD2<Float>(-1,-1),SIMD2(1,-1),SIMD2(-1,1),SIMD2(1,1)]
        var data = [SIMD4<Float>]()
        for p in quad {
            let uv = SIMD2((p.x+1)/2,(1-p.y)/2)
            let texel = primary.corner + primary.across * uv.x + primary.down * uv.y
            let actualUV = program.vertex.bindings.contains { $0.field.name == "g_Texture0Rotation" } ? uv : texel
            for field in program.vertex.module.attributes {
                switch field.name {
                case "a_Position","a_PositionVec4": data.append(SIMD4(p.x,p.y,0,1))
                case "a_Color","a_Color4u": data.append(.one)
                case "a_Normal": data.append(SIMD4(0,0,1,0))
                default: data.append(SIMD4(actualUV.x,actualUV.y,uv.x,uv.y))
                }
            }
        }
        try encode(program,target: target,inputs: inputs,clear: clear,matrix: matrix,values: values,
                   cull: cull,depthTest: depthTest,depthWrite: depthWrite) { encoder in
            if !data.isEmpty { data.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!,length: $0.count,index: 0) } }
            encoder.drawPrimitives(type: .triangleStrip,vertexStart: 0,vertexCount: 4)
        }
    }

    func encode(_ program: SceneSurfaceProgram, target: MTLTexture, inputs: [Int:SceneSample], clear: Bool,
                matrix: simd_float4x4, values: [String:[Float]], cull: String, depthTest: Bool, depthWrite: Bool,
                geometry: (MTLRenderCommandEncoder) throws -> Void) throws {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = clear ? .clear : .load
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,0)
        var depth: MTLTexture?
        if depthTest || depthWrite {
            let key = ObjectIdentifier(target)
            let existing = depths.attachments[key]
            if let existing { depth = existing }
            else {
                depth = try pool.take(SIMD2(target.width,target.height),format:.depth32Float)
                depths.attachments[key] = depth
            }
            pass.depthAttachment.texture = depth
            pass.depthAttachment.loadAction = clear || existing == nil ? .clear : .load
            pass.depthAttachment.clearDepth = 1
            pass.depthAttachment.storeAction = .store
        }
        guard let e = command.makeRenderCommandEncoder(descriptor: pass) else { throw SceneRuntimeError.graphics("scene render pass") }
        defer { e.endEncoding() }
        if depth != nil {
            let settings = MTLDepthStencilDescriptor()
            settings.depthCompareFunction = depthTest ? .lessEqual : .always
            settings.isDepthWriteEnabled = depthWrite
            e.setDepthStencilState(assets.device.makeDepthStencilState(descriptor: settings))
        }
        e.setFrontFacing(.counterClockwise)
        e.setCullMode(cull == "nocull" ? .none : cull == "reverse" ? .front : .back)
        var uniforms: [String:[Float]] = [
            "g_Time":[Float(time.truncatingRemainder(dividingBy: 86400))],"g_PointerPosition":[pointer.x,pointer.y],
            "g_PointerPositionLast":[(pointerBefore ?? pointer).x,(pointerBefore ?? pointer).y],
            "g_ParallaxPosition":[parallax.x,parallax.y],"g_Frametime":[elapsed],
            "g_Color4":[1,1,1,1],"g_Color":[1,1,1,1],"g_Alpha":[1],"g_Brightness":[1],
            "g_ModelViewProjectionMatrix":SceneProjection.values(matrix),"g_ModelViewProjectionMatrixInverse":SceneProjection.values(simd_inverse(matrix)),
            "g_ModelMatrix":SceneProjection.values(matrix_identity_float4x4),"g_ModelMatrixInverse":SceneProjection.values(matrix_identity_float4x4),
            "g_ViewProjectionMatrix":SceneProjection.values(matrix),"g_Screen":[Float(target.width),Float(target.height),Float(target.width)/Float(target.height)]
        ]
        for stage in [program.vertex,program.fragment] {
            for (name,slot) in stage.textureSlots {
                let sample = inputs[slot] ?? fallback
                guard sample.texture !== target else { throw SceneRuntimeError.malformed("render target sampled during write") }
                uniforms["g_Texture\(slot)Resolution"] = sample.resolution
                uniforms["g_Texture\(slot)Rotation"] = [sample.across.x,sample.across.y,sample.down.x,sample.down.y]
                uniforms["g_Texture\(slot)Translation"] = [sample.corner.x,sample.corner.y]
                if sample.corner != .zero || sample.across != SIMD2(1,0) || sample.down != SIMD2(0,1) {
                    let ends = [sample.corner,sample.corner+sample.across,sample.corner+sample.down,sample.corner+sample.across+sample.down]
                    let half = SIMD2<Float>(0.5/Float(sample.texture.width),0.5/Float(sample.texture.height))
                    let lo = ends.reduce(SIMD2<Float>(repeating: 1)) { simd_min($0,$1) } + half
                    let hi = simd_max(lo,ends.reduce(.zero) { simd_max($0,$1) } - half)
                    uniforms["sceneBounds"+name] = [lo.x,lo.y,hi.x,hi.y]
                }
                uniforms["g_Texture\(slot)Texel"] = [1/Float(sample.texture.width),1/Float(sample.texture.height)]
                let sampling = stage.samplerSlots[name] ?? slot
                if stage.stage == .vertex {
                    e.setVertexTexture(sample.texture,index: slot)
                    e.setVertexSamplerState((inputs[sampling] ?? sample).sampler,index: sampling)
                } else {
                    e.setFragmentTexture(sample.texture,index: slot)
                    e.setFragmentSamplerState((inputs[sampling] ?? sample).sampler,index: sampling)
                }
            }
            for b in stage.bindings where b.field.name.hasPrefix("g_AudioSpectrum") {
                let name = b.field.name, bins = b.field.count ?? 1
                let channel = name.hasSuffix("Right") ? spectrum.right : spectrum.left
                if !channel.isEmpty { uniforms[name] = (0..<bins).map { channel[min(channel.count-1,$0*channel.count/bins)] } }
            }
        }
        uniforms.merge(values) { _,v in v }
        try program.bind(e,values: uniforms)
        try geometry(e)
    }

    /// - Parameter keepsAlpha: leave the target's alpha as it is and write colour only.
    func composite(_ source: MTLTexture, into target: MTLTexture, matrix: simd_float4x4 = matrix_identity_float4x4,
                   clear: Bool = false, blend: String = "disabled", color: [Float] = [1,1,1,1], keepsAlpha: Bool = false) throws {
        let program = try assets.program(shader: "scene/composite",combos: [:],format: target.pixelFormat,blend: blend,alpha: !keepsAlpha)
        try quad(program,target: target,inputs: [0:.init(target: source,sampler: sampler)],clear: clear,matrix: matrix,values: ["g_Color4":color])
    }
}
