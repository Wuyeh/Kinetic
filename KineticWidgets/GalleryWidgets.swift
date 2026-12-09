import Foundation
import SwiftUI
import WidgetKit

/// 系统小组件库里的 Kinetic 小组件（方案 A，2026-12-09）：系统概览、CPU、内存、GPU、网络、磁盘、电源、天气。
/// 内容和桌面组件用同一套显示代码；刷新时间由系统决定，大约几分钟一次，不会每秒更新。
@main
struct KineticWidgetsBundle: WidgetBundle {
    var body: some Widget {
        SystemOverviewGalleryWidget()
        CPUGalleryWidget()
        MemoryGalleryWidget()
        GPUGalleryWidget()
        NetworkGalleryWidget()
        DiskGalleryWidget()
        PowerGalleryWidget()
        WeatherGalleryWidget()
    }
}

struct SystemOverviewGalleryWidget: Widget { var body: some SwiftUI.WidgetConfiguration { GalleryWidget.configuration(.systemOverview) } }
struct CPUGalleryWidget: Widget { var body: some SwiftUI.WidgetConfiguration { GalleryWidget.configuration(.cpu) } }
struct MemoryGalleryWidget: Widget { var body: some SwiftUI.WidgetConfiguration { GalleryWidget.configuration(.memory) } }
struct GPUGalleryWidget: Widget { var body: some SwiftUI.WidgetConfiguration { GalleryWidget.configuration(.gpu) } }
struct NetworkGalleryWidget: Widget { var body: some SwiftUI.WidgetConfiguration { GalleryWidget.configuration(.network) } }
struct DiskGalleryWidget: Widget { var body: some SwiftUI.WidgetConfiguration { GalleryWidget.configuration(.disk) } }
struct PowerGalleryWidget: Widget { var body: some SwiftUI.WidgetConfiguration { GalleryWidget.configuration(.power) } }
struct WeatherGalleryWidget: Widget { var body: some SwiftUI.WidgetConfiguration { GalleryWidget.configuration(.weather) } }

enum GalleryWidget {
    static func configuration(_ kind: WidgetKind) -> some SwiftUI.WidgetConfiguration {
        GalleryLoader.useSharedLanguage()
        return StaticConfiguration(kind: SystemWidgetShare.galleryKind(kind), provider: GalleryProvider(kind: kind)) { entry in
            GalleryWidgetView(kind: kind, entry: entry)
        }
        .configurationDisplayName(Text(verbatim: kind.title))
        .description(Text(verbatim: NSLocalizedString("widgetGallery.description." + kind.rawValue, comment: "")))
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

struct GalleryEntry: TimelineEntry {
    let date: Date
    let title: String
    let presentation: WidgetDataPresentation
    let locale: Locale
}

struct GalleryProvider: TimelineProvider {
    let kind: WidgetKind

    func placeholder(in context: Context) -> GalleryEntry { GalleryLoader.placeholder(kind) }

    func getSnapshot(in context: Context, completion: @escaping (GalleryEntry) -> Void) {
        Task { completion(await GalleryLoader.entry(for: kind)) }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<GalleryEntry>) -> Void) {
        Task {
            let entry = await GalleryLoader.entry(for: kind)
            let next = entry.date.addingTimeInterval(kind == .weather ? GalleryLoader.weatherRefreshAge : GalleryLoader.systemRefreshInterval)
            completion(Timeline(entries: [entry], policy: .after(next)))
        }
    }
}

enum GalleryLoader {
    /// 想要的刷新间隔；实际由系统决定，可能更久。
    static let systemRefreshInterval: TimeInterval = 5 * 60
    /// 天气超过这个时间才自己去取（与 Kinetic 显示天气时的刷新间隔相同）。
    static let weatherRefreshAge: TimeInterval = 15 * 60
    /// CPU 与网络速率要两次读数之差。
    static let sampleGap: UInt64 = 1_000_000_000

    static func useSharedLanguage(now: Date = Date()) {
        WidgetLanguage.use(SystemWidgetShareStore.shared()?.load(now: now)?.language)
    }

    static func placeholder(_ kind: WidgetKind, now: Date = Date()) -> GalleryEntry {
        let presentation = kind == .weather
            ? WeatherWidgetPresentation.make(reading: WeatherReading(activity: .loading), at: now)
            : SystemWidgetPresentation.make(kind: kind, snapshot: .unavailable(.warmingUp))
        return GalleryEntry(date: now, title: kind.title, presentation: presentation, locale: WidgetLanguage.current.locale)
    }

    static func entry(for kind: WidgetKind) async -> GalleryEntry {
        let now = Date()
        let share = SystemWidgetShareStore.shared()?.load(now: now)
        WidgetLanguage.use(share?.language)
        let presentation: WidgetDataPresentation
        if kind == .weather { presentation = await weather(share: share, now: now) }
        else { presentation = SystemWidgetPresentation.make(kind: kind, snapshot: await systemSnapshot(for: kind)) }
        return GalleryEntry(date: now, title: kind.title, presentation: presentation, locale: WidgetLanguage.current.locale)
    }

    /// 与桌面组件同一套读取代码，只是由小组件自己读两次。
    static func systemSnapshot(for kind: WidgetKind) async -> SystemMetricsSnapshot {
        guard SystemWidgetPresentation.sampledKinds.contains(kind) else { return .unavailable(.unsupported) }
        let reader = SystemMetricsReader()
        var accumulator = SystemMetricsAccumulator()
        _ = accumulator.consume(reader.read())
        try? await Task.sleep(nanoseconds: sampleGap)
        return accumulator.consume(reader.read())
    }

    /// 天气：先用 Kinetic 最近取到的结果；超过 15 分钟且知道地点时，小组件自己向 Open-Meteo 取一次。
    /// 天气来源在 Kinetic 里关着时什么都不取。
    static func weather(share: SystemWidgetShare?, now: Date) async -> WidgetDataPresentation {
        guard let share, share.weatherMode != .off else {
            return WeatherWidgetPresentation.make(reading: WeatherReading(), at: now)
        }
        let place = share.weatherPlace
        var snapshot = newest([share.weatherSnapshot, WidgetWeatherCache.load(now: now)], matching: place, now: now)
        var message: String?
        if let place, snapshot.map({ now.timeIntervalSince($0.fetchedAt) >= weatherRefreshAge }) ?? true {
            do {
                let fresh = try await WeatherClient().fetchWeather(for: place, now: now)
                guard fresh.place.matches(place) else { throw WeatherError.invalidResponse }
                snapshot = fresh
                WidgetWeatherCache.save(fresh, now: now)
            } catch {
                message = (error as? WeatherError)?.localizedDescription ?? WeatherError.network.localizedDescription
            }
        }
        guard var shown = snapshot else {
            return WeatherWidgetPresentation.make(reading: WeatherReading(activity: .unavailable, message: message), at: now)
        }
        if now.timeIntervalSince(shown.fetchedAt) < weatherRefreshAge {
            shown.availability = .live
            shown.isStale = now.timeIntervalSince(shown.observedAt) > WeatherSnapshot.freshAge
        } else {
            shown = shown.cached(at: now)
        }
        return WeatherWidgetPresentation.make(reading: WeatherReading(activity: .ready, snapshot: shown, message: message), at: now)
    }

    static func newest(_ candidates: [WeatherSnapshot?], matching place: WeatherPlace?, now: Date) -> WeatherSnapshot? {
        guard let place else { return nil }
        return candidates.compactMap { $0 }
            .filter { $0.place.matches(place) && (try? $0.validated(now: now)) != nil }
            .max { $0.fetchedAt < $1.fetchedAt }
    }
}

/// 小组件自己取到的天气，存在小组件自己的偏好里，免得每次刷新都去请求。
enum WidgetWeatherCache {
    static let key = "Kinetic.Widgets.WeatherSnapshot"

    static func load(now: Date, defaults: UserDefaults = .standard) -> WeatherSnapshot? {
        guard let data = defaults.data(forKey: key), data.count <= SystemWidgetShare.maximumBytes,
              let snapshot = try? JSONDecoder().decode(WeatherSnapshot.self, from: data) else { return nil }
        return try? snapshot.validated(now: now)
    }

    static func save(_ snapshot: WeatherSnapshot, now: Date, defaults: UserDefaults = .standard) {
        guard (try? snapshot.validated(now: now)) != nil, let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: key)
    }
}
