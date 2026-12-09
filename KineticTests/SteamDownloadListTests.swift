import Combine
import XCTest
@testable import Kinetic

/// R4 用户要求：Poster 右下角圆环加粗；House 是按钮，向上弹出「正在下载」列表（名称、比例、胶囊进度条）。
@MainActor
final class SteamDownloadListTests: XCTestCase {
    func testTheRingIsThickerThanBefore() {
        XCTAssertGreaterThan(SteamDownloadRing.lineWidth, 2, "R4: the ring was 2 pt")
        XCTAssertLessThanOrEqual(SteamDownloadRing.lineWidth, 4, "Only a little thicker")
    }

    func testResolutionTagsBecomeAspectRatios() {
        typealias R = SteamResolutionTag
        XCTAssertEqual(R.ratioLabel(tags: ["Scene", "3840 x 2160"]), "16:9")
        XCTAssertEqual(R.ratioLabel(tags: ["Ultrawide 2560 x 1080"]), "21:9")
        XCTAssertEqual(R.ratioLabel(tags: ["Ultrawide 3440 x 1440"]), "21:9")
        XCTAssertEqual(R.ratioLabel(tags: ["Dual 3840 x 1080"]), "32:9")
        XCTAssertEqual(R.ratioLabel(tags: ["Triple 4096 x 768"]), "48:9")
        XCTAssertEqual(R.ratioLabel(tags: ["Portrait 1080 x 1920"]), "9:16")
        XCTAssertEqual(R.ratioLabel(tags: ["Portrait Standard Definition"]), "9:16")
        XCTAssertEqual(R.ratioLabel(tags: ["1920 x 1200"]), "16:10")
        XCTAssertEqual(R.ratioLabel(tags: ["Dynamic resolution"]), NSLocalizedString("steam.ratio.dynamic", comment: ""))
        XCTAssertNil(R.ratioLabel(tags: ["Other resolution", "Anime"]), "No guess without a resolution tag")
        XCTAssertNil(R.ratioLabel(tags: []))
    }

    func testRowsListOnlyActiveDownloadsInTheOrderTheyStarted() {
        let presentation = SteamDownloadPresentation()
        presentation.register(.init(id: "1", title: "极光", posterURL: nil, type: .video, tags: ["3840 x 2160"]))
        presentation.register(.init(id: "2", title: "雨夜", posterURL: nil, type: .web, tags: []))
        presentation.register(.init(id: "3", title: "完成", posterURL: nil, type: .scene, tags: []))
        let rows = presentation.downloadRows(tasks: ["2": .queued, "1": .downloading(progress: 0.4),
                                                     "3": .finished(UUID()), "4": .verifying])
        XCTAssertEqual(rows.map(\.id), ["1", "2", "4"], "Registration order; finished tasks leave the list")
        XCTAssertEqual(rows[0].title, "极光")
        XCTAssertEqual(rows[0].ratio, "16:9")
        XCTAssertEqual(rows[0].progress, 0.4)
        XCTAssertNil(rows[1].progress, "Queued has no invented percentage")
        XCTAssertNil(rows[1].ratio)
        XCTAssertEqual(rows[2].title, String(format: NSLocalizedString("steam.item.untitled", comment: ""), "4"),
                       "A download started elsewhere still appears")
        XCTAssertEqual(rows[2].progress, 1)
        XCTAssertTrue(presentation.downloadRows(tasks: ["1": .failed("x")]).isEmpty)
    }
}

/// 用户要求：下载进度条不反映真实进度，只是平滑动画，先快后慢、大致与下载完成的时间一致，完成时才到 100%。
@MainActor
final class SteamDownloadProgressAnimationTests: XCTestCase {
    typealias Curve = SteamDownloadProgressCurve
    private var suites: [String] = []
    private var roots: [URL] = []

    override func tearDown() {
        for suite in suites { UserDefaults().removePersistentDomain(forName: suite) }
        for root in roots { try? FileManager.default.removeItem(at: root) }
        super.tearDown()
    }

    private func makeDefaults() -> UserDefaults {
        let suite = "KineticDownloadPaceTests-\(UUID().uuidString)"
        suites.append(suite)
        return UserDefaults(suiteName: suite)!
    }

    func testTheBarMovesFastFirstThenSlowsAndWaitsNearNinetyPercent() {
        XCTAssertEqual(Curve.fraction(elapsed: 0, expected: 10), 0)
        XCTAssertGreaterThan(Curve.fraction(elapsed: 2.5, expected: 10), 0.3, "Fast at first")
        XCTAssertEqual(Curve.fraction(elapsed: 10, expected: 10), 0.9, accuracy: 0.0001, "About 90% at the expected time")
        XCTAssertLessThan(Curve.fraction(elapsed: 20, expected: 10), 0.95, "Slow crawl after the expected time")
        XCTAssertLessThan(Curve.fraction(elapsed: 10_000, expected: 10), 1, "Never 100% before the download finishes")
        XCTAssertEqual(Curve.fraction(elapsed: 5, expected: 0), 0)

        var previous = 0.0
        for step in 1...2_000 {
            let value = Curve.fraction(elapsed: Double(step) * 0.05, expected: 10)
            XCTAssertGreaterThan(value, previous, "Always moves forward")
            previous = value
        }
        // 90% 前后速度连续：不会在 90% 处突然停住或加速。
        let before = Curve.fraction(elapsed: 10, expected: 10) - Curve.fraction(elapsed: 9.99, expected: 10)
        let after = Curve.fraction(elapsed: 10.01, expected: 10) - Curve.fraction(elapsed: 10, expected: 10)
        XCTAssertEqual(after / before, 1, accuracy: 0.05)
    }

    func testExpectedTimeComesFromFileSizeAndEarlierDownloads() {
        let defaults = makeDefaults()
        let pace = SteamDownloadPace(defaults: defaults)
        XCTAssertEqual(pace.expectedDuration(bytes: 80_000_000), 6 + 10, accuracy: 0.001, "Startup + size ÷ default speed")
        XCTAssertEqual(pace.expectedDuration(bytes: nil), SteamDownloadPace.unknownSizeDuration)
        XCTAssertEqual(pace.expectedDuration(bytes: 0), SteamDownloadPace.unknownSizeDuration)

        // 大文件校准速度：80 MB 用了 26 s（启动 6 s）→ 4 MB/s，与默认 8 MB/s 各占一半。
        pace.record(bytes: 80_000_000, duration: 26)
        XCTAssertEqual(pace.bytesPerSecond, 6_000_000, accuracy: 1)
        XCTAssertEqual(pace.startup, 6, accuracy: 0.001)
        // 小文件校准启动用时。
        pace.record(bytes: 1_000_000, duration: 12)
        XCTAssertEqual(pace.startup, (6 + (12 - 1_000_000.0 / 6_000_000)) / 2, accuracy: 0.001)
        XCTAssertEqual(SteamDownloadPace(defaults: defaults).bytesPerSecond, 6_000_000, accuracy: 1, "Remembered")

        // 异常值被限制，不知道大小的不参与。
        pace.record(bytes: 80_000_000, duration: 1_000_000)
        XCTAssertGreaterThanOrEqual(pace.bytesPerSecond, (6_000_000 + SteamDownloadPace.speedRange.lowerBound) / 2 - 1)
        let speed = pace.bytesPerSecond, startup = pace.startup
        pace.record(bytes: nil, duration: 3)
        XCTAssertEqual(pace.bytesPerSecond, speed)
        XCTAssertEqual(pace.startup, startup)
    }

    func testDownloadsShowASmoothEstimateAndOnlyReachTheEndWhenDone() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("KineticPace-\(UUID().uuidString)", isDirectory: true)
        roots.append(root)
        let installation = makeInstalledSteamDownloader(at: root.appendingPathComponent("DepotDownloader", isDirectory: true))
        let defaults = makeDefaults()
        defaults.set("wu", forKey: SteamAcquisitionService.usernameKey)
        defaults.set(10.0, forKey: SteamDownloadPace.startupKey)
        let library = WallpaperLibrary(storage: LibraryStorageLocation(rootURL: root.appendingPathComponent("Library")))
        let fake = FakeSteamDownloader()
        var running: FakeSteamDownloaderProcess?
        fake.configure = { process in
            process.script = { process in
                process.emit("Logging 'wu' into Steam3...\nDone!\nGot 3 licenses for account!\n")
                running = process
            }
        }
        let service = SteamAcquisitionService(installation: installation, library: library, defaults: defaults,
                                              makeProcess: fake.factory)
        service.progressInterval = 0.02
        var seen: [Double] = []
        let observation = service.$tasks.sink { tasks in
            if case .downloading(let progress?) = tasks["7"] { seen.append(progress) }
        }
        defer { observation.cancel() }

        let item = SteamWorkshopItemInfo(workshopID: "7", title: "极光", fileSize: 33)
        let acquisition = Task { await service.acquire(item) }
        try await waitForSteam { running != nil && (seen.last ?? 0) > 0.02 }
        XCTAssertEqual(seen, seen.sorted(), "Only moves forward")
        XCTAssertLessThan(seen.last ?? 1, 0.9, "Still well before the end while the download is running")

        let content = installation.contentURL(for: "7")
        try FileManager.default.createDirectory(at: content, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["title": "极光", "type": "web", "file": "index.html"])
            .write(to: content.appendingPathComponent("project.json"))
        try Data("<html><body>kinetic</body></html>".utf8).write(to: content.appendingPathComponent("index.html"))
        running?.emit("100.00% index.html\nTotal downloaded: 33 bytes (33 bytes uncompressed) from 1 depots\n")
        running?.finish(0)
        let wallpaper = try await acquisition.value.get()
        XCTAssertEqual(service.tasks["7"], .finished(wallpaper.id))
        XCTAssertFalse(seen.contains { $0 >= 1 }, "100% only comes from verifying, after the download finished")
        XCTAssertEqual(SteamDownloadPace(defaults: defaults).startup, (10 + SteamDownloadPace.startupRange.lowerBound) / 2,
                       accuracy: 0.001, "A fast small download teaches a shorter startup")
        XCTAssertEqual(fake.processes.count, 1, "One download run (also keeps the fake downloader alive)")
    }
}
