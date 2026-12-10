import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import Kinetic

@MainActor
final class SettingsStoreTests: XCTestCase {
    func testPerformanceModeMigrationAndRoundTripPreserveExistingChoices() throws {
        let decoder = JSONDecoder()
        let enabled = try decoder.decode(SettingsState.self, from: Data(#"{"appearance":"dark","adaptiveFrameRateEnabled":true}"#.utf8))
        let disabled = try decoder.decode(SettingsState.self, from: Data(#"{"appearance":"dark","adaptiveFrameRateEnabled":false}"#.utf8))
        XCTAssertEqual(enabled.performanceMode, .automatic)
        XCTAssertEqual(disabled.performanceMode, .highQuality)
        XCTAssertEqual(disabled.appearance, .dark)
        let future = try decoder.decode(SettingsState.self, from: Data(#"{"appearance":"dark","performanceMode":"future"}"#.utf8))
        XCTAssertEqual(future.performanceMode, .automatic); XCTAssertEqual(future.appearance, .dark)
        for mode in PerformanceMode.allCases {
            var value = disabled; value.performanceMode = mode
            XCTAssertEqual(try decoder.decode(SettingsState.self, from: JSONEncoder().encode(value)), value)
        }
    }
    func testDefaultsPersistAcrossStoreRecreation() {
        let suite = "KineticTests.Settings.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            XCTFail("Could not create isolated defaults")
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = SettingsStore(defaults: defaults)
        XCTAssertEqual(first.state, SettingsState())
        first.set(\.appearance, to: .dark)
        first.set(\.wallpaperAudioEnabled, to: true)
        first.set(\.smartPauseEnabled, to: false)
        first.set(\.webNetworkAccessEnabled, to: false)
        first.set(\.launchAtLoginEnabled, to: true)

        let restored = SettingsStore(defaults: defaults)
        XCTAssertEqual(restored.state.appearance, .dark)
        XCTAssertTrue(restored.state.wallpaperAudioEnabled)
        XCTAssertFalse(restored.state.smartPauseEnabled)
        XCTAssertFalse(restored.state.webNetworkAccessEnabled)
        XCTAssertTrue(restored.state.launchAtLoginEnabled)
    }

    func testCorruptSettingsFallBackToProductDefaults() {
        let suite = "KineticTests.Settings.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            XCTFail("Could not create isolated defaults")
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data("invalid".utf8), forKey: SettingsStore.storageKey)

        XCTAssertEqual(SettingsStore(defaults: defaults).state, SettingsState())
    }

    func testFreshStoreEnablesAndPersistsBothAgeRatingDefaults() throws {
        let suite = "KineticTests.AgeRatingDefaults.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsStore(defaults: defaults)
        XCTAssertTrue(store.state.steamHideQuestionable)
        XCTAssertTrue(store.state.steamHideMature)
        XCTAssertTrue(defaults.bool(forKey: SettingsStore.steamAgeRatingDefaultsKey))
        let data = try XCTUnwrap(defaults.data(forKey: SettingsStore.storageKey))
        XCTAssertEqual(try JSONDecoder().decode(SettingsState.self, from: data), store.state)
    }

    func testOldDisabledDefaultsAreEnabledWithoutChangingOtherSettings() throws {
        let suite = "KineticTests.LegacyAgeRatingDefaults.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var legacy = SettingsState()
        legacy.appearance = .dark
        legacy.launchAtLoginEnabled = true
        legacy.wallpaperAudioEnabled = true
        legacy.smartPauseEnabled = false
        legacy.webNetworkAccessEnabled = false
        legacy.sceneDisplayFit = .fit
        legacy.smartPauseExcludedApps = ["com.apple.Safari"]
        legacy.steamHideQuestionable = false
        legacy.steamHideMature = false
        defaults.set(try JSONEncoder().encode(legacy), forKey: SettingsStore.storageKey)

        var expected = legacy
        expected.steamHideQuestionable = true
        expected.steamHideMature = true
        let store = SettingsStore(defaults: defaults)
        XCTAssertEqual(store.state, expected, "Only the two age-rating settings change")
        XCTAssertEqual(SettingsStore(defaults: defaults).state, expected)
        let saved = try XCTUnwrap(defaults.data(forKey: SettingsStore.storageKey))
        XCTAssertEqual(try JSONDecoder().decode(SettingsState.self, from: saved), expected)
    }

    func testManualDisableAfterMigrationSurvivesRestart() throws {
        let suite = "KineticTests.AgeRatingChoice.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = SettingsStore(defaults: defaults)
        store.set(\.steamHideQuestionable, to: false)
        let firstRestart = SettingsStore(defaults: defaults)
        XCTAssertFalse(firstRestart.state.steamHideQuestionable)
        XCTAssertTrue(firstRestart.state.steamHideMature)
        firstRestart.set(\.steamHideMature, to: false)
        let secondRestart = SettingsStore(defaults: defaults)
        XCTAssertEqual(secondRestart.state.steamHiddenAgeRatings, [])
        XCTAssertTrue(defaults.bool(forKey: SettingsStore.steamAgeRatingDefaultsKey))
    }

    /// 新增「低电量模式时暂停」「使用电池时暂停」之前保存的设置仍完整读取，新选项取默认值。
    func testSettingsSavedBeforePowerOptionsKeepTheirValues() throws {
        let suite = "KineticTests.Settings.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy = #"{"appearance":"dark","launchAtLoginEnabled":true,"wallpaperAudioEnabled":true,"smartPauseEnabled":false,"webNetworkAccessEnabled":false}"#
        defaults.set(Data(legacy.utf8), forKey: SettingsStore.storageKey)

        let store = SettingsStore(defaults: defaults)
        XCTAssertEqual(store.state.appearance, .dark)
        XCTAssertTrue(store.state.launchAtLoginEnabled)
        XCTAssertTrue(store.state.wallpaperAudioEnabled)
        XCTAssertFalse(store.state.smartPauseEnabled)
        XCTAssertFalse(store.state.webNetworkAccessEnabled)
        XCTAssertTrue(store.state.pauseInLowPowerMode)
        XCTAssertFalse(store.state.pauseOnBatteryPower)
        XCTAssertTrue(store.state.pauseWhenFullScreen)
        XCTAssertFalse(store.state.pauseWhenOccluded)
        XCTAssertEqual(store.state.smartPauseExcludedApps, [])

        store.set(\.pauseInLowPowerMode, to: false)
        store.set(\.pauseOnBatteryPower, to: true)
        let restored = SettingsStore(defaults: defaults)
        XCTAssertFalse(restored.state.pauseInLowPowerMode)
        XCTAssertTrue(restored.state.pauseOnBatteryPower)
        XCTAssertEqual(restored.state.appearance, .dark)
    }

    func testPerDisplayPolicyAndAppExceptionsPersistWithoutChangingExistingSettings() throws {
        let suite = "KineticTests.Settings.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults)
        store.set(\.appearance, to: .dark)
        store.set(\.pauseWhenFullScreen, to: false)
        store.set(\.pauseWhenOccluded, to: true)
        store.set(\.smartPauseExcludedApps, to: ["com.apple.Safari", "com.apple.Preview"])

        let restored = SettingsStore(defaults: defaults)
        XCTAssertFalse(restored.state.pauseWhenFullScreen)
        XCTAssertTrue(restored.state.pauseWhenOccluded)
        XCTAssertEqual(restored.state.smartPauseExcludedApps, ["com.apple.Safari", "com.apple.Preview"])
        XCTAssertEqual(restored.state.appearance, .dark)
        XCTAssertEqual(restored.state.webNetworkAccessEnabled, SettingsState().webNetworkAccessEnabled)
        restored.set(\.smartPauseExcludedApps, to: ["com.apple.Preview"])
        XCTAssertEqual(SettingsStore(defaults: defaults).state.smartPauseExcludedApps, ["com.apple.Preview"])
    }

    /// 28.4：场景壁纸显示方式默认「自动」（用户决定）；保存后恢复；旧版本设置没有这一项、或以后写入未知值时回到默认，其他设置不受影响。
    @MainActor
    func testSceneDisplayFitDefaultsPersistsAndToleratesUnknownValues() throws {
        let suite = "KineticSceneDisplayFit-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(SettingsState().sceneDisplayFit, .automatic)
        let store = SettingsStore(defaults: defaults)
        store.set(\.sceneDisplayFit, to: .fit)
        XCTAssertEqual(SettingsStore(defaults: defaults).state.sceneDisplayFit, .fit)
        let legacy = try JSONDecoder().decode(SettingsState.self, from: Data(#"{"appearance":"dark"}"#.utf8))
        XCTAssertEqual(legacy.sceneDisplayFit, .automatic); XCTAssertEqual(legacy.appearance, .dark)
        let future = try JSONDecoder().decode(SettingsState.self, from: Data(#"{"appearance":"dark","sceneDisplayFit":"zoom"}"#.utf8))
        XCTAssertEqual(future.sceneDisplayFit, .automatic); XCTAssertEqual(future.appearance, .dark)
    }
}

/// 用户要求（2026-12-09）：Workshop 的「打开 Steam 设置」直接显示设置里的 Steam 页面；Steam 令牌代码按 5 格输入。
@MainActor
final class SteamSignInUITests: XCTestCase {
    func testSettingsNavigationHandsTheRequestedSectionOverOnce() {
        let navigation = SettingsNavigation()
        XCTAssertNil(navigation.take(), "Without a request the settings window keeps its current page")
        navigation.request(.steam)
        XCTAssertEqual(navigation.requested, .steam)
        XCTAssertEqual(navigation.take(), .steam)
        XCTAssertNil(navigation.requested)
        XCTAssertNil(navigation.take(), "The request is used only once")
    }

    func testGuardCodeKeepsFiveUppercaseLettersAndDigits() {
        XCTAssertEqual(SteamGuardCodeField.clean("ab12c"), "AB12C")
        XCTAssertEqual(SteamGuardCodeField.clean(" 2b-7k x "), "2B7KX", "Pasted codes lose spaces and dashes")
        XCTAssertEqual(SteamGuardCodeField.clean("ABCDEFG"), "ABCDE")
        XCTAssertEqual(SteamGuardCodeField.clean("代码12"), "12")
        XCTAssertEqual(SteamGuardCodeField.clean(""), "")
    }
}

/// 用户决定（2026-12-10）：设置每页只直接显示常用项，其余放进默认折叠、按页记住的「高级」分组；
/// 深链接和新手引导要找的控件在「高级」里时自动展开。
@MainActor
final class SettingsAdvancedGroupTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suite = "Kinetic.SettingsAdvanced." + UUID().uuidString
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        defaults = nil
        super.tearDown()
    }

    func testAppearancePageIsMergedIntoGeneral() {
        XCTAssertFalse(SettingsSection.allCases.map(\.rawValue).contains("appearance"))
        XCTAssertEqual(SettingsSection.allCases.first, .general)
    }

    func testAdvancedStartsCollapsedAndIsRememberedPerPage() {
        for section in SettingsSection.allCases {
            XCTAssertFalse(SettingsAdvancedDisclosure.isExpanded(section, defaults: defaults), "\(section) starts collapsed")
        }
        SettingsAdvancedDisclosure.setExpanded(true, for: .web, defaults: defaults)
        XCTAssertTrue(SettingsAdvancedDisclosure.isExpanded(.web, defaults: defaults))
        XCTAssertFalse(SettingsAdvancedDisclosure.isExpanded(.playback, defaults: defaults), "Each page keeps its own state")
        SettingsAdvancedDisclosure.setExpanded(false, for: .web, defaults: defaults)
        XCTAssertFalse(SettingsAdvancedDisclosure.isExpanded(.web, defaults: defaults))
    }

    func testDeepLinkIntoAdvancedExpandsItAndScrollsOnce() {
        let navigation = SettingsNavigation(defaults: defaults)
        navigation.request(.steam, revealingAdvanced: true)
        XCTAssertTrue(SettingsAdvancedDisclosure.isExpanded(.steam, defaults: defaults))
        XCTAssertEqual(navigation.take(), .steam)
        XCTAssertFalse(navigation.takeAdvancedReveal(for: .general), "Only the requested page scrolls")
        XCTAssertTrue(navigation.takeAdvancedReveal(for: .steam))
        XCTAssertFalse(navigation.takeAdvancedReveal(for: .steam), "The scroll request is used only once")
    }

    func testPlainRequestLeavesAdvancedCollapsed() {
        let navigation = SettingsNavigation(defaults: defaults)
        navigation.request(.steam)
        XCTAssertFalse(SettingsAdvancedDisclosure.isExpanded(.steam, defaults: defaults))
        XCTAssertFalse(navigation.takeAdvancedReveal(for: .steam))
    }

    func testOnboardingStepsThatShowAdvancedSettingsExpandTheirPage() {
        let revealing = InteractiveOnboardingStep.allCases.filter(\.revealsAdvancedSettings)
        XCTAssertEqual(Set(revealing), [.advancedPlayback, .advancedWeb, .advancedBackup])
        XCTAssertTrue(revealing.allSatisfy(\.isSettingsGuide))
        XCTAssertEqual(InteractiveOnboardingStep.advancedBackup.target, .settingsSection(.general))
    }

    func testCollapsedGroupHidesItsContentAndExpandedShowsIt() {
        func height() -> CGFloat {
            let view = SettingsAdvancedGroup(.performance, defaults: defaults) {
                Color.clear.frame(width: 100, height: 300)
            }.frame(width: 400)
            return NSHostingView(rootView: view).fittingSize.height
        }
        XCTAssertLessThan(height(), 100, "Collapsed: only the 高级 header")
        SettingsAdvancedDisclosure.setExpanded(true, for: .performance, defaults: defaults)
        XCTAssertGreaterThan(height(), 300, "Expanded: header and content")
    }

    func testPerformancePagePointsToPlaybackForBatteryOptions() {
        let key = "settings.performance.perDisplay"
        for (language, expected) in [("zh-Hans", "“播放”"), ("en", "in Playback.")] {
            let bundle = Bundle(for: SettingsNavigation.self).path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:))
            let text = bundle?.localizedString(forKey: key, value: nil, table: nil) ?? ""
            XCTAssertTrue(text.contains(expected), "\(language): \(text)")
        }
        XCTAssertEqual(Bundle(for: SettingsNavigation.self).path(forResource: "en", ofType: "lproj")
            .flatMap(Bundle.init(path:))?.localizedString(forKey: "高级", value: nil, table: nil), "Advanced")
    }
}
