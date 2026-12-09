import Foundation
import os

/// 小组件的界面语言跟随 Kinetic 里选的语言（App 写在共享文件里）；没有共享文件时跟随系统。
///
/// 共用的显示代码用 `NSLocalizedString` 取文字，本文件末尾的同名入口改从所选语言的 `.lproj` 取，
/// 与 App 里 `LiveLanguage` 的做法一样。
enum WidgetLanguage {
    struct Snapshot {
        let code: String
        let bundle: Bundle
        let locale: Locale
    }

    private static let storage = OSAllocatedUnfairLock<Snapshot>(uncheckedState: snapshot(for: nil))

    static var current: Snapshot { storage.withLockUnchecked { $0 } }

    /// 每次生成小组件内容前按共享文件里的语言更新一次。
    static func use(_ code: String?) {
        let next = snapshot(for: code)
        storage.withLockUnchecked { $0 = next }
    }

    static func snapshot(for code: String?, main: Bundle = .main) -> Snapshot {
        let wanted: String
        if let code, SystemWidgetShare.languages.contains(code) { wanted = code }
        else { wanted = main.preferredLocalizations.first == "zh-Hans" ? "zh-Hans" : "en" }
        let bundle = main.path(forResource: wanted, ofType: "lproj").flatMap(Bundle.init(path:)) ?? main
        return Snapshot(code: wanted, bundle: bundle, locale: wanted == "zh-Hans" ? Locale(identifier: "zh-Hans") : english())
    }

    /// 英文界面 + 系统原来的地区格式，与 App 以英文显示时一致。
    private static func english() -> Locale {
        var components = Locale.Components(locale: .current)
        components.languageComponents = Locale.Language.Components(
            languageCode: .english, script: nil, region: components.languageComponents.region)
        return Locale(components: components)
    }
}

/// 共用的天气显示与请求代码需要的那部分 `AppLanguage`（App 里的完整版本不编进小组件）。
enum AppLanguage {
    static var formatLocale: Locale { WidgetLanguage.current.locale }
    static var serviceLanguageCode: String { WidgetLanguage.current.code == "zh-Hans" ? "zh" : "en" }
}

/// 按小组件当前语言取文字（优先于 Foundation 的同名函数）。
func NSLocalizedString(_ key: String, comment: String) -> String {
    WidgetLanguage.current.bundle.localizedString(forKey: key, value: "", table: nil)
}
