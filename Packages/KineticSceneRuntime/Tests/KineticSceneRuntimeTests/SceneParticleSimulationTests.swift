import XCTest
import Metal
import simd
@testable import KineticSceneRuntime

final class SceneParticleSimulationTests: XCTestCase {
    func testSeededBurstLifetimeBoundsAndBrightness() throws {
        let data = Data(#"{"material":"m.json","maxcount":50,"emitter":[{"name":"boxrandom","instantaneous":30,"rate":0,"distancemax":"40 30 0"}],"initializer":[{"name":"lifetimerandom","min":1,"max":2},{"name":"colorrandom","min":"128 128 128","max":"128 128 128"}],"operator":[{"name":"movement"},{"name":"alphafade","fadeintime":0,"fadeouttime":0.2}],"renderer":[{"name":"sprite"}]}"#.utf8)
        let file = try SceneParticleFile.read(data)
        let sims = try [UInt64(31),31,400].map { try SceneParticleSimulation(file,capacity:50,seed:$0) }
        var budget = 100_000
        for sim in sims { try sim.step(delta:0,pointer:.zero,bounds:.one,overrides:.init(),budget:&budget) }
        XCTAssertEqual(sims[0].particles.count,30)
        XCTAssertEqual(sims[0].particles.map(\.position),sims[1].particles.map(\.position))
        XCTAssertNotEqual(sims[0].particles.map(\.position),sims[2].particles.map(\.position))
        let peak = sims[0].particles.reduce(SIMD3<Float>.zero) { simd_max($0,abs($1.position)) }
        XCTAssertLessThanOrEqual(peak.x,40); XCTAssertGreaterThan(peak.y,20)
        let brightness = sims[0].particles.reduce(Float(0)) { $0+$1.tint.x*$1.alpha } / 30
        XCTAssertEqual(brightness,128/255,accuracy:0.001)
        try sims[0].step(delta:2,pointer:.zero,bounds:.one,overrides:.init(),budget:&budget)
        XCTAssertEqual(sims[0].deaths.count,30); XCTAssertTrue(sims[0].particles.isEmpty)
    }

    func testRealParticleScenes() async throws {
        guard let path = ProcessInfo.processInfo.environment["KINETIC_ENGINE_ASSETS"] else { throw XCTSkip("Set KINETIC_ENGINE_ASSETS for particle scenes") }
        let root = URL(fileURLWithPath:path).appendingPathComponent("assets")
        let walker = try XCTUnwrap(FileManager.default.enumerator(at:root.appendingPathComponent("scenes"),includingPropertiesForKeys:nil))
        let gpu = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:128,height:128,mipmapped:false)
        desc.storageMode = .shared; desc.usage = [.renderTarget,.shaderRead]
        let target = try XCTUnwrap(gpu.makeTexture(descriptor:desc))
        var verified = 0, failures = [String](), active = 0
        for file in walker.allObjects.compactMap({$0 as? URL}) where file.lastPathComponent == "scene.json" {
            let folder = file.deletingLastPathComponent()
            guard FileManager.default.fileExists(atPath:folder.appendingPathComponent("project.json").path) else { continue }
            let scene = try SceneFile.read(Data(contentsOf:file))
            guard scene.objects.contains(where:{ if case .particle = $0.content { return true }; return false }),
                  scene.objects.allSatisfy({ switch $0.content { case .particle,.image,.light,.group: return true; default: return false } }) else { continue }
            do {
                let engine = try ScenePlaybackEngine(root:folder,engineAssets:root,limits:.init(),viewport:CGSize(width:128,height:128))
                try await engine.render(into:target,time:0,pointer:.init(repeating:0.5))
                var before = [UInt8](repeating:0,count:128*128*4)
                before.withUnsafeMutableBytes { target.getBytes($0.baseAddress!,bytesPerRow:512,from:MTLRegionMake2D(0,0,128,128),mipmapLevel:0) }
                try await engine.render(into:target,time:2,pointer:.init(repeating:0.5))
                var after = before
                after.withUnsafeMutableBytes { target.getBytes($0.baseAddress!,bytesPerRow:512,from:MTLRegionMake2D(0,0,128,128),mipmapLevel:0) }
                if after != before { active += 1 }
                await engine.dispose()
                verified += 1
            } catch { failures.append("\(folder.lastPathComponent) \(error)") }
        }
        for f in failures { print("Particle scene failure: \(f)") }
        print("Particle scenes rendered \(verified)/\(verified+failures.count), changed \(active)")
        XCTAssertGreaterThan(verified,0); XCTAssertGreaterThan(active,0); XCTAssertTrue(failures.isEmpty)
    }
}
