import XCTest
@testable import KineticSceneRuntime
import KineticWPEEngine

final class SceneModelFileTests: XCTestCase {
    private func word<T: FixedWidthInteger>(_ x: T) -> Data {
        withUnsafeBytes(of: x.littleEndian) { Data($0) }
    }
    private func u32(_ n: Int) -> Data { word(UInt32(n)) }
    private func text(_ s: String) -> Data { Data(s.utf8) + Data([0]) }
    private func floats(_ v: [Float]) -> Data { v.reduce(into: Data()) { $0 += word($1.bitPattern) } }
    private func model(lastIndex: UInt16 = 2, includeRig: Bool = false) -> Data {
        var file = text("MDLV0004") + u32(1) + u32(1) + u32(1) + text("model.json") + u32(0)
        file += u32(36) + floats([0,0,2, 1,0,4, 0,1,6])
        file += u32(6) + word(UInt16(0)) + word(UInt16(1)) + word(lastIndex)
        guard includeRig else { return file }
        func section(_ tag: String, _ body: Data) {
            file += text(tag) + u32(file.count + 13 + body.count) + body
        }
        let matrix = floats([1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1])
        var bone = word(UInt16(1)) + word(UInt16(0)) + text("joint")
        bone += u32(0) + word(UInt32.max) + u32(64) + matrix + text("")
        section("MDLS0001", bone)
        section("MDAT0001", word(UInt16(1)) + word(UInt16(0)) + text("light") + matrix)
        var clip = u32(1) + u32(4) + u32(0) + text("sway") + text("loop")
        clip += floats([30]) + u32(1) + u32(0) + u32(1)
        clip += u32(0) + u32(72) + floats([0,0,0, 0,0,0, 1,1,1, 0,0,1, 0,0,0, 1,1,1])
        clip += u32(1) + u32(1) + text("end")
        section("MDLA0001", clip)
        return file
    }

    func testSkinAnimationAndAttachment() throws {
        let file = try SceneModelFile.read(model(includeRig: true))
        XCTAssertEqual(file.meshes[0].float(.position, vertex: 2, component: 2), 6)
        XCTAssertEqual(file.rig.bones.map(\.name), ["joint"])
        XCTAssertNil(file.rig.bones[0].parent)
        XCTAssertEqual(file.rig.anchors.first?.name, "light")
        XCTAssertEqual(file.rig.clips.first?.tracks.first?.last?.translation.z, 1)
        XCTAssertEqual(file.rig.clips.first?.events.first?.1, "end")
    }

    func testBudgetsIndicesAndSectionBoundaries() {
        var limits = SceneLimits()
        limits.maximumPuppetVertices = 2
        XCTAssertThrowsError(try SceneModelFile.read(model(), limits: limits))
        XCTAssertThrowsError(try SceneModelFile.read(model(lastIndex: 3)))
        XCTAssertThrowsError(try SceneModelFile.read(Data(model(includeRig: true).dropLast())))
        XCTAssertThrowsError(try SceneModelFile.read(model() + text("MDAT0001") + u32(1)))
        XCTAssertThrowsError(try SceneModelFile.read(Data(model().dropLast())))
    }

    func testModelCorpusAgainstReference() throws {
        guard let assets = ProcessInfo.processInfo.environment["KINETIC_ENGINE_ASSETS"] else { throw XCTSkip("Set KINETIC_ENGINE_ASSETS for model geometry") }
        let walk = try XCTUnwrap(FileManager.default.enumerator(at: URL(fileURLWithPath: assets), includingPropertiesForKeys: nil))
        var verified = 0
        for case let file as URL in walk where file.pathExtension.lowercased() == "mdl" {
            let bytes = try Data(contentsOf: file)
            let reference = try WPEMdlParser.parse(data: bytes)
            let own = try SceneModelFile.read(bytes)
            XCTAssertEqual(own.version, reference.version)
            XCTAssertEqual(own.meshes.count, reference.meshes.count)
            XCTAssertEqual(own.rig.bones.count, reference.bones.count)
            XCTAssertEqual(own.rig.clips.count, reference.animations.count)
            for (mesh, other) in zip(own.meshes, reference.meshes) {
                XCTAssertEqual(mesh.materials.first, other.materialPath)
                XCTAssertEqual(mesh.indices, other.indices)
                XCTAssertEqual(mesh.vertexCount, other.vertices.count)
                for (i, vertex) in other.vertices.enumerated() {
                    for j in 0..<3 {
                        XCTAssertEqual(mesh.float(.position, vertex: i, component: j), vertex.position[j])
                        if let n = mesh.float(.normal, vertex: i, component: j) { XCTAssertEqual(n, vertex.normal[j]) }
                    }
                    for j in 0..<2 { XCTAssertEqual(mesh.float(.uv, vertex: i, component: j) ?? 0, vertex.uv[j]) }
                }
            }
            verified += 1
        }
        XCTAssertGreaterThan(verified, 0)
        print("Compared \(verified) real MDL files against reference geometry")
    }
}
