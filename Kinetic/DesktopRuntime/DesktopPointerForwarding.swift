import AppKit
import CoreGraphics

/// A left-button gesture forwarded from the desktop to a wallpaper.
enum DesktopPointerPhase: Equatable, Sendable {
    case down, dragged, up
}

/// A wallpaper renderer that reacts to clicks and scrolling on the desktop (1.1.4). Its window stays click-through:
/// `DesktopPointerForwarder` watches the clicks other apps receive and passes on the ones that land on the desktop.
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
        guard let layer = (windowInfo?[kCGWindowLayer as String] as? NSNumber)?.intValue else { return false }
        return layer <= iconLevel
    }

    static func isDesktop(at screenPoint: CGPoint) -> Bool {
        let number = NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0)
        // No window at all over a wallpaper (Finder's desktop switched off): nothing else takes the click.
        guard number > 0 else { return true }
        return isDesktop(windowInfo(number: number))
    }

    static func windowInfo(number: Int) -> [String: Any]? {
        (CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(number)) as? [[String: Any]])?.first
    }
}

/// Passes clicks, drags and scrolling on the desktop to the scene or web wallpaper under the cursor (Wu, 2026-12-18:
/// desktop icons, the desktop menu and selection keep working; a click on an icon reaches the wallpaper too).
/// One global monitor while forwarding is on and a scene or web wallpaper is alive; it sees only events other apps
/// receive, so clicks on Kinetic's own windows are never forwarded. Mouse events need no permission for a global monitor.
@MainActor
final class DesktopPointerForwarder {
    static let shared = DesktopPointerForwarder()

    /// Settings › 播放 「让壁纸响应桌面上的点击和滚动」, on by default.
    var isEnabled = true {
        didSet {
            guard isEnabled != oldValue else { return }
            for receiver in liveReceivers { receiver.desktopPointerForwardingChanged(isEnabled) }
            updateMonitor()
        }
    }
    /// Tests replace these.
    var isDesktopAt: (CGPoint) -> Bool = DesktopHitClassifier.isDesktop(at:)
    var isEditingWidgets: () -> Bool = { DesktopLayerOrdering.editingWidgets }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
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
    /// A plain mouse wheel sends phase-less events; the decision for one spot is reused briefly instead of asking the
    /// window server for every tick.
    private var lastWheel: (point: CGPoint, time: TimeInterval)?
    static let wheelDecisionLifetime: TimeInterval = 0.3

    private var liveReceivers: [any DesktopPointerReceiver] { entries.compactMap(\.receiver) }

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
        updateMonitor()
    }

    private func updateMonitor() {
        let wanted = isEnabled && !liveReceivers.isEmpty
        if wanted, monitor == nil {
            monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .scrollWheel]) {
                [weak self] event in self?.handle(event)
            }
        } else if !wanted, let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
            pressTarget = nil
            scrollTarget = nil
        }
    }

    /// Global-monitor events carry no window: their location is already in screen coordinates.
    func handle(_ event: NSEvent) {
        let point = event.window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? event.locationInWindow
        switch event.type {
        case .leftMouseDown: pointer(.down, at: point, clickCount: event.clickCount)
        case .leftMouseDragged: pointer(.dragged, at: point, clickCount: event.clickCount)
        case .leftMouseUp: pointer(.up, at: point, clickCount: event.clickCount)
        case .scrollWheel: scroll(event, at: point, phase: event.phase, momentumPhase: event.momentumPhase)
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
}
