import AppKit
import XCTest
@testable import Kinetic

final class DesktopWindowRuntimeTests: XCTestCase {
    private let identifier = NSUserInterfaceItemIdentifier("Kinetic.DesktopWallpaper.UnitTest")

    @MainActor
    func testDesktopLayerDoesNotTakeFocusOrMouseInput() async throws {
        let window = DesktopWallpaperWindow(frame: NSRect(x: 0, y: 0, width: 640, height: 480), identifier: identifier)
        defer { window.close() }

        // One above the desktop level, which survives Stage Manager and Show Items: On Desktop off (2026-12-10);
        // Finder's icon level while Edit Widgets is open, the only desktop level kept then (2026-10-09).
        XCTAssertEqual(window.level, DesktopLayerOrdering.level)
        XCTAssertTrue([Int(CGWindowLevelForKey(.desktopIconWindow)), Int(CGWindowLevelForKey(.desktopWindow)) + 1]
            .contains(window.level.rawValue))
        XCTAssertGreaterThan(window.level.rawValue, Int(CGWindowLevelForKey(.desktopWindow)))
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

    /// On the resting level, and within the icon level while editing widgets, the wallpaper stays behind the overlays
    /// and behind Finder's desktop icons.
    @MainActor
    func testWallpaperAndOverlaySitUnderFinderIconsOnEitherLevel() async throws {
        for editing in [false, true] { try await assertWallpaperAndOverlaySitUnderFinderIcons(editingWidgets: editing) }
    }

    @MainActor
    private func assertWallpaperAndOverlaySitUnderFinderIcons(editingWidgets: Bool) async throws {
        let original = DesktopLayerOrdering.readEditingWidgets
        DesktopLayerOrdering.readEditingWidgets = { editingWidgets }
        DesktopLayerOrdering.refresh()
        defer { DesktopLayerOrdering.readEditingWidgets = original; DesktopLayerOrdering.refresh() }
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
        let expected = editingWidgets ? DesktopLayerOrdering.iconLevel : DesktopLayerOrdering.restingLevel
        XCTAssertEqual(wallpaper.level, expected); XCTAssertEqual(overlay.level, expected)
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

    /// Window-list values from the 2026-12-10 probe on macOS 27 (a 1512×982 display, Notification Center pid 814).
    func testEditWidgetsModeIsNotificationCentersWidgetGalleryMostlyOnScreen() {
        let display = [CGRect(x: 0, y: 0, width: 1512, height: 982)]
        func window(pid: pid_t = 814, layer: Int = 22, _ frame: CGRect) -> [String: Any] {
            [kCGWindowOwnerPID as String: NSNumber(value: pid), kCGWindowLayer as String: NSNumber(value: layer),
             kCGWindowBounds as String: frame.dictionaryRepresentation]
        }
        func editing(_ windows: [[String: Any]]) -> Bool {
            EditWidgetsMode.isEditingWidgets(windows: windows, notificationCenterPIDs: [814], displayBounds: display)
        }
        let gallery = CGRect(x: 167, y: 375, width: 1177, height: 702)
        let notificationCenter = window(layer: 23, CGRect(x: 0, y: 0, width: 1512, height: 982))
        XCTAssertTrue(editing([notificationCenter, window(gallery)]))
        XCTAssertTrue(editing([window(layer: 21, gallery)]))
        XCTAssertTrue(editing([window(layer: 23, gallery)]))
        // Opened from Notification Center the gallery sits at the left edge, partly off screen sideways.
        XCTAssertTrue(editing([window(CGRect(x: -13, y: 375, width: 1177, height: 702))]))
        // Notification Center alone: its full-screen window is at layer 23 and big, but covers the whole display.
        XCTAssertFalse(editing([notificationCenter]))
        XCTAssertFalse(editing([window(layer: 23, CGRect(x: -20, y: -20, width: 1600, height: 1100))]))
        XCTAssertFalse(editing([]))
        // Sliding out after Done, 55 pt still on screen; and sliding out at 45 % (the first check after Done).
        XCTAssertFalse(editing([notificationCenter, window(CGRect(x: 167, y: 927, width: 1177, height: 702))]))
        XCTAssertFalse(editing([window(CGRect(x: 167, y: 663, width: 1177, height: 702))]))
        // Another process, a small Notification Center window, other layers.
        XCTAssertFalse(editing([window(pid: 1234, gallery)]))
        XCTAssertFalse(editing([window(CGRect(x: 1100, y: 40, width: 360, height: 80))]))
        XCTAssertFalse(editing([window(layer: 20, gallery), window(layer: 24, gallery), window(layer: -2147483602, gallery)]))
        XCTAssertFalse(EditWidgetsMode.isEditingWidgets(windows: [window(gallery)], notificationCenterPIDs: [], displayBounds: display))
        // A second display to the right of the first.
        let wide = display + [CGRect(x: 1512, y: 0, width: 1920, height: 1080)]
        XCTAssertTrue(EditWidgetsMode.isEditingWidgets(windows: [window(CGRect(x: 1800, y: 400, width: 1177, height: 702))],
                                                       notificationCenterPIDs: [814], displayBounds: wide))
    }

    /// Wu's tests on macOS 27 (2026-12-10): one level above the desktop level survives Stage Manager and Show Items: On
    /// Desktop off, so that is the default; Edit Widgets keeps only the icon level, so the windows go up while it is
    /// open. macOS keeps a window it hid hidden after it changes level, so each change moves the content to new
    /// windows (overlay still above the wallpaper, both under Finder's icons).
    @MainActor
    func testEditingWidgetsMovesWallpaperAndOverlayToNewWindowsOnTheIconLevelAndBack() async throws {
        let display = try XCTUnwrap(DesktopDisplay.primary())
        var editing = false
        let original = DesktopLayerOrdering.readEditingWidgets
        DesktopLayerOrdering.readEditingWidgets = { editing }
        DesktopLayerOrdering.refresh()
        let runtime = DesktopWindowRuntime(identifier: identifier, primaryDisplay: { display })
        let owner = OverlayWindowOwner(displayID: .init("display-items-test"))
        defer { owner.close(); runtime.stop(); DesktopLayerOrdering.readEditingWidgets = original; DesktopLayerOrdering.refresh() }
        let content = NSView()
        XCTAssertTrue(runtime.present(content))
        let overlayContent = NSView()
        try owner.present(overlayContent, for: UUID(), display: display)
        let firstWallpaper = try XCTUnwrap(runtime.window), firstOverlay = try XCTUnwrap(owner.window)
        let stage = try XCTUnwrap(firstOverlay.contentView)
        XCTAssertEqual(DesktopLayerOrdering.restingLevel.rawValue, Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        XCTAssertEqual(DesktopLayerOrdering.restingLevel.rawValue, DesktopLayerOrdering.iconLevel.rawValue - 19)
        XCTAssertEqual(firstWallpaper.level, DesktopLayerOrdering.restingLevel)
        XCTAssertEqual(firstOverlay.level, DesktopLayerOrdering.restingLevel)
        try await assertOverlayAboveWallpaper(firstWallpaper, firstOverlay, on: display)

        // Nothing changed: same windows.
        DesktopLayerOrdering.refresh()
        XCTAssertTrue(runtime.window === firstWallpaper); XCTAssertTrue(owner.window === firstOverlay)

        editing = true
        DesktopLayerOrdering.refresh()
        let wallpaper = try XCTUnwrap(runtime.window), overlay = try XCTUnwrap(owner.window)
        try assertMoved(from: (firstWallpaper, firstOverlay), to: (wallpaper, overlay), level: DesktopLayerOrdering.iconLevel,
                        content: content, stage: stage, overlayContent: overlayContent)
        try await assertOverlayAboveWallpaper(wallpaper, overlay, on: display)

        editing = false
        DesktopLayerOrdering.refresh()
        let back = try XCTUnwrap(runtime.window), backOverlay = try XCTUnwrap(owner.window)
        try assertMoved(from: (wallpaper, overlay), to: (back, backOverlay), level: DesktopLayerOrdering.restingLevel,
                        content: content, stage: stage, overlayContent: overlayContent)
        try await assertOverlayAboveWallpaper(back, backOverlay, on: display)
    }

    @MainActor
    private func assertMoved(from old: (wallpaper: NSWindow, overlay: NSWindow), to new: (wallpaper: NSWindow, overlay: NSWindow),
                             level: NSWindow.Level, content: NSView, stage: NSView, overlayContent: NSView,
                             file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertFalse(new.wallpaper === old.wallpaper, file: file, line: line)
        XCTAssertFalse(new.overlay === old.overlay, file: file, line: line)
        XCTAssertFalse(old.wallpaper.isVisible, file: file, line: line); XCTAssertFalse(old.overlay.isVisible, file: file, line: line)
        XCTAssertTrue(new.wallpaper.contentView === content, file: file, line: line)
        XCTAssertTrue(new.overlay.contentView === stage, file: file, line: line)
        XCTAssertTrue(overlayContent.isDescendant(of: stage), file: file, line: line)
        XCTAssertEqual(new.wallpaper.level, level, file: file, line: line)
        XCTAssertEqual(new.overlay.level, level, file: file, line: line)
        XCTAssertEqual(DesktopWallpaperWindow.wallpaperLevel, level, file: file, line: line)
        XCTAssertTrue(new.wallpaper.isVisible, file: file, line: line); XCTAssertTrue(new.overlay.isVisible, file: file, line: line)
        XCTAssertEqual(NSApp.windows.filter { $0.identifier == identifier && $0.isVisible }.count, 1, file: file, line: line)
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
