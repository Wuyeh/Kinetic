import Foundation
import SwiftUI

/// View identities only. No copied Library, Runtime, account or permission state.
enum OnboardingTarget: Hashable {
    case local, workshop, displays, lists, grid, demoCard, remoteCard
    case displayPreview, displayConsole, displayApply
    case toolbar, playback, audio, toolbarDisplay
    case sidebarOther, contentHeader, consoleFields, otherCard, otherToolbar, transient
    case contentArea, sidebarArea // Layout references only; never change interaction permissions.
    case displayOverlays, displayAutomation, displaySelector, settingsGear
    case settingsSection(SettingsSection), otherSettings
}

extension OnboardingTarget {
    var isSidebarTarget: Bool {
        switch self {
        case .local, .workshop, .displays, .lists, .settingsGear, .settingsSection(_): return true
        default: return false
        }
    }
}

enum OnboardingSurface: Equatable { case main, settings }

enum InteractiveOnboardingStep: String, Codable, CaseIterable {
    case welcome, assets, permissionIntro, weatherPermission, musicPermission, spotifyPermission, audioPermission
    case steam, aerial, local, demoCard, applyDemo, applied
    case displays, displayPreview, displayConsole, displayApply
    case toolbar, playback, audio, toolbarDisplay, contextMenu, workshop, workshopDownload
    case multiSelection, lists, advanced
    case advancedDisplay, advancedDynamic, advancedOverlays, advancedAutomation, advancedBookmarks, advancedSettings
    case advancedPlayback, advancedWeb, advancedWeather, advancedMusic, advancedPerformance, advancedShortcuts, advancedBackup
    case completed
    case menuBar

    /// 用户要求（2026-12-10）：引导只留四步——在「本地」选一张演示壁纸、把它应用到桌面、认识 Floating Bar、
    /// 知道菜单栏图标在哪里。没有欢迎页和结束页；Steam 登录、系统权限和创意工坊下载不再出现在引导里。
    /// 其余步骤暂时保留在枚举里（旧进度记录还会读到它们），但不再进入引导。
    static let tour: [InteractiveOnboardingStep] = [.demoCard, .applyDemo, .toolbar, .menuBar]

    /// 旧版本（41 步）留下的进度：应用演示壁纸之前的步骤从选演示壁纸开始，之后的从 Floating Bar 开始。
    var resumedTourStep: InteractiveOnboardingStep {
        if Self.tour.contains(self) { return self }
        let all = Self.allCases
        return all.firstIndex(of: self)! <= all.firstIndex(of: .applyDemo)! ? .demoCard : .toolbar
    }

    var target: OnboardingTarget? {
        switch self {
        case .local: return .local
        case .demoCard, .applyDemo, .contextMenu: return .demoCard
        case .displays: return .displays
        case .displayPreview: return .displayPreview
        case .displayConsole: return .displayConsole
        case .displayApply: return .displayApply
        case .toolbar: return .toolbar
        case .playback: return .playback
        case .audio: return .audio
        case .toolbarDisplay: return .toolbarDisplay
        case .workshop: return .workshop
        case .workshopDownload: return .remoteCard
        case .multiSelection: return .grid
        case .lists: return .lists
        case .advancedDisplay: return .displays
        case .advancedDynamic: return .consoleFields
        case .advancedOverlays: return .displayOverlays
        case .advancedAutomation: return .displayAutomation
        case .advancedBookmarks: return .displaySelector
        case .advancedSettings: return .settingsGear
        case .advancedPlayback: return .settingsSection(.playback)
        case .advancedWeb: return .settingsSection(.web)
        case .advancedWeather: return .settingsSection(.weather)
        case .advancedMusic: return .settingsSection(.music)
        case .advancedPerformance: return .settingsSection(.performance)
        case .advancedShortcuts: return .settingsSection(.shortcuts)
        case .advancedBackup: return .settingsSection(.general)
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .welcome: return String(localized: "欢迎使用 Kinetic")
        case .assets: return String(localized: "正在准备 Kinetic")
        case .permissionIntro: return String(localized: "可选系统权限")
        case .weatherPermission: return String(localized: "天气与位置")
        case .musicPermission: return String(localized: "Apple Music 正在播放")
        case .spotifyPermission: return String(localized: "Spotify 正在播放")
        case .audioPermission: return String(localized: "让壁纸随声音变化")
        case .steam: return String(localized: "Steam连接")
        case .aerial: return String(localized: "准备第一张动态壁纸")
        case .local: return String(localized: "本地资料库")
        case .demoCard: return String(localized: "选一张演示壁纸")
        case .applyDemo: return String(localized: "应用壁纸")
        case .applied: return String(localized: "已应用")
        case .displays: return String(localized: "显示器")
        case .displayPreview: return String(localized: "先预览，再应用")
        case .displayConsole: return String(localized: "壁纸控制台")
        case .displayApply: return String(localized: "应用调整")
        case .toolbar: return "Floating Bar"
        case .playback: return String(localized: "播放与暂停")
        case .audio: return String(localized: "壁纸声音")
        case .toolbarDisplay: return String(localized: "选择受控显示器")
        case .contextMenu: return String(localized: "辅助点按壁纸")
        case .workshop: return "Workshop"
        case .workshopDownload: return String(localized: "把壁纸下载到本地")
        case .multiSelection: return String(localized: "多选壁纸")
        case .lists: return String(localized: "壁纸列表")
        case .advanced: return String(localized: "更多桌面能力")
        case .advancedDisplay: return String(localized: "打开显示器的高级控制")
        case .advancedDynamic: return String(localized: "场景、网页与视频参数")
        case .advancedOverlays: return String(localized: "粒子与桌面组件")
        case .advancedAutomation: return String(localized: "壁纸轮播与定时切换")
        case .advancedBookmarks: return String(localized: "保存壁纸书签")
        case .advancedSettings: return String(localized: "更多系统设置")
        case .advancedPlayback: return String(localized: "播放与智能暂停")
        case .advancedWeb: return String(localized: "网页壁纸")
        case .advancedWeather: return String(localized: "天气与天气响应")
        case .advancedMusic: return String(localized: "音乐、歌词与音频响应")
        case .advancedPerformance: return String(localized: "自适应性能")
        case .advancedShortcuts: return String(localized: "全局快捷键")
        case .advancedBackup: return String(localized: "备份与恢复")
        case .completed: return String(localized: "一切就绪")
        case .menuBar: return String(localized: "菜单栏图标")
        }
    }

    var detail: String {
        switch self {
        case .welcome: return String(localized: "让你的 Mac 桌面真正动起来。接下来我们会在真实界面里，完成第一次使用。")
        case .assets: return String(localized: "检查已有资源；完整可用的素材不会重复下载。场景支持素材可以稍后准备，不影响视频壁纸。")
        case .permissionIntro: return String(localized: "部分高级功能需要系统权限。每一项由你单独选择，也可以以后在设置中完成。")
        case .weatherPermission: return String(localized: "天气地点选择系统位置时，用大致位置查询当地天气。手动填写城市不需要定位权限。")
        case .musicPermission: return String(localized: "读取 Apple Music 的曲名、封面和进度，供音乐卡片与歌词使用。只有你点击允许才会请求自动化授权。")
        case .spotifyPermission: return String(localized: "读取 Spotify 的曲目、封面和进度。没有使用这个播放器，可以选择稍后。")
        case .audioPermission: return String(localized: "仅分析系统声音，让兼容壁纸的音柱与粒子随音乐变化。不采集麦克风，不保存音频或屏幕。")
        case .steam: return String(localized: "用 Steam 手机应用扫码，或输入账户名称和密码登录，就能下载你有权访问的创意工坊内容；在线浏览需要的 API 密钥也可以在这里一键获取。可以稍后。")
        case .aerial: return String(localized: "优先使用 Mac 已下载的 Apple 航拍，加入正常本地资料库；此时不会更换桌面。没有可用航拍时可使用现有轻量演示。")
        case .local: return String(localized: "下载或导入到 Mac 的壁纸都会出现在这里。请点击侧栏的“本地”。")
        case .demoCard: return String(localized: "Kinetic 自带三张演示壁纸，都在「本地」里。点击高亮的这张选中它，下一步把它放到桌面上。")
        case .applyDemo: return String(localized: "点击卡片上的“应用”，或双击卡片。连接多块显示器时，请在原有选择窗口中指定一块。")
        case .applied: return String(localized: "这张壁纸已通过真实播放流程应用到所选显示器。")
        case .displays: return String(localized: "每块显示器都可以独立使用不同壁纸。请点击一块显示器，打开它的控制页。")
        case .displayPreview: return String(localized: "这里预览尚未应用的调整，桌面保持原样。不需要现在修改参数。")
        case .displayConsole: return String(localized: "切换壁纸并调整视频、网页或作者提供的场景参数。控制台的修改先影响预览。")
        case .displayApply: return String(localized: "只有点击“应用”，修改才会同步到这块显示器。这里可以直接继续，不必改变参数。")
        case .toolbar: return String(localized: "它控制当前显示器上的壁纸：左边是声音和播放 / 暂停，中间是正在播放的壁纸，右边依次是停止、帧率、详情和显示器选择。")
        case .playback: return String(localized: "点击播放或暂停，操作完成后自动进入下一步。只作用于 Floating Bar 当前控制的显示器。")
        case .audio: return String(localized: "点击声音按钮，操作完成后自动进入下一步；音乐软件的声音不受这个开关影响。")
        case .toolbarDisplay: return String(localized: "点击显示器按钮，选择一块受控显示器。播放与声音按钮跟随所选显示器；关闭浮窗后自动继续。")
        case .contextMenu: return String(localized: "辅助点按这张壁纸，打开真实管理菜单：置顶、喜爱、壁纸列表、分享、访达和删除。无需执行删除等操作。")
        case .workshop: return String(localized: "在这里浏览创意工坊。尚未绑定也可以按当前支持的方式浏览，下载时再完成 Steam 设置。请点击 Workshop。")
        case .workshopDownload: return String(localized: "双击远程卡片即可尝试真实下载；完成后沿用原下载动画并进入本地。教学不自动下载第三方素材，可以稍后。")
        case .multiSelection: return String(localized: "Command + 点按选择多个项目；从空白处拖动可以框选。选中至少两张后自动继续。")
        case .lists: return String(localized: "把喜欢的壁纸整理成集合。点击侧栏的“+ 新建列表”，打开原有创建窗口；创建或取消关闭后自动继续。")
        case .advanced: return String(localized: "按需要启用高级功能。智能暂停可以在全屏、锁屏、睡眠或电源条件下减少资源消耗；本引导不会改变你的设置。")
        case .advancedDisplay: return String(localized: "点击一块显示器，继续查看已有的高级功能。教学不会自动改变桌面或保存参数。")
        case .advancedDynamic: return String(localized: "这是真实参数区：视频可调整速度与色彩，网页有自己的选项，场景显示作者开放的参数。内容随当前壁纸类型变化；修改先影响预览，应用由你决定。")
        case .advancedOverlays: return String(localized: "点击层叠按钮，查看粒子、桌面组件、时钟及音乐与歌词的现有入口。每个编辑器沿用自己的预览与保存流程；不需要现在启用。")
        case .advancedAutomation: return String(localized: "控制台上方可以选择壁纸列表轮播，也可设置早晨、傍晚等切换时段。先修改草稿，再点击应用才保存；教学不会开启轮播或计划。")
        case .advancedBookmarks: return String(localized: "点击当前壁纸选择框，查看“将当前选择存为书签…”入口。书签保存壁纸和显示器参数，之后可用于定时切换；无需现在创建。")
        case .advancedSettings: return String(localized: "点击左下角齿轮，进入真实设置窗口。接下来只带你认识入口，不改动已有设置。")
        case .advancedPlayback: return String(localized: "点击“播放”。这里设置智能暂停，以及视频和作者场景参数。全屏、锁屏、睡眠或电源条件下，可按你的设置减少资源消耗。")
        case .advancedWeb: return String(localized: "点击“网页”。这里管理网页网络访问、鼠标交互和已导入网页的参数。网络与交互开关保持现状。")
        case .advancedWeather: return String(localized: "点击“天气”。可以手动选城市，也可使用系统位置；天气响应让兼容的粒子跟随天气。教学不会申请位置或启用来源。")
        case .advancedMusic: return String(localized: "点击“音乐”。连接你使用的播放器后，音乐卡片与歌词读取曲目信息；系统音频响应另需明确授权。现有连接与开关保持原状。")
        case .advancedPerformance: return String(localized: "点击“性能”。自适应帧率可以在低电量、电池或温度条件下减少渲染负担。这里只查看，具体规则由你设置。")
        case .advancedShortcuts: return String(localized: "点击“快捷键”。可以为播放、切换壁纸、声音等已有操作配置组合键。教学不会录入或替换快捷键。")
        case .advancedBackup: return String(localized: "点击“通用”。这里可以导出或恢复已有配置的备份，也能重新播放新手引导。无需现在导出、恢复或重新开始。")
        case .completed: return String(localized: "可以开始使用 Kinetic 了。以后在设置 › 通用中，随时重新播放这段引导。")
        case .menuBar: return String(localized: "关掉这个窗口后，Kinetic 仍在屏幕右上角菜单栏的图标里运行：在那里查看当前壁纸、添加壁纸，或重新打开这个窗口。")
        }
    }

    var isInteraction: Bool {
        if isSettingsGuide { return true }
        return [Self.assets, .aerial, .local, .demoCard, .applyDemo, .displays, .playback, .audio,
                .toolbarDisplay, .contextMenu, .workshop, .workshopDownload, .multiSelection, .lists,
                .advancedDisplay, .advancedOverlays, .advancedBookmarks, .advancedSettings].contains(self)
    }
    var canContinue: Bool { !isInteraction }
    var isPermission: Bool { [.weatherPermission, .musicPermission, .spotifyPermission, .audioPermission].contains(self) }
    var isSettingsGuide: Bool { [.advancedPlayback, .advancedWeb, .advancedWeather, .advancedMusic, .advancedPerformance, .advancedShortcuts, .advancedBackup].contains(self) }
    /// 这一步介绍的设置（视频与场景参数、网页网络访问与参数、备份）在那一页的「高级」分组里：点进去时展开它。
    var revealsAdvancedSettings: Bool { [.advancedPlayback, .advancedWeb, .advancedBackup].contains(self) }
    var isAdvancedGuide: Bool { self == .advanced || [.advancedDisplay, .advancedDynamic, .advancedOverlays, .advancedAutomation, .advancedBookmarks, .advancedSettings].contains(self) || isSettingsGuide }
    // 用户要求（2026-12-10）：「稍后」只留在 Steam 登录、系统权限授权和下载（场景素材、创意工坊内容）这几步。
    var mayDefer: Bool { isPermission || [.assets, .steam, .workshopDownload].contains(self) }

    /// 用户要求（2026-12-10）：点灰色遮罩的空白处（不是气泡、高亮处或「跳过」）。
    /// 教用户按某个键的步骤由 Kinetic 替用户按下那个键；有「稍后」的步骤点空白处不前进。
    enum BlankClick: Equatable { case ignored, primary, press(OnboardingPressKind) }
    var blankClick: BlankClick {
        if mayDefer { return .ignored }
        switch self {
        case .aerial, .multiSelection: return .primary
        case .applyDemo: return .press(.doubleClick)
        case .contextMenu: return .press(.rightClick)
        default: return isInteraction ? .press(.click) : .primary
        }
    }
    /// 用户要求（2026-12-10）：这几步的气泡放在「跳过」正上方，与它左右居中。
    var guideSitsAboveSkip: Bool { [.toolbar, .playback, .audio, .toolbarDisplay].contains(self) }
}

enum OnboardingPressKind: Equatable { case click, doubleClick, rightClick }

/// A press Kinetic performs on the highlighted control, in the guide layer's coordinates.
struct OnboardingPress: Equatable {
    let kind: OnboardingPressKind
    let point: CGPoint
}

/// Completion is compatible with Module 20/56. A replay never clears it.
struct InteractiveOnboardingStore {
    static let progressKey = "Kinetic.InteractiveOnboarding.v1"
    private let defaults: UserDefaults
    private let libraryKey: String
    private let legacy: OnboardingStore
    init(defaults: UserDefaults = .standard, library: LibraryStorageLocation) {
        self.defaults = defaults; libraryKey = library.rootURL.standardizedFileURL.path
        legacy = OnboardingStore(defaults: defaults, library: library)
    }
    var isCompleted: Bool { legacy.isCompleted }
    var resumedStep: InteractiveOnboardingStep? {
        guard !isCompleted, let raw = record["step"] as? String else { return nil }
        return InteractiveOnboardingStep(rawValue: raw)
    }
    func migrateLegacyInstall(hasExistingContent: Bool, hasVisitedMainWindow: Bool) {
        // Never mistake the tutorial's own imported wallpaper for an old installation.
        if !isCompleted && resumedStep == nil && (hasExistingContent || hasVisitedMainWindow) { legacy.markCompleted() }
    }
    var demoID: UUID? { (record["demoID"] as? String).flatMap(UUID.init(uuidString:)) }
    private var record: [String: Any] { defaults.dictionary(forKey: Self.progressKey)?[libraryKey] as? [String: Any] ?? [:] }
    func save(step: InteractiveOnboardingStep, demoID: UUID?) {
        var all = defaults.dictionary(forKey: Self.progressKey) ?? [:]
        var value: [String: Any] = ["step": step.rawValue]
        if let demoID { value["demoID"] = demoID.uuidString }
        all[libraryKey] = value; defaults.set(all, forKey: Self.progressKey)
    }
    func finish() {
        legacy.markCompleted()
        var all = defaults.dictionary(forKey: Self.progressKey) ?? [:]
        all.removeValue(forKey: libraryKey); defaults.set(all, forKey: Self.progressKey)
    }
}

private struct OnboardingContextKey: EnvironmentKey { static let defaultValue: OnboardingCoordinator? = nil }
extension EnvironmentValues {
    var onboardingContext: OnboardingCoordinator? {
        get { self[OnboardingContextKey.self] }
        set { self[OnboardingContextKey.self] = newValue }
    }
}

struct OnboardingAnchorKey: PreferenceKey {
    static var defaultValue: [OnboardingTarget: Anchor<CGRect>] = [:]
    static func reduce(value: inout [OnboardingTarget: Anchor<CGRect>], nextValue: () -> [OnboardingTarget: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct OnboardingTargetModifier: ViewModifier {
    @Environment(\.onboardingContext) private var onboarding
    let target: OnboardingTarget
    @ViewBuilder func body(content: Content) -> some View {
        if let onboarding { OnboardingTargetAccess(content: content, target: target, coordinator: onboarding) }
        else { content.transformAnchorPreference(key: OnboardingAnchorKey.self, value: .bounds) { values, anchor in values[target] = anchor } }
    }
}
private struct OnboardingTargetAccess<Content: View>: View {
    let content: Content
    let target: OnboardingTarget
    @ObservedObject var coordinator: OnboardingCoordinator
    @AccessibilityFocusState private var targetFocused: Bool
    var body: some View {
        content.transformAnchorPreference(key: OnboardingAnchorKey.self, value: .bounds) { values, anchor in values[target] = anchor }
            .disabled(coordinator.blocks(target))
            .allowsHitTesting(!coordinator.blocks(target))
            .accessibilityHidden(coordinator.blocks(target))
            .accessibilitySortPriority(coordinator.spotlightTarget == target ? 100 : 0)
            .accessibilityFocused($targetFocused)
            .onChange(of: coordinator.step) { _ in targetFocused = coordinator.isPresented && coordinator.spotlightTarget == target }
    }
}

extension View {
    func onboardingTarget(_ target: OnboardingTarget) -> some View { modifier(OnboardingTargetModifier(target: target)) }
}
