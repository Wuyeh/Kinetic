import AppKit
import AVFoundation
import Darwin
import KineticSceneRuntime
import KineticWPEEngine
import Metal
import WebKit
import XCTest
@testable import Kinetic

/// Explicit, long-running benchmark. No Library writes, permission requests,
/// downloads, user settings changes, or system wallpaper changes.
/// Enable with TEST_RUNNER_KINETIC_PERFORMANCE_BENCHMARK=1 when invoking Xcode.
@MainActor
final class PerformanceBaselineTests: XCTestCase {
    private var rows: [[String: Any]] = []
    private let renderers = NSHashTable<AnyObject>.weakObjects()
    private let webViews = NSHashTable<WKWebView>.weakObjects()
    private var preview: DisplayScenePreview?
    private var activeSessionCount = 0
    private var assets: URL?
    private var stage = "before"
    private let measurementDevice = MTLCreateSystemDefaultDevice()

    func testProductionRendererMatrixAndRepeatedTeardown() async throws {
        guard ProcessInfo.processInfo.environment["KINETIC_PERFORMANCE_BENCHMARK"] == "1" else {
            throw XCTSkip("Explicit 30-second performance matrix; use Tools/Performance/run_benchmark.sh")
        }
        stage = ProcessInfo.processInfo.environment["KINETIC_PERFORMANCE_STAGE"] ?? "before"
        let directory = TestWorkspaceDirectory.make(".build/PerformanceMilestone/Fixtures")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixtures = try XCTUnwrap(Bundle.main.url(forResource: "scene-full-sample", withExtension: nil, subdirectory: "Fixtures"))
        let a = Wallpaper(name: "ordinary-A", type: .scene, source: .local, resourceURL: fixtures.appendingPathComponent("warm"))
        let b = Wallpaper(name: "ordinary-B", type: .scene, source: .local, resourceURL: fixtures.appendingPathComponent("cool"))
        let managed = EngineAssetsStore.standardManagedInstallURL()
        assets = EngineAssetsStore.assetsFolder(in: managed)
        let wallpapers = try LibraryStorageLocation.standard().wallpapersDirectoryURL
        let enumerator = FileManager.default.enumerator(at: wallpapers, includingPropertiesForKeys: [.isDirectoryKey],
                                                      options: [.skipsHiddenFiles])
        var highRoot: URL?
        while let file = enumerator?.nextObject() as? URL {
            if file.lastPathComponent == "3589454154", FileManager.default.fileExists(atPath: file.appendingPathComponent("project.json").path) {
                highRoot = file; break
            }
        }
        let high = Wallpaper(name: "high-3589454154", type: .scene, source: .steam,
                             resourceURL: try XCTUnwrap(highRoot, "The user's Saturn sample must be present; do not substitute a tiny fixture"))
        let sourceVideo = try XCTUnwrap(Bundle.main.url(forResource: "loop", withExtension: "mp4", subdirectory: "Fixtures"))
        let video = Wallpaper(name: "video-AVFoundation", type: .video, source: .local, resourceURL: sourceVideo)
        let webRoot = directory.appendingPathComponent("web")
        try FileManager.default.createDirectory(at: webRoot, withIntermediateDirectories: true)
        try """
        <!doctype html><html><body style="background:#245;overflow:hidden"><div id="moving" style="width:80px;height:80px;background:#fc5"></div><script>
        window.performanceFrames=0;function tick(t){window.performanceFrames++;document.getElementById('moving').style.transform='translateX('+((Math.sin(t/1000)+1)*80)+'px)';requestAnimationFrame(tick)}requestAnimationFrame(tick);
        </script></body></html>
        """.write(to: webRoot.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        let web = Wallpaper(name: "web-local-RAF", type: .web, source: .local, resourceURL: webRoot)
        let host = PerformanceBenchmarkHost(size: .init(width: 1512, height: 982))
        defer { preview?.stop(); host.stop(); host.window.close(); saveReport() }
        if ProcessInfo.processInfo.environment["KINETIC_PERFORMANCE_GROUP"] == "lifetime" {
            try await repeatedLifetime(high, host: host)
            return
        }
        if ProcessInfo.processInfo.environment["KINETIC_PERFORMANCE_GROUP"] == "preview" {
            try await previewCycle(high, host: host)
            return
        }
        if ProcessInfo.processInfo.environment["KINETIC_PERFORMANCE_GROUP"] == "resources" {
            try await resourceSharingCycle(high, host: host)
            return
        }
        if ProcessInfo.processInfo.environment["KINETIC_PERFORMANCE_GROUP"] == "policy" {
            try await policyCycle(high, host: host)
            return
        }
        if ProcessInfo.processInfo.environment["KINETIC_PERFORMANCE_GROUP"] == "modelSources" {
            try await cycle(high, name: "P2.modelSource", host: host)
            return
        }
        let remaining = ProcessInfo.processInfo.environment["KINETIC_PERFORMANCE_GROUP"] == "switches"
        if !remaining {
        try await sample("A.noWallpaper.before", seconds: 2)
        try await sample("A.noWallpaper.stable30", seconds: 30)
        try await sample("A.noWallpaper.afterStop30", seconds: 30)
        try await cycle(video, name: "B.video", host: host)
        try await cycle(web, name: "C.web", host: host)
        try await cycle(a, name: "D.scene", host: host, pauseResume: true)
        try await cycle(high, name: "E.highScene.first", host: host)
        try await cycle(high, name: "E.highScene.repeat", host: host)

        try await resourceSharingCycle(high, host: host)

        try await previewCycle(high, host: host)
        }

        // Existing Apply / Crossfade pipeline, with a test window replacing
        // only the desktop host. Do not retain renderers in the factory.
        let runtime = WallpaperRuntimeManager(desktop: CrossfadeDesktopHost(desktop: host)) { [weak self] wallpaper in
            let renderer = SceneRenderer(wallpaper: wallpaper, engineAssets: self?.assets,
                                         collectPerformanceDiagnostics: true)
            self?.renderers.add(renderer); return renderer
        }
        defer { runtime.shutdown() }
        try await sample("H.switches.before", seconds: 2)
        for (index, wallpaper) in [a, b, high, a].enumerated() {
            runtime.apply(wallpaper)
            try await waitUntil { runtime.state.activeWallpaperID == wallpaper.id }
            try await Task.sleep(nanoseconds: 1_000_000_000)
            activeSessionCount = 1
            try await sample("H.switches.\(index).\(wallpaper.name).stable30", seconds: 30)
        }
        runtime.stop(); activeSessionCount = 0
        try await sample("J.switches.afterStop30", seconds: 30)
        XCTAssertEqual(liveSceneRenderers.count, 0, "No benchmark scene remains active after Stop")
        XCTAssertEqual(webViews.allObjects.count, 0, "Replaced WebViews must be released")
        saveReport()
    }

    private func resourceSharingCycle(_ high: Wallpaper, host: PerformanceBenchmarkHost) async throws {
        // Independent windows compare resource duplication, not physical dual displays.
        let second = PerformanceBenchmarkHost(size: .init(width: 1512, height: 982))
        defer { second.stop(); second.window.close() }
        try await sample("F.twoSessions.before", seconds: 2)
        let firstRenderer = try await prepare(high, host: host)
        let secondRenderer = try await prepare(high, host: second)
        activeSessionCount = 2
        try await sample("F.twoSessions.stable30", seconds: 30)
        await dispose(firstRenderer); await dispose(secondRenderer); host.stop(); second.stop(); activeSessionCount = 0
        try await sample("F.twoSessions.afterStop30", seconds: 30)

    }
    private func policyCycle(_ high: Wallpaper, host: PerformanceBenchmarkHost) async throws {
        let suite = "Kinetic.Performance.Policy." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = SettingsStore(defaults: defaults)
        settings.set(\.performanceMode, to: .highQuality)
        let controller = AdaptiveFrameRateController(settings: settings, monitor: nil, thermalState: { .nominal })
        defer { controller.shutdown() }
        try await sample("P4.policy.before", seconds: 2)
        let renderer = try await prepare(high, host: host); activeSessionCount = 1
        try await sample("P4.highQuality.stable30", seconds: 30)
        let scene = try XCTUnwrap(renderer as? SceneRenderer)
        let time = scene.scene.sceneTime
        settings.set(\.performanceMode, to: .energySaving)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertGreaterThanOrEqual(scene.scene.sceneTime, time)
        XCTAssertEqual(controller.reason, .energySaving)
        try await sample("P4.energySaving.stable30", seconds: 30)
        renderer.pause()
        settings.set(\.performanceMode, to: .highQuality)
        try await sample("P4.manualPause.stable30", seconds: 30)
        renderer.resume()
        try await sample("P4.restored.stable30", seconds: 30)
        await dispose(renderer); host.stop(); activeSessionCount = 0
        try await sample("P4.afterStop30", seconds: 30)
    }
    private func previewCycle(_ high: Wallpaper, host: PerformanceBenchmarkHost) async throws {
        try await sample("G.preview.before", seconds: 2)
        let desktop = try await prepare(high, host: host); activeSessionCount = 1
        let previewHost = PerformanceBenchmarkHost(size: .init(width: 700, height: 454))
        let draft = DisplayScenePreview(collectPerformanceDiagnostics: true,
                                       idleFrameRateCeiling: stage == "before" ? 30 : DisplayScenePreview.idleFramesPerSecond); preview = draft
        draft.surface.frame = previewHost.window.contentView!.bounds
        previewHost.window.contentView!.addSubview(draft.surface)
        draft.update(high, values: [:], fit: .automatic, aspect: 1512 / 982)
        try await waitUntil { !draft.isPreparing }
        XCTAssertNil(draft.error)
        if let renderer = draft.renderer { renderers.add(renderer) }
        try await Task.sleep(nanoseconds: 600_000_000)
        try await sample("G.preview.stable30", seconds: 30)
        let original = try XCTUnwrap(draft.renderer)
        let sceneTime = original.scene.sceneTime
        draft.update(high, values: [:], fit: .fit, aspect: 1512 / 982)
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertTrue(draft.renderer === original)
        XCTAssertGreaterThanOrEqual(original.scene.sceneTime, sceneTime)
        let editing = await original.scene.performanceSnapshot()
        XCTAssertEqual(editing?.preferredFPS, DisplayScenePreview.editingFramesPerSecond)
        try await Task.sleep(nanoseconds: 600_000_000)
        let settled = await original.scene.performanceSnapshot()
        XCTAssertEqual(settled?.preferredFPS, draft.idleFrameRateCeiling)
        XCTAssertTrue(draft.renderer === original)
        XCTAssertGreaterThanOrEqual(original.scene.sceneTime, sceneTime)
        try await sample("G.preview.edited30", seconds: 30)
        draft.stop(); preview = nil; previewHost.window.close()
        try await sample("G.preview.closed30", seconds: 30)
        await dispose(desktop); host.stop(); activeSessionCount = 0
        try await sample("G.preview.afterStop30", seconds: 30)
    }
    private func make(_ wallpaper: Wallpaper) -> any WallpaperRenderer {
        switch wallpaper.type {
        case .scene: return SceneRenderer(wallpaper: wallpaper, engineAssets: assets, collectPerformanceDiagnostics: true)
        case .web: return WebRenderer(wallpaper: wallpaper, allowsNetwork: false)
        case .video: return VideoRenderer(wallpaper: wallpaper, options: .init())
        }
    }
    private func repeatedLifetime(_ wallpaper: Wallpaper, host: PerformanceBenchmarkHost) async throws {
        try await sample("P1.launch", seconds: 2)
        try await mappingCheckpoint("launch")
        for index in 1...3 {
            var renderer: (any WallpaperRenderer)? = try await prepare(wallpaper, host: host)
            activeSessionCount = 1
            try await sample("P1.high.\(index).stable30", seconds: 30)
            try await mappingCheckpoint("high-\(index)")
            if let current = renderer { await dispose(current) }
            renderer = nil; host.stop(); activeSessionCount = 0
            try await sample("P1.high.\(index).afterStop30", seconds: 30)
            XCTAssertEqual(renderers.allObjects.count, 0, "Retired renderer wrappers must deallocate, not only report disposed")
            try await mappingCheckpoint("stop-\(index)")
        }
    }
    private func mappingCheckpoint(_ phase: String) async throws {
        // The external tool samples only this test host's address-space summary
        // outside the timed CPU/FPS interval. Never inspect another application.
        print("KINETIC_LIFETIME_MAPPING \(getpid()) \(phase)")
        fflush(nil)
        try await Task.sleep(nanoseconds: 8_000_000_000)
    }
    private func prepare(_ wallpaper: Wallpaper, host: PerformanceBenchmarkHost) async throws -> any WallpaperRenderer {
        let renderer = make(wallpaper)
        renderers.add(renderer)
        renderer.displayView.frame = host.window.contentView!.bounds
        do { try await renderer.prepare() } catch { await dispose(renderer); throw error }
        XCTAssertTrue(host.present(renderer.displayView)); renderer.setMuted(true); renderer.play()
        if let web = (renderer as? WebRenderer)?.contentView.webView { webViews.add(web) }
        return renderer
    }
    private func cycle(_ wallpaper: Wallpaper, name: String, host: PerformanceBenchmarkHost, pauseResume: Bool = false) async throws {
        try await sample(name + ".before", seconds: 2)
        var renderer: (any WallpaperRenderer)? = try await prepare(wallpaper, host: host)
        activeSessionCount = 1
        try await sample(name + ".stable30", seconds: 30)
        if pauseResume {
            renderer?.pause(); try await sample("I.pause.stable30", seconds: 30)
            renderer?.resume(); try await sample("I.resume.stable30", seconds: 30)
        }
        if let current = renderer { await dispose(current) }
        renderer = nil; host.stop(); activeSessionCount = 0
        try await sample(name + ".afterStop30", seconds: 30)
    }
    private func dispose(_ renderer: any WallpaperRenderer) async {
        renderer.displayView.removeFromSuperview()
        if let scene = renderer as? SceneRenderer { await scene.scene.disposeAwaitingResources() }
        renderer.dispose()
    }
    private var liveSceneRenderers: [SceneRenderer] {
        renderers.allObjects.compactMap { $0 as? SceneRenderer }.filter { !$0.scene.isDisposed }
    }
    private func sample(_ name: String, seconds: Int) async throws {
        let start = ProcessInfo.processInfo.systemUptime, cpu = cpuTime()
        let scenesBefore = await sceneSnapshots()
        let webBefore = await webFrames()
        var footprint: [UInt64] = []
        for _ in 0..<seconds {
            try await Task.sleep(nanoseconds: 1_000_000_000)
            let state = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
            guard !(state["CGSSessionScreenIsLocked"] as? Bool ?? false) else {
                throw NSError(domain: "PerformanceBenchmark.Locked", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "Locked samples are not a visible-desktop baseline"])
            }
            footprint.append(memory())
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let scenesAfter = await sceneSnapshots(), webAfter = await webFrames()
        let previous = Dictionary(uniqueKeysWithValues: scenesBefore.map { ($0.rendererID, $0) })
        let frames = scenesAfter.reduce(UInt64(0)) { sum, value in
            let start = previous[value.rendererID]?.renderedFrames ?? value.renderedFrames
            return sum + (value.renderedFrames >= start ? value.renderedFrames - start : 0)
        }
        let wall = scenesAfter.reduce(0.0) { sum, value in
            sum + max(0, value.frameWallSeconds - (previous[value.rendererID]?.frameWallSeconds ?? value.frameWallSeconds))
        }
        let gpuDelta = scenesAfter.reduce(0.0) { sum, value in
            sum + max(0, (value.gpuSeconds ?? 0) - (previous[value.rendererID]?.gpuSeconds ?? value.gpuSeconds ?? 0))
        }
        var row: [String: Any] = ["phase": name, "elapsedSeconds": elapsed, "memoryBytes": footprint.last ?? 0,
            "peakMemoryBytes": footprint.max() ?? 0, "cpuPercent": (cpuTime()-cpu)/elapsed*100,
            "rendererCount": scenesAfter.count, "previewCount": preview?.renderer == nil ? 0 : 1,
            "webViewCount": webViews.allObjects.count, "activeTestSurfaceCount": activeSessionCount,
            "retainedRendererWrapperCount": renderers.allObjects.count,
            "pid": getpid(),
            "sampleConfiguration": "optimised Debug, production adapters, no user desktop changes",
            "sharedImmutableModels": ProcessInfo.processInfo.environment["WPE_SHARE_IMMUTABLE_MODELS"] != "0",
            "webProcessMemoryIncluded": false, "physicalDisplayCount": NSScreen.screens.count,
            "physicalDisplayPixels": NSScreen.screens.map { [Int($0.frame.width*$0.backingScaleFactor), Int($0.frame.height*$0.backingScaleFactor)] },
            "textureBytesEstimate": scenesAfter.reduce(0) { $0+$1.textureBytes },
            "renderTargetBytesEstimate": scenesAfter.reduce(0) { $0+$1.renderTargetBytes },
            "activeParticles": scenesAfter.reduce(0) { $0+$1.activeParticles },
            "widgetSamplingHz": 0,
            "sceneDetails": scenesAfter.map { ["rendererID": $0.rendererID.uuidString,
                "preferredFPS": $0.preferredFPS, "isPaused": $0.isPaused] as [String: Any] }]
        row["metalDeviceAllocatedBytes"] = measurementDevice?.currentAllocatedSize
        var mallocStatistics = malloc_statistics_t()
        malloc_zone_statistics(nil, &mallocStatistics)
        row["mallocBytesInUse"] = mallocStatistics.size_in_use
        row["mallocBytesAllocated"] = mallocStatistics.size_allocated
        if !scenesAfter.isEmpty {
            row["sceneFPS"] = Double(frames)/elapsed
            row["frameWallMilliseconds"] = frames > 0 ? wall/Double(frames)*1000 : 0
            row["deviceAllocatedBytes"] = scenesAfter.first?.deviceAllocatedBytes
            if !scenesAfter.compactMap(\.gpuSeconds).isEmpty { row["gpuCommandSecondsPerSecond"] = gpuDelta/elapsed }
        }
        if let webBefore, let webAfter { row["webRAFPerSecond"] = Double(webAfter-webBefore)/elapsed }
        rows.append(row)
        let data = try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys])
        print("KINETIC_PERFORMANCE " + String(decoding: data, as: UTF8.self))
        saveReport()
    }
    private func sceneSnapshots() async -> [KineticScenePerformanceSnapshot] {
        var values: [KineticScenePerformanceSnapshot] = []
        for renderer in liveSceneRenderers { if let value = await renderer.scene.performanceSnapshot() { values.append(value) } }
        return values
    }
    private func webFrames() async -> Int? {
        guard let web = webViews.allObjects.first else { return nil }
        return try? await web.evaluateJavaScript("window.performanceFrames") as? Int
    }
    private func waitUntil(_ predicate: () -> Bool) async throws {
        let end = ProcessInfo.processInfo.systemUptime + 90
        while !predicate() {
            if ProcessInfo.processInfo.systemUptime > end { throw NSError(domain: "PerformanceBenchmark", code: 1) }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }
    private func memory() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride/MemoryLayout<natural_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }
    private func cpuTime() -> Double {
        var value = rusage(); getrusage(RUSAGE_SELF, &value)
        return Double(value.ru_utime.tv_sec+value.ru_stime.tv_sec) + Double(value.ru_utime.tv_usec+value.ru_stime.tv_usec)/1_000_000
    }
    private func saveReport() {
        guard !rows.isEmpty, let data = try? JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted,.sortedKeys]) else { return }
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.json")
        attachment.name = "Performance-" + stage; attachment.lifetime = .keepAlways; add(attachment)
    }
}

@MainActor private final class PerformanceBenchmarkHost: DesktopContentHost {
    let window: NSWindow
    init(size: CGSize) {
        window = NSWindow(contentRect: .init(origin: .init(x: 0, y: 0), size: size), styleMask: .borderless,
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.orderFront(nil)
    }
    func present(_ contentView: NSView) -> Bool {
        window.contentView?.subviews.forEach { $0.removeFromSuperview() }
        contentView.frame = window.contentView!.bounds; contentView.autoresizingMask = [.width,.height]
        window.contentView?.addSubview(contentView); window.orderFront(nil); return true
    }
    func stop() { window.contentView?.subviews.forEach { $0.removeFromSuperview() } }
}
