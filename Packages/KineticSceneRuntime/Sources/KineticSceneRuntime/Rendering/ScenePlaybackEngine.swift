import Foundation
import Metal
import simd

/// Owns the render graph, its resources and the serial command queue for one scene instance.
actor ScenePlaybackEngine {
    nonisolated let device: MTLDevice
    nonisolated let canvasSize: CGSize
    private let queue: MTLCommandQueue
    private let assets: SceneDeviceAssets
    private let pool: SceneTargetPool
    private let sampler: MTLSamplerState
    private var fallback: SceneSample?
    let scene: SceneFile
    private let ordered: [SceneFile.Object]
    private let objects: [Int:SceneFile.Object]
    private var images: [Int:SceneImageStack]
    /// Image layers whose finished picture another layer samples; they are evaluated even while hidden.
    private let sampledLayers: Set<Int>
    private var meshes = [Int:SceneMeshLayer](), texts = [Int:SceneTextLayer](), sounds = [Int:SceneSoundLayer]()
    private var playing = false, muted = true
    private let animationTracks: [String:(SceneKeyframes,SceneJSON)]
    private var parallaxPointer: SIMD2<Float>?, parallaxTime: Double = 0
    private var frameBefore: (time: Double, pointer: SIMD2<Float>)?
    private var machine: SceneScriptMachine?
    private var dynamic = [Int:SceneFile.Object]()
    /// Layers scripts made that this engine does not draw; asked for once.
    private var declined = Set<Int>()
    private var particles: [Int:SceneParticleLayer]
    private let defaults: [String: ScenePropertyValue]
    private var properties: [String: ScenePropertyValue]
    private var outputs = [MTLTexture](), outputBytes = 0, outputIndex = 0
    private var performance = ScenePerformanceSample(rendererID:UUID())
    private var busy = false
    private var disposed = false
    var residentBytes: Int { assets.residentBytes }

    init(root: URL, engineAssets: URL?, dependencies: [URL] = [], limits: SceneLimits,
         viewport: CGSize, overrides: [String:ScenePropertyValue] = [:], seed: UInt64 = 0x4B696E65746963) throws {
        let local = try SceneAssetResolver(root: root,limits: limits,includePackages: false)
        let project = try SceneProjectFile.read(local.readSceneOwned("project.json",maximumBytes: limits.maximumJSONBytes),limits: limits)
        guard project.type == "scene" else { throw SceneRuntimeError.unsupported(project.type) }
        guard dependencies.count == project.dependencies.count else { throw SceneRuntimeError.missingAsset("scene dependencies") }
        var roots = [URL]()
        if let engineAssets {
            let nested = engineAssets.appendingPathComponent("assets",isDirectory: true)
            roots.append(FileManager.default.fileExists(atPath: nested.path) ? nested : engineAssets)
        }
        let items = zip(project.dependencies,dependencies).map { (id: $0,folder: $1) }
        let resolver = try SceneAssetResolver(root: root,items: items,additionalRoots: roots,limits: limits)
        let scene = try SceneFile.read(resolver.readSceneOwned(project.entry,maximumBytes: limits.maximumJSONBytes),limits: limits)
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw SceneRuntimeError.graphics("Metal device") }
        self.device = device
        self.queue = queue
        self.scene = scene
        defaults = project.defaults
        properties = project.defaults.merging(overrides) { _,v in v }
        assets = SceneDeviceAssets(device: device,resolver: resolver)
        pool = SceneTargetPool(assets)
        assets.trimIdleTargets = { [weak pool] in pool?.trim() }
        switch scene.general.projection {
        case let .orthographic(w,h): canvasSize = CGSize(width: CGFloat(w),height: CGFloat(h))
        case .orthographicAutomatic,.perspective: canvasSize = viewport
        }
        guard canvasSize.width.isFinite, canvasSize.height.isFinite, min(canvasSize.width,canvasSize.height) >= 1,
              max(canvasSize.width,canvasSize.height) <= CGFloat(limits.maximumTextureEdge) else { throw SceneRuntimeError.budgetExceeded("scene canvas") }
        ordered = try SceneProjection.ordered(scene,limit: limits.maximumReferenceDepth)
        objects = Dictionary(uniqueKeysWithValues: scene.objects.map { ($0.id,$0) })
        let sampling = MTLSamplerDescriptor()
        sampling.sAddressMode = .clampToEdge
        sampling.tAddressMode = .clampToEdge
        sampling.minFilter = .linear
        sampling.magFilter = .linear
        guard let state = device.makeSamplerState(descriptor: sampling) else { throw SceneRuntimeError.graphics("frame sampler") }
        sampler = state
        let tiny = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm,width: 1,height: 1,mipmapped: false)
        tiny.storageMode = .shared
        tiny.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: tiny) else { throw SceneRuntimeError.graphics("default texture") }
        var zero: UInt32 = 0
        texture.replace(region: MTLRegionMake2D(0,0,1,1),mipmapLevel: 0,withBytes: &zero,bytesPerRow: 4)
        fallback = SceneSample(target: texture,sampler: state)
        try assets.charge(device.heapTextureSizeAndAlign(descriptor: tiny).size)
        var images = [Int:SceneImageStack](), particles = [Int:SceneParticleLayer]()
        var meshes = [Int:SceneMeshLayer](), texts = [Int:SceneTextLayer](), sounds = [Int:SceneSoundLayer]()
        var remainingParticles = limits.maximumSceneParticles
        for object in ordered {
            try Task.checkCancellation()
            switch object.content {
            case .image(let image):
                let stack = try SceneImageStack(image:image,assets:assets)
                if let path = stack.model.puppet { meshes[object.id] = try SceneMeshLayer(path:path,surface:image.surface,material:stack.model.material,assets:assets) }
                else { images[object.id] = stack }
            case .text(let text): texts[object.id] = try SceneTextLayer(text,assets:assets)
            case .model(let model): meshes[object.id] = try SceneMeshLayer(path:model.file,surface:model.surface,assets:assets)
            case .sound(let sound): sounds[object.id] = try SceneSoundLayer(sound,assets:assets,seed:seed)
            case .group:
                if object.source["shape"].string == "quad" {
                    let surface = SceneFile.surface(object.source)
                    images[object.id] = try SceneImageStack(model:.init(material:"",solidLayer:true),surface:surface,assets:assets,bareShape:true)
                }
            case .particle(let instance): particles[object.id] = try SceneParticleLayer(instance,assets:assets,seed:seed &+ UInt64(bitPattern:Int64(object.id)),available:&remainingParticles)
            case .light: continue
            }
        }
        guard !images.isEmpty || !particles.isEmpty || !texts.isEmpty || !meshes.isEmpty || !sounds.isEmpty || (scene.objects.isEmpty && scene.general.clearEnabled) else { throw SceneRuntimeError.unsupported("scene has no renderable pass") }
        var imageSources = [Int:SceneParticleImageSource](), colliders = [Int:SceneParticleCollisionMesh]()
        for object in ordered {
            guard let particle = particles[object.id] else { continue }
            for link in object.source["dependencies"].array ?? [] {
                guard let id = SceneField.integer(link["id"]) else { continue }
                if link["type"].string == "emitterimage", let image = images[id], let fallback {
                    if imageSources[id] == nil { imageSources[id] = try SceneParticleImageSource(stack:image,queue:queue,pool:pool,fallback:fallback,assets:assets) }
                    particle.contacts.image = imageSources[id]; particle.imageLayer = id
                }
                if link["type"].string == "collisionmodel", let mesh = meshes[id] {
                    if colliders[id] == nil { colliders[id] = try SceneParticleCollisionMesh(model:mesh.resource.model,limits:limits) }
                    particle.contacts.collider = colliders[id]; particle.collisionLayer = id
                }
            }
        }
        self.images = images
        sampledLayers = images.values.reduce(into: Set<Int>()) { $0.formUnion($1.sampledLayers) }
        self.particles = particles
        self.meshes = meshes; self.texts = texts; self.sounds = sounds
        var remainingKeys = limits.maximumPuppetKeys, tracks = [String:(SceneKeyframes,SceneJSON)]()
        func collect(_ json:SceneJSON, prefix:String, field:String) throws {
            if json["animation"].object != nil {
                tracks[prefix+"."+field] = try (SceneKeyframes(json["animation"],limit:&remainingKeys),json.seed)
            } else if let rows = json.array { for entry in rows { try collect(entry,prefix:prefix,field:field) } }
            else if let fields = json.object { for (name,value) in fields { try collect(value,prefix:prefix,field:name) } }
        }
        for item in scene.objects { try collect(item.source,prefix:String(item.id),field:"") }
        animationTracks = tracks
        machine = try SceneScriptMachine.prepare(scene:scene,ordered:ordered,assets:assets,properties:properties,
                                                 colorProperties:Set(project.properties.filter { $0.kind == "color" }.map(\.key)))
    }

    func outputTarget(size: CGSize) throws -> MTLTexture {
        guard !disposed else { throw SceneRuntimeError.disposed }
        guard !busy, size.width.isFinite, size.height.isFinite, min(size.width,size.height) >= 1,
              max(size.width,size.height) <= CGFloat(assets.limits.maximumTextureEdge) else { throw SceneRuntimeError.budgetExceeded("scene output size") }
        let w = Int(size.width), h = Int(size.height)
        if let t = outputs.first, t.width == w, t.height == h { return outputs[outputIndex] }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:w,height:h,mipmapped:false)
        desc.storageMode = .shared; desc.usage = [.renderTarget,.shaderRead]
        let bytes = device.heapTextureSizeAndAlign(descriptor:desc).size
        guard bytes > 0, bytes <= assets.limits.maximumTextureBytes else { throw SceneRuntimeError.budgetExceeded("scene output bytes") }
        pool.trim()
        try assets.charge(2*bytes)
        guard let a = device.makeTexture(descriptor:desc), let b = device.makeTexture(descriptor:desc) else {
            assets.release(2*bytes); throw SceneRuntimeError.graphics("scene presentation buffers")
        }
        assets.release(outputBytes); outputBytes = 2*bytes; outputs = [a,b]; outputIndex = 0
        return a
    }
    func advanceOutput() { outputIndex = 1-outputIndex }
    func statistics(fps: Int, paused: Bool) -> ScenePerformanceSample {
        var result = performance
        result.preferredFPS = fps; result.isPaused = paused
        result.renderTargetBytes = pool.allocatedBytes+outputBytes
        result.textureBytes = max(0,assets.residentBytes-result.renderTargetBytes)
        result.deviceAllocatedBytes = device.currentAllocatedSize
        result.activeParticles = particles.values.reduce(0) { $0+$1.particleCount }
        return result
    }

    func render(into target: MTLTexture, time: Double, pointer: SIMD2<Float>, spectrum: SceneAudioSpectrum = .silence,
                fit: SceneDisplayFit = .automatic, crop: SceneDisplayCrop? = nil) async throws {
        guard !disposed else { throw SceneRuntimeError.disposed }
        guard !busy, time.isFinite, time >= 0 else { throw SceneRuntimeError.malformed("scene frame timing") }
        busy = true
        let began = ProcessInfo.processInfo.systemUptime
        defer { busy = false; if disposed { releaseResources() } }
        var inputs = SceneFrameInputs(time: time,pointer: pointer,properties: properties,spectrum: spectrum)
        for (key,(track,seed)) in animationTracks { inputs.animated[key] = track.sample(time:time,seed:seed) }
        var drawOrder = ordered
        if let machine {
            let script = try machine.frame(inputs:inputs,canvas:canvasSize,screen:CGSize(width:target.width,height:target.height),
                                           media:await SceneExternalInputs.media)
            inputs.scripted = script.values
            for (id,source) in script.created where dynamic[id] == nil && !declined.contains(id) {
                try made(id,source)
            }
            drawOrder = script.order.compactMap { objects[$0] ?? dynamic[$0] }
        }
        var cameraInputs = inputs
        let lag = inputs.read(scene.general.parallaxDelay,key:"general.cameraparallaxdelay",as:SceneField.number)
        if let previous = parallaxPointer, time>=parallaxTime, lag>0 {
            cameraInputs.pointer = previous+(pointer-previous)*Float(1-exp(-(time-parallaxTime)/Double(lag)))
        }
        parallaxPointer = cameraInputs.pointer; parallaxTime = time
        let projection = try SceneProjection(scene: scene,size: SIMD2(Float(canvasSize.width),Float(canvasSize.height)),inputs: cameraInputs)
        guard let command = queue.makeCommandBuffer() else { throw SceneRuntimeError.graphics("scene command buffer") }
        guard let fallback else { throw SceneRuntimeError.disposed }
        // Effects lean with the same delayed pointer the camera follows, and only while the scene lets the camera lean.
        let lean = inputs.read(scene.general.parallax,key:"general.cameraparallax",as:SceneField.flag)
            ? inputs.read(scene.general.parallaxMouseInfluence,key:"general.cameraparallaxmouseinfluence",as:SceneField.number) : 0
        let parallax = SIMD2<Float>(0.5+(cameraInputs.pointer.x-0.5)*lean,0.5-(cameraInputs.pointer.y-0.5)*lean)
        // A frame that follows another in time tells its effects how long passed; a first frame or a jump back passes none.
        let elapsed = frameBefore.map { time >= $0.time ? Float(min(1,time-$0.time)) : 0 } ?? 0
        let frame = SceneFrameEncoder(command: command,assets: assets,pool: pool,sampler: sampler,fallback: fallback,time: time,pointer: pointer,spectrum: spectrum,
                                      parallax: parallax,elapsed: elapsed,pointerBefore: frameBefore?.pointer)
        frameBefore = (time,pointer)
        defer { frame.finish() }
        let zoom = min(SceneDisplayCrop.maximumZoom,max(1,crop?.zoom ?? 1))
        let density = min(1,max(Double(target.width)/canvasSize.width,Double(target.height)/canvasSize.height)*zoom)
        let size = SIMD2(max(1,Int(ceil(canvasSize.width*density))),max(1,Int(ceil(canvasSize.height*density))))
        let canvas = try pool.take(size,format: scene.general.hdr ? .rgba16Float : .bgra8Unorm)
        defer { pool.recycle(canvas) }
        let clear = inputs.read(scene.general.clearColor,key:"general.clearcolor",as:SceneField.vector3)
        try frame.clear(canvas,color: scene.general.clearEnabled ? MTLClearColorMake(Double(clear.x),Double(clear.y),Double(clear.z),1) : MTLClearColorMake(0,0,0,0))
        for (id,mesh) in meshes { try mesh.update(inputs:inputs,object:id) }
        var transforms = [Int:(simd_float4x4,Bool)](), visiting = Set<Int>()
        func world(_ o: SceneFile.Object) throws -> (simd_float4x4,Bool) {
            if let state = transforms[o.id] { return state }
            guard visiting.insert(o.id).inserted, visiting.count <= assets.limits.maximumReferenceDepth else { throw SceneRuntimeError.malformed("scene transform hierarchy") }
            defer { visiting.remove(o.id) }
            let parent = try o.parent.flatMap { objects[$0] }.map(world) ?? (matrix_identity_float4x4,true)
            let anchor = o.parent.flatMap { meshes[$0] }.flatMap { mesh in o.attachment.flatMap(mesh.anchor) } ?? matrix_identity_float4x4
            let matrix = try checkedSceneMatrix(parent.0 * anchor * SceneProjection.local(o,inputs: inputs),context: "scene transform")
            let visible = parent.1 && inputs.read(o.visible,key: "\(o.id).visible",as: SceneField.flag)
            let state = (matrix,visible)
            transforms[o.id] = state
            return state
        }
        let lights = try meshes.isEmpty ? [:] : SceneMeshLayer.lighting(scene:scene,inputs:inputs,world:world)
        // A layer under a composing layer is drawn into that layer's surface, in its turn among the layers gathered there.
        var owners = [Int:Int](), gathered = [Int:[SceneFile.Object]]()
        for object in drawOrder {
            var at = object.parent, steps = 0
            while let id = at, steps <= assets.limits.maximumReferenceDepth {
                if images[id]?.composes == true { owners[object.id] = id; gathered[id,default: []].append(object); break }
                at = (objects[id] ?? dynamic[id])?.parent; steps += 1
            }
        }
        func draw(_ object: SceneFile.Object, canvas: MTLTexture, projection: SceneProjection) throws {
            try Task.checkCancellation()
            let state = try world(object)
            guard state.1 else {
                if sampledLayers.contains(object.id), let stack = images[object.id] {
                    try stack.draw(object: object,world: state.0,projection: projection,canvas: canvas,inputs: inputs,frame: frame,visible: false,keep: true)
                }
                return
            }
            if let text = texts[object.id] { try text.draw(object:object,world:state.0,projection:projection,canvas:canvas,inputs:inputs,frame:frame) }
            if let mesh = meshes[object.id] { try mesh.draw(object:object,world:state.0,projection:projection,canvas:canvas,inputs:inputs,lights:lights,frame:frame) }
            if let particle = particles[object.id] {
                if let id = particle.imageLayer, let source = objects[id] {
                    particle.contacts.imageMatrix = try checkedSceneMatrix(simd_inverse(state.0)*world(source).0,context:"particle image transform")
                }
                if let id = particle.collisionLayer, let source = objects[id] {
                    let relative = try checkedSceneMatrix(simd_inverse(state.0)*world(source).0,context:"particle collision transform")
                    particle.contacts.toParticle = relative; particle.contacts.toCollider = simd_inverse(relative)
                }
                try particle.draw(object:object,world:state.0,projection:projection,canvas:canvas,inputs:inputs,frame:frame)
            }
            if let stack = images[object.id] {
                let members = gathered[object.id]
                try stack.draw(object: object,world: state.0,projection: projection,canvas: canvas,inputs: inputs,frame: frame,
                               keep: sampledLayers.contains(object.id),
                               inner: members.map { members in { surface,view in for member in members { try draw(member,canvas: surface,projection: view) } } })
            }
        }
        for object in drawOrder {
            if let sound = sounds[object.id], case .sound(let def) = object.content {
                let shown = try world(object).1
                sound.sync(time:time,playing:playing && shown,muted:muted,volume:inputs.read(def.volume,key:"\(object.id).volume",as:SceneField.number))
            }
            if owners[object.id] == nil { try draw(object,canvas: canvas,projection: projection) }
        }
        var source = canvas
        var bloom: MTLTexture?
        defer { if let bloom { pool.recycle(bloom) } }
        if inputs.read(scene.general.bloom.enabled,key:"general.bloom",as:SceneField.flag) {
            let buffer = try pool.take(size,format: canvas.pixelFormat)
            bloom = buffer
            let tint = inputs.read(scene.general.bloom.tint,key:"general.bloomtint",as:SceneField.vector3)
            let strength = scene.general.hdr ? scene.general.bloom.hdrStrength : inputs.read(scene.general.bloom.strength,key:"general.bloomstrength",as:SceneField.number)
            let threshold = scene.general.hdr ? scene.general.bloom.hdrThreshold : inputs.read(scene.general.bloom.threshold,key:"general.bloomthreshold",as:SceneField.number)
            let texel = [1/Float(size.x),1/Float(size.y)]
            // The scene's own glow: what is brighter than the threshold is gathered at a quarter of the frame, spread sideways
            // and then upwards at an eighth, and added back. The stock shaders do each step when the scene's assets have them.
            let steps = scene.general.hdr ? nil : try? ["downsample_quarter_bloom","downsample_eighth_blur_v","blur_h_bloom","combine"].map {
                try assets.program(shader: $0,combos: [:],format: canvas.pixelFormat,blend: "disabled")
            }
            if let steps {
                let quarter = try pool.take(SIMD2(max(1,size.x/4),max(1,size.y/4)),format: canvas.pixelFormat)
                let across = try pool.take(SIMD2(max(1,size.x/8),max(1,size.y/8)),format: canvas.pixelFormat)
                let spread = try pool.take(SIMD2(across.width,across.height),format: canvas.pixelFormat)
                defer { pool.recycle(quarter); pool.recycle(across); pool.recycle(spread) }
                try frame.quad(steps[0],target: quarter,inputs: [0:.init(target: canvas,sampler: sampler)],clear: true,
                               values: ["g_TexelSize":texel,"g_BloomStrength":[strength],"g_BloomThreshold":[threshold],"g_BloomTint":[tint.x,tint.y,tint.z]])
                try frame.quad(steps[1],target: across,inputs: [0:.init(target: quarter,sampler: sampler)],clear: true,values: ["g_TexelSize":texel])
                try frame.quad(steps[2],target: spread,inputs: [0:.init(target: across,sampler: sampler)],clear: true,values: ["g_TexelSize":texel])
                try frame.quad(steps[3],target: buffer,inputs: [0:.init(target: canvas,sampler: sampler),1:.init(target: spread,sampler: sampler)],clear: true)
            } else {
                let program = try assets.program(shader: "scene/bloom",combos: [:],format: canvas.pixelFormat,blend: "disabled")
                try frame.quad(program,target: buffer,inputs: [0:.init(target: canvas,sampler: sampler)],clear: true,
                               values: ["scenePixel":texel,"sceneStrength":[strength],
                                        "sceneTint":[tint.x,tint.y,tint.z],"sceneThreshold":[threshold]])
            }
            source = buffer
        }
        let display = SceneProjection.display(canvas: canvasSize,target: CGSize(width: target.width,height: target.height),fit: fit,crop: crop)
        // What is presented is opaque: bars beside a letterboxed canvas are black, and the canvas's own alpha is not shown.
        try frame.clear(target,color: MTLClearColorMake(0,0,0,1))
        try frame.composite(source,into: target,matrix: display,keepsAlpha: true)
        command.commit()
        await command.completed()
        if let error = command.error { throw SceneRuntimeError.graphics(error.localizedDescription) }
        performance.renderedFrames &+= 1
        performance.frameWallSeconds += ProcessInfo.processInfo.systemUptime-began
        let gpu = command.gpuEndTime-command.gpuStartTime
        if command.gpuStartTime > 0, gpu > 0, gpu.isFinite {
            performance.completedGPUFrames &+= 1; performance.gpuSeconds = (performance.gpuSeconds ?? 0)+gpu
        }
        try Task.checkCancellation()
        guard !disposed else { throw SceneRuntimeError.disposed }
    }

    /// A layer a script made or copied. Text and pictures are drawn; another kind, or one whose files do not load, is left out.
    private func made(_ id: Int, _ source: SceneJSON) throws {
        var raw = source, copied = false
        if let original = SceneField.integer(source["$copy"]) {
            guard let object = objects[original] ?? dynamic[original] else { declined.insert(id); return }
            raw = object.source; copied = true
        }
        guard objects[id] == nil else { declined.insert(id); return }
        var object = SceneFile.object(raw,id:id)
        // A script describes its new layer in its own units: the turn comes in degrees. A copy keeps the file's.
        if !copied { object.angles.value *= .pi/180 }
        do {
            switch object.content {
            case .text(let def): texts[id] = try SceneTextLayer(def,assets:assets)
            case .image(let def):
                let stack = try SceneImageStack(image:def,assets:assets)
                guard stack.model.puppet == nil else { declined.insert(id); return }
                images[id] = stack
            default: declined.insert(id); return
            }
        } catch SceneRuntimeError.disposed { throw SceneRuntimeError.disposed }
        catch is CancellationError { throw CancellationError() }
        catch { declined.insert(id); return }
        dynamic[id] = object
    }

    func updateProperties(_ values: [String:ScenePropertyValue]) { properties = defaults.merging(values) { _,v in v } }
    func transport(playing: Bool, muted: Bool) {
        self.playing = playing; self.muted = muted
        if !playing || muted { for sound in sounds.values { sound.pause() } }
    }
    func dispose() {
        disposed = true
        if !busy { releaseResources() }
    }

    private func releaseResources() {
        machine = nil; dynamic.removeAll(); declined.removeAll(); sounds.removeAll(); meshes.removeAll(); texts.removeAll()
        for stack in images.values { stack.forget(into: pool) }
        particles.removeAll(); images.removeAll(); outputs.removeAll(); fallback = nil
        outputBytes = 0; pool.trim(); assets.clear()
    }
}
