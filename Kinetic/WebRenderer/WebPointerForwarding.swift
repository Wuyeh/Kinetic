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
    /// Real mouse moves reach the page while the cursor is over the desktop (CSS :hover, hover effects); the old
    /// script-dispatched 「鼠标移动交互」 moves pause meanwhile, so the page never gets both.
    var isHovering = false
    /// The page's last answer about the clickable element under the cursor, in CSS pixels.
    var region: WebInteractiveRegion?
    var regionQueryInFlight = false
    var pendingRegionQuery: CGPoint?

    mutating func noteClick(at time: TimeInterval) { lastClick = time }

    /// True at most once per forwarded click.
    mutating func allowsExternalOpen(_ url: URL?, at time: TimeInterval) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", url.host?.isEmpty == false,
              let lastClick, time >= lastClick, time - lastClick <= Self.linkWindow else { return false }
        self.lastClick = nil
        return true
    }
}

/// The clickable element (or none) the page found at `point`; both in CSS pixels of the viewport.
struct WebInteractiveRegion: Equatable {
    /// Answers older than this are asked again while the cursor stays on the element (animated pages).
    static let lifetime: TimeInterval = 0.5
    var rect: CGRect?
    var point: CGPoint
    var time: TimeInterval

    /// The element's rectangle when it still answers for `point`; nil when nothing is clickable there.
    /// `isCurrent` is false when the page should be asked (again).
    func answer(for point: CGPoint, at time: TimeInterval) -> (rect: CGRect?, isCurrent: Bool) {
        let fresh = time - self.time <= Self.lifetime
        if let rect, rect.contains(point) { return (rect, fresh) }
        return (nil, rect == nil && point == self.point && fresh)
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
    /// WKWebView does not take cursor moves itself; the owner of its tracking area does (macOS 27).
    @MainActor static func trackingOwner(of webView: WKWebView) -> NSObject? {
        webView.trackingAreas.first { $0.options.contains(.mouseMoved) }?.owner as? NSObject
    }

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

extension WebRenderer {
    /// Document start, main frame: notes which elements get click-type listeners, and answers which clickable element
    /// is at a point. Clickable: links, buttons, form controls, labels, summary, role=button/link, on…= handlers, click /
    /// mousedown / pointerdown / mouseup / pointerup / touchstart listeners, and the outermost element of a
    /// cursor:pointer area. The page keeps working as before: listeners are registered unchanged.
    static let interactiveRegionScript = #"""
    (() => {
      if (window.__kineticInteractiveRect) return;
      const listened = new WeakSet();
      const types = new Set(['click', 'dblclick', 'mousedown', 'mouseup', 'pointerdown', 'pointerup', 'touchstart']);
      const add = EventTarget.prototype.addEventListener;
      const wrapped = function addEventListener(type, listener, options) {
        try { if (this instanceof Element && types.has(String(type).toLowerCase())) listened.add(this); } catch (_) {}
        return add.apply(this, arguments);
      };
      try { EventTarget.prototype.addEventListener = wrapped; } catch (_) {}
      const tags = new Set(['BUTTON', 'INPUT', 'SELECT', 'TEXTAREA', 'LABEL', 'SUMMARY', 'OPTION']);
      const cursor = el => { try { return getComputedStyle(el).cursor; } catch (_) { return ''; } };
      const clickable = el => {
        if (listened.has(el) || tags.has(el.tagName)) return true;
        if (el.tagName === 'A' && el.hasAttribute('href')) return true;
        const role = el.getAttribute('role');
        if (role === 'button' || role === 'link') return true;
        if (el.onclick || el.onmousedown || el.onmouseup || el.onpointerdown || el.onpointerup) return true;
        return cursor(el) === 'pointer' && !(el.parentElement && cursor(el.parentElement) === 'pointer');
      };
      Object.defineProperty(window, '__kineticInteractiveRect', { value: (x, y) => {
        for (let el = document.elementFromPoint(x, y); el; el = el.parentElement) {
          if (clickable(el)) { const r = el.getBoundingClientRect(); return [r.left, r.top, r.width, r.height]; }
        }
        return null;
      } });
    })();
    """#

    /// The cursor's CSS point in the page, or nil off the page (margins of rotated or scaled-down content).
    fileprivate func cssPoint(at screenPoint: CGPoint) -> CGPoint? {
        guard let window = contentView.window, let webView = forwardingWebView else { return nil }
        let local = contentView.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        return WebAdvancedPolicy.mousePoint(local, size: contentView.bounds.size, options: options, pageZoom: webView.pageZoom)
    }

    /// A CSS rectangle of the page on screen, through the presentation transform.
    fileprivate func screenRect(css rect: CGRect) -> CGRect? {
        guard let window = contentView.window, let webView = forwardingWebView else { return nil }
        let size = contentView.bounds.size, zoom = webView.pageZoom
        let corners = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                       CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)]
            .map { WebAdvancedPolicy.presentedPoint(CGPoint(x: $0.x * zoom, y: size.height - $0.y * zoom), size: size, options: options) }
        guard let minX = corners.map(\.x).min(), let maxX = corners.map(\.x).max(),
              let minY = corners.map(\.y).min(), let maxY = corners.map(\.y).max() else { return nil }
        let local = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        return window.convertToScreen(contentView.convert(local, to: nil))
    }

    fileprivate func askForRegion(at point: CGPoint) {
        pointerState.pendingRegionQuery = point
        guard !pointerState.regionQueryInFlight else { return }
        runRegionQuery()
    }

    private func runRegionQuery() {
        guard let point = pointerState.pendingRegionQuery, let webView = forwardingWebView else { return }
        pointerState.pendingRegionQuery = nil
        pointerState.regionQueryInFlight = true
        Task { @MainActor [weak self, weak webView] in
            let value = try? await webView?.callAsyncJavaScript(
                "return window.__kineticInteractiveRect ? window.__kineticInteractiveRect(x, y) : null",
                arguments: ["x": Double(point.x), "y": Double(point.y)], in: nil, contentWorld: .page)
            guard let self else { return }
            self.pointerState.regionQueryInFlight = false
            guard webView != nil, webView === self.forwardingWebView else { return }
            let numbers = (value as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue }
            let rect = numbers.flatMap { $0.count == 4 && $0[2] > 0 && $0[3] > 0
                ? CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) : nil }
            self.pointerState.region = WebInteractiveRegion(rect: rect, point: point, time: ProcessInfo.processInfo.systemUptime)
            if self.pointerState.pendingRegionQuery != nil { self.runRegionQuery() }
            DesktopPointerForwarder.shared.interactiveRegionsChanged(self)
        }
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
        // A click may change the page; its clickable parts are asked for again.
        pointerState.region = nil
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
        pointerState.region = nil
        webView.scrollWheel(with: scroll)
    }

    /// Real mouse moves, so CSS :hover and the page's own hover effects work as in a browser. WebKit takes moves
    /// through the owner of its tracking area, and only when the page is the topmost view under the cursor.
    func desktopHover(at screenPoint: CGPoint) {
        guard let webView = forwardingWebView,
              let target = WebPointerTarget(view: contentView, screenPoint: screenPoint, options: options), target.isInside,
              let owner = WebPointerEvents.trackingOwner(of: webView),
              let event = NSEvent.mouseEvent(with: .mouseMoved, location: target.windowPoint, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 0, pressure: 0)
        else { return desktopHoverEnded() }
        pointerState.isHovering = true
        contentView.hitTestsPage = true
        _ = owner.perform(#selector(NSResponder.mouseMoved(with:)), with: event)
        contentView.hitTestsPage = false
    }

    /// The cursor left: hover highlights clear (mouseout / mouseleave reach the page).
    func desktopHoverEnded() {
        guard pointerState.isHovering else { return }
        pointerState.isHovering = false
        guard let webView = forwardingWebView, let window = contentView.window,
              let owner = WebPointerEvents.trackingOwner(of: webView),
              let event = NSEvent.enterExitEvent(with: .mouseExited, location: NSPoint(x: -1, y: -1), modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 0, trackingNumber: 0, userData: nil) else { return }
        _ = owner.perform(#selector(NSResponder.mouseExited(with:)), with: event)
    }

    func interactiveRegion(at screenPoint: CGPoint) -> CGRect? {
        guard let point = cssPoint(at: screenPoint) else { return nil }
        let time = ProcessInfo.processInfo.systemUptime
        let answer = pointerState.region?.answer(for: point, at: time) ?? (rect: nil, isCurrent: false)
        if !answer.isCurrent { askForRegion(at: point) }
        return answer.rect.flatMap { screenRect(css: $0) }
    }

    /// A clicked https link or a page's request for a new window: the default browser, right after a forwarded click only.
    func openExternallyIfClicked(_ url: URL?) {
        guard pointerState.allowsExternalOpen(url, at: ProcessInfo.processInfo.systemUptime), let url else { return }
        Self.openExternalURL(url)
    }
}
