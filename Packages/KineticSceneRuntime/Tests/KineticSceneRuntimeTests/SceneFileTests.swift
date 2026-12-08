import Foundation
import XCTest
@testable import KineticSceneRuntime

final class SceneFileTests: XCTestCase {
    private func scene(_ text: String) throws -> SceneFile { try SceneFile.read(Data(text.utf8)) }

    func testGeneralSectionKeepsDefaultsAndReadsLooseValues() throws {
        let file = try scene("""
        {"general": {"orthogonalprojection": {"width": 2560, "height": "1440"}, "clearcolor": "0.1 0.2 0.3", "bloom": 1,
                     "bloomstrength": "1.5", "cameraparallax": {"user": "parallax", "value": true}, "fov": {"value": 70},
                     "zoom": "not a number", "clearenabled": null},
         "camera": {"center": "0 0 0", "eye": "0 0 2", "up": "0 1 0"}, "objects": []}
        """)
        XCTAssertEqual(file.general.projection, .orthographic(width: 2560, height: 1440))
        XCTAssertEqual(file.general.clearColor.value, SIMD3(0.1, 0.2, 0.3))
        XCTAssertTrue(file.general.bloom.enabled.value)
        XCTAssertEqual(file.general.bloom.strength.value, 1.5)
        XCTAssertEqual(file.general.bloom.threshold.value, 0.65, "absent values keep the engine default")
        XCTAssertEqual(file.general.parallax.user, SceneUserBinding(property: "parallax", condition: nil))
        XCTAssertTrue(file.general.parallax.value)
        XCTAssertEqual(file.general.fieldOfView.value, 70)
        XCTAssertEqual(file.general.zoom.value, 1, "an unusable value keeps the default")
        XCTAssertTrue(file.general.clearEnabled)
        XCTAssertEqual(file.camera.eye, SIMD3(0, 0, 2))
        XCTAssertEqual(try scene(#"{"general": {"orthogonalprojection": null}, "objects": []}"#).general.projection, .perspective)
        XCTAssertEqual(try scene(#"{"general": {"orthogonalprojection": {"auto": true}}, "objects": []}"#).general.projection, .orthographicAutomatic)
        XCTAssertEqual(try scene(#"{"objects": []}"#).general.projection, .orthographic(width: 1920, height: 1080))
    }

    func testObjectKindsAndSharedFields() throws {
        let file = try scene("""
        {"objects": [
          {"id": 7, "name": "back", "image": "models/back.json", "particle": null, "model": null, "origin": "960 540 0",
           "scale": "2 2 1", "angles": "0 0 90", "size": "1920 1080", "parallaxDepth": "0.5 0.25", "colorBlendMode": 9,
           "alpha": {"script": "export function update(v) { return v }", "scriptproperties": {"speed": 2}, "value": 0.5},
           "visible": {"user": {"name": "show", "condition": 2}, "value": false}, "config": {"passthrough": true},
           "effects": [{"id": 9, "file": "effects/blur/effect.json", "name": "Blur", "visible": {"user": "blur", "value": true},
                        "passes": [{"id": 3, "textures": [null, "masks/a"], "combos": {"VERTICAL": 1},
                                    "constantshadervalues": {"scale": "1 2", "amount": {"user": "amount", "value": 0.25}}}]},
                       {"name": "no file"}],
           "animationlayers": [{"id": 4, "animation": 161, "rate": 0.5, "name": "idle"}, {"name": "broken"}]},
          {"id": 8, "name": "sparks", "particle": "particles/sparks.json", "parent": 7,
           "instanceoverride": {"id": 55, "count": 2, "colorn": "1 0.5 0", "size": {"user": "size", "value": 1.5}}},
          {"id": 9, "name": "clock", "text": {"script": "x", "value": "00:00"}, "font": "fonts/a.ttf", "pointsize": 48,
           "horizontalalign": "left", "maxrows": 2, "limitrows": true, "color": "1 0 0"},
          {"id": 10, "name": "music", "sound": ["sounds/a.mp3", "sounds/b.mp3"], "volume": 0.3, "playbackmode": "random"},
          {"id": 11, "name": "lamp", "light": "lpoint", "intensity": 3, "radius": 250, "color": "1 1 0.5"},
          {"id": 12, "name": "planet", "model": "models/planet.mdl", "attachment": "hand"},
          {"id": 12, "name": "duplicate id"},
          {"name": "no id", "image": null}
        ]}
        """)
        XCTAssertEqual(file.objects.count, 8)
        guard case .image(let image) = file.objects[0].content else { return XCTFail("image") }
        XCTAssertEqual(image.model, "models/back.json")
        XCTAssertEqual(file.objects[0].origin.value, SIMD3(960, 540, 0))
        XCTAssertEqual(file.objects[0].angles.value.z, 90)
        XCTAssertEqual(file.objects[0].parallaxDepth, SIMD2(0.5, 0.25))
        XCTAssertEqual(image.surface.size, SIMD2(1920, 1080))
        XCTAssertEqual(image.surface.colorBlendMode, 9)
        XCTAssertTrue(image.surface.passthrough)
        XCTAssertEqual(image.surface.alpha.value, 0.5)
        XCTAssertEqual(image.surface.alpha.script?.properties["speed"], .number(2))
        XCTAssertFalse(image.surface.alpha.isConstant)
        XCTAssertEqual(file.objects[0].visible.user, SceneUserBinding(property: "show", condition: "2"))
        XCTAssertFalse(file.objects[0].visible.value)
        XCTAssertEqual(image.surface.effects.count, 1, "an effect without a file is dropped")
        let pass = image.surface.effects[0].passes[0]
        XCTAssertEqual(pass.textures, [nil, "masks/a"])
        XCTAssertEqual(pass.combos, ["VERTICAL": 1])
        XCTAssertEqual(pass.constants["scale"]?.value, [1, 2])
        XCTAssertEqual(pass.constants["amount"]?.user?.property, "amount")
        XCTAssertEqual(image.surface.effects[0].visible.user?.property, "blur")
        XCTAssertEqual(image.surface.animationLayers.map(\.animation), [161])
        XCTAssertEqual(image.surface.animationLayers[0].rate, 0.5)

        guard case .particle(let particle) = file.objects[1].content else { return XCTFail("particle") }
        XCTAssertEqual(file.objects[1].parent, 7)
        XCTAssertEqual(particle.overrides["count"]?.value, [2])
        XCTAssertEqual(particle.overrides["colorn"]?.value, [1, 0.5, 0])
        XCTAssertEqual(particle.overrides["size"]?.user?.property, "size")
        XCTAssertNil(particle.overrides["id"])

        guard case .text(let text) = file.objects[2].content else { return XCTFail("text") }
        XCTAssertEqual(text.text.value, "00:00")
        XCTAssertNotNil(text.text.script)
        XCTAssertEqual(text.pointSize.value, 48)
        XCTAssertEqual(text.horizontalAlign, "left")
        XCTAssertTrue(text.limitRows)
        XCTAssertEqual(text.surface.color.value, SIMD3(1, 0, 0))

        guard case .sound(let sound) = file.objects[3].content else { return XCTFail("sound") }
        XCTAssertEqual(sound.files.count, 2); XCTAssertEqual(sound.volume.value, 0.3); XCTAssertEqual(sound.playbackMode, "random")
        guard case .light(let light) = file.objects[4].content else { return XCTFail("light") }
        XCTAssertEqual(light.kind, "lpoint"); XCTAssertEqual(light.intensity.value, 3)
        guard case .model(let model) = file.objects[5].content else { return XCTFail("model") }
        XCTAssertEqual(model.file, "models/planet.mdl"); XCTAssertEqual(file.objects[5].attachment, "hand")
        XCTAssertEqual(file.objects[6].content, .group)
        XCTAssertEqual(Set(file.objects.map(\.id)).count, 8, "repeated and missing ids are replaced by unique ones")
        XCTAssertLessThan(file.objects[6].id, 0); XCTAssertLessThan(file.objects[7].id, 0)
    }

    func testStructureThatCannotBeRecoveredIsAnError() {
        for text in ["[]", #"{"general": {}}"#, #"{"objects": [1]}"#, #"{"objects": {}}"#] {
            XCTAssertThrowsError(try scene(text), text)
        }
        var limits = SceneLimits(); limits.maximumObjects = 1
        XCTAssertThrowsError(try SceneFile.read(Data(#"{"objects": [{"id": 1}, {"id": 2}]}"#.utf8), limits: limits))
    }

    /// Reads every scene of the user's Wallpaper Engine copy. Runs only when `KINETIC_ENGINE_ASSETS` names it.
    func testEngineAssetScenesAreRead() throws {
        guard let root = ProcessInfo.processInfo.environment["KINETIC_ENGINE_ASSETS"], !root.isEmpty else {
            throw XCTSkip("Set KINETIC_ENGINE_ASSETS to read the engine's own scenes.")
        }
        let walker = try XCTUnwrap(FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil))
        var scenes = 0, kinds: [String: Int] = [:], effects = 0, bound = 0
        for case let url as URL in walker where url.lastPathComponent == "scene.json" {
            let file: SceneFile
            do { file = try SceneFile.read(Data(contentsOf: url)) }
            catch { XCTFail("\(url.path): \(error)"); continue }
            scenes += 1
            let ids = Set(file.objects.map(\.id))
            for object in file.objects {
                let kind: String
                switch object.content {
                case .image(let image): kind = "image"; effects += image.surface.effects.count
                case .text: kind = "text"
                case .particle: kind = "particle"
                case .sound: kind = "sound"
                case .light: kind = "light"
                case .model: kind = "model"
                case .group: kind = "group"
                }
                kinds[kind, default: 0] += 1
                if let parent = object.parent { XCTAssertTrue(ids.contains(parent), "\(url.path): parent \(parent)") }
                if !object.visible.isConstant { bound += 1 }
            }
        }
        print("engine scenes: \(scenes) read, objects \(kinds.sorted { $0.key < $1.key }), \(effects) effects, \(bound) bound visibility")
        XCTAssertGreaterThan(scenes, 0)
    }
}
