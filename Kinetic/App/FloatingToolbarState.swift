import Foundation

/// Kinetic 1.0 Module 23 — Floating Toolbar（规格 4、37：＋ / 播放暂停 / 声音；R2 已移除 Info / Inspector 入口）。
///
/// 工具条的播放 / 暂停、停止与声音作用于**全部显示器**，与菜单栏的全局控制一致（DECISIONS：不带范围的
/// 暂停 / 继续 / 停止 / 重新启用作用于全部显示器）。因此工具条的状态由全部显示器会话的汇总
/// `RuntimeSummary` 得出，而不是只看主显示器。只有一台显示器时，结果与 v0.1 单显示器工具条完全相同。
struct FloatingToolbarState: Equatable {
    /// 播放 / 暂停按钮按下时做什么。
    enum PlaybackAction: Equatable {
        /// 至少一台显示器正在播放：暂停全部。
        case pauseAll
        /// 没有显示器在播放，至少一台是手动暂停：继续全部。
        case resumeAll
        /// 全部显示器都已停止，且至少一台停止前的壁纸还在资料库中：重新启用全部。
        case reenableAll
        /// 按钮不可用（准备中、智能暂停、失败、没有壁纸，或可重新启用的壁纸已被删除）。
        case none
    }

    /// 工具条中间「正在使用」的内容。
    enum NowPlaying: Equatable {
        /// 所有正在显示壁纸的显示器都显示这一张。`display` 是第一台显示它的显示器。
        case wallpaper(Wallpaper.ID, display: DisplayID)
        /// 多台显示器显示不同的壁纸。
        case multiple(displayCount: Int)
    }

    let playbackAction: PlaybackAction
    /// 按钮图标：只有「暂停全部」时显示暂停图标，其余显示播放图标。
    var showsPauseSymbol: Bool { playbackAction == .pauseAll }
    var canTogglePlayback: Bool { playbackAction != .none }
    /// 按钮的帮助文字（本地化键）。
    let playbackHelpKey: String
    /// 至少一台显示器有壁纸在显示或准备中、且没有停止。
    let canStop: Bool
    let nowPlaying: NowPlaying?

    init(summary: RuntimeSummary, isInLibrary: (Wallpaper.ID) -> Bool) {
        let states = summary.displays.map(\.runtime)
        let playback = Set(states.map(\.playbackState))

        if playback.contains(.playing) {
            playbackAction = .pauseAll
            playbackHelpKey = "shell.toolbar.pause"
        } else if playback.contains(.manualPaused) {
            playbackAction = .resumeAll
            playbackHelpKey = "shell.toolbar.resume"
        } else if playback.contains(.smartPaused) {
            // 智能暂停由系统条件决定，工具条不能强行继续（与 v0.1 一致）。
            playbackAction = .none
            playbackHelpKey = "shell.toolbar.resume"
        } else if !playback.isEmpty, playback.isSubset(of: [.stopped, .noWallpaper]), playback.contains(.stopped) {
            let canReenable = states.contains { state in
                state.playbackState == .stopped && state.lastActiveWallpaperID.map(isInLibrary) == true
            }
            playbackAction = canReenable ? .reenableAll : .none
            playbackHelpKey = "shell.toolbar.reenable"
        } else {
            playbackAction = .none
            playbackHelpKey = "shell.toolbar.play"
        }

        canStop = states.contains { state in
            state.playbackState != .stopped && (state.activeWallpaperID != nil || state.preparingWallpaperID != nil)
        }

        let showing = summary.displays.filter {
            $0.runtime.playbackState != .stopped && $0.runtime.activeWallpaperID != nil
        }
        let distinct = Set(showing.compactMap(\.runtime.activeWallpaperID))
        if let first = showing.first, let id = first.runtime.activeWallpaperID, distinct.count == 1 {
            nowPlaying = .wallpaper(id, display: first.displayID)
        } else if distinct.count > 1 {
            nowPlaying = .multiple(displayCount: showing.count)
        } else {
            nowPlaying = nil
        }
    }

    /// R4：Floating Bar 只控制一台显示器（controlledDisplayID）。规则与汇总相同，只是只看这一台的会话；
    /// 只有一台显示器时与汇总结果完全相同。
    init(display: DisplayRuntimeState?, isInLibrary: (Wallpaper.ID) -> Bool) {
        self.init(summary: RuntimeSummary(displays: display.map { [$0] } ?? []), isInLibrary: isInLibrary)
    }

    /// 执行播放 / 暂停按钮的动作，只作用于一台显示器。
    @MainActor
    static func perform(_ action: PlaybackAction, on runtime: WallpaperRuntimeManager, display: DisplayID,
                        isInLibrary: (Wallpaper.ID) -> Bool) {
        switch action {
        case .pauseAll: runtime.pause(.display(display))
        case .resumeAll: runtime.resume(.display(display))
        case .reenableAll: runtime.reenable(.display(display), isInLibrary: isInLibrary)
        case .none: break
        }
    }

    /// 执行播放 / 暂停按钮的动作；作用于所有显示器。
    /// 重新启用只针对停止前的壁纸仍在资料库中的显示器：壁纸被删除的显示器保持停止，不会重新播放已删除的内容。
    @MainActor
    static func perform(_ action: PlaybackAction, on runtime: WallpaperRuntimeManager,
                        isInLibrary: (Wallpaper.ID) -> Bool) {
        switch action {
        case .pauseAll: runtime.pause(.allDisplays)
        case .resumeAll: runtime.resume(.allDisplays)
        case .reenableAll:
            for display in runtime.summary.displays
            where display.runtime.playbackState == .stopped
                && display.runtime.lastActiveWallpaperID.map(isInLibrary) == true {
                runtime.reenable(.display(display.displayID))
            }
        case .none: break
        }
    }
}

/// 菜单栏「添加壁纸」菜单的项目（规格 2：本地 = File Picker / Finder 导入；Steam 内容来自 Steam 在线商店页面）。
/// 原来也是工具条「＋」菜单的项目；用户要求（2026-12-10）工具条去掉了「＋」。
enum FloatingToolbarAddItem: CaseIterable, Equatable {
    /// 从 Mac 导入视频（File Picker）。
    case importVideo
    /// 导入网页壁纸文件夹。
    case importWebFolder
    /// 前往 Steam 创意工坊页面（在线商店，Module 14）；不在这里下载或导入。
    case openSteamWorkshop

    var titleKey: String {
        switch self {
        case .importVideo: return "shell.toolbar.importMac"
        case .importWebFolder: return "shell.toolbar.importWeb"
        case .openSteamWorkshop: return "shell.toolbar.openSteam"
        }
    }
}

/// Floating Bar 右侧的帧率按钮（用户要求 2026-12-10，替换原来的声音按钮位置）：显示受控显示器上正在播放的视频或场景的
/// 「目标帧率」，菜单里的选项与显示器页的「目标帧率」相同，选了马上应用。网页壁纸没有这个设置。
struct FloatingBarFrameRate: Equatable {
    enum Availability: Equatable {
        /// 受控显示器上没有壁纸。
        case noWallpaper
        /// 网页壁纸：帧率由网页自己决定，没有目标帧率设置。
        case web
        case video(VideoPlaybackOptions.FrameRate)
        case scene(VideoPlaybackOptions.FrameRate)
    }
    let availability: Availability
    /// 受控显示器的最高刷新率；比它高的选项变灰（用户要求 2026-12-10）。nil 为不知道，全部可选。
    let displayMaximumFramesPerSecond: Int?

    init(wallpaperType: WallpaperType?, appliedFrameRate: VideoPlaybackOptions.FrameRate?,
         displayMaximumFramesPerSecond: Int? = nil) {
        self.displayMaximumFramesPerSecond = displayMaximumFramesPerSecond
        switch wallpaperType {
        case nil: availability = .noWallpaper
        case .video?: availability = .video(appliedFrameRate ?? .source)
        case .scene?: availability = .scene(appliedFrameRate ?? .sceneDefault)
        case .web?: availability = .web
        }
    }

    /// 视频多一个「跟随源视频」；场景 24–120 fps，默认 30。
    var options: [VideoPlaybackOptions.FrameRate] {
        switch availability {
        case .video: return VideoPlaybackOptions.FrameRate.allCases
        case .scene: return VideoPlaybackOptions.FrameRate.sceneOptions
        case .noWallpaper, .web: return []
        }
    }
    var current: VideoPlaybackOptions.FrameRate? {
        switch availability {
        case .video(let rate), .scene(let rate): return rate
        case .noWallpaper, .web: return nil
        }
    }
    var isEnabled: Bool { current != nil }
    /// 这块显示器显示得出来的帧率；正在用的更高值照样列出，只是变灰。
    func isSelectable(_ rate: VideoPlaybackOptions.FrameRate) -> Bool {
        !rate.exceeds(displayMaximum: displayMaximumFramesPerSecond)
    }
    /// 有选项变灰时，菜单最后一行说明原因：「此显示器最高 60 Hz」。
    var displayNote: String? { FrameRateDisplayNote.text(displayMaximum: displayMaximumFramesPerSecond, options: options) }

    /// 按钮上的文字：「24 fps」这样的数字；跟随源视频时是简短的「源帧率」，不可用时显示「fps」。
    var label: String {
        switch current {
        case .source?: return String(localized: "floatingBar.frameRate.source")
        case let rate?: return Self.fpsText(rate)
        case nil: return "fps"
        }
    }

    /// 菜单项：与显示器页「目标帧率」的选项文字相同。
    static func title(_ rate: VideoPlaybackOptions.FrameRate) -> String {
        rate == .source ? String(localized: "跟随源视频") : fpsText(rate)
    }

    var help: String {
        switch availability {
        case .noWallpaper: return String(localized: "floatingBar.info.empty")
        case .web: return String(localized: "floatingBar.frameRate.webUnsupported")
        case .video(let rate), .scene(let rate):
            return String(format: String(localized: "floatingBar.frameRate.help"), Self.title(rate))
        }
    }

    private static func fpsText(_ rate: VideoPlaybackOptions.FrameRate) -> String { "\(rate.rawValue) fps" }
}

/// Floating Bar 和显示器页共用：有帧率选项高于显示器的最高刷新率时，说明「此显示器最高 60 Hz」。
enum FrameRateDisplayNote {
    static func text(displayMaximum: Int?, options: [VideoPlaybackOptions.FrameRate]) -> String? {
        guard let displayMaximum, options.contains(where: { $0.exceeds(displayMaximum: displayMaximum) }) else { return nil }
        return String(format: String(localized: "frameRate.displayMaximum"), displayMaximum)
    }
}

/// R4 第 10–12 节：Floating Bar 当前控制哪一台显示器（controlledDisplayID）。只是工具条的控制对象，
/// 不更换壁纸、不 Crossfade、不修改显示器分配。
struct FloatingBarDisplayControl: Equatable {
    private(set) var controlledDisplayID: DisplayID?

    /// 显示器列表变化时调用（第一项是系统主屏）。没有受控显示器时控制主屏；受控显示器断开时改为控制主屏，
    /// 并返回主屏（用于轻量提示）。原显示器重连后不抢回控制权。
    @discardableResult
    mutating func synchronize(displayIDs: [DisplayID]) -> DisplayID? {
        guard let main = displayIDs.first else {
            controlledDisplayID = nil
            return nil
        }
        guard let current = controlledDisplayID else {
            controlledDisplayID = main
            return nil
        }
        guard !displayIDs.contains(current) else { return nil }
        controlledDisplayID = main
        return main
    }

    /// 用户在 Display Bubble 中选择；只接受仍连接的显示器。
    @discardableResult
    mutating func select(_ display: DisplayID, displayIDs: [DisplayID]) -> Bool {
        guard displayIDs.contains(display) else { return false }
        controlledDisplayID = display
        return true
    }
}

/// 用户要求（2026-12-10）：点 Floating Bar 中间的海报和壁纸名称，在工具条上方弹出受控显示器的显示器控制页。
/// 主窗口已经显示这台显示器的页面时不弹（页面就在眼前）；新手引导进行中也不弹。
enum FloatingBarDisplayPopover {
    /// 弹出窗的内容尺寸：左边约 550 × 345 的实时预览，右边 240 宽的控制栏，上面是标题、叠加层按钮和壁纸选择。
    static let size = CGSize(width: 820, height: 540)
    static let padding: CGFloat = 16

    static func canOpen(controlledDisplayID: DisplayID?, mainWindowDisplayID: DisplayID?,
                        hasEditor: Bool, isOnboarding: Bool) -> Bool {
        guard let controlledDisplayID, hasEditor, !isOnboarding else { return false }
        return controlledDisplayID != mainWindowDisplayID
    }
}
