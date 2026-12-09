import AppKit
import Combine
import SwiftUI

/// Read-only consumer of the existing weather service. Adding a tile never configures or refreshes it.
@MainActor
final class WeatherWidgetContent: WidgetContent {
    private let service: WeatherService
    private let now: () -> Date
    private let state: WidgetDataViewState
    private let host: NSHostingView<WidgetDataView>
    private var observation: AnyCancellable?
    private let visibility: WeatherVisibilitySubscription
    private var context: OverlayContext?
    var displayView: NSView { host }
    var onFailure: (@MainActor () -> Void)?
    private(set) var reading: WeatherReading
    private(set) var isPlaying = false
    private(set) var isDisposed = false
    var presentation: WidgetDataPresentation { state.presentation }

    init(configuration: WidgetConfiguration, service: WeatherService, now: @escaping () -> Date = Date.init) throws {
        _ = try configuration.validated(); guard configuration.kind == .weather else { throw WidgetBoardError.invalidLayout }
        self.service = service; self.now = now; reading = service.reading
        visibility = service.visibilitySubscription()
        state = WidgetDataViewState(configuration: configuration, presentation: WeatherWidgetPresentation.make(reading: reading, at: now()))
        host = NSHostingView(rootView: WidgetDataView(state: state)); host.wantsLayer = true; host.layer?.backgroundColor = NSColor.clear.cgColor
        state.relocalize = { [weak self] in self.map { WeatherWidgetPresentation.make(reading: $0.reading, at: $0.now()) } }
    }
    func update(configuration: WidgetConfiguration, context: OverlayContext) throws {
        guard !isDisposed, configuration.kind == .weather, context.frame.width.isFinite, context.frame.height.isFinite,
              context.frame.width > 0, context.frame.height > 0 else { throw WidgetBoardError.invalidLayout }
        _ = try configuration.validated(); self.context = context; state.update(configuration: configuration, context: context)
        if context.isPaused { pause() }
    }
    func play() {
        guard !isDisposed, !isPlaying, context?.isPaused == false else { return }; isPlaying = true
        visibility.setVisible(true)
        observation = service.$reading.sink { [weak self] reading in
            guard let self, self.isPlaying else { return }
            self.reading = reading; self.state.presentation = WeatherWidgetPresentation.make(reading: reading, at: self.now())
        }
    }
    func pause() { isPlaying = false; observation = nil; visibility.setVisible(false) }
    func dispose() {
        guard !isDisposed else { return }; pause(); isDisposed = true; context = nil; onFailure = nil; host.removeFromSuperview()
    }
    deinit { observation?.cancel() }
}

extension WidgetContentRegistry {
    func registerWeatherWidget(service: WeatherService) {
        register(.weather) { configuration in try WeatherWidgetContent(configuration: configuration, service: service) }
    }
}
