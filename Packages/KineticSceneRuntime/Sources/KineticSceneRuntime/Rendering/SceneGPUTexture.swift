import Foundation
import Metal

/// Samplers for one picture that stop at a chosen level of its smaller copies, made when first asked for.
/// A layer drawn smaller than its picture reads the copy just above the size it needs: the usual blend with the copy below
/// that size is what makes a reduced picture look soft.
final class SceneLevelSamplers {
    private let device: MTLDevice, descriptor: MTLSamplerDescriptor
    private var made = [Int:MTLSamplerState]()
    init(device: MTLDevice, descriptor: MTLSamplerDescriptor) {
        self.device = device
        self.descriptor = descriptor.copy() as! MTLSamplerDescriptor
    }
    /// - Parameter level: the smallest copy the sampler may reach, counted in halvings; half steps are kept apart.
    func sampler(upTo level: Float) -> MTLSamplerState? {
        let step = min(32,max(0,Int((level*2).rounded())))
        if let state = made[step] { return state }
        let limited = descriptor.copy() as! MTLSamplerDescriptor
        limited.lodMaxClamp = Float(step)/2
        let state = device.makeSamplerState(descriptor: limited)
        made[step] = state
        return state
    }
}

/// One set of device allocations shared by all material slots referring to this file.
struct SceneGPUTexture {
    let pictures: [MTLTexture]
    let logical: SIMD2<Float>
    let frames: [SceneTextureFile.Frame]
    let frameEnds: [Double]
    let sampler: MTLSamplerState
    let bytes: Int
    var movie: SceneMovieTexture? = nil
    /// Present when the picture carries smaller copies of itself.
    var levels: SceneLevelSamplers? = nil

    func frame(at time: Double) -> (texture: MTLTexture, corner: SIMD2<Float>, across: SIMD2<Float>, down: SIMD2<Float>) {
        if let duration = frameEnds.last, duration > 0, time.isFinite {
            let t = max(0,time).truncatingRemainder(dividingBy: duration)
            var lo = 0, hi = frameEnds.count
            while lo < hi {
                let mid = lo + (hi-lo)/2
                if t < frameEnds[mid] { hi = mid } else { lo = mid + 1 }
            }
            let frame = frames[min(lo,frames.count-1)], texture = pictures[frame.picture]
            let size = SIMD2(Float(texture.width),Float(texture.height))
            return (texture,frame.origin/size,frame.across/size,frame.down/size)
        }
        let texture = pictures[0]
        return (texture,.zero,SIMD2(min(1,logical.x/Float(texture.width)),0),SIMD2(0,min(1,logical.y/Float(texture.height))))
    }

    static func upload(_ data: Data, device: MTLDevice, limits: SceneLimits, available: Int) throws -> Self {
        var allocated = 0
        func allocate(width: Int, height: Int, depth: Int, levels: Int, format: SceneTextureFormat,
                      volume: Bool) throws -> MTLTexture {
            guard width > 0, height > 0, depth > 0, levels > 0,
                  max(width,height,depth) <= limits.maximumTextureEdge else { throw SceneRuntimeError.budgetExceeded("texture geometry") }
            guard levels <= Int(floor(log2(Double(max(width,height,depth))))) + 1 else { throw SceneRuntimeError.malformed("texture mip count") }
            let descriptor = MTLTextureDescriptor()
            descriptor.textureType = volume ? .type3D : .type2D
            descriptor.width = width
            descriptor.height = height
            descriptor.depth = depth
            descriptor.mipmapLevelCount = levels
            descriptor.pixelFormat = format.metal
            descriptor.usage = .shaderRead
            descriptor.storageMode = .shared
            // One- and two-channel pictures keep their stored channels. A shader that wants them as grey with coverage
            // converts them itself, going by the format it is told (see `SceneSample.formatCode`).
            let cost = device.heapTextureSizeAndAlign(descriptor: descriptor).size
            guard cost > 0, cost <= limits.maximumTextureBytes, cost <= available-allocated else { throw SceneRuntimeError.budgetExceeded("texture allocation") }
            guard let texture = device.makeTexture(descriptor: descriptor) else { throw SceneRuntimeError.graphics("texture allocation") }
            allocated += cost
            return texture
        }
        func copy(_ bytes: Data, format: SceneTextureFormat, texture: MTLTexture, mip: Int, depth: Int) throws {
            let w = max(1,texture.width >> mip), h = max(1,texture.height >> mip)
            let slice = format.byteCount(width: w,height: h)
            guard slice*depth == bytes.count else {
                throw SceneRuntimeError.malformed("texture mip byte count: format \(format.rawValue), level \(mip) \(w)×\(h)×\(depth), \(bytes.count) bytes")
            }
            bytes.withUnsafeBytes { source in
                texture.replace(region: MTLRegionMake3D(0,0,0,w,h,depth), mipmapLevel: mip, slice: 0,
                                withBytes: source.baseAddress!, bytesPerRow: format.rowBytes(w), bytesPerImage: slice)
            }
        }
        var pictures = [MTLTexture](), frames = [SceneTextureFile.Frame]()
        let logical: SIMD2<Float>
        let sampling = MTLSamplerDescriptor()
        func movieTexture(_ bytes: Data) throws -> Self {
            sampling.minFilter = .linear; sampling.magFilter = .linear
            sampling.sAddressMode = .clampToEdge; sampling.tAddressMode = .clampToEdge
            guard let state = device.makeSamplerState(descriptor:sampling) else { throw SceneRuntimeError.graphics("movie sampler") }
            let movie = try SceneMovieTexture(bytes,device:device,limits:limits,available:available)
            return Self(pictures:[movie.texture],logical:SIMD2(Float(movie.texture.width),Float(movie.texture.height)),
                        frames:[],frameEnds:[],sampler:state,bytes:movie.cost,movie:movie)
        }
        if data.count >= 12, data.prefix(8).suffix(4).elementsEqual("ftyp".utf8) { return try movieTexture(data) }
        if SceneTextureFile.isTextureFile(data) {
            let file = try SceneTextureFile.read(data, limits: limits)
            if file.content == .video {
                guard let level = file.pictures.first?.first else {
                    throw SceneRuntimeError.malformed("video TEX")
                }
                return try movieTexture(Data(level.bytes(budget:limits.maximumAssetBytes)))
            }
            // Some video textures do not set the video flag; their single level is still an MPEG-4 stream.
            if file.pictures.count == 1, file.pictures[0].count == 1, let level = file.pictures[0].first, !level.isCompressed,
               level.stored.count >= 12, level.stored.dropFirst(4).prefix(4).elementsEqual("ftyp".utf8) {
                return try movieTexture(Data(level.stored))
            }
            guard file.content == .picture || file.format != nil else { throw SceneRuntimeError.unsupported("TEX format \(file.formatCode)") }
            let format = file.content == .picture ? SceneTextureFormat.rgba : file.format!
            let isVolume = file.options.contains(.volume)
            logical = file.animationSize ?? SIMD2(Float(file.pictureWidth),Float(file.pictureHeight))
            guard logical.x > 0, logical.y > 0 else { throw SceneRuntimeError.malformed("texture picture size") }
            frames = file.frames
            for levels in file.pictures {
                guard let first = levels.first else { throw SceneRuntimeError.malformed("empty TEX picture") }
                let texture = try allocate(width: first.width,height: first.height,depth: file.depth,levels: levels.count,format: format,volume: isVolume)
                for (mip, level) in levels.enumerated() {
                    let depth = max(1,file.depth >> mip)
                    guard level.width == max(1,texture.width >> mip), level.height == max(1,texture.height >> mip) else {
                        throw SceneRuntimeError.malformed("texture mip dimensions")
                    }
                    var bytes = try level.bytes(budget: limits.maximumTextureBytes)
                    if file.content == .picture {
                        let decoded = try SceneTexture.decode(bytes, limits: limits)
                        guard let image = decoded.mips.first, image.width == level.width, image.height == level.height * depth else {
                            throw SceneRuntimeError.malformed("embedded texture dimensions")
                        }
                        bytes = image.bytes
                    }
                    try copy(bytes,format: format,texture: texture,mip: mip,depth: depth)
                }
                pictures.append(texture)
            }
            guard frames.allSatisfy({ pictures.indices.contains($0.picture) }) else { throw SceneRuntimeError.malformed("texture frame index") }
            sampling.sAddressMode = file.options.contains(.clamp) || isVolume ? .clampToEdge : .repeat
            sampling.minFilter = file.options.contains(.nearest) ? .nearest : .linear
            sampling.mipFilter = file.options.contains(.nearest) ? .nearest : .linear
        } else {
            let raster = try SceneTexture.decode(data, limits: limits)
            guard let base = raster.mips.first else { throw SceneRuntimeError.malformed("empty texture") }
            logical = raster.logicalSize
            let texture = try allocate(width: base.width,height: base.height,depth: 1,levels: raster.mips.count,format: raster.format,volume: false)
            for (i,mip) in raster.mips.enumerated() { try copy(mip.bytes, format: raster.format,texture: texture,mip: i,depth: 1) }
            pictures = [texture]
            sampling.sAddressMode = raster.clamp ? .clampToEdge : .repeat
            sampling.minFilter = raster.nearest ? .nearest : .linear
        }
        sampling.tAddressMode = sampling.sAddressMode
        sampling.rAddressMode = .clampToEdge
        sampling.magFilter = sampling.minFilter
        guard let sampler = device.makeSamplerState(descriptor: sampling), !pictures.isEmpty else { throw SceneRuntimeError.graphics("texture sampler") }
        var elapsed = 0.0
        let ends = frames.map { frame in
            elapsed += frame.seconds > 0 ? Double(frame.seconds) : 1/25
            return elapsed
        }
        return .init(pictures: pictures,logical: logical,frames: frames,frameEnds: ends,sampler: sampler,bytes: allocated,
                     levels: pictures[0].mipmapLevelCount > 1 ? SceneLevelSamplers(device: device,descriptor: sampling) : nil)
    }
}
