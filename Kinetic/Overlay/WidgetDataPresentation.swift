import Foundation

/// Presentation only; no timers, samplers, location or wallpaper commands.
struct WidgetDataRow: Equatable, Identifiable {
    let key: String
    let value: String
    /// A literal label (for example a project name) rather than a localization key.
    var isLiteralKey = false
    var id: String { key }
}

struct WidgetDataPresentation: Equatable {
    var caption: String
    var value: String
    var symbol: String? = nil
    var fraction: Double? = nil
    var rows: [WidgetDataRow] = []
    var note = ""
    var isUnavailable = false
}

enum WidgetDataFormat {
    static func text(_ key: String) -> String { NSLocalizedString(key, comment: "") }
    static func number(_ value: Double, decimals: Int = 1) -> String {
        value.formatted(.number.precision(.fractionLength(0...decimals)))
    }
    static func bytes(_ value: UInt64) -> String {
        let units = ["B", "KiB", "MiB", "GiB", "TiB", "PiB", "EiB"]
        var amount = Double(value), index = 0
        while amount >= 1_024 && index < units.count - 1 { amount /= 1_024; index += 1 }
        return number(amount, decimals: index == 0 ? 0 : 1) + " " + units[index]
    }
    static func rate(_ value: Double) -> String {
        guard value.isFinite, value >= 0, value < Double(UInt64.max) else { return text("widgetData.unavailable") }
        return bytes(UInt64(value.rounded(.down))) + "/s"
    }
    static func unavailable(_ reason: SystemMetricUnavailable, note: String = "") -> WidgetDataPresentation {
        .init(caption: text("widgetData.status." + reason.rawValue), value: text("widgetData.unavailable"),
              note: note, isUnavailable: true)
    }
}
