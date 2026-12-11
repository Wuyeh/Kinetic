import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// Module 24：菜单栏按全部显示器汇总，只读取 Runtime 的快照。
struct MenuBarPlaybackPresentation: Equatable {
    enum PrimaryAction: Equatable { case pause, resume, reenable }
    let summary: RuntimeSummary
    private let controls: FloatingToolbarState

    init(summary: RuntimeSummary, isInLibrary: (Wallpaper.ID) -> Bool) {
        self.summary = summary
        controls = FloatingToolbarState(summary: summary, isInLibrary: isInLibrary)
    }

    /// 单显示器兼容入口，也供既有 v0.1 状态测试使用。
    init(state: WallpaperRuntimeState, canReenable: Bool) {
        self.init(summary: .init(displays: [.init(displayID: .main, displayName: "", runtime: state)]),
                  isInLibrary: { _ in canReenable })
    }

    var iconUsesAccent: Bool { summary.hasEnabledDisplay }
    var primaryAction: PrimaryAction? {
        switch controls.playbackAction {
        case .pauseAll: return .pause
        case .resumeAll: return .resume
        case .reenableAll: return .reenable
        case .none: return nil
        }
    }
    var canStop: Bool { controls.canStop }
    var hasWallpaperContext: Bool { canStop || primaryAction != nil }
    var statusKey: String { "runtime.state.\(summary.playbackState.rawValue)" }
    var summaryText: String {
        let groups = RuntimeSummary.aggregatePriority.compactMap { state -> String? in
            let count = summary.displays.filter { $0.runtime.playbackState == state }.count
            guard count > 0 else { return nil }
            return AppLanguage.counted("menu.displays.\(state.rawValue)", count)
        }
        return groups.isEmpty ? NSLocalizedString("runtime.state.noWallpaper", comment: "") : groups.joined(separator: " · ")
    }

    @MainActor
    static func perform(_ action: PrimaryAction, on runtime: WallpaperRuntimeManager,
                        isInLibrary: (Wallpaper.ID) -> Bool) {
        switch action {
        case .pause: runtime.pause(.allDisplays)
        case .resume: runtime.resume(.allDisplays)
        case .reenable: runtime.reenable(.allDisplays, isInLibrary: isInLibrary)
        }
    }
}

/// 菜单栏请求可在主窗口重新创建后消费，不依赖某个已关闭的窗口实例。
@MainActor
final class MainWindowNavigation: ObservableObject {
    // Deliver after storing the request: a live window consumes synchronously.
    // @Published's willSet delivery would restore an already-consumed request.
    let requests = CurrentValueSubject<ShellSection?, Never>(nil)
    let displayRequests = CurrentValueSubject<DisplayID?, Never>(nil)
    var requestedSection: ShellSection? { requests.value }
    var requestedDisplay: DisplayID? { displayRequests.value }
    func request(_ section: ShellSection) { displayRequests.send(nil); requests.send(section) }
    func request(display: DisplayID) { requests.send(nil); displayRequests.send(display) }
    func consume() { requests.send(nil) }
    func consumeDisplay() { displayRequests.send(nil) }
}

@MainActor
struct KineticMenuBarStatusView: View {
    @ObservedObject var appDelegate: AppDelegate

    var body: some View {
        if let runtime = appDelegate.runtimeManager {
            RuntimeMenuBarStatusView(runtime: runtime)
        } else {
            KineticMenuBarStatusViewSymbol(usesAccent: false)
        }
    }
}

@MainActor
private struct RuntimeMenuBarStatusView: View {
    @ObservedObject var runtime: WallpaperRuntimeManager

    var body: some View {
        KineticMenuBarStatusViewSymbol(
            usesAccent: runtime.summary.hasEnabledDisplay
        )
    }
}

private struct KineticMenuBarStatusViewSymbol: View {
    let usesAccent: Bool

    var body: some View {
        // Module 22：正式的动态轨迹 K（渲染成图片：菜单栏只显示图片与文字）。
        // 黑白模板图由系统按菜单栏外观着色；播放 / 智能暂停时为品牌主色。
        Image(nsImage: KineticLogo.menuBarImage(accent: usesAccent))
            .renderingMode(usesAccent ? .original : .template)
            .accessibilityLabel("Kinetic")
    }
}

@MainActor
struct KineticMenuBarControllerView: View {
    @ObservedObject var appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let runtime = appDelegate.runtimeManager, let library = appDelegate.library {
            RuntimeMenuBarControllerView(
                runtime: runtime,
                library: library,
                importer: appDelegate.importService,
                navigation: appDelegate.mainWindowNavigation,
                steamApply: appDelegate.steamDisplayApply,
                playlist: appDelegate.playlistPlayer,
                schemes: appDelegate.schemeCoordinator,
                performance: appDelegate.performanceStrip, adaptiveFrameRate: appDelegate.adaptiveFrameRate,
                willShowMainWindow: { [appDelegate] in appDelegate.willShowMainWindow() }
            )
        } else {
            Text("shell.error.unavailable")
            Divider()
            Button("menu.openKinetic") {
                appDelegate.willShowMainWindow()
                NSApp.unhide(nil)
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
            if #available(macOS 14.0, *) {
                SettingsLink { Text("menu.settings") }
            } else {
                Button("menu.settings") {
                    NSApp.activate(ignoringOtherApps: true)
                    NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                }
            }
            Button("menu.quit") { NSApp.terminate(nil) }
        }
    }
}

@MainActor
struct RuntimeMenuBarControllerView: View {
    @ObservedObject var runtime: WallpaperRuntimeManager
    @ObservedObject var library: WallpaperLibrary
    let importer: LocalImportService?
    let navigation: MainWindowNavigation
    let steamApply: SteamDisplayApplyCoordinator?
    /// Module 46：有显示器在轮播壁纸列表时显示「上一张 / 下一张」。
    var playlist: WallpaperPlaylistPlayer? = nil
    /// Module 48：菜单栏「方案」。
    var schemes: WallpaperSchemeCoordinator? = nil
    /// Module 52：菜单顶部的性能条。
    var performance: PerformanceStripModel? = nil
    var adaptiveFrameRate: AdaptiveFrameRateController? = nil
    /// Module 19：用户主动打开主窗口，登录启动的隐藏不再生效。
    let willShowMainWindow: @MainActor () -> Void
    @Environment(\.openWindow) private var openWindow
    @State private var importMessage: String?
    @State private var isImporting = false

    private var presentation: MenuBarPlaybackPresentation {
        MenuBarPlaybackPresentation(summary: runtime.summary, isInLibrary: { library.wallpaper(id: $0) != nil })
    }

    private var wallpaperName: String? {
        guard runtime.summary.displays.count == 1, let display = runtime.summary.displays.first else { return nil }
        let wallpaper: Wallpaper?
        if display.runtime.playbackState == .stopped {
            wallpaper = display.runtime.lastActiveWallpaperID.flatMap { library.wallpaper(id: $0) }
        } else {
            wallpaper = runtime.activeWallpaper(on: display.id) ?? runtime.preparingWallpaper
        }
        guard let name = wallpaper?.name else { return nil }
        return name.count > 42 ? String(name.prefix(41)) + "…" : name
    }

    var body: some View {
        Text("app.name")
        Divider()
        if runtime.summary.displays.count > 1 {
            Text(presentation.summaryText)
        } else if let wallpaperName {
            Text(runtime.summary.playbackState == .stopped ? "menu.lastWallpaper" : "menu.currentWallpaper")
            Text(wallpaperName)
            Text(NSLocalizedString(presentation.statusKey, comment: "Menu bar playback status"))
            if runtime.summary.playbackState == .smartPaused {
                Text("menu.smartPauseHint")
            }
        } else {
            Text("runtime.state.noWallpaper")
        }
        if let performance {
            Divider()
            MenuBarPerformanceStrip(model: performance, adaptive: adaptiveFrameRate)
        }

        MenuBarGlobalControls(runtime: runtime, isInLibrary: { library.wallpaper(id: $0) != nil })
        if let playlist { MenuBarPlaylistControls(player: playlist, runtime: runtime) }

        Menu("调整壁纸") {
            ForEach(Array(runtime.summary.displays.enumerated()), id: \.element.id) { index, display in
                Button {
                    navigation.request(display: display.id)
                    showMainWindow()
                } label: {
                    Label(DisplayControlPresentation.name(display, index: index),
                          systemImage: DisplayControlPresentation.symbol(for: display.id))
                }
            }
        }
        .disabled(runtime.summary.displays.isEmpty)
        if let schemes { MenuBarSchemeMenu(coordinator: schemes, store: schemes.store) }

        if let failure = runtime.lastFailure {
            Divider()
            Text(failure.message)
            if runtime.hasDisplay(failure.displayID),
               let wallpaper = library.wallpaper(id: failure.wallpaperID),
               WallpaperCardVisualState.isPlayable(wallpaper) {
                Button("recovery.retry") {
                    WallpaperPreviewCoordinator.shared.stopAll()
                    // 重试回到出错的那台显示器。
                    steamApply?.cancelApplication(on: failure.displayID)
                    runtime.apply(wallpaper, to: failure.displayID)
                }
            }
            Button("recovery.dismiss") { runtime.dismissFailure() }
        }

        Divider()
        Menu("menu.addWallpaper") {
            ForEach(FloatingToolbarAddItem.allCases, id: \.titleKey) { item in
                Button(LocalizedStringKey(item.titleKey)) { add(item) }
                    .disabled(item != .openSteamWorkshop && (importer == nil || isImporting))
            }
        }
        if let importMessage {
            Text(importMessage)
        }
        Button("menu.openKinetic") { showMainWindow() }

        Divider()
        if #available(macOS 14.0, *) {
            SettingsLink { Text("menu.settings") }
        } else {
            Button("menu.settings") {
                NSApp.activate(ignoringOtherApps: true)
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
        }
        Button("menu.quit") { NSApp.terminate(nil) }
    }

    private func add(_ item: FloatingToolbarAddItem) {
        switch item {
        case .importVideo: Task { await importItems(webFolders: false) }
        case .importWebFolder: Task { await importItems(webFolders: true) }
        case .openSteamWorkshop:
            navigation.request(.steam)
            showMainWindow()
        }
    }

    private func showMainWindow() {
        willShowMainWindow()
        NSApp.unhide(nil)
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    private func importItems(webFolders: Bool) async {
        guard let importer, !isImporting else { return }
        let panel = LocalImportPanel.makePanel()
        if webFolders {
            panel.title = NSLocalizedString("shell.import.web", comment: "")
            panel.message = NSLocalizedString("shell.import.webMessage", comment: "")
        }
        panel.prompt = NSLocalizedString("import.panel.prompt", comment: "")
        panel.allowedContentTypes = webFolders ? [.folder] : VideoFormats.contentTypes + [.folder]
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = !webFolders
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK else { return }
        isImporting = true
        defer { isImporting = false }
        let outcomes = await importer.importItems(at: panel.urls)
        if let message = LocalImportSummary(outcomes: outcomes).message { importMessage = message }
    }
}

/// 同一组生产菜单动作也用于隔离的真实窗口验收。
@MainActor
struct MenuBarGlobalControls: View {
    @ObservedObject var runtime: WallpaperRuntimeManager
    let isInLibrary: (Wallpaper.ID) -> Bool

    var body: some View {
        let presentation = MenuBarPlaybackPresentation(summary: runtime.summary, isInLibrary: isInLibrary)
        if presentation.hasWallpaperContext {
            Divider()
            if let action = presentation.primaryAction {
                Button(action.titleKey) { MenuBarPlaybackPresentation.perform(action, on: runtime, isInLibrary: isInLibrary) }
            }
            if presentation.canStop {
                Button("menu.stopAll") { runtime.stop(.allDisplays) }
            }
        }
        Button(audioTitle) { runtime.setAudioEnabled(!runtime.isAudioEnabled) }
    }

    private var audioTitle: String {
        let state = NSLocalizedString(runtime.isAudioEnabled ? "menu.audio.on" : "menu.audio.off", comment: "")
        return String(format: NSLocalizedString("menu.audio.format", comment: ""), state)
    }
}

/// Module 52：Kinetic 自己的 CPU / 内存；自适应帧率降帧时写明原因。
@MainActor
struct MenuBarPerformanceStrip: View {
    @ObservedObject var model: PerformanceStripModel
    let adaptive: AdaptiveFrameRateController?

    var body: some View {
        Text(model.usage?.summary ?? String(localized: "Kinetic 占用：无法读取"))
        if let adaptive { AdaptiveFrameRateLine(controller: adaptive) }
    }
}

private struct AdaptiveFrameRateLine: View {
    @ObservedObject var controller: AdaptiveFrameRateController
    var body: some View {
        if let reason = controller.reason { Text(String(localized: "已降帧：") + reason.title) }
    }
}

/// Module 46 / 规格 36：Playlist Prev / Next，只在有显示器轮播时出现，作用于所有正在轮播的显示器。
@MainActor
struct MenuBarPlaylistControls: View {
    @ObservedObject var player: WallpaperPlaylistPlayer
    @ObservedObject var runtime: WallpaperRuntimeManager

    var body: some View {
        if player.hasActivePlaylist {
            Button("menu.playlist.previous") { player.stepAll(.previous) }
            Button("menu.playlist.next") { player.stepAll(.next) }
        }
    }
}

private extension MenuBarPlaybackPresentation.PrimaryAction {
    var titleKey: LocalizedStringKey {
        switch self {
        case .pause: return "menu.pauseAll"
        case .resume: return "menu.resumeAll"
        case .reenable: return "menu.reenableAll"
        }
    }
}

/// 用户决定（2026-12-10）：菜单栏图标是主入口，不另外设计面板。点图标弹出当前显示器（点的是哪块屏幕的菜单栏）
/// 的显示器控制页，和 Floating Bar 中间弹出的是同一页；底部一行「打开 Kinetic / 设置 / 退出」。
/// 右键或 Control-点按图标仍是原来的文字菜单。显示器控制页打不开时（服务还没准备好、找不到这块显示器、
/// 新手引导进行中），点图标也是文字菜单，图标永远有反应。
///
/// 菜单栏图标仍由 SwiftUI 的 MenuBarExtra 提供（图标、着色和菜单内容不变）。它只能在点按时弹出菜单，
/// 所以这里在图标所在的状态栏窗口上拦截按下：左键改成弹出控制页，右键 / Control-点按改成普通左键交给菜单。
enum MenuBarIconClick {
    enum Route: Equatable { case page, menu }

    /// 状态栏图标上的一次按下应该打开什么；不是按下事件时为 nil（原样放过）。
    static func route(_ type: NSEvent.EventType, modifiers: NSEvent.ModifierFlags, canShowPage: Bool) -> Route? {
        switch type {
        case .leftMouseDown: return canShowPage && !modifiers.contains(.control) ? .page : .menu
        case .rightMouseDown, .otherMouseDown: return .menu
        default: return nil
        }
    }

    /// 能不能弹出这块显示器的控制页：与 Floating Bar 弹出页同样的条件，另外这块显示器要在 Runtime 里。
    static func canShowPage(display: DisplayID?, hasDisplay: Bool, hasEditor: Bool, isOnboarding: Bool) -> Bool {
        hasDisplay && FloatingBarDisplayPopover.canOpen(controlledDisplayID: display, mainWindowDisplayID: nil,
                                                        hasEditor: hasEditor, isOnboarding: isOnboarding)
    }

    /// 被点的菜单栏所在的显示器；找不到时是系统主显示器。
    @MainActor
    static func display(of screen: NSScreen?) -> DisplayID? { display(of: screen, in: DisplayRegistry.systemDisplays()) }

    static func display(of screen: NSScreen?, in displays: [DisplayDescriptor]) -> DisplayID? {
        let number = (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        return displays.first { $0.desktop.id == number }?.id ?? displays.first?.id
    }
}

/// 拦截菜单栏图标的按下，并管理弹出的显示器控制页。弹出页关闭时丢掉页面，实时预览随之停止。
@MainActor
final class MenuBarDisplayPopoverController: NSObject, NSPopoverDelegate {
    private weak var appDelegate: AppDelegate?
    private var monitor: Any?
    private let popover = NSPopover()
    /// 弹出页因为点了图标（弹出页外面）刚刚关上：这次按下是要关它，不是再打开。
    private var closedAt = Date.distantPast
    /// 左键按下已经拿来弹出控制页，对应的松开也不交给菜单。
    private var swallowsLeftMouseUp = false

    static let footerHeight: CGFloat = 44

    init(appDelegate: AppDelegate) {
        self.appDelegate = appDelegate
        super.init()
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
    }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return event }
                return self.handle(event)
            }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        popover.performClose(nil)
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let window = event.window, window.className.contains("NSStatusBarWindow"),
              let button = window.contentView else { return event }
        if event.type == .leftMouseUp {
            defer { swallowsLeftMouseUp = false }
            return swallowsLeftMouseUp ? nil : event
        }
        let display = MenuBarIconClick.display(of: window.screen)
        guard let route = MenuBarIconClick.route(event.type, modifiers: event.modifierFlags,
                                                 canShowPage: canShowPage(display)) else { return event }
        switch route {
        case .page:
            swallowsLeftMouseUp = true
            if popover.isShown || Date().timeIntervalSince(closedAt) < 0.3 {
                popover.performClose(nil)
            } else if let display {
                show(display, from: button)
            }
            return nil
        case .menu:
            if popover.isShown { popover.performClose(nil) }
            // MenuBarExtra 在左键按下时弹出菜单：右键与 Control-点按换成一次普通左键按下。
            guard event.type != .leftMouseDown || event.modifierFlags.contains(.control) else { return event }
            return NSEvent.mouseEvent(with: .leftMouseDown, location: event.locationInWindow,
                                      modifierFlags: event.modifierFlags.subtracting(.control), timestamp: event.timestamp,
                                      windowNumber: event.windowNumber, context: nil, eventNumber: event.eventNumber,
                                      clickCount: 1, pressure: 1) ?? event
        }
    }

    private func canShowPage(_ display: DisplayID?) -> Bool {
        guard let appDelegate, let runtime = appDelegate.runtimeManager, appDelegate.library != nil else { return false }
        return MenuBarIconClick.canShowPage(display: display, hasDisplay: display.map(runtime.hasDisplay) ?? false,
                                            hasEditor: appDelegate.displayWallpaperEditor != nil,
                                            isOnboarding: appDelegate.onboardingCoordinator?.isPresented == true)
    }

    private func show(_ display: DisplayID, from button: NSView) {
        guard let appDelegate, let runtime = appDelegate.runtimeManager, let library = appDelegate.library,
              let editor = appDelegate.displayWallpaperEditor else { return }
        let page = MenuBarDisplayPage(
            displayID: display, editor: editor, library: library, runtime: runtime, settings: appDelegate.settingsStore,
            overlayMenu: appDelegate.displayOverlayMenu, overlays: appDelegate.displayOverlayEditors,
            playlist: appDelegate.playlistPlayer, lists: appDelegate.localOrganization,
            scheduler: appDelegate.scheduler, setup: appDelegate.setupStore,
            openKinetic: { [weak self, weak appDelegate] in self?.popover.performClose(nil); appDelegate?.showMainWindow() },
            openSettings: { [weak self, weak appDelegate] in self?.popover.performClose(nil); appDelegate?.openSettingsWindow() },
            quit: { NSApp.terminate(nil) }
        )
        let size = FloatingBarDisplayPopover.size
        popover.contentViewController = NSHostingController(rootView: page)
        popover.contentSize = CGSize(width: size.width, height: size.height + Self.footerHeight)
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }

    func popoverDidClose(_ notification: Notification) {
        closedAt = Date()
        // 丢掉页面：实时预览只在弹出页打开时运行。
        popover.contentViewController = nil
    }
}

/// 菜单栏弹出页：Floating Bar 弹出的那一页显示器控制页，加一行安静的按钮。
struct MenuBarDisplayPage: View {
    let displayID: DisplayID
    let editor: DisplayWallpaperEditor
    let library: WallpaperLibrary
    let runtime: WallpaperRuntimeManager
    let settings: SettingsStore
    var overlayMenu: DisplayOverlayMenu? = nil
    var overlays: DisplayOverlayEditors? = nil
    var playlist: WallpaperPlaylistPlayer? = nil
    var lists: LocalOrganizationStore? = nil
    var scheduler: WallpaperScheduler? = nil
    var setup: SetupStore? = nil
    let openKinetic: () -> Void
    let openSettings: () -> Void
    let quit: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            DisplayControlPage(displayID: displayID, editor: editor, library: library, runtime: runtime, settings: settings,
                               overlayMenu: overlayMenu, overlays: overlays, playlist: playlist, lists: lists,
                               scheduler: scheduler, setup: setup)
                .id(displayID)
                .padding(FloatingBarDisplayPopover.padding)
                .frame(width: FloatingBarDisplayPopover.size.width, height: FloatingBarDisplayPopover.size.height)
            Divider()
            HStack(spacing: 4) {
                footerButton("menu.openKinetic", action: openKinetic)
                footerButton("menu.settings", action: openSettings)
                Spacer(minLength: 0)
                footerButton("menu.quit", action: quit)
            }
            .padding(.horizontal, FloatingBarDisplayPopover.padding - 6)
            .frame(height: MenuBarDisplayPopoverController.footerHeight - 1)
        }
        .frame(width: FloatingBarDisplayPopover.size.width)
        .environment(\.locale, AppLanguage.locale)
    }

    private func footerButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
    }
}
