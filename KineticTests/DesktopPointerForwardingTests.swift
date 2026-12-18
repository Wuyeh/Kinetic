import AppKit
import CoreGraphics
import WebKit
import XCTest
@testable import Kinetic

/// Clicks and scrolling on the desktop forwarded to scene and web wallpapers (1.1.4).
@MainActor
final class DesktopPointerForwardingTests: XCTestCase {
    private final class FakeReceiver: DesktopPointerReceiver {
        let pointerTargetView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let acceptsDesktopScroll: Bool
        let window: DesktopWallpaperWindow
        var pointers: [DesktopPointerPhase] = []
        var scrolls = 0
        var enabledChanges: [Bool] = []

        init(origin: CGPoint, scroll: Bool) {
            acceptsDesktopScroll = scroll
            window = DesktopWallpaperWindow(frame: NSRect(origin: origin, size: CGSize(width: 400, height: 300)),
                                            identifier: .init("pointer-forwarding-test"))
            window.contentView = pointerTargetView
            window.orderFrontRegardless()
        }
        var center: CGPoint { CGPoint(x: window.frame.midX, y: window.frame.midY) }
        func desktopPointer(_ phase: DesktopPointerPhase, at screenPoint: CGPoint, clickCount: Int) { pointers.append(phase) }
        func desktopScroll(_ event: NSEvent, at screenPoint: CGPoint) { scrolls += 1 }
        func desktopPointerForwardingChanged(_ enabled: Bool) { enabledChanges.append(enabled) }
        var hovers: [CGPoint] = []
        var hoverEnds = 0
        /// The clickable part the fake wallpaper reports, in screen coordinates.
        var region: CGRect?
        func desktopHover(at screenPoint: CGPoint) { hovers.append(screenPoint) }
        func desktopHoverEnded() { hoverEnds += 1 }
        func interactiveRegion(at screenPoint: CGPoint) -> CGRect? { region }
        func close() { window.orderOut(nil); window.close() }
    }

    /// Far from every real display, so nothing shows on screen.
    private static let offscreen = CGPoint(x: -9_000, y: -9_000)

    private func forwarder(desktop: @escaping (CGPoint) -> Bool = { _ in true }) -> DesktopPointerForwarder {
        let forwarder = DesktopPointerForwarder()
        forwarder.isDesktopAt = desktop
        forwarder.isEditingWidgets = { false }
        return forwarder
    }

    private func scrollEvent(deltaY: Int32 = -40) throws -> NSEvent {
        let event = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: deltaY, wheel2: 0, wheel3: 0))
        return try XCTUnwrap(NSEvent(cgEvent: event))
    }

    // MARK: Desktop hit classification

    func testDesktopIsEverythingAtOrBelowTheIconLevel() {
        func info(_ layer: Int) -> [String: Any] { [kCGWindowLayer as String: NSNumber(value: layer), kCGWindowOwnerName as String: "Test"] }
        let icon = Int(CGWindowLevelForKey(.desktopIconWindow)), desktop = Int(CGWindowLevelForKey(.desktopWindow))
        XCTAssertTrue(DesktopHitClassifier.isDesktop(info(icon)), "Finder's desktop and icons")
        XCTAssertTrue(DesktopHitClassifier.isDesktop(info(desktop)))
        XCTAssertTrue(DesktopHitClassifier.isDesktop(info(desktop - 2)), "the system wallpaper")
        XCTAssertFalse(DesktopHitClassifier.isDesktop(info(icon + 1)), "desktop widgets")
        XCTAssertFalse(DesktopHitClassifier.isDesktop(info(0)), "app windows")
        XCTAssertFalse(DesktopHitClassifier.isDesktop(info(20)), "the Dock")
        XCTAssertFalse(DesktopHitClassifier.isDesktop(info(24)), "the menu bar")
        XCTAssertFalse(DesktopHitClassifier.isDesktop(nil))
        XCTAssertFalse(DesktopHitClassifier.isDesktop([kCGWindowOwnerName as String: "Finder"]))
    }

    // MARK: Routing

    func testGestureStartingOnDesktopIsFollowedToItsRelease() {
        let receiver = FakeReceiver(origin: Self.offscreen, scroll: false)
        defer { receiver.close() }
        let forwarder = forwarder()
        forwarder.register(receiver)
        defer { forwarder.unregister(receiver) }
        forwarder.pointer(.down, at: receiver.center, clickCount: 1)
        forwarder.pointer(.dragged, at: CGPoint(x: 5, y: 5), clickCount: 1)
        forwarder.pointer(.up, at: CGPoint(x: 5, y: 5), clickCount: 1)
        forwarder.pointer(.dragged, at: receiver.center, clickCount: 1)
        forwarder.pointer(.up, at: receiver.center, clickCount: 1)
        XCTAssertEqual(receiver.pointers, [.down, .dragged, .up], "a drag leaving the wallpaper still ends there; nothing after the release")
    }

    func testClicksOffTheDesktopOrWhileEditingWidgetsOrSwitchedOffAreNotForwarded() {
        let receiver = FakeReceiver(origin: Self.offscreen, scroll: true)
        defer { receiver.close() }
        var desktop = false
        var asked = 0
        let forwarder = forwarder { _ in asked += 1; return desktop }
        forwarder.register(receiver)
        defer { forwarder.unregister(receiver) }

        forwarder.pointer(.down, at: receiver.center, clickCount: 1)
        forwarder.pointer(.up, at: receiver.center, clickCount: 1)
        XCTAssertEqual(receiver.pointers, [], "an app window, the Dock or the menu bar is under the cursor")

        desktop = true
        forwarder.isEditingWidgets = { true }
        forwarder.pointer(.down, at: receiver.center, clickCount: 1)
        XCTAssertEqual(receiver.pointers, [])
        forwarder.isEditingWidgets = { false }

        forwarder.isEnabled = false
        XCTAssertEqual(receiver.enabledChanges, [true, false])
        forwarder.pointer(.down, at: receiver.center, clickCount: 1)
        forwarder.scroll(try! scrollEvent(), at: receiver.center, phase: [], momentumPhase: [])
        XCTAssertEqual(receiver.pointers, [])
        XCTAssertEqual(receiver.scrolls, 0)

        forwarder.isEnabled = true
        asked = 0
        forwarder.pointer(.down, at: CGPoint(x: Self.offscreen.x - 1000, y: Self.offscreen.y), clickCount: 1)
        XCTAssertEqual(asked, 0, "no wallpaper there: the window server is not asked")
        forwarder.pointer(.down, at: receiver.center, clickCount: 2)
        XCTAssertEqual(receiver.pointers, [.down])
    }

    func testNewestWallpaperWinsWhereTwoOverlap() {
        let outgoing = FakeReceiver(origin: Self.offscreen, scroll: false)
        let incoming = FakeReceiver(origin: Self.offscreen, scroll: false)
        defer { outgoing.close(); incoming.close() }
        let forwarder = forwarder()
        forwarder.register(outgoing); forwarder.register(incoming)
        defer { forwarder.unregister(outgoing); forwarder.unregister(incoming) }
        forwarder.pointer(.down, at: incoming.center, clickCount: 1)
        XCTAssertEqual(incoming.pointers, [.down])
        XCTAssertEqual(outgoing.pointers, [])
        forwarder.unregister(incoming)
        forwarder.pointer(.up, at: incoming.center, clickCount: 1)
        XCTAssertEqual(incoming.pointers, [.down], "an unregistered wallpaper gets nothing more")
        forwarder.pointer(.down, at: outgoing.center, clickCount: 1)
        XCTAssertEqual(outgoing.pointers, [.down])
    }

    func testHiddenOrClosedWallpaperWindowsAndOtherWindowsNeverReceive() {
        let receiver = FakeReceiver(origin: Self.offscreen, scroll: false)
        defer { receiver.close() }
        let forwarder = forwarder()
        forwarder.register(receiver)
        defer { forwarder.unregister(receiver) }
        receiver.window.orderOut(nil)
        forwarder.pointer(.down, at: receiver.center, clickCount: 1)
        XCTAssertEqual(receiver.pointers, [])

        let preview = NSWindow(contentRect: receiver.window.frame, styleMask: .borderless, backing: .buffered, defer: false)
        preview.isReleasedWhenClosed = false
        preview.contentView = receiver.pointerTargetView
        preview.orderFrontRegardless()
        defer { preview.orderOut(nil); preview.close() }
        forwarder.pointer(.down, at: receiver.center, clickCount: 1)
        XCTAssertEqual(receiver.pointers, [], "a preview outside a desktop window")
    }

    func testScrollGoesToWebWallpapersAndAGestureStaysWhereItBegan() throws {
        let scene = FakeReceiver(origin: Self.offscreen, scroll: false)
        let web = FakeReceiver(origin: CGPoint(x: Self.offscreen.x + 1000, y: Self.offscreen.y), scroll: true)
        defer { scene.close(); web.close() }
        let forwarder = forwarder()
        forwarder.register(scene); forwarder.register(web)
        defer { forwarder.unregister(scene); forwarder.unregister(web) }
        let event = try scrollEvent()

        forwarder.scroll(event, at: scene.center, phase: .began, momentumPhase: [])
        forwarder.scroll(event, at: scene.center, phase: .changed, momentumPhase: [])
        XCTAssertEqual(scene.scrolls, 0, "scenes have no scroll input")
        XCTAssertEqual(web.scrolls, 0)

        forwarder.scroll(event, at: web.center, phase: .began, momentumPhase: [])
        forwarder.scroll(event, at: scene.center, phase: .changed, momentumPhase: [])
        forwarder.scroll(event, at: scene.center, phase: .ended, momentumPhase: [])
        forwarder.scroll(event, at: scene.center, phase: [], momentumPhase: .began)
        forwarder.scroll(event, at: scene.center, phase: [], momentumPhase: .changed)
        forwarder.scroll(event, at: scene.center, phase: [], momentumPhase: .ended)
        XCTAssertEqual(web.scrolls, 6, "the gesture and its momentum follow the wallpaper it began on")
        XCTAssertEqual(scene.scrolls, 0)
    }

    func testScrollGestureStartingOffTheDesktopIsNotForwarded() throws {
        let web = FakeReceiver(origin: Self.offscreen, scroll: true)
        defer { web.close() }
        var desktop = false
        let forwarder = forwarder { _ in desktop }
        forwarder.register(web)
        defer { forwarder.unregister(web) }
        let event = try scrollEvent()
        forwarder.scroll(event, at: web.center, phase: .began, momentumPhase: [])
        desktop = true
        forwarder.scroll(event, at: web.center, phase: .changed, momentumPhase: [])
        forwarder.scroll(event, at: web.center, phase: [], momentumPhase: .changed)
        XCTAssertEqual(web.scrolls, 0, "a gesture that began over an app window stays with it")
    }

    func testMouseWheelDecisionIsReusedBriefly() throws {
        let web = FakeReceiver(origin: Self.offscreen, scroll: true)
        defer { web.close() }
        var asked = 0
        var time: TimeInterval = 100
        let forwarder = forwarder { _ in asked += 1; return true }
        forwarder.now = { time }
        forwarder.register(web)
        defer { forwarder.unregister(web) }
        let event = try scrollEvent()
        for _ in 0..<5 { forwarder.scroll(event, at: web.center, phase: [], momentumPhase: []); time += 0.05 }
        XCTAssertEqual(web.scrolls, 5)
        XCTAssertEqual(asked, 1, "one window-server question for a burst of wheel ticks at one spot")
        time += 1
        forwarder.scroll(event, at: web.center, phase: [], momentumPhase: [])
        XCTAssertEqual(asked, 2)
        forwarder.scroll(event, at: CGPoint(x: web.center.x + 1, y: web.center.y), phase: [], momentumPhase: [])
        XCTAssertEqual(asked, 3, "the cursor moved")
    }

    func testMonitorRunsOnlyWhileOnAndAWallpaperCanReceive() {
        let receiver = FakeReceiver(origin: Self.offscreen, scroll: false)
        defer { receiver.close() }
        let forwarder = forwarder()
        XCTAssertFalse(forwarder.isMonitoring, "video and still wallpapers cost nothing")
        forwarder.register(receiver)
        XCTAssertTrue(forwarder.isMonitoring)
        XCTAssertEqual(receiver.enabledChanges, [true])
        forwarder.isEnabled = false
        XCTAssertFalse(forwarder.isMonitoring)
        forwarder.isEnabled = true
        XCTAssertTrue(forwarder.isMonitoring)
        forwarder.unregister(receiver)
        XCTAssertFalse(forwarder.isMonitoring)
    }

    // MARK: Setting

    func testSettingIsOnByDefaultAndOlderSettingsReadAsOn() throws {
        XCTAssertTrue(SettingsState().wallpaperDesktopInteractionEnabled)
        let older = try JSONDecoder().decode(SettingsState.self, from: Data(#"{"appearance":"dark"}"#.utf8))
        XCTAssertTrue(older.wallpaperDesktopInteractionEnabled)
        var state = SettingsState()
        state.wallpaperDesktopInteractionEnabled = false
        let decoded = try JSONDecoder().decode(SettingsState.self, from: JSONEncoder().encode(state))
        XCTAssertFalse(decoded.wallpaperDesktopInteractionEnabled)
    }

    // MARK: Web coordinates and links

    func testViewPointUndoesPanRotationAndScale() throws {
        let size = CGSize(width: 640, height: 360)
        XCTAssertEqual(WebAdvancedPolicy.viewPoint(CGPoint(x: 100, y: 50), size: size, options: .init()), CGPoint(x: 100, y: 50))
        var options = WebPlaybackOptions()
        options.scale = 2
        let scaled = try XCTUnwrap(WebAdvancedPolicy.viewPoint(CGPoint(x: 320 + 100, y: 180 + 40), size: size, options: options))
        XCTAssertEqual(scaled.x, 370, accuracy: 0.001)
        XCTAssertEqual(scaled.y, 200, accuracy: 0.001)
        options.scale = 0.5
        let outside = try XCTUnwrap(WebAdvancedPolicy.viewPoint(CGPoint(x: 10, y: 10), size: size, options: options))
        XCTAssertLessThan(outside.x, 0, "scaled-down content leaves the display's edge empty")
        XCTAssertNil(WebAdvancedPolicy.mousePoint(CGPoint(x: 10, y: 10), size: size, options: options, pageZoom: 1))
        XCTAssertNil(WebAdvancedPolicy.viewPoint(.zero, size: .zero, options: .init()))
        // Clickable parts travel the other way: the presentation transform undoes viewPoint.
        options.scale = 1.3; options.rotationDegrees = 25; options.panX = 0.1; options.panY = -0.05
        for point in [CGPoint(x: 0, y: 0), CGPoint(x: 600, y: 20), CGPoint(x: 333, y: 301)] {
            let view = try XCTUnwrap(WebAdvancedPolicy.viewPoint(point, size: size, options: options))
            let back = WebAdvancedPolicy.presentedPoint(view, size: size, options: options)
            XCTAssertEqual(back.x, point.x, accuracy: 0.001)
            XCTAssertEqual(back.y, point.y, accuracy: 0.001)
        }
    }

    func testPointerTargetLandsInTheUntransformedWebView() throws {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        let window = NSWindow(contentRect: NSRect(origin: Self.offscreen, size: view.frame.size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        defer { window.close() }
        let screen = CGPoint(x: Self.offscreen.x + 100, y: Self.offscreen.y + 50)
        let plain = try XCTUnwrap(WebPointerTarget(view: view, screenPoint: screen, options: .init()))
        XCTAssertEqual(plain.windowPoint, CGPoint(x: 100, y: 50))
        XCTAssertEqual(plain.windowNumber, window.windowNumber)
        XCTAssertTrue(plain.isInside)
        var options = WebPlaybackOptions()
        options.scale = 0.5
        let margin = try XCTUnwrap(WebPointerTarget(view: view, screenPoint: screen, options: options))
        XCTAssertFalse(margin.isInside)
        XCTAssertNil(WebPointerTarget(view: NSView(), screenPoint: screen, options: .init()), "a view without a window")
    }

    func testLinksLeaveOnlyAsHTTPSRightAfterAForwardedClick() {
        var state = WebPointerState()
        let link = URL(string: "https://example.com/a")
        XCTAssertFalse(state.allowsExternalOpen(link, at: 10), "no click yet")
        state.noteClick(at: 10)
        XCTAssertFalse(state.allowsExternalOpen(URL(string: "http://example.com"), at: 10.1))
        XCTAssertFalse(state.allowsExternalOpen(URL(string: "file:///etc/hosts"), at: 10.1))
        XCTAssertFalse(state.allowsExternalOpen(URL(string: "kinetic-wallpaper://abc/index.html"), at: 10.1))
        XCTAssertFalse(state.allowsExternalOpen(URL(string: "javascript:alert(1)"), at: 10.1))
        XCTAssertFalse(state.allowsExternalOpen(nil, at: 10.1))
        XCTAssertFalse(state.allowsExternalOpen(link, at: 9.9), "a click after the request does not count")
        XCTAssertTrue(state.allowsExternalOpen(link, at: 10.5))
        XCTAssertFalse(state.allowsExternalOpen(link, at: 10.6), "one page per click")
        state.noteClick(at: 20)
        XCTAssertFalse(state.allowsExternalOpen(link, at: 21.5), "too long after the click")
    }

    // MARK: Hover and the interaction layer

    func testHoverFollowsTheCursorOverTheDesktopOnlyAndEndsWhenItLeaves() {
        let receiver = FakeReceiver(origin: Self.offscreen, scroll: false)
        defer { receiver.close() }
        var desktop = true, editing = false
        let forwarder = forwarder(desktop: { _ in desktop })
        forwarder.isEditingWidgets = { editing }
        forwarder.register(receiver)
        defer { forwarder.unregister(receiver) }
        forwarder.updateHover(at: receiver.center)
        XCTAssertEqual(receiver.hovers, [receiver.center])
        desktop = false
        forwarder.updateHover(at: receiver.center)
        XCTAssertEqual(receiver.hovers.count, 1, "over a window, the Dock or the menu bar")
        XCTAssertEqual(receiver.hoverEnds, 1, "leaving clears hover highlights")
        desktop = true
        forwarder.updateHover(at: receiver.center)
        forwarder.updateHover(at: CGPoint(x: 5, y: 5))
        XCTAssertEqual(receiver.hoverEnds, 2, "off the wallpaper (another display)")
        editing = true
        forwarder.updateHover(at: receiver.center)
        XCTAssertEqual(receiver.hovers.count, 2, "not while editing widgets")
        editing = false
        forwarder.updateHover(at: receiver.center)
        forwarder.isEnabled = false
        XCTAssertEqual(receiver.hoverEnds, 3, "switching forwarding off ends hover")
        forwarder.updateHover(at: receiver.center)
        XCTAssertEqual(receiver.hovers.count, 3)
    }

    func testHoverKeepsStillDuringAPress() {
        let receiver = FakeReceiver(origin: Self.offscreen, scroll: false)
        defer { receiver.close() }
        let forwarder = forwarder()
        forwarder.register(receiver)
        defer { forwarder.unregister(receiver) }
        forwarder.pointer(.down, at: receiver.center, clickCount: 1)
        forwarder.updateHover(at: receiver.center)
        XCTAssertEqual(receiver.hovers, [], "the drag itself moves the pointer")
        forwarder.pointer(.up, at: receiver.center, clickCount: 1)
        forwarder.updateHover(at: receiver.center)
        XCTAssertEqual(receiver.hovers.count, 1)
    }

    func testCursorMovesAreHandledAtMostOncePerFrame() async throws {
        let receiver = FakeReceiver(origin: Self.offscreen, scroll: false)
        defer { receiver.close() }
        let forwarder = forwarder()
        forwarder.register(receiver)
        defer { forwarder.unregister(receiver) }
        for step in 0..<20 { forwarder.mouseMoved(to: CGPoint(x: receiver.center.x + CGFloat(step), y: receiver.center.y)) }
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertEqual(receiver.hovers, [CGPoint(x: receiver.center.x + 19, y: receiver.center.y)], "one update, at the latest position")
    }

    func testOnlyPartsUpToHalfTheDisplayAreClickable() {
        let display = CGRect(x: 0, y: 0, width: 1000, height: 800)
        XCTAssertTrue(DesktopPointerForwarder.isClickablePart(CGRect(x: 100, y: 100, width: 200, height: 60), of: display))
        XCTAssertTrue(DesktopPointerForwarder.isClickablePart(CGRect(x: 0, y: 0, width: 500, height: 800), of: display), "exactly half")
        XCTAssertFalse(DesktopPointerForwarder.isClickablePart(CGRect(x: 0, y: 0, width: 501, height: 800), of: display))
        XCTAssertFalse(DesktopPointerForwarder.isClickablePart(CGRect(x: -500, y: -500, width: 3000, height: 3000), of: display), "a full-page canvas")
        XCTAssertTrue(DesktopPointerForwarder.isClickablePart(CGRect(x: -900, y: 0, width: 1000, height: 800), of: display), "only the part on the display counts")
        XCTAssertFalse(DesktopPointerForwarder.isClickablePart(CGRect(x: 2000, y: 0, width: 10, height: 10), of: display), "off the display")
        XCTAssertFalse(DesktopPointerForwarder.isClickablePart(.zero, of: display))
    }

    func testPanelTakesClicksOnlyOverAClickablePartOnTheDesktop() throws {
        let receiver = FakeReceiver(origin: Self.offscreen, scroll: true)
        defer { receiver.close() }
        var desktop = true, editing = false
        let forwarder = forwarder(desktop: { _ in desktop })
        forwarder.isEditingWidgets = { editing }
        forwarder.register(receiver)
        defer { forwarder.unregister(receiver); forwarder.isEnabled = false }
        let button = CGRect(x: receiver.center.x - 30, y: receiver.center.y - 10, width: 60, height: 20)

        forwarder.updateHover(at: receiver.center)
        XCTAssertNil(forwarder.capturingPanel, "nothing clickable under the cursor")
        receiver.region = button
        forwarder.updateHover(at: receiver.center)
        let panel = try XCTUnwrap(forwarder.capturingPanel)
        XCTAssertFalse(panel.ignoresMouseEvents)
        XCTAssertTrue(panel.receiver === receiver)
        XCTAssertEqual(panel.frame, button, "covers just the clickable part")
        XCTAssertEqual(panel.level.rawValue, Int(CGWindowLevelForKey(.desktopIconWindow)) + 1, "just above Finder's icons")
        XCTAssertLessThan(panel.level.rawValue, NSWindow.Level.normal.rawValue)
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel), "a click does not bring Kinetic forward")
        XCTAssertTrue(panel.isVisible)

        forwarder.updateHover(at: CGPoint(x: button.maxX + 20, y: button.midY))
        XCTAssertTrue(panel.ignoresMouseEvents, "off the clickable part every event passes through again")
        forwarder.updateHover(at: receiver.center)
        XCTAssertTrue(forwarder.capturingPanel === panel, "one panel per display, reused")
        let edge = CGRect(x: receiver.window.frame.minX - 10, y: receiver.center.y - 10, width: 40, height: 20)
        receiver.region = edge
        forwarder.updateHover(at: CGPoint(x: receiver.window.frame.minX + 5, y: receiver.center.y))
        XCTAssertEqual(panel.frame, edge.intersection(receiver.window.frame), "moves to the new part, kept on its display")
        receiver.region = button

        desktop = false
        forwarder.updateHover(at: receiver.center)
        XCTAssertNil(forwarder.capturingPanel, "a window or widget over the spot keeps its clicks")
        desktop = true
        editing = true
        forwarder.updateHover(at: receiver.center)
        XCTAssertNil(forwarder.capturingPanel, "not while editing widgets")
        editing = false
        receiver.region = receiver.window.frame
        forwarder.updateHover(at: receiver.center)
        XCTAssertNil(forwarder.capturingPanel, "a part covering most of the display stays passive")
        receiver.region = button
        forwarder.updateHover(at: receiver.center)
        XCTAssertNotNil(forwarder.capturingPanel)
        forwarder.isEnabled = false
        XCTAssertNil(forwarder.capturingPanel, "switched off: nothing takes clicks")
        XCTAssertFalse(panel.isVisible)
    }

    func testClicksThePanelTakesReachTheWallpaper() throws {
        let receiver = FakeReceiver(origin: Self.offscreen, scroll: true)
        defer { receiver.close() }
        let forwarder = forwarder()
        forwarder.register(receiver)
        defer { forwarder.unregister(receiver); forwarder.isEnabled = false }
        receiver.region = CGRect(x: receiver.center.x - 30, y: receiver.center.y - 10, width: 60, height: 20)
        forwarder.updateHover(at: receiver.center)
        let panel = try XCTUnwrap(forwarder.capturingPanel)
        forwarder.isDesktopAt = { _ in false }  // the panel itself is now the window under the cursor
        forwarder.panelScroll(try scrollEvent(), at: receiver.center, receiver: panel.receiver)
        XCTAssertEqual(receiver.scrolls, 1)
        forwarder.panelPointer(.down, at: receiver.center, clickCount: 1, receiver: panel.receiver)
        forwarder.panelPointer(.dragged, at: CGPoint(x: 5, y: 5), clickCount: 1, receiver: panel.receiver)
        forwarder.panelPointer(.up, at: CGPoint(x: 5, y: 5), clickCount: 1, receiver: panel.receiver)
        XCTAssertEqual(receiver.pointers, [.down, .dragged, .up], "a drag off the part still ends at the wallpaper")
        XCTAssertNil(forwarder.capturingPanel, "released where the button ended, off the part")
        forwarder.isEnabled = false
        forwarder.panelPointer(.down, at: receiver.center, clickCount: 1, receiver: receiver)
        XCTAssertEqual(receiver.pointers.count, 3, "switched off")
    }

    func testUnregisteringReleasesThePanel() throws {
        let receiver = FakeReceiver(origin: Self.offscreen, scroll: false)
        defer { receiver.close() }
        let forwarder = forwarder()
        forwarder.register(receiver)
        receiver.region = CGRect(x: receiver.center.x - 30, y: receiver.center.y - 10, width: 60, height: 20)
        forwarder.updateHover(at: receiver.center)
        let panel = try XCTUnwrap(forwarder.capturingPanel)
        forwarder.unregister(receiver)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertFalse(forwarder.isMonitoring)
        XCTAssertNil(forwarder.capturingPanel)
    }

    // MARK: Web wallpaper end to end

    private static let page = """
    <!doctype html><html><head><meta charset="utf-8">
    <style>html,body{margin:0}body{height:4000px}
    #link,#box{position:absolute;top:0;width:200px;height:100px;display:block}#link{left:0}#box{left:300px}</style></head>
    <body><a id="link" href="https://example.com/kinetic-link">link</a><div id="box"></div><script>
    window.log = [];
    for (const type of ['pointerdown', 'mousedown', 'mouseup', 'click'])
      document.addEventListener(type, e => log.push(type + ':' + e.isTrusted + ':' + Math.round(e.clientX) + ',' + Math.round(e.clientY)), true);
    document.getElementById('box').addEventListener('click', () => window.open('https://example.com/kinetic-popup'));
    document.addEventListener('wheel', e => { window.wheelAt = Math.round(e.clientX) + ',' + Math.round(e.clientY); }, { passive: true });
    window.kineticReady = true;
    </script></body></html>
    """

    private func makeRenderer(page: String = DesktopPointerForwardingTests.page) async throws -> (WebRenderer, DesktopWallpaperWindow, URL) {
        let folder = TestWorkspaceDirectory.make(".build/WebRenderer/Fixtures")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try page.write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        let renderer = WebRenderer(wallpaper: Wallpaper(name: "点击测试", type: .web, source: .local, resourceURL: folder))
        try await renderer.prepare()
        let window = DesktopWallpaperWindow(frame: NSRect(origin: Self.offscreen, size: CGSize(width: 640, height: 360)),
                                            identifier: .init("pointer-forwarding-web-test"))
        renderer.contentView.frame = NSRect(x: 0, y: 0, width: 640, height: 360)
        window.contentView?.addSubview(renderer.contentView)
        window.orderFrontRegardless()
        renderer.play()
        return (renderer, window, folder)
    }

    private func javascript(_ source: String, in renderer: WebRenderer) async throws -> Any? {
        try await XCTUnwrap(renderer.contentView.webView).evaluateJavaScript(source)
    }

    /// The screen point of a CSS point at the default presentation.
    private func screenPoint(css: CGPoint, in renderer: WebRenderer) throws -> CGPoint {
        let view = renderer.contentView
        let local = CGPoint(x: css.x, y: view.isFlipped ? css.y : view.bounds.height - css.y)
        return try XCTUnwrap(view.window).convertPoint(toScreen: view.convert(local, to: nil))
    }

    private func waitUntil(_ timeout: TimeInterval = 5, _ condition: () async -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while !(await condition()) {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return XCTFail("timed out") }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
    }

    private func click(_ renderer: WebRenderer, at point: CGPoint) {
        renderer.desktopPointer(.down, at: point, clickCount: 1)
        renderer.desktopPointer(.up, at: point, clickCount: 1)
    }

    func testForwardedClickIsTrustedAndOpensHTTPSLinkInTheBrowser() async throws {
        var opened: [URL] = []
        let original = WebRenderer.openExternalURL
        WebRenderer.openExternalURL = { opened.append($0) }
        defer { WebRenderer.openExternalURL = original }
        let (renderer, window, folder) = try await makeRenderer()
        defer { renderer.dispose(); window.orderOut(nil); window.close(); try? FileManager.default.removeItem(at: folder) }
        try await waitUntil { (try? await self.javascript("window.kineticReady === true", in: renderer)) as? Bool == true }

        XCTAssertTrue(DesktopPointerForwarder.shared.receiver(at: try screenPoint(css: CGPoint(x: 50, y: 50), in: renderer),
                                                               scroll: true) === renderer, "playing registers the wallpaper")
        click(renderer, at: try screenPoint(css: CGPoint(x: 50, y: 40), in: renderer))
        try await waitUntil { !opened.isEmpty }
        let log = try await javascript("log.join(' ')", in: renderer) as? String
        XCTAssertEqual(log, "pointerdown:true:50,40 mousedown:true:50,40 mouseup:true:50,40 click:true:50,40",
                       "real, trusted DOM events at the clicked spot")
        XCTAssertEqual(opened, [URL(string: "https://example.com/kinetic-link")!])
        let page = try await javascript("location.href", in: renderer) as? String
        XCTAssertTrue(page?.hasPrefix("kinetic-wallpaper://") == true, "the wallpaper itself never navigates away")

        renderer.dispose()
        XCTAssertNil(DesktopPointerForwarder.shared.receiver(at: try screenPoint(css: CGPoint(x: 50, y: 50), in: renderer), scroll: false))
    }

    func testPagesOpenWindowsOnlyRightAfterAForwardedClick() async throws {
        var opened: [URL] = []
        let original = WebRenderer.openExternalURL
        WebRenderer.openExternalURL = { opened.append($0) }
        defer { WebRenderer.openExternalURL = original }
        let (renderer, window, folder) = try await makeRenderer()
        defer { renderer.dispose(); window.orderOut(nil); window.close(); try? FileManager.default.removeItem(at: folder) }
        try await waitUntil { (try? await self.javascript("window.kineticReady === true", in: renderer)) as? Bool == true }

        _ = try await javascript("""
        window.open('https://example.com/script-popup');
        document.getElementById('link').click();
        setTimeout(() => { location.href = 'https://example.com/script-navigation'; }, 0);
        true
        """, in: renderer)
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(opened, [], "a page cannot send the user anywhere by itself")

        click(renderer, at: try screenPoint(css: CGPoint(x: 400, y: 50), in: renderer))
        try await waitUntil { !opened.isEmpty }
        XCTAssertEqual(opened, [URL(string: "https://example.com/kinetic-popup")!], "window.open from the clicked element")

        renderer.pause()
        click(renderer, at: try screenPoint(css: CGPoint(x: 50, y: 50), in: renderer))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(opened.count, 1, "a paused wallpaper takes no clicks")
    }

    func testForwardedScrollScrollsThePage() async throws {
        let (renderer, window, folder) = try await makeRenderer()
        defer { renderer.dispose(); window.orderOut(nil); window.close(); try? FileManager.default.removeItem(at: folder) }
        try await waitUntil { (try? await self.javascript("window.kineticReady === true", in: renderer)) as? Bool == true }
        let point = try screenPoint(css: CGPoint(x: 320, y: 200), in: renderer)
        // Right after loading, WebKit may not have its scrolling tree yet and drops the first wheel events: keep scrolling.
        try await waitUntil {
            renderer.desktopScroll(try! self.scrollEvent(deltaY: -120), at: point)
            return ((try? await self.javascript("window.scrollY", in: renderer)) as? NSNumber)?.doubleValue ?? 0 > 0
        }
        let scrolled = try await javascript("window.scrollY", in: renderer) as? NSNumber
        XCTAssertGreaterThan(scrolled?.doubleValue ?? 0, 0)
        let wheelAt = try await javascript("window.wheelAt", in: renderer) as? String
        XCTAssertEqual(wheelAt, "320,200", "the wheel event lands under the cursor, so nested scroll areas scroll")
    }

    private static let hoverPage = """
    <!doctype html><html><head><meta charset="utf-8"><style>
    html,body{margin:0;height:100%}
    #hover{position:absolute;left:0;top:0;width:200px;height:100px}#hover:hover{background:red}
    #button{position:absolute;left:300px;top:0;width:120px;height:40px}
    #pointer{position:absolute;left:0;top:150px;width:160px;height:60px;cursor:pointer}#pointer span{display:block;width:40px;height:20px}
    #listened{position:absolute;left:300px;top:150px;width:100px;height:50px}
    #plain{position:absolute;left:450px;top:150px;width:100px;height:50px}
    #canvas{position:absolute;left:0;top:250px;width:640px;height:110px}
    </style></head><body>
    <div id="hover"></div><button id="button">Go</button><div id="pointer"><span id="inner"></span></div>
    <div id="listened"></div><div id="plain"></div><div id="canvas"></div><script>
    window.log = [];
    for (const type of ['mouseover', 'mouseenter', 'mousemove', 'mouseout', 'mouseleave'])
      document.getElementById('hover').addEventListener(type, e => log.push(type + ':' + e.isTrusted));
    document.getElementById('listened').addEventListener('pointerdown', () => {});
    document.getElementById('canvas').onclick = () => {};
    document.addEventListener('click', () => {});
    window.kineticReady = true;
    </script></body></html>
    """

    func testDesktopHoverDrivesCSSHoverAndClearsItWhenTheCursorLeaves() async throws {
        let (renderer, window, folder) = try await makeRenderer(page: Self.hoverPage)
        defer { renderer.dispose(); window.orderOut(nil); window.close(); try? FileManager.default.removeItem(at: folder) }
        try await waitUntil { (try? await self.javascript("window.kineticReady === true", in: renderer)) as? Bool == true }
        let hovered = "document.getElementById('hover').matches(':hover')"

        renderer.desktopHover(at: try screenPoint(css: CGPoint(x: 50, y: 40), in: renderer))
        try await waitUntil { (try? await self.javascript(hovered, in: renderer)) as? Bool == true }
        XCTAssertTrue(renderer.pointerState.isHovering, "the script-dispatched 「鼠标移动交互」 moves pause meanwhile")
        let entered = try await javascript("log.join(' ')", in: renderer) as? String
        XCTAssertEqual(entered, "mouseover:true mouseenter:true mousemove:true", "real, trusted mouse events")

        _ = try await javascript("log = []; true", in: renderer)
        renderer.desktopHover(at: try screenPoint(css: CGPoint(x: 400, y: 300), in: renderer))
        try await waitUntil { (try? await self.javascript(hovered, in: renderer)) as? Bool == false }
        renderer.desktopHover(at: try screenPoint(css: CGPoint(x: 60, y: 50), in: renderer))
        try await waitUntil { (try? await self.javascript(hovered, in: renderer)) as? Bool == true }

        _ = try await javascript("log = []; true", in: renderer)
        renderer.desktopHoverEnded()
        try await waitUntil { (try? await self.javascript(hovered, in: renderer)) as? Bool == false }
        XCTAssertFalse(renderer.pointerState.isHovering)
        let left = try await javascript("log.join(' ')", in: renderer) as? String
        XCTAssertEqual(left, "mouseout:true mouseleave:true", "leaving the desktop clears hover highlights")
    }

    func testPagesReportTheirClickableParts() async throws {
        let (renderer, window, folder) = try await makeRenderer(page: Self.hoverPage)
        defer { renderer.dispose(); window.orderOut(nil); window.close(); try? FileManager.default.removeItem(at: folder) }
        try await waitUntil { (try? await self.javascript("window.kineticReady === true", in: renderer)) as? Bool == true }

        /// Asks until the page has answered for this spot.
        func region(atCSS css: CGPoint) async throws -> CGRect? {
            let point = try screenPoint(css: css, in: renderer)
            var answer: CGRect?
            try await waitUntil {
                answer = renderer.interactiveRegion(at: point)
                return answer != nil || (renderer.pointerState.region?.point == css && !renderer.pointerState.regionQueryInFlight)
            }
            return answer
        }
        func screenRect(css: CGRect) throws -> CGRect {
            let a = try screenPoint(css: CGPoint(x: css.minX, y: css.maxY), in: renderer)
            return CGRect(x: a.x, y: a.y, width: css.width, height: css.height)
        }
        func assertRect(_ rect: CGRect?, _ css: CGRect, _ message: String, line: UInt = #line) throws {
            let rect = try XCTUnwrap(rect, message, line: line), expected = try screenRect(css: css)
            XCTAssertEqual(rect.minX, expected.minX, accuracy: 1, message, line: line)
            XCTAssertEqual(rect.minY, expected.minY, accuracy: 1, message, line: line)
            XCTAssertEqual(rect.width, expected.width, accuracy: 1, message, line: line)
            XCTAssertEqual(rect.height, expected.height, accuracy: 1, message, line: line)
        }

        try assertRect(try await region(atCSS: CGPoint(x: 350, y: 20)), CGRect(x: 300, y: 0, width: 120, height: 40), "a button")
        try assertRect(try await region(atCSS: CGPoint(x: 10, y: 160)), CGRect(x: 0, y: 150, width: 160, height: 60),
                       "the whole cursor:pointer area, not the child under the cursor")
        try assertRect(try await region(atCSS: CGPoint(x: 350, y: 170)), CGRect(x: 300, y: 150, width: 100, height: 50),
                       "an element with a pointerdown listener")
        let plain = try await region(atCSS: CGPoint(x: 500, y: 170))
        XCTAssertNil(plain, "nothing clickable; a listener on the document does not count")
        let hoverOnly = try await region(atCSS: CGPoint(x: 50, y: 40))
        XCTAssertNil(hoverOnly, "hover listeners alone are not clickable")
        let canvas = try await region(atCSS: CGPoint(x: 100, y: 300))
        try assertRect(canvas, CGRect(x: 0, y: 250, width: 640, height: 110), "onclick")
        XCTAssertTrue(DesktopPointerForwarder.isClickablePart(try XCTUnwrap(canvas), of: window.frame), "under half of this display")

        // The answer is kept while the cursor stays on the element: no page round trip per move.
        _ = try await region(atCSS: CGPoint(x: 350, y: 20))
        let next = renderer.interactiveRegion(at: try screenPoint(css: CGPoint(x: 360, y: 25), in: renderer))
        XCTAssertNotNil(next)
        XCTAssertFalse(renderer.pointerState.regionQueryInFlight, "answered from the cache")
    }
}
