import AppKit
import SwiftUI
import os

/// 运行中切换界面语言（不退出 Kinetic）。
///
/// 系统只在启动时为 App 选一次语言。这里另外记一份“当前界面语言”：启动时就是系统选的那一种，
/// 在设置里换语言后立刻改掉。Kinetic 自己画的界面都按它取文字：
/// - SwiftUI 的 `Text("…")`、`Button("…")` 等：窗口根视图用 `followingAppLanguage()` 把环境里的区域设为当前语言；
/// - `String(localized:)` 与 `NSLocalizedString`：本文件末尾的同名入口改从当前语言的 `.lproj` 取。
///
/// 由 macOS 提供的部分只认启动时的语言，下次启动才会变：顶部菜单栏、打开与保存面板、权限提示、更新对话框。
enum LiveLanguage {
    struct Snapshot {
        /// 当前界面语言（只会是简体中文或英文）。
        let language: AppLanguage
        /// 取文字用的资源包。与启动语言相同时为 nil：走系统原来的路径，结果与从未切换时完全一样。
        let bundle: Bundle?
        /// SwiftUI 环境与日期格式使用的区域。
        let interfaceLocale: Locale
        /// 文字里的插值与单复数使用的区域。与启动语言相同时为 nil（按进程自己的区域，和原来一样）。
        let stringLocale: Locale?
    }

    private static let storage = OSAllocatedUnfairLock<Snapshot>(uncheckedState: snapshot(for: AppLanguage.launch))

    /// 任何线程都可以读（后台任务生成的提示文字也要按当前语言取）。
    static var current: Snapshot { storage.withLockUnchecked { $0 } }

    /// 改变当前界面语言。只改取文字的来源；让已经显示的界面重画由 `AppLanguageState` 负责。
    static func use(_ language: AppLanguage) {
        let next = snapshot(for: language)
        storage.withLockUnchecked { $0 = next }
    }

    /// `language` 对应的取文字方式。与启动语言相同，或找不到该语言的资源时，保持启动语言。
    static func snapshot(for language: AppLanguage, launch: AppLanguage = AppLanguage.launch,
                         main: Bundle = .main) -> Snapshot {
        let chinese = Locale(identifier: AppLanguage.simplifiedChinese.rawValue)
        let wanted: AppLanguage = language == .simplifiedChinese ? .simplifiedChinese : .english
        guard wanted != launch,
              let path = main.path(forResource: wanted.rawValue, ofType: "lproj"),
              let bundle = Bundle(path: path) else {
            // 中文保持原来固定的 zh-Hans；英文跟随系统的地区格式。
            return Snapshot(language: launch, bundle: nil,
                            interfaceLocale: launch == .simplifiedChinese ? chinese : .current, stringLocale: nil)
        }
        let locale = wanted == .simplifiedChinese ? chinese : english(keepingFormatsOf: .current)
        return Snapshot(language: wanted, bundle: bundle, interfaceLocale: locale, stringLocale: locale)
    }

    /// 英文界面 + 用户原来的地区与格式偏好，与以英文启动时系统给出的区域一致（例如 en_CN）。
    static func english(keepingFormatsOf locale: Locale) -> Locale {
        var components = Locale.Components(locale: locale)
        components.languageComponents = Locale.Language.Components(
            languageCode: .english, script: nil, region: components.languageComponents.region)
        return Locale(components: components)
    }
}

extension AppLanguage {
    /// 界面语言在运行中改变之后发出（主线程）。
    static let didChangeNotification = Notification.Name("Kinetic.AppLanguage.didChange")

    /// 按数量区分单复数的文字所在的表（`Plurals.xcstrings`）。
    ///
    /// 这些条目不能放进 `Localizable.xcstrings`：一个表里只要有按数量变化的条目，Xcode 就会为英文多生成一份
    /// `.stringsdict`；系统在这种情况下按指定语言取文字时找不到同一个表里的普通条目，
    /// 于是以中文启动后切到英文，SwiftUI 的 `Text("…")` 全都显示成键本身。分成两个表就没有这个问题。
    static let pluralTable = "Plurals"

    /// 带数量的文字（`Plurals.xcstrings` 里按数量区分单复数的条目）。
    ///
    /// `String(format:)` 默认按进程启动时的语言选单复数；语言在运行中换过之后改按当前语言选。
    /// 键不在 `Plurals` 表里时按普通文字取，所以带参数的普通条目也可以用它。
    static func counted(_ key: String, _ arguments: CVarArg...) -> String {
        counted(key, arguments: arguments)
    }

    static func counted(_ key: String, arguments: [CVarArg]) -> String {
        let live = LiveLanguage.current
        // 找不到时返回一个不可能是译文的标记，再退回普通表。
        let missing = "\u{1}"
        var format = (live.bundle ?? .main).localizedString(forKey: key, value: missing, table: pluralTable)
        if format == missing { format = NSLocalizedString(key, comment: "") }
        return String(format: format, locale: live.stringLocale, arguments: arguments)
    }
}

/// 当前界面语言的可观察状态：界面据此重画。
@MainActor
final class AppLanguageState: ObservableObject {
    static let shared = AppLanguageState()

    /// 当前界面语言（简体中文或英文）。
    @Published private(set) var current = AppLanguage.active

    private var titledWindows: [(window: () -> NSWindow?, title: () -> String)] = []

    /// 立刻把 Kinetic 自己的界面换成这种语言。`language` 应是已经解析过的简体中文或英文。
    func apply(_ language: AppLanguage) {
        LiveLanguage.use(language)
        let applied = AppLanguage.active
        guard applied != current else { return }
        current = applied
        titledWindows.removeAll { $0.window() == nil }
        for entry in titledWindows { entry.window()?.title = entry.title() }
        NotificationCenter.default.post(name: AppLanguage.didChangeNotification, object: nil)
    }

    fileprivate func keepTitle(of window: NSWindow, _ title: @escaping () -> String) {
        titledWindows.removeAll { $0.window() == nil || $0.window() === window }
        titledWindows.append((window: { [weak window] in window }, title: title))
    }
}

extension NSWindow {
    /// 设置标题；界面语言切换后按新语言再取一次（窗口释放后自动失效）。
    @MainActor
    func setLocalizedTitle(_ title: @escaping () -> String) {
        self.title = title()
        AppLanguageState.shared.keepTitle(of: self, title)
    }

    /// 用翻译目录里的键设置标题；界面语言切换后自动换成新语言。
    @MainActor
    func setLocalizedTitle(key: String) {
        setLocalizedTitle { NSLocalizedString(key, comment: "") }
    }
}

private struct FollowsAppLanguage: ViewModifier {
    @ObservedObject private var state = AppLanguageState.shared
    let rebuilds: Bool

    func body(content: Content) -> some View {
        content
            .environment(\.locale, AppLanguage.locale)
            .id(rebuilds ? state.current.rawValue : "")
    }
}

extension View {
    /// 窗口根视图用：界面文字跟随当前语言。
    ///
    /// 语言切换时整棵视图按新语言重建一次，这样视图里用 `String(localized:)`、`NSLocalizedString`
    /// 算出来的文字也会重新取。重建会丢掉其中的临时状态；需要保留状态的视图传 `rebuilds: false`，
    /// 自己观察 `AppLanguageState.shared` 并对内容使用 `.id(…)`（主窗口这样做）。
    func followingAppLanguage(rebuilds: Bool = true) -> some View {
        modifier(FollowsAppLanguage(rebuilds: rebuilds))
    }
}

// MARK: - 按当前界面语言取文字
//
// 下面两个与 Foundation 同名的入口只在 Kinetic 主程序里生效（参数更少，编译器优先选它们），
// 所以现有的 `String(localized: "…")` 和 `NSLocalizedString("…", comment: "")` 不用逐处改写。
// 语言没有在运行中换过时，它们与 Foundation 原来的行为完全相同。

extension String {
    init(localized value: String.LocalizationValue) {
        let live = LiveLanguage.current
        self.init(localized: value, table: nil, bundle: live.bundle, locale: live.stringLocale ?? .current, comment: nil)
    }
}

func NSLocalizedString(_ key: String, comment: String) -> String {
    (LiveLanguage.current.bundle ?? .main).localizedString(forKey: key, value: "", table: nil)
}
