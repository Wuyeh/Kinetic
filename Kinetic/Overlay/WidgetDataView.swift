import AppKit
import Combine
import SwiftUI

@MainActor
final class WidgetDataViewState: ObservableObject {
    @Published var configuration: WidgetConfiguration
    @Published var drawingScale = 1.0
    @Published var presentation: WidgetDataPresentation
    /// 界面语言切换后按新语言重新生成内容（由持有数据的一方提供）；没有提供时只重画行标题。
    var relocalize: (() -> WidgetDataPresentation?)?
    private var languageObservation: AnyCancellable?
    init(configuration: WidgetConfiguration, presentation: WidgetDataPresentation) {
        self.configuration = configuration; self.presentation = presentation
        languageObservation = NotificationCenter.default.publisher(for: AppLanguage.didChangeNotification).sink { [weak self] _ in
            guard let self else { return }
            if let presentation = self.relocalize?() { self.presentation = presentation } else { self.objectWillChange.send() }
        }
    }
    func update(configuration: WidgetConfiguration, context: OverlayContext) {
        self.configuration = configuration
        drawingScale = context.frame.width / configuration.size.dimensions.width
    }
}

@MainActor
struct WidgetDataView: View {
    @ObservedObject var state: WidgetDataViewState
    private var data: WidgetDataPresentation { state.presentation }
    private var scale: Double { state.drawingScale }
    private var rowLimit: Int { state.configuration.size == .small ? 1 : state.configuration.size == .medium ? 2 : 10 }

    var body: some View {
        Group {
            if state.configuration.size == .medium && !data.isUnavailable {
                HStack(alignment: .top, spacing: 12 * scale) {
                    primary.frame(maxWidth: .infinity, alignment: .leading)
                    details.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                VStack(alignment: .leading, spacing: 5 * scale) { primary; details }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }
    private var primary: some View {
        VStack(alignment: .leading, spacing: 4 * scale) {
            Text(data.caption).font(.system(size: 11 * scale)).foregroundStyle(.secondary).lineLimit(1)
            HStack(spacing: 6 * scale) {
                if let symbol = data.symbol {
                    Image(systemName: symbol).font(.system(size: 23 * scale, weight: .regular)).foregroundStyle(.secondary)
                }
                Text(data.value).font(.system(size: (data.isUnavailable ? 24 : 30) * scale, weight: .medium))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            }
            if let fraction = data.fraction {
                ProgressView(value: max(0, min(1, fraction))).progressViewStyle(.linear)
                    .tint(MainWindowDesignTokens.accent).scaleEffect(y: scale, anchor: .center)
                    .accessibilityLabel(Text(data.caption))
            }
        }
    }
    private var details: some View {
        VStack(alignment: .leading, spacing: 4 * scale) {
            ForEach(Array(data.rows.prefix(rowLimit))) { row in
                HStack(spacing: 4 * scale) {
                    Text(row.isLiteralKey ? row.key : WidgetDataFormat.text(row.key)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(row.value).monospacedDigit().lineLimit(1)
                }.font(.system(size: 11 * scale))
            }
            if !data.note.isEmpty {
                Text(data.note).font(.system(size: 10 * scale)).foregroundStyle(.secondary)
                    .lineLimit(state.configuration.size == .large ? 3 : 2)
            }
        }
    }
}
