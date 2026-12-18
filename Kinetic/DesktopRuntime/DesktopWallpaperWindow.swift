import AppKit

/// 仅负责桌面层窗口的系统行为；内容由上层注入，不创建任何播放器。
@MainActor
final class DesktopWallpaperWindow: NSWindow {
    /// 平时在桌面层上面一层（desktop + 1，2026-10-09 以前就用这一层）：macOS 藏起桌面项目时（台前调度，或关掉
    /// 「显示项目：在桌面上」）会连图标层一起藏起，这一层仍然留在屏幕上（Wu 2026-12-10 在 macOS 27 上实测）。
    /// “编辑小组件”模式相反，除图标层以外的桌面级窗口全部藏起（用户 2026-10-09 反馈，实测见
    /// EDIT_WIDGETS_WALLPAPER_QA.md），所以只在这个模式打开时升到图标层、排在该层最后面，见 `EditWidgetsMode`。
    /// 先后由 `DesktopLayerOrdering` 维持：壁纸 < 叠加层 < 图标。
    static var wallpaperLevel: NSWindow.Level { DesktopLayerOrdering.level }

    init(frame: NSRect, identifier: NSUserInterfaceItemIdentifier) {
        super.init(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        self.identifier = identifier
        level = Self.wallpaperLevel
        collectionBehavior = [
            .canJoinAllSpaces, .stationary, .ignoresCycle,
            .fullScreenNone, .fullScreenDisallowsTiling
        ]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = true
        acceptsMouseMovedEvents = false
        isMovable = false
        hidesOnDeactivate = false
        canHide = false
        isExcludedFromWindowsMenu = true
        isRestorable = false
        isReleasedWhenClosed = false
        tabbingMode = .disallowed
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    /// WebKit hands a page plain cursor moves (CSS :hover, hover effects) only while it thinks the page's window is
    /// active, and it asks the window itself (probe on macOS 27, 2026-12-18: without this, forwarded moves only update
    /// scrollbars). This window never becomes key (`canBecomeKey`); keyboard input still goes to `NSApp.keyWindow`.
    /// WebKit's own test runner does the same.
    override var isKeyWindow: Bool { true }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // 桌面必须覆盖完整 frame，不能被 AppKit 收缩到排除了菜单栏/Dock 的 visibleFrame。
        frameRect
    }
}

/// macOS Edit Widgets mode (right-click the desktop > Edit Widgets, or the button at the bottom of Notification
/// Center). Probe on macOS 27 (2026-12-10): while it is open, Notification Center shows its widget gallery, a window
/// at layer 22 of about 1177×702 that slides up from the bottom of the screen and slides back down on Done.
/// Notification Center on its own only adds a full-screen window at layer 23. Uses the owner's process id, the layer
/// and the bounds only: window names need Screen Recording, and the process name is localized.
enum EditWidgetsMode {
    static let notificationCenterBundleIdentifier = "com.apple.notificationcenterui"
    /// 22 on macOS 27. It is a private level, so the levels either side of it count too.
    static let galleryLayers = 21...23
    static let minimumGallerySize = CGSize(width: 600, height: 400)

    /// True while the gallery has at least half of its height on a display; less means it is still sliding in or
    /// already sliding out. A window covering a whole display is Notification Center's own full-screen window (layer 23),
    /// open with or without the gallery, so it never counts. Bounds use the window list's global top-left coordinates,
    /// like `CGDisplayBounds`.
    static func isEditingWidgets(windows: [[String: Any]], notificationCenterPIDs: Set<pid_t>, displayBounds: [CGRect]) -> Bool {
        windows.contains { window in
            guard let pid = (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, notificationCenterPIDs.contains(pid),
                  let layer = (window[kCGWindowLayer as String] as? NSNumber)?.intValue, galleryLayers.contains(layer),
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.width >= minimumGallerySize.width, frame.height >= minimumGallerySize.height,
                  !displayBounds.contains(where: { frame.contains($0) }) else { return false }
            return displayBounds.contains { frame.intersection($0).height * 2 >= frame.height }
        }
    }

    static func current() -> Bool {
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: notificationCenterBundleIdentifier)
            .map(\.processIdentifier))
        guard !pids.isEmpty,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return false }
        return isEditingWidgets(windows: windows, notificationCenterPIDs: pids, displayBounds: activeDisplayBounds())
    }

    static func activeDisplayBounds() -> [CGRect] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return [] }
        return displays.prefix(Int(count)).map(CGDisplayBounds)
    }
}

/// Kinetic's desktop windows rest one level above the desktop level (`restingLevel`, Kinetic's level before
/// 2026-10-09): as low as possible, so other desktop tools can sit above Kinetic, yet above the system desktop picture
/// on every supported macOS (macOS 13 draws it, with the Dock's, at the desktop level itself; macOS 14 and later lower
/// still). macOS keeps that level on screen when it hides desktop items (Stage Manager, or "Show Items: On Desktop"
/// off), which hides Finder's icon level (Wu's test on macOS 27, 2026-12-10). Edit Widgets mode is the opposite: it
/// hides every desktop level except the icon level, so only while that mode is open (`EditWidgetsMode`) do the
/// windows move up into it. The wallpaper stays at the back and overlays go in front of it; sharing the icon level,
/// overlays go directly under Finder's icon window on their display, so icons always draw on top. Reads only
/// window-list metadata (owner, level, bounds): no Screen Recording or Accessibility permission.
@MainActor
enum DesktopLayerOrdering {
    static let iconLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)))
    static let restingLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
    /// Tests replace this.
    static var readEditingWidgets: () -> Bool = EditWidgetsMode.current
    private(set) static var editingWidgets = false
    private static var watcher: Timer?
    static var level: NSWindow.Level { editingWidgets ? iconLevel : restingLevel }

    /// Wallpaper: back of the level, behind Finder's icons and any overlay.
    static func placeWallpaper(_ window: NSWindow) {
        watchEditWidgets()
        window.level = level
        window.orderBack(nil)
    }
    /// Overlay: on the icon level, just under Finder's icon window on the same display; otherwise (or with no desktop
    /// icons) front of the level.
    static func placeOverlay(_ window: NSWindow, on frame: CGRect) {
        watchEditWidgets()
        window.level = level
        if level == iconLevel, let icons = finderDesktopWindow(covering: frame) { window.order(.below, relativeTo: icons) }
        else { window.orderFrontRegardless() }
    }
    /// Posted when `level` changes. Wallpaper and overlay owners then move their content to a new window on the new
    /// level: macOS keeps a window it hid hidden after the window changes level, while a window that first appears
    /// there shows (Wu's tests on macOS 27, 2026-12-10). Entering Edit Widgets, macOS has already hidden the window
    /// on the resting level; leaving it while desktop items are hidden, macOS hides the icon level.
    nonisolated static let levelDidChange = Notification.Name("Kinetic.DesktopLayerOrdering.levelDidChange")

    /// Checks Edit Widgets mode again and announces a level change.
    static func refresh() {
        let latest = readEditingWidgets()
        guard latest != editingWidgets else { return }
        editingWidgets = latest
        NotificationCenter.default.post(name: levelDidChange, object: nil)
    }
    /// macOS announces nothing when Edit Widgets opens or closes, so check the window list five times a second once a
    /// desktop window exists.
    private static func watchEditWidgets() {
        guard watcher == nil else { return }
        editingWidgets = readEditingWidgets()
        let timer = Timer(timeInterval: 0.2, repeats: true) { _ in MainActor.assumeIsolated { refresh() } }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        watcher = timer
    }
    /// Finder's desktop window for a display frame in AppKit coordinates, if desktop icons are shown.
    static func finderDesktopWindow(covering frame: CGRect) -> Int? {
        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let target = quartzFrame(frame)
        return list.first { window in
            guard (window[kCGWindowOwnerPID as String] as? Int32) == finder,
                  (window[kCGWindowLayer as String] as? Int) == iconLevel.rawValue,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds) else { return false }
            return rect.intersects(target)
        }.flatMap { $0[kCGWindowNumber as String] as? Int }
    }
    /// AppKit's bottom-left origin to the window list's top-left origin of the primary display.
    static func quartzFrame(_ frame: CGRect) -> CGRect {
        let height = NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
        return CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
    }
}
