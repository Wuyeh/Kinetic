import AppKit
import SwiftUI

/// 界面语言：跟随系统 / 简体中文 / English。
///
/// 选择保存在 Kinetic 自己的 `AppleLanguages` 偏好里（与“系统设置 › 通用 › 语言与地区 › 应用程序”
/// 为单个 App 指定语言用的是同一个键），系统在下次启动时按它载入本地化资源。
/// 这次运行里 Kinetic 自己的界面由 `LiveLanguage` 立刻换成所选语言，不需要退出；
/// 只有 macOS 提供的部分（顶部菜单栏、系统对话框）要到下次启动才变。
enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case simplifiedChinese = "zh-Hans"
    case english = "en"

    var id: String { rawValue }

    /// 两种语言的名称始终用各自的写法，看不懂当前界面语言的人也能找到。
    var title: String {
        switch self {
        case .system: return String(localized: "跟随系统")
        case .simplifiedChinese: return "简体中文"
        case .english: return "English"
        }
    }

    static let defaultsKey = "AppleLanguages"

    /// 由保存的语言列表还原选择；没有保存，或保存的不是这两种语言时视为跟随系统。
    static func preference(forOverride languages: [String]?) -> AppLanguage {
        guard let first = languages?.first?.lowercased() else { return .system }
        if first == "zh-hans" || first.hasPrefix("zh-hans-") || first == "zh-cn" || first == "zh" { return .simplifiedChinese }
        if first == "en" || first.hasPrefix("en-") { return .english }
        return .system
    }

    /// 这个选择实际显示的语言。跟随系统时：系统首选语言里有中文或英文就用它，其余语言显示英文。
    func resolved(systemLanguages: [String], available: [String] = Bundle.main.localizations) -> AppLanguage {
        if self != .system { return self }
        let match = Bundle.preferredLocalizations(from: available, forPreferences: systemLanguages).first
        return match == AppLanguage.simplifiedChinese.rawValue ? .simplifiedChinese : .english
    }

    /// 启动时系统为 Kinetic 载入的语言。顶部菜单栏和系统对话框在这次运行里一直是它。
    static let launch: AppLanguage =
        Bundle.main.preferredLocalizations.first == AppLanguage.simplifiedChinese.rawValue ? .simplifiedChinese : .english

    /// 当前界面语言：启动时等于 `launch`，在设置里换语言后立刻改变。
    static var active: AppLanguage { LiveLanguage.current.language }

    /// 界面与日期使用的区域：中文保持原来固定的 zh-Hans；英文跟随系统的地区格式。
    static var locale: Locale { LiveLanguage.current.interfaceLocale }

    /// 日期等带文字的格式使用的区域：没有在运行中换过语言时就是系统当前的区域（和原来一样），换过之后按当前界面语言。
    static var formatLocale: Locale { LiveLanguage.current.stringLocale ?? .autoupdatingCurrent }

    /// 向外部服务请求内容时使用的语言代码（"zh" / "en"）。
    static var serviceLanguageCode: String { active == .simplifiedChinese ? "zh" : "en" }

    // MARK: - 保存

    /// 用户保存的选择。
    static func stored(defaults: UserDefaults = .standard,
                       domain: String? = Bundle.main.bundleIdentifier) -> AppLanguage {
        guard let domain else { return .system }
        return preference(forOverride: defaults.persistentDomain(forName: domain)?[defaultsKey] as? [String])
    }

    static func store(_ language: AppLanguage, defaults: UserDefaults = .standard) {
        if language == .system { defaults.removeObject(forKey: defaultsKey) }
        else { defaults.set([language.rawValue], forKey: defaultsKey) }
    }

    /// 系统（不含 Kinetic 自己的覆盖）的首选语言列表。
    static func systemLanguages() -> [String] {
        let value = CFPreferencesCopyValue(defaultsKey as CFString, kCFPreferencesAnyApplication,
                                           kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return value as? [String] ?? []
    }
}

/// 退出并重新打开同一份 Kinetic；等当前进程完全退出后才打开，避免两份同时运行。
@MainActor
enum AppRelauncher {
    private static var waiter: (process: Process, input: Pipe)?

    /// 成功安排重新打开后退出并返回 true；无法安排时不退出，返回 false。
    @discardableResult
    static func relaunch(bundlePath: String = Bundle.main.bundlePath) -> Bool {
        let process = Process()
        let input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // 标准输入只有当前进程持有写入端：进程退出后 cat 读到结尾，再打开原来这一份 App。
        process.arguments = ["-c", "/bin/cat >/dev/null; /bin/sleep 0.4; /usr/bin/open -n \"$1\"", "sh", bundlePath]
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        waiter = (process, input)
        NSApp.terminate(nil)
        return true
    }
}

/// 设置 › 通用：语言。
@MainActor
struct LanguageSettingsSection: View {
    @State private var selection = AppLanguage.stored()

    /// 所选语言与启动时的不同：顶部菜单栏和系统对话框还是启动时的语言，下次启动才会变。
    private var systemPartsLag: Bool {
        selection.resolved(systemLanguages: AppLanguage.systemLanguages()) != AppLanguage.launch
    }

    var body: some View {
        HStack(spacing: 12) {
            Label("语言", systemImage: "globe")
            Spacer(minLength: 12)
            Picker(selection: Binding(get: { selection }, set: choose)) {
                ForEach(AppLanguage.allCases) { Text(verbatim: $0.title).tag($0) }
            } label: {
                Label("语言", systemImage: "globe")
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
        }
        if systemPartsLag {
            HStack(spacing: 10) {
                Text("顶部菜单栏和系统对话框会在下次启动 Kinetic 后切换。").foregroundStyle(.secondary)
                Button("立即重新启动", action: relaunch).kineticGlassButton()
            }
        }
    }

    private func choose(_ language: AppLanguage) {
        guard language != selection else { return }
        AppLanguage.store(language)
        selection = language
        // 立刻生效：Kinetic 自己的窗口、菜单栏面板和桌面小组件按新语言重画。
        AppLanguageState.shared.apply(language.resolved(systemLanguages: AppLanguage.systemLanguages()))
    }

    private func relaunch() {
        if !AppRelauncher.relaunch() {
            SetupPrompts.inform(title: String(localized: "无法自动重新启动"),
                                message: String(localized: "请退出 Kinetic 后再手动打开。"))
        }
    }
}
