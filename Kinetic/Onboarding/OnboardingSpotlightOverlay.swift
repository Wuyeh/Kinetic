import AppKit
import SwiftUI

/// Deterministic window-local placement. The hole is resolved from live SwiftUI anchors.
enum OnboardingOverlayLayout {
    static func spotlightFrame(target: OnboardingTarget?, liveFrame: CGRect, sidebar: CGRect?, in size: CGSize) -> CGRect {
        var frame = liveFrame.intersection(CGRect(origin: .zero, size: size))
        if target?.isSidebarTarget == true, let sidebar {
            let inset = MainWindowDesignTokens.Sidebar.horizontalInset
            let interior = CGRect(x: sidebar.minX + inset, y: sidebar.minY,
                                  width: max(0, sidebar.width - 2 * inset), height: sidebar.height)
            frame = frame.intersection(interior)
        }
        return frame.isNull ? .zero : frame
    }
    static func skipFrame(toolbar: CGRect?, in size: CGSize) -> CGRect {
        let bar = toolbar ?? CGRect(x: size.width * 0.5, y: size.height - MainWindowDesignTokens.FloatingToolbar.bottomInset - MainWindowDesignTokens.FloatingToolbar.height, width: 0, height: 0)
        // 用户要求：「跳过」要一眼能看到，所以比普通按钮大一号。顶边位置不变，居中的引导气泡才不会被它挤偏。
        return CGRect(x: max(12, min(size.width - 108, bar.midX - 48)), y: max(12, bar.minY - 44), width: 96, height: 36)
    }
    /// The native close / minimise / zoom buttons in the window's top-left corner. No guide may cover them
    /// (a Reddit user reported the Floating Bar guide on top of them, 2026-12-10).
    static let windowControls = CGRect(x: 0, y: 0, width: 92, height: 52)

    /// - Parameters:
    ///   - obstacles: an open popover or menu; the guide moves out of its way.
    ///   - aboveSkip: Floating Bar steps put the guide directly above Skip, centred on it (Wu, 2026-12-10).
    ///   - floatingBar: the Floating Bar; no guide covers it. Wu (2026-12-10): at 900×600 the guide beside
    ///     「显示器 1」 sat on the bar's + and ▶ buttons.
    static func guideFrame(target: CGRect?, desired: CGSize, skip: CGRect, obstacles: [CGRect] = [],
                           aboveSkip: Bool = false, floatingBar: CGRect? = nil, in size: CGSize) -> CGRect {
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: 20, dy: 20)
        let w = max(0, min(desired.width, bounds.width)), h = max(0, min(desired.height, max(0, skip.minY - 36)))
        func fitted(_ rect: CGRect) -> CGRect {
            CGRect(x: min(max(rect.minX, bounds.minX), max(bounds.minX, bounds.maxX - w)),
                   y: min(max(rect.minY, bounds.minY), max(bounds.minY, bounds.maxY - h)), width: w, height: h)
        }
        let blocked = ([windowControls] + obstacles + [floatingBar ?? .zero]).filter { !$0.isEmpty }.map { $0.insetBy(dx: -8, dy: -8) }
        func isClear(_ rect: CGRect) -> Bool {
            !(target.map { !$0.isEmpty && rect.intersects($0) } ?? false)
                && !rect.intersects(skip.insetBy(dx: -8, dy: -8)) && !blocked.contains { rect.intersects($0) }
        }
        guard let target, !target.isEmpty else {
            // 用户要求（2026-12-08）：居中的引导气泡与「跳过」按钮在同一条竖直中线上，「跳过」本身不动。
            // 竖直方向仍按整个窗口居中；「跳过」同时是要避开的障碍。
            let window = CGRect(origin: .zero, size: size)
            var frame = fitted(CGRect(x: skip.midX - w / 2, y: window.midY - h / 2, width: w, height: h))
            if frame.intersects(skip) {
                frame = fitted(CGRect(x: frame.minX, y: skip.minY - h - 8, width: w, height: h))
            }
            return frame
        }
        if aboveSkip {
            // Already 8 pt above Skip; only the target and an open popover can be in the way.
            func isFree(_ rect: CGRect) -> Bool { !rect.intersects(target) && !blocked.contains { rect.intersects($0) } }
            let above = fitted(CGRect(x: skip.midX - w / 2, y: skip.minY - 8 - h, width: w, height: h))
            if isFree(above) { return above }
            // A popover opened from the bar covers it: step aside at the same height, left first.
            for obstacle in blocked where above.intersects(obstacle) {
                for x in [obstacle.minX - 8 - w, obstacle.maxX + 8] {
                    let aside = fitted(CGRect(x: x, y: above.minY, width: w, height: h))
                    if isFree(aside) { return aside }
                }
            }
        }
        let candidates = [
            CGRect(x: target.midX - w / 2, y: target.maxY + 18, width: w, height: h),
            CGRect(x: target.midX - w / 2, y: target.minY - h - 18, width: w, height: h),
            CGRect(x: target.maxX + 18, y: target.midY - h / 2, width: w, height: h),
            CGRect(x: target.minX - w - 18, y: target.midY - h / 2, width: w, height: h)
        ].map(fitted)
        if let frame = candidates.first(where: isClear) { return frame }
        // None of the four sides is free: the free spot nearest the target. The window's top-left
        // corner is no longer a fallback, because the traffic lights are there.
        var nearest: CGRect?
        for y in stride(from: bounds.minY, through: max(bounds.minY, bounds.maxY - h), by: 10) {
            for x in stride(from: bounds.minX, through: max(bounds.minX, bounds.maxX - w), by: 10) {
                let rect = CGRect(x: x, y: y, width: w, height: h)
                guard isClear(rect) else { continue }
                if nearest.map({ distance(rect, target) < distance($0, target) }) ?? true { nearest = rect }
            }
        }
        return nearest ?? candidates.min { overlap($0, target, blocked) < overlap($1, target, blocked) } ?? candidates[0]
    }
    /// The menu-bar step: an arrow from the guide toward Kinetic's menu bar icon, which is usually above the window.
    /// It aims at the icon (clamped into the window) and is at most `maxArrowLength` long; without the icon's frame
    /// it points up and right, where the icon normally is.
    static let maxArrowLength: CGFloat = 180
    static func menuBarArrow(guide: CGRect, icon: CGRect?, in size: CGSize) -> (start: CGPoint, tip: CGPoint)? {
        guard !guide.isEmpty else { return nil }
        let goal = icon.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: size.width, y: -100)
        let inner = CGRect(origin: .zero, size: size).insetBy(dx: 28, dy: 28)
        let tip = CGPoint(x: min(max(goal.x, inner.minX), inner.maxX), y: min(max(goal.y, inner.minY), inner.maxY))
        let center = CGPoint(x: guide.midX, y: guide.midY)
        let dx = tip.x - center.x, dy = tip.y - center.y
        // Where the line from the guide's centre to the tip leaves the guide, 10 pt out.
        let t = min(dx == 0 ? .infinity : (guide.width / 2 + 10) / abs(dx), dy == 0 ? .infinity : (guide.height / 2 + 10) / abs(dy))
        guard t < 1 else { return nil }
        let start = CGPoint(x: center.x + dx * t, y: center.y + dy * t)
        // A short arrow that points the way; it does not need to cross the whole window.
        let length = hypot(tip.x - start.x, tip.y - start.y)
        guard length >= 30 else { return nil }
        let shown = min(length, maxArrowLength) / length
        return (start, CGPoint(x: start.x + (tip.x - start.x) * shown, y: start.y + (tip.y - start.y) * shown))
    }
    private static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat { hypot(a.midX - b.midX, a.midY - b.midY) }
    private static func overlap(_ rect: CGRect, _ target: CGRect, _ blocked: [CGRect]) -> CGFloat {
        ([target] + blocked).reduce(0) { sum, other in
            let shared = rect.intersection(other)
            return sum + (shared.isNull ? 0 : shared.width * shared.height)
        }
    }
}

private struct SpotlightDimShape: Shape {
    var hole: CGRect
    var radius: CGFloat
    var animatableData: AnimatablePair<AnimatablePair<CGFloat, CGFloat>, AnimatablePair<AnimatablePair<CGFloat, CGFloat>, CGFloat>> {
        get { .init(.init(hole.minX, hole.minY), .init(.init(hole.width, hole.height), radius)) }
        set { hole = CGRect(x: newValue.first.first, y: newValue.first.second, width: newValue.second.first.first, height: newValue.second.first.second); radius = newValue.second.second }
    }
    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        if !hole.isEmpty { path.addPath(RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: hole)) }
        return path
    }
}

/// The existing Library stays mounted. Only this layer is inserted/removed for a session.
@MainActor
struct InteractiveOnboardingHost<Content: View>: View {
    @ObservedObject var coordinator: OnboardingCoordinator
    var surface: OnboardingSurface = .main
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        content()
            .environment(\.onboardingContext, coordinator)
            .overlayPreferenceValue(OnboardingAnchorKey.self) { anchors in
                if coordinator.isPresented {
                    GeometryReader { proxy in
                        if coordinator.surface == surface {
                            OnboardingSpotlightOverlay(coordinator: coordinator, frames: anchors.mapValues { proxy[$0] }, size: proxy.size)
                        } else {
                            Color.black.opacity(0.52).allowsHitTesting(false)
                            OnboardingInteractionGate(allowedFrames: [], guideFrame: .zero, skipFrame: .zero,
                                permitsMenu: false, central: true, permitsTransientKeyboard: false, permitsGuideReturn: false,
                                active: { [weak coordinator] in coordinator?.isPresented == true }, step: coordinator.step)
                                .frame(width: proxy.size.width, height: proxy.size.height).accessibilityHidden(true)
                        }
                    }
                    .ignoresSafeArea(.container, edges: .top)
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: reduceMotion ? 0.12 : 0.25), value: coordinator.isPresented)
            .background { OnboardingWindowChrome(isPresented: coordinator.isPresented).frame(width: 0, height: 0) }
            .onAppear { coordinator.activateCurrentStep() }
    }
}

@MainActor
struct OnboardingSpotlightOverlay: View {
    @ObservedObject var coordinator: OnboardingCoordinator
    let frames: [OnboardingTarget: CGRect]
    let size: CGSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var measuredBubble = CGSize(width: 340, height: 230)
    /// The scroll area's height and its content's natural height, for fitting the Steam sign-in part.
    @State private var scrollHeight: CGFloat = 0
    @State private var contentNaturalHeight: CGFloat = 0
    @State private var steamQRSide = SteamQRSignInPanel.side
    @AccessibilityFocusState private var guideFocused: Bool

    var body: some View {
        let liveHole = OnboardingOverlayLayout.spotlightFrame(target: coordinator.spotlightTarget,
            liveFrame: coordinator.spotlightTarget.flatMap { frames[$0] } ?? .zero, sidebar: frames[.sidebarArea], in: size)
        let hole = coordinator.step == .contextMenu ? (coordinator.menuSpotlightFrame ?? liveHole) : liveHole
        let skip = OnboardingOverlayLayout.skipFrame(toolbar: frames[.toolbar], in: size)
        let center = coordinator.isCentral
        // Steam 登录和 Steam 一样左右并排（账户名称 | 二维码），需要更宽的气泡。
        let wide = coordinator.step == .steam && coordinator.showsSteamBinding
        let desired = CGSize(width: wide ? 680 : (center ? 520 : 340), height: measuredBubble.height)
        let guide = OnboardingOverlayLayout.guideFrame(target: center ? nil : hole, desired: desired, skip: skip,
            obstacles: coordinator.transientObstacle.map { [$0] } ?? [],
            aboveSkip: coordinator.step.guideSitsAboveSkip && coordinator.spotlightTarget != .transient,
            floatingBar: frames[.toolbar], in: size)
        let circular = [OnboardingTarget.toolbar, .playback, .audio, .toolbarDisplay].contains(coordinator.spotlightTarget ?? .otherToolbar)
        let radius = circular ? min(hole.width, hole.height) / 2 : 12.0
        ZStack(alignment: .topLeading) {
            SpotlightDimShape(hole: hole.isEmpty ? .zero : hole.insetBy(dx: -4, dy: -4), radius: radius)
                .fill(Color.black.opacity(coordinator.step == .completed ? 0.25 : 0.52), style: FillStyle(eoFill: true))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: hole)
                .allowsHitTesting(false)
            OnboardingInteractionGate(allowedFrames: hole.isEmpty ? [] : [hole], guideFrame: guide,
                skipFrame: skip, permitsMenu: coordinator.isMenuTracking, central: center,
                permitsTransientKeyboard: coordinator.isChoosingDisplay || coordinator.isShowingListModal,
                permitsGuideReturn: coordinator.canContinue, active: { [weak coordinator] in coordinator?.isPresented == true }, step: coordinator.step,
                blankClick: OnboardingBlankClickHandler(
                    isReady: { [weak coordinator] in coordinator?.acceptsBlankClick == true },
                    perform: { [weak coordinator] in coordinator?.blankClicked(hole: hole) },
                    transientChanged: { [weak coordinator] in coordinator?.transientChanged($0) }))
                .frame(width: size.width, height: size.height)
                .accessibilityHidden(true)
            guideBubble(maxHeight: max(0, skip.minY - 36))
                .id(coordinator.step)
                .transition(.opacity)
                .frame(width: guide.width)
                // 气泡的真实高度决定事件门放行的区域。原来用 PreferenceKey 测量，在 overlayPreferenceValue 里收不到更新，
                // 区域一直停在初始的 230 pt：高的气泡（第 2 步「正在准备」）底部的「稍后」被挡住，点了没反应。
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                    if size.height > 0 && abs(size.height - measuredBubble.height) > 0.5 { measuredBubble = size }
                    fitSteamQR(maxHeight: max(0, skip.minY - 36))
                }
                .position(x: guide.midX, y: guide.midY)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: guide)
                .accessibilityFocused($guideFocused)
                .accessibilitySortPriority(1000)
            if coordinator.step == .menuBar {
                MenuBarIconArrow(guide: guide, size: size, icon: { [weak coordinator] in coordinator?.menuBarIconFrame() })
            }
            Button(action: coordinator.finish) {
                Text("跳过").font(.system(size: 15, weight: .semibold)).frame(minWidth: 56)
            }
                .kineticGlassButton()
                .controlSize(.large)
                // 按钮始终压在黑色遮罩上：固定用深色外观，浅色模式下文字才不会变成黑字压黑底。
                .environment(\.colorScheme, .dark)
                .frame(width: skip.width, height: skip.height)
                .position(x: skip.midX, y: skip.midY)
                .accessibilityIdentifier("onboarding.skip")
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(coordinator.isPresented)
        .animation(.easeInOut(duration: reduceMotion ? 0.12 : 0.2), value: coordinator.step)
        .onAppear {
            guideFocused = coordinator.isCentral
            coordinator.recordTargetFrames(frames, viewportSize: size)
        }
        .onChange(of: frames) { value in
            coordinator.recordTargetFrames(value, viewportSize: size)
        }
        .onChange(of: coordinator.step) { _ in
            guideFocused = coordinator.isCentral
            if NSWorkspace.shared.isVoiceOverEnabled {
                NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                    userInfo: [.announcement: coordinator.title + String(localized: "。") + coordinator.detail,
                               .priority: NSAccessibilityPriorityLevel.medium.rawValue])
            }
        }
    }

    private func guideBubble(maxHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(coordinator.title).font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(coordinator.step == .steam ? Color.black : Color.primary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 10)
                Text(coordinator.progressLabel).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Text(coordinator.detail).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                specialContent
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                        contentNaturalHeight = $0; fitSteamQR(maxHeight: maxHeight)
                    }
            }
            .frame(maxHeight: contentHeight)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { scrollHeight = $0; fitSteamQR(maxHeight: maxHeight) }
            if let error = coordinator.error {
                Text(error).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                if coordinator.step == .advanced {
                    Button("跳过更多能力引导", action: coordinator.skipAdvanced).kineticGlassButton()
                } else if coordinator.step.mayDefer { Button("稍后", action: coordinator.deferStep).kineticGlassButton() }
                Spacer(minLength: 0)
                if coordinator.canContinue {
                    Button(primaryTitle, action: { coordinator.step == .completed ? coordinator.finish() : coordinator.next() })
                        .kineticGlassButton().keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            if reduceTransparency { RoundedRectangle(cornerRadius: 20).fill(Color(nsColor: .windowBackgroundColor)) }
        }
        .kineticGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("onboarding.guide")
    }
    /// 用户决定（2026-12-10）：Steam 登录这一段在气泡里不用滚动；窗口矮时二维码缩小，最小 120 pt，有空间时回到 176 pt。
    private func fitSteamQR(maxHeight: CGFloat) {
        guard coordinator.step == .steam, coordinator.showsSteamBinding, coordinator.steam?.isSignedIn != true,
              scrollHeight > 0, contentNaturalHeight > 0, measuredBubble.height > 0 else { return }
        let available = maxHeight - (measuredBubble.height - scrollHeight)
        let side = min(SteamQRSignInPanel.side, max(120, (steamQRSide + available - contentNaturalHeight).rounded(.down)))
        if abs(side - steamQRSide) >= 1 { steamQRSide = side }
    }
    private var contentHeight: CGFloat {
        switch coordinator.step {
        // Both Steam parts show at their natural height (Wu, 2026-12-10).
        case .steam: return coordinator.showsSteamBinding ? .infinity : 60
        case .assets: return 250
        case .aerial: return 120
        case .advanced: return 170
        case .demoCard: return coordinator.isWorking || coordinator.error != nil ? 44 : 0
        default: return coordinator.step.isPermission ? 100 : 0
        }
    }
    private var primaryTitle: String {
        switch coordinator.step { case .welcome: return String(localized: "开始"); case .applied: return String(localized: "确认"); case .completed, .menuBar: return String(localized: "开始使用 Kinetic"); default: return String(localized: "继续") }
    }
    @ViewBuilder private var specialContent: some View {
        switch coordinator.step {
        case .demoCard:
            if coordinator.isWorking { ProgressView("正在准备演示壁纸…").controlSize(.small) }
            else if coordinator.error != nil { Button("重试", action: coordinator.prepareDemo).kineticGlassButton() }
        case .assets:
            OnboardingAssetsContent(service: coordinator.assets, steam: coordinator.steam, onRetry: coordinator.inspectAssets)
        case .weatherPermission, .musicPermission, .spotifyPermission, .audioPermission:
            if let center = coordinator.permissions { OnboardingPermissionContent(center: center, coordinator: coordinator) }
        case .steam:
            // 用户决定（2026-12-10）：先登录，登录后还没有 API Key 时同一个气泡再换成 API Key。
            if coordinator.showsSteamAPIKey, let store = coordinator.workshop {
                VStack(alignment: .leading, spacing: MainWindowDesignTokens.Card.rowSpacing) { SteamAPIKeySection(store: store) }
            } else if coordinator.steam?.isSignedIn == true {
                Label("Steam 已连接", systemImage: "checkmark.circle")
                    .foregroundStyle(.green)
            } else if coordinator.showsSteamBinding, let steam = coordinator.steam {
                // 只放登录，不套卡片外框，也不重复气泡已有的标题。
                SteamAccountPanel(steam: steam, showsTitle: false, qrSide: steamQRSide)
            } else {
                Button("绑定 Steam", action: coordinator.showSteamBinding).kineticGlassButton()
                    .disabled(coordinator.steam == nil || coordinator.workshop == nil)
            }
        case .aerial:
            // 一位用户报告（2026-12-10）：没有航拍时这几个按钮叠在了一起。ScrollView 不会把并列的视图排成一列，
            // 所以放进 VStack。
            VStack(alignment: .leading, spacing: 10) {
                if coordinator.isWorking { ProgressView("正在查找或导入可用素材…") }
                else {
                    HStack {
                        Button("重试", action: coordinator.prepareAerial).kineticGlassButton()
                        Button("选择航拍文件夹…", action: coordinator.chooseAerialFolder).kineticGlassButton()
                    }
                    Button("打开 macOS 壁纸设置") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension")!) }
                        .kineticGlassButton()
                    if coordinator.error != nil { Button("继续进入 App", action: coordinator.continueWithoutDemo).kineticGlassButton() }
                }
            }
        case .advanced:
            VStack(alignment: .leading, spacing: 12) {
                Label("动态效果：场景 · 网页 · 视频 · 粒子叠加", systemImage: "sparkles")
                Label("桌面信息：天气 · 小组件 · 音乐与歌词", systemImage: "rectangle.3.group")
                Label("自动化：壁纸列表轮播 · 计划 · 智能暂停", systemImage: "clock")
                Label("个性配置：书签 · 快捷键 · 备份", systemImage: "slider.horizontal.3")
            }.font(.system(size: 13))
        default: EmptyView()
        }
    }
}

@MainActor
private struct OnboardingAssetsContent: View {
    @ObservedObject var service: AssetPreparationService
    let steam: SteamAcquisitionService?
    let onRetry: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if service.isChecking { ProgressView(value: service.progress); Text("已检查 \(service.checks.count) / 4 项") }
            ForEach(service.checks) { check in
                Label(check.title, systemImage: check.available ? "checkmark.circle" : "circle.dashed")
                    .foregroundStyle(check.available ? Color.primary : .secondary)
            }
            if !service.isChecking && !service.allReady {
                Button("重新检查", action: onRetry).kineticGlassButton()
                if let engine = service.engineAssets, let steam {
                    EngineAssetsSettingsSection(assets: engine, steam: steam)
                }
            }
        }
    }
}

@MainActor
private struct OnboardingPermissionContent: View {
    @ObservedObject var center: PermissionCenter
    @ObservedObject var coordinator: OnboardingCoordinator
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let state = coordinator.permissionState {
                Text(state == .denied ? String(localized: "尚未授权") : state.label).foregroundStyle(state.color)
                if let detail = state.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                if state != .granted, state.detail == nil {
                    Button(state == .denied || state == .restricted ? "打开系统设置" : "允许", action: coordinator.allowPermission)
                        .kineticGlassButton().disabled(center.isRequesting)
                }
            }
        }
    }
}

/// 用户要求（2026-12-10）：引导最后一步指出菜单栏里的 Kinetic 图标。图标在窗口外面，所以从气泡画一支箭头指向它；
/// 每半秒重新取一次位置，窗口被拖动时箭头跟着转。
private struct MenuBarIconArrow: View {
    let guide: CGRect
    let size: CGSize
    let icon: () -> CGRect?
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            Self.path(OnboardingOverlayLayout.menuBarArrow(guide: guide, icon: icon(), in: size))
                .stroke(Color.white, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                .shadow(color: .black.opacity(0.35), radius: 3)
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    private static func path(_ arrow: (start: CGPoint, tip: CGPoint)?) -> Path {
        var path = Path()
        guard let arrow else { return path }
        path.move(to: arrow.start); path.addLine(to: arrow.tip)
        let angle = atan2(arrow.tip.y - arrow.start.y, arrow.tip.x - arrow.start.x)
        for side in [-1.0, 1.0] {
            let wing = angle + .pi - side * .pi / 6
            path.move(to: arrow.tip)
            path.addLine(to: CGPoint(x: arrow.tip.x + 14 * cos(wing), y: arrow.tip.y + 14 * sin(wing)))
        }
        return path
    }
}
