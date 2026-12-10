import AppKit
import Combine
import Foundation

/// Guides the existing application. It never creates a display session or renderer.
@MainActor
final class OnboardingCoordinator: NSObject, ObservableObject, NSMenuDelegate {
    @Published private(set) var isPresented: Bool
    @Published private(set) var step: InteractiveOnboardingStep
    @Published private(set) var isManualReplay = false
    @Published private(set) var resumedFromPreviousSession: Bool
    @Published private(set) var demoWallpaperID: Wallpaper.ID?
    @Published private(set) var isWorking = false
    @Published private(set) var error: String?
    @Published private(set) var showsSteamBinding = false
    @Published private(set) var hasOpenedContextMenu = false
    @Published private(set) var menuSpotlightFrame: CGRect?
    @Published private(set) var visitedAdvancedFeature: InteractiveOnboardingStep?
    @Published private(set) var isChoosingDisplay = false
    @Published private(set) var isShowingListModal = false
    @Published private(set) var displayID: DisplayID?
    /// The open popover or context menu, in the guide layer's coordinates; the guide stays out of it.
    @Published private(set) var transientObstacle: CGRect?
    private var latestTargetFrames: [OnboardingTarget: CGRect] = [:]
    func recordTargetFrames(_ value: [OnboardingTarget: CGRect], viewportSize: CGSize? = nil) {
        latestTargetFrames = value
        #if DEBUG
        recordedTargetFrames = value
        if let viewportSize { recordedViewportSize = viewportSize }
        #endif
    }
    #if DEBUG
    private(set) var recordedTargetFrames: [OnboardingTarget: CGRect] = [:]
    private(set) var recordedViewportSize: CGSize = .zero
    #endif
    let assets: AssetPreparationService
    let permissions: PermissionCenter?
    let steam: SteamAcquisitionService?
    let workshop: SteamStoreService?
    let aerialCatalog: AppleAerialCatalog
    let library: WallpaperLibrary
    let runtime: WallpaperRuntimeManager
    private let importer: LocalImportService
    private let progressStore: InteractiveOnboardingStore
    private let navigation: MainWindowNavigation
    private let demos: [OnboardingDemo]
    private let returnToMain: (() -> Void)?
    private let aerialModel: AppleAerialBrowserModel
    private var work: Task<Void, Never>?
    private var aerialImport: Task<Wallpaper?, Never>?
    private var fallbackImport: Task<Wallpaper?, Never>?
    private var defaultContentTask: Task<Void, Never>?
    private var generation = UUID()
    private var subscriptions = Set<AnyCancellable>()
    private weak var activeMenu: NSMenu?
    private var pendingApply: (wallpaper: Wallpaper.ID, display: DisplayID)?
    private var ownsSignIn = false
    private var ownsAssetDownload = false
    private var wasSigningIn = false
    private var wasDownloading = false
    private var pendingPermissionStep: InteractiveOnboardingStep?
    private var didOpenListCreation = false
    private var didOpenToolbarDisplay = false
    private var pressedStep: InteractiveOnboardingStep?
    private let mainWindow: (() -> NSWindow?)?

    init(store: InteractiveOnboardingStore, library: WallpaperLibrary, importer: LocalImportService,
         runtime: WallpaperRuntimeManager, navigation: MainWindowNavigation,
         permissions: PermissionCenter? = nil, steam: SteamAcquisitionService? = nil,
         workshop: SteamStoreService? = nil, engineAssets: EngineAssetsStore? = nil,
         catalog: AppleAerialCatalog? = nil, demos: [OnboardingDemo] = OnboardingDemoCatalog.bundled(),
         returnToMain: (() -> Void)? = nil, mainWindow: (() -> NSWindow?)? = nil) {
        self.mainWindow = mainWindow
        progressStore = store; self.library = library; self.importer = importer; self.runtime = runtime
        self.navigation = navigation; self.permissions = permissions; self.steam = steam; self.workshop = workshop
        self.demos = demos; self.returnToMain = returnToMain; assets = AssetPreparationService(engineAssets: engineAssets)
        let catalog = catalog ?? AppleAerialCatalog(storage: library.storage)
        aerialCatalog = catalog
        aerialModel = AppleAerialBrowserModel(catalog: catalog, library: library, importer: importer, runtime: runtime)
        isPresented = !store.isCompleted
        resumedFromPreviousSession = store.resumedStep != nil
        step = store.resumedStep?.resumedTourStep ?? .demoCard
        demoWallpaperID = store.demoID
        super.init()
        if step == .applyDemo, demoWallpaper == nil { step = .demoCard }
        if isPresented { progressStore.save(step: step, demoID: demoWallpaperID) }
        runtime.$summary.dropFirst().sink { [weak self] summary in self?.observed(summary) }.store(in: &subscriptions)
        runtime.$lastFailure.compactMap { $0 }.sink { [weak self] failure in
            guard let self, let pending = self.pendingApply, self.isPresented,
                  failure.wallpaperID == pending.wallpaper, failure.displayID == pending.display else { return }
            self.error = failure.message; self.pendingApply = nil
        }.store(in: &subscriptions)
        if let permissions {
            permissions.$location.dropFirst().sink { [weak self] in self?.permissionCompleted($0, for: .weatherPermission) }.store(in: &subscriptions)
            permissions.$screenCapture.dropFirst().sink { [weak self] in self?.permissionCompleted($0, for: .audioPermission) }.store(in: &subscriptions)
            permissions.$automation.dropFirst().sink { [weak self] states in
                if let state = states[.appleMusic] { self?.permissionCompleted(state, for: .musicPermission) }
                if let state = states[.spotify] { self?.permissionCompleted(state, for: .spotifyPermission) }
            }.store(in: &subscriptions)
        }
        if let steam {
            wasSigningIn = Self.signInBusy(steam.signInState)
            steam.$signInState.dropFirst().sink { [weak self] state in
                guard let self else { return }
                let busy = Self.signInBusy(state)
                if busy && !self.wasSigningIn && self.isPresented && self.showsSteamBinding { self.ownsSignIn = true }
                if !busy { self.ownsSignIn = false }
                self.wasSigningIn = busy; self.objectWillChange.send()
                // Without an API key the step stays and the guide shows the key part (showsSteamAPIKey).
                if state == .signedIn, self.isPresented, self.step == .steam, self.showsSteamBinding, self.workshop?.hasAPIKey != false {
                    self.advanceFromSteamBinding()
                }
            }.store(in: &subscriptions)
        }
        if let workshop {
            workshop.$hasAPIKey.dropFirst().removeDuplicates().sink { [weak self] hasKey in
                guard let self, hasKey, self.showsSteamAPIKeyAfterSignIn else { return }
                self.advanceFromSteamBinding()
            }.store(in: &subscriptions)
        }
        if let engineAssets {
            wasDownloading = engineAssets.downloadPhase.isBusy
            engineAssets.$downloadPhase.dropFirst().sink { [weak self] phase in
                guard let self else { return }
                if phase.isBusy && !self.wasDownloading && self.isPresented && self.step == .assets { self.ownsAssetDownload = true }
                if !phase.isBusy { self.ownsAssetDownload = false }
                self.wasDownloading = phase.isBusy
            }.store(in: &subscriptions)
            engineAssets.$status.removeDuplicates().dropFirst().sink { [weak self] status in
                guard let self, self.isPresented, self.step == .assets, case .ready = status else { return }
                Task {
                    guard self.isPresented && self.step == .assets else { return }
                    await self.assets.inspect()
                    if self.isPresented && self.step == .assets && self.assets.allReady { self.next() }
                }
            }.store(in: &subscriptions)
        }
    }

    var steps: [InteractiveOnboardingStep] { InteractiveOnboardingStep.tour }
    var progressLabel: String { "\((steps.firstIndex(of: step) ?? 0) + 1) / \(steps.count)" }
    var surface: OnboardingSurface { step.isSettingsGuide ? .settings : .main }
    var demoWallpaper: Wallpaper? { demoWallpaperID.flatMap { library.wallpaper(id: $0) } }
    var spotlightTarget: OnboardingTarget? { (isChoosingDisplay || isShowingListModal) ? .transient : step.target }
    var isCentral: Bool { spotlightTarget == nil }
    var isMenuTracking: Bool { activeMenu != nil }
    var permissionState: PermissionState? {
        switch step {
        case .weatherPermission: return permissions?.location
        case .musicPermission: return permissions?.automation[.appleMusic]
        case .spotifyPermission: return permissions?.automation[.spotify]
        case .audioPermission: return permissions?.screenCapture
        default: return nil
        }
    }
    var title: String {
        if isChoosingDisplay { return String(localized: "选择应用显示器") }
        if isShowingListModal { return String(localized: "新建壁纸列表") }
        return step.title
    }
    var detail: String {
        if isChoosingDisplay { return String(localized: "请选择一块显示器。只有你选中的显示器会更换壁纸。") }
        if isShowingListModal { return String(localized: "使用现有窗口创建列表，或者按 Escape 取消。") }
        if step == .demoCard, demoWallpaper?.acquisitionOrigin == .appleAerial {
            return String(localized: "这是 Apple 自带的动态壁纸，已加入本地资料库。点击选中它，我们用它完成第一次应用。")
        }
        if step == .contextMenu && hasOpenedContextMenu { return String(localized: "这是真实的管理菜单。无需执行危险操作；关闭菜单后自动继续。") }
        if step == .multiSelection && library.wallpapers.count < 2 { return String(localized: "Command + 点按或从空白处拖动可以多选。当前本地不足两张壁纸，先了解这个操作；以后有更多壁纸时即可使用。") }
        return step.detail
    }
    var canContinue: Bool {
        if isChoosingDisplay || isShowingListModal { return false }
        if step.isPermission { return permissionState == .granted && pendingPermissionStep == nil }
        if step == .steam { return steam?.isSignedIn == true && !showsSteamBinding }
        // 演示壁纸准备失败时可以直接继续认识 Floating Bar。
        if step == .demoCard && demoWallpaper == nil { return !isWorking && error != nil }
        if step == .multiSelection && library.wallpapers.count < 2 { return true }
        return step.canContinue
    }

    /// A popover, menu, modal or apply in progress owns the next click; a blank click then does nothing.
    var acceptsBlankClick: Bool {
        isPresented && !isChoosingDisplay && !isShowingListModal && !isMenuTracking && !hasOpenedContextMenu
            && !didOpenToolbarDisplay && visitedAdvancedFeature != step && pendingApply == nil && transientObstacle == nil
    }

    /// 用户要求（2026-12-10）：点空白处 = 继续。教用户按键的步骤返回要替用户按下的位置，由事件门在高亮处按下；
    /// 之后照常由那个控件自己让引导前进。按过一次仍停在原地（没有可按的控件），第二次空白点按直接前进。
    func blankClicked(hole: CGRect) -> OnboardingPress? {
        guard acceptsBlankClick else { return nil }
        switch step.blankClick {
        case .ignored: return nil
        case .primary:
            switch step {
            case .aerial: if !isWorking { prepareFallback() }
            case .completed: finish()
            default: next()
            }
            return nil
        case .press(let kind):
            guard !hole.isEmpty, pressedStep != step else { advanceWithoutPress(); return nil }
            pressedStep = step
            return OnboardingPress(kind: kind, point: pressPoint(in: hole))
        }
    }
    private func pressPoint(in hole: CGRect) -> CGPoint {
        let row = min(hole.height, MainWindowDesignTokens.Sidebar.rowHeight)
        switch step.target {
        // 第一块显示器在最上面；「+ 新建列表」在标题下面。
        case .displays: return CGPoint(x: hole.midX, y: hole.minY + row / 2)
        case .lists: return CGPoint(x: hole.midX, y: hole.maxY - row / 2)
        default: return CGPoint(x: hole.midX, y: hole.midY)
        }
    }
    private func advanceWithoutPress() {
        switch step {
        case .advancedDisplay: go(to: .advancedSettings)
        case .advancedSettings: go(to: .completed)
        case .demoCard where demoWallpaper == nil: if !isWorking { continueWithoutDemo() }
        default: deferStep()
        }
    }
    /// A popover opened over the guide (nil when it closes).
    func transientChanged(_ frame: CGRect?) {
        guard isPresented else { transientObstacle = nil; return }
        transientObstacle = frame
    }

    /// 用户要求（2026-12-10）：引导里打开设置时，设置窗口放在主窗口正中间。
    func placeSettingsWindow(_ window: NSWindow) {
        guard isPresented, step == .advancedSettings, let main = mainWindow?(), main !== window else { return }
        var frame = window.frame
        frame.origin = CGPoint(x: (main.frame.midX - frame.width / 2).rounded(), y: (main.frame.midY - frame.height / 2).rounded())
        if let visible = main.screen?.visibleFrame {
            frame.origin.x = max(visible.minX, min(frame.minX, visible.maxX - frame.width))
            frame.origin.y = max(visible.minY, min(frame.minY, visible.maxY - frame.height))
        }
        window.setFrame(frame, display: true)
    }

    /// Parent containers remain enabled when their highlighted descendant is enabled.
    /// The event gate restricts their spatial area to the actual target anchor.
    func blocks(_ target: OnboardingTarget) -> Bool {
        guard isPresented else { return false }
        if target == .transient { return !(isChoosingDisplay || isShowingListModal) }
        if target == spotlightTarget { return false }
        if step == .toolbar && [.playback, .audio, .toolbarDisplay, .otherToolbar].contains(target) { return false }
        switch target {
        case .toolbar: return ![InteractiveOnboardingStep.playback, .audio, .toolbarDisplay].contains(step)
        case .grid: return ![InteractiveOnboardingStep.demoCard, .applyDemo, .contextMenu, .workshopDownload, .multiSelection].contains(step)
        case .demoCard, .remoteCard, .otherCard: return step != .multiSelection
        case .displayApply: return step != .displayConsole
        case .displayConsole: return ![InteractiveOnboardingStep.displayApply, .advancedDynamic, .advancedAutomation].contains(step)
        case .consoleFields: return ![InteractiveOnboardingStep.displayConsole, .advancedDynamic, .advancedAutomation].contains(step)
        case .contentHeader: return ![InteractiveOnboardingStep.advancedOverlays, .advancedBookmarks].contains(step)
        default: return true
        }
    }

    func activateCurrentStep() {
        guard isPresented else { return }
        enter(step)
    }
    func replay() {
        let rememberedDemo = progressStore.demoID ?? demoWallpaperID
        // Manual Replay must never turn a later normal launch into a forced tutorial,
        // including the rare case where it is opened during an unfinished first session.
        progressStore.finish()
        cancelTemporaryWork()
        isManualReplay = true; resumedFromPreviousSession = false; isPresented = true
        demoWallpaperID = rememberedDemo
        displayID = nil; go(to: steps[0])
    }
    func finish() {
        let wasInSettings = surface == .settings
        let needsDefaultContent = isPresented && !isManualReplay && !progressStore.isCompleted
            && library.wallpapers.isEmpty && !demos.isEmpty
        progressStore.finish()
        cancelTemporaryWork()
        isPresented = false; isManualReplay = false; error = nil
        isChoosingDisplay = false; isShowingListModal = false; hasOpenedContextMenu = false; displayID = nil
        if wasInSettings { returnToMain?() }
        if needsDefaultContent {
            // The UI exits immediately. This is a normal, bounded Local import, never Apply.
            defaultContentTask = Task { [weak self] in
                guard let self else { return }
                _ = await self.importFallbackOnce()
                self.defaultContentTask = nil
            }
        }
    }
    #if DEBUG
    func waitForDefaultContent() async { await defaultContentTask?.value }
    #endif
    func next() {
        guard isPresented, let index = steps.firstIndex(of: step) else { return }
        if step == .demoCard && demoWallpaper == nil { continueWithoutDemo(); return }
        guard index + 1 < steps.count else { finish(); return }
        go(to: steps[index + 1])
    }
    func deferStep() {
        guard isPresented else { return }
        if step == .aerial { prepareFallback(); return }
        if step == .applyDemo { go(to: .toolbar); return }
        if step == .displays { go(to: .toolbar); return }
        if step == .workshop { go(to: .multiSelection); return }
        next()
    }
    func skipAdvanced() { go(to: .completed) }
    func settingsOpened() {
        guard isPresented, step == .advancedSettings else { return }
        next()
    }
    func settingsClosed() {
        guard isPresented, step.isSettingsGuide else { return }
        go(to: .advancedSettings)
    }
    func visitedSettings(_ section: SettingsSection) {
        guard isPresented, step.isSettingsGuide, step.target == .settingsSection(section) else { return }
        next()
    }
    func openedAdvancedFeature(_ target: OnboardingTarget) {
        guard isPresented, [.advancedOverlays, .advancedBookmarks].contains(step), step.target == target else { return }
        visitedAdvancedFeature = step
    }
    func advancedFeatureVisibilityChanged(_ target: OnboardingTarget, isPresented: Bool) {
        guard self.isPresented, [.advancedOverlays, .advancedBookmarks].contains(step), step.target == target else { return }
        if isPresented { openedAdvancedFeature(target) }
        else if visitedAdvancedFeature == step { next() }
    }
    func performedToolbarControl(_ target: OnboardingTarget) {
        guard isPresented, [.playback, .audio].contains(step), step.target == target else { return }
        next()
    }
    func toolbarDisplayVisibilityChanged(_ presented: Bool) {
        guard isPresented, step == .toolbarDisplay else { return }
        if presented { didOpenToolbarDisplay = true }
        else if didOpenToolbarDisplay { next() }
    }
    func changedSelection(count: Int) {
        if isPresented, step == .multiSelection, count >= 2 { next() }
    }
    func workshopDownloadToken() -> UUID? {
        isPresented && step == .workshopDownload ? generation : nil
    }
    func completedWorkshopDownload(_ id: String, token: UUID) {
        guard generation == token, isPresented, step == .workshopDownload, let wallpaper = library.wallpaper(workshopID: id),
              wallpaper.acquisitionOrigin == .steamWorkshop,
              library.availability(of: wallpaper.id) == .available else { return }
        next()
    }
    func go(to value: InteractiveOnboardingStep) {
        guard isPresented else { return }
        let wasInSettings = surface == .settings
        work?.cancel(); work = nil; generation = UUID(); isWorking = false; error = nil
        WallpaperPreviewCoordinator.shared.stopAll()
        dismissObservedMenu()
        if step == .steam && value != .steam {
            if ownsSignIn { steam?.cancelSignIn(); ownsSignIn = false }
            showsSteamBinding = false
        }
        if step == .assets && value != .assets, ownsAssetDownload {
            assets.engineAssets?.cancelDownload(); ownsAssetDownload = false
        }
        step = value; visitedAdvancedFeature = nil; pendingPermissionStep = nil
        didOpenListCreation = false; didOpenToolbarDisplay = false; pressedStep = nil; transientObstacle = nil
        if !isManualReplay { progressStore.save(step: value, demoID: demoWallpaperID) }
        enter(value)
        if wasInSettings && surface == .main { returnToMain?() }
    }
    private func enter(_ value: InteractiveOnboardingStep) {
        switch value {
        case .assets: inspectAssets()
        case .permissionIntro, .weatherPermission, .musicPermission, .spotifyPermission, .audioPermission:
            work = Task { [weak self] in await self?.permissions?.refresh() }
        case .aerial: prepareAerial()
        case .demoCard, .applyDemo, .contextMenu, .multiSelection:
            navigation.request(.local)
            if value == .demoCard, demoWallpaper == nil { prepareDemo() }
            if value == .applyDemo, let id = demoWallpaperID, !runtime.summary.displays(showing: id).isEmpty { applied() }
        case .displayPreview, .displayConsole, .displayApply, .advancedDynamic, .advancedOverlays, .advancedAutomation, .advancedBookmarks:
            if let id = displayID, runtime.hasDisplay(id) { navigation.request(display: id) }
        case .workshopDownload:
            // 用户决定（2026-12-10）：没登录 Steam（或页面上没有壁纸卡片）时跳过这一步，直接进入多选壁纸。
            if cannotDownloadFromWorkshop { go(to: .multiSelection); return }
            navigation.request(.steam)
        case .steam:
            // 用户要求（2026-12-09）：简化第一次设置——没登录时直接显示登录（二维码与账户名称），不用先点「绑定 Steam」。
            if steam != nil, workshop != nil, steam?.isSignedIn != true { showsSteamBinding = true }
        default: break
        }
    }
    private var cannotDownloadFromWorkshop: Bool {
        guard let steam, let workshop else { return false }
        return !steam.isSignedIn || !workshop.hasAPIKey
    }
    func clickedSection(_ section: ShellSection) {
        if step == .local && section == .local { go(to: demoWallpaper == nil ? .aerial : .demoCard) }
        if step == .workshop && section == .steam { next() }
    }
    func selectedCard(_ wallpaper: Wallpaper) {
        if step == .demoCard && wallpaper.id == demoWallpaperID { next() }
    }
    func openedDisplay(_ id: DisplayID) {
        guard isPresented, [.displays, .advancedDisplay].contains(step), runtime.hasDisplay(id) else { return }
        displayID = id; next()
    }
    func choosingDisplay(_ presented: Bool) { if isPresented { isChoosingDisplay = presented } }
    func showingListModal(_ presented: Bool) {
        guard isPresented else { return }
        isShowingListModal = presented
        if step == .lists {
            if presented { didOpenListCreation = true }
            else if didOpenListCreation { next() }
        }
    }
    func willApply(_ wallpaper: Wallpaper, to display: DisplayID) {
        guard isPresented, step == .applyDemo, wallpaper.id == demoWallpaperID else { return }
        pendingApply = (wallpaper.id, display); error = nil
    }
    private func observed(_ summary: RuntimeSummary) {
        guard isPresented, step == .applyDemo, let pending = pendingApply else { return }
        if summary.displays(showing: pending.wallpaper).contains(pending.display) { displayID = pending.display; applied() }
    }
    private func applied() {
        pendingApply = nil; isChoosingDisplay = false; go(to: .toolbar)
    }
    func observeMenu(_ menu: NSMenu, wallpaper: Wallpaper) {
        guard isPresented, step == .contextMenu, wallpaper.id == demoWallpaperID else { return }
        activeMenu = menu
        menuSpotlightFrame = latestTargetFrames[.demoCard]
        transientObstacle = Self.menuFrame(menu, at: NSApp.currentEvent)
        if menu.delegate == nil { menu.delegate = self }
    }
    func menuWillOpen(_ menu: NSMenu) {
        guard isPresented, step == .contextMenu, activeMenu === menu else { return }
        hasOpenedContextMenu = true
    }
    func menuDidClose(_ menu: NSMenu) {
        guard activeMenu === menu else { return }
        let completed = isPresented && step == .contextMenu && hasOpenedContextMenu
        activeMenu = nil; menuSpotlightFrame = nil; transientObstacle = nil
        if completed { next() }
    }

    /// A context menu opens at the pointer and runs down and right, or up when the screen ends below it.
    static func menuFrame(_ menu: NSMenu, at event: NSEvent?) -> CGRect? {
        guard let event, let window = event.window, [.rightMouseDown, .leftMouseDown].contains(event.type) else { return nil }
        let point = event.locationInWindow, size = menu.size
        var top = window.frame.height - point.y
        if let screen = window.screen, window.frame.minY + point.y - size.height < screen.visibleFrame.minY { top -= size.height }
        return CGRect(x: point.x, y: top, width: size.width, height: size.height)
    }

    func allowPermission() {
        guard let permissions, step.isPermission else { return }
        guard permissionState != .granted else { next(); return }
        pendingPermissionStep = step
        switch step {
        case .weatherPermission: permissions.requestLocation()
        case .musicPermission: permissions.requestAutomation(.appleMusic)
        case .spotifyPermission: permissions.requestAutomation(.spotify)
        case .audioPermission: permissions.requestScreenCapture()
        default: break
        }
        // Rejection or an unavailable player never prevents the next step.
    }
    private func permissionCompleted(_ state: PermissionState, for expected: InteractiveOnboardingStep) {
        guard isPresented, step == expected, pendingPermissionStep == expected, state == .granted else { return }
        next()
    }
    func showSteamBinding() { showsSteamBinding = true }
    /// 用户决定（2026-12-10）：引导里的 Steam 分两段——先登录；登录后还没有 API Key 时停在这一步，同一个气泡换成
    /// 获取 API Key，保存后再进入下一步。已经有 API Key 时登录后直接进入下一步。
    var showsSteamAPIKey: Bool { showsSteamAPIKeyAfterSignIn && workshop?.hasAPIKey == false }
    private var showsSteamAPIKeyAfterSignIn: Bool {
        isPresented && step == .steam && showsSteamBinding && steam?.isSignedIn == true
    }
    private func advanceFromSteamBinding() {
        let token = generation
        Task { [weak self] in
            await Task.yield()
            guard let self, self.generation == token, self.showsSteamAPIKeyAfterSignIn, self.workshop?.hasAPIKey != false else { return }
            self.next()
        }
    }
    func inspectAssets() {
        let token = generation
        work = Task { [weak self] in
            guard let self else { return }
            await self.assets.inspect()
            guard !Task.isCancelled, self.isPresented, self.generation == token, self.step == .assets else { return }
            if self.assets.allReady { self.next() }
        }
    }

    func prepareAerial() {
        guard !isWorking else { return }
        let token = generation; isWorking = true; error = nil
        work = Task { [weak self] in
            guard let self else { return }
            if let existing = self.library.wallpapers.first(where: { $0.acquisitionOrigin == .appleAerial && self.library.availability(of: $0.id) == .available }) {
                self.demoReady(existing, token: token); return
            }
            await self.aerialCatalog.refresh()
            guard !Task.isCancelled, self.isPresented, self.generation == token else { return }
            for asset in self.aerialCatalog.assets.sorted(by: { $0.sizeInBytes < $1.sizeInBytes }) {
                do {
                    try await LocalImportService.validateVideo(at: asset.url)
                    guard !Task.isCancelled else { return }
                    // Select through the real provider; immediately stop its optional preview.
                    // No second long-lived Aerial renderer is allocated for onboarding.
                    if let wallpaper = await self.importAerialOnce(asset) { self.demoReady(wallpaper, token: token); return }
                    self.error = self.aerialModel.error
                } catch { continue }
            }
            guard self.isPresented, self.generation == token else { return }
            self.isWorking = false
            self.error = self.error ?? String(localized: "当前没有可访问的已下载 Apple 航拍。可以在 macOS 壁纸设置下载一个，或点击空白处使用内置演示。")
        }
    }
    func chooseAerialFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.message = String(localized: "选择已下载 Apple 航拍的 Customer 或 aerials 文件夹。")
        panel.directoryURL = AppleAerialCatalog.standardFolders().first { FileManager.default.fileExists(atPath: $0.path) }
        guard panel.runModal() == .OK, let url = panel.url, isPresented, step == .aerial else { return }
        do { try aerialCatalog.link(url); prepareAerial() } catch { self.error = error.localizedDescription }
    }
    func prepareFallback() {
        work?.cancel(); generation = UUID(); let token = generation; isWorking = true; error = nil
        work = Task { [weak self] in
            guard let self else { return }
            if let wallpaper = await self.importFallbackOnce() {
                self.demoReady(wallpaper, token: token); return
            }
            guard self.isPresented, self.generation == token else { return }
            self.isWorking = false
            self.error = self.error ?? String(localized: "备用演示暂不可用。可以重试，或继续进入 App 后导入自己的视频。")
        }
    }
    // The existing importer may finish a file copy after a guide session is skipped.
    // Keep one bounded in-flight request per source instead of importing it again on Replay.
    // Its normal Library result survives; a stale guide task can never apply it or advance UI.
    private func importAerialOnce(_ asset: AppleAerialAsset) async -> Wallpaper? {
        if let aerialImport { return await aerialImport.value }
        let model = aerialModel
        let task = Task { @MainActor in
            model.select(asset.id); model.stopPreview()
            return await model.addSelected()
        }
        aerialImport = task
        let result = await task.value
        aerialImport = nil
        return result
    }
    private func importFallbackOnce() async -> Wallpaper? {
        // 新装时三张演示壁纸正在放进资料库：等它放完再找，不重复导入。
        await BundledDemoSeeder.waitUntilIdle()
        if let fallbackImport { return await fallbackImport.value }
        let library = library, importer = importer, demos = demos
        let task = Task { @MainActor () -> Wallpaper? in
            let names = Set(demos.map { $0.videoURL.lastPathComponent })
            if let existing = library.wallpapers.first(where: {
                $0.acquisitionOrigin == .bundledDemo && names.contains($0.resourceURL.lastPathComponent)
                    && library.availability(of: $0.id) == .available
            }) { return existing }
            for demo in demos {
                if let existing = library.wallpapers.first(where: {
                    $0.acquisitionOrigin == .bundledDemo && $0.resourceURL.lastPathComponent == demo.videoURL.lastPathComponent
                        && library.availability(of: $0.id) == .available
                }) { return existing }
                let outcome = await importer.importItem(at: demo.videoURL, origin: .bundledDemo)
                if var wallpaper = outcome.wallpaper {
                    wallpaper.name = demo.name
                    do { try library.update(wallpaper); return wallpaper } catch { continue }
                }
            }
            return nil
        }
        fallbackImport = task
        let result = await task.value
        fallbackImport = nil
        return result
    }
    /// 第一步：用资料库里已有的演示壁纸（新装时 `BundledDemoSeeder` 放进来的三张之一），没有时导入一张。
    /// 准备好后停在这一步，等用户点卡片。
    func prepareDemo() {
        guard !isWorking else { return }
        let token = generation; isWorking = true; error = nil
        work = Task { [weak self] in
            guard let self else { return }
            let wallpaper = await self.importFallbackOnce()
            guard self.isPresented, self.generation == token, self.step == .demoCard else { return }
            self.isWorking = false
            if let wallpaper {
                self.demoWallpaperID = wallpaper.id
                if !self.isManualReplay { self.progressStore.save(step: self.step, demoID: wallpaper.id) }
            } else {
                self.error = String(localized: "演示壁纸暂不可用。可以重试，或直接继续认识 Floating Bar。")
            }
        }
    }
    func continueWithoutDemo() { go(to: .toolbar) }
    /// Kinetic 菜单栏图标的位置，换算到主窗口引导层的坐标（通常在窗口上方，y 为负）。找不到时为 nil。
    func menuBarIconFrame() -> CGRect? {
        guard let window = mainWindow?(),
              let item = NSApp.windows.first(where: { $0.className.contains("NSStatusBarWindow") && $0.isVisible }) else { return nil }
        let icon = item.frame, frame = window.frame
        return CGRect(x: icon.minX - frame.minX, y: frame.maxY - icon.maxY, width: icon.width, height: icon.height)
    }
    private func demoReady(_ wallpaper: Wallpaper, token: UUID) {
        guard isPresented, generation == token else { return }
        demoWallpaperID = wallpaper.id; isWorking = false; next()
    }
    private func cancelTemporaryWork() {
        generation = UUID(); work?.cancel(); work = nil; isWorking = false; pendingApply = nil
        WallpaperPreviewCoordinator.shared.stopAll()
        dismissObservedMenu()
        aerialModel.closed(); aerialCatalog.cancelScan()
        if ownsSignIn { steam?.cancelSignIn(); ownsSignIn = false }
        if ownsAssetDownload { assets.engineAssets?.cancelDownload(); ownsAssetDownload = false }
        showsSteamBinding = false
        pendingPermissionStep = nil; didOpenListCreation = false; didOpenToolbarDisplay = false
        pressedStep = nil; transientObstacle = nil
    }
    private func dismissObservedMenu() {
        let menu = activeMenu
        activeMenu = nil; menuSpotlightFrame = nil; hasOpenedContextMenu = false; transientObstacle = nil
        menu?.cancelTracking()
    }
    private static func signInBusy(_ state: SteamAcquisitionService.SignInState) -> Bool {
        switch state { case .signingIn, .needsGuardCode, .waitingForMobileConfirmation: return true; default: return false }
    }
    deinit { work?.cancel() }
}
