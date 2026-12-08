import Foundation
import XCTest
@testable import KineticSceneRuntime
import KineticWPEEngine

final class SceneProjectFileTests: XCTestCase {
    func testManifestAndLocalization() throws {
        let data = Data(#"{"title":"Test","dependencies":[123,"456"],"preview":"img/preview.png","general":{"localization":{"en":{"name":"<b>Speed</b>"}},"properties":{"speed":{"type":"slider","text":"name","value":2}}}}"#.utf8)
        let project = try SceneProjectFile.read(data, languages: ["en"])
        XCTAssertEqual(project.type, "scene")
        XCTAssertEqual(project.entry, "scene.json")
        XCTAssertEqual(project.title, "Test")
        XCTAssertEqual(project.preview, "img/preview.png")
        XCTAssertEqual(project.dependencies, ["123", "456"])
        XCTAssertEqual(project.properties.first?.title, "Speed")
        XCTAssertEqual(project.defaults, ["speed": .number(2)])
    }

    func testPersistedScalarsKeepTheirTypes() throws {
        for value: ScenePropertyValue in [.number(2), .string("2"), .bool(true)] {
            let bytes = try JSONEncoder().encode(value)
            let reference = try JSONDecoder().decode(WallpaperEngineProjectPropertyValue.self, from: bytes)
            XCTAssertEqual(try JSONDecoder().decode(ScenePropertyValue.self, from: JSONEncoder().encode(reference)), value)
        }
    }

    func testConditionGrammarAndRecovery() {
        let values: [String: ScenePropertyValue] = ["mode": .number(2), "off": .bool(false)]
        for condition in ["!off && mode.value == '2'", "(off || mode >= 2) && mode < 3",
                          "[1,2].includes(mode.value)", "off && ?", String(repeating: "!", count: 1000)] {
            XCTAssertTrue(ScenePropertyCondition.allows(condition, values: values), condition)
        }
        for condition in ["true && off", "mode != '2'", "off || mode < 0", "missing.value"] {
            XCTAssertFalse(ScenePropertyCondition.allows(condition, values: values), condition)
        }
    }

    func testUnsafeMalformedAndOversizedManifest() {
        for input in ["[]", #"{"file":"../scene.json"}"#, #"{"general":{"properties":[]}}"#,
                      #"{"type":3}"#, #"{"dependencies":["../asset"]}"#] {
            XCTAssertThrowsError(try SceneProjectFile.read(Data(input.utf8)), input)
        }
        var budget = SceneLimits()
        budget.maximumJSONBytes = 1
        XCTAssertThrowsError(try SceneProjectFile.read(Data("{}".utf8), limits: budget))
    }

    func testCorpusAgainstReference() throws {
        let env = ProcessInfo.processInfo.environment
        guard let assets = env["KINETIC_ENGINE_ASSETS"] else { throw XCTSkip("Set KINETIC_ENGINE_ASSETS for manifest comparisons") }
        let manager = FileManager.default
        let root = URL(fileURLWithPath: assets)
        let walker = try XCTUnwrap(manager.enumerator(at: root, includingPropertiesForKeys: nil))
        var manifests = [URL]()
        for case let file as URL in walker where file.lastPathComponent == "project.json" {
            let folder = file.deletingLastPathComponent()
            if ["scene.json", "scene.pkg"].contains(where: { manager.fileExists(atPath: folder.appendingPathComponent($0).path) }) {
                manifests.append(file)
            }
        }
        if let extra = env["KINETIC_ENGINE_CORPUS_SCENES"], !extra.isEmpty {
            let paths = (try? String(contentsOfFile: extra, encoding: .utf8)) ?? extra
            for line in paths.split(whereSeparator: \.isNewline) {
                let path = line.trimmingCharacters(in: .whitespaces)
                if !path.isEmpty, !path.hasPrefix("#") { manifests.append(URL(fileURLWithPath: path).appendingPathComponent("project.json")) }
            }
        }
        XCTAssertFalse(manifests.isEmpty)
        for file in manifests {
            let data = try Data(contentsOf: file)
            let project = try SceneProjectFile.read(data)
            let reference = try KineticScenePropertySchema(data: data)
            let defaults = try JSONDecoder().decode([String: ScenePropertyValue].self, from: JSONEncoder().encode(reference.defaultValues))
            XCTAssertEqual(defaults, project.defaults, file.path)
            XCTAssertEqual(project.properties.map(\.key), reference.properties.map(\.key), file.path)
            for (p, r) in zip(project.properties, reference.properties) {
                XCTAssertEqual([p.title,p.kind], [r.title,r.kind], file.path)
                XCTAssertEqual(ScenePropertyCondition.allows(p.condition, values: defaults), reference.isVisible(r.key, overrides: [:]), file.path)
                XCTAssertEqual([p.minimum,p.maximum,p.step], [r.minimum,r.maximum,r.step], file.path)
                XCTAssertEqual(p.options.map(\.title), r.options.map(\.title), file.path)
            }
        }
        print("Compared \(manifests.count) scene manifests with the reference reader")
    }
}
