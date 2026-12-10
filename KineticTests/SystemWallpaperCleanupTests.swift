import AppKit
import XCTest
@testable import Kinetic

@MainActor private final class CleanupHost: DesktopContentHost {
    func present(_ contentView: NSView) -> Bool { true }
    func stop() {}
}

@MainActor private final class CleanupRenderer: WallpaperRenderer {
    let wallpaper: Wallpaper
    let displayView = NSView()
    var onFailure: (@MainActor (Error) -> Void)?
    init(_ wallpaper: Wallpaper) { self.wallpaper = wallpaper }
    func prepare() async throws {}
    func play() {}; func pause() {}; func resume() {}
    func setMuted(_ muted: Bool) {}; func dispose() {}
}

/// Stands in for NSWorkspace so the tests never change the real desktop picture.
@MainActor private final class FakePictures: SystemDesktopPictures {
    var current: [DisplayID: SystemDesktopPicture] = [:]
    var sets: [(DisplayID, SystemDesktopPicture)] = []
    /// Files that no longer exist: NSWorkspace refuses them (NSCocoaErrorDomain 4) and changes nothing.
    var missing = Set<URL>()
    func current(on display: DisplayID) -> SystemDesktopPicture? { current[display] }
    func set(_ picture: SystemDesktopPicture, on display: DisplayID) throws {
        if missing.contains(picture.url) { throw CocoaError(.fileNoSuchFile) }
        sets.append((display, picture)); current[display] = picture
    }
}

/// 「同步为系统壁纸」已删除（2026-12-10）：升级后只把它留下的系统壁纸换回原来的，然后删掉记录和静止画面。
@MainActor
final class SystemWallpaperCleanupTests: XCTestCase {
    private var root: URL!
    private var pictures: FakePictures!
    private let a = DisplayID("display-A"), b = DisplayID("display-B")
    private let originalA = SystemDesktopPicture(url: URL(fileURLWithPath: "/System/Library/Desktop Pictures/A.heic"), scaling: 3, allowClipping: true)
    private let originalB = SystemDesktopPicture(url: URL(fileURLWithPath: "/Users/me/Pictures/B.jpg"))
    private let defaultPicture = SystemDesktopPicture(url: URL(fileURLWithPath: "/System/Library/CoreServices/Fake.heic"))

    private var folder: URL { root.appendingPathComponent("SystemWallpapers", isDirectory: true) }
    private var record: URL { root.appendingPathComponent("system-wallpaper.json") }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("SystemWallpaperCleanup-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        pictures = FakePictures()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func cleanup() -> SystemWallpaperCleanup {
        SystemWallpaperCleanup(storage: .init(rootURL: root), pictures: pictures, fallback: defaultPicture)
    }

    /// Writes what the removed feature left behind: a still per display plus the record (same format as 1.1.2).
    private func leaveStills(_ displays: [DisplayID: SystemDesktopPicture?]) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var originals: [String: Any] = [:], provided: [String: Any] = [:]
        for (display, original) in displays {
            let name = display.rawValue + "-" + UUID().uuidString + ".png"
            try Data("png".utf8).write(to: folder.appendingPathComponent(name))
            pictures.current[display] = SystemDesktopPicture(url: folder.appendingPathComponent(name))
            if let original {
                var value: [String: Any] = ["url": original.url.absoluteString]
                if let scaling = original.scaling { value["scaling"] = scaling }
                if let clipping = original.allowClipping { value["allowClipping"] = clipping }
                originals[display.rawValue] = value
            }
            provided[display.rawValue] = ["wallpaperID": UUID().uuidString, "file": name]
        }
        let json: [String: Any] = ["version": 1, "originals": originals, "provided": provided]
        try JSONSerialization.data(withJSONObject: json).write(to: record)
    }

    func testFreshInstallHasNothingToDoAndNeverTouchesTheSystemPicture() {
        pictures.current = [a: originalA]
        let value = cleanup()
        XCTAssertFalse(value.hasLeftovers)
        value.restore(connected: [a])
        XCTAssertTrue(pictures.sets.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testStillsAreReplacedByTheOriginalsAndRemoved() throws {
        try leaveStills([a: originalA, b: originalB])
        let value = cleanup()
        XCTAssertTrue(value.hasLeftovers)
        value.restore(connected: [a, b])
        XCTAssertEqual(pictures.current[a], originalA)
        XCTAssertEqual(pictures.current[b], originalB)
        XCTAssertTrue(value.isFinished)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path), "the stills are deleted")
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.path), "the record is deleted")
    }

    func testAPicturePickedInSystemSettingsIsLeftAlone() throws {
        try leaveStills([a: originalA])
        let picked = SystemDesktopPicture(url: URL(fileURLWithPath: "/Users/me/Pictures/Picked.jpg"))
        pictures.current[a] = picked
        cleanup().restore(connected: [a])
        XCTAssertTrue(pictures.sets.isEmpty)
        XCTAssertEqual(pictures.current[a], picked)
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.path))
    }

    func testMissingOriginalFallsBackToTheMacOSDefault() throws {
        try leaveStills([a: originalA, b: nil])
        pictures.missing = [originalA.url]
        cleanup().restore(connected: [a, b])
        XCTAssertEqual(pictures.current[a], defaultPicture)
        XCTAssertEqual(pictures.current[b], defaultPicture, "a still without a remembered original")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testADisconnectedDisplayIsRestoredWhenItReconnects() throws {
        try leaveStills([a: originalA, b: originalB])
        let first = cleanup()
        first.restore(connected: [a])
        XCTAssertEqual(pictures.current[a], originalA)
        XCTAssertFalse(first.isFinished, "b is not connected; its still and original wait")
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))

        // Next launch, b still away at first, then connected.
        let runtime = WallpaperRuntimeManager(makeRenderer: { CleanupRenderer($0) })
        defer { runtime.shutdown() }
        runtime.addDisplay(a, host: CleanupHost())
        let relaunched = cleanup()
        XCTAssertTrue(relaunched.hasLeftovers)
        relaunched.start(runtime: runtime)
        XCTAssertFalse(relaunched.isFinished)
        XCTAssertEqual(pictures.sets.count, 1, "a was already handed back; nothing changes for it again")
        runtime.addDisplay(b, host: CleanupHost())
        XCTAssertEqual(pictures.current[b], originalB)
        XCTAssertTrue(relaunched.isFinished)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.path))
    }

    func testTheRemovedSettingIsIgnoredWhenOldSettingsAreRead() throws {
        let data = Data(#"{"systemWallpaperSyncEnabled":true,"smartPauseEnabled":false}"#.utf8)
        let state = try JSONDecoder().decode(SettingsState.self, from: data)
        XCTAssertFalse(state.smartPauseEnabled, "other settings still load")
        let encoded = try XCTUnwrap(String(data: JSONEncoder().encode(state), encoding: .utf8))
        XCTAssertFalse(encoded.contains("systemWallpaperSyncEnabled"))
    }
}
