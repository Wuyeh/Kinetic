import AppKit
import XCTest
@testable import Kinetic

@MainActor private final class SwitchHost: DesktopContentHost {
    var content: NSView?
    func present(_ contentView: NSView) -> Bool { content = contentView; return true }
    func stop() { content = nil }
}

@MainActor private final class SwitchRenderer: WallpaperRenderer {
    let wallpaper: Wallpaper
    let displayView = NSView()
    var onFailure: (@MainActor (Error) -> Void)?
    init(_ wallpaper: Wallpaper) { self.wallpaper = wallpaper }
    func prepare() async throws {}
    func play() {}; func pause() {}; func resume() {}
    func setMuted(_ muted: Bool) {}; func dispose() {}
}

/// Stands in for NSWorkspace so the tests never change the real desktop picture.
@MainActor private final class SwitchPictures: SystemDesktopPictures {
    var current: [DisplayID: SystemDesktopPicture] = [:]
    var sets: [(DisplayID, SystemDesktopPicture)] = []
    func current(on display: DisplayID) -> SystemDesktopPicture? { current[display] }
    func set(_ picture: SystemDesktopPicture, on display: DisplayID) throws {
        sets.append((display, picture)); current[display] = picture
    }
}

@MainActor private final class FakeAgent: LoginItemService {
    var status: LoginItemStatus = .disabled
    var registrations = 0, unregistrations = 0
    func register() throws { registrations += 1; status = .enabled }
    func unregister() throws { unregistrations += 1; status = .disabled }
    func openSystemSettings() {}
}

@MainActor
final class SystemPictureSwitchTests: XCTestCase {
    private var root: URL!
    private var coversFolder: URL!
    private var library: WallpaperLibrary!
    private var runtime: WallpaperRuntimeManager!
    private var settings: SettingsStore!
    private var pictures: SwitchPictures!
    private var provider: SystemWallpaperProvider!
    private var covers: SystemWallpaperCovers!
    private var store: SystemPictureStateStore!
    private var captured = 0
    private var suite = ""
    private let a = DisplayID("display-a"), b = DisplayID("display-b")
    private let photoA = SystemDesktopPicture(url: URL(fileURLWithPath: "/Users/me/Pictures/photo-a.jpg"), scaling: 3, allowClipping: true)
    private let photoB = SystemDesktopPicture(url: URL(fileURLWithPath: "/Users/me/Pictures/photo-b.jpg"))
    private let defaultPicture = SystemDesktopPicture(url: URL(fileURLWithPath: "/System/Library/CoreServices/Fake.heic"))

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SystemPictureSwitch-" + UUID().uuidString, isDirectory: true)
        coversFolder = root.appendingPathComponent("Pictures/Kinetic", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        library = WallpaperLibrary(storage: .init(rootURL: root))
        runtime = WallpaperRuntimeManager(makeRenderer: { SwitchRenderer($0) })
        runtime.addDisplay(a, host: SwitchHost()); runtime.addDisplay(b, host: SwitchHost())
        suite = "Kinetic.SystemPictureSwitch.Tests." + UUID().uuidString
        settings = SettingsStore(defaults: UserDefaults(suiteName: suite)!)
        // 同步为系统壁纸 is off by default; most tests check that a picked cover also wins over it.
        settings.set(\.systemWallpaperSyncEnabled, to: true)
        pictures = SwitchPictures()
        pictures.current = [a: photoA, b: photoB]
        store = SystemPictureStateStore(directory: root.appendingPathComponent("Group", isDirectory: true))
        covers = SystemWallpaperCovers(storage: .init(rootURL: root), library: library, folder: coversFolder,
                                       render: { _ in SystemWallpaperCovers.compose(SystemPictureSwitchTests.image(width: 32, height: 20)) })
        provider = SystemWallpaperProvider(storage: .init(rootURL: root), settings: settings, runtime: runtime, library: library,
                                           editor: nil, pictures: pictures, capture: { [unowned self] _, _ in
                                               self.captured += 1
                                               return .init(image: Self.image(width: 16, height: 9))
                                           }, fallback: defaultPicture, settleDelay: 1_000, coversFolder: coversFolder)
    }

    override func tearDown() async throws {
        covers?.stop(); provider?.shutdown(); runtime?.shutdown()
        covers = nil; provider = nil; runtime = nil
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    nonisolated private static func image(width: Int, height: Int) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.8, green: 0.3, blue: 0.2, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    private func wallpapers(_ names: [String]) throws -> [Wallpaper] {
        try names.map { name in
            let value = Wallpaper(name: name, type: .video, source: .local,
                                  resourceURL: root.appendingPathComponent(UUID().uuidString + ".mp4"))
            try Data("video".utf8).write(to: value.resourceURL); try library.add(value); return value
        }
    }

    private func settle() async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while runtime.summary.displays.contains(where: { $0.runtime.preparingWallpaperID != nil }) {
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw DisplayEditingError.timedOut }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    private func coverFiles() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: coversFolder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    private func stillFiles() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: provider.folder.path))?.sorted() ?? []
    }

    private func picture(_ url: URL) -> SystemDesktopPicture { SystemDesktopPicture(url: url) }

    private func makeSwitcher(agent: FakeAgent? = nil) -> SystemPictureSwitcher {
        SystemPictureSwitcher(settings: settings, runtime: runtime, library: library, covers: covers, provider: provider,
                              pictures: pictures, agent: agent ?? FakeAgent(), store: store, interval: 1_000) { [unowned self] wallpaper, display in
            self.runtime.apply(wallpaper, to: display)
        }
    }

    // MARK: - Watcher

    private func makeWatcher(_ read: @escaping () -> [String: SystemDesktopPicture]) -> SystemPictureWatcher {
        SystemPictureWatcher(read: read, isCover: { [coversFolder] in SystemPictureShare.isFile($0, directlyIn: coversFolder!) },
                             isKinetic: { [coversFolder, provider] in
                                 SystemPictureShare.isFile($0, directlyIn: coversFolder!) || provider!.isStill($0)
                             }, store: store, interval: 1_000)
    }

    func testWatcherReportsOnlyChangesAndRemembersTheUsersOwnPicture() {
        var now = ["display-a": photoA]
        let watcher = makeWatcher { now }
        var changes: [SystemPictureWatcher.Change] = []
        watcher.onChange = { changes.append($0) }
        watcher.baseline()
        watcher.poll()
        XCTAssertTrue(changes.isEmpty, "the starting picture is not a choice")

        let cover = coversFolder.appendingPathComponent("Sea (12345678).jpg")
        now["display-a"] = picture(cover)
        watcher.poll()
        XCTAssertEqual(changes, [.cover(display: "display-a", url: cover, previous: photoA)])

        now["display-a"] = photoB
        watcher.poll()
        XCTAssertEqual(changes.last, .other(display: "display-a", picture: photoB, replacedKinetic: true))
        XCTAssertEqual(watcher.userPicture(on: "display-a"), photoB)
        XCTAssertEqual(store.load().userPictures["display-a"], photoB, "shared with the agent")

        now["display-a"] = photoA
        watcher.poll()
        XCTAssertEqual(changes.last, .other(display: "display-a", picture: photoA, replacedKinetic: false))

        now["display-b"] = picture(cover)
        watcher.poll()
        XCTAssertEqual(changes.count, 3, "a newly connected display starts from its picture")
    }

    func testWatcherIgnoresPicturesKineticSetItself() {
        var now = ["display-a": photoA]
        let watcher = makeWatcher { now }
        var changes: [SystemPictureWatcher.Change] = []
        watcher.onChange = { changes.append($0) }
        watcher.baseline()
        let still = provider.folder.appendingPathComponent("still.png")
        now["display-a"] = picture(still)
        watcher.expect(still, on: "display-a")
        watcher.poll()
        now["display-a"] = photoA
        watcher.expect(photoA.url, on: "display-a")
        watcher.poll()
        XCTAssertTrue(changes.isEmpty)
        XCTAssertEqual(watcher.userPicture(on: "display-a"), photoA, "Kinetic's still is never remembered as the user's picture")
    }

    func testWatcherLoadsRememberedPicturesFromTheSharedState() {
        store.update { $0.userPictures["display-a"] = photoB }
        let watcher = makeWatcher { [:] }
        XCTAssertEqual(watcher.userPicture(on: "display-a"), photoB)
    }

    func testLaunchRequestIsConsumedOnceAndExpires() {
        let now = Date()
        store.update { $0.launchRequestedAt = now.addingTimeInterval(-3) }
        XCTAssertTrue(store.consumeLaunchRequest(now: now))
        XCTAssertFalse(store.consumeLaunchRequest(now: now))
        store.update { $0.launchRequestedAt = now.addingTimeInterval(-SystemPictureShare.launchRequestLifetime - 5) }
        XCTAssertFalse(store.consumeLaunchRequest(now: now))
        XCTAssertNil(store.load().launchRequestedAt)
    }

    func testStateDecodesWithMissingKeys() throws {
        let state = try JSONDecoder().decode(SystemPictureState.self, from: Data("{\"version\":1}".utf8))
        XCTAssertTrue(state.enabled)
        XCTAssertTrue(state.userPictures.isEmpty)
    }

    func testDisplayKeysMatchTheDisplayRegistry() {
        let registry = DisplayRegistry.systemDisplays().map(\.id.rawValue)
        let keys = NSScreen.screens.compactMap(SystemPictureShare.displayKey(for:))
        XCTAssertEqual(Set(keys), Set(registry))
    }

    func testCoversFolderIsInTheRealPicturesFolder() {
        XCTAssertEqual(SystemPictureShare.coversFolder.lastPathComponent, "Kinetic")
        XCTAssertEqual(SystemPictureShare.coversFolder.deletingLastPathComponent().lastPathComponent, "Pictures")
        XCTAssertFalse(SystemPictureShare.coversFolder.path.contains("/Library/Containers/"))
        XCTAssertEqual(SystemPictureShare.agentBundleIdentifier(appBundleIdentifier: "com.kinetic.app"), "com.kinetic.app.WallpaperAgent")
    }

    // MARK: - Covers

    func testCoversFollowTheLibrary() async throws {
        let items = try wallpapers(["海边", "城市/夜景"])
        await covers.syncNow()
        XCTAssertEqual(coverFiles().count, 2)
        XCTAssertNil(covers.lastError)
        let sea = try XCTUnwrap(covers.coverURL(for: items[0].id))
        XCTAssertEqual(sea.lastPathComponent, "海边 (\(items[0].id.uuidString.prefix(8).lowercased())).jpg")
        XCTAssertEqual(covers.wallpaperID(forCover: sea), items[0].id)
        XCTAssertFalse(covers.coverURL(for: items[1].id)!.lastPathComponent.contains("/"))
        let image = try XCTUnwrap(CGImageSourceCreateWithURL(sea as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        XCTAssertEqual(image.width, 2560); XCTAssertEqual(image.height, 1600)

        // Renamed: the file follows without being drawn again.
        var renamed = items[0]; renamed.name = "大海"
        try library.update(renamed)
        let before = try FileManager.default.attributesOfItem(atPath: sea.path)[.modificationDate] as? Date
        await covers.syncNow()
        let moved = try XCTUnwrap(covers.coverURL(for: items[0].id))
        XCTAssertTrue(moved.lastPathComponent.hasPrefix("大海 ("))
        XCTAssertFalse(FileManager.default.fileExists(atPath: sea.path))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: moved.path)[.modificationDate] as? Date, before)

        // Removed from the library: its cover goes; files Kinetic did not write stay.
        let mine = coversFolder.appendingPathComponent("my own.jpg")
        try Data("x".utf8).write(to: mine)
        _ = try library.remove(id: items[1].id)
        await covers.syncNow()
        XCTAssertEqual(coverFiles(), [moved.lastPathComponent, "my own.jpg"].sorted())
        XCTAssertNil(covers.wallpaperID(forCover: mine))

        covers.removeAll()
        XCTAssertEqual(coverFiles(), ["my own.jpg"])
        try FileManager.default.removeItem(at: mine)
        covers.removeAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: coversFolder.path), "an empty folder disappears from System Settings")
    }

    func testCoverIsRedrawnWhenTheContentChanges() async throws {
        let items = try wallpapers(["海边"])
        await covers.syncNow()
        let url = try XCTUnwrap(covers.coverURL(for: items[0].id))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: url.path)
        var updated = items[0]; updated.updatedAt = Date()
        try library.update(updated)
        await covers.syncNow()
        let date = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        XCTAssertGreaterThan(date ?? .distantPast, Date(timeIntervalSince1970: 1))
    }

    func testComposeFillsCloseRatiosAndCentresOthersOnABackdrop() throws {
        let wide = try XCTUnwrap(SystemWallpaperCovers.compose(Self.image(width: 160, height: 100), canvas: CGSize(width: 160, height: 100)))
        XCTAssertEqual(wide.width, 160)
        let square = try XCTUnwrap(SystemWallpaperCovers.compose(Self.image(width: 50, height: 50), canvas: CGSize(width: 160, height: 100)))
        XCTAssertEqual(square.width, 160); XCTAssertEqual(square.height, 100)
        XCTAssertEqual(SystemWallpaperCovers.fillRect(CGSize(width: 50, height: 50), in: CGRect(x: 0, y: 0, width: 160, height: 100)),
                       CGRect(x: 0, y: -30, width: 160, height: 160))
    }

    func testFileNamesAreSafe() {
        let value = Wallpaper(name: "..a/b:c\nd", type: .web, source: .local, resourceURL: URL(fileURLWithPath: "/x"))
        let name = SystemWallpaperCovers.fileName(for: value)
        XCTAssertFalse(name.hasPrefix("."))
        XCTAssertFalse(name.contains("/")); XCTAssertFalse(name.contains(":")); XCTAssertFalse(name.contains("\n"))
        let empty = Wallpaper(name: "  ", type: .web, source: .local, resourceURL: URL(fileURLWithPath: "/x"))
        XCTAssertTrue(SystemWallpaperCovers.fileName(for: empty).hasPrefix("Kinetic ("))
    }

    // MARK: - Provider records for picked covers

    func testPickedCoverStaysWhileItsWallpaperPlaysThenTheOriginalComesBack() async throws {
        let items = try wallpapers(["海边", "城市"])
        await covers.syncNow()
        let cover = try XCTUnwrap(covers.coverURL(for: items[0].id))
        pictures.current[a] = picture(cover)
        provider.adoptCover(cover, wallpaper: items[0].id, on: a, original: photoA)
        runtime.apply(items[0], to: a); try await settle()
        await provider.updateNow()
        XCTAssertEqual(captured, 0, "Wu 2026-12-09: the system picture stays the cover, sync does not replace it")
        XCTAssertEqual(pictures.current[a]?.url, cover)
        XCTAssertTrue(provider.showsCover(on: a))

        var restored: [(DisplayID, URL)] = []
        provider.didSetPicture = { restored.append(($0, $1)) }
        runtime.stop(.display(a)); try await settle()
        await provider.updateNow()
        XCTAssertEqual(pictures.current[a], photoA)
        XCTAssertEqual(restored.map(\.1), [photoA.url], "the watcher is told it was Kinetic")
        XCTAssertTrue(FileManager.default.fileExists(atPath: cover.path), "the cover file stays in the folder")
        XCTAssertFalse(provider.showsCover(on: a))
    }

    func testWithSyncOffTheCoverStaysUntilAnotherWallpaperTakesTheDisplay() async throws {
        settings.set(\.systemWallpaperSyncEnabled, to: false)
        let items = try wallpapers(["海边", "城市"])
        await covers.syncNow()
        let cover = try XCTUnwrap(covers.coverURL(for: items[0].id))
        pictures.current[a] = picture(cover)
        provider.adoptCover(cover, wallpaper: items[0].id, on: a, original: photoA)
        runtime.apply(items[0], to: a); try await settle()
        await provider.updateNow()
        XCTAssertEqual(pictures.current[a]?.url, cover)
        runtime.apply(items[1], to: a); try await settle()
        await provider.updateNow()
        XCTAssertEqual(pictures.current[a], photoA, "the cover no longer matches what plays there")
        XCTAssertEqual(captured, 0)
    }

    func testSyncReplacesTheCoverWithAStillWhenAnotherWallpaperIsChosenInKinetic() async throws {
        let items = try wallpapers(["海边", "城市"])
        await covers.syncNow()
        let cover = try XCTUnwrap(covers.coverURL(for: items[0].id))
        pictures.current[a] = picture(cover)
        provider.adoptCover(cover, wallpaper: items[0].id, on: a, original: photoA)
        runtime.apply(items[1], to: a); try await settle()
        await provider.updateNow()
        XCTAssertEqual(captured, 1)
        XCTAssertTrue(provider.isStill(pictures.current[a]!.url))
        XCTAssertEqual(provider.savedOriginal(on: a), photoA, "the photo before the cover is still the one to restore")
        XCTAssertTrue(FileManager.default.fileExists(atPath: cover.path))
        provider.restoreForQuit()
        XCTAssertEqual(pictures.current[a], photoA)
        XCTAssertTrue(stillFiles().isEmpty)
    }

    func testQuittingRestoresPickedCovers() async throws {
        let items = try wallpapers(["海边"])
        await covers.syncNow()
        let cover = try XCTUnwrap(covers.coverURL(for: items[0].id))
        pictures.current[a] = picture(cover)
        provider.adoptCover(cover, wallpaper: items[0].id, on: a, original: photoA)
        runtime.apply(items[0], to: a); try await settle()
        provider.restoreForQuit()
        XCTAssertEqual(pictures.current[a], photoA, "the agent then sees the photo, not a cover, and does not relaunch Kinetic")
    }

    func testAnotherCoverPickedMeanwhileIsLeftAlone() async throws {
        let items = try wallpapers(["海边", "城市"])
        await covers.syncNow()
        let first = try XCTUnwrap(covers.coverURL(for: items[0].id)), second = try XCTUnwrap(covers.coverURL(for: items[1].id))
        provider.adoptCover(first, wallpaper: items[0].id, on: a, original: photoA)
        pictures.current[a] = picture(second)
        provider.restoreForQuit()
        XCTAssertEqual(pictures.current[a]?.url, second)
    }

    // MARK: - Switcher

    func testPickingACoverPlaysItsWallpaperOnThatDisplay() async throws {
        let items = try wallpapers(["海边", "城市"])
        await covers.syncNow()
        let switcher = makeSwitcher()
        let cover = try XCTUnwrap(covers.coverURL(for: items[1].id))
        pictures.current[b] = picture(cover)
        switcher.handle(.cover(display: b.rawValue, url: cover, previous: photoB))
        try await settle()
        XCTAssertEqual(runtime.activeWallpaper(on: b)?.id, items[1].id)
        XCTAssertNil(runtime.activeWallpaper(on: a), "only the display it was picked on")
        XCTAssertEqual(provider.savedOriginal(on: b), photoB)
        XCTAssertTrue(provider.showsCover(on: b))

        // Picking it again while it plays changes nothing.
        switcher.handle(.cover(display: b.rawValue, url: cover, previous: photoB))
        XCTAssertNil(runtime.state(of: b)?.preparingWallpaperID)
        XCTAssertEqual(runtime.state(of: b)?.playbackState, .playing)
    }

    func testPickingAPausedWallpapersCoverResumesIt() async throws {
        let items = try wallpapers(["海边"])
        await covers.syncNow()
        let switcher = makeSwitcher()
        runtime.apply(items[0], to: a); try await settle()
        runtime.pause(.display(a))
        let cover = try XCTUnwrap(covers.coverURL(for: items[0].id))
        switcher.handle(.cover(display: a.rawValue, url: cover, previous: photoA))
        XCTAssertEqual(runtime.state(of: a)?.playbackState, .playing)
    }

    func testChoosingAnOrdinaryPhotoStopsThatDisplayOnlyWhenItReplacedKinetic() async throws {
        let items = try wallpapers(["海边", "城市"])
        let switcher = makeSwitcher()
        runtime.apply(items[0], to: a); runtime.apply(items[1], to: b); try await settle()
        switcher.handle(.other(display: b.rawValue, picture: photoA, replacedKinetic: false))
        XCTAssertEqual(runtime.state(of: b)?.playbackState, .playing, "a rotating photo folder never stops Kinetic")
        switcher.handle(.other(display: b.rawValue, picture: photoA, replacedKinetic: true))
        XCTAssertEqual(runtime.state(of: b)?.playbackState, .stopped, "Wu 2026-12-09: a photo picked over Kinetic's picture stops it")
        XCTAssertEqual(runtime.state(of: a)?.playbackState, .playing)
    }

    func testLaunchPlaysTheCoverAlreadyChosenAndRegistersTheAgent() async throws {
        let items = try wallpapers(["海边"])
        await covers.syncNow()
        let cover = try XCTUnwrap(covers.coverURL(for: items[0].id))
        pictures.current[a] = picture(cover)
        store.update { $0.userPictures[a.rawValue] = photoA }
        let agent = FakeAgent()
        let switcher = makeSwitcher(agent: agent)
        switcher.start()
        defer { switcher.shutdown() }
        try await settle()
        XCTAssertEqual(runtime.activeWallpaper(on: a)?.id, items[0].id)
        XCTAssertEqual(provider.savedOriginal(on: a), photoA, "the agent remembered the photo before the cover")
        XCTAssertEqual(agent.registrations, 1)
        XCTAssertEqual(switcher.agentStatus, .enabled)
        XCTAssertEqual(store.load().stillsFolder, provider.folder.path)
        XCTAssertTrue(store.load().enabled)
    }

    func testTurningOffRemovesCoversReleasesDisplaysAndUnregistersTheAgent() async throws {
        let items = try wallpapers(["海边"])
        await covers.syncNow()
        let cover = try XCTUnwrap(covers.coverURL(for: items[0].id))
        let agent = FakeAgent()
        let switcher = makeSwitcher(agent: agent)
        switcher.start()
        defer { switcher.shutdown() }
        pictures.current[a] = picture(cover)
        switcher.handle(.cover(display: a.rawValue, url: cover, previous: photoA))
        try await settle()

        settings.set(\.systemPictureSwitchEnabled, to: false)
        XCTAssertFalse(switcher.isEnabled)
        XCTAssertEqual(pictures.current[a], photoA)
        XCTAssertTrue(coverFiles().isEmpty)
        XCTAssertEqual(agent.unregistrations, 1)
        XCTAssertFalse(store.load().enabled, "a running agent quits by itself")
        XCTAssertEqual(runtime.state(of: a)?.playbackState, .playing, "the live wallpaper itself keeps playing")

        switcher.handle(.cover(display: a.rawValue, url: cover, previous: photoA))
        XCTAssertFalse(provider.showsCover(on: a), "nothing happens while it is off")
    }

    func testOnByDefault() {
        XCTAssertTrue(SettingsState().systemPictureSwitchEnabled)
        let decoded = try? JSONDecoder().decode(SettingsState.self, from: Data("{}".utf8))
        XCTAssertEqual(decoded?.systemPictureSwitchEnabled, true)
    }
}
