import XCTest
@testable import Kinetic

/// 系统小组件库（方案 A）：App 交给 Kinetic 系统小组件的共享文件，以及写入与刷新的时机。
@MainActor
final class SystemWidgetShareTests: XCTestCase {
    private let now = WeatherTestFixture.now
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("SystemWidgetShareTests-\(UUID().uuidString)")
    }
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testGalleryOffersPlanAKindsOnly() {
        XCTAssertEqual(SystemWidgetShare.galleryKinds, [.systemOverview, .cpu, .memory, .gpu, .network, .disk, .power, .weather])
        for kind in [WidgetKind.processes, .agentSession, .aneMemory] {
            XCTAssertFalse(SystemWidgetShare.galleryKinds.contains(kind), kind.rawValue)
        }
        XCTAssertEqual(Set(SystemWidgetShare.galleryKinds.map(SystemWidgetShare.galleryKind)).count, 8)
        XCTAssertEqual(SystemWidgetShare.galleryKind(.cpu), "com.kinetic.app.widget.cpu")
    }

    func testEveryGalleryKindHasChineseAndEnglishText() throws {
        for code in ["zh-Hans", "en"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: code, ofType: "lproj"), code)
            let bundle = try XCTUnwrap(Bundle(path: path))
            for kind in SystemWidgetShare.galleryKinds {
                for key in ["widgets.kind." + kind.rawValue, "widgetGallery.description." + kind.rawValue] {
                    let text = bundle.localizedString(forKey: key, value: "", table: nil)
                    XCTAssertFalse(text.isEmpty || text == key, "\(code) \(key)")
                }
            }
        }
    }

    func testOnlyTeamPrefixedGroupsAreUsed() {
        XCTAssertTrue(SystemWidgetShareStore.isTeamPrefixed("RA57CD37S2.com.kinetic.app"))
        XCTAssertFalse(SystemWidgetShareStore.isTeamPrefixed("com.kinetic.app"))
        XCTAssertFalse(SystemWidgetShareStore.isTeamPrefixed("group.com.kinetic.app"))
        XCTAssertFalse(SystemWidgetShareStore.isTeamPrefixed("$(TeamIdentifierPrefix)com.kinetic.app"))
        XCTAssertFalse(SystemWidgetShareStore.isTeamPrefixed("ra57cd37s2.com.kinetic.app"))
        XCTAssertFalse(SystemWidgetShareStore.isTeamPrefixed("RA57CD37S2."))
    }

    func testShareRoundTripsAndRejectsBadFiles() throws {
        let store = SystemWidgetShareStore(directory: directory)
        XCTAssertNil(store.load(now: now))
        let place = WeatherTestFixture.place()
        let share = SystemWidgetShare(language: "en", weatherMode: .manual, weatherPlace: place,
                                      weatherSnapshot: WeatherTestFixture.snapshot(place: place, date: now))
        try store.save(share, now: now)
        XCTAssertEqual(store.load(now: now), share)

        XCTAssertThrowsError(try store.save(SystemWidgetShare(language: "de"), now: now))
        try Data("{".utf8).write(to: store.fileURL)
        XCTAssertNil(store.load(now: now))
        try Data(count: SystemWidgetShare.maximumBytes + 1).write(to: store.fileURL)
        XCTAssertNil(store.load(now: now))
    }

    func testShareCarriesWeatherOnlyWhenTheSourceIsOn() {
        let place = WeatherTestFixture.place(), other = WeatherTestFixture.place("B")
        var snapshot = WeatherTestFixture.snapshot(place: place, date: now)
        snapshot.availability = .cached; snapshot.isStale = true
        let reading = WeatherReading(activity: .ready, snapshot: snapshot)

        let off = SystemWidgetBridge.share(reading: reading, configuration: .init(), lastSystemPlace: place, language: .simplifiedChinese)
        XCTAssertEqual(off, SystemWidgetShare(language: "zh-Hans"))

        let manual = SystemWidgetBridge.share(reading: reading, configuration: .init(mode: .manual, manualPlace: place),
                                              lastSystemPlace: nil, language: .english)
        XCTAssertEqual(manual.language, "en")
        XCTAssertEqual(manual.weatherPlace, place)
        // 实时 / 缓存 / 过期由小组件按取到的时间判断，App 里只是状态变了不算内容变化。
        XCTAssertEqual(manual.weatherSnapshot?.availability, .live)
        XCTAssertEqual(manual.weatherSnapshot?.isStale, false)

        let otherCity = SystemWidgetBridge.share(reading: reading, configuration: .init(mode: .manual, manualPlace: other),
                                                 lastSystemPlace: nil, language: .english)
        XCTAssertEqual(otherCity.weatherPlace, other)
        XCTAssertNil(otherCity.weatherSnapshot, "不把另一个城市的天气交给小组件")

        let system = SystemWidgetBridge.share(reading: WeatherReading(activity: .loading), configuration: .init(mode: .system),
                                              lastSystemPlace: other, language: .english)
        XCTAssertEqual(system.weatherPlace, other)
        XCTAssertNil(system.weatherSnapshot)
    }

    func testPublishWritesOnlyChangesAndReloadsTheRightWidgets() throws {
        let store = SystemWidgetShareStore(directory: directory)
        var reloads: [[WidgetKind]?] = []
        let bridge = SystemWidgetBridge(store: store, reload: { reloads.append($0) }, now: { WeatherTestFixture.now })
        let place = WeatherTestFixture.place()

        let first = SystemWidgetShare(language: "zh-Hans", weatherMode: .manual, weatherPlace: place)
        bridge.publish(first)
        bridge.publish(first)
        XCTAssertEqual(store.load(now: now), first)
        XCTAssertEqual(reloads.count, 1)
        XCTAssertNil(reloads[0], "第一次写入刷新全部小组件")

        var weather = first; weather.weatherSnapshot = WeatherTestFixture.snapshot(place: place, date: now)
        bridge.publish(weather)
        XCTAssertEqual(reloads.count, 2)
        XCTAssertEqual(reloads[1], [.weather])

        var language = weather; language.language = "en"
        bridge.publish(language)
        XCTAssertEqual(reloads.count, 3)
        XCTAssertNil(reloads[2], "换语言刷新全部小组件")
        XCTAssertEqual(store.load(now: now), language)

        // 下次启动内容没变：不重写也不请求刷新。
        var later: [[WidgetKind]?] = []
        let relaunched = SystemWidgetBridge(store: store, reload: { later.append($0) }, now: { WeatherTestFixture.now })
        relaunched.publish(language)
        XCTAssertTrue(later.isEmpty)
    }

    func testBridgeFollowsWeatherAndLanguageChanges() async throws {
        let store = SystemWidgetShareStore(directory: directory)
        let client = WeatherTestClient()
        let weatherStore = WeatherStore(storage: LibraryStorageLocation(rootURL: directory.appendingPathComponent("Library")),
                                        now: { WeatherTestFixture.now })
        let service = WeatherService(store: weatherStore, client: client, location: WeatherTestLocation(), now: { WeatherTestFixture.now })
        service.start()
        var reloads: [[WidgetKind]?] = []
        let bridge = SystemWidgetBridge(store: store, reload: { reloads.append($0) }, now: { WeatherTestFixture.now })
        bridge.start(weather: service)
        XCTAssertEqual(store.load(now: now)?.weatherMode, .off)

        let place = WeatherTestFixture.place()
        try service.configure(.init(mode: .manual, manualPlace: place))
        for _ in 0..<50 where store.load(now: now)?.weatherSnapshot == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        let share = try XCTUnwrap(store.load(now: now))
        XCTAssertEqual(share.weatherMode, .manual)
        XCTAssertEqual(share.weatherPlace, place)
        XCTAssertEqual(share.weatherSnapshot?.place, place)
        XCTAssertEqual(reloads.last ?? nil, [.weather])

        bridge.stop(); service.shutdown()
        XCTAssertNotNil(store.load(now: now)?.weatherSnapshot, "退出时不把空的天气写进去")
    }
}
