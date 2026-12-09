import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Module 25: a stable settings map. Future features have no inactive-looking fake controls.
enum SettingsSection: String, CaseIterable, Identifiable {
    case general, appearance, playback, web, steam, weather, music, performance, shortcuts, permissions, about
    var id: String { rawValue }
    var titleKey: String { "settings.\(rawValue)" }
    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "paintbrush"
        case .playback: return "play.circle"
        case .web: return "globe"
        case .steam: return "gamecontroller"
        case .weather: return "cloud.sun"
        case .music: return "music.note"
        case .performance: return "gauge.with.dots.needle.50percent"
        case .shortcuts: return "keyboard"
        case .permissions: return "lock.shield"
        case .about: return "info.circle"
        }
    }
}

/// 从别处打开设置窗口时要显示的页面（例如 Workshop 的「打开 Steam 设置」直接到 Steam 页面）。
/// 设置窗口出现或已经打开时取走请求并切换过去；没有请求时保持原来的页面。
@MainActor
final class SettingsNavigation: ObservableObject {
    static let shared = SettingsNavigation()
    @Published private(set) var requested: SettingsSection?

    func request(_ section: SettingsSection) { requested = section }

    func take() -> SettingsSection? {
        defer { requested = nil }
        return requested
    }
}

@MainActor
struct KineticSettingsView: View {
    @ObservedObject var appDelegate: AppDelegate
    var body: some View {
        Group {
            if let coordinator = appDelegate.onboardingCoordinator {
                InteractiveOnboardingHost(coordinator: coordinator, surface: .settings) { settingsContent }
                    .background { OnboardingSettingsWindowBridge(coordinator: coordinator).frame(width: 0, height: 0) }
            } else { settingsContent }
        }
        .background { WindowGlassBackground(style: .sidebar).ignoresSafeArea() }
        .toggleStyle(CapsuleToggleStyle())
    }
    private var settingsContent: some View {
        Group {
            if let runtime = appDelegate.runtimeManager {
                SettingsContentView(settings: appDelegate.settingsStore, runtime: runtime,
                                    loginItems: appDelegate.loginItems, steam: appDelegate.steamService,
                                    store: appDelegate.steamStore, engineAssets: appDelegate.engineAssets,
                                    library: appDelegate.library,
                                    monitor: appDelegate.smartPauseMonitor,
                                    sceneProperties: appDelegate.sceneProperties,
                                    videoPlayback: appDelegate.videoPlayback,
                                    webPlayback: appDelegate.webPlayback,
                                    weatherSettings: appDelegate.weatherSettings,
                                    audioResponse: appDelegate.audioResponse, music: appDelegate.music,
                                    shortcuts: appDelegate.globalShortcuts,
                                    adaptiveFrameRate: appDelegate.adaptiveFrameRate,
                                    systemWallpaper: appDelegate.systemWallpaper,
                                    systemPictureSwitcher: appDelegate.systemPictureSwitcher,
                                    updates: appDelegate.updates,
                                    permissions: appDelegate.permissions,
                                    problems: appDelegate.problemLog,
                                    onBrowseAerials: { appDelegate.showAppleAerials() },
                                    onEditParticles: { appDelegate.showParticles() },
                                    onReplayOnboarding: { NSApp.keyWindow?.close(); appDelegate.showWelcome() })
            } else {
                ProgressView().frame(width: 800, height: 570)
            }
        }
    }
}

@MainActor
struct SettingsContentView: View {
    @Environment(\.onboardingContext) private var onboarding
    @ObservedObject var settings: SettingsStore
    @ObservedObject var runtime: WallpaperRuntimeManager
    @ObservedObject var loginItems: LoginItemController
    let steam: SteamAcquisitionService?
    let store: SteamStoreService?
    var engineAssets: EngineAssetsStore? = nil
    let library: WallpaperLibrary?
    let monitor: SmartPauseMonitor?
    var sceneProperties: ScenePropertyStore? = nil
    var videoPlayback: VideoPlaybackStore? = nil
    var webPlayback: WebPlaybackStore? = nil
    var weatherSettings: WeatherSettingsModel? = nil
    var audioResponse: AudioResponseService? = nil
    var music: MusicService? = nil
    /// Module 49.
    var shortcuts: GlobalShortcutCenter? = nil
    /// Module 51.
    var adaptiveFrameRate: AdaptiveFrameRateController? = nil
    /// Module 53.
    var systemWallpaper: SystemWallpaperProvider? = nil
    /// 从系统墙纸设置切换（2026-12-09）。
    var systemPictureSwitcher: SystemPictureSwitcher? = nil
    /// Module 54.
    var updates: UpdateController? = nil
    /// Module 55.
    var permissions: PermissionCenter? = nil
    /// Module 57.
    var problems: ProblemLog? = nil
    var onBrowseAerials: (() -> Void)? = nil
    var onEditParticles: (() -> Void)? = nil
    var onReplayOnboarding: (() -> Void)? = nil
    @State private var section: SettingsSection = .general
    @State private var exceptionError: String?
    @ObservedObject private var navigation = SettingsNavigation.shared

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(SettingsSection.allCases) { page in
                        Button {
                            section = page
                            onboarding?.visitedSettings(page)
                        } label: {
                            // 图标放进固定宽度的槽里，不同宽度的符号后面文字仍然对齐。
                            HStack(spacing: 9) {
                                Image(systemName: page.symbol)
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(section == page ? AnyShapeStyle(MainWindowDesignTokens.accent)
                                                                     : AnyShapeStyle(.secondary))
                                    .frame(width: 22, height: 18)
                                Text(LocalizedStringKey(page.titleKey))
                                    .font(.system(size: 13, weight: section == page ? .semibold : .regular))
                                    .lineLimit(1)
                            }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 9).padding(.vertical, 8)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .background(section == page ? Color.primary.opacity(0.09) : .clear,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .accessibilityAddTraits(section == page ? .isSelected : [])
                        .onboardingTarget(.settingsSection(page))
                    }
                }.padding(.horizontal, 10).padding(.vertical, 14)
            }.frame(width: 172)
                .transformAnchorPreference(key: OnboardingAnchorKey.self, value: .bounds) { values, anchor in values[.sidebarArea] = anchor }
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Text(LocalizedStringKey(section.titleKey)).font(.system(size: 20, weight: .semibold))
                    .padding(.horizontal, 28).padding(.top, 24).padding(.bottom, 16)
                if section == .steam, let steam, let store {
                    SteamSettingsView(steam: steam, store: store, engineAssets: engineAssets, settings: settings)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: MainWindowDesignTokens.Card.groupSpacing) { page }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .padding(.horizontal, 28).padding(.bottom, 28)
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .onboardingTarget(.otherSettings)
        }
        .frame(width: 800, height: 570)
        .onAppear {
            loginItems.refresh()
            showRequestedSection()
        }
        .onChange(of: navigation.requested) { _ in showRequestedSection() }
    }

    private func showRequestedSection() {
        if let requested = navigation.take() { section = requested }
    }

    @ViewBuilder private var page: some View {
        switch section {
        case .general:
            KineticCard { LanguageSettingsSection() }
            if let onReplayOnboarding {
                KineticCard {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("新手引导").font(.headline)
                            note("重新查看 Kinetic 的主要功能和操作。")
                        }
                        Spacer(minLength: 12)
                        Button("重新播放新手引导…", action: onReplayOnboarding).kineticGlassButton().fixedSize()
                    }
                }
            }
            KineticCard {
                Toggle("settings.login", isOn: Binding(get: { loginItems.status.isOn }, set: { loginItems.setEnabled($0) }))
                loginItemNote
            }
            if let library {
                KineticCard { BackupSettingsSection(storage: library.storage) }
            }
            if let problems {
                KineticCard { RecentProblemsSection(log: problems, displayCount: { runtime.displayIDs.count }) }
            }
        case .appearance:
            KineticCard {
                Picker("settings.appearance.mode", selection: setting(\.appearance)) {
                    Text("settings.appearance.system").tag(AppearanceMode.system)
                    Text("settings.appearance.light").tag(AppearanceMode.light)
                    Text("settings.appearance.dark").tag(AppearanceMode.dark)
                }.pickerStyle(.radioGroup)
                note("settings.appearance.material")
            }
        case .playback:
            KineticCard {
                Toggle("settings.audio", isOn: Binding(get: { runtime.isAudioEnabled }, set: { runtime.setAudioEnabled($0) }))
            }
            smartPauseSettings
            KineticCard {
                Toggle("同步为系统壁纸", isOn: setting(\.systemWallpaperSyncEnabled))
                note("把 macOS 系统壁纸换成 Kinetic 当前壁纸的静止画面，让菜单栏、调度中心和切换桌面空间时看到的与动态壁纸一致。只在动态壁纸播放时替换；停止播放、关闭此开关或退出 Kinetic 时换回原来的系统壁纸，并删除这张静止画面。")
                if let systemWallpaper { SystemWallpaperStatus(provider: systemWallpaper) }
            }
            if let systemPictureSwitcher {
                KineticCard { SystemPictureSwitchSection(settings: settings, switcher: systemPictureSwitcher, covers: systemPictureSwitcher.covers) }
            }
            if let library, let videoPlayback {
                KineticCard { VideoPlaybackSettingsSection(library: library, store: videoPlayback, runtime: runtime) }
            }
            if let onBrowseAerials {
                KineticCard {
                    HStack(spacing: 12) {
                        Text("Apple 航拍").font(.headline)
                        Spacer(minLength: 12)
                        Button("浏览 Apple 航拍…", action: onBrowseAerials).kineticGlassButton().fixedSize()
                    }
                }
            }
            KineticCard {
                SceneDisplayFitControl(selection: setting(\.sceneDisplayFit)).pickerStyle(.radioGroup)
                note("settings.scene.displayFit.detail")
            }
            if let library, let sceneProperties {
                KineticCard { ScenePropertiesSection(library: library, store: sceneProperties, runtime: runtime) }
            }
        case .web:
            KineticCard {
                Toggle("settings.web.network", isOn: setting(\.webNetworkAccessEnabled))
                note("settings.web.security")
            }
            KineticCard {
                Toggle("暂停所有网页壁纸的鼠标交互", isOn: setting(\.webMouseInteractionPaused))
                note("只影响开启了「鼠标移动交互」的网页壁纸，各自的设置保留；也可以用快捷键切换（设置 › 快捷键）。")
            }
            Text("settings.web.appliesNext").kineticCardFootnote()
            if let library, let webPlayback {
                KineticCard {
                    WebPlaybackSettingsSection(library: library, store: webPlayback, runtime: runtime,
                                               allowsNetwork: settings.state.webNetworkAccessEnabled)
                }
            }
        case .steam:
            note("settings.steam.unavailable")
        case .performance:
            performanceSettings
        case .weather:
            if let model = weatherSettings {
                WeatherSettingsView(model: model, weather: model.weather, store: model.weather.store,
                                    responses: model.responses, onEditParticles: onEditParticles)
            } else { note("settings.feature.later") }
        case .music:
            if let audioResponse, let music { AudioResponseSettingsView(service: audioResponse, music: music) }
            else { note("settings.feature.later") }
        case .shortcuts:
            if let shortcuts { GlobalShortcutSettingsView(settings: settings, center: shortcuts) }
            else { note("settings.feature.later") }
        case .permissions:
            if let permissions {
                PermissionCenterView(center: permissions, engineAssets: engineAssets, onOpenSteamSettings: { section = .steam })
            } else { note("settings.feature.later") }
        case .about:
            KineticCard(spacing: 4) {
                Text("app.name").font(.title2.weight(.semibold))
                Text(Self.versionText).foregroundStyle(.secondary).monospacedDigit()
                note("settings.about.tagline").padding(.top, 4)
            }
            if let updates {
                KineticCard { UpdateSettingsSection(updates: updates, settings: settings) }
            }
        }
    }

    @ViewBuilder private var performanceSettings: some View {
        KineticCard {
            Text("settings.performance.safety").font(.headline)
            note("settings.performance.safety.detail")
        }
        VStack(alignment: .leading, spacing: 6) {
            Text("智能暂停条件在「播放」中逐项设置。").kineticCardFootnote()
            Text("settings.performance.perDisplay").kineticCardFootnote()
        }
        KineticCard {
            KineticRow("性能模式") {
                Picker("性能模式", selection: Binding(get: { settings.state.performanceMode }, set: { mode in
                    var value = settings.state
                    value.performanceMode = mode; value.adaptiveFrameRateEnabled = mode != .highQuality
                    settings.replace(with: value)
                })) {
                    ForEach(PerformanceMode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            note("自动模式随电源与温度调整；节能模式降低后台更新频率；高质量模式优先保留流畅度。智能暂停与系统保护在所有模式下仍然生效。视频使用原播放设置。")
            if let adaptiveFrameRate { AdaptiveFrameRateStatus(controller: adaptiveFrameRate) }
        }
        KineticCard {
            Text("settings.performance.exceptions").font(.headline)
            note("settings.performance.exceptions.detail")
            ForEach(settings.state.smartPauseExcludedApps, id: \.self) { id in
                HStack {
                    Text(Self.applicationName(id)).lineLimit(1).help(id)
                    Spacer()
                    Button("settings.performance.removeApp") {
                        settings.set(\.smartPauseExcludedApps, to: settings.state.smartPauseExcludedApps.filter { $0 != id })
                    }.kineticGlassButton()
                }
            }
            Button("settings.performance.addApp", action: addException).kineticGlassButton()
            if let exceptionError { Text(exceptionError).foregroundStyle(.red) }
        }
        if let monitor {
            KineticCard { PerformanceStatusView(monitor: monitor, runtime: runtime) }
        }
    }

    @ViewBuilder private var loginItemNote: some View {
        switch loginItems.status {
        case .requiresApproval:
            note("settings.login.requiresApproval")
            Button("settings.login.openSystemSettings") { loginItems.openSystemSettings() }.kineticGlassButton()
        case .enabled, .disabled: note("settings.login.detail")
        }
        if let error = loginItems.lastError {
            Text(String(format: NSLocalizedString("settings.login.error", comment: ""), error)).foregroundStyle(.red)
        }
    }

    private func note(_ key: LocalizedStringKey) -> some View {
        Text(key).kineticNote()
    }
    private func setting<Value: Equatable>(_ keyPath: WritableKeyPath<SettingsState, Value>) -> Binding<Value> {
        Binding(get: { settings.state[keyPath: keyPath] }, set: { settings.set(keyPath, to: $0) })
    }
    @ViewBuilder private var smartPauseSettings: some View {
        KineticCard {
            Toggle("智能暂停", isOn: setting(\.smartPauseEnabled)).font(.headline)
            Divider()
            Toggle("全屏暂停", isOn: setting(\.pauseWhenFullScreen))
                .disabled(!settings.state.smartPauseEnabled)
            Toggle("遮挡暂停", isOn: setting(\.pauseWhenWindowCovered))
                .disabled(!settings.state.smartPauseEnabled)
            Toggle("完全遮挡暂停", isOn: setting(\.pauseWhenOccluded))
                .disabled(!settings.state.smartPauseEnabled)
            Toggle("低电量暂停", isOn: setting(\.pauseWhenBatteryLow))
                .disabled(!settings.state.smartPauseEnabled)
        }
        KineticCard {
            Toggle("settings.pauseInLowPowerMode", isOn: setting(\.pauseInLowPowerMode))
            Toggle("settings.pauseOnBattery", isOn: setting(\.pauseOnBatteryPower))
            note("低电量模式与电池供电暂停保持独立生效。")
        }
    }

    private func addException() {
        exceptionError = nil
        let panel = NSOpenPanel()
        panel.title = NSLocalizedString("settings.performance.addApp", comment: "")
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false; panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        var ids = settings.state.smartPauseExcludedApps
        for url in panel.urls {
            guard let id = Bundle(url: url)?.bundleIdentifier, !id.isEmpty else {
                exceptionError = NSLocalizedString("settings.performance.invalidApp", comment: ""); continue
            }
            if !ids.contains(id) { ids.append(id) }
        }
        settings.set(\.smartPauseExcludedApps, to: ids)
    }
    private static func applicationName(_ id: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.deletingPathExtension().lastPathComponent ?? id
    }
    static var versionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
        return String(format: NSLocalizedString("settings.about.versionBuild", comment: ""), version, build)
    }
}

@MainActor
private struct PerformanceStatusView: View {
    @ObservedObject var monitor: SmartPauseMonitor
    @ObservedObject var runtime: WallpaperRuntimeManager
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("settings.performance.status").font(.headline)
            if monitor.globalReasons.isEmpty && monitor.displayReasons.values.allSatisfy(\.isEmpty) {
                Text("settings.performance.clear").foregroundStyle(.secondary)
            } else {
                if !monitor.globalReasons.isEmpty { Text(Self.describe(monitor.globalReasons)) }
                ForEach(runtime.summary.displays) { display in
                    let reasons = monitor.displayReasons[display.id, default: []].subtracting(monitor.globalReasons)
                    if !reasons.isEmpty {
                        Text(display.displayName + String(localized: "：") + Self.describe(reasons))
                    }
                }
            }
            Text("settings.performance.manualPriority").foregroundStyle(.secondary)
        }
    }
    private static func describe(_ reasons: Set<SmartPauseReason>) -> String {
        SmartPauseReason.allCases.filter { reasons.contains($0) }
            .map { NSLocalizedString("settings.performance.reason.\($0.rawValue)", comment: "") }.joined(separator: String(localized: "、"))
    }
}

/// Module 51: whether frame rates are lowered right now, and why.
private struct AdaptiveFrameRateStatus: View {
    @ObservedObject var controller: AdaptiveFrameRateController
    var body: some View {
        Text(controller.reason.map { String(localized: "现在已降帧：") + $0.title } ?? String(localized: "现在以正常帧率播放。"))
            .font(.caption).foregroundStyle(.secondary)
    }
}

/// Module 53: a failed sync or restore is shown under the switch.
/// 从系统墙纸设置切换（Wu，2026-12-09）：开关、两步说明和直达按钮。
private struct SystemPictureSwitchSection: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var switcher: SystemPictureSwitcher
    @ObservedObject var covers: SystemWallpaperCovers

    var body: some View {
        Toggle("在系统墙纸设置中切换动态壁纸", isOn: Binding(get: { settings.state.systemPictureSwitchEnabled },
                                                     set: { settings.set(\.systemPictureSwitchEnabled, to: $0) }))
        Text("Kinetic 把资料库里每张壁纸的封面放进「图片 › Kinetic」文件夹。在 系统设置 › 墙纸 点「添加文件夹…」选一次这个文件夹，封面就和你的照片排在一起；之后点哪张封面，那台显示器就播放对应的动态壁纸，Kinetic 没打开也会自动在后台启动。选回普通照片、停止播放或退出 Kinetic 时换回静态壁纸。")
            .kineticNote()
        if settings.state.systemPictureSwitchEnabled {
            HStack(spacing: 10) {
                Button("打开墙纸设置…") { switcher.openWallpaperSettings() }.kineticGlassButton().fixedSize()
                Button("在 Finder 中显示封面文件夹") { switcher.revealCoversFolder() }.kineticGlassButton().fixedSize()
            }
            if switcher.agentStatus == .requiresApproval {
                Text("Kinetic 的后台项目在 系统设置 › 通用 › 登录项 里被关掉了：Kinetic 没打开时点封面不会启动它。").kineticNote()
                Button("打开登录项设置…") { switcher.openLoginItemSettings() }.kineticGlassButton().fixedSize()
            }
            if let error = switcher.agentError ?? covers.lastError {
                Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            }
        }
    }
}

private struct SystemWallpaperStatus: View {
    @ObservedObject var provider: SystemWallpaperProvider
    var body: some View {
        if let error = provider.lastError { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
    }
}

/// Watches only the application's own Settings window.
private struct OnboardingSettingsWindowBridge: NSViewRepresentable {
    let coordinator: OnboardingCoordinator
    func makeNSView(context: Context) -> Probe { Probe(coordinator: coordinator) }
    func updateNSView(_ view: Probe, context: Context) { view.coordinator = coordinator }
    final class Probe: NSView {
        weak var coordinator: OnboardingCoordinator?
        private var observers: [NSObjectProtocol] = []
        init(coordinator: OnboardingCoordinator) { self.coordinator = coordinator; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach { NotificationCenter.default.removeObserver($0) }; observers = []
            guard let window else { return }
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.coordinator?.settingsOpened() }
            })
            for name in [NSWindow.willCloseNotification, NSWindow.didMiniaturizeNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.coordinator?.settingsClosed() }
                })
            }
            if window.isKeyWindow { coordinator?.settingsOpened() }
        }
        deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }
    }
}
