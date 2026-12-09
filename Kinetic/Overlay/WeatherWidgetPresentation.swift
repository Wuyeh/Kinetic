import Foundation

enum WeatherWidgetPresentation {
    static func make(reading: WeatherReading, at now: Date) -> WidgetDataPresentation {
        let text = WidgetDataFormat.text
        guard reading.activity != .off else {
            return .init(caption: text("weatherWidget.off"), value: "—", note: text("weatherWidget.setup"), isUnavailable: true)
        }
        guard let weather = reading.snapshot, (try? weather.validated(now: now)) != nil else {
            return .init(caption: text(reading.activity == .loading ? "weatherWidget.loading" : "weatherWidget.unavailable"),
                value: "—", note: reading.message ?? text("weatherWidget.setup"), isUnavailable: true)
        }
        let formatter = DateFormatter(); formatter.locale = AppLanguage.formatLocale
        formatter.timeZone = TimeZone(identifier: weather.place.timeZone); formatter.dateStyle = .short; formatter.timeStyle = .short
        let time = formatter.string(from: weather.observedAt)
        formatter.dateStyle = .none
        let compactTime = formatter.string(from: weather.observedAt)
        let stale = weather.isStale || now.timeIntervalSince(weather.observedAt) > WeatherSnapshot.freshAge
        let status: String
        if stale { status = text("weatherWidget.stale") }
        else if reading.activity == .loading { status = text("weatherWidget.updating") }
        else { status = text(weather.availability == .cached ? "weatherWidget.cached" : "weatherWidget.live") }
        var note = status + " · " + compactTime + " · Open-Meteo"
        if let message = reading.message, !message.isEmpty { note += "\n" + message }
        return .init(caption: weather.place.name, value: WidgetDataFormat.number(weather.temperatureCelsius) + " °C",
            symbol: symbol(condition: weather.condition, isDay: weather.isDay),
            rows: [.init(key: "weatherWidget.condition", value: weather.condition.title + " · " + text(weather.isDay ? "weather.day" : "weather.night")),
                .init(key: "weatherWidget.wind", value: WidgetDataFormat.number(weather.windSpeedMetresPerSecond) + " m/s · " + WidgetDataFormat.number(weather.windDirectionDegrees, decimals: 0) + "°"),
                .init(key: "weatherWidget.precipitation", value: WidgetDataFormat.number(weather.precipitationMillimetres) + " mm"),
                .init(key: "weatherWidget.observed", value: time)], note: note)
    }
    static func symbol(condition: WeatherCondition, isDay: Bool) -> String {
        switch condition {
        case .clear: return isDay ? "sun.max" : "moon.stars"
        case .cloudy: return isDay ? "cloud.sun" : "cloud.moon"
        case .fog: return "cloud.fog"
        case .drizzle: return "cloud.drizzle"
        case .rain: return "cloud.rain"
        case .snow: return "cloud.snow"
        case .thunderstorm: return "cloud.bolt.rain"
        case .unknown: return "questionmark"
        }
    }
}
