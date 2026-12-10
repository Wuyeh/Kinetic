import AppKit
import SwiftUI

/// 用户要求（2026-12-10）：点遮罩空白处让引导前进；教用户按键的步骤由 Kinetic 在高亮处替用户按下。
struct OnboardingBlankClickHandler {
    /// Read when the press starts: while a menu, modal or apply owns the next click, a blank click does nothing.
    var isReady: () -> Bool = { true }
    /// Advances the tour itself, or returns the press to perform on the highlighted control.
    var perform: () -> OnboardingPress?
    /// A popover over the window opened (its frame) or closed (nil).
    var transientChanged: (CGRect?) -> Void
}

/// One main-window-local event monitor. No Accessibility permission or global event tap.
struct OnboardingInteractionGate: NSViewRepresentable {
    let allowedFrames: [CGRect]
    let guideFrame: CGRect
    let skipFrame: CGRect
    let permitsMenu: Bool
    let central: Bool
    let permitsTransientKeyboard: Bool
    let permitsGuideReturn: Bool
    let active: () -> Bool
    let step: InteractiveOnboardingStep
    /// Only the surface the guide is on reacts to blank clicks.
    var blankClick: OnboardingBlankClickHandler? = nil

    func makeNSView(context: Context) -> GateView { GateView() }
    func updateNSView(_ view: GateView, context: Context) {
        view.regions = allowedFrames + [guideFrame, skipFrame]
        view.guideFrame = guideFrame; view.permitsMenu = permitsMenu
        view.permitsTransientKeyboard = permitsTransientKeyboard
        view.permitsGuideReturn = permitsGuideReturn
        view.isActive = active
        view.blankClick = blankClick
        if view.step != step {
            view.step = step
            if central { view.window?.makeFirstResponder(nil) }
        }
    }
    static func dismantleNSView(_ view: GateView, coordinator: ()) { view.stop() }

    final class GateView: NSView {
        var regions: [CGRect] = []
        var guideFrame = CGRect.zero
        var permitsMenu = false
        var permitsTransientKeyboard = false
        var permitsGuideReturn = false
        var isActive: () -> Bool = { true }
        var step: InteractiveOnboardingStep?
        var blankClick: OnboardingBlankClickHandler?
        private var pointerStartedInside = false
        private var blankStart: (point: CGPoint, step: InteractiveOnboardingStep?)?
        private weak var openPopover: NSPopover?
        private var popoverObservers: [NSObjectProtocol] = []
        private var monitor: Any?
        var isMonitoring: Bool { monitor != nil }
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow(); stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [
                .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged,
                .otherMouseDown, .otherMouseUp, .otherMouseDragged, .mouseMoved, .mouseEntered, .mouseExited,
                .scrollWheel, .keyDown, .keyUp
            ]) { [weak self] event in
                guard let self else { return event }
                return self.filter(event)
            }
            for name in [NSPopover.didShowNotification, NSPopover.didCloseNotification] {
                popoverObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    MainActor.assumeIsolated { self?.popoverChanged(note) }
                })
            }
        }
        /// The guide moves out of the way of an open popover (Wu's screenshots, 2026-12-10).
        private func popoverChanged(_ note: Notification) {
            guard let popover = note.object as? NSPopover, let blankClick else { return }
            if note.name == NSPopover.didCloseNotification {
                guard popover === openPopover else { return }
                openPopover = nil; blankClick.transientChanged(nil); return
            }
            guard let window, let shown = popover.contentViewController?.view.window,
                  shown.frame.intersects(window.frame) else { return }
            let base = CGRect(origin: CGPoint(x: shown.frame.minX - window.frame.minX, y: shown.frame.minY - window.frame.minY),
                              size: shown.frame.size)
            openPopover = popover; blankClick.transientChanged(convert(base, from: nil))
        }
        func filter(_ event: NSEvent) -> NSEvent? {
            guard isActive() else { return event }
            guard let window, event.window === window else { return event }
            if event.type == .keyDown || event.type == .keyUp {
                let command = event.modifierFlags.contains(.command)
                // Quitting remains normal so a half-finished session can be resumed.
                if command && event.charactersIgnoringModifiers == "q" { return event }
                if permitsMenu && !command { return event }
                if let editor = window.firstResponder as? NSTextView, let owner = editor.superview {
                    let frame = convert(owner.bounds, from: owner)
                    if Self.allowed(CGPoint(x: frame.midX, y: frame.midY), regions: regions),
                       !command || ["a", "c", "v", "x", "z"].contains(event.charactersIgnoringModifiers ?? "") { return event }
                }
                guard !command else { return nil }
                if permitsTransientKeyboard && [36, 48, 53, 123, 124, 125, 126].contains(event.keyCode) { return event }
                if event.keyCode == 36 && permitsGuideReturn { return event }
                // Inert controls are disabled in SwiftUI; Tab navigates the guide and allowed target only.
                if event.keyCode == 48 { return event }
                if let control = window.firstResponder as? NSControl {
                    let frame = convert(control.bounds, from: control)
                    if Self.allowed(CGPoint(x: frame.midX, y: frame.midY), regions: regions) { return event }
                }
                return nil
            }
            // The real modal already disables its background. Its backdrop must still
            // receive a click to cancel, as it does outside the guide.
            if permitsTransientKeyboard && [.leftMouseDown, .leftMouseUp].contains(event.type) { return event }
            // An exit only clears hover; swallowing it would leave the last target hovered.
            if event.type == .mouseExited { return event }
            if event.type == .leftMouseUp && pointerStartedInside { pointerStartedInside = false; return event }
            if event.type == .leftMouseDragged && pointerStartedInside { return event }
            let point = convert(event.locationInWindow, from: nil)
            // Native close/minimize and window resizing are outside the covered content.
            guard bounds.contains(point), !isWindowChrome(point) else { blankStart = nil; return event }
            let allowed = Self.allowed(point, regions: regions)
            if event.type == .leftMouseDown {
                pointerStartedInside = allowed
                // Ready steps, or an open popover that a blank click closes first.
                blankStart = allowed || blankClick == nil || (blankClick?.isReady() != true && openPopover?.isShown != true) ? nil : (point, step)
            }
            if event.type == .leftMouseUp, let start = blankStart {
                blankStart = nil
                // One click on the blank area, on the same step: not a drag, and not the click that closed a popover.
                if !allowed, start.step == step, hypot(point.x - start.point.x, point.y - start.point.y) < 8 {
                    DispatchQueue.main.async { [weak self] in self?.blankClicked() }
                }
            }
            return allowed ? event : nil
        }

        private func blankClicked() {
            guard isActive(), let blankClick, window != nil else { return }
            // An open popover closes first, as a click outside it would; its step then moves on by itself.
            if let openPopover, openPopover.isShown { openPopover.performClose(nil); return }
            if let press = blankClick.perform() { pressForUser(press) }
        }
        /// Presses the highlighted control the way the user would: the events go through this gate,
        /// the window and the control's own handler, which then moves the tour on.
        func pressForUser(_ press: OnboardingPress) {
            guard let window else { return }
            for event in Self.events(for: press.kind, at: convert(press.point, to: nil), windowNumber: window.windowNumber) {
                NSApp.postEvent(event, atStart: false)
            }
        }
        static func events(for kind: OnboardingPressKind, at location: CGPoint, windowNumber: Int) -> [NSEvent] {
            let sequence: [(NSEvent.EventType, Int)]
            switch kind {
            case .click: sequence = [(.leftMouseDown, 1), (.leftMouseUp, 1)]
            case .doubleClick: sequence = [(.leftMouseDown, 1), (.leftMouseUp, 1), (.leftMouseDown, 2), (.leftMouseUp, 2)]
            case .rightClick: sequence = [(.rightMouseDown, 1), (.rightMouseUp, 1)]
            }
            let time = ProcessInfo.processInfo.systemUptime
            return sequence.enumerated().compactMap { index, item in
                NSEvent.mouseEvent(with: item.0, location: location, modifierFlags: [], timestamp: time,
                                   windowNumber: windowNumber, context: nil, eventNumber: index, clickCount: item.1,
                                   pressure: [NSEvent.EventType.leftMouseDown, .rightMouseDown].contains(item.0) ? 1 : 0)
            }
        }

        static func allowed(_ point: CGPoint, regions: [CGRect]) -> Bool {
            regions.contains { !$0.isEmpty && $0.contains(point) }
        }
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard isActive(), !permitsTransientKeyboard else { return nil }
            let local = convert(point, from: superview)
            if isWindowChrome(local) { return nil }
            return Self.allowed(local, regions: regions) ? nil : super.hitTest(point)
        }
        private func isWindowChrome(_ point: CGPoint) -> Bool {
            guard let window else { return false }
            return !convert(window.contentLayoutRect, from: nil).contains(point)
        }
        override func mouseDown(with event: NSEvent) {}
        override func rightMouseDown(with event: NSEvent) {}
        override func scrollWheel(with event: NSEvent) {}
        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil
            popoverObservers.forEach { NotificationCenter.default.removeObserver($0) }; popoverObservers = []
            blankStart = nil
        }
        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
            popoverObservers.forEach { NotificationCenter.default.removeObserver($0) }
        }
    }
}

/// Extends the guide under the native titlebar without making a separate header area.
/// Native traffic lights stay above it; the original window appearance is restored on exit.
struct OnboardingWindowChrome: NSViewRepresentable {
    let isPresented: Bool
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.isPresented = isPresented }
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.restore() }
    final class Probe: NSView {
        var isPresented = false { didSet { apply() } }
        private weak var ownedWindow: NSWindow?
        private var originalTransparency: Bool?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow(); restore(); ownedWindow = window; apply()
        }
        private func apply() {
            guard isPresented, let ownedWindow else { restore(); return }
            if originalTransparency == nil { originalTransparency = ownedWindow.titlebarAppearsTransparent }
            ownedWindow.titlebarAppearsTransparent = true
        }
        func restore() {
            if let originalTransparency { ownedWindow?.titlebarAppearsTransparent = originalTransparency }
            originalTransparency = nil
        }
    }
}

/// Blocks the existing Finder delegate before it starts provider loading / drag feedback.
@MainActor
struct OnboardingFinderDropGate: DropDelegate {
    let coordinator: OnboardingCoordinator?
    let base: FinderDropDelegate
    private var allowed: Bool { coordinator?.isPresented != true }
    func validateDrop(info: DropInfo) -> Bool { allowed && base.validateDrop(info: info) }
    func dropEntered(info: DropInfo) { if allowed { base.dropEntered(info: info) } }
    func dropUpdated(info: DropInfo) -> DropProposal? { allowed ? base.dropUpdated(info: info) : DropProposal(operation: .forbidden) }
    func dropExited(info: DropInfo) { if allowed { base.dropExited(info: info) } }
    func performDrop(info: DropInfo) -> Bool { allowed && base.performDrop(info: info) }
}
