import SwiftUI
import XCTest
@testable import Kinetic

final class AppLanguageTests: XCTestCase {
    /// 切换过语言的测试结束后回到启动语言，不影响其他测试。
    override func tearDown() async throws {
        await MainActor.run { AppLanguageState.shared.apply(AppLanguage.launch) }
    }

    func testStoredOverrideMapsToLanguageChoice() {
        XCTAssertEqual(AppLanguage.preference(forOverride: nil), .system)
        XCTAssertEqual(AppLanguage.preference(forOverride: []), .system)
        XCTAssertEqual(AppLanguage.preference(forOverride: ["zh-Hans"]), .simplifiedChinese)
        XCTAssertEqual(AppLanguage.preference(forOverride: ["zh-Hans-CN", "en"]), .simplifiedChinese)
        XCTAssertEqual(AppLanguage.preference(forOverride: ["en"]), .english)
        XCTAssertEqual(AppLanguage.preference(forOverride: ["en-GB"]), .english)
        XCTAssertEqual(AppLanguage.preference(forOverride: ["de-DE"]), .system)
    }

    func testStoringWritesAndClearsOnlyTheLanguageOverride() throws {
        let name = "AppLanguageTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: "other")

        AppLanguage.store(.english, defaults: defaults)
        XCTAssertEqual(defaults.persistentDomain(forName: name)?[AppLanguage.defaultsKey] as? [String], ["en"])
        XCTAssertEqual(AppLanguage.stored(defaults: defaults, domain: name), .english)

        AppLanguage.store(.simplifiedChinese, defaults: defaults)
        XCTAssertEqual(AppLanguage.stored(defaults: defaults, domain: name), .simplifiedChinese)

        AppLanguage.store(.system, defaults: defaults)
        XCTAssertNil(defaults.persistentDomain(forName: name)?[AppLanguage.defaultsKey])
        XCTAssertEqual(AppLanguage.stored(defaults: defaults, domain: name), .system)
        XCTAssertEqual(defaults.persistentDomain(forName: name)?["other"] as? Bool, true)
    }

    func testFollowingSystemUsesChineseOrEnglishAndFallsBackToEnglish() {
        let available = ["zh-Hans", "en"]
        XCTAssertEqual(AppLanguage.system.resolved(systemLanguages: ["zh-Hans-DE", "de-DE"], available: available), .simplifiedChinese)
        XCTAssertEqual(AppLanguage.system.resolved(systemLanguages: ["en-GB", "zh-Hans-CN"], available: available), .english)
        XCTAssertEqual(AppLanguage.system.resolved(systemLanguages: ["de-DE"], available: available), .english)
        XCTAssertEqual(AppLanguage.system.resolved(systemLanguages: [], available: available), .english)
        XCTAssertEqual(AppLanguage.english.resolved(systemLanguages: ["zh-Hans-CN"], available: available), .english)
        XCTAssertEqual(AppLanguage.simplifiedChinese.resolved(systemLanguages: ["en-US"], available: available), .simplifiedChinese)
    }

    func testLanguageNamesAreShownInTheirOwnLanguage() {
        XCTAssertEqual(AppLanguage.simplifiedChinese.title, "简体中文")
        XCTAssertEqual(AppLanguage.english.title, "English")
    }

    /// 字符串目录里的每一条都要有英文；占位符的数量和类型要与中文一致。
    func testEveryCatalogStringHasEnglishWithMatchingPlaceholders() throws {
        var chinese = try table("Localizable", "strings", "zh-Hans")
        var english = try table("Localizable", "strings", "en")
        let countedChinese = try table("Plurals", "strings", "zh-Hans")
        let plurals = try table("Plurals", "stringsdict", "en")
        XCTAssertGreaterThan(chinese.count, 1_000)
        XCTAssertEqual(Set(countedChinese.keys), Set(plurals.keys))
        XCTAssertTrue(Set(countedChinese.keys).isDisjoint(with: chinese.keys))
        chinese.merge(countedChinese) { first, _ in first }
        for (key, value) in plurals {
            let rule = try XCTUnwrap(value as? [String: Any], key)
            var format = try XCTUnwrap(rule["NSStringLocalizedFormatKey"] as? String, key)
            for (name, variable) in rule {
                guard let variable = variable as? [String: Any], let other = variable["other"] as? String else { continue }
                XCTAssertNotNil(variable["one"], key)
                format = format.replacingOccurrences(of: "%#@\(name)@", with: other)
                for position in 1...4 { format = format.replacingOccurrences(of: "%\(position)$#@\(name)@", with: other) }
            }
            english[key] = format
        }
        var problems: [String] = []
        for (key, value) in chinese {
            guard let source = value as? String else { continue }
            guard let translated = english[key] as? String, !translated.isEmpty else { problems.append("缺少英文：\(key)"); continue }
            if placeholders(source) != placeholders(translated) { problems.append("占位符不一致：\(key)") }
        }
        XCTAssertEqual(problems.sorted(), [])
    }

    /// 按数量区分单复数的条目只能放在 Plurals 表里。Localizable 表一旦带上 `.stringsdict`，
    /// 以中文启动后切到英文时，系统按指定语言取不到这个表里的普通文字，界面会显示成键本身。
    func testOrdinaryStringsTableHasNoPluralRules() {
        for language in ["zh-Hans", "en"] {
            XCTAssertNil(Bundle.main.url(forResource: "Localizable", withExtension: "stringsdict", subdirectory: nil,
                                         localization: language), language)
        }
    }

    func testPermissionPromptsAreTranslated() throws {
        let chinese = try table("InfoPlist", "strings", "zh-Hans")
        let english = try table("InfoPlist", "strings", "en")
        XCTAssertEqual(Set(chinese.keys), Set(english.keys))
        for key in ["NSAppleEventsUsageDescription", "NSLocationUsageDescription", "NSLocationWhenInUseUsageDescription"] {
            XCTAssertFalse((english[key] as? String ?? "").isEmpty, key)
            XCTAssertNotEqual(english[key] as? String, chinese[key] as? String, key)
        }
    }

    // MARK: - 不退出切换语言（测试宿主以简体中文启动，见 Kinetic.xcscheme）

    @MainActor
    func testSwitchingLanguageChangesLookedUpTextAtOnceAndBack() throws {
        try XCTSkipUnless(AppLanguage.launch == .simplifiedChinese, "测试宿主应以简体中文启动")
        let chinese = try table("Localizable", "strings", "zh-Hans")
        let english = try table("Localizable", "strings", "en")
        XCTAssertEqual(AppLanguage.active, .simplifiedChinese)
        XCTAssertNil(LiveLanguage.current.bundle, "没有切换时走系统原来的取文字路径")
        XCTAssertEqual(String(localized: "跟随系统"), "跟随系统")
        XCTAssertEqual(NSLocalizedString("music.title", comment: ""), chinese["music.title"] as? String)

        AppLanguageState.shared.apply(.english)
        XCTAssertEqual(AppLanguage.active, .english)
        XCTAssertEqual(AppLanguageState.shared.current, .english)
        XCTAssertEqual(String(localized: "跟随系统"), english["跟随系统"] as? String)
        XCTAssertEqual(NSLocalizedString("music.title", comment: ""), english["music.title"] as? String)
        XCTAssertNotEqual(english["music.title"] as? String, chinese["music.title"] as? String)
        XCTAssertEqual(AppLanguage.locale.language.languageCode, .english)
        XCTAssertEqual(AppLanguage.serviceLanguageCode, "en")
        XCTAssertEqual(AppLanguage.system.title, english["跟随系统"] as? String)

        AppLanguageState.shared.apply(.simplifiedChinese)
        XCTAssertEqual(AppLanguage.active, .simplifiedChinese)
        XCTAssertNil(LiveLanguage.current.bundle)
        XCTAssertEqual(String(localized: "跟随系统"), "跟随系统")
        XCTAssertEqual(NSLocalizedString("music.title", comment: ""), chinese["music.title"] as? String)
        XCTAssertEqual(AppLanguage.locale.identifier, "zh-Hans")
        XCTAssertEqual(AppLanguage.serviceLanguageCode, "zh")
    }

    @MainActor
    func testCountsUseEnglishSingularAndPluralAfterSwitching() throws {
        try XCTSkipUnless(AppLanguage.launch == .simplifiedChinese, "测试宿主应以简体中文启动")
        XCTAssertEqual(AppLanguage.counted("menu.displays.playing", 1), "1 个显示器正在播放")
        AppLanguageState.shared.apply(.english)
        XCTAssertEqual(AppLanguage.counted("menu.displays.playing", 1), "1 display playing")
        XCTAssertEqual(AppLanguage.counted("menu.displays.playing", 2), "2 displays playing")
        XCTAssertEqual(AppLanguage.counted("drop.itemCount", 1), "1 item")
        XCTAssertEqual(AppLanguage.counted("drop.itemCount", 3), "3 items")
        XCTAssertTrue(AppLanguage.counted("其中 %lld 台显示器现在没有连接，将跳过。", 1).hasPrefix("1 display in"))
        XCTAssertTrue(AppLanguage.counted("其中 %lld 台显示器现在没有连接，将跳过。", 2).hasPrefix("2 displays in"))
        // 不在 Plurals 表里的普通条目也能用同一个入口。
        XCTAssertEqual(AppLanguage.counted("displayCrop.title", "Studio"),
                       String(format: NSLocalizedString("displayCrop.title", comment: ""), "Studio"))
        AppLanguageState.shared.apply(.simplifiedChinese)
        XCTAssertEqual(AppLanguage.counted("drop.itemCount", 3), "3 个项目")
    }

    func testEnglishLocaleKeepsTheUsersRegion() {
        XCTAssertEqual(LiveLanguage.english(keepingFormatsOf: Locale(identifier: "zh_CN")).identifier, "en_CN")
        XCTAssertEqual(LiveLanguage.english(keepingFormatsOf: Locale(identifier: "zh-Hans_DE")).identifier, "en_DE")
        let same = LiveLanguage.snapshot(for: .simplifiedChinese, launch: .simplifiedChinese)
        XCTAssertNil(same.bundle); XCTAssertNil(same.stringLocale); XCTAssertEqual(same.language, .simplifiedChinese)
        let other = LiveLanguage.snapshot(for: .english, launch: .simplifiedChinese)
        XCTAssertNotNil(other.bundle); XCTAssertEqual(other.language, .english)
        XCTAssertEqual(other.interfaceLocale.language.languageCode, .english)
        // 「跟随系统」必须先解析成中文或英文；没有解析时按英文处理。
        XCTAssertEqual(LiveLanguage.snapshot(for: .system, launch: .simplifiedChinese).language, .english)
    }

    /// SwiftUI 的 `Text("…")` 按环境里的区域取文字：窗口根视图用 `followingAppLanguage()` 后跟随当前语言。
    @MainActor
    func testSwiftUITextFollowsTheLiveLanguage() throws {
        try XCTSkipUnless(AppLanguage.launch == .simplifiedChinese, "测试宿主应以简体中文启动")
        func size<V: View>(_ view: V) -> CGSize { ImageRenderer(content: view.font(.system(size: 20)).fixedSize()).nsImage?.size ?? .zero }
        let chinese = size(Text(verbatim: "跟随系统"))
        let english = size(Text(verbatim: "System Default"))
        XCTAssertNotEqual(chinese, english)
        XCTAssertGreaterThan(chinese.width, 0)
        XCTAssertEqual(size(Text("跟随系统").followingAppLanguage()), chinese)
        // 带数量的文字来自 Plurals 表。
        func order(_ count: Int) -> some View { Text("播放顺序（\(count) 张）", tableName: AppLanguage.pluralTable).followingAppLanguage() }
        XCTAssertEqual(size(order(1)), size(Text(verbatim: "播放顺序（1 张）")))

        AppLanguageState.shared.apply(.english)
        XCTAssertEqual(size(Text("跟随系统").followingAppLanguage()), english)
        XCTAssertEqual(size(Text("music.title").followingAppLanguage()), size(Text(verbatim: "Now Playing and Lyrics")))
        XCTAssertEqual(size(order(1)), size(Text(verbatim: "Play Order (1 wallpaper)")))
        XCTAssertEqual(size(order(2)), size(Text(verbatim: "Play Order (2 wallpapers)")))

        AppLanguageState.shared.apply(.simplifiedChinese)
        XCTAssertEqual(size(Text("跟随系统").followingAppLanguage()), chinese)
        XCTAssertEqual(size(order(2)), size(Text(verbatim: "播放顺序（2 张）")))
    }

    @MainActor
    func testOpenWindowTitlesSteamTagsAndWidgetsFollowTheLanguage() throws {
        try XCTSkipUnless(AppLanguage.launch == .simplifiedChinese, "测试宿主应以简体中文启动")
        let english = try table("Localizable", "strings", "en")
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.setLocalizedTitle(key: "music.title")
        let cropName = "Studio Display"
        let formatted = NSWindow(contentRect: .init(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
                                 backing: .buffered, defer: true)
        formatted.isReleasedWhenClosed = false
        formatted.setLocalizedTitle { String(format: NSLocalizedString("displayCrop.title", comment: ""), cropName) }
        let tag = SteamTag("Anime", "动漫")
        let state = WidgetDataViewState(configuration: Kinetic.WidgetConfiguration(kind: .cpu),
                                        presentation: .init(caption: "", value: ""))
        state.relocalize = { .init(caption: WidgetDataFormat.text("widgetData.unavailable"), value: "") }
        var changes = 0
        let observer = NotificationCenter.default.addObserver(forName: AppLanguage.didChangeNotification, object: nil,
                                                              queue: nil) { _ in changes += 1 }
        defer { NotificationCenter.default.removeObserver(observer) }
        XCTAssertEqual(window.title, "正在播放与歌词")
        XCTAssertEqual(tag.label, "动漫")

        AppLanguageState.shared.apply(.english)
        XCTAssertEqual(window.title, english["music.title"] as? String)
        XCTAssertEqual(formatted.title, String(format: try XCTUnwrap(english["displayCrop.title"] as? String), cropName))
        XCTAssertEqual(tag.label, "Anime")
        XCTAssertEqual(SteamTag("1920 x 1080", "1920 × 1080").label, "1920 × 1080")
        XCTAssertEqual(state.presentation.caption, english["widgetData.unavailable"] as? String)
        XCTAssertEqual(changes, 1)

        AppLanguageState.shared.apply(.english)
        XCTAssertEqual(changes, 1, "语言没有变化时不重画")

        AppLanguageState.shared.apply(.simplifiedChinese)
        XCTAssertEqual(window.title, "正在播放与歌词")
        XCTAssertEqual(tag.label, "动漫")
        XCTAssertEqual(state.presentation.caption, "不可用")
        XCTAssertEqual(changes, 2)
    }

    private func table(_ name: String, _ type: String, _ language: String) throws -> [String: Any] {
        let url = try XCTUnwrap(Bundle.main.url(forResource: name, withExtension: type, subdirectory: nil, localization: language),
                                "\(language) \(name).\(type)")
        let value = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        return try XCTUnwrap(value as? [String: Any])
    }

    /// 占位符的类型，按参数位置排序（%1$@ 这类写法按标明的位置，其余按出现顺序）。
    private func placeholders(_ text: String) -> [String] {
        let pattern = try! NSRegularExpression(pattern: #"%(?:(\d+)\$)?[-+ 0#]*\d*(?:\.\d+)?((?:ll|l|h|q)?[@dDuUxXfFeEgGcCsS])"#)
        let plain = text.replacingOccurrences(of: "%%", with: "")
        let source = plain as NSString
        let matches = pattern.matches(in: plain, range: NSRange(location: 0, length: source.length))
        return matches.enumerated().map { index, match -> (Int, String) in
            let position = match.range(at: 1).location == NSNotFound ? index + 1 : Int(source.substring(with: match.range(at: 1))) ?? index + 1
            return (position, source.substring(with: match.range(at: 2)))
        }.sorted { $0.0 < $1.0 }.map { "\($0.0):\($0.1)" }
    }
}
