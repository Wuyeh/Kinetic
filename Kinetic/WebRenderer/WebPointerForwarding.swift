import AppKit
import WebKit

/// Clicks forwarded to one web wallpaper (1.1.4), and the link rule that goes with them: a page may send the user to
/// the default browser only for an https URL, only within `linkWindow` seconds of a forwarded click, and only once per
/// click, whether by a clicked link, `target=_blank` or `window.open`. Script navigation alone never leaves the wallpaper.
struct WebPointerState {
    static let linkWindow: TimeInterval = 1
    /// A press was delivered to the page and its release is still to come.
    var isPressed = false
    private(set) var lastClick: TimeInterval?

    mutating func noteClick(at time: TimeInterval) { lastClick = time }

    /// True at most once per forwarded click.
    mutating func allowsExternalOpen(_ url: URL?, at time: TimeInterval) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", url.host?.isEmpty == false,
              let lastClick, time >= lastClick, time - lastClick <= Self.linkWindow else { return false }
        self.lastClick = nil
        return true
    }
}

/// Where a screen point lands in a web wallpaper's untransformed web view (pan, rotation and scale undone).
struct WebPointerTarget: Equatable {
    /// In the wallpaper window's coordinates, where WebKit converts an event's location from.
    let windowPoint: CGPoint
    let windowNumber: Int
    let isInside: Bool

    @MainActor init?(view: NSView, screenPoint: CGPoint, options: WebPlaybackOptions) {
        guard let window = view.window else { return nil }
        let local = view.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        guard let point = WebAdvancedPolicy.viewPoint(local, size: view.bounds.size, options: options) else { return nil }
        windowPoint = view.convert(point, to: nil)
        windowNumber = window.windowNumber
        isInside = point.x >= 0 && point.x < view.bounds.width && point.y >= 0 && point.y < view.bounds.height
    }
}

/// Real AppKit events for WebKit, so the page gets trusted DOM events and user activation (links, media, popups).
enum WebPointerEvents {
    static func mouseEvent(_ phase: DesktopPointerPhase, target: WebPointerTarget, clickCount: Int,
                           timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) -> NSEvent? {
        let type: NSEvent.EventType = switch phase {
        case .down: .leftMouseDown
        case .dragged: .leftMouseDragged
        case .up: .leftMouseUp
        }
        return NSEvent.mouseEvent(with: type, location: target.windowPoint, modifierFlags: [], timestamp: timestamp,
                                  windowNumber: target.windowNumber, context: nil, eventNumber: 0,
                                  clickCount: max(1, clickCount), pressure: phase == .up ? 0 : 1)
    }

    /// A copy of a scroll event (deltas, trackpad phases and momentum kept) placed at `windowPoint`. AppKit has no
    /// scroll-event initializer, so the copy goes through Core Graphics; a window-less event reports its location in
    /// screen coordinates, and WebKit reads that location as a window point, so the copy sits where the window point is.
    static func scrollEvent(copying event: NSEvent, windowPoint: CGPoint) -> NSEvent? {
        guard let copy = event.cgEvent?.copy() else { return nil }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height
        copy.location = CGPoint(x: windowPoint.x, y: primaryHeight - windowPoint.y)
        return NSEvent(cgEvent: copy)
    }
}

extension WebRenderer: DesktopPointerReceiver {
    /// Opens a URL a page asked for in the default browser; tests replace it.
    static var openExternalURL: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }

    var pointerTargetView: NSView { contentView }
    var acceptsDesktopScroll: Bool { true }
    func desktopPointerForwardingChanged(_ enabled: Bool) {}

    func desktopPointer(_ phase: DesktopPointerPhase, at screenPoint: CGPoint, clickCount: Int) {
        guard let webView = forwardingWebView,
              let target = WebPointerTarget(view: contentView, screenPoint: screenPoint, options: options) else { return }
        switch phase {
        case .down:
            // Rotated or scaled-down content leaves parts of the display empty.
            guard target.isInside else { return }
            pointerState.isPressed = true
        case .dragged, .up:
            guard pointerState.isPressed else { return }
            if phase == .up { pointerState.isPressed = false }
        }
        guard let event = WebPointerEvents.mouseEvent(phase, target: target, clickCount: clickCount) else { return }
        if phase != .dragged { pointerState.noteClick(at: event.timestamp) }
        switch phase {
        case .down: webView.mouseDown(with: event)
        case .dragged: webView.mouseDragged(with: event)
        case .up: webView.mouseUp(with: event)
        }
    }

    func desktopScroll(_ event: NSEvent, at screenPoint: CGPoint) {
        guard let webView = forwardingWebView,
              let target = WebPointerTarget(view: contentView, screenPoint: screenPoint, options: options), target.isInside,
              let scroll = WebPointerEvents.scrollEvent(copying: event, windowPoint: target.windowPoint) else { return }
        webView.scrollWheel(with: scroll)
    }

    /// A clicked https link or a page's request for a new window: the default browser, right after a forwarded click only.
    func openExternallyIfClicked(_ url: URL?) {
        guard pointerState.allowsExternalOpen(url, at: ProcessInfo.processInfo.systemUptime), let url else { return }
        Self.openExternalURL(url)
    }
}
