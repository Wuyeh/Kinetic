import AppKit
import Metal
import XCTest
@testable import KineticSceneRuntime

@MainActor final class SceneEngineSelectionTests: XCTestCase {
    func testOwnPlaybackPausePropertiesAndTeardown() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let files = ["project.json":#"{"type":"scene","general":{"properties":{"enabled":{"type":"bool","value":true}}}}"#,
                     "scene.json":#"{"general":{"orthogonalprojection":{"width":16,"height":16},"clearcolor":"0 0 0"},"objects":[{"id":1,"visible":{"value":true,"user":"enabled"},"image":"model.json","origin":"8 8 0","size":"16 16","alpha":{"value":0,"script":"export function update(){return Math.min(1,engine.runtime*8);}"} }]}"#,
                     "model.json":#"{"material":"m.json"}"#,"m.json":#"{"passes":[{"shader":"solidcolor","constantshadervalues":{"g_Color":"1 1 1 1"}}]}"#]
        for (name,body) in files { try Data(body.utf8).write(to:root.appendingPathComponent(name)) }
        let runtime = KineticSceneRuntime(root:root,collectPerformanceDiagnostics:true)
        runtime.engineForTesting = .own
        runtime.displayView.frame = CGRect(x:0,y:0,width:16,height:16)
        try await runtime.prepare()
        XCTAssertTrue(runtime.usesOwnEngine); XCTAssertTrue(runtime.usesFullEngine)
        let first = try XCTUnwrap(runtime.preparedFrame?.dataProvider?.data)
        await runtime.setPreviewFrameRateCeiling(9); await runtime.setAdaptiveFrameRateThrottle(true)
        runtime.play(); try await Task.sleep(nanoseconds:150_000_000)
        let changed = await runtime.capturePreviewFrame()
        XCTAssertNotEqual(first as Data,changed?.dataProvider?.data as Data?)
        runtime.pause()
        let paused = await runtime.capturePreviewFrame()
        let pausedAgain = await runtime.capturePreviewFrame()
        XCTAssertEqual(paused?.dataProvider?.data as Data?,pausedAgain?.dataProvider?.data as Data?)
        let snapshot = await runtime.performanceSnapshot()
        let native = await runtime.scenePerformanceSnapshot()
        XCTAssertEqual(native?.rendererID,snapshot?.rendererID); XCTAssertEqual(native?.renderedFrames,snapshot?.renderedFrames)
        XCTAssertEqual(snapshot?.preferredFPS,9); XCTAssertEqual(snapshot?.isPaused,true)
        XCTAssertGreaterThan(snapshot?.renderedFrames ?? 0,1)
        let applied = try await runtime.updatePropertyValues(["enabled":.bool(false)])
        XCTAssertTrue(applied)
        let hidden = await runtime.capturePreviewFrame()
        XCTAssertEqual(first as Data,hidden?.dataProvider?.data as Data?)
        runtime.resume(); runtime.setMuted(false)
        await runtime.disposeAwaitingResources()
        XCTAssertTrue(runtime.isDisposed); XCTAssertEqual(runtime.residentTextureBytes,0)
        let gone = await runtime.capturePreviewFrame()
        XCTAssertNil(gone)
    }

    func testPairedParticleStatistics() async throws {
        guard let path=ProcessInfo.processInfo.environment["KINETIC_ENGINE_ASSETS"] else { throw XCTSkip("Set local engine resources") }
        let assets=URL(fileURLWithPath:path)
        let window=NSWindow(contentRect:CGRect(x:0,y:0,width:256,height:256),styleMask:[.borderless],backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        defer { window.close() }
        for name in ["lifetimerandom","sizerandom","colorrandom"] {
            let root=assets.appendingPathComponent("assets/scenes/particleelementpreviews/"+name)
            for choice in [KineticSceneRuntime.EngineChoice.reference,.own] {
                let runtime=KineticSceneRuntime(root:root,engineAssets:assets,collectPerformanceDiagnostics:true)
                runtime.engineForTesting=choice;runtime.displayView.frame=window.contentView!.bounds
                window.contentView?.addSubview(runtime.displayView)
                try await runtime.prepare()
                runtime.play();try await Task.sleep(nanoseconds:500_000_000)
                _ = await runtime.capturePreviewFrame()
                let result = await runtime.performanceSnapshot()
                let sample=try XCTUnwrap(result)
                XCTAssertGreaterThan(sample.activeParticles,0)
                print("Particle count comparison \(name) \(choice) \(sample.activeParticles)")
                await runtime.disposeAwaitingResources();runtime.displayView.removeFromSuperview()
            }
        }
    }

    func testBothEnginesPrepareSameProjectAndRealPackage() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let base = env["KINETIC_ENGINE_ASSETS"], let real = env["KINETIC_ENGINE_CORPUS_SCENES"], !real.contains("\n") else {
            throw XCTSkip("Set local engine and package paths")
        }
        let assets = URL(fileURLWithPath:base), scene = assets.appendingPathComponent("assets/scenes/particleelementpreviews/lifetimerandom")
        for choice in [KineticSceneRuntime.EngineChoice.reference,.own] {
            let runtime = KineticSceneRuntime(root:scene,engineAssets:assets)
            runtime.engineForTesting = choice
            runtime.displayView.frame = CGRect(x:0,y:0,width:128,height:128)
            do { try await runtime.prepare() } catch { XCTFail("Paired engine \(choice) preparation: \(error)"); return }; XCTAssertNotNil(runtime.preparedFrame)
            XCTAssertEqual(runtime.usesOwnEngine,choice == .own)
            await runtime.disposeAwaitingResources()
        }
        let runtime = KineticSceneRuntime(root:URL(fileURLWithPath:real),engineAssets:assets)
        runtime.engineForTesting = .own
        runtime.displayView.frame = CGRect(x:0,y:0,width:320,height:180)
        do { try await runtime.prepare() } catch { XCTFail("Packaged scene preparation: \(error)"); return }; runtime.play()
        let frame = await runtime.capturePreviewFrame(); XCTAssertNotNil(frame)
        await runtime.disposeAwaitingResources()
    }
}
