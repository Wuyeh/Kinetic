import Foundation
import simd

/// A user property a scene value follows, as written in the scene: either just the property's name or a
/// name with the option value that switches a boolean on.
struct SceneUserBinding: Sendable, Equatable {
    let property: String
    let condition: String?
}

/// SceneScript attached to one value.
struct SceneValueScript: Sendable, Equatable {
    let source: String
    let properties: [String: SceneJSON]
}

/// One value of a scene file together with the ways it can change while the scene runs: a user property,
/// a script, a keyframe timeline (kept as written until something plays it).
struct SceneAuthored<Value: Sendable & Equatable>: Sendable, Equatable {
    var value: Value
    var user: SceneUserBinding?
    var script: SceneValueScript?
    var timeline: SceneJSON?
    var isConstant: Bool { user == nil && script == nil && timeline == nil }

    init(_ value: Value, user: SceneUserBinding? = nil, script: SceneValueScript? = nil, timeline: SceneJSON? = nil) {
        self.value = value; self.user = user; self.script = script; self.timeline = timeline
    }
}

/// The typed content of `scene.json`. Reading is forgiving in the way Wallpaper Engine's own files need:
/// numbers may be written as text, vectors as "x y z", flags as numbers, and a value the reader cannot use
/// falls back to the engine default instead of failing the scene. Structure that cannot be recovered
/// (no object list, an object that is not an object) is an error.
struct SceneFile: Sendable {
    enum Projection: Sendable, Equatable {
        /// A flat canvas of this size in scene units.
        case orthographic(width: Float, height: Float)
        /// The canvas follows the display's shape.
        case orthographicAutomatic
        case perspective
    }

    struct Bloom: Sendable, Equatable {
        var enabled = SceneAuthored(false)
        var strength = SceneAuthored<Float>(2)
        var threshold = SceneAuthored<Float>(0.65)
        var tint = SceneAuthored(SIMD3<Float>(1, 1, 1))
        var hdrFeather: Float = 0.1
        var hdrIterations = 8
        var hdrScatter: Float = 1.619
        var hdrStrength: Float = 2
        var hdrThreshold: Float = 1
    }

    struct General: Sendable, Equatable {
        var projection = Projection.orthographic(width: 1920, height: 1080)
        var clearColor = SceneAuthored(SIMD3<Float>(0.7, 0.7, 0.7))
        var clearEnabled = true
        var ambientColor = SceneAuthored(SIMD3<Float>(0.3, 0.3, 0.3))
        var skylightColor = SceneAuthored(SIMD3<Float>(0.3, 0.3, 0.3))
        var bloom = Bloom()
        var hdr = false
        var cameraFade = true
        var parallax = SceneAuthored(false)
        var parallaxAmount = SceneAuthored<Float>(0.5)
        var parallaxDelay = SceneAuthored<Float>(0.1)
        var parallaxMouseInfluence = SceneAuthored<Float>(0)
        var shake = SceneAuthored(false)
        var shakeAmplitude = SceneAuthored<Float>(0.5)
        var shakeRoughness = SceneAuthored<Float>(1)
        var shakeSpeed = SceneAuthored<Float>(3)
        var fieldOfView = SceneAuthored<Float>(50)
        var perspectiveOverrideFieldOfView: Float?
        var nearZ = SceneAuthored<Float>(0.01)
        var farZ = SceneAuthored<Float>(10_000)
        var zoom = SceneAuthored<Float>(1)
        var gravityDirection = SIMD3<Float>(0, -1, 0)
        var gravityStrength: Float = 1
        var windEnabled = false
        var windDirection = SIMD3<Float>(0.707, 0.707, 0)
        var windStrength: Float = 1
    }

    struct Camera: Sendable, Equatable {
        var center = SIMD3<Float>(0, 0, 0)
        var eye = SIMD3<Float>(0, 0, 1)
        var up = SIMD3<Float>(0, 1, 0)
    }

    /// What a pass of an effect (or of a layer's own material) overrides in the material it draws with.
    struct PassOverride: Sendable, Equatable {
        var id: Int?
        /// Texture slots in order; nil leaves the material's own texture in that slot.
        var textures: [String?] = []
        var userTextures: [SceneJSON] = []
        func resolvingTextures(_ properties: [String:ScenePropertyValue]) -> [String?] {
            var result = textures
            for (slot,source) in userTextures.enumerated() {
                guard let name = source.string ?? source["name"].string, case .string(let path) = properties[name], !path.isEmpty else { continue }
                if slot >= result.count { result += Array(repeating:nil,count:slot-result.count+1) }
                result[slot] = path
            }
            return result
        }
        var combos: [String: Int] = [:]
        var constants: [String: SceneAuthored<[Float]>] = [:]
    }

    struct Effect: Sendable, Equatable {
        var id: Int?
        var name: String
        var file: String
        var visible = SceneAuthored(true)
        var passes: [PassOverride] = []
    }

    struct AnimationLayer: Sendable, Equatable {
        var id: Int?
        var animation: Int
        var name: String
        var rate: Float = 1
        var blend: Float = 1
        var additive = false
        var visible = SceneAuthored(true)
    }

    /// Fields shared by everything that draws a textured surface: image, text and model layers.
    struct Surface: Sendable, Equatable {
        var size: SIMD2<Float>?
        var color = SceneAuthored(SIMD3<Float>(1, 1, 1))
        var alpha = SceneAuthored<Float>(1)
        var brightness = SceneAuthored<Float>(1)
        var colorBlendMode = 0
        var alignment = "center"
        /// Only meaningful for a layer that composes the scene behind it: start from that picture (the default) or from nothing.
        var copyBackground = true
        var passthrough = false
        var perspective = false
        var fullscreen = false
        var autosize = false
        var noPadding = false
        var effects: [Effect] = []
        var animationLayers: [AnimationLayer] = []
    }

    struct Image: Sendable, Equatable {
        var model: String
        var surface = Surface()
    }

    struct Text: Sendable, Equatable {
        var text = SceneAuthored("")
        var font = ""
        var pointSize = SceneAuthored<Float>(32)
        var horizontalAlign = "center"
        var verticalAlign = "center"
        var padding: Float = 0
        var backgroundColor = SIMD3<Float>(0, 0, 0)
        var opaqueBackground = false
        var limitRows = false
        var maximumRows = 0
        var limitWidth = false
        var maximumWidth: Float = 0
        var ellipsis = false
        var anchor = "none"
        var surface = Surface()
    }

    struct Particle: Sendable, Equatable {
        var system: String
        /// Per-instance multipliers and replacements keyed as written (`count`, `size`, `speed`, `colorn` …).
        var overrides: [String: SceneAuthored<[Float]>] = [:]
    }

    struct Sound: Sendable, Equatable {
        var files: [String]
        var volume = SceneAuthored<Float>(1)
        var playbackMode = "loop"
        var minimumTime: Float = 0
        var maximumTime: Float = 0
        var startSilent = false
    }

    struct Light: Sendable, Equatable {
        var kind: String
        var color = SceneAuthored(SIMD3<Float>(1, 1, 1))
        var intensity = SceneAuthored<Float>(1)
        var radius = SceneAuthored<Float>(100)
        var exponent: Float = 1
        var castsShadow = false
    }

    struct Model: Sendable, Equatable {
        var file: String
        var surface = Surface()
    }

    enum Content: Sendable, Equatable {
        case image(Image), text(Text), particle(Particle), sound(Sound), light(Light), model(Model)
        /// An object with nothing to draw; it only positions its children.
        case group
    }

    struct Object: Sendable {
        var id: Int
        var name: String
        var parent: Int?
        /// Name of the puppet attachment point this object rides on, when it has one.
        var attachment: String?
        var origin = SceneAuthored(SIMD3<Float>(0, 0, 0))
        var scale = SceneAuthored(SIMD3<Float>(1, 1, 1))
        var angles = SceneAuthored(SIMD3<Float>(0, 0, 0))
        var visible = SceneAuthored(true)
        var parallaxDepth = SIMD2<Float>(1, 1)
        var locksTransforms = false
        var dependencies: [Int] = []
        var content: Content
        /// The object as written, for fields this model does not name.
        var source: SceneJSON
    }

    var general = General()
    /// The `general` block as written, for scripts that read the scene's settings.
    var generalSource: SceneJSON = .null
    var camera = Camera()
    var objects: [Object] = []

    static func read(_ data: Data, limits: SceneLimits = .init()) throws -> SceneFile {
        try SceneFile(json: SceneJSON.parse(data, limits: limits), limits: limits)
    }

    init(json: SceneJSON, limits: SceneLimits = .init()) throws {
        guard json.object != nil, let list = json["objects"].array else { throw SceneRuntimeError.malformed("scene objects") }
        guard list.count <= limits.maximumObjects else { throw SceneRuntimeError.budgetExceeded("scene objects") }
        general = Self.general(json["general"])
        generalSource = json["general"]
        let view = json["camera"]
        camera = Camera(center: SceneField.vector3(view["center"]) ?? SIMD3(0, 0, 0), eye: SceneField.vector3(view["eye"]) ?? SIMD3(0, 0, 1),
                        up: SceneField.vector3(view["up"]) ?? SIMD3(0, 1, 0))
        var used = Set<Int>(), generated = -1
        for entry in list {
            guard entry.object != nil else { throw SceneRuntimeError.malformed("scene object") }
            var id = SceneField.integer(entry["id"]) ?? generated
            // Wallpaper Engine tolerates a missing or repeated id; give such an object one nothing can refer to.
            while !used.insert(id).inserted { generated -= 1; id = generated }
            objects.append(Self.object(entry, id: id))
        }
    }

    // MARK: - Sections

    private static func general(_ json: SceneJSON) -> General {
        var general = General()
        let projection = json["orthogonalprojection"]
        if json.object?["orthogonalprojection"] != nil, projection == .null {
            general.projection = .perspective
        } else if SceneField.flag(projection["auto"]) == true {
            general.projection = .orthographicAutomatic
        } else if let width = SceneField.number(projection["width"]), let height = SceneField.number(projection["height"]), width > 0, height > 0 {
            general.projection = .orthographic(width: width, height: height)
        }
        SceneField.set(&general.clearColor, json["clearcolor"], SceneField.vector3)
        if let enabled = SceneField.flag(json["clearenabled"]) { general.clearEnabled = enabled }
        SceneField.set(&general.ambientColor, json["ambientcolor"], SceneField.vector3)
        SceneField.set(&general.skylightColor, json["skylightcolor"], SceneField.vector3)
        SceneField.set(&general.bloom.enabled, json["bloom"], SceneField.flag)
        SceneField.set(&general.bloom.strength, json["bloomstrength"], SceneField.number)
        SceneField.set(&general.bloom.threshold, json["bloomthreshold"], SceneField.number)
        SceneField.set(&general.bloom.tint, json["bloomtint"], SceneField.vector3)
        if let value = SceneField.number(json["bloomhdrfeather"]) { general.bloom.hdrFeather = value }
        if let value = SceneField.integer(json["bloomhdriterations"]) { general.bloom.hdrIterations = min(max(value, 1), 16) }
        if let value = SceneField.number(json["bloomhdrscatter"]) { general.bloom.hdrScatter = value }
        if let value = SceneField.number(json["bloomhdrstrength"]) { general.bloom.hdrStrength = value }
        if let value = SceneField.number(json["bloomhdrthreshold"]) { general.bloom.hdrThreshold = value }
        if let value = SceneField.flag(json["hdr"]) { general.hdr = value }
        if let value = SceneField.flag(json["camerafade"]) { general.cameraFade = value }
        SceneField.set(&general.parallax, json["cameraparallax"], SceneField.flag)
        SceneField.set(&general.parallaxAmount, json["cameraparallaxamount"], SceneField.number)
        SceneField.set(&general.parallaxDelay, json["cameraparallaxdelay"], SceneField.number)
        SceneField.set(&general.parallaxMouseInfluence, json["cameraparallaxmouseinfluence"], SceneField.number)
        SceneField.set(&general.shake, json["camerashake"], SceneField.flag)
        SceneField.set(&general.shakeAmplitude, json["camerashakeamplitude"], SceneField.number)
        SceneField.set(&general.shakeRoughness, json["camerashakeroughness"], SceneField.number)
        SceneField.set(&general.shakeSpeed, json["camerashakespeed"], SceneField.number)
        SceneField.set(&general.fieldOfView, json["fov"], SceneField.number)
        general.perspectiveOverrideFieldOfView = SceneField.number(json["perspectiveoverridefov"])
        SceneField.set(&general.nearZ, json["nearz"], SceneField.number)
        SceneField.set(&general.farZ, json["farz"], SceneField.number)
        SceneField.set(&general.zoom, json["zoom"], SceneField.number)
        if let value = SceneField.vector3(json["gravitydirection"]) { general.gravityDirection = value }
        if let value = SceneField.number(json["gravitystrength"]) { general.gravityStrength = value }
        if let value = SceneField.flag(json["windenabled"]) { general.windEnabled = value }
        if let value = SceneField.vector3(json["winddirection"]) { general.windDirection = value }
        if let value = SceneField.number(json["windstrength"]) { general.windStrength = value }
        return general
    }

    static func object(_ json: SceneJSON, id: Int) -> Object {
        var object = Object(id: id, name: SceneField.text(json["name"]) ?? "", content: content(json), source: json)
        object.parent = SceneField.integer(json["parent"])
        object.attachment = SceneField.text(json["attachment"])
        SceneField.set(&object.origin, json["origin"], SceneField.vector3)
        SceneField.set(&object.scale, json["scale"], SceneField.vector3)
        SceneField.set(&object.angles, json["angles"], SceneField.vector3)
        SceneField.set(&object.visible, json["visible"], SceneField.flag)
        if let depth = SceneField.vector2(json["parallaxDepth"]) { object.parallaxDepth = depth }
        if let locked = SceneField.flag(json["locktransforms"]) { object.locksTransforms = locked }
        object.dependencies = (json["dependencies"].array ?? []).compactMap { SceneField.integer($0) ?? SceneField.integer($0["id"]) }
        return object
    }

    /// The first field that names something decides the kind; editor files list every kind's key with null.
    private static func content(_ json: SceneJSON) -> Content {
        if let system = SceneField.text(json["particle"]), !system.isEmpty {
            var particle = Particle(system: system)
            for (key, value) in json["instanceoverride"].object ?? [:] where key != "id" {
                var entry = SceneAuthored<[Float]>([])
                SceneField.set(&entry, value, SceneField.numbers)
                if !entry.value.isEmpty || !entry.isConstant { particle.overrides[key] = entry }
            }
            return .particle(particle)
        }
        if let model = SceneField.text(json["image"]), !model.isEmpty {
            return .image(Image(model: model, surface: surface(json)))
        }
        if json.object?["text"] != nil, json["text"] != .null {
            var text = Text(surface: surface(json))
            SceneField.set(&text.text, json["text"], SceneField.text)
            text.font = SceneField.text(json["font"]) ?? ""
            SceneField.set(&text.pointSize, json["pointsize"], SceneField.number)
            if let value = SceneField.text(json["horizontalalign"]) { text.horizontalAlign = value }
            if let value = SceneField.text(json["verticalalign"]) { text.verticalAlign = value }
            if let value = SceneField.number(json["padding"]) { text.padding = value }
            if let value = SceneField.vector3(json["backgroundcolor"]) { text.backgroundColor = value }
            if let value = SceneField.flag(json["opaquebackground"]) { text.opaqueBackground = value }
            if let value = SceneField.flag(json["limitrows"]) { text.limitRows = value }
            if let value = SceneField.integer(json["maxrows"]) { text.maximumRows = value }
            if let value = SceneField.flag(json["limitwidth"]) { text.limitWidth = value }
            if let value = SceneField.number(json["maxwidth"]) { text.maximumWidth = value }
            if let value = SceneField.flag(json["limituseellipsis"]) { text.ellipsis = value }
            if let value = SceneField.text(json["anchor"]) { text.anchor = value }
            return .text(text)
        }
        if let files = json["sound"].array {
            var sound = Sound(files: files.compactMap(SceneField.text))
            SceneField.set(&sound.volume, json["volume"], SceneField.number)
            if let value = SceneField.text(json["playbackmode"]) { sound.playbackMode = value }
            if let value = SceneField.number(json["mintime"]) { sound.minimumTime = value }
            if let value = SceneField.number(json["maxtime"]) { sound.maximumTime = value }
            if let value = SceneField.flag(json["startsilent"]) { sound.startSilent = value }
            return .sound(sound)
        }
        if let kind = SceneField.text(json["light"]), !kind.isEmpty {
            var light = Light(kind: kind)
            SceneField.set(&light.color, json["color"], SceneField.vector3)
            SceneField.set(&light.intensity, json["intensity"], SceneField.number)
            SceneField.set(&light.radius, json["radius"], SceneField.number)
            if let value = SceneField.number(json["exponent"]) { light.exponent = value }
            if let value = SceneField.flag(json["castshadow"]) { light.castsShadow = value }
            return .light(light)
        }
        if let file = SceneField.text(json["model"]), !file.isEmpty {
            return .model(Model(file: file, surface: surface(json)))
        }
        return .group
    }

    static func surface(_ json: SceneJSON) -> Surface {
        var surface = Surface()
        surface.size = SceneField.vector2(json["size"]).flatMap { $0.x > 0 && $0.y > 0 ? $0 : nil }
        SceneField.set(&surface.color, json["color"], SceneField.vector3)
        SceneField.set(&surface.alpha, json["alpha"], SceneField.number)
        SceneField.set(&surface.brightness, json["brightness"], SceneField.number)
        if let value = SceneField.integer(json["colorBlendMode"]) { surface.colorBlendMode = value }
        if let value = SceneField.text(json["alignment"]) { surface.alignment = value }
        if let value = SceneField.flag(json["copybackground"]) { surface.copyBackground = value }
        if let value = SceneField.flag(json["config"]["passthrough"]) { surface.passthrough = value }
        if let value = SceneField.flag(json["perspective"]) { surface.perspective = value }
        if let value = SceneField.flag(json["fullscreen"]) { surface.fullscreen = value }
        if let value = SceneField.flag(json["autosize"]) { surface.autosize = value }
        if let value = SceneField.flag(json["nopadding"]) { surface.noPadding = value }
        surface.effects = (json["effects"].array ?? []).compactMap(effect)
        surface.animationLayers = (json["animationlayers"].array ?? []).compactMap { layer in
            guard let animation = SceneField.integer(layer["animation"]) else { return nil }
            var result = AnimationLayer(id: SceneField.integer(layer["id"]), animation: animation, name: SceneField.text(layer["name"]) ?? "")
            if let value = SceneField.number(layer["rate"]) { result.rate = value }
            if let value = SceneField.number(layer["blend"]) { result.blend = value }
            if let value = SceneField.flag(layer["additive"]) { result.additive = value }
            SceneField.set(&result.visible, layer["visible"], SceneField.flag)
            return result
        }
        return surface
    }

    private static func effect(_ json: SceneJSON) -> Effect? {
        guard let file = SceneField.text(json["file"]), !file.isEmpty else { return nil }
        var effect = Effect(id: SceneField.integer(json["id"]), name: SceneField.text(json["name"]) ?? "", file: file)
        SceneField.set(&effect.visible, json["visible"], SceneField.flag)
        effect.passes = (json["passes"].array ?? []).map(passOverride)
        return effect
    }

    static func passOverride(_ json: SceneJSON) -> PassOverride {
        var pass = PassOverride(id: SceneField.integer(json["id"]))
        pass.textures = (json["textures"].array ?? []).map { SceneField.text($0).flatMap { $0.isEmpty ? nil : $0 } }
        pass.userTextures = json["usertextures"].array ?? []
        for (name, value) in json["combos"].object ?? [:] {
            if let number = SceneField.integer(value) { pass.combos[name] = number }
        }
        for (name, value) in json["constantshadervalues"].object ?? [:] {
            var entry = SceneAuthored<[Float]>([])
            SceneField.set(&entry, value, SceneField.numbers)
            if !entry.value.isEmpty || !entry.isConstant { pass.constants[name] = entry }
        }
        return pass
    }
}

/// Readers for single scene values in the loose forms Wallpaper Engine writes them.
enum SceneField {
    static func number(_ json: SceneJSON) -> Float? {
        switch json {
        case .number(let value):
            let single = Float(value)
            return single.isFinite ? single : nil
        case .bool(let value): return value ? 1 : 0
        case .string(let text):
            guard let value = Float(text.trimmingCharacters(in: .whitespaces)), value.isFinite else { return nil }
            return value
        default: return nil
        }
    }

    static func integer(_ json: SceneJSON) -> Int? {
        guard let value = number(json), abs(value) < 2_147_483_648 else { return nil }
        if case .number(let exact) = json { return Int(exact.rounded(.towardZero)) }
        return Int(value)
    }

    static func flag(_ json: SceneJSON) -> Bool? {
        switch json {
        case .bool(let value): return value
        case .number(let value): return value != 0
        case .string(let text):
            switch text.lowercased() {
            case "true", "1": return true
            case "false", "0": return false
            default: return nil
            }
        default: return nil
        }
    }

    static func text(_ json: SceneJSON) -> String? { json.string }

    /// One to sixteen numbers from a number, a flag, an array or blank-separated text.
    static func numbers(_ json: SceneJSON) -> [Float]? {
        switch json {
        case .number, .bool: return number(json).map { [$0] }
        case .array(let items):
            let values = items.compactMap(number)
            return values.count == items.count && (1...16).contains(values.count) ? values : nil
        case .string(let text):
            let parts = text.split(whereSeparator: \.isWhitespace)
            let values = parts.compactMap { Float($0) }.filter(\.isFinite)
            return values.count == parts.count && (1...16).contains(values.count) ? values : nil
        default: return nil
        }
    }

    static func vector2(_ json: SceneJSON) -> SIMD2<Float>? {
        guard let values = numbers(json) else { return nil }
        return values.count >= 2 ? SIMD2(values[0], values[1]) : SIMD2(values[0], values[0])
    }

    static func vector3(_ json: SceneJSON) -> SIMD3<Float>? {
        guard let values = numbers(json) else { return nil }
        switch values.count {
        case 1: return SIMD3(repeating: values[0])
        case 2: return SIMD3(values[0], values[1], 0)
        default: return SIMD3(values[0], values[1], values[2])
        }
    }

    /// Reads a plain value or an envelope — `{"value": …, "user": …, "script": …, "animation": …}` — into `target`.
    /// A part that is missing or unusable leaves what `target` already holds.
    static func set<Value>(_ target: inout SceneAuthored<Value>, _ json: SceneJSON, _ read: (SceneJSON) -> Value?) {
        guard let fields = json.object, fields.keys.contains(where: { ["value", "user", "script", "animation"].contains($0) }) else {
            if let value = read(json) { target.value = value }
            return
        }
        if let value = read(json["value"]) { target.value = value }
        if let name = json["user"].string, !name.isEmpty {
            target.user = SceneUserBinding(property: name, condition: nil)
        } else if let name = json["user"]["name"].string, !name.isEmpty {
            let condition = json["user"]["condition"]
            target.user = SceneUserBinding(property: name, condition: condition.string ?? condition.number.map { number in
                Int64(exactly: number).map(String.init) ?? String(number)
            })
        }
        if let source = json["script"].string, !source.isEmpty {
            target.script = SceneValueScript(source: source, properties: json["scriptproperties"].object ?? [:])
        }
        if json["animation"].object != nil { target.timeline = json["animation"] }
    }
}
