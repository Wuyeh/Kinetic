import Foundation
import Metal
import simd

final class SceneParticleLayer {
    struct Branch {
        let system: SceneParticleSimulation, material: SceneMaterialFile
        let parent: Int?, link: SceneParticleFile.Child?, transform: simd_float4x4
        var random: SceneEmissionRandom
    }
    private var branches = [Branch]()
    let contacts = SceneParticleContacts()
    var imageLayer: Int?, collisionLayer: Int?
    private var previousTime: Double?
    private let overrides: [String:SceneAuthored<[Float]>]
    private let maximumWork: Int

    init(_ instance: SceneFile.Particle, assets: SceneDeviceAssets, seed: UInt64, available: inout Int) throws {
        overrides = instance.overrides
        maximumWork = min(64_000_000,max(250_000,assets.limits.maximumSceneParticles*2048))
        var paths = Set<String>()
        func add(_ path: String, parent: Int?, link: SceneParticleFile.Child?, matrix: simd_float4x4) throws {
            guard paths.insert(path).inserted else { throw SceneRuntimeError.malformed("particle subsystem cycle") }
            defer { paths.remove(path) }
            guard paths.count <= assets.limits.maximumReferenceDepth, branches.count < assets.limits.maximumObjects else {
                throw SceneRuntimeError.budgetExceeded("particle subsystems")
            }
            let file = try SceneParticleFile.read(assets.resolver.read(path,maximumBytes: assets.limits.maximumJSONBytes),limits: assets.limits)
            let budget = min(file.capacity,link?.capacity ?? file.capacity,assets.limits.maximumParticlesPerEmitter * max(1,file.emitters.count))
            guard budget <= available else { throw SceneRuntimeError.budgetExceeded("scene particle capacity") }
            available -= budget
            let id = branches.count, salted = seed &+ UInt64(id) &* 0x9E3779B97F4A7C15
            let system = try SceneParticleSimulation(file,capacity:budget,seed:salted)
            for record in file.renderers where record.kind == nil { throw SceneRuntimeError.unsupported("particle renderer \(record.name)") }
            branches.append(.init(system: system,material: try assets.material(file.material),parent:parent,link:link,
                                  transform:matrix,random:.init(state:salted)))
            for child in file.children {
                let r = child.angles
                let q = simd_quatf(angle:r.z,axis:SIMD3(0,0,1))*simd_quatf(angle:r.y,axis:SIMD3(0,1,0))*simd_quatf(angle:r.x,axis:SIMD3(1,0,0))
                let local = SceneProjection.translation(child.origin)*simd_float4x4(q)*SceneProjection.scale(child.scale)
                try add(child.resource,parent:id,link:child,matrix:matrix*local)
            }
        }
        try add(instance.system,parent:nil,link:nil,matrix:matrix_identity_float4x4)
    }

    var particleCount: Int { branches.reduce(0) { $0+$1.system.particles.count } }

    func draw(object: SceneFile.Object, world: simd_float4x4, projection: SceneProjection, canvas: MTLTexture,
              inputs: SceneFrameInputs, frame: SceneFrameEncoder) throws {
        var config = SceneParticleSimulation.Overrides()
        func values(_ key: String) -> [Float] {
            overrides[key].map { inputs.read($0,key:"\(object.id).\(key)",as:SceneField.numbers) } ?? []
        }
        config.size = max(0,values("size").first ?? 1); config.alpha = values("alpha").first ?? 1
        config.rate = max(0,values("rate").first ?? 1); config.count = max(0,values("count").first ?? 1)
        config.speed = values("speed").first ?? 1; config.lifetime = max(0.001,values("lifetime").first ?? 1)
        var authoredPoints = [Int:SIMD3<Float>]()
        for key in overrides.keys where key.hasPrefix("controlpoint") {
            if let id = Int(key.dropFirst("controlpoint".count)) {
                let v = values(key)
                if v.count>=3 { authoredPoints[id]=SIMD3(v[0],v[1],v[2]) }
            }
        }
        let tint = values("colorn")
        if tint.count >= 3 { config.tint = .init(tint[0],tint[1],tint[2]) }
        if let t = previousTime, t > inputs.time {
            for i in branches.indices { branches[i].system.reset(); branches[i].random = .init(state:branches[i].system.seed) }
            previousTime = nil
        }
        let warm = Double(max(0,branches.first?.system.file.startTime ?? 0))
        var elapsed = previousTime.map { inputs.time-$0 } ?? (warm+inputs.time)
        guard elapsed <= 120 else { throw SceneRuntimeError.budgetExceeded("particle seek") }
        contacts.work = maximumWork
        var budget = maximumWork
        let pointerWorld = SIMD4(inputs.pointer.x*projection.canvas.x,(1-inputs.pointer.y)*projection.canvas.y,0,1)
        let inverse = simd_inverse(world)
        let point = inverse*pointerWorld, pointer = point.x.isFinite && point.y.isFinite ? SIMD3(point.x,point.y,point.z) : .zero
        let bounds = SIMD3(projection.canvas/2,projection.canvas.y/2)
        let step = previousTime == nil && warm > 1 ? 1.0/15 : 1.0/30
        // Each system warms up by its own start time: while the first one runs ahead, a system placed inside it waits until
        // only its own head start is left. One that answers the first one's events has nothing to wait for.
        let waits = previousTime == nil ? branches.map { b -> Double in
            b.parent == nil || b.link?.event != "static" ? .infinity : Double(max(0,b.system.file.startTime))+inputs.time
        } : []
        if previousTime == nil || elapsed > 0 {
            repeat {
                try Task.checkCancellation()
                let dt = min(step,elapsed)
                for i in branches.indices where waits.isEmpty || elapsed <= waits[i]+0.000001 {
                    let b = branches[i]
                    var points = authoredPoints, events: [SceneParticleState]?
                    if let id = b.parent, let link = b.link {
                        let parent = branches[id].system
                        for (key,value) in parent.controlPoints where key >= link.firstPoint { points[key-link.firstPoint] = value }
                        switch link.event {
                        case "eventspawn","eventfollow","eventdeath":
                            let stream = link.event == "eventdeath" ? parent.deaths : link.event == "eventfollow" ? parent.particles : parent.births
                            var selected = [SceneParticleState]()
                            let chance = min(1,max(0,link.probability)) * (link.event == "eventfollow" ? Float(dt)*10 : 1)
                            for p in stream where selected.count < b.system.maximum && branches[i].random.unit() < chance { selected.append(p) }
                            events = selected
                        case "static": break
                        default: throw SceneRuntimeError.unsupported("particle child event \(link.event)")
                        }
                    }
                    try b.system.step(delta:Float(dt),pointer:pointer,bounds:bounds,overrides:config,contacts:contacts,inheritedPoints:points,events:events,budget:&budget)
                }
                guard contacts.work >= 0 else { throw SceneRuntimeError.budgetExceeded("particle collision work") }
                elapsed -= dt
            } while elapsed > 0.000001
        }
        previousTime = inputs.time
        let placed = SceneProjection.translation(SIMD3(-projection.shift*object.parallaxDepth,0)) * world
        for branch in branches where !branch.system.particles.isEmpty {
            let file = branch.system.file
            // A system flagged for perspective keeps its depth even in a flat scene.
            let deep = file.flags & 4 != 0 ? projection.deep : nil
            let transform = (deep?.matrix ?? projection.viewProjection) * placed
            let eye = (deep?.eye ?? projection.eye).map { simd_inverse(world*branch.transform)*SIMD4($0,1) }.map { SIMD3($0.x,$0.y,$0.z)/$0.w }
            // A system that names no renderer still shows its particles, as plain sprites.
            let drawings = file.renderers.isEmpty ? [.init(name:"sprite",kind:.sprite,raw:.object([:]))] : file.renderers
            for drawing in drawings {
                for pass in branch.material.passes {
                    try Self.draw(branch.system.particles, drawing:drawing, pass:pass, canvas:canvas, matrix:transform*branch.transform,
                                  eye:eye, randomFrame:file.animationMode?.lowercased() == "randomframe", repeats:file.sequenceMultiplier, frame:frame)
                }
            }
        }
    }

    private static func draw(_ particles: [SceneParticleState], drawing: SceneParticleFile.Block<SceneParticleFile.Drawing>,
                             pass: SceneMaterialFile.Pass, canvas: MTLTexture, matrix: simd_float4x4, eye: SIMD3<Float>?,
                             randomFrame: Bool, repeats: Float, frame: SceneFrameEncoder) throws {
        typealias Cell = (corner: SIMD2<Float>, across: SIMD2<Float>, down: SIMD2<Float>)
        var samples = [Int:SceneSample](), cells = [Cell](), cellAspect: Float?
        var combos = pass.defaults.combos
        let notes = try frame.assets.samplers(shader:pass.shader)
        for (i,path) in pass.defaults.textures.enumerated() {
            guard let path, !path.isEmpty, !path.hasPrefix("_rt_"), let image = try frame.assets.pictureIfPresent(path) else { continue }
            // Giving a sampler a picture turns on the part of the shader that reads it.
            if let name = notes[i]?.combo, combos[name] == nil { combos[name] = 1 }
            samples[i] = try .init(image:image,time:frame.time)
            // A particle texture holding several frames is a sheet: each particle shows one frame of it, never the whole sheet.
            if i == 0, image.movie == nil, image.frames.count > 1, let first = image.frames.first,
               image.frames.allSatisfy({ $0.picture == first.picture }) {
                // Every particle looks up its own frame, so the lookup must not be held to the frame showing right now.
                samples[i] = try .init(image:image,time:frame.time,sheet:true)
                let picture = image.pictures[first.picture], size = SIMD2(Float(picture.width),Float(picture.height))
                cells = image.frames.map { ($0.origin/size,$0.across/size,$0.down/size) }
                cellAspect = simd_length(first.down)/max(1,simd_length(first.across))
            }
        }
        // Supply expanded triangles so ribbon and billboard meshes share the material's fragment stage.
        combos["GS_ENABLED"] = 0; combos["TRAILRENDERER"] = 0; combos["SPRITESHEET"] = 0
        // Told a texture's format, the material's shader unpacks it itself: one channel is the coverage of a white sprite,
        // two are grey with coverage.
        for (slot,sample) in samples { if let code = sample.formatCode { combos["TEX\(slot)FORMAT"] = code } }
        let program = try frame.assets.program(shader:pass.shader,combos:combos,format:canvas.pixelFormat,blend:pass.blending,
                                               alpha:pass.alphaWriting,depth:pass.depthTest || pass.depthWrite)
        let attrs = program.vertex.module.attributes
        guard !attrs.isEmpty, attrs.count <= 32 else { throw SceneRuntimeError.malformed("particle vertex attributes") }
        // Particles that bend the picture behind them (water, heat) read the scene as it stood before they were drawn.
        var behind: MTLTexture?
        defer { if let behind { frame.pool.recycle(behind) } }
        for stage in [program.vertex,program.fragment] {
            for slot in stage.textureSlots.values where samples[slot] == nil && notes[slot]?.standard?.hasPrefix("_rt_FullFrameBuffer") == true {
                if behind == nil {
                    let copy = try frame.pool.take(SIMD2(canvas.width,canvas.height),format:canvas.pixelFormat)
                    behind = copy
                    try frame.composite(canvas,into:copy,clear:true)
                }
                if let behind { samples[slot] = .init(target:behind,sampler:frame.sampler) }
            }
        }
        let sample = samples[0] ?? frame.fallback, aspect = cellAspect ?? sample.logical.y/max(1,sample.logical.x)
        var values = ["g_OrientationRight":[Float(1),0,0],"g_OrientationUp":[0,1,0],"g_OrientationForward":[0,0,1],"g_EyePosition":[0,0,1000]]
        // Which way the screen's right and up point, seen from the system: a particle that bends the picture behind it
        // pushes that picture along them.
        let back = simd_inverse(matrix)
        for (name,axis) in [("g_ViewRight",SIMD4<Float>(1,0,0,0)),("g_ViewUp",SIMD4<Float>(0,1,0,0))] {
            let way = back*axis, length = simd_length(SIMD3(way.x,way.y,way.z))
            if length.isFinite, length > 0 { values[name] = [way.x/length,way.y/length,way.z/length] }
        }
        for k in [program.vertex,program.fragment] {
            for b in k.bindings {
                if let v = pass.defaults.constants[b.field.annotation["material"].string ?? b.field.name] { values[b.field.name] = v.value }
            }
        }
        let params = SceneParticleParameters(json:drawing.raw)
        // A trail's length is counted in particle sizes: speed times `length`, kept between the two limits.
        let duration = params.n("length",0.05), minLength = params.n("minlength"), maxLength = params.n("maxlength",10)
        let fade = SceneField.flag(drawing.raw["fadealpha"]) ?? false
        let uvScale = params.n("uvscale",1)
        // Sprites and ribbons always face the viewer and have no back to hide, whatever the material says about culling.
        try frame.encode(program,target:canvas,inputs:samples,clear:false,matrix:matrix,values:values,cull:"nocull",
                         depthTest:pass.depthTest,depthWrite:pass.depthWrite) { encoder in
            var data = [SIMD4<Float>](), cell: Cell = (sample.corner,sample.across,sample.down)
            func vertex(_ pos: SIMD3<Float>,_ uv: SIMD2<Float>,_ color: SIMD4<Float>) {
                let coord = cell.corner + cell.across*uv.x + cell.down*uv.y
                for field in attrs {
                    switch field.name {
                    case "a_Position","a_PositionVec4": data.append(SIMD4(pos,1))
                    case "a_Color","a_Color4u": data.append(color)
                    case "a_TexCoordVec4","a_TexCoord": data.append(SIMD4(coord.x,coord.y,0,0))
                    default: data.append(.zero)
                    }
                }
            }
            func strip(_ a: SIMD3<Float>,_ b: SIMD3<Float>,_ c: SIMD3<Float>,_ d: SIMD3<Float>,_ top: SIMD4<Float>,_ bottom: SIMD4<Float>,_ v0:Float = 0,_ v1:Float = 1) {
                vertex(a,[0,v0],top); vertex(b,[1,v0],top); vertex(c,[0,v1],bottom)
                vertex(c,[0,v1],bottom); vertex(b,[1,v0],top); vertex(d,[1,v1],bottom)
            }
            func ribbon(_ a: SIMD3<Float>,_ b: SIMD3<Float>,_ wa: Float,_ wb: Float,_ ca: SIMD4<Float>,_ cb: SIMD4<Float>) {
                let dir = b-a, perp = SceneParticleParameters.normal(SIMD3(-dir.y,dir.x,0))
                guard simd_length_squared(perp) > 0 else { return }
                strip(a-perp*wa,a+perp*wa,b-perp*wb,b+perp*wb,ca,cb,0,uvScale)
            }
            func flush() throws {
                guard !data.isEmpty else { return }
                let length = data.count*MemoryLayout<SIMD4<Float>>.stride
                guard length <= frame.assets.limits.maximumAssetBytes, let buffer = data.withUnsafeBytes({ bytes in
                    frame.assets.device.makeBuffer(bytes:bytes.baseAddress!,length:length,options:.storageModeShared)
                }) else { throw SceneRuntimeError.budgetExceeded("particle vertices") }
                encoder.setVertexBuffer(buffer,offset:0,index:0)
                encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:data.count/attrs.count)
                data.removeAll(keepingCapacity:true)
            }
            for (index,p) in particles.enumerated() {
                // A sprite or ribbon spans half its authored size, so `half` is the distance from its centre to an edge.
                let center = p.position+p.offset, half = p.size/4, color = SIMD4(p.tint,p.alpha)
                if !cells.isEmpty {
                    // Either one fixed frame per particle, or the sheet played `repeats` times over the particle's life.
                    let count = Float(cells.count), played = randomFrame ? p.chance(50)*count : p.phase*max(0,repeats)*count
                    cell = cells[min(cells.count-1,Int(played) % cells.count)]
                }
                switch drawing.kind {
                case .sprite:
                    let x = SIMD3(cos(p.rotation.z),-sin(p.rotation.z),0)*half
                    let y = SIMD3(sin(p.rotation.z),cos(p.rotation.z),0)*(half*aspect)
                    strip(center-x+y,center+x+y,center-x-y,center+x-y,color,color)
                case .spritetrail:
                    // The sprite itself, centred on the particle, turned along its motion and stretched by its speed.
                    let speed = simd_length(p.velocity)
                    if speed > 0.0001 {
                        let along = p.velocity/speed, side = SceneParticleParameters.normal(simd_cross(eye.map { center-$0 } ?? SIMD3(0,0,-1),along))
                        let x = side*half, y = along*(half*aspect*min(maxLength,max(minLength,speed*duration)))
                        strip(center-x+y,center+x+y,center-x-y,center+x-y,color,color)
                    }
                case .rope:
                    if index > 0 {
                        let previous = particles[index-1]
                        ribbon(previous.position+previous.offset,center,previous.size/4,half,SIMD4(previous.tint,previous.alpha),color)
                    }
                case .ropetrail:
                    let path = [center,p.trail1,p.trail2,p.trail3]
                    for i in 1..<path.count {
                        var a = color, b = color
                        if fade { a.w *= 1-Float(i-1)/3; b.w *= 1-Float(i)/3 }
                        ribbon(path[i-1],path[i],half,half,a,b)
                    }
                case nil: break
                }
                if data.count >= 24_576 { try flush() }
            }
            try flush()
        }
    }
}
