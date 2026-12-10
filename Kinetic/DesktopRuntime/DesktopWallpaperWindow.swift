import AppKit

/// 仅负责桌面层窗口的系统行为；内容由上层注入，不创建任何播放器。
@MainActor
final class DesktopWallpaperWindow: NSWindow {
    /// 与 Finder 桌面图标窗口同一层，排在该层最后面（图标之下）。用户 2026-10-09 反馈：打开“编辑小组件”时
    /// 系统会把除这一层以外的桌面级窗口全部藏起，原来的 desktop + 1 因此在编辑期间消失（实测见
    /// EDIT_WIDGETS_WALLPAPER_QA.md）。同层内的先后由 `DesktopLayerOrdering` 维持：壁纸 < 叠加层 < 图标。
    /// macOS 藏起桌面项目时（台前调度，或关掉「显示项目：在桌面上」）改用图标下面一层，见 `DesktopItemsSetting`。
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

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // 桌面必须覆盖完整 frame，不能被 AppKit 收缩到排除了菜单栏/Dock 的 visibleFrame。
        frameRect
    }
}

/// What System Settings > Desktop & Dock says about desktop items. When macOS hides them (Stage Manager with
/// "Show Items: In Stage Manager" off, or "Show Items: On Desktop" off), it hides Finder's whole desktop-icon level
/// while app windows are open, Kinetic's wallpaper included. Wu's test on macOS 27 (2026-12-10): the level just below
/// the icons stays on screen then; a Reddit user lost the wallpaper this way. Same default on macOS 13–27.
struct DesktopItemsSetting: Equatable {
    var stageManager = false
    var hiddenInStageManager = true
    var hiddenOnDesktop = false
    var hidesDesktopItems: Bool { stageManager ? hiddenInStageManager : hiddenOnDesktop }

    /// Read-only access to com.apple.WindowManager through a sandbox exception. A missing key means the default.
    static func current() -> DesktopItemsSetting {
        let domain = "com.apple.WindowManager" as CFString
        CFPreferencesAppSynchronize(domain)
        func flag(_ key: String) -> Bool? { (CFPreferencesCopyAppValue(key as CFString, domain) as? NSNumber)?.boolValue }
        var setting = DesktopItemsSetting()
        setting.stageManager = flag("GloballyEnabled") ?? setting.stageManager
        setting.hiddenInStageManager = flag("HideDesktop") ?? setting.hiddenInStageManager
        setting.hiddenOnDesktop = flag("StandardHideDesktopIcons") ?? setting.hiddenOnDesktop
        return setting
    }
}

/// Kinetic's desktop windows share Finder's desktop-icon level, the only desktop level macOS keeps on screen
/// in Edit Widgets mode. Within that level the wallpaper stays at the back and overlays go directly under
/// Finder's icon window on their display, so icons always draw on top. While macOS hides desktop items, the
/// windows move one level down (still under the icons) so they don't disappear with them. Reads only window-list
/// metadata (owner, level, bounds): no Screen Recording or Accessibility permission.
@MainActor
enum DesktopLayerOrdering {
    static let iconLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)))
    static let belowIconLevel = NSWindow.Level(rawValue: iconLevel.rawValue - 1)
    /// Tests replace this.
    static var readSetting: () -> DesktopItemsSetting = DesktopItemsSetting.current
    private(set) static var setting = DesktopItemsSetting()
    private static var watcher: Timer?
    static var level: NSWindow.Level { setting.hidesDesktopItems ? belowIconLevel : iconLevel }

    /// Wallpaper: back of the level, behind Finder's icons and any overlay.
    static func placeWallpaper(_ window: NSWindow) {
        watchSetting()
        window.level = level
        window.orderBack(nil)
    }
    /// Overlay: just under Finder's icon window on the same display; with no desktop icons (or one level down), front of the level.
    static func placeOverlay(_ window: NSWindow, on frame: CGRect) {
        watchSetting()
        window.level = level
        if level == iconLevel, let icons = finderDesktopWindow(covering: frame) { window.order(.below, relativeTo: icons) }
        else { window.orderFrontRegardless() }
    }
    /// Posted when `level` changes. Moving down, wallpaper and overlay owners move their content to a new window:
    /// macOS keeps a window it hid together with the desktop items hidden even after the window moves below them,
    /// while a window that first appears there stays visible (Wu's test on macOS 27, 2026-12-10). Moving back up,
    /// they keep the window.
    nonisolated static let levelDidChange = Notification.Name("Kinetic.DesktopLayerOrdering.levelDidChange")

    /// Reads the setting again and announces a level change.
    static func refresh() {
        let latest = readSetting()
        guard latest != setting else { return }
        let previous = level
        setting = latest
        if level != previous { NotificationCenter.default.post(name: levelDidChange, object: nil) }
    }
    /// System Settings has no change notification for these keys, so check five times a second once a desktop window exists.
    private static func watchSetting() {
        guard watcher == nil else { return }
        setting = readSetting()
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
