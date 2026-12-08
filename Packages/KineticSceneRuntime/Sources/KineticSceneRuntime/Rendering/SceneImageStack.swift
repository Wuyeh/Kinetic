import Foundation
import Metal
import simd

/// An image and its effects are evaluated in local coordinates. Explicitly named intermediate
/// targets live for one layer, so two simultaneous blur effects can reuse the same authored names.
struct SceneImageStack {
    struct Pass {
        var material: SceneMaterialFile.Pass
        let scope: String
        var binds: [SceneEffectFile.Binding] = []
        var target: String?
    }
    enum Step {
        case draw(Pass)
        case command(String,String?,String?)
    }
    struct Effect {
        let authored: SceneFile.Effect
        let targets: [SceneEffectFile.Target]
        let steps: [Step]
    }

    /// What a simulating effect carries from one frame to the next: the targets its file marks as its own.
    final class Memory {
        var targets = [String:MTLTexture]()
        var time: Double?
    }
    private let memory = Memory()
    /// Hands every remembered target back, when the layer goes away or time jumps back.
    func forget(into pool: SceneTargetPool) {
        var seen = Set<ObjectIdentifier>()
        for texture in memory.targets.values where seen.insert(ObjectIdentifier(texture)).inserted { pool.recycle(texture) }
        memory.targets.removeAll()
        memory.time = nil
    }

    let model: SceneImageModelFile
    let base: [Pass]
    let effects: [Effect]
    let surface: SceneFile.Surface
    /// A bare shape has no picture of its own: its effects draw light straight over the scene, on a square as tall as the canvas
    /// unless the shape gives a size.
    let bareShape: Bool

    init(image: SceneFile.Image, assets: SceneDeviceAssets) throws {
        let model = try SceneImageModelFile.read(assets.resolver.read(image.model,maximumBytes: assets.limits.maximumJSONBytes),limits: assets.limits)
        try self.init(model:model,surface:image.surface,assets:assets)
    }

    init(model: SceneImageModelFile, surface: SceneFile.Surface, assets: SceneDeviceAssets, bareShape: Bool = false) throws {
        self.model = model
        self.surface = surface
        self.bareShape = bareShape
        base = model.material.isEmpty ? [] : try assets.material(model.material).passes.map { .init(material: $0,scope: "") }
        effects = try surface.effects.map { authored in
            let effect = try assets.effect(authored.file)
            let scope = (authored.file as NSString).deletingLastPathComponent
            var steps = [Step]()
            for (index,step) in effect.steps.enumerated() {
                switch step {
                case let .command(name,source,target): steps.append(.command(name,source,target))
                case let .draw(path,target,bindings):
                    let material = try assets.material(path,scope: scope)
                    for var pass in material.passes {
                        if index < authored.passes.count {
                            let patch = authored.passes[index]
                            pass.defaults.combos.merge(patch.combos) { _,v in v }
                            pass.defaults.constants.merge(patch.constants) { _,v in v }
                            if !patch.userTextures.isEmpty { pass.defaults.userTextures = patch.userTextures }
                            for (i,t) in patch.textures.enumerated() where t != nil {
                                while pass.defaults.textures.count <= i { pass.defaults.textures.append(nil) }
                                pass.defaults.textures[i] = t
                            }
                        }
                        steps.append(.draw(.init(material: pass,scope: scope,binds: bindings,target: target)))
                    }
                }
            }
            return .init(authored: authored,targets: effect.targets,steps: steps)
        }
    }

    /// A composing layer works on a surface of its own: the scene drawn so far, and the layers that belong to it.
    var composes: Bool { model.passthrough || surface.passthrough }

    /// Other image layers whose finished picture this layer samples (`_rt_imageLayerComposite_<id>_a`).
    var sampledLayers: Set<Int> {
        var ids = Set<Int>()
        let passes = base + effects.flatMap { $0.steps.compactMap { step -> Pass? in if case .draw(let pass) = step { return pass } else { return nil } } }
        for pass in passes {
            for name in pass.material.defaults.textures + pass.binds.map({ Optional($0.name) }) {
                if let id = name.flatMap(Self.sampledLayer) { ids.insert(id) }
            }
        }
        return ids
    }
    static func sampledLayer(_ name: String) -> Int? {
        let prefix = "_rt_imageLayerComposite_"
        guard name.hasPrefix(prefix) else { return nil }
        return Int(name.dropFirst(prefix.count).prefix { $0 != "_" })
    }

    /// - Parameters:
    ///   - visible: false evaluates the layer without drawing it into the scene (a hidden layer another layer samples).
    ///   - keep: the finished picture stays available to later layers for the rest of the frame.
    ///   - inner: draws the layers that belong to this composing layer, given the surface and the view to draw them with.
    func draw(object: SceneFile.Object, world: simd_float4x4, projection: SceneProjection, canvas: MTLTexture,
              inputs: SceneFrameInputs, frame: SceneFrameEncoder, visible: Bool = true, keep: Bool = false,
              inner: ((MTLTexture,SceneProjection) throws -> Void)? = nil) throws {
        var owned = [MTLTexture](), named = [String:MTLTexture]()
        defer { for texture in owned { frame.pool.recycle(texture) } }
        let fullscreen = model.fullscreen || surface.fullscreen || model.projectLayer
        // A composing layer processes the scene drawn so far. `copybackground` says whether it starts from that
        // picture; on an ordinary image layer the flag changes nothing and the layer blends over the scene.
        let passthrough = composes && surface.copyBackground
        let canvasSize = SIMD2(canvas.width,canvas.height)
        var logical = surface.size ?? SIMD2(model.width ?? 0,model.height ?? 0)
        if fullscreen { logical = projection.canvas }
        if bareShape, logical.x <= 0 || logical.y <= 0 { logical = SIMD2(repeating: projection.canvas.y) }
        if logical.x <= 0 || logical.y <= 0 {
            if let path = base.first?.material.defaults.textures.first ?? nil, !path.hasPrefix("_rt_"),
               let picture = try frame.assets.pictureIfPresent(path) {
                logical = picture.logical
            } else { logical = projection.canvas }
        }
        let maximum = Float(frame.assets.limits.maximumTextureEdge)
        guard logical.x.isFinite, logical.y.isFinite, logical.x > 0, logical.y > 0, max(logical.x,logical.y) <= maximum else {
            throw SceneRuntimeError.budgetExceeded("image layer size")
        }
        let density = min(1,max(Float(canvas.width)/projection.canvas.x,Float(canvas.height)/projection.canvas.y))
        let size = SIMD2(max(1,Int(ceil(logical.x*density))),max(1,Int(ceil(logical.y*density))))
        // Where the layer's quad lands in the scene.
        let shift = projection.shift * object.parallaxDepth
        let align = surface.alignment.lowercased()
        var center = model.cropOffset ?? .zero
        if align.contains("left") { center.x += logical.x/2 }
        if align.contains("right") { center.x -= logical.x/2 }
        if align.contains("top") { center.y -= logical.y/2 }
        if align.contains("bottom") { center.y += logical.y/2 }
        let transform = fullscreen ? matrix_identity_float4x4 : projection.viewProjection * SceneProjection.translation(SIMD3(-shift,0)) * world *
            SceneProjection.translation(SIMD3(center,0)) * SceneProjection.scale(SIMD3(logical/2,1))
        // Effects that look at the scene behind the layer, or at the pointer, place themselves by the layer's own quad.
        let placed = SceneProjection.values(transform), unplaced = SceneProjection.values(simd_inverse(transform))
        func take(_ size: SIMD2<Int>, _ format: MTLPixelFormat) throws -> MTLTexture {
            let t = try frame.pool.take(size,format: format)
            owned.append(t)
            return t
        }
        // The layer's own colour, brightness and opacity belong to its picture, before any effect: light an effect adds on top
        // is not dimmed by them. A base shader that takes no colour leaves them to the final blend.
        let color = inputs.read(surface.color,key: "\(object.id).color",as: SceneField.vector3)
        let alpha = inputs.read(surface.alpha,key: "\(object.id).alpha",as: SceneField.number)
        let bright = inputs.read(surface.brightness,key: "\(object.id).brightness",as: SceneField.number)
        let tint = [color.x*bright,color.y*bright,color.z*bright,alpha]
        var tinted = false
        var previous: MTLTexture?
        func find(_ key: String) throws -> MTLTexture? {
            switch key {
            case "previous","prev": return previous
            case "_rt_FullFrameBuffer", "_rt_FullFrameBufferMultiSampled_EditorCopy": return composes && !passthrough ? nil : canvas
            default:
                if let t = named[key] { return t }
                if let id = Self.sampledLayer(key) { return frame.layerOutput(id) }
                // Implicit downsampled snapshots of the current composition.
                let divisors = ["_rt_HalfFrameBuffer":2,"_rt_QuarterFrameBuffer":4,"_rt_4FrameBuffer":4,"_rt_EighthFrameBuffer":8,"_rt_8FrameBuffer":8]
                if let factor = divisors[key] {
                    let t = try take(SIMD2(max(1,canvasSize.x/factor),max(1,canvasSize.y/factor)),canvas.pixelFormat)
                    try frame.composite(canvas,into: t,clear: true)
                    named[key] = t
                    return t
                }
                return nil
            }
        }
        func render(_ pass: Pass, layerSource: Bool = false) throws {
            var samples = [Int:SceneSample](), combos = pass.material.defaults.combos
            let notes = try frame.assets.samplers(shader: pass.material.shader,scope: pass.scope)
            for (i,path) in pass.material.defaults.resolvingTextures(inputs.properties).enumerated() {
                guard let path, !path.isEmpty else { continue }
                let drawn = path.hasPrefix("_rt_") || path == "previous"
                let picture = drawn ? nil : try frame.assets.pictureIfPresent(path,scope: pass.scope)
                guard drawn || picture != nil else { continue }
                // Giving a sampler a picture turns on the part of the shader that reads it.
                if let name = notes[i]?.combo, combos[name] == nil { combos[name] = 1 }
                if drawn {
                    if let t = try find(path) { samples[i] = .init(target: t,sampler: frame.sampler) }
                } else if let image = picture {
                    var sample = try SceneSample(image: image,time: inputs.time)
                    // The layer's own picture, drawn smaller than it is stored, keeps its edges: it reads no copy smaller
                    // than half a step below the size on screen.
                    if layerSource, i == 0, let levels = image.levels {
                        let shrink = max(image.logical.x/Float(size.x),image.logical.y/Float(size.y))
                        if shrink > 1, let sharp = levels.sampler(upTo: max(0,log2(shrink)-0.5)) { sample.sampler = sharp }
                    }
                    samples[i] = sample
                }
            }
            if samples[0] == nil, let previous { samples[0] = .init(target: previous,sampler: frame.sampler) }
            for b in pass.binds {
                guard let t = try find(b.name) else { throw SceneRuntimeError.missingAsset(b.name) }
                samples[b.index] = .init(target: t,sampler: frame.sampler)
            }
            // A sampler the material leaves unset shows the picture its shader names as the default.
            for (slot,note) in notes where samples[slot] == nil {
                guard let path = note.standard else { continue }
                if path.hasPrefix("_rt_") {
                    if let t = try find(path) { samples[slot] = .init(target: t,sampler: frame.sampler) }
                } else if let image = try? frame.assets.image(path,scope: pass.scope) {
                    samples[slot] = try .init(image: image,time: inputs.time)
                }
            }
            for (slot,sample) in samples {
                if let code = sample.formatCode, combos["TEX\(slot)FORMAT"] == nil { combos["TEX\(slot)FORMAT"] = code }
            }
            let target: MTLTexture
            if let key = pass.target, let t = named[key], !samples.values.contains(where: { $0.texture === t }) { target = t }
            else if let key = pass.target, let t = named[key] { target = try take(SIMD2(t.width,t.height),t.pixelFormat) }
            else { target = try take(size,canvas.pixelFormat) }
            var values = ["g_EffectTextureProjectionMatrix":placed,"g_EffectTextureProjectionMatrixInverse":unplaced,
                          "g_EffectModelViewProjectionMatrix":placed,"g_EffectModelViewProjectionMatrixInverse":unplaced]
            for (name,field) in pass.material.defaults.constants {
                let v = inputs.read(field,key: "\(object.id).\(name)",as: SceneField.numbers)
                values[name] = v
                values[name.lowercased()] = v
            }
            for (key,property) in pass.material.userConstants {
                if let v = inputs.properties[property] {
                    values[key] = SceneField.numbers(.string(v.stringValue))
                }
            }
            let program = try frame.assets.program(shader: pass.material.shader,scope: pass.scope,combos: combos,
                                                  format: target.pixelFormat,blend: layerSource ? "disabled" : pass.material.blending,alpha: pass.material.alphaWriting,
                                                  depth: pass.material.depthTest || pass.material.depthWrite)
            for stage in [program.vertex,program.fragment] {
                for b in stage.bindings where values[b.field.name] == nil {
                    if let alias = b.field.annotation["material"].string { values[b.field.name] = values[alias.lowercased()] }
                }
            }
            if layerSource, [program.vertex,program.fragment].contains(where: { $0.bindings.contains { $0.field.name == "g_Color4" } }) {
                values["g_Color4"] = tint
                tinted = true
            }
            // A composing layer's own pass looks the scene up under the layer, so it needs the layer's real placement;
            // every other pass fills the layer's surface.
            try frame.quad(program,target: target,inputs: samples,clear: true,matrix: layerSource && composes ? transform : matrix_identity_float4x4,
                           values: values,cull: pass.material.cullMode,
                           depthTest: pass.material.depthTest,depthWrite: pass.material.depthWrite)
            if let key = pass.target { named[key] = target } else { previous = target }
        }

        if passthrough { previous = canvas }
        for (index,pass) in base.enumerated() { try render(pass,layerSource: index == 0) }
        // Layers that belong to a composing layer are drawn into its surface before its effects, so the effects reach them.
        // Blended into an empty surface they leave colour that already carries its coverage.
        var gathered = false
        if let inner {
            if let surface = previous, surface !== canvas {
                try inner(surface,projection.inside(transform,size: logical,lean: shift))
                gathered = !passthrough
            } else { try inner(canvas,projection) }
        }
        if let before = memory.time, inputs.time < before { forget(into: frame.pool) }
        memory.time = inputs.time
        for (index,effect) in effects.enumerated() where inputs.read(effect.authored.visible,key: "\(object.id).effect\(index)",as: SceneField.flag) {
            for target in effect.targets {
                guard target.scale.isFinite, target.scale > 0 else { throw SceneRuntimeError.malformed("effect target scale") }
                var w = Float(size.x)/target.scale, h = Float(size.y)/target.scale
                if let fit = target.fit, fit > 0 {
                    let factor = Float(fit)/max(w,h)
                    w *= factor; h *= factor
                }
                guard w.isFinite, h.isFinite, max(w,h) <= maximum else { throw SceneRuntimeError.budgetExceeded("effect target size") }
                let format: MTLPixelFormat
                switch target.format.lowercased() {
                case "rgba_backbuffer": format = canvas.pixelFormat
                case "rgba8888": format = .rgba8Unorm
                case "r16f": format = .r16Float
                case "rg1616f": format = .rg16Float
                case "r8": format = .r8Unorm
                default: throw SceneRuntimeError.unsupported("effect target \(target.format)")
                }
                let extent = SIMD2(max(1,Int(w)),max(1,Int(h)))
                if target.unique {
                    // The effect's own target keeps what the last frame left in it; it starts empty.
                    let key = "\(index).\(target.name)"
                    if let kept = memory.targets[key], kept.width == extent.x, kept.height == extent.y, kept.pixelFormat == format {
                        named[target.name] = kept
                        continue
                    }
                    let tex = try frame.pool.take(extent,format: format)
                    try frame.clear(tex)
                    if let old = memory.targets.updateValue(tex,forKey: key), !memory.targets.values.contains(where: { $0 === old }) {
                        frame.pool.recycle(old)
                    }
                    named[target.name] = tex
                    continue
                }
                let tex = try take(extent,format)
                try frame.clear(tex)
                named[target.name] = tex
            }
            for step in effect.steps {
                switch step {
                case .draw(let pass): try render(pass)
                case let .command(command,source,target):
                    guard let key = target, let t = try find(key), let from = try find(source ?? "previous") else {
                        throw SceneRuntimeError.malformed("effect command targets")
                    }
                    if command == "swap" {
                        named[key] = from
                        if let source, source != "previous" { named[source] = t } else { previous = t }
                    } else if command == "copy" {
                        if from !== t { try frame.composite(from,into: t,clear: true) }
                    } else { throw SceneRuntimeError.unsupported("effect command \(command)") }
                }
            }
            // A swap, or a pass that had to write beside what it read, leaves a name holding another texture: remember that one.
            let own = effect.targets.filter(\.unique)
            if !own.isEmpty {
                let before = own.compactMap { memory.targets["\(index).\($0.name)"] }
                for target in own {
                    guard let now = named[target.name] else { continue }
                    if let at = owned.firstIndex(where: { $0 === now }) { owned.remove(at: at) }
                    memory.targets["\(index).\(target.name)"] = now
                }
                for old in before where !memory.targets.values.contains(where: { $0 === old }) && !owned.contains(where: { $0 === old }) {
                    owned.append(old)
                }
            }
        }
        guard let output = previous, output !== canvas else { return }
        if keep, let index = owned.firstIndex(where: { $0 === output }) {
            owned.remove(at: index)
            frame.keepLayerOutput(output,for: object.id)
        }
        guard visible else { return }
        let finish = tinted ? [1,1,1,1] : tint
        if gathered {
            try frame.composite(output,into: canvas,matrix: transform,blend: "premultiplied",
                                color: [finish[0]*finish[3],finish[1]*finish[3],finish[2]*finish[3],finish[3]])
            return
        }
        let mode = surface.colorBlendMode
        if mode != 0, !composes {
            // The layer mixes with what is behind it by a rule of its own instead of covering it: the rule needs the
            // scene as it stood, and the layer's opacity says how far the mix goes.
            let behind = try take(canvasSize,canvas.pixelFormat)
            try frame.composite(canvas,into: behind,clear: true)
            var picture = output
            if finish != [1,1,1,1] {
                picture = try take(SIMD2(output.width,output.height),output.pixelFormat)
                try frame.composite(output,into: picture,clear: true,color: finish)
            }
            let program = try frame.assets.program(shader: "passthroughblend",combos: ["BLENDMODE":mode,"TRANSFORM":1],
                                                  format: canvas.pixelFormat,blend: "disabled")
            try frame.quad(program,target: canvas,inputs: [0:.init(target: picture,sampler: frame.sampler),1:.init(target: behind,sampler: frame.sampler)],
                           clear: false,matrix: transform)
            return
        }
        try frame.composite(output,into: canvas,matrix: transform,blend: passthrough ? "disabled" : (bareShape || base.first?.material.blending == "additive" ? "additive" : "translucent"),
                            color: finish)
    }
}
