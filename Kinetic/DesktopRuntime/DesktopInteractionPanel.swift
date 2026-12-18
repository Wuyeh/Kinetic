import AppKit

/// An invisible window just above Finder's desktop icons (Wu, 2026-12-18), over the clickable part of the wallpaper
/// under the cursor (a link, a button, a scene layer with a click script). It takes clicks only while the cursor is on
/// that part: the click then reaches the wallpaper instead of Finder, so macOS does not sweep the windows away ("click
/// wallpaper to reveal desktop") and starts no selection. Everywhere else, and whenever forwarding is off, it lets
/// every event through. It covers only that part, so nothing beyond it can ever be blocked. It never draws, never
/// becomes key and never activates Kinetic. Trade-off: a desktop icon on a clickable spot cannot be clicked there.
@MainActor
final class DesktopInteractionPanel: NSPanel {
    /// One above Finder's icon level, so Finder cannot order its icon window over it; macOS's desktop widgets share
    /// this level, and every app window, the Dock and the menu bar are far above.
    static let panelLevel = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)

    weak var forwarder: DesktopPointerForwarder?
    /// The wallpaper the clicks go to while the panel takes them.
    private(set) weak var receiver: (any DesktopPointerReceiver)?
    var isTakingClicks: Bool { !ignoresMouseEvents }

    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone, .fullScreenDisallowsTiling]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = true
        acceptsMouseMovedEvents = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        canHide = false
        isMovable = false
        isExcludedFromWindowsMenu = true
        isRestorable = false
        isReleasedWhenClosed = false
        tabbingMode = .disallowed
        animationBehavior = .none
        setAccessibilityElement(false)
        contentView = DesktopInteractionView(frame: NSRect(origin: .zero, size: frame.size))
        // Last: NSPanel's floating-panel setting resets the level.
        level = Self.panelLevel
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    /// The desktop includes the menu bar and Dock areas, like the wallpaper window.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// Takes the clicks on `part` (screen coordinates) for `receiver`. Set explicitly, `ignoresMouseEvents = false`
    /// makes even this clear window catch clicks.
    func takeClicks(on part: CGRect, for receiver: any DesktopPointerReceiver) {
        self.receiver = receiver
        if frame != part { setFrame(part, display: false) }
        if ignoresMouseEvents { ignoresMouseEvents = false }
        if !isVisible { orderFrontRegardless() }
    }

    func releaseClicks() {
        receiver = nil
        if !ignoresMouseEvents { ignoresMouseEvents = true }
    }

    fileprivate func pointer(_ phase: DesktopPointerPhase, _ event: NSEvent) {
        forwarder?.panelPointer(phase, at: convertPoint(toScreen: event.locationInWindow),
                                clickCount: event.clickCount, receiver: receiver)
    }

    fileprivate func scroll(_ event: NSEvent) {
        forwarder?.panelScroll(event, at: convertPoint(toScreen: event.locationInWindow), receiver: receiver)
    }

    /// Moves over the panel reach Kinetic, not the global monitor; they are handled at once. Leaving the panel is
    /// leaving the clickable part: it lets go.
    fileprivate func moved(_ event: NSEvent) {
        forwarder?.updateHover(at: convertPoint(toScreen: event.locationInWindow))
    }
}

private final class DesktopInteractionView: NSView {
    private var tracking: NSTrackingArea?
    private var panel: DesktopInteractionPanel? { window as? DesktopInteractionPanel }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseDown(with event: NSEvent) { panel?.pointer(.down, event) }
    override func mouseDragged(with event: NSEvent) { panel?.pointer(.dragged, event) }
    override func mouseUp(with event: NSEvent) { panel?.pointer(.up, event) }
    override func scrollWheel(with event: NSEvent) { panel?.scroll(event) }
    override func mouseMoved(with event: NSEvent) { panel?.moved(event) }
    override func mouseExited(with event: NSEvent) { panel?.moved(event) }
    /// The desktop menu cannot open through the panel; a right click on a clickable part does nothing.
    override func rightMouseDown(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) {}
}
