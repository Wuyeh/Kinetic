import AppKit

/// Module 2：仅管理一个主显示器桌面窗口的创建、对齐、显示与释放。
/// 不管理 Wallpaper 播放状态、导入、Video/Web Renderer 或系统壁纸文件。
@MainActor
final class DesktopWindowRuntime: NSObject {
    private(set) var window: DesktopWallpaperWindow?
    private(set) var targetDisplay: DesktopDisplay?

    private let identifier: NSUserInterfaceItemIdentifier
    private let primaryDisplay: @MainActor () -> DesktopDisplay?
    private let applicationNotifications: NotificationCenter
    private let workspaceNotifications: NotificationCenter
    private var content: NSView?
    private var isObserving = false

    /// 启动时只清理当前进程中同标识的残留桌面窗口，不触碰主窗口或其他 App。
    /// 崩溃进程的窗口由 WindowServer 回收；这里处理本进程恢复 / 重建时的残留。
    static func closeOrphanedWindows(in windows: [NSWindow], identifier: NSUserInterfaceItemIdentifier) {
        for window in windows where window.identifier == identifier {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }

    init(
        identifier: NSUserInterfaceItemIdentifier,
        primaryDisplay: @escaping @MainActor () -> DesktopDisplay? = { DesktopDisplay.primary() },
        applicationNotifications: NotificationCenter = .default,
        workspaceNotifications: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        self.identifier = identifier
        self.primaryDisplay = primaryDisplay
        self.applicationNotifications = applicationNotifications
        self.workspaceNotifications = workspaceNotifications
        super.init()
    }

    /// 返回 false 仅表示主屏暂不可用；保留内容，收到屏幕变化通知后再对齐显示。
    @discardableResult
    func present(_ contentView: NSView) -> Bool {
        content = contentView
        window?.contentView = contentView
        beginObservingIfNeeded()
        return synchronizePrimaryDisplay()
    }

    /// 幂等释放，只处理自己持有的窗口；原生静态壁纸始终在该窗口下方。
    func stop() {
        applicationNotifications.removeObserver(self)
        workspaceNotifications.removeObserver(self)
        NotificationCenter.default.removeObserver(self, name: DesktopLayerOrdering.levelDidChange, object: nil)
        isObserving = false
        window?.orderOut(nil)
        window?.contentView = nil
        window?.close()
        window = nil
        targetDisplay = nil
        content = nil
    }

    @discardableResult
    private func synchronizePrimaryDisplay() -> Bool {
        guard let content else { return false }
        guard let display = primaryDisplay(), display.hasUsableFrame else {
            // 拔插过程暂时无主屏时隐藏覆盖层，不任意选择副屏，也不改动系统壁纸。
            window?.orderOut(nil)
            targetDisplay = nil
            return false
        }

        if let window {
            if window.frame != display.frame {
                window.setFrame(display.frame, display: true, animate: false)
            }
        } else {
            let newWindow = DesktopWallpaperWindow(frame: display.frame, identifier: identifier)
            newWindow.contentView = content
            window = newWindow
        }
        targetDisplay = display
        // 只在桌面图标层内排序（排到最后，在图标与叠加层之下），不激活 App、不把桌面窗口变成 key/main window。
        if let window { DesktopLayerOrdering.placeWallpaper(window) }
        return true
    }

    private func beginObservingIfNeeded() {
        guard !isObserving else { return }
        applicationNotifications.addObserver(
            self, selector: #selector(displayEnvironmentDidChange(_:)),
            name: NSApplication.didChangeScreenParametersNotification, object: nil
        )
        for name in [
            NSWorkspace.activeSpaceDidChangeNotification,
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification
        ] {
            workspaceNotifications.addObserver(
                self, selector: #selector(displayEnvironmentDidChange(_:)), name: name, object: nil
            )
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(desktopLevelDidChange(_:)), name: DesktopLayerOrdering.levelDidChange, object: nil
        )
        isObserving = true
    }

    @objc private func desktopLevelDidChange(_ notification: Notification) {
        moveToCurrentLevel()
    }

    /// macOS keeps a window it hid together with the desktop items hidden even after it moves below them
    /// (Wu's test on macOS 27, 2026-12-10). So moving down, the content moves to a new window that first appears on the new level.
    func moveToCurrentLevel() {
        guard let old = window, old.level != DesktopLayerOrdering.level else { return }
        // Moving back up keeps the window: it was never hidden, and swapping windows shows a blank moment.
        guard DesktopLayerOrdering.level == DesktopLayerOrdering.belowIconLevel else {
            old.level = DesktopLayerOrdering.level
            if old.isVisible { DesktopLayerOrdering.placeWallpaper(old) }
            return
        }
        let replacement = DesktopWallpaperWindow(frame: old.frame, identifier: identifier)
        let shown = old.isVisible
        old.contentView = nil
        replacement.contentView = content
        window = replacement
        if shown { DesktopLayerOrdering.placeWallpaper(replacement) }
        old.orderOut(nil)
        old.close()
    }

    @objc private func displayEnvironmentDidChange(_ notification: Notification) {
        synchronizePrimaryDisplay()
    }

    deinit {
        applicationNotifications.removeObserver(self)
        workspaceNotifications.removeObserver(self)
        NotificationCenter.default.removeObserver(self, name: DesktopLayerOrdering.levelDidChange, object: nil)
    }
}
