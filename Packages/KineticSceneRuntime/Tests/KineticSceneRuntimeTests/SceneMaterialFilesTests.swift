import Foundation
import XCTest
@testable import KineticSceneRuntime

final class SceneMaterialFilesTests: XCTestCase {
    func testMaterialPassDefaultsAndOverrides() throws {
        let material = try SceneMaterialFile.read(Data("""
        {"passes": [{"shader": "genericimage2", "blending": "Translucent", "cullmode": "nocull", "depthtest": "disabled",
                     "depthwrite": "enabled", "textures": ["a", null, "b"], "combos": {"LIGHTING": 1},
                     "constantshadervalues": {"g_Color": "1 0 0", "speed": 2},
                     "usershadervalues": {"g_Color": "schemecolor"}},
                    {"shader": "effects/tint", "alphawriting": "disabled"}]}
        """.utf8))
        XCTAssertEqual(material.passes.count, 2)
        let first = material.passes[0]
        XCTAssertEqual(first.shader, "genericimage2"); XCTAssertEqual(first.blending, "translucent")
        XCTAssertFalse(first.depthTest); XCTAssertTrue(first.depthWrite); XCTAssertTrue(first.alphaWriting)
        XCTAssertEqual(first.defaults.textures, ["a", nil, "b"])
        XCTAssertEqual(first.defaults.combos["LIGHTING"], 1)
        XCTAssertEqual(first.defaults.constants["g_Color"]?.value, [1, 0, 0])
        XCTAssertEqual(first.userConstants, ["g_Color": "schemecolor"])
        XCTAssertFalse(material.passes[1].alphaWriting); XCTAssertEqual(material.passes[1].blending, "normal")
        XCTAssertThrowsError(try SceneMaterialFile.read(Data(#"{"passes": [{}]}"#.utf8)))
        XCTAssertThrowsError(try SceneMaterialFile.read(Data(#"{}"#.utf8)))
    }

    func testImageModelAndEffectFiles() throws {
        let model = try SceneImageModelFile.read(Data(#"{"material": "materials/a.json", "autosize": true, "passthrough": 1, "width": 300, "height": "200", "puppet": "models/a.mdl"}"#.utf8))
        XCTAssertEqual(model.material, "materials/a.json")
        XCTAssertTrue(model.autosize); XCTAssertTrue(model.passthrough); XCTAssertFalse(model.solidLayer)
        XCTAssertEqual(model.width, 300); XCTAssertEqual(model.height, 200); XCTAssertEqual(model.puppet, "models/a.mdl")
        XCTAssertThrowsError(try SceneImageModelFile.read(Data(#"{"autosize": true}"#.utf8)))

        let effect = try SceneEffectFile.read(Data("""
        {"name": "Blur", // editor comment
         "fbos": [{"name": "_rt_Half", "scale": 2, "format": "rgba8888"}, {"name": "_rt_Full", "format": "RG1616F", "unique": true}],
         "passes": [{"material": "materials/blur_x.json", "target": "_rt_Half", "bind": [{"name": "previous", "index": 0}]},
                    {"command": "copy", "source": "_rt_Half", "target": "_rt_Full"},
                    {"material": "materials/blur_y.json", "bind": [{"name": "_rt_Full", "index": 0}, {"name": "bad", "index": 99}]}],
         "dependencies": ["materials/blur_x.json", "shaders/blur.frag"],}
        """.utf8))
        XCTAssertEqual(effect.name, "Blur")
        XCTAssertEqual(effect.targets, [.init(name: "_rt_Half", scale: 2, format: "rgba8888"),
                                        .init(name: "_rt_Full", scale: 1, format: "rg1616f", unique: true)])
        XCTAssertEqual(effect.steps, [
            .draw(material: "materials/blur_x.json", target: "_rt_Half", bindings: [.init(name: "previous", index: 0)]),
            .command(name: "copy", source: "_rt_Half", target: "_rt_Full"),
            .draw(material: "materials/blur_y.json", target: nil, bindings: [.init(name: "_rt_Full", index: 0)])])
        XCTAssertEqual(effect.dependencies.count, 2)
        XCTAssertThrowsError(try SceneEffectFile.read(Data(#"{"passes": [{"target": "x"}]}"#.utf8)))
    }

    /// Reads every material, image model and effect of the user's Wallpaper Engine copy (`KINETIC_ENGINE_ASSETS`).
    func testEngineAssetMaterialFilesAreRead() throws {
        guard let root = ProcessInfo.processInfo.environment["KINETIC_ENGINE_ASSETS"], !root.isEmpty else {
            throw XCTSkip("Set KINETIC_ENGINE_ASSETS to read the engine's own material files.")
        }
        let walker = try XCTUnwrap(FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil))
        var materials = 0, models = 0, effects = 0, shaders = Set<String>(), blends = Set<String>(), formats = Set<String>()
        for case let url as URL in walker where url.pathExtension == "json" {
            let data = try Data(contentsOf: url)
            guard let json = try? SceneJSON.parse(data), json.object != nil else { continue }
            let path = url.path
            if url.lastPathComponent == "effect.json" {
                do {
                    let effect = try SceneEffectFile.read(data)
                    effects += 1
                    formats.formUnion(effect.targets.map(\.format))
                    XCTAssertEqual(effect.steps.count, json["passes"].array?.count, path)
                } catch { XCTFail("\(path): \(error)") }
            } else if json["passes"].array != nil, path.contains("/materials/") {
                do {
                    let material = try SceneMaterialFile.read(data)
                    materials += 1
                    shaders.formUnion(material.passes.map(\.shader)); blends.formUnion(material.passes.map(\.blending))
                } catch { XCTFail("\(path): \(error)") }
            } else if json["material"].string != nil, path.contains("/models/") {
                do { _ = try SceneImageModelFile.read(data); models += 1 } catch { XCTFail("\(path): \(error)") }
            }
        }
        print("engine material files: \(materials) materials, \(models) image models, \(effects) effects, \(shaders.count) shaders, blending \(blends.sorted()), target formats \(formats.sorted())")
        XCTAssertGreaterThan(materials, 0)
    }
}
