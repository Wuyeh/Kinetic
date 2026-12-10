import AppKit

/// One transparent, click-through surface per assigned display, separate from wallpaper windows.
@MainActor
final class OverlayWindowOwner: OverlaySurface {
    static let identifierPrefix = "Kinetic.DesktopOverlay."
    /// Same level as the wallpaper and Finder's icons (kept on screen in Edit Widgets mode, 2026-10-09);
    /// ordered between them by `DesktopLayerOrdering`. One level down while macOS hides desktop items.
    static var overlayLevel: NSWindow.Level { DesktopLayerOrdering.level }
    let displayID: DisplayID
    private(set) var window: NSWindow?
    private let stage = OverlayStage(frame: .zero)
    private var views: [UUID: NSView] = [:]
    private var levelObserver: NSObjectProtocol?
    init(displayID: DisplayID) { self.displayID = displayID }

    func present(_ view: NSView, for id: UUID, display: DesktopDisplay) throws {
        guard display.hasUsableFrame, Self.overlayLevel == DesktopWallpaperWindow.wallpaperLevel,
              Self.overlayLevel.rawValue < NSWindow.Level.normal.rawValue else { throw OverlayError.invalidWindowLevel }
        if window == nil {
            let window = OverlayWindow(frame: display.frame, displayID: displayID)
            window.contentView = stage; self.window = window
        }
        if levelObserver == nil {
            // Posted on the main thread; nil runs the move right away, in step with the wallpaper.
            levelObserver = NotificationCenter.default.addObserver(forName: DesktopLayerOrdering.levelDidChange, object: nil,
                                                                   queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.moveToCurrentLevel() }
            }
        }
        realign(display)
        view.frame = stage.bounds; view.autoresizingMask = [.width, .height]
        let old = views.updateValue(view, forKey: id)
        stage.addSubview(view)
        if old !== view { old?.removeFromSuperview() }
        if let window { DesktopLayerOrdering.placeOverlay(window, on: display.frame) }
    }
    func remove(_ id: UUID) {
        views.removeValue(forKey: id)?.removeFromSuperview()
        if views.isEmpty { close() }
    }
    func realign(_ display: DesktopDisplay) {
        guard display.hasUsableFrame else { return }
        window?.setFrame(display.frame, display: true)
        stage.frame = NSRect(origin: .zero, size: display.frame.size)
        for view in views.values { view.frame = stage.bounds }
    }
    /// Like the wallpaper (`DesktopWindowRuntime.moveToCurrentLevel`): moving down, a new window on the new level,
    /// because macOS keeps a window it hid with the desktop items hidden after it moves below them.
    func moveToCurrentLevel() {
        guard let old = window, old.level != DesktopLayerOrdering.level else { return }
        // Moving back up keeps the window: it was never hidden, and swapping windows shows a blank moment.
        guard DesktopLayerOrdering.level == DesktopLayerOrdering.belowIconLevel else {
            old.level = DesktopLayerOrdering.level
            if old.isVisible { DesktopLayerOrdering.placeOverlay(old, on: old.frame) }
            return
        }
        let replacement = OverlayWindow(frame: old.frame, displayID: displayID)
        let shown = old.isVisible
        old.contentView = nil
        replacement.contentView = stage
        window = replacement
        if shown { DesktopLayerOrdering.placeOverlay(replacement, on: replacement.frame) }
        old.orderOut(nil)
        old.close()
    }
    func setOrder(_ ids: [UUID]) {
        for id in ids { if let view = views[id] { stage.addSubview(view, positioned: .above, relativeTo: nil) } }
    }
    func close() {
        views.values.forEach { $0.removeFromSuperview() }; views.removeAll()
        window?.orderOut(nil); window?.contentView = nil; window?.close(); window = nil
        if let levelObserver { NotificationCenter.default.removeObserver(levelObserver) }
        levelObserver = nil
    }
    static func closeOrphanedWindows(in windows: [NSWindow]) {
        for window in windows where window is OverlayWindow && window.identifier?.rawValue.hasPrefix(identifierPrefix) == true {
            window.orderOut(nil); window.contentView = nil; window.close()
        }
    }
}

@MainActor
private final class OverlayStage: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame); wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor; layer?.masksToBounds = true
    }
    required init?(coder: NSCoder) { nil }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
private final class OverlayWindow: NSWindow {
    init(frame: NSRect, displayID: DisplayID) {
        super.init(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        identifier = .init(OverlayWindowOwner.identifierPrefix + displayID.rawValue)
        level = OverlayWindowOwner.overlayLevel
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone, .fullScreenDisallowsTiling]
        backgroundColor = .clear; isOpaque = false; hasShadow = false
        ignoresMouseEvents = true; acceptsMouseMovedEvents = false; isMovable = false
        hidesOnDeactivate = false; canHide = false; isExcludedFromWindowsMenu = true
        isRestorable = false; isReleasedWhenClosed = false; tabbingMode = .disallowed; animationBehavior = .none
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
