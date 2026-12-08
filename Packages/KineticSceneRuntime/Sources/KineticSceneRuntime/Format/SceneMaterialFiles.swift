import Foundation

/// A material file: the passes a surface is drawn with. Each pass names a shader program, how its output
/// meets what is already there, and the program's default textures, switches and constants.
struct SceneMaterialFile: Sendable, Equatable {
    struct Pass: Sendable, Equatable {
        var shader: String
        /// `normal`, `translucent`, `additive`, `disabled` … as written; the renderer maps it to a blend state.
        var blending = "normal"
        var cullMode = "nocull"
        var depthTest = false
        var depthWrite = false
        var alphaWriting = true
        /// Textures, switches and constants the material gives its shader; a scene effect may override them.
        var defaults = SceneFile.PassOverride()
        /// Constant name → user property that feeds it (`usershadervalues`).
        var userConstants: [String: String] = [:]
    }
    var passes: [Pass]

    static func read(_ data: Data, limits: SceneLimits = .init()) throws -> SceneMaterialFile {
        let json = try SceneJSON.parse(data, limits: limits)
        guard let list = json["passes"].array, list.count <= 64 else { throw SceneRuntimeError.malformed("material passes") }
        return SceneMaterialFile(passes: try list.map { entry in
            guard let shader = entry["shader"].string, !shader.isEmpty else { throw SceneRuntimeError.malformed("material shader") }
            var pass = Pass(shader: shader, defaults: SceneFile.passOverride(entry))
            if let value = entry["blending"].string { pass.blending = value.lowercased() }
            if let value = (entry["cullmode"].string ?? entry["culling"].string) { pass.cullMode = value.lowercased() }
            if let value = entry["depthtest"].string { pass.depthTest = value.lowercased() == "enabled" }
            if let value = entry["depthwrite"].string { pass.depthWrite = value.lowercased() == "enabled" }
            if let value = entry["alphawriting"].string { pass.alphaWriting = value.lowercased() != "disabled" }
            for (name, property) in entry["usershadervalues"].object ?? [:] {
                if let property = property.string, !property.isEmpty { pass.userConstants[name] = property }
            }
            return pass
        })
    }
}

/// An image layer's model file: the material it is drawn with and how the layer takes its size.
struct SceneImageModelFile: Sendable, Equatable {
    var material: String
    /// The layer takes the size of the material's first texture.
    var autosize = false
    var noPadding = false
    /// The layer draws nothing itself and only gives its effects a surface of the layer's size.
    var solidLayer = false
    /// The layer shows what is behind it, so its effects process the scene drawn so far.
    var passthrough = false
    var fullscreen = false
    var projectLayer = false
    var width: Float?
    var height: Float?
    var cropOffset: SIMD2<Float>?
    /// Puppet mesh and skeleton, when the image is a puppet.
    var puppet: String?

    static func read(_ data: Data, limits: SceneLimits = .init()) throws -> SceneImageModelFile {
        let json = try SceneJSON.parse(data, limits: limits)
        guard let material = json["material"].string, !material.isEmpty else { throw SceneRuntimeError.malformed("model material") }
        var model = SceneImageModelFile(material: material)
        if let value = SceneField.flag(json["autosize"]) { model.autosize = value }
        if let value = SceneField.flag(json["nopadding"]) { model.noPadding = value }
        if let value = SceneField.flag(json["solidlayer"]) { model.solidLayer = value }
        if let value = SceneField.flag(json["passthrough"]) { model.passthrough = value }
        if let value = SceneField.flag(json["fullscreen"]) { model.fullscreen = value }
        if let value = SceneField.flag(json["projectlayer"]) { model.projectLayer = value }
        model.width = SceneField.number(json["width"]).flatMap { $0 > 0 ? $0 : nil }
        model.height = SceneField.number(json["height"]).flatMap { $0 > 0 ? $0 : nil }
        model.cropOffset = SceneField.vector2(json["cropoffset"])
        model.puppet = json["puppet"].string.flatMap { $0.isEmpty ? nil : $0 }
        return model
    }
}

/// An effect file: the off-screen targets the effect needs and the passes that fill them. A pass reads the
/// layer so far (`previous`) or named targets through `bind`, and writes the layer or its `target`.
struct SceneEffectFile: Sendable, Equatable {
    struct Target: Sendable, Equatable {
        var name: String
        /// Size divisor relative to the layer (2 = half size).
        var scale: Float = 1
        var format = "rgba8888"
        var fit: Int?
        var unique = false
    }
    struct Binding: Sendable, Equatable {
        var name: String
        var index: Int
    }
    enum Step: Sendable, Equatable {
        /// Draw with a material into `target`, or into the layer when nil.
        case draw(material: String, target: String?, bindings: [Binding])
        /// Copy `source` into `target` (`copy`) or exchange the two (`swap`).
        case command(name: String, source: String?, target: String?)
    }
    var name: String
    var targets: [Target] = []
    var steps: [Step] = []
    var dependencies: [String] = []

    static func read(_ data: Data, limits: SceneLimits = .init()) throws -> SceneEffectFile {
        let json = try SceneJSON.parse(data, limits: limits)
        guard let list = json["passes"].array, list.count <= 64 else { throw SceneRuntimeError.malformed("effect passes") }
        var effect = SceneEffectFile(name: json["name"].string ?? "")
        for entry in json["fbos"].array ?? [] {
            guard let name = entry["name"].string, !name.isEmpty else { throw SceneRuntimeError.malformed("effect target name") }
            var target = Target(name: name)
            if let scale = SceneField.number(entry["scale"]), scale > 0 { target.scale = scale }
            if let format = entry["format"].string { target.format = format.lowercased() }
            target.fit = SceneField.integer(entry["fit"])
            if let unique = SceneField.flag(entry["unique"]) { target.unique = unique }
            effect.targets.append(target)
        }
        guard effect.targets.count <= 32 else { throw SceneRuntimeError.budgetExceeded("effect targets") }
        for entry in list {
            let target = entry["target"].string.flatMap { $0.isEmpty ? nil : $0 }
            if let command = entry["command"].string {
                effect.steps.append(.command(name: command.lowercased(), source: entry["source"].string, target: target))
                continue
            }
            guard let material = entry["material"].string, !material.isEmpty else { throw SceneRuntimeError.malformed("effect pass material") }
            let bindings: [Binding] = (entry["bind"].array ?? []).compactMap { bind in
                guard let name = bind["name"].string, let index = SceneField.integer(bind["index"]), (0..<16).contains(index) else { return nil }
                return Binding(name: name, index: index)
            }
            effect.steps.append(.draw(material: material, target: target, bindings: bindings))
        }
        effect.dependencies = (json["dependencies"].array ?? []).compactMap(\.string)
        return effect
    }
}
