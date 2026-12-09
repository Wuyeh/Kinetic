import Combine
import Foundation
import WidgetKit

/// 系统小组件库（方案 A，2026-12-09）：把当前界面语言和天气交给系统小组件里的 Kinetic 小组件。
///
/// 只写共享文件并请系统刷新，不改天气设置、不触发取天气，也不碰桌面组件。
/// 内容没变时不写也不请求刷新，系统给小组件的刷新次数有限。
@MainActor
final class SystemWidgetBridge {
    private let store: SystemWidgetShareStore?
    private let reload: (_ kinds: [WidgetKind]?) -> Void
    private let now: () -> Date
    private var published: SystemWidgetShare?
    private var subscription: AnyCancellable?

    /// `reload` 收到 nil 表示全部刷新。
    init(store: SystemWidgetShareStore? = SystemWidgetShareStore.shared(),
         reload: @escaping (_ kinds: [WidgetKind]?) -> Void = SystemWidgetBridge.reloadTimelines,
         now: @escaping () -> Date = Date.init) {
        self.store = store; self.reload = reload; self.now = now
        published = store?.load(now: now())
    }

    func start(weather: WeatherService, language: AppLanguageState = .shared) {
        guard subscription == nil, store != nil else { return }
        subscription = Publishers.CombineLatest3(weather.$reading, weather.store.$configuration, language.$current)
            .sink { [weak self, weak weather] reading, configuration, current in
                guard let self else { return }
                self.publish(Self.share(reading: reading, configuration: configuration,
                                        lastSystemPlace: weather?.store.lastSystemPlace, language: current))
            }
    }

    func stop() { subscription = nil }

    /// 小组件需要的内容。新旧（实时 / 缓存 / 过期）由小组件按取到的时间自己判断，这里不带进去，
    /// 免得 App 里同一份天气只是状态改了也重写、刷新。
    static func share(reading: WeatherReading, configuration: WeatherConfiguration,
                      lastSystemPlace: WeatherPlace?, language: AppLanguage) -> SystemWidgetShare {
        var share = SystemWidgetShare(language: language == .simplifiedChinese ? AppLanguage.simplifiedChinese.rawValue
                                                                              : AppLanguage.english.rawValue,
                                      weatherMode: configuration.mode)
        switch configuration.mode {
        case .off: return share
        case .manual: share.weatherPlace = configuration.manualPlace
        case .system: share.weatherPlace = reading.snapshot?.place ?? lastSystemPlace
        }
        if let place = share.weatherPlace, var snapshot = reading.snapshot, snapshot.place.matches(place) {
            snapshot.availability = .live; snapshot.isStale = false
            share.weatherSnapshot = snapshot
        }
        return share
    }

    func publish(_ share: SystemWidgetShare) {
        guard share != published, let store else { return }
        do { try store.save(share, now: now()) } catch { return }
        let previous = published
        published = share
        if let previous, previous.language == share.language { reload([.weather]) } else { reload(nil) }
    }

    nonisolated static func reloadTimelines(_ kinds: [WidgetKind]?) {
        guard let kinds else { WidgetCenter.shared.reloadAllTimelines(); return }
        for kind in kinds { WidgetCenter.shared.reloadTimelines(ofKind: SystemWidgetShare.galleryKind(kind)) }
    }
}
