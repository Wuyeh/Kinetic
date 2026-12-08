import XCTest
import Metal
@testable import KineticSceneRuntime

final class SceneShaderCompilerTests: XCTestCase {
    private func compile(_ paths: [String: String], path: String, stage: SceneShaderMetal.Stage,
                         combos: [String: Int] = [:]) throws -> SceneShaderMetal {
        var source = try SceneShaderSource(combos: combos, limits: .init()) { path in
            guard let text = paths[path] else { throw SceneRuntimeError.missingAsset(path) }
            return Data(text.utf8)
        }
        try source.load(path)
        return try SceneShaderMetal(module: SceneShaderModule(source), stage: stage)
    }

    func testPreprocessingReflectionAndMetal() throws {
        let paths = ["shaders/test.frag": """
            // [COMBO] {"combo":"EFFECT","default":1}
            #include "multiply.h"
            uniform vec3 tint; // {"material":"tint","default":"1 1 1"}
            varying vec2 uv;
            uniform sampler2D g_Texture1;
            void main() {
            #if defined(EFFECT) && EFFECT == 2
                gl_FragColor = TIMES(texSample2D(g_Texture1, uv), vec4(tint,1));
            #else
                gl_FragColor = vec4(uv, 0, 1);
            #endif
            }
            """, "shaders/multiply.h": "#define TIMES(a,b) ((a)*(b))"]
        let result = try compile(paths, path: "shaders/test.frag", stage: .fragment, combos: ["EFFECT": 2])
        XCTAssertEqual(result.bindings.first?.field.annotation["material"].string, "tint")
        XCTAssertEqual(result.bufferLength, 32)
        XCTAssertEqual(result.textureSlots, ["g_Texture1": 1])
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        XCTAssertNotNil(try device.makeLibrary(source: result.metal, options: nil).makeFunction(name: "sceneStage"))
    }

    /// Wallpaper Engine's pulse effect passes the uniform audio spectrum to a helper that takes `float values[16]`;
    /// the same helper must also take a local array.
    func testArrayParametersTakeUniformAndLocalArrays() throws {
        let paths = ["shaders/test.vert": """
            uniform float g_AudioSpectrum16Left[16];
            attribute vec3 a_Position;
            varying float v_Level;
            float Average(float values[16], int count) {
                float total = 0.0;
                for (int i = 0; i < count; ++i) { total += values[i]; }
                return total / float(count);
            }
            void main() {
                float local[16];
                for (int i = 0; i < 16; ++i) { local[i] = 0.5; }
                v_Level = Average(g_AudioSpectrum16Left, 4) + Average(local, 16);
                gl_Position = vec4(a_Position, 1.0);
            }
            """]
        let result = try compile(paths, path: "shaders/test.vert", stage: .vertex)
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        XCTAssertNotNil(try device.makeLibrary(source: result.metal, options: nil).makeFunction(name: "sceneStage"), result.metal)
    }

    /// `common_blending.h` names its darken blend `#define BlendDarken BlendDarkenf`, a plain name for a macro
    /// that takes arguments.
    func testAMacroNameCanStandForAFunctionLikeMacro() throws {
        let paths = ["shaders/test.frag": """
            #define BlendDarkenf(base, blend) min(blend, base)
            #define BlendDarken BlendDarkenf
            #define Loop Loop
            varying vec2 uv;
            void main() {
                gl_FragColor = vec4(BlendDarken(vec3(uv, 0.5), vec3(0.25)), 1.0);
            }
            """]
        let result = try compile(paths, path: "shaders/test.frag", stage: .fragment)
        XCTAssertFalse(result.metal.contains("BlendDarken"), result.metal)
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        XCTAssertNotNil(try device.makeLibrary(source: result.metal, options: nil).makeFunction(name: "sceneStage"))
    }

    /// A `/*` inside a line comment opens no block comment, so the conditions after it still count.
    func testLineCommentsHideBlockCommentMarks() throws {
        let paths = ["shaders/test.frag": """
            // Tint pass /* experimental
            uniform vec3 tint; // {"material":"tint","default":"1 0 0"}
            #if 1
            /* a block
               comment */ varying vec2 uv;
            #endif
            void main() { gl_FragColor = vec4(tint * uv.x, 1.0); } // done */
            """]
        let result = try compile(paths, path: "shaders/test.frag", stage: .fragment)
        XCTAssertEqual(result.bindings.first?.field.annotation["material"].string, "tint")
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        XCTAssertNotNil(try device.makeLibrary(source: result.metal, options: nil).makeFunction(name: "sceneStage"))
    }

    func testStrayConditionsAndCommentBackslashesAreHarmless() throws {
        let paths = ["shaders/test.frag": """
            // C:\\Effects\\Audio\\
            #if AUDIO_BARS
            uniform float g_Bars; // {"material":"bars","default":8}
            #endif
            #define SHADE(x) \\
                vec4(x, x, x, 1.0)
            #if 1; trailing note
            varying vec2 uv;
            #else
            #else
            varying vec3 uv;
            #endif
            #endif
            #if unreadable (
            varying vec3 uv;
            #elif !defined(AUDIO_BARS)
            uniform float g_Level;
            #endif
            void main() { gl_FragColor = SHADE(uv.x * g_Level); }
            #if 1
            """]
        let result = try compile(paths, path: "shaders/test.frag", stage: .fragment)
        XCTAssertEqual(result.bindings.map(\.field.name).sorted(), ["g_Level"])
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        XCTAssertNotNil(try device.makeLibrary(source: result.metal, options: nil).makeFunction(name: "sceneStage"))
    }

    func testCyclesMalformedGroupsAndArrayBudgets() {
        for source in ["#include \"test.frag\"", "#include \"../bad.h\"", "void main() {",
                       "uniform vec4 x[99999999]; void main(){}"] {
            XCTAssertThrowsError(try compile(["test.frag":source], path: "test.frag", stage: .fragment), source)
        }
    }

    func testStandaloneStageCorpus() throws {
        guard let path = ProcessInfo.processInfo.environment["KINETIC_ENGINE_ASSETS"] else { throw XCTSkip("Set KINETIC_ENGINE_ASSETS for shader inventory") }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let root = folder.lastPathComponent == "assets" ? folder : folder.appendingPathComponent("assets", isDirectory: true)
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let walk = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        let assets = try SceneAssetResolver(root: root, includePackages: false)
        var covered = Set<String>(), files = Set<String>(), failures = [String]()
        for case let file as URL in walk where ["vert","frag","geom","h"].contains(file.pathExtension) {
            let path = String(file.path.dropFirst(root.path.count+1))
            files.insert(path)
            if file.pathExtension == "h" { continue }
            let stage: SceneShaderMetal.Stage = file.pathExtension == "geom" ? .geometry : (file.pathExtension == "vert" ? .vertex : .fragment)
            do {
                var source = try SceneShaderSource(combos: [:], limits: assets.limits) { try assets.read($0, maximumBytes: assets.limits.maximumShaderBytes) }
                try source.load(path)
                let program = try SceneShaderMetal(module: SceneShaderModule(source), stage: stage)
                let library = try device.makeLibrary(source: program.metal, options: nil)
                XCTAssertNotNil(library.makeFunction(name: "sceneStage"))
                covered.formUnion(source.files)
            } catch { failures.append("\(path) " + String(describing: error).prefix(1600)) }
        }
        let remaining = files.subtracting(covered).sorted()
        print("Shader inventory: \(covered.count)/\(files.count) distinct stage or include files compiled")
        for failure in failures { print("Inventory failure: " + failure) }
        print("Uncovered shader files: " + remaining.joined(separator: ", "))
        XCTAssertFalse(files.isEmpty)
        XCTAssertTrue(remaining.isEmpty)
    }

    /// Each stock stage with each of its combos set to each of its options in turn: materials and user settings pick
    /// these at run time (the pulse effect's audio response, for one), so they must translate as well.
    func testComboVariantCorpus() throws {
        guard let path = ProcessInfo.processInfo.environment["KINETIC_ENGINE_ASSETS"] else { throw XCTSkip("Set KINETIC_ENGINE_ASSETS for shader variants") }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let root = folder.lastPathComponent == "assets" ? folder : folder.appendingPathComponent("assets", isDirectory: true)
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let walk = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        let assets = try SceneAssetResolver(root: root, includePackages: false)
        var compiled = 0, failures = [String]()
        for case let file as URL in walk where ["vert","frag","geom"].contains(file.pathExtension) {
            let path = String(file.path.dropFirst(root.path.count+1))
            let stage: SceneShaderMetal.Stage = file.pathExtension == "geom" ? .geometry : (file.pathExtension == "vert" ? .vertex : .fragment)
            let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            let combos = text.components(separatedBy: "\n").compactMap { line -> (String, [Int])? in
                guard let start = line.range(of: "[COMBO]")?.upperBound,
                      let json = try? JSONSerialization.jsonObject(with: Data(line[start...].utf8)) as? [String: Any],
                      let name = json["combo"] as? String else { return nil }
                let options = (json["options"] as? [String: Any])?.values.compactMap { ($0 as? NSNumber)?.intValue } ?? []
                let blending = (json["type"] as? String) == "imageblending" ? Array(1...31) : []
                return (name, options.isEmpty ? (blending.isEmpty ? [1] : blending) : options.sorted())
            }
            for (name, values) in combos { for value in values {
                do {
                    var source = try SceneShaderSource(combos: [name: value], limits: assets.limits) { try assets.read($0, maximumBytes: assets.limits.maximumShaderBytes) }
                    try source.load(path)
                    let program = try SceneShaderMetal(module: SceneShaderModule(source), stage: stage)
                    _ = try device.makeLibrary(source: program.metal, options: nil)
                    compiled += 1
                } catch { failures.append("\(path) \(name)=\(value) " + String(describing: error).prefix(600)) }
            } }
        }
        print("Combo variants: \(compiled) compiled, \(failures.count) failed")
        for failure in failures { print("Variant failure: " + failure) }
        XCTAssertGreaterThan(compiled, 0)
        // The foliage shadow caster's morph path reads `g_Texture1Texel` without declaring it, so that one variant
        // cannot build anywhere.
        XCTAssertEqual(failures.filter { !$0.hasPrefix("shaders/shadowcasterfoliage4.vert MORPHING=") }, [])
    }

    func testMaterialProgramCorpus() throws {
        guard let path = ProcessInfo.processInfo.environment["KINETIC_ENGINE_ASSETS"] else { throw XCTSkip("Set KINETIC_ENGINE_ASSETS for Metal compilation") }
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice()), manager = FileManager.default
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let root = folder.lastPathComponent == "assets" ? folder : folder.appendingPathComponent("assets", isDirectory: true)
        let walker = try XCTUnwrap(manager.enumerator(at: root, includingPropertiesForKeys: nil))
        var seen = Set<String>(), programs = Set<String>(), failures = [String](), compiled = 0
        for case let file as URL in walker where file.pathExtension == "json" {
            let bytes = try Data(contentsOf: file)
            guard let material = try? SceneMaterialFile.read(bytes) else { continue }
            for pass in material.passes {
                var parent = file.deletingLastPathComponent()
                let shader = try ScenePath.canonical(pass.shader)
                let relative = "shaders/" + shader
                while parent.path != root.path && !manager.fileExists(atPath: parent.appendingPathComponent(relative + ".frag").path) {
                    parent.deleteLastPathComponent()
                }
                let assets = try SceneAssetResolver(root: parent, additionalRoots: parent == root ? [] : [root], includePackages: false)
                for stage in [SceneShaderMetal.Stage.vertex, .fragment] {
                    let name = relative + (stage == .vertex ? ".vert" : ".frag")
                    let key = parent.appendingPathComponent(name).path + String(describing: pass.defaults.combos.sorted { $0.key < $1.key })
                    guard seen.insert(key).inserted else { continue }
                    programs.insert(shader)
                    do {
                        var source = try SceneShaderSource(combos: pass.defaults.combos, limits: .init()) { try assets.read($0, maximumBytes: assets.limits.maximumShaderBytes) }
                        try source.load(name)
                        let program = try SceneShaderMetal(module: SceneShaderModule(source), stage: stage)
                        let library = try device.makeLibrary(source: program.metal, options: nil)
                        XCTAssertNotNil(library.makeFunction(name: "sceneStage"))
                        compiled += 1
                    } catch {
                        let description = String(describing: error)
                        let message = "\(shader) \(stage.rawValue) \(pass.defaults.combos) " + description.prefix(1200)
                        failures.append(message)
                    }
                }
            }
        }
        print("Metal corpus: \(compiled)/\(seen.count) stages built from \(programs.count) material shaders")
        for failure in failures { print("Metal failure: " + failure) }
        XCTAssertFalse(seen.isEmpty)
        XCTAssertTrue(failures.isEmpty, "\(failures.count) stage compilations failed")
    }
}
