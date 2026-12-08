import XCTest
@testable import KineticSceneRuntime
import KineticWPEEngine

final class SceneParticleFileTests: XCTestCase {
    func testBlocksKeepOrderAndUnknownParameters() throws {
        let bytes = Data(#"{"material":"materials/p.json","emitter":[{"name":"boxrandom"}],"initializer":[{"name":"sizerandom","max":3},{"name":"custom","curve":[1,4]}],"operator":[{"name":"movement"},{"name":"future","gain":2}],"renderer":[{"name":"ropetrail"}],"controlpoint":[{"id":2,"locktopointer":true}],"children":[{"name":"particles/b.json","type":"eventdeath","probability":0.5}]}"#.utf8)
        let system = try SceneParticleFile.read(bytes)
        XCTAssertEqual(system.emitters.first?.kind, .boxrandom)
        XCTAssertEqual(system.initializers.map(\.name), ["sizerandom", "custom"])
        XCTAssertNil(system.initializers.last?.kind)
        XCTAssertEqual(system.initializers.last?.raw["curve"], .array([.number(1), .number(4)]))
        XCTAssertEqual(system.operators.last?.raw["gain"], .number(2))
        XCTAssertEqual(system.renderers.first?.kind, .ropetrail)
        XCTAssertEqual(system.controlPoints.first?.followsPointer, true)
        XCTAssertEqual(system.children.first?.event, "eventdeath")
    }

    func testBudgetsStructureAndResourceNames() {
        for input in [#"{"material":"../p"}"#, #"{"material":"p","operator":[{}]}"#,
                      #"{"material":"p","renderer":5}"#, #"{"material":"p","children":[{"name":"../s"}]}"#,
                      #"{"material":"p","maxcount":2.5}"#, #"{"material":"p","maxcount":1000000000}"#] {
            XCTAssertThrowsError(try SceneParticleFile.read(Data(input.utf8)), input)
        }
        var limits = SceneLimits()
        limits.maximumObjects = 1
        XCTAssertThrowsError(try SceneParticleFile.read(Data(#"{"material":"p","controlpoint":[{"id":0},{"id":1}]}"#.utf8), limits: limits))
    }

    func testParticleCorpus() throws {
        guard let assets = ProcessInfo.processInfo.environment["KINETIC_ENGINE_ASSETS"] else { throw XCTSkip("Set KINETIC_ENGINE_ASSETS for particle resources") }
        let walker = try XCTUnwrap(FileManager.default.enumerator(at: URL(fileURLWithPath: assets), includingPropertiesForKeys: nil))
        var verified = 0
        var limits = SceneLimits()
        limits.maximumSceneParticles = 65_536
        for case let file as URL in walker where file.pathExtension == "json" {
            let data = try Data(contentsOf: file)
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  json["emitter"] != nil, json["operator"] != nil else { continue }
            let system = try SceneParticleFile.read(data, limits: limits)
            var diagnostics = [WPESceneDiagnostic]()
            let reference = WPEParticleDefinitionParser.parse(dictionary: json, diagnostics: &diagnostics)
            XCTAssertEqual(system.material, reference.materialRelativePath, file.path)
            XCTAssertEqual(system.startTime, Float(reference.startDelay), accuracy: 1e-5, file.path)
            XCTAssertEqual(system.capacity, json["maxcount"] as? Int, file.path)
            XCTAssertEqual(system.emitters.count, (json["emitter"] as? [Any])?.count ?? 0, file.path)
            XCTAssertEqual(system.operators.count, (json["operator"] as? [Any])?.count ?? 0, file.path)
            verified += 1
        }
        XCTAssertGreaterThan(verified, 0)
        print("Compared \(verified) authored particle systems with the reference reader")
    }
}
