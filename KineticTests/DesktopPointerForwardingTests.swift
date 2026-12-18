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

    private func makeRenderer() async throws -> (WebRenderer, DesktopWallpaperWindow, URL) {
        let folder = TestWorkspaceDirectory.make(".build/WebRenderer/Fixtures")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.page.write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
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
}
