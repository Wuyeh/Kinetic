import AppKit
import Combine
import SwiftUI

/// Each visible provider leases the same App-owned service; it never owns a sampler or timer.
@MainActor
final class SystemWidgetContent: WidgetContent {
    let kind: WidgetKind
    private let service: SystemMetricsService
    private let state: WidgetDataViewState
    private let host: NSHostingView<WidgetDataView>
    private var lease: SystemMetricsSubscription?
    private var observation: AnyCancellable?
    private var context: OverlayContext?
    var displayView: NSView { host }
    var onFailure: (@MainActor () -> Void)?
    private(set) var isPlaying = false
    private(set) var isDisposed = false
    private(set) var snapshot: SystemMetricsSnapshot
    var presentation: WidgetDataPresentation { state.presentation }

    init(configuration: WidgetConfiguration, service: SystemMetricsService) throws {
        _ = try configuration.validated()
        guard SystemWidgetPresentation.kinds.contains(configuration.kind) else { throw WidgetBoardError.invalidLayout }
        kind = configuration.kind; self.service = service; snapshot = service.snapshot
        state = WidgetDataViewState(configuration: configuration, presentation: SystemWidgetPresentation.make(kind: kind, snapshot: snapshot))
        host = NSHostingView(rootView: WidgetDataView(state: state)); host.wantsLayer = true; host.layer?.backgroundColor = NSColor.clear.cgColor
        if SystemWidgetPresentation.sampledKinds.contains(kind) { lease = service.subscribe(isVisible: false) }
        state.relocalize = { [weak self] in self.map { SystemWidgetPresentation.make(kind: $0.kind, snapshot: $0.snapshot) } }
    }
    func update(configuration: WidgetConfiguration, context: OverlayContext) throws {
        guard !isDisposed, configuration.kind == kind, context.frame.width.isFinite, context.frame.height.isFinite,
              context.frame.width > 0, context.frame.height > 0 else { throw WidgetBoardError.invalidLayout }
        _ = try configuration.validated(); self.context = context; state.update(configuration: configuration, context: context)
        if context.isPaused { pause() }
    }
    func play() {
        guard !isDisposed, !isPlaying, context?.isPaused == false else { return }; isPlaying = true
        observation = service.$snapshot.sink { [weak self] snapshot in
            guard let self, self.isPlaying else { return }
            // Safety broadcasts can precede the board's pause callback. Keep the last real frame.
            if snapshot.sampledAt == nil, self.snapshot.sampledAt != nil,
               let reason = Self.reason(snapshot.cpu), [.paused, .noVisibleSubscribers, .disposed].contains(reason) { return }
            self.snapshot = snapshot
            let presentation = SystemWidgetPresentation.make(kind: self.kind, snapshot: snapshot)
            if self.state.presentation != presentation { self.state.presentation = presentation }
        }
        lease?.setVisible(true)
    }
    private static func reason<T>(_ metric: SystemMetric<T>) -> SystemMetricUnavailable? {
        if case .unavailable(let reason) = metric { return reason }; return nil
    }
    func pause() { isPlaying = false; observation = nil; lease?.setVisible(false) }
    func dispose() {
        guard !isDisposed else { return }; pause(); isDisposed = true; lease?.cancel(); lease = nil; context = nil
        onFailure = nil; host.removeFromSuperview()
    }
    deinit { observation?.cancel(); let lease = lease; Task { @MainActor in lease?.cancel() } }
}

extension WidgetContentRegistry {
    func registerSystemWidgets(service: SystemMetricsService) {
        for kind in SystemWidgetPresentation.kinds {
            register(kind) { configuration in try SystemWidgetContent(configuration: configuration, service: service) }
        }
    }
}
