import AppKit
import CoreGraphics

/// A left-button gesture forwarded from the desktop to a wallpaper.
enum DesktopPointerPhase: Equatable, Sendable {
    case down, dragged, up
}

/// A wallpaper renderer that reacts to clicks, scrolling and the cursor on the desktop (1.1.4). Its window stays
/// click-through: `DesktopPointerForwarder` watches the events other apps receive and passes on the ones over the desktop.
@MainActor
protocol DesktopPointerReceiver: AnyObject {
    /// The view the wallpaper shows in its desktop window.
    var pointerTargetView: NSView { get }
    /// Scenes have no scroll input.
    var acceptsDesktopScroll: Bool { get }
    /// `screenPoint` is in AppKit screen coordinates. A gesture that starts on the desktop is followed to its release.
    func desktopPointer(_ phase: DesktopPointerPhase, at screenPoint: CGPoint, clickCount: Int)
    func desktopScroll(_ event: NSEvent, at screenPoint: CGPoint)
    /// Settings › 播放 switched forwarding on or off; called once when the receiver registers.
    func desktopPointerForwardingChanged(_ enabled: Bool)
    /// The cursor moved over the desktop on this wallpaper (hover highlights, hover scripts).
    func desktopHover(at screenPoint: CGPoint)
    /// The cursor left: it is over a window, the Dock, the menu bar, another display, or forwarding stopped.
    func desktopHoverEnded()
    /// The clickable part under the cursor (a link, a button, a scene layer with a click script) in screen coordinates,
    /// or nil. Answers from what the wallpaper already knows; a web page that learns more later calls
    /// `DesktopPointerForwarder.interactiveRegionsChanged`.
    func interactiveRegion(at screenPoint: CGPoint) -> CGRect?
}

/// Whether a click lands on the desktop itself. Asks the window server which window a mouse-down at the point would
/// hit (click-through windows, such as Kinetic's wallpaper and overlays, are skipped) and reads only that window's
/// level from the window list: no Screen Recording or Accessibility permission. Probe on macOS 27 (2026-12-18, in the
/// sandboxed app): exposed desktop hits Finder's desktop window at the icon level; the Dock (20), the menu bar (24),
/// app windows (0) and desktop widgets (Notification Center, icon level + 1) are reported as themselves.
enum DesktopHitClassifier {
    static let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))

    /// The desktop is everything at or below Finder's icon level: its desktop and icon window, the system wallpaper,
    /// the reveal-desktop window and the window server's own desktop.
    static func isDesktop(_ windowInfo: [String: Any]?) -> Bool {
        guard let layer = layer(of: windowInfo) else { return false }
        return layer <= iconLevel
    }

    static func layer(of windowInfo: [String: Any]?) -> Int? {
        (windowInfo?[kCGWindowLayer as String] as? NSNumber)?.intValue
    }

    /// The window a mouse-down at the point would hit, looking through `own` (Kinetic's interaction panels while they
    /// take clicks); 0 when there is none.
    static func window(at screenPoint: CGPoint, skipping own: Set<Int>) -> Int {
        var number = NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0)
        var steps = 0
        while number > 0, own.contains(number), steps < 8 {
            number = NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: number)
            steps += 1
        }
        return number
    }

    static func windowInfo(number: Int) -> [String: Any]? {
        (CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(number)) as? [[String: Any]])?.first
    }
}

/// Passes clicks, drags, scrolling and the cursor on the desktop to the scene or web wallpaper under it (Wu,
/// 2026-12-18: desktop icons, the desktop menu and selection keep working; a click on an icon reaches the wallpaper too).
/// One global monitor while forwarding is on and a scene or web wallpaper is alive; it sees only events other apps
/// receive, so events on Kinetic's own windows are never forwarded twice. Mouse events need no permission for a
/// global monitor. Over a clickable part of the wallpaper an interaction panel (`DesktopInteractionPanel`) takes the
/// click instead of Finder, so macOS does not sweep the windows away ("click wallpaper to reveal desktop").
@MainActor
final class DesktopPointerForwarder {
    static let shared = DesktopPointerForwarder()

    /// Settings › 播放 「让壁纸响应桌面上的点击和滚动」, on by default.
    var isEnabled = true {
        didSet {
            guard isEnabled != oldValue else { return }
            for receiver in liveReceivers { receiver.desktopPointerForwardingChanged(isEnabled) }
            if !isEnabled { endHover(); closePanels() }
            updateMonitor()
        }
    }
    /// Tests replace these.
    var isDesktopAt: (CGPoint) -> Bool = { _ in false }
    var isEditingWidgets: () -> Bool = { DesktopLayerOrdering.editingWidgets }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var makePanel: (CGRect) -> DesktopInteractionPanel = { DesktopInteractionPanel(frame: $0) }
    /// True while the global monitor is installed.
    var isMonitoring: Bool { monitor != nil }

    private final class Entry {
        weak var receiver: (any DesktopPointerReceiver)?
        init(_ receiver: any DesktopPointerReceiver) { self.receiver = receiver }
    }
    private var entries: [Entry] = []
    private var monitor: Any?
    private weak var pressTarget: (any DesktopPointerReceiver)?
    private weak var scrollTarget: (any DesktopPointerReceiver)?
    private weak var hoverTarget: (any DesktopPointerReceiver)?
    /// A plain mouse wheel sends phase-less events; the decision for one spot is reused briefly instead of asking the
    /// window server for every tick.
    private var lastWheel: (point: CGPoint, time: TimeInterval)?
    static let wheelDecisionLifetime: TimeInterval = 0.3
    /// Cursor moves arrive at the event rate (up to 120 a second and more); they are handled at most once per frame.
    static let hoverInterval: TimeInterval = 1.0 / 60
    private var pendingHover: CGPoint?
    private var hoverScheduled = false
    private var lastHoverTime: TimeInterval = -.infinity
    private var lastHoverPoint: CGPoint?
    /// One interaction panel per wallpaper window, made the first time a clickable part is under the cursor there, and
    /// moved over each part in turn.
    private var panels: [ObjectIdentifier: DesktopInteractionPanel] = [:]
    /// Window levels rarely change; a short cache keeps cursor moves to one window-server question.
    private var layerCache: [Int: (layer: Int?, time: TimeInterval)] = [:]

    private var liveReceivers: [any DesktopPointerReceiver] { entries.compactMap(\.receiver) }

    init() {
        isDesktopAt = { [unowned self] point in self.classify(point) }
    }

    /// The newest registration wins where wallpapers overlap (a crossfade's incoming wallpaper plays last).
    func register(_ receiver: any DesktopPointerReceiver) {
        entries.removeAll { $0.receiver == nil || $0.receiver === receiver }
        entries.append(Entry(receiver))
        receiver.desktopPointerForwardingChanged(isEnabled)
        updateMonitor()
    }

    func unregister(_ receiver: any DesktopPointerReceiver) {
        entries.removeAll { $0.receiver == nil || $0.receiver === receiver }
        if pressTarget === receiver { pressTarget = nil }
        if scrollTarget === receiver { scrollTarget = nil }
        if hoverTarget === receiver { hoverTarget = nil }
        for panel in panels.values where panel.receiver === receiver { panel.releaseClicks() }
        prunePanels()
        updateMonitor()
    }

    private func updateMonitor() {
        let wanted = isEnabled && !liveReceivers.isEmpty
        if wanted, monitor == nil {
            monitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .scrollWheel, .mouseMoved]
            ) { [weak self] event in self?.handle(event) }
        } else if !wanted, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
            pressTarget = nil
            scrollTarget = nil
            endHover()
            closePanels()
        }
    }

    /// Global-monitor events carry no window: their location is already in screen coordinates.
    func handle(_ event: NSEvent) {
        let point = event.window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? event.locationInWindow
        switch event.type {
        case .leftMouseDown: pointer(.down, at: point, clickCount: event.clickCount)
        case .leftMouseDragged: pointer(.dragged, at: point, clickCount: event.clickCount)
        case .leftMouseUp:
            pointer(.up, at: point, clickCount: event.clickCount)
            mouseMoved(to: point)
        case .scrollWheel: scroll(event, at: point, phase: event.phase, momentumPhase: event.momentumPhase)
        case .mouseMoved: mouseMoved(to: point)
        default: break
        }
    }

    func pointer(_ phase: DesktopPointerPhase, at point: CGPoint, clickCount: Int) {
        guard isEnabled else { return }
        switch phase {
        case .down:
            pressTarget = nil
            // Cheapest test first: most clicks land where no scene or web wallpaper is showing.
            guard let receiver = receiver(at: point, scroll: false), !isEditingWidgets(), isDesktopAt(point) else { return }
            pressTarget = receiver
            receiver.desktopPointer(.down, at: point, clickCount: clickCount)
        case .dragged:
            pressTarget?.desktopPointer(.dragged, at: point, clickCount: clickCount)
        case .up:
            let receiver = pressTarget
            pressTarget = nil
            receiver?.desktopPointer(.up, at: point, clickCount: clickCount)
        }
    }

    /// A trackpad gesture (and its momentum) stays with the wallpaper it started on; it is decided when it begins.
    func scroll(_ event: NSEvent, at point: CGPoint, phase: NSEvent.Phase, momentumPhase: NSEvent.Phase) {
        guard isEnabled else { return }
        let begins = phase.contains(.began) || phase.contains(.mayBegin)
        let continues = !begins && (!phase.isEmpty || !momentumPhase.isEmpty)
        if continues {
            scrollTarget?.desktopScroll(event, at: point)
            return
        }
        let time = now()
        let isWheel = phase.isEmpty && momentumPhase.isEmpty
        if isWheel, let last = lastWheel, last.point == point, time - last.time < Self.wheelDecisionLifetime {
            scrollTarget?.desktopScroll(event, at: point)
            return
        }
        lastWheel = isWheel ? (point, time) : nil
        scrollTarget = nil
        guard let receiver = receiver(at: point, scroll: true), !isEditingWidgets(), isDesktopAt(point) else { return }
        scrollTarget = receiver
        receiver.desktopScroll(event, at: point)
    }

    /// The wallpaper whose desktop window shows it at `point`. Views elsewhere (previews) never match.
    func receiver(at point: CGPoint, scroll: Bool) -> (any DesktopPointerReceiver)? {
        for receiver in liveReceivers.reversed() where !scroll || receiver.acceptsDesktopScroll {
            let view = receiver.pointerTargetView
            guard let window = view.window as? DesktopWallpaperWindow, window.isVisible, !view.isHiddenOrHasHiddenAncestor else { continue }
            if window.convertToScreen(view.convert(view.bounds, to: nil)).contains(point) { return receiver }
        }
        return nil
    }

    // MARK: Hover and the interaction layer

    /// A cursor move from the global monitor; handled at most once per `hoverInterval`, with the latest position.
    func mouseMoved(to point: CGPoint) {
        guard isEnabled else { return }
        pendingHover = point
        guard !hoverScheduled else { return }
        hoverScheduled = true
        let delay = max(0, lastHoverTime + Self.hoverInterval - now())
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated { self?.flushHover() }
        }
    }

    private func flushHover() {
        hoverScheduled = false
        guard let point = pendingHover else { return }
        pendingHover = nil
        lastHoverTime = now()
        updateHover(at: point)
    }

    /// Hover and the interaction layer for the cursor at `point`. Nothing changes during a press: the gesture stays
    /// with the wallpaper (or the app) it started on.
    func updateHover(at point: CGPoint) {
        lastHoverPoint = point
        guard isEnabled, pressTarget == nil else { return }
        var target: (any DesktopPointerReceiver)?
        if let receiver = receiver(at: point, scroll: false), !isEditingWidgets(), isDesktopAt(point) { target = receiver }
        if hoverTarget !== target {
            hoverTarget?.desktopHoverEnded()
            hoverTarget = target
        }
        guard let target else { return capture(nil, for: nil) }
        target.desktopHover(at: point)
        updateCapture(for: target, at: point)
    }

    /// A wallpaper learned more about its clickable parts (a web page answers asynchronously): decide again for the
    /// cursor's last position.
    func interactiveRegionsChanged(_ receiver: any DesktopPointerReceiver) {
        guard isEnabled, receiver === hoverTarget, pressTarget == nil, let point = lastHoverPoint else { return }
        updateCapture(for: receiver, at: point)
    }

    /// The panel that takes clicks right now, if any.
    var capturingPanel: DesktopInteractionPanel? { panels.values.first(where: \.isTakingClicks) }

    private func updateCapture(for target: any DesktopPointerReceiver, at point: CGPoint) {
        guard let window = target.pointerTargetView.window as? DesktopWallpaperWindow,
              let region = target.interactiveRegion(at: point), region.contains(point),
              Self.isClickablePart(region, of: window.frame) else { return capture(nil, for: nil) }
        capture(panel(for: window), on: region.intersection(window.frame), for: target)
    }

    /// Parts covering more than half of the display (a full-screen canvas, the page itself, a scene-wide click
    /// effect) stay passive: the click goes to the desktop and the wallpaper both.
    static func isClickablePart(_ region: CGRect, of display: CGRect) -> Bool {
        let part = region.intersection(display)
        guard !part.isNull, part.width > 0, part.height > 0, display.width > 0, display.height > 0 else { return false }
        return part.width * part.height <= display.width * display.height / 2
    }

    private func capture(_ panel: DesktopInteractionPanel?, on part: CGRect = .zero, for receiver: (any DesktopPointerReceiver)?) {
        for other in panels.values where other !== panel { other.releaseClicks() }
        if let panel, let receiver { panel.takeClicks(on: part, for: receiver) }
    }

    private func panel(for window: DesktopWallpaperWindow) -> DesktopInteractionPanel {
        prunePanels()
        let key = ObjectIdentifier(window)
        if let panel = panels[key] { return panel }
        let panel = makePanel(window.frame)
        panel.forwarder = self
        panels[key] = panel
        return panel
    }

    /// Wallpaper windows are replaced when the desktop level changes (Edit Widgets) or a display goes away.
    private func prunePanels() {
        let live = Set(liveReceivers.compactMap { $0.pointerTargetView.window.map(ObjectIdentifier.init) })
        for (key, panel) in panels where !live.contains(key) {
            panel.close()
            panels[key] = nil
        }
    }

    private func closePanels() {
        for panel in panels.values { panel.close() }
        panels.removeAll()
    }

    private func endHover() {
        hoverTarget?.desktopHoverEnded()
        hoverTarget = nil
        pendingHover = nil
        capture(nil, for: nil)
    }

    /// The window server's answer, looking through Kinetic's panels while they take clicks.
    private func classify(_ point: CGPoint) -> Bool {
        let own = Set(panels.values.filter(\.isTakingClicks).map(\.windowNumber))
        let number = DesktopHitClassifier.window(at: point, skipping: own)
        // No window at all over a wallpaper (Finder's desktop switched off): nothing else takes the click.
        guard number > 0 else { return true }
        let time = now()
        let layer: Int?
        if let cached = layerCache[number], time - cached.time < 1 {
            layer = cached.layer
        } else {
            layer = DesktopHitClassifier.layer(of: DesktopHitClassifier.windowInfo(number: number))
            if layerCache.count > 64 { layerCache.removeAll() }
            layerCache[number] = (layer, time)
        }
        return layer.map { $0 <= DesktopHitClassifier.iconLevel } ?? false
    }

    // MARK: Events the interaction panel took

    func panelPointer(_ phase: DesktopPointerPhase, at point: CGPoint, clickCount: Int,
                      receiver: (any DesktopPointerReceiver)?) {
        guard isEnabled else { return }
        switch phase {
        case .down:
            guard let receiver else { return }
            pressTarget = receiver
            receiver.desktopPointer(.down, at: point, clickCount: clickCount)
        case .dragged:
            pointer(.dragged, at: point, clickCount: clickCount)
        case .up:
            pointer(.up, at: point, clickCount: clickCount)
            updateHover(at: point)
        }
    }

    func panelScroll(_ event: NSEvent, at point: CGPoint, receiver: (any DesktopPointerReceiver)?) {
        guard isEnabled, let receiver, receiver.acceptsDesktopScroll else { return }
        scrollTarget = receiver
        receiver.desktopScroll(event, at: point)
    }
}
