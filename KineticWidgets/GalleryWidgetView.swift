import SwiftUI
import WidgetKit

/// 与桌面组件（`WidgetTileView` + `WidgetDataView`）相同的排版：标题行，主数值，下面是明细。
/// 系统小组件的尺寸本来就和桌面组件的小 / 中 / 大接近，所以按 1 倍绘制；背景与圆角由系统提供。
struct GalleryWidgetView: View {
    let kind: WidgetKind
    let entry: GalleryEntry
    @Environment(\.widgetFamily) private var family

    /// 与 `MainWindowDesignTokens.accent` 相同。
    static let accent = Color(red: 88.0 / 255.0, green: 191.0 / 255.0, blue: 218.0 / 255.0)
    private var data: WidgetDataPresentation { entry.presentation }
    private var rowLimit: Int { family == .systemSmall ? 1 : family == .systemMedium ? 2 : 10 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label { Text(verbatim: entry.title) } icon: { Image(systemName: kind.symbol) }
                .font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Group {
                if family == .systemMedium && !data.isUnavailable {
                    HStack(alignment: .top, spacing: 12) {
                        primary.frame(maxWidth: .infinity, alignment: .leading)
                        details.frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 5) { primary; details }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
        .environment(\.locale, entry.locale)
        .containerBackground(.fill.tertiary, for: .widget)
    }

    private var primary: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: data.caption).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            HStack(spacing: 6) {
                if let symbol = data.symbol {
                    Image(systemName: symbol).font(.system(size: 23, weight: .regular)).foregroundStyle(.secondary)
                }
                Text(verbatim: data.value).font(.system(size: data.isUnavailable ? 24 : 30, weight: .medium))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            }
            if let fraction = data.fraction {
                ProgressView(value: max(0, min(1, fraction))).progressViewStyle(.linear)
                    .tint(Self.accent).widgetAccentable()
                    .accessibilityLabel(Text(verbatim: data.caption))
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(data.rows.prefix(rowLimit))) { row in
                HStack(spacing: 4) {
                    Text(verbatim: row.isLiteralKey ? row.key : WidgetDataFormat.text(row.key)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(verbatim: row.value).monospacedDigit().lineLimit(1)
                }.font(.system(size: 11))
            }
            if !data.note.isEmpty {
                Text(verbatim: data.note).font(.system(size: 10)).foregroundStyle(.secondary)
                    .lineLimit(family == .systemLarge ? 3 : 2)
            }
        }
    }
}
