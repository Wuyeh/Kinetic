import AVFoundation
import Foundation
import Metal
import simd

private func rasterTexture(_ mip: SceneTexture.Mip, device: MTLDevice, limits: SceneLimits, available: Int) throws -> (MTLTexture,Int) {
    try SceneTexture.validateSize(mip.width,mip.height,limits:limits)
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:mip.width,height:mip.height,mipmapped:false)
    desc.storageMode = .shared; desc.usage = .shaderRead
    let bytes = device.heapTextureSizeAndAlign(descriptor:desc).size
    guard bytes <= available, let texture = device.makeTexture(descriptor:desc) else { throw SceneRuntimeError.budgetExceeded("media texture") }
    mip.bytes.withUnsafeBytes { texture.replace(region:MTLRegionMake2D(0,0,mip.width,mip.height),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:mip.width*4) }
    return (texture,bytes)
}

final class SceneTextLayer {
    let text: SceneFile.Text
    let assets: SceneDeviceAssets
    private var fontData: Data?
    private var font: String
    private var content: String?, pointSize: Float = 0, cached: MTLTexture?, bytes = 0
    init(_ text: SceneFile.Text, assets: SceneDeviceAssets) throws {
        self.text = text; self.assets = assets
        font = text.font.isEmpty ? "Helvetica" : text.font
        if font.lowercased().hasPrefix("systemfont_") { font = String(font.dropFirst("systemfont_".count)) }
        else if font.contains("/") { fontData = try assets.resolver.read(font,maximumBytes:assets.limits.maximumAssetBytes) }
    }
    deinit { assets.release(bytes) }
    func draw(object: SceneFile.Object, world: simd_float4x4, projection: SceneProjection, canvas: MTLTexture,
              inputs: SceneFrameInputs, frame: SceneFrameEncoder) throws {
        var label = inputs.read(text.text,key:"\(object.id).text",as:SceneField.text)
        let size = inputs.read(text.pointSize,key:"\(object.id).pointsize",as:SceneField.number)
        guard label.utf8.count <= min(65536,assets.limits.maximumJSONBytes) else { throw SceneRuntimeError.budgetExceeded("text content") }
        if text.limitRows, text.maximumRows > 0 {
            let lines = label.components(separatedBy:.newlines)
            if lines.count > text.maximumRows { label = lines.prefix(text.maximumRows).joined(separator:"\n")+(text.ellipsis ? "…" : "") }
        }
        guard (1...512).contains(size) else { throw SceneRuntimeError.budgetExceeded("text point size") }
        // Scene text is set at print resolution: a point is 1/72 inch and the scene has 300 pixels to the inch.
        let em = size*300/72
        let area = text.surface.size ?? .zero
        guard max(area.x,area.y) <= Float(assets.limits.maximumTextureEdge) else { throw SceneRuntimeError.budgetExceeded("text layer size") }
        if label != content || size != pointSize {
            let extent: SIMD2<Float>? = text.limitWidth && text.maximumWidth > 0 ? SIMD2(min(text.maximumWidth,Float(assets.limits.maximumTextureEdge)),max(em*1.5,area.y)) : nil
            let raster = try SceneTexture.text(label,font:font,pointSize:em,size:extent,limits:assets.limits,fontData:fontData,alignment:text.horizontalAlign)
            let (texture,cost) = try rasterTexture(raster.mips[0],device:assets.device,limits:assets.limits,available:assets.limits.maximumResidentBytes-assets.residentBytes)
            try assets.charge(cost); assets.release(bytes)
            cached = texture; bytes = cost; content = label; pointSize = size
        }
        guard let cached else { return }
        let extent = SIMD2(Float(cached.width),Float(cached.height))
        let field = simd_max(extent,area)
        let base = projection.viewProjection * SceneProjection.translation(SIMD3(-projection.shift*object.parallaxDepth,0)) * world
        if text.opaqueBackground {
            let program = try assets.program(shader:"solidcolor",combos:[:],format:canvas.pixelFormat,blend:"normal")
            let c = text.backgroundColor
            try frame.quad(program,target:canvas,inputs:[:],clear:false,matrix:base*SceneProjection.scale(SIMD3(field/2,1)),values:["g_Color":[c.x,c.y,c.z,1]])
        }
        // Inside an authored box the text sits against the side it is aligned to. Without one, that side of the text
        // sits on the layer's origin, so children placed relative to the origin stay beside it.
        let slack = text.surface.size == nil ? -extent/2 : simd_max(.zero,(field-extent)/2-SIMD2(repeating:text.padding))
        let offset = SIMD2(text.horizontalAlign == "left" ? -slack.x : text.horizontalAlign == "right" ? slack.x : 0,
                           text.verticalAlign == "bottom" ? -slack.y : text.verticalAlign == "top" ? slack.y : 0)
        let c = inputs.read(text.surface.color,key:"\(object.id).color",as:SceneField.vector3)
        let alpha = inputs.read(text.surface.alpha,key:"\(object.id).alpha",as:SceneField.number)
        try frame.composite(cached,into:canvas,matrix:base*SceneProjection.translation(SIMD3(offset,0))*SceneProjection.scale(SIMD3(extent/2,1)),
                            blend:"translucent",color:[c.x,c.y,c.z,alpha])
    }
}

/// AVFoundation owns decoding. Only bytes already admitted by the scene resolver reach the media file.
final class SceneMovieTexture {
    private let folder: URL
    private let generator: AVAssetImageGenerator
    private let duration: Double
    private let limits: SceneLimits
    private var previous: CMTime = .invalid
    let texture: MTLTexture, cost: Int
    init(_ data: Data, device: MTLDevice, limits: SceneLimits, available: Int) throws {
        self.limits = limits
        guard data.count <= limits.maximumAssetBytes, data.count >= 12, data[4..<8].elementsEqual("ftyp".utf8) else {
            throw SceneRuntimeError.unsupported("movie container")
        }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("KineticScene-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:base,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        do {
            let url = base.appendingPathComponent("scene.mp4")
            try data.write(to:url,options:.atomic)
            let asset = AVURLAsset(url:url,options:[AVURLAssetReferenceRestrictionsKey:NSNumber(value:AVAssetReferenceRestrictions.forbidAll.rawValue)])
            let seconds = CMTimeGetSeconds(asset.duration)
            guard seconds.isFinite, seconds > 0, let track = asset.tracks(withMediaType:.video).first else { throw SceneRuntimeError.malformed("movie track") }
            let size = track.naturalSize
            guard size.width > 0, size.height > 0, max(size.width,size.height) <= CGFloat(limits.maximumTextureEdge),
                  size.width*size.height*4 <= CGFloat(min(available,limits.maximumTextureBytes)) else { throw SceneRuntimeError.budgetExceeded("movie frame") }
            generator = AVAssetImageGenerator(asset:asset)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = CMTime(value:1,timescale:30)
            generator.requestedTimeToleranceAfter = CMTime(value:1,timescale:30)
            duration = seconds
            let first = try generator.copyCGImage(at:.zero,actualTime:nil)
            let raster = try SceneTexture.raster(first,limits:limits)
            (texture,cost) = try rasterTexture(raster.mips[0],device:device,limits:limits,available:available)
            folder = base; previous = .zero
        } catch { try? FileManager.default.removeItem(at:base); throw error }
    }
    func advance(to time: Double) throws {
        let t = CMTime(seconds:time.truncatingRemainder(dividingBy:duration),preferredTimescale:30)
        guard t != previous else { return }
        let image = try generator.copyCGImage(at:t,actualTime:nil)
        let raster = try SceneTexture.raster(image,limits:limits), mip = raster.mips[0]
        guard mip.width == texture.width, mip.height == texture.height else { throw SceneRuntimeError.malformed("changing movie dimensions") }
        mip.bytes.withUnsafeBytes { texture.replace(region:MTLRegionMake2D(0,0,mip.width,mip.height),mipmapLevel:0,withBytes:$0.baseAddress!,bytesPerRow:mip.width*4) }
        previous = t
    }
    deinit { generator.cancelAllCGImageGeneration(); try? FileManager.default.removeItem(at:folder) }
}

final class SceneSoundLayer {
    private let definition: SceneFile.Sound
    private let players: [AVAudioPlayer]
    private let assets: SceneDeviceAssets
    private let bytes: Int
    private var index = 0, lastTime: Double?, nextStart: Double = 0
    private var rng = SceneEmissionRandom(state:0)
    init(_ definition: SceneFile.Sound, assets: SceneDeviceAssets, seed: UInt64) throws {
        self.definition = definition; self.assets = assets; rng.state = seed
        var total = 0
        players = try definition.files.map { path in
            let data = try assets.resolver.read(path,maximumBytes:min(assets.limits.maximumAssetBytes,assets.limits.maximumResidentBytes-total))
            total += data.count
            let player = try AVAudioPlayer(data:data)
            guard player.duration.isFinite, player.duration > 0 else { throw SceneRuntimeError.malformed("sound duration") }
            return player
        }
        try assets.charge(total); bytes = total
        if definition.startSilent { nextStart = Double(max(0,definition.minimumTime)) }
    }
    func sync(time: Double, playing: Bool, muted: Bool, volume: Float) {
        guard !players.isEmpty else { return }
        if let t = lastTime, time < t { players[index].stop(); index = 0; nextStart = 0 }
        lastTime = time
        var current = players[index]
        if time >= nextStart+current.duration {
            current.stop()
            let gap = max(0,definition.minimumTime+(definition.maximumTime-definition.minimumTime)*rng.unit())
            nextStart += current.duration+Double(gap)
            if definition.playbackMode == "once" { nextStart = .infinity }
            index = definition.playbackMode == "random" ? min(players.count-1,Int(rng.unit()*Float(players.count))) : (index+1)%players.count
            current = players[index]
        }
        current.volume = muted ? 0 : max(0,min(1,volume))
        guard playing, !muted, time >= nextStart else { current.pause(); return }
        let offset = (time-nextStart).truncatingRemainder(dividingBy:current.duration)
        if !current.isPlaying || abs(current.currentTime-offset)>0.25 { current.currentTime = offset; current.play() }
    }
    func pause() { for player in players { player.pause() } }
    deinit { for player in players { player.stop() }; assets.release(bytes) }
}
