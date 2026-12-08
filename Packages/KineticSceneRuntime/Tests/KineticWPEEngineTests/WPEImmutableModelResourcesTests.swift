import Foundation
import XCTest
@testable import KineticWPEEngine

final class WPEImmutableModelResourcesTests: XCTestCase {
    func testRuntimeReleasesSerializedBytesButPreservesDecodedModel() throws {
        let mesh = WPEPuppetMesh(materialPath: "material", vertices: [
            .init(position: .init(1, 2, 3), uv: .init(0.25, 0.5))
        ], indices: [0], parts: [.init(id: 1, start: 0, count: 1)])
        let bytes = Data(repeating: 7, count: 1024 * 1024)
        let parsed = WPEPuppetModel(version: 21, meshes: [mesh], authoredData: bytes)
        let runtime = WPEImmutableModelResource(model: parsed)
        XCTAssertNil(runtime.model.authoredData)
        XCTAssertEqual(runtime.model.meshes, parsed.meshes)
        XCTAssertEqual(runtime.model.bones, parsed.bones)
        XCTAssertEqual(runtime.model.animations, parsed.animations)
        XCTAssertEqual(runtime.model.attachments, parsed.attachments)
        XCTAssertEqual(parsed.authoredData, bytes, "Parser evidence and semantics remain unchanged")
        let baseline = WPEImmutableModelResources(retainsSourceBytes: true)
        let original = try baseline.load(data: bytes) { _ in parsed }
        XCTAssertEqual(original.model.authoredData?.count, 1024 * 1024)
    }
    func testIdenticalContentSharesOnlyWhileAResourceIsAlive() throws {
        let store = WPEImmutableModelResources()
        var calls = 0
        func parse(_ data: Data) -> WPEPuppetModel {
            calls += 1
            return WPEPuppetModel(version: 21, meshes: [], authoredData: data)
        }
        var first: WPEImmutableModelResource? = try store.load(data: Data([1, 2, 3]), parse: parse)
        var second: WPEImmutableModelResource? = try store.load(data: Data([1, 2, 3]), parse: parse)
        XCTAssertTrue(first === second); XCTAssertEqual(calls, 1)
        weak var retired = first
        first = nil
        XCTAssertNotNil(retired, "Another display still owns the immutable resource")
        second = nil
        XCTAssertNil(retired, "The weak table must not act as a retained warm cache")
        XCTAssertEqual(store.liveResourceCount, 0)
        _ = try store.load(data: Data([1, 2, 3]), parse: parse)
        XCTAssertEqual(calls, 2, "A stopped scene is not secretly kept alive")
    }
    func testAssetChangesAndMalformedLoadsNeverReuseOldContent() throws {
        let store = WPEImmutableModelResources()
        let old = try store.load(data: Data([1])) { WPEPuppetModel(version: 21, meshes: [], authoredData: $0) }
        let changed = try store.load(data: Data([2])) { WPEPuppetModel(version: 23, meshes: [], authoredData: $0) }
        XCTAssertFalse(old === changed); XCTAssertEqual(changed.model.version, 23)
        var attempts = 0
        for _ in 0..<2 {
            XCTAssertThrowsError(try store.load(data: Data([3])) { _ in
                attempts += 1
                throw NSError(domain: "Fixture.InvalidModel", code: 1)
            })
        }
        XCTAssertEqual(attempts, 2); XCTAssertEqual(store.liveResourceCount, 2)
    }
    func testDisabledComparisonConfigurationRetainsIndependentResources() throws {
        let store = WPEImmutableModelResources(enabled: false)
        let parse: (Data) -> WPEPuppetModel = { WPEPuppetModel(version: 21, meshes: [], authoredData: $0) }
        let a = try store.load(data: Data([1]), parse: parse)
        let b = try store.load(data: Data([1]), parse: parse)
        XCTAssertFalse(a === b); XCTAssertEqual(a.model, b.model)
        XCTAssertEqual(store.liveResourceCount, 0)
    }
}
