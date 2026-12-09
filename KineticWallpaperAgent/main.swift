import AppKit

/// 「从系统墙纸设置切换」的后台小助手（Kinetic 的登录项，没有界面，Wu 2026-12-09）。
///
/// Kinetic 没在运行时，每秒读一次各显示器的系统壁纸；发现用户在 系统设置 › 墙纸 选了 Kinetic 的封面，
/// 就在后台启动 Kinetic（不抢焦点、不弹主窗口），由 Kinetic 播放对应的动态壁纸。Kinetic 运行时什么都不做。
/// 只启动它所在的那个 Kinetic.app。设置里的开关关掉后自行退出。
@MainActor
final class WallpaperAgent: NSObject, NSApplicationDelegate {
    private let store = SystemPictureStateStore.shared()
    /// Kinetic.app/Contents/Library/LoginItems/KineticWallpaperAgent.app → Kinetic.app
    private let kineticURL = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    private lazy var kineticID = Bundle(url: kineticURL)?.bundleIdentifier
    private var watcher: SystemPictureWatcher?
    private var screensAsleep = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard kineticID != nil, kineticURL.pathExtension == "app" else { NSApp.terminate(nil); return }
        let stills = store?.load().stillsFolder.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let watcher = SystemPictureWatcher(
            read: { SystemPictureShare.currentScreenPictures() },
            isCover: { SystemPictureShare.isFile($0, directlyIn: SystemPictureShare.coversFolder) },
            isKinetic: { url in
                SystemPictureShare.isFile(url, directlyIn: SystemPictureShare.coversFolder)
                    || stills.map { SystemPictureShare.isFile(url, directlyIn: $0) } == true
            },
            store: store)
        watcher.onChange = { [weak self] in self?.handle($0) }
        self.watcher = watcher
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspace.addObserver(self, selector: #selector(applicationsChanged(_:)), name: name, object: nil)
        }
        workspace.addObserver(self, selector: #selector(screensSlept), name: NSWorkspace.screensDidSleepNotification, object: nil)
        workspace.addObserver(self, selector: #selector(screensWoke), name: NSWorkspace.screensDidWakeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        update()
    }

    private var isKineticRunning: Bool {
        guard let kineticID else { return false }
        return NSRunningApplication.runningApplications(withBundleIdentifier: kineticID).contains { !$0.isTerminated }
    }

    @objc private func applicationsChanged(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        guard app?.bundleIdentifier == kineticID else { return }
        update()
    }

    @objc private func screensSlept() { screensAsleep = true; update() }
    @objc private func screensWoke() { screensAsleep = false; update() }
    /// 接上或拔下显示器：以现在的画面为起点。
    @objc private func screensChanged() { if watcher?.isRunning == true { watcher?.baseline() } }

    /// Kinetic 运行时、屏幕睡眠时不看；Kinetic 退出后以它换回的壁纸为起点重新开始。
    private func update() {
        guard store?.load().enabled != false else { NSApp.terminate(nil); return }
        if isKineticRunning || screensAsleep { watcher?.stop() } else { watcher?.start() }
    }

    private func handle(_ change: SystemPictureWatcher.Change) {
        guard case .cover = change, !isKineticRunning else { return }
        guard store?.load().enabled != false else { NSApp.terminate(nil); return }
        store?.update { $0.launchRequestedAt = Date() }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        NSWorkspace.shared.openApplication(at: kineticURL, configuration: configuration) { _, _ in }
    }
}

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let agent = WallpaperAgent()
    application.delegate = agent
    application.setActivationPolicy(.prohibited)
    application.run()
}
