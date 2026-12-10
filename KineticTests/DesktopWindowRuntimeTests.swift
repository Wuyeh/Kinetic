import AppKit
import XCTest
@testable import Kinetic

final class DesktopWindowRuntimeTests: XCTestCase {
    private let identifier = NSUserInterfaceItemIdentifier("Kinetic.DesktopWallpaper.UnitTest")

    @MainActor
    func testDesktopLayerDoesNotTakeFocusOrMouseInput() async throws {
        let window = DesktopWallpaperWindow(frame: NSRect(x: 0, y: 0, width: 640, height: 480), identifier: identifier)
        defer { window.close() }

        // Finder's icon level: the only desktop level kept on screen in Edit Widgets mode (2026-10-09);
        // one below it while macOS hides desktop items (Stage Manager or Show Items: On Desktop off, 2026-12-10).
        XCTAssertEqual(window.level, DesktopLayerOrdering.level)
        XCTAssertTrue([Int(CGWindowLevelForKey(.desktopIconWindow)), Int(CGWindowLevelForKey(.desktopIconWindow)) - 1]
            .contains(window.level.rawValue))
        XCTAssertLessThan(window.level.rawValue, NSWindow.Level.normal.rawValue)
        XCTAssertLessThan(window.level.rawValue, Int(CGWindowLevelForKey(.dockWindow)))
        XCTAssertLessThan(window.level.rawValue, Int(CGWindowLevelForKey(.mainMenuWindow)))
        XCTAssertFalse(window.canBecomeKey)
        XCTAssertFalse(window.canBecomeMain)
        XCTAssertTrue(window.ignoresMouseEvents)
        XCTAssertFalse(window.canHide)
        XCTAssertFalse(window.hidesOnDeactivate)
        XCTAssertFalse(window.isRestorable)
        XCTAssertTrue(window.isExcludedFromWindowsMenu)
        XCTAssertTrue(window.collectionBehavior.contains([.canJoinAllSpaces, .stationary, .ignoresCycle]))
        XCTAssertFalse(window.collectionBehavior.contains(.fullScreenAuxiliary))
    }

    /// Within the icon level the wallpaper stays behind the overlays and behind Finder's desktop icons.
    @MainActor
    func testWallpaperAndOverlaySitUnderFinderIconsInsideTheIconLevel() async throws {
        let screen = try XCTUnwrap(NSScreen.main)
        let wallpaper = DesktopWallpaperWindow(frame: screen.frame, identifier: identifier)
        // Match a real wallpaper's visible surface so WindowServer includes this window in
        // the on-screen ordering list; an entirely transparent test window may be omitted.
        wallpaper.backgroundColor = .black; wallpaper.contentView = NSView()
        let owner = OverlayWindowOwner(displayID: .init("display-order-test"))
        defer { owner.close(); wallpaper.orderOut(nil); wallpaper.close() }
        DesktopLayerOrdering.placeWallpaper(wallpaper)
        try owner.present(NSView(), for: UUID(), display: DesktopDisplay(id: 1, frame: screen.frame, backingScaleFactor: screen.backingScaleFactor))
        // A later wallpaper re-present still goes behind the overlay.
        DesktopLayerOrdering.placeWallpaper(wallpaper)
        try await Task.sleep(nanoseconds: 200_000_000)
        let overlay = try XCTUnwrap(owner.window)
        guard wallpaper.isOnActiveSpace && overlay.isOnActiveSpace else {
            throw XCTSkip("XCTest host is on another macOS Space; on-screen ordering cannot be observed")
        }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let order = list.compactMap { $0[kCGWindowNumber as String] as? Int }
        let wallpaperIndex = try XCTUnwrap(order.firstIndex(of: wallpaper.windowNumber))
        let overlayIndex = try XCTUnwrap(order.firstIndex(of: overlay.windowNumber))
        XCTAssertLessThan(overlayIndex, wallpaperIndex, "front-to-back: overlay above wallpaper")
        if let icons = DesktopLayerOrdering.finderDesktopWindow(covering: screen.frame) {
            XCTAssertLessThan(try XCTUnwrap(order.firstIndex(of: icons)), overlayIndex, "Finder's icons above both")
        }
        XCTAssertTrue(wallpaper.occlusionState.contains(.visible), "Finder's transparent icon window does not count as covering it")
    }

    func testDesktopItemsAreHiddenByStageManagerOrByShowItemsOnDesktop() {
        // Stage Manager's own switch decides while it's on (hidden unless Show Items: In Stage Manager is on).
        XCTAssertTrue(DesktopItemsSetting(stageManager: true).hidesDesktopItems)
        XCTAssertFalse(DesktopItemsSetting(stageManager: true, hiddenInStageManager: false).hidesDesktopItems)
        XCTAssertFalse(DesktopItemsSetting(stageManager: true, hiddenInStageManager: false, hiddenOnDesktop: true).hidesDesktopItems)
        // Otherwise Show Items: On Desktop decides (shown by default).
        XCTAssertFalse(DesktopItemsSetting().hidesDesktopItems)
        XCTAssertTrue(DesktopItemsSetting(hiddenOnDesktop: true).hidesDesktopItems)
        XCTAssertFalse(DesktopItemsSetting(stageManager: false, hiddenInStageManager: true).hidesDesktopItems)
    }

    /// Wu's test on macOS 27 (2026-12-10): while desktop items are hidden only the levels below Finder's icons stay
    /// on screen, and a window macOS already hid stays hidden after it moves there. So the wallpaper and the overlay
    /// move their content to new windows on the new level (overlay still above the wallpaper). Moving back up, the
    /// same windows return to the icon level, which avoids a blank moment.
    @MainActor
    func testHiddenDesktopItemsMoveWallpaperAndOverlayToNewWindowsJustBelowTheIconsAndReturnInPlace() async throws {
        let display = try XCTUnwrap(DesktopDisplay.primary())
        var setting = DesktopItemsSetting()
        let original = DesktopLayerOrdering.readSetting
        DesktopLayerOrdering.readSetting = { setting }
        DesktopLayerOrdering.refresh()
        let runtime = DesktopWindowRuntime(identifier: identifier, primaryDisplay: { display })
        let owner = OverlayWindowOwner(displayID: .init("display-items-test"))
        defer { owner.close(); runtime.stop(); DesktopLayerOrdering.readSetting = original; DesktopLayerOrdering.refresh() }
        let content = NSView()
        XCTAssertTrue(runtime.present(content))
        let overlayContent = NSView()
        try owner.present(overlayContent, for: UUID(), display: display)
        let firstWallpaper = try XCTUnwrap(runtime.window), firstOverlay = try XCTUnwrap(owner.window)
        let stage = try XCTUnwrap(firstOverlay.contentView)
        XCTAssertEqual(firstWallpaper.level, DesktopLayerOrdering.iconLevel)
        XCTAssertEqual(firstOverlay.level, DesktopLayerOrdering.iconLevel)

        // Show Items: In Stage Manager on keeps the level, so nothing moves.
        setting = DesktopItemsSetting(stageManager: true, hiddenInStageManager: false)
        DesktopLayerOrdering.refresh()
        XCTAssertTrue(runtime.window === firstWallpaper); XCTAssertTrue(owner.window === firstOverlay)

        setting.hiddenInStageManager = true
        DesktopLayerOrdering.refresh()
        let wallpaper = try XCTUnwrap(runtime.window), overlay = try XCTUnwrap(owner.window)
        XCTAssertFalse(wallpaper === firstWallpaper); XCTAssertFalse(overlay === firstOverlay)
        XCTAssertFalse(firstWallpaper.isVisible); XCTAssertFalse(firstOverlay.isVisible)
        XCTAssertTrue(wallpaper.contentView === content); XCTAssertTrue(overlay.contentView === stage)
        XCTAssertTrue(overlayContent.isDescendant(of: stage))
        XCTAssertEqual(DesktopLayerOrdering.belowIconLevel.rawValue, Int(CGWindowLevelForKey(.desktopIconWindow)) - 1)
        XCTAssertEqual(wallpaper.level, DesktopLayerOrdering.belowIconLevel)
        XCTAssertEqual(overlay.level, DesktopLayerOrdering.belowIconLevel)
        XCTAssertEqual(DesktopWallpaperWindow.wallpaperLevel, DesktopLayerOrdering.belowIconLevel)
        XCTAssertTrue(wallpaper.isVisible); XCTAssertTrue(overlay.isVisible)
        XCTAssertEqual(NSApp.windows.filter { $0.identifier == identifier && $0.isVisible }.count, 1)
        try await assertOverlayAboveWallpaper(wallpaper, overlay, on: display)

        setting = DesktopItemsSetting()
        DesktopLayerOrdering.refresh()
        XCTAssertTrue(runtime.window === wallpaper); XCTAssertTrue(owner.window === overlay)
        XCTAssertTrue(wallpaper.contentView === content); XCTAssertTrue(overlay.contentView === stage)
        XCTAssertTrue(overlayContent.isDescendant(of: stage))
        XCTAssertEqual(wallpaper.level, DesktopLayerOrdering.iconLevel)
        XCTAssertEqual(overlay.level, DesktopLayerOrdering.iconLevel)
        XCTAssertEqual(DesktopWallpaperWindow.wallpaperLevel, DesktopLayerOrdering.iconLevel)
        XCTAssertTrue(wallpaper.isVisible); XCTAssertTrue(overlay.isVisible)
        XCTAssertEqual(NSApp.windows.filter { $0.identifier == identifier && $0.isVisible }.count, 1)
        try await assertOverlayAboveWallpaper(wallpaper, overlay, on: display)
    }

    /// Front-to-back on screen: Finder's icons (if shown), then the overlay, then the wallpaper.
    @MainActor
    private func assertOverlayAboveWallpaper(_ wallpaper: NSWindow, _ overlay: NSWindow, on display: DesktopDisplay,
                                             file: StaticString = #filePath, line: UInt = #line) async throws {
        try await Task.sleep(nanoseconds: 200_000_000)
        guard wallpaper.isOnActiveSpace && overlay.isOnActiveSpace else { return }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let order = list.compactMap { $0[kCGWindowNumber as String] as? Int }
        guard let wallpaperIndex = order.firstIndex(of: wallpaper.windowNumber),
              let overlayIndex = order.firstIndex(of: overlay.windowNumber) else { return }
        XCTAssertLessThan(overlayIndex, wallpaperIndex, "overlay above wallpaper", file: file, line: line)
        if let icons = DesktopLayerOrdering.finderDesktopWindow(covering: display.frame) {
            XCTAssertLessThan(try XCTUnwrap(order.firstIndex(of: icons), file: file, line: line), overlayIndex,
                              "Finder's icons above", file: file, line: line)
        }
    }

    @MainActor
    func testFrameIsNotReducedToVisibleWorkArea() async {
        let fullFrame = NSRect(x: 0, y: 0, width: 1728, height: 1117)
        let window = DesktopWallpaperWindow(frame: fullFrame, identifier: identifier)
        defer { window.close() }
        XCTAssertEqual(window.constrainFrameRect(fullFrame, to: NSScreen.screens.first), fullFrame)
        XCTAssertEqual(window.frame, fullFrame)
    }

    @MainActor
    func testRepeatedPresentationReusesOneWindowAndKeepsFocus() async throws {
        let display = try XCTUnwrap(DesktopDisplay.primary())
        let runtime = DesktopWindowRuntime(identifier: identifier, primaryDisplay: { display })
        defer { runtime.stop() }
        let originalKeyWindow = NSApp.keyWindow
        XCTAssertTrue(runtime.present(NSView()))
        let firstWindow = try XCTUnwrap(runtime.window)
        let replacement = NSView()
        XCTAssertTrue(runtime.present(replacement))
        XCTAssertTrue(runtime.window === firstWindow)
        XCTAssertTrue(firstWindow.contentView === replacement)
        XCTAssertTrue(NSApp.keyWindow === originalKeyWindow)
        XCTAssertEqual(NSApp.windows.filter { $0.identifier == identifier }.count, 1)
    }

    @MainActor
    func testScreenChangesRealignExistingWindowWithoutDiscardingContent() async throws {
        let applicationNotifications = NotificationCenter()
        var display = DesktopDisplay(id: 1, frame: NSRect(x: 0, y: 0, width: 1200, height: 800), backingScaleFactor: 2)
        let runtime = DesktopWindowRuntime(identifier: identifier, primaryDisplay: { display }, applicationNotifications: applicationNotifications)
        defer { runtime.stop() }
        let content = NSView()
        runtime.present(content)
        let original = try XCTUnwrap(runtime.window)
        display = DesktopDisplay(id: 2, frame: NSRect(x: 0, y: 0, width: 1440, height: 900), backingScaleFactor: 1)
        applicationNotifications.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        XCTAssertTrue(runtime.window === original)
        XCTAssertTrue(original.contentView === content)
        XCTAssertEqual(original.frame, display.frame)
        XCTAssertEqual(runtime.targetDisplay, display)
    }

    @MainActor
    func testMissingPrimaryDisplayWaitsThenRecoversAndDoesNotCreateExtraWindows() async throws {
        let applicationNotifications = NotificationCenter()
        var display: DesktopDisplay?
        let runtime = DesktopWindowRuntime(identifier: identifier, primaryDisplay: { display }, applicationNotifications: applicationNotifications)
        defer { runtime.stop() }
        let content = NSView()
        XCTAssertFalse(runtime.present(content))
        XCTAssertNil(runtime.window)

        display = try XCTUnwrap(DesktopDisplay.primary())
        applicationNotifications.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        let firstWindow = try XCTUnwrap(runtime.window)
        XCTAssertTrue(firstWindow.isVisible)
        display = nil
        applicationNotifications.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        XCTAssertFalse(firstWindow.isVisible)
        XCTAssertNil(runtime.targetDisplay)

        display = try XCTUnwrap(DesktopDisplay.primary())
        applicationNotifications.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        XCTAssertTrue(runtime.window === firstWindow)
        XCTAssertTrue(firstWindow.contentView === content)
        XCTAssertTrue(firstWindow.isVisible)
    }

    @MainActor
    func testStopReleasesWindowAndContentAndUnsubscribesFromEvents() async throws {
        let applicationNotifications = NotificationCenter()
        let workspaceNotifications = NotificationCenter()
        let runtime = DesktopWindowRuntime(identifier: identifier, applicationNotifications: applicationNotifications, workspaceNotifications: workspaceNotifications)
        weak var releasedWindow: NSWindow?
        weak var releasedContent: NSView?
        autoreleasepool {
            let content = NSView()
            runtime.present(content)
            releasedWindow = runtime.window
            releasedContent = content
            runtime.stop()
            runtime.stop()
        }
        applicationNotifications.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        workspaceNotifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        XCTAssertNil(runtime.window)
        XCTAssertNil(runtime.targetDisplay)
        XCTAssertNil(releasedWindow)
        XCTAssertNil(releasedContent)
    }

    @MainActor
    func testWorkspaceEventsPreserveSingleWindowAndContent() async throws {
        let workspaceNotifications = NotificationCenter()
        let runtime = DesktopWindowRuntime(identifier: identifier, workspaceNotifications: workspaceNotifications)
        defer { runtime.stop() }
        let content = NSView()
        runtime.present(content)
        let firstWindow = try XCTUnwrap(runtime.window)
        for _ in 0..<20 {
            for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
                workspaceNotifications.post(name: name, object: nil)
            }
        }
        XCTAssertTrue(runtime.window === firstWindow)
        XCTAssertTrue(firstWindow.contentView === content)
        XCTAssertEqual(firstWindow.frame, try XCTUnwrap(DesktopDisplay.primary()).frame)
        XCTAssertEqual(NSApp.windows.filter { $0.identifier == identifier }.count, 1)
    }

    @MainActor
    func testSystemPrimaryDisplayMatchesQuartzInsteadOfKeyboardFocus() async throws {
        let display = try XCTUnwrap(DesktopDisplay.primary())
        XCTAssertEqual(display.id, CGMainDisplayID())
        XCTAssertEqual(display.frame, try XCTUnwrap(NSScreen.screens.first).frame)
    }
}
