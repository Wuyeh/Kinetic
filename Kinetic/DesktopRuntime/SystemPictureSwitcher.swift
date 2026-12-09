import AppKit
import Combine
import ServiceManagement

/// 后台小助手 KineticWallpaperAgent 的登录项（`SMAppService.loginItem`）。状态的含义与「登录时启动」相同。
@MainActor
final class WallpaperAgentLoginItemService: LoginItemService {
    private let service: SMAppService
    init(identifier: String) { service = SMAppService.loginItem(identifier: identifier) }

    var status: LoginItemStatus {
        switch service.status {
        case .enabled: .enabled
        case .requiresApproval: .requiresApproval
        case .notRegistered, .notFound: .disabled
        @unknown default: .disabled
        }
    }
    func register() throws { try service.register() }
    func unregister() throws { try service.unregister() }
    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}

/// 「从系统墙纸设置切换」（Wu，2026-12-09）：在 系统设置 › 墙纸 点 Kinetic 的封面，那台显示器就播放对应的动态壁纸。
///
/// Kinetic 运行时由这里每秒看一次各显示器的系统壁纸；没运行时由登录项小助手发现并在后台启动 Kinetic，
/// Kinetic 启动后看到封面就接着播放。选了封面的屏幕由「同步为系统壁纸」记住原来的系统壁纸，停止或退出时换回。
/// 设置 › 播放里的开关默认开；关掉时删掉封面、注销小助手，选了封面的屏幕换回原来的壁纸。
@MainActor
final class SystemPictureSwitcher: ObservableObject {
    @Published private(set) var agentStatus: LoginItemStatus = .disabled
    @Published private(set) var agentError: String?
    let covers: SystemWallpaperCovers
    /// 在系统设置里把 Kinetic 的画面换成普通照片时，停掉这台显示器的动态壁纸（照片立刻可见）。
    /// 只在换掉的是 Kinetic 的封面或静止画面时，照片文件夹自动轮换不会触发。
    static let stopsWhenOtherPictureChosen = true

    private let settings: SettingsStore
    private let runtime: WallpaperRuntimeManager
    private let library: WallpaperLibrary
    private let provider: SystemWallpaperProvider?
    private let pictures: SystemDesktopPictures
    private let agent: LoginItemService?
    private let store: SystemPictureStateStore?
    private let apply: @MainActor (Wallpaper, DisplayID) -> Void
    private let watcher: SystemPictureWatcher
    private var enabled: Bool
    private var started = false
    private var subscriptions = Set<AnyCancellable>()
    private var activationObserver: NSObjectProtocol?

    init(settings: SettingsStore, runtime: WallpaperRuntimeManager, library: WallpaperLibrary,
         covers: SystemWallpaperCovers, provider: SystemWallpaperProvider?, pictures: SystemDesktopPictures,
         agent: LoginItemService?, store: SystemPictureStateStore?,
         interval: TimeInterval = SystemPictureShare.pollInterval,
         apply: @escaping @MainActor (Wallpaper, DisplayID) -> Void) {
        self.settings = settings; self.runtime = runtime; self.library = library; self.covers = covers
        self.provider = provider; self.pictures = pictures; self.agent = agent; self.store = store; self.apply = apply
        enabled = settings.state.systemPictureSwitchEnabled
        watcher = SystemPictureWatcher(
            read: { [weak runtime] in
                var result: [String: SystemDesktopPicture] = [:]
                for display in runtime?.displayIDs ?? [] { result[display.rawValue] = pictures.current(on: display) }
                return result
            },
            isCover: { [weak covers] in covers?.isCover($0) == true },
            isKinetic: { [weak covers, weak provider] in covers?.isCover($0) == true || provider?.isKineticPicture($0) == true },
            store: store, interval: interval)
        watcher.onChange = { [weak self] in self?.handle($0) }
        provider?.didSetPicture = { [weak self] display, url in self?.watcher.expect(url, on: display.rawValue) }
        settings.$state.map(\.systemPictureSwitchEnabled).removeDuplicates().dropFirst()
            .sink { [weak self] in self?.setEnabled($0) }.store(in: &subscriptions)
    }

    deinit {
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
    }

    var isEnabled: Bool { enabled }

    /// 启动时（恢复上次的壁纸之后）调用：已经选着封面的屏幕直接播放对应的壁纸。
    func start() {
        guard !started else { return }
        started = true
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshAgentStatus() }
        }
        store?.update { $0.stillsFolder = provider?.folder.path; $0.enabled = enabled }
        if enabled { turnOn(atLaunch: true) } else { turnOff() }
    }

    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        enabled = value
        store?.update { $0.enabled = value }
        guard started else { return }
        if value { turnOn(atLaunch: false) } else { turnOff() }
    }

    func shutdown() {
        watcher.stop()
        covers.stop()
        subscriptions.removeAll()
    }

    func openWallpaperSettings() {
        let urls = ["x-apple.systempreferences:com.apple.Wallpaper-Settings.extension",
                    "x-apple.systempreferences:com.apple.preference.desktopscreeneffect"]
        for string in urls {
            if let url = URL(string: string), NSWorkspace.shared.open(url) { return }
        }
    }

    func revealCoversFolder() {
        try? FileManager.default.createDirectory(at: covers.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([covers.folder])
    }

    func openLoginItemSettings() { agent?.openSystemSettings() }

    func refreshAgentStatus() {
        agentStatus = agent?.status ?? .disabled
    }

    private func turnOn(atLaunch: Bool) {
        covers.start()
        if let agent, agent.status != .enabled {
            do { try agent.register(); agentError = nil } catch { agentError = error.localizedDescription }
        }
        refreshAgentStatus()
        watcher.start()
        // 启动时已经选着封面的屏幕（小助手刚为它启动了 Kinetic，或 Kinetic 没开时选的）。
        if atLaunch {
            for display in runtime.displayIDs {
                guard let current = pictures.current(on: display), covers.isCover(current.url) else { continue }
                handle(.cover(display: display.rawValue, url: current.url, previous: watcher.userPicture(on: display.rawValue)))
            }
        }
    }

    private func turnOff() {
        watcher.stop()
        provider?.releaseCovers()
        covers.removeAll()
        if let agent, agent.status != .disabled {
            do { try agent.unregister(); agentError = nil } catch { agentError = error.localizedDescription }
        }
        refreshAgentStatus()
    }

    func handle(_ change: SystemPictureWatcher.Change) {
        guard enabled else { return }
        switch change {
        case .cover(let key, let url, let previous):
            let display = DisplayID(key)
            guard runtime.hasDisplay(display), let id = covers.wallpaperID(forCover: url),
                  let wallpaper = library.wallpaper(id: id), SystemWallpaperCovers.isPlayable(wallpaper) else { return }
            provider?.adoptCover(url, wallpaper: id, on: display, original: previous)
            let state = runtime.state(of: display)
            if runtime.activeWallpaper(on: display)?.id == id, state?.preparingWallpaperID == nil {
                switch state?.playbackState {
                case .playing, .smartPaused: return
                case .manualPaused: runtime.resume(.display(display)); return
                default: break
                }
            } else if state?.preparingWallpaperID == id {
                return
            }
            apply(wallpaper, display)
        case .other(let key, _, let replacedKinetic):
            let display = DisplayID(key)
            guard Self.stopsWhenOtherPictureChosen, replacedKinetic, runtime.hasDisplay(display),
                  let state = runtime.state(of: display)?.playbackState,
                  [.playing, .manualPaused, .smartPaused, .preparing].contains(state) else { return }
            runtime.stop(.display(display))
        }
    }
}
