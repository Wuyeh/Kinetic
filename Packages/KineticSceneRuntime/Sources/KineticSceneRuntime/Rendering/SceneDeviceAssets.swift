import Foundation
import Metal

final class SceneDeviceAssets {
    let device: MTLDevice
    let limits: SceneLimits
    let resolver: SceneAssetResolver
    private(set) var residentBytes = 0
    var trimIdleTargets: (() -> Void)?
    private var meshBytes = [ObjectIdentifier:Int]()
    private var images = [String: SceneGPUTexture]()
    private var programs = [ProgramKey: SceneSurfaceProgram]()
    private var stageCache = [StageKey: SceneShaderMetal]()
    private var namedMaterials = [String: SceneMaterialFile]()
    private var namedEffects = [String: SceneEffectFile]()
    private var samplerNotes = [String: [Int: SamplerNote]]()
    private struct StageKey: Hashable { let path: String, scope: String, combos: [String: Int] }
    private struct ProgramKey: Hashable { let stage: StageKey, format: UInt, blend: String, alpha: Bool, depth: Bool }

    init(device: MTLDevice, resolver: SceneAssetResolver) {
        self.device = device
        self.resolver = resolver
        limits = resolver.limits
    }

    func read(_ name: String, scope: String, maximum: Int) throws -> Data {
        do { return try resolver.read(name, maximumBytes: maximum) }
        // A file of another Workshop item is named in full; only the scene's own names are tried beside the effect.
        catch SceneRuntimeError.missingAsset where !scope.isEmpty && (try? ScenePath.located(name).item) == nil {
            do { return try resolver.read(scope + "/" + name, maximumBytes: maximum) }
            catch SceneRuntimeError.missingAsset { throw SceneRuntimeError.missingAsset(name) }
        }
    }

    func material(_ name: String, scope: String = "") throws -> SceneMaterialFile {
        let key = scope + ":" + name
        if let m = namedMaterials[key] { return m }
        let material = try SceneMaterialFile.read(read(name, scope: scope, maximum: limits.maximumJSONBytes), limits: limits)
        namedMaterials[key] = material
        return material
    }

    func effect(_ name: String) throws -> SceneEffectFile {
        if let e = namedEffects[name] { return e }
        let effect = try SceneEffectFile.read(resolver.read(name, maximumBytes: limits.maximumJSONBytes), limits: limits)
        namedEffects[name] = effect
        return effect
    }

    func image(_ name: String, scope: String = "") throws -> SceneGPUTexture {
        let key = scope + ":" + name
        if let cached = images[key] { return cached }
        let (item, path) = try ScenePath.located(name)
        var candidates = [path]
        if !path.hasPrefix("materials/") { candidates.append("materials/" + path) }
        if (path as NSString).pathExtension.isEmpty { candidates = candidates.map { $0 + ".tex" } + candidates }
        if let item {
            // An item that is not on this Mac is reported by its ID, not as one missing picture.
            guard resolver.holds(item: item) else { throw SceneRuntimeError.missingAsset(KineticSceneRuntime.missingDependencyDetail(item)) }
            candidates = candidates.map { "../\(item)/" + $0 }
        }
        for candidate in candidates {
            let bytes: Data
            do { bytes = try read(candidate, scope: scope, maximum: limits.maximumAssetBytes) }
            catch SceneRuntimeError.missingAsset { continue }
            let image: SceneGPUTexture
            let previous = residentBytes
            do { image = try SceneGPUTexture.upload(bytes,device:device,limits:limits,available:limits.maximumResidentBytes-residentBytes) }
            catch SceneRuntimeError.budgetExceeded(let reason) {
                trimIdleTargets?()
                guard residentBytes < previous else { throw SceneRuntimeError.budgetExceeded(reason) }
                image = try SceneGPUTexture.upload(bytes,device:device,limits:limits,available:limits.maximumResidentBytes-residentBytes)
            }
            catch SceneRuntimeError.malformed(let reason) { throw SceneRuntimeError.malformed("\(reason) (\(candidate))") }
            catch SceneRuntimeError.unsupported(let reason) { throw SceneRuntimeError.unsupported("\(reason) (\(candidate))") }
            residentBytes += image.bytes
            images[key] = image
            return image
        }
        throw SceneRuntimeError.missingAsset(path)
    }

    /// A picture the files name but do not bring leaves its sampler empty, as if the material had named none: the rest of
    /// the scene still shows. A Workshop item that is missing as a whole is still an error.
    func pictureIfPresent(_ name: String, scope: String = "") throws -> SceneGPUTexture? {
        do { return try image(name, scope: scope) }
        catch SceneRuntimeError.missingAsset(let detail) where KineticSceneRuntime.missingDependencyID(inDetail: detail) == nil { return nil }
    }

    func account(_ resource: SceneMeshResource) throws {
        let id = ObjectIdentifier(resource), size = resource.residentSize, previous = meshBytes[id] ?? 0
        if size > previous { try charge(size-previous); meshBytes[id] = size }
    }

    func clear() {
        images.removeAll(); programs.removeAll(); stageCache.removeAll(); namedMaterials.removeAll(); namedEffects.removeAll()
        samplerNotes.removeAll()
        meshBytes.removeAll(); residentBytes = 0
    }

    func charge(_ bytes: Int) throws {
        guard bytes >= 0, bytes <= limits.maximumResidentBytes - residentBytes else { throw SceneRuntimeError.budgetExceeded("scene device memory") }
        residentBytes += bytes
    }
    func release(_ bytes: Int) { residentBytes -= bytes }

    struct SamplerNote {
        /// Turned on when the sampler is given a picture, for example a mask that is only read once one is painted.
        var combo: String?
        /// The picture the sampler shows when the material gives it none, such as a noise or gradient map.
        var standard: String?
    }
    /// What a shader says, in the note after each sampler's declaration, about the picture that sampler takes. By texture slot.
    func samplers(shader: String, scope: String = "") throws -> [Int: SamplerNote] {
        let path = try ScenePath.canonical(shader), key = scope + ":" + path
        if let known = samplerNotes[key] { return known }
        var found = [Int: SamplerNote]()
        for ext in ["vert","frag"] {
            guard let bytes = try? read("shaders/" + path + "." + ext, scope: scope, maximum: limits.maximumShaderBytes) else { continue }
            for line in String(decoding: bytes, as: UTF8.self).split(whereSeparator: \.isNewline) {
                guard let declaration = line.range(of: "g_Texture"), line[..<declaration.lowerBound].contains("sampler"),
                      let remark = line.range(of: "//"), remark.lowerBound > declaration.upperBound,
                      let slot = Int(line[declaration.upperBound...].prefix(while: \.isNumber)), (0..<16).contains(slot),
                      let brace = line[remark.upperBound...].firstIndex(of: "{"),
                      let json = try? SceneJSON.parse(Data(line[brace...].utf8), limits: limits) else { continue }
                var note = found[slot] ?? SamplerNote()
                if let combo = json["combo"].string, !combo.isEmpty { note.combo = combo }
                if let standard = json["default"].string, !standard.isEmpty { note.standard = standard }
                found[slot] = note
            }
        }
        samplerNotes[key] = found
        return found
    }

    func program(shader: String, scope: String = "", combos: [String: Int], format: MTLPixelFormat, blend: String,
                 alpha: Bool = true, depth: Bool = false) throws -> SceneSurfaceProgram {
        let path = try ScenePath.canonical(shader)
        let key = ProgramKey(stage: .init(path: path, scope: scope, combos: combos),format: format.rawValue,blend: blend,alpha: alpha,depth: depth)
        if let existing = programs[key] { return existing }
        guard programs.count < limits.maximumShaderPrograms else { throw SceneRuntimeError.budgetExceeded("scene material programs") }
        func stage(_ ext: String, _ kind: SceneShaderMetal.Stage) throws -> SceneShaderMetal {
            let path = "shaders/" + path + "." + ext
            let key = StageKey(path: path, scope: scope, combos: combos)
            if let stored = stageCache[key] { return stored }
            var source = try SceneShaderSource(combos: combos,limits: limits) { [self] name in
                do { return try read(name, scope: scope, maximum: limits.maximumShaderBytes) }
                catch SceneRuntimeError.missingAsset {
                    guard let builtin = Self.builtin(name) else { throw SceneRuntimeError.missingAsset(name) }
                    return Data(builtin.utf8)
                }
            }
            try source.load(path)
            let result = try SceneShaderMetal(module: .init(source),stage: kind)
            stageCache[key] = result
            return result
        }
        let result = try SceneSurfaceProgram(device: device,vertex: stage("vert",.vertex),fragment: stage("frag",.fragment),
                                             pixelFormat: format,depthFormat: depth ? .depth32Float : .invalid,blending: blend,writeAlpha: alpha)
        programs[key] = result
        return result
    }

    private static func builtin(_ path: String) -> String? {
        let name = (path as NSString).deletingPathExtension
        guard ["shaders/scene/composite","shaders/scene/bloom","shaders/commands/copy","shaders/solidcolor","shaders/flat",
               "shaders/genericimage","shaders/genericimage2","shaders/genericimage3","shaders/genericimage4",
               "shaders/genericparticle","shaders/passthrough"].contains(name) else { return nil }
        if path.hasSuffix(".vert") {
            // A plain sprite: the particle's picture in the particle's colour.
            if name == "shaders/genericparticle" {
                return """
                attribute vec3 a_Position; attribute vec2 a_TexCoord; attribute vec4 a_Color;
                varying vec2 v_uv; varying vec4 v_tint; uniform mat4 g_ModelViewProjectionMatrix;
                void main(){v_uv=a_TexCoord; v_tint=a_Color; gl_Position=mul(vec4(a_Position,1),g_ModelViewProjectionMatrix);}
                """
            }
            return """
            attribute vec3 a_Position; attribute vec2 a_TexCoord;
            varying vec2 v_uv; uniform mat4 g_ModelViewProjectionMatrix;
            void main(){v_uv=a_TexCoord; gl_Position=mul(vec4(a_Position,1),g_ModelViewProjectionMatrix);}
            """
        }
        guard path.hasSuffix(".frag") else { return nil }
        switch name {
        case "shaders/genericparticle":
            return """
            varying vec2 v_uv; varying vec4 v_tint; uniform sampler2D g_Texture0;
            void main(){gl_FragColor=texSample2D(g_Texture0,v_uv)*v_tint;}
            """
        case "shaders/solidcolor","shaders/flat": return "uniform vec4 g_Color; void main(){gl_FragColor=g_Color;}"
        case "shaders/scene/bloom":
            return """
            varying vec2 v_uv; uniform sampler2D g_Texture0; uniform vec2 scenePixel;
            uniform float sceneStrength; uniform float sceneThreshold; uniform vec3 sceneTint;
            void main() {
                vec4 base=texSample2D(g_Texture0,v_uv); vec3 glow=vec3(0);
                for(int y=-2;y<=2;y++) for(int x=-2;x<=2;x++) {
                    vec3 c=texSample2D(g_Texture0,v_uv+vec2(x,y)*scenePixel*2.0).rgb;
                    glow+=max(c-vec3(sceneThreshold),vec3(0))*(3.0-abs(float(x)))*(3.0-abs(float(y)));
                }
                gl_FragColor=vec4(base.rgb+sceneStrength*glow*sceneTint/81.0,base.a);
            }
            """
        default:
            return """
            varying vec2 v_uv; uniform sampler2D g_Texture0; uniform vec4 g_Color4;
            void main(){gl_FragColor=texSample2D(g_Texture0,v_uv)*g_Color4;}
            """
        }
    }
}

/// A texture is either an imported image or the output of an earlier pass. Both supply the
/// same sampling geometry, including the authored rectangle inside a padded texture.
struct SceneSample {
    let texture: MTLTexture
    var sampler: MTLSamplerState
    let logical: SIMD2<Float>
    let corner: SIMD2<Float>
    let across: SIMD2<Float>
    let down: SIMD2<Float>
    /// The number the shader headers use for an imported picture's storage format, where it is not plain four-channel colour.
    /// Shaders read it as `TEX<slot>FORMAT` to unpack grey-with-coverage sprites and packed normal maps.
    let formatCode: Int?
    var resolution: [Float] { [Float(texture.width),Float(texture.height),logical.x,logical.y] }

    /// - Parameter sheet: the caller picks frames itself, so the sample covers the whole picture instead of the frame showing at `time`.
    init(image: SceneGPUTexture, time: Double, sheet: Bool = false) throws {
        try image.movie?.advance(to:time)
        let frame = image.frame(at: time)
        texture = frame.texture
        sampler = image.sampler
        logical = image.logical
        corner = sheet ? .zero : frame.corner
        across = sheet ? SIMD2(1,0) : frame.across
        down = sheet ? SIMD2(0,1) : frame.down
        switch frame.texture.pixelFormat {
        case .bc3_rgba: formatCode = 4
        case .bc2_rgba: formatCode = 6
        case .bc1_rgba: formatCode = 7
        case .rg8Unorm: formatCode = 8
        case .r8Unorm: formatCode = 9
        case .bc7_rgbaUnorm: formatCode = 12
        default: formatCode = nil
        }
    }
    init(target: MTLTexture, sampler: MTLSamplerState) {
        texture = target
        self.sampler = sampler
        logical = SIMD2(Float(target.width),Float(target.height))
        corner = .zero
        across = SIMD2(1,0)
        down = SIMD2(0,1)
        formatCode = nil
    }
}
