import AppKit
import WebKit
import XCTest
@testable import Kinetic

private enum WebRendererTestError: Error {
    case animationTimedOut
}

@MainActor
final class WebRendererTests: XCTestCase {
    private func fixture() throws -> (Wallpaper, URL) {
        let folder = TestWorkspaceDirectory.make(".build/WebRenderer/Fixtures")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let html = """
        <!doctype html><html><head><meta charset="utf-8"><style>body{background:#345678}</style></head>
        <body><canvas id="canvas"></canvas><script>
        window.kineticCounter = 0;
        window.kineticTimer = 0;
        setInterval(() => { window.kineticTimer++; }, 20);
        window.kineticAudio = new Audio();
        function tick() { window.kineticCounter++; requestAnimationFrame(tick); }
        requestAnimationFrame(tick);
        window.kineticScriptLoaded = true;
        </script></body></html>
        """
        try html.write(to: folder.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        return (Wallpaper(name: "网页测试", type: .web, source: .local, resourceURL: folder), folder)
    }

    private func waitUntil(_ timeout: TimeInterval = 5, _ condition: () async -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while !(await condition()) {
            guard ProcessInfo.processInfo.systemUptime < deadline else {
                XCTFail("Timed out waiting for WebKit")
                // An assertion deadline is a test failure, not cancellation of the
                // XCTest task. Cancellation can obscure the original failure during teardown.
                throw WebRendererTestError.animationTimedOut
            }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
    }

    private func javascript(_ source: String, in renderer: WebRenderer) async throws -> Any? {
        let web = try XCTUnwrap(renderer.contentView.webView)
        return try await web.evaluateJavaScript(source)
    }

    private func host(_ renderer: WebRenderer) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 90, y: 90, width: 640, height: 360),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        renderer.contentView.frame = window.contentView?.bounds ?? .zero
        window.contentView?.addSubview(renderer.contentView)
        window.orderFrontRegardless()
        return window
    }

    func testLocalHTMLJavaScriptWebGLPauseResumeMuteAndStop() async throws {
        let (model, folder) = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let renderer = WebRenderer(wallpaper: model)
        defer { renderer.dispose() }
        try await renderer.prepare()
        let window = host(renderer)
        defer { window.close() }
        XCTAssertTrue(renderer.contentView.hasPoster, "Web renderer must retain a first-frame fallback")
        let controlAvailable = try await javascript("typeof window.__kineticWeb?.setPaused === 'function'", in: renderer) as? Bool
        XCTAssertEqual(controlAvailable, true)
        let scriptLoaded = try await javascript("window.kineticScriptLoaded === true", in: renderer) as? Bool
        XCTAssertEqual(scriptLoaded, true)
        let webGL = try await javascript("!!document.querySelector('#canvas').getContext('webgl')", in: renderer) as? Bool
        XCTAssertEqual(webGL, true)
        XCTAssertTrue(renderer.isMuted)
        let initiallyMuted = try await javascript("window.kineticAudio.muted", in: renderer) as? Bool
        XCTAssertEqual(initiallyMuted, true)
        renderer.play()
        try await waitUntil(5) {
            ((try? await self.javascript("window.kineticCounter", in: renderer)) as? Int ?? 0) > 3
        }
        let timerBeforePause = try await javascript("window.kineticTimer", in: renderer) as? Int
        XCTAssertGreaterThan(timerBeforePause ?? 0, 0)
        renderer.pause()
        try await Task.sleep(nanoseconds: 200_000_000)
        let pausedValue = try await javascript("window.kineticCounter", in: renderer) as? Int
        let pausedCount = try XCTUnwrap(pausedValue)
        try await Task.sleep(nanoseconds: 250_000_000)
        let stillPaused = try await javascript("window.kineticCounter", in: renderer) as? Int
        XCTAssertEqual(stillPaused, pausedCount)
        let pausedTimer = try await javascript("window.kineticTimer", in: renderer) as? Int
        try await Task.sleep(nanoseconds: 100_000_000)
        let stillPausedTimer = try await javascript("window.kineticTimer", in: renderer) as? Int
        XCTAssertEqual(stillPausedTimer, pausedTimer)
        renderer.setMuted(false)
        XCTAssertFalse(renderer.isMuted)
        try await waitUntil(2) {
            ((try? await self.javascript("window.kineticAudio.muted", in: renderer)) as? Bool) == false
        }
        renderer.resume()
        try await waitUntil(5) {
            ((try? await self.javascript("window.kineticCounter", in: renderer)) as? Int ?? 0) > pausedCount + 3
        }
        renderer.dispose()
        XCTAssertNil(renderer.contentView.webView)
    }

    func testEmbeddedVideoContinuesAfterPause() async throws {
        let (model, folder) = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = try XCTUnwrap(Bundle.main.url(forResource: "loop", withExtension: "mp4", subdirectory: "Fixtures"))
        try FileManager.default.copyItem(at: source, to: folder.appendingPathComponent("loop.mp4"))
        let renderer = WebRenderer(wallpaper: model)
        defer { renderer.dispose() }
        try await renderer.prepare()
        let window = host(renderer)
        defer { window.close() }
        renderer.play()
        _ = try await javascript("""
        const video = document.createElement('video');
        video.id = 'kinetic-test-video'; video.src = 'loop.mp4';
        video.muted = true; video.loop = true;
        document.body.appendChild(video); video.play().catch(() => {}); true;
        """, in: renderer)
        try await waitUntil(8) {
            ((try? await self.javascript("document.querySelector('#kinetic-test-video').currentTime", in: renderer)) as? Double ?? 0) > 0.2
        }
        renderer.pause()
        try await Task.sleep(nanoseconds: 200_000_000)
        let paused = (try await javascript("document.querySelector('#kinetic-test-video').currentTime", in: renderer)) as? Double ?? 0
        try await Task.sleep(nanoseconds: 300_000_000)
        let held = (try await javascript("document.querySelector('#kinetic-test-video').currentTime", in: renderer)) as? Double ?? 0
        XCTAssertEqual(held, paused, accuracy: 0.06)
        renderer.resume()
        try await waitUntil(8) {
            ((try? await self.javascript("document.querySelector('#kinetic-test-video').currentTime", in: renderer)) as? Double ?? 0) > held + 0.12
        }
    }

    func testNetworkAndPermissionPolicyRejectsInsecureOrExternalActions() async throws {
        let (model, folder) = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let renderer = WebRenderer(wallpaper: model)
        defer { renderer.dispose() }
        do { try await renderer.prepare() }
        catch { XCTFail("prepare: \(error)"); throw error }
        let window = host(renderer)
        defer { window.close() }
        let blockedSocket: Bool?
        do { blockedSocket = try await javascript("try { new WebSocket('ws://example.com'); false } catch (_) { true }", in: renderer) as? Bool }
        catch { XCTFail("socket: \(error)"); throw error }
        XCTAssertEqual(blockedSocket, true)
        _ = try await javascript("window.__blockedFetch = false; fetch('http://example.com').catch(() => { window.__blockedFetch = true; }); true", in: renderer)
        try await Task.sleep(nanoseconds: 50_000_000)
        let blockedFetch = try await javascript("window.__blockedFetch", in: renderer) as? Bool
        XCTAssertEqual(blockedFetch, true)
        let blockedXHR = try await javascript("try { new XMLHttpRequest().open('GET', 'http://example.com'); false } catch (_) { true }", in: renderer) as? Bool
        XCTAssertEqual(blockedXHR, true)
        let secureSocketAllowed = try await javascript("try { const ws = new WebSocket('wss://example.invalid'); ws.close(); true } catch (_) { false }", in: renderer) as? Bool
        XCTAssertEqual(secureSocketAllowed, true)
        let bypassesBlocked = try await javascript("['Worker','SharedWorker','RTCPeerConnection','webkitRTCPeerConnection'].every(key => typeof window[key] === 'undefined')", in: renderer) as? Bool
        XCTAssertEqual(bypassesBlocked, true)
        XCTAssertFalse(WebWallpaperPolicy.allowsNavigation(to: URL(string: "file:///etc/passwd"), isMainFrame: false, root: folder))
        XCTAssertFalse(WebWallpaperPolicy.allowsNavigation(to: URL(string: "https://example.com"), isMainFrame: true, root: folder))
        let web = try XCTUnwrap(renderer.contentView.webView)
        XCTAssertFalse(web.configuration.websiteDataStore.isPersistent)
        XCTAssertFalse(web.configuration.preferences.javaScriptCanOpenWindowsAutomatically)
        for selector in [
            "webView:requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:",
            "webView:runOpenPanelWithParameters:initiatedByFrame:completionHandler:",
            "webView:createWebViewWithConfiguration:forNavigationAction:windowFeatures:"
        ] { XCTAssertTrue(renderer.responds(to: NSSelectorFromString(selector)), selector) }
    }

    func testOfflineNetworkPolicyBlocksHTTPSAndWSSWhileKeepingLocalPage() async throws {
        let (model, folder) = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let renderer = WebRenderer(wallpaper: model, allowsNetwork: false)
        defer { renderer.dispose() }
        try await renderer.prepare()
        let window = host(renderer)
        defer { window.close() }
        let scriptLoaded = try await javascript("window.kineticScriptLoaded", in: renderer) as? Bool
        XCTAssertEqual(scriptLoaded, true)
        let blockedSocket = try await javascript("try { new WebSocket('wss://example.invalid'); false } catch (_) { true }", in: renderer) as? Bool
        XCTAssertEqual(blockedSocket, true)
        _ = try await javascript("window.__blockedSecureFetch = false; fetch('https://example.invalid').catch(() => { window.__blockedSecureFetch = true; }); true", in: renderer)
        try await Task.sleep(nanoseconds: 50_000_000)
        let blockedFetch = try await javascript("window.__blockedSecureFetch", in: renderer) as? Bool
        XCTAssertEqual(blockedFetch, true)
    }

    /// 手工联网验收时才运行；常规回归不依赖第三方服务的可用性。
    func testLiveHTTPSFetchXHRAndWSSWhenRequested() async throws {
        guard ProcessInfo.processInfo.environment["KINETIC_WEB_LIVE_NETWORK"] == "1" else {
            throw XCTSkip("仅在 Module 4 联网验收时运行")
        }
        let (model, folder) = try fixture()
        defer { try? FileManager.default.removeItem(at: folder) }
        let renderer = WebRenderer(wallpaper: model)
        defer { renderer.dispose() }
        try await renderer.prepare()
        let window = host(renderer)
        defer { window.close() }
        renderer.play()
        _ = try await javascript("""
        window.__kineticNetworkProbe = { fetch: null, xhr: null, socket: null };
        fetch('https://httpbin.dev/get', { mode: 'no-cors' })
          .then(() => { window.__kineticNetworkProbe.fetch = true; })
          .catch(() => { window.__kineticNetworkProbe.fetch = false; });
        const xhr = new XMLHttpRequest();
        xhr.onload = () => { window.__kineticNetworkProbe.xhr = xhr.status === 200; };
        xhr.onerror = () => { window.__kineticNetworkProbe.xhr = false; };
        xhr.open('GET', 'https://httpbin.dev/get'); xhr.send();
        const ws = new WebSocket('wss://ws.postman-echo.com/raw');
        ws.onopen = () => { window.__kineticNetworkProbe.socket = true; ws.close(); };
        ws.onerror = () => { window.__kineticNetworkProbe.socket = false; };
        true;
        """, in: renderer)
        try await waitUntil(15) {
            (try? await self.javascript("Object.values(window.__kineticNetworkProbe).every(value => value !== null)", in: renderer)) as? Bool == true
        }
        let result = try await javascript("JSON.stringify(window.__kineticNetworkProbe)", in: renderer) as? String
        XCTAssertEqual(result, #"{"fetch":true,"xhr":true,"socket":true}"#)
    }

    func testMissingPageFailsWithoutChangingExistingDesktopAndFactoryRoutesWeb() async throws {
        XCTAssertTrue(WallpaperRuntimeManager.isRendererAvailable(for: .web))
        XCTAssertTrue(WallpaperRuntimeManager.isRendererAvailable(for: .scene), "Module 28 已注册独立 Scene Renderer")
        let model = Wallpaper(name: "缺失网页", type: .web, source: .local,
                              resourceURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let renderer = try XCTUnwrap(WallpaperRuntimeManager.standardRenderer(for: model) as? WebRenderer)
        defer { renderer.dispose() }
        do {
            try await renderer.prepare()
            XCTFail("Missing page should fail")
        } catch WebRendererError.missingEntry { }
    }

    // MARK: Issue #1 — kinetic-wallpaper://, Web Workers, Wallpaper Engine properties

    private func folder(_ files: [String: String]) throws -> (Wallpaper, URL) {
        let folder = TestWorkspaceDirectory.make(".build/WebRenderer/Fixtures")
        for (path, contents) in files {
            let url = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: url, atomically: true, encoding: .utf8)
        }
        return (Wallpaper(name: "网页测试", type: .web, source: .local, resourceURL: folder), folder)
    }

    private func text(_ selector: String, in renderer: WebRenderer) async -> String? {
        (try? await javascript("document.querySelector('\(selector)')?.textContent ?? null", in: renderer)) as? String
    }

    private func asyncJavaScript(_ body: String, in renderer: WebRenderer) async throws -> Any? {
        let web = try XCTUnwrap(renderer.contentView.webView)
        return try await web.callAsyncJavaScript(body, arguments: [:], in: nil, contentWorld: .page)
    }

    private static let issueReproFiles = [
        "index.html": """
        <!doctype html>
        <p id="module">module: no</p>
        <p id="fetch">fetch: no</p>
        <script>
          const out = document.getElementById('fetch');
          fetch('./data.json').then(r => r.json())
            .then(() => { out.textContent = 'fetch: ok'; })
            .catch(e => { out.textContent = 'fetch: ' + e; });
        </script>
        <script type="module" src="./main.js"></script>
        """,
        "main.js": "document.getElementById('module').textContent = 'module: ok';\n",
        "data.json": #"{ "a": 1 }"#
    ]

    /// The three-file reproduction from Issue #1.
    func testIssueReproLoadsModuleScriptAndFetchesItsOwnFile() async throws {
        let (model, folder) = try folder(Self.issueReproFiles)
        defer { try? FileManager.default.removeItem(at: folder) }
        let renderer = WebRenderer(wallpaper: model)
        defer { renderer.dispose() }
        try await renderer.prepare()
        let window = host(renderer)
        defer { window.close() }
        try await waitUntil(5) {
            let module = await self.text("#module", in: renderer), fetch = await self.text("#fetch", in: renderer)
            return module == "module: ok" && fetch != "fetch: no"
        }
        let fetched = await text("#fetch", in: renderer)
        XCTAssertEqual(fetched, "fetch: ok")
        let page = try await javascript("location.href", in: renderer) as? String
        XCTAssertEqual(page, "kinetic-wallpaper://\(model.id.uuidString.lowercased())/index.html")
        let context = try await javascript("""
        JSON.stringify({ secure: window.isSecureContext, subtle: !!(window.crypto && crypto.subtle),
          worklet: typeof AudioWorkletNode === 'function', origin: location.origin, webTransport: typeof WebTransport,
          storage: (() => { try { localStorage.setItem('k', '1'); return localStorage.getItem('k') === '1'; } catch (_) { return false; } })() })
        """, in: renderer) as? String
        print("ISSUE1 page context: \(context ?? "nil")")
        let secure = try await javascript("window.isSecureContext", in: renderer) as? Bool
        XCTAssertEqual(secure, true, "file:// was a secure context; crypto.subtle and AudioWorklet need one")
    }

    /// A Vite-style build: module script with `crossorigin` and an absolute src, imports, CSS and `fetch('/…')`.
    func testViteStyleBuildWithAbsolutePathsLoads() async throws {
        let (model, folder) = try folder([
            "index.html": """
            <!doctype html><html><head><meta charset="utf-8">
            <script type="module" crossorigin src="/assets/index-4f1c2a.js"></script>
            <link rel="stylesheet" crossorigin href="/assets/index-9b7e3d.css">
            </head><body><p id="out">waiting</p></body></html>
            """,
            "assets/index-4f1c2a.js": """
            import { label } from './chunk-1d2e3f.js';
            const data = await fetch('/data.json').then(r => r.json());
            const lazy = await import('/assets/lazy-7a8b9c.js');
            document.getElementById('out').textContent = label + ':' + data.value + ':' + lazy.name;
            """,
            "assets/chunk-1d2e3f.js": "export const label = 'vite';\n",
            "assets/lazy-7a8b9c.js": "export const name = 'lazy';\n",
            "assets/index-9b7e3d.css": "#out { color: rgb(1, 2, 3); }\n",
            "data.json": #"{ "value": 7 }"#
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let renderer = WebRenderer(wallpaper: model, allowsNetwork: false)
        defer { renderer.dispose() }
        try await renderer.prepare()
        let window = host(renderer)
        defer { window.close() }
        try await waitUntil(5) { await self.text("#out", in: renderer) != "waiting" }
        let output = await text("#out", in: renderer)
        XCTAssertEqual(output, "vite:7:lazy")
        let color = try await javascript("getComputedStyle(document.getElementById('out')).color", in: renderer) as? String
        XCTAssertEqual(color, "rgb(1, 2, 3)")
    }

    func testSchemeServesOnlyRegularFilesInsideTheWallpaperFolder() async throws {
        let secret = "kinetic-secret-\(UUID().uuidString)"
        let (model, folder) = try folder(["index.html": "<!doctype html><p>inside</p>", "sub/a.js": "1", "data.json": "{}"])
        let outside = folder.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder); try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try secret.write(to: outside.appendingPathComponent("secret.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("secret-link.txt"),
                                                   withDestinationURL: outside.appendingPathComponent("secret.txt"))
        let host = "abc-123", escape = "../" + outside.lastPathComponent + "/secret.txt"
        func served(_ string: String) -> URL? {
            WebWallpaperSchemeHandler.servedFile(for: URL(string: string)!, host: host, root: folder)
        }
        XCTAssertEqual(served("kinetic-wallpaper://abc-123/index.html")?.lastPathComponent, "index.html")
        XCTAssertEqual(served("kinetic-wallpaper://ABC-123/sub/a.js?v=2#top")?.lastPathComponent, "a.js")
        XCTAssertEqual(served("kinetic-wallpaper://abc-123/sub/../data.json")?.lastPathComponent, "data.json")
        XCTAssertNil(served("kinetic-wallpaper://abc-123/" + escape))
        XCTAssertNil(served("kinetic-wallpaper://abc-123/sub/../../" + outside.lastPathComponent + "/secret.txt"))
        XCTAssertNil(served("kinetic-wallpaper://abc-123/%2e%2e/" + outside.lastPathComponent + "/secret.txt"))
        XCTAssertNil(served("kinetic-wallpaper://abc-123/sub/..%2F..%2F" + outside.lastPathComponent + "%2Fsecret.txt"))
        XCTAssertNil(served("kinetic-wallpaper://abc-123/link/secret.txt"))
        XCTAssertNil(served("kinetic-wallpaper://abc-123/secret-link.txt"))
        XCTAssertNil(served("kinetic-wallpaper://other/index.html"))
        XCTAssertNil(served("file://" + folder.appendingPathComponent("index.html").path))
        XCTAssertNil(served("kinetic-wallpaper://abc-123/"))
        XCTAssertNil(served("kinetic-wallpaper://abc-123/sub"), "Folders are not served")
        XCTAssertNil(served("kinetic-wallpaper://abc-123/missing.js"))
        XCTAssertNil(served("kinetic-wallpaper://abc-123/index.html%00.js"))
        func allows(_ string: String, host: String? = "abc-123") -> Bool {
            WebWallpaperPolicy.allowsNavigation(to: URL(string: string), isMainFrame: true, root: folder, host: host)
        }
        XCTAssertTrue(allows("kinetic-wallpaper://abc-123/sub/page.html"))
        XCTAssertFalse(allows("kinetic-wallpaper://other/index.html"))
        XCTAssertFalse(allows("kinetic-wallpaper://abc-123/%2e%2e/" + outside.lastPathComponent + "/secret.txt"))
        XCTAssertFalse(allows("kinetic-wallpaper://abc-123/link/secret.txt"))
        XCTAssertFalse(allows("kinetic-wallpaper://abc-123/index.html", host: nil))

        // The same requests from a live page: nothing outside the folder comes back.
        let renderer = WebRenderer(wallpaper: model, allowsNetwork: false)
        defer { renderer.dispose() }
        try await renderer.prepare()
        let window = self.host(renderer)
        defer { window.close() }
        let results = try await asyncJavaScript("""
        const results = {};
        for (const path of ['/link/secret.txt', '/secret-link.txt', '/\(escape)', '/%2e%2e/\(outside.lastPathComponent)/secret.txt',
                            '/sub/..%2F..%2F\(outside.lastPathComponent)%2Fsecret.txt', '/sub', '/data.json']) {
          try { const r = await fetch(path); results[path] = r.status + ':' + await r.text(); }
          catch (e) { results[path] = 'error'; }
        }
        for (const url of ['kinetic-wallpaper://other/index.html', 'file://\(folder.appendingPathComponent("index.html").path)']) {
          try { const r = await fetch(url); results[url] = r.status + ':' + await r.text(); } catch (e) { results[url] = 'error'; }
        }
        return JSON.stringify(results);
        """, in: renderer) as? String
        let report = try XCTUnwrap(results)
        print("ISSUE1 escape probes: \(report)")
        XCTAssertFalse(report.contains(secret))
        XCTAssertTrue(report.contains(#""/data.json":"200:{}""#), report)
        XCTAssertTrue(report.contains(#""/sub":"404:""#), report)
    }

    func testSchemeMIMETypesAndRangeParsing() {
        func mime(_ name: String) -> String { WebWallpaperSchemeHandler.mimeType(for: URL(fileURLWithPath: "/w/" + name)) }
        XCTAssertEqual(mime("main.js"), "text/javascript")
        XCTAssertEqual(mime("chunk.MJS"), "text/javascript")
        XCTAssertEqual(mime("draco.wasm"), "application/wasm")
        XCTAssertEqual(mime("data.json"), "application/json")
        XCTAssertEqual(mime("index.html"), "text/html")
        XCTAssertEqual(mime("index.htm"), "text/html")
        XCTAssertEqual(mime("style.css"), "text/css")
        XCTAssertEqual(mime("logo.svg"), "image/svg+xml")
        XCTAssertEqual(mime("photo.png"), "image/png")
        XCTAssertEqual(mime("loop.mp4"), "video/mp4")
        XCTAssertEqual(mime("model.unknownext"), "application/octet-stream")
        XCTAssertEqual(mime("LICENSE"), "application/octet-stream")

        typealias ByteRange = WebWallpaperSchemeHandler.ByteRange
        func range(_ header: String?, _ size: Int64 = 10) -> ByteRange { WebWallpaperSchemeHandler.byteRange(header, fileSize: size) }
        XCTAssertEqual(range(nil), .whole)
        XCTAssertEqual(range("bytes=0-0"), .partial(offset: 0, length: 1))
        XCTAssertEqual(range("bytes=2-5"), .partial(offset: 2, length: 4))
        XCTAssertEqual(range("bytes=2-500"), .partial(offset: 2, length: 8))
        XCTAssertEqual(range("bytes=4-"), .partial(offset: 4, length: 6))
        XCTAssertEqual(range("bytes=-3"), .partial(offset: 7, length: 3))
        XCTAssertEqual(range("bytes=-30"), .partial(offset: 0, length: 10))
        XCTAssertEqual(range(" BYTES=1-2 "), .partial(offset: 1, length: 2))
        XCTAssertEqual(range("bytes=10-"), .unsatisfiable)
        XCTAssertEqual(range("bytes=12-20"), .unsatisfiable)
        XCTAssertEqual(range("bytes=-0"), .unsatisfiable)
        XCTAssertEqual(range("bytes=0-", 0), .unsatisfiable)
        XCTAssertEqual(range("bytes=-5", 0), .unsatisfiable)
        XCTAssertEqual(range("bytes=5-2"), .whole, "Invalid ranges are ignored")
        XCTAssertEqual(range("bytes=0-1,4-5"), .whole, "Multiple ranges get the whole file")
        XCTAssertEqual(range("bytes=a-b"), .whole)
        XCTAssertEqual(range("items=0-1"), .whole)
        XCTAssertEqual(range("bytes=99999999999999999999-"), .whole)
    }

    func testSchemeAnswersRangeRequests() async throws {
        let (model, folder) = try folder(["index.html": "<!doctype html><p>range</p>", "bytes.kinetictest": "0123456789"])
        defer { try? FileManager.default.removeItem(at: folder) }
        let renderer = WebRenderer(wallpaper: model, allowsNetwork: false)
        defer { renderer.dispose() }
        try await renderer.prepare()
        let window = host(renderer)
        defer { window.close() }
        let result = try await asyncJavaScript("""
        const out = [];
        for (const range of [null, 'bytes=2-5', 'bytes=-3', 'bytes=7-', 'bytes=20-']) {
          const r = await fetch('/bytes.kinetictest', range ? { headers: { Range: range } } : {});
          out.push([r.status, await r.text(), r.headers.get('Content-Range'), r.headers.get('Accept-Ranges'),
                    r.headers.get('Content-Type')].join('|'));
        }
        return out;
        """, in: renderer) as? [String]
        XCTAssertEqual(result, [
            "200|0123456789||bytes|application/octet-stream",
            "206|2345|bytes 2-5/10|bytes|application/octet-stream",
            "206|789|bytes 7-9/10|bytes|application/octet-stream",
            "206|789|bytes 7-9/10|bytes|application/octet-stream",
            "416||bytes */10|bytes|"
        ])
    }

    // MARK: Web Workers

    func testAllowedWorkersRunWhileSharedWorkerAndWebRTCStayRemoved() async throws {
        let (model, folder) = try folder([
            "index.html": "<!doctype html><p>workers</p>",
            "worker.js": "self.onmessage = event => self.postMessage(event.data * 3);\n"
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        var options = WebPlaybackOptions(); options.workersEnabled = true
        let renderer = WebRenderer(wallpaper: model, allowsNetwork: false, options: options)
        defer { renderer.dispose() }
        try await renderer.prepare()
        let window = host(renderer)
        defer { window.close() }
        let removed = try await javascript(
            "['SharedWorker','RTCPeerConnection','webkitRTCPeerConnection'].every(key => typeof window[key] === 'undefined')",
            in: renderer) as? Bool
        XCTAssertEqual(removed, true)
        let result = try await asyncJavaScript("""
        const roundTrip = (worker, value) => new Promise((resolve, reject) => {
          worker.onmessage = event => { resolve(event.data); worker.terminate(); };
          worker.onerror = event => reject(new Error(event.message || 'worker error'));
          worker.postMessage(value);
        });
        const blob = new Blob(['self.onmessage = event => self.postMessage(event.data * 2);'], { type: 'text/javascript' });
        const fromBlob = await roundTrip(new Worker(URL.createObjectURL(blob)), 21);
        const fromFile = await roundTrip(new Worker('worker.js'), 5);
        return [typeof Worker, fromBlob, fromFile];
        """, in: renderer) as? [Any]
        XCTAssertEqual(result?[0] as? String, "function")
        XCTAssertEqual((result?[1] as? NSNumber)?.intValue, 42)
        XCTAssertEqual((result?[2] as? NSNumber)?.intValue, 15)
    }

    /// Worker requests skip the page's fetch / WebSocket wrappers, so only WebKit's content rules can stop them.
    /// Each blocked case is paired with the same request that the rules allow, which must get through:
    /// otherwise a failure could just mean this Mac is offline.
    func testWorkerRequestsStayUnderTheNetworkRules() async throws {
        let probe = """
        self.onmessage = async event => {
          const { fetchURL, socketURL, scriptURL } = event.data, result = {};
          try { await fetch(fetchURL, { mode: 'no-cors', cache: 'no-store' }); result.fetch = 'allowed'; }
          catch (_) { result.fetch = 'blocked'; }
          result.socket = await new Promise(resolve => {
            try {
              const socket = new WebSocket(socketURL);
              socket.onopen = () => { socket.close(); resolve('allowed'); };
              socket.onerror = () => resolve('blocked');
              setTimeout(() => resolve('timeout'), 8000);
            } catch (_) { resolve('blocked'); }
          });
          try { importScripts(scriptURL); result.script = 'allowed'; } catch (_) { result.script = 'blocked'; }
          self.postMessage(result);
        };
        """
        let (model, folder) = try folder(["index.html": "<!doctype html><p>probe</p>", "probe.js": probe])
        defer { try? FileManager.default.removeItem(at: folder) }
        var options = WebPlaybackOptions(); options.workersEnabled = true
        func run(allowsNetwork: Bool, fetch: String, socket: String, script: String) async throws -> [String: String] {
            let renderer = WebRenderer(wallpaper: model, allowsNetwork: allowsNetwork, options: options)
            defer { renderer.dispose() }
            try await renderer.prepare()
            let window = host(renderer)
            defer { window.close() }
            let result = try await asyncJavaScript("""
            const worker = new Worker('probe.js');
            const result = await new Promise((resolve, reject) => {
              worker.onmessage = event => resolve(event.data);
              worker.onerror = event => reject(new Error(event.message || 'worker error'));
              worker.postMessage({ fetchURL: '\(fetch)', socketURL: '\(socket)', scriptURL: '\(script)' });
            });
            worker.terminate();
            return JSON.stringify(result);
            """, in: renderer) as? String
            let data = Data(try XCTUnwrap(result).utf8)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: String])
        }
        let secureFetch = "https://example.com/", secureSocket = "wss://echo.websocket.org/"
        let secureScript = "https://cdn.jsdelivr.net/npm/lodash@4.17.21/lodash.min.js"
        let online = try await run(allowsNetwork: true, fetch: secureFetch, socket: secureSocket, script: secureScript)
        let offline = try await run(allowsNetwork: false, fetch: secureFetch, socket: secureSocket, script: secureScript)
        let insecure = try await run(allowsNetwork: true, fetch: "http://example.com/", socket: "ws://echo.websocket.org/",
                                     script: "http://cdn.jsdelivr.net/npm/lodash@4.17.21/lodash.min.js")
        print("ISSUE1 worker network: online=\(online) offline=\(offline) insecure=\(insecure)")
        // Blocked whatever the network does.
        XCTAssertEqual(insecure["fetch"], "blocked")
        XCTAssertEqual(insecure["script"], "blocked")
        XCTAssertNotEqual(insecure["socket"], "allowed")
        for key in ["fetch", "socket", "script"] {
            guard online[key] == "allowed" else {
                print("ISSUE1 worker network: \(key) control did not get through (offline?), its offline check is inconclusive")
                continue
            }
            XCTAssertEqual(offline[key], "blocked", "Worker \(key) must be blocked when network access is off")
        }
        guard ["fetch", "socket", "script"].allSatisfy({ online[$0] == "allowed" }) else {
            throw XCTSkip("The allowed requests did not get through (offline?): \(online)")
        }
    }

    // MARK: Wallpaper Engine properties

    private static let projectJSON = #"""
    {
      "file": "index.html", "title": "Properties", "type": "web",
      "general": { "properties": {
        "schemecolor": { "order": 0, "text": "ui_browse_properties_scheme_color", "type": "color", "value": "0.2 0.4 0.6" },
        "speed": { "order": 1, "text": "Speed", "type": "slider", "min": 0, "max": 10, "value": 2.5 },
        "showclock": { "order": 2, "text": "Clock", "type": "bool", "value": true },
        "mode": { "order": 3, "text": "Mode", "type": "combo", "value": 1, "options": [{ "label": "A", "value": 1 }] },
        "title": { "order": 4, "text": "Title", "type": "textinput", "value": "</script>\"');window.escaped=true;//" },
        "label": { "order": 5, "text": "Only a label", "type": "text" },
        "broken": "not an object"
      } }
    }
    """#

    private func propertyCalls(page: String, project: String?, extraWait: UInt64 = 300_000_000) async throws -> [[String: Any]] {
        var files = ["index.html": page]
        if let project { files["project.json"] = project }
        let (model, folder) = try folder(files)
        defer { try? FileManager.default.removeItem(at: folder) }
        let renderer = WebRenderer(wallpaper: model, allowsNetwork: false)
        defer { renderer.dispose() }
        try await renderer.prepare()
        let window = host(renderer)
        defer { window.close() }
        renderer.play()
        try await waitUntil(5) { ((try? await self.javascript("window.pageReady === true", in: renderer)) as? Bool) == true }
        try await Task.sleep(nanoseconds: extraWait)
        let calls = try await javascript("JSON.stringify(window.calls || [])", in: renderer) as? String
        let escaped = try await javascript("window.escaped === true", in: renderer) as? Bool
        XCTAssertEqual(escaped, false)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(XCTUnwrap(calls).utf8)) as? [[String: Any]])
    }

    private func assertDefaults(_ calls: [[String: Any]], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(calls.count, 1, "applyUserProperties runs once", file: file, line: line)
        guard let properties = calls.first as? [String: [String: Any]] else { return XCTFail("No properties", file: file, line: line) }
        XCTAssertEqual(Set(properties.keys), ["schemecolor", "speed", "showclock", "mode", "title"], file: file, line: line)
        XCTAssertEqual(properties["schemecolor"]?["type"] as? String, "color", file: file, line: line)
        XCTAssertEqual(properties["schemecolor"]?["value"] as? String, "0.2 0.4 0.6", file: file, line: line)
        XCTAssertEqual((properties["speed"]?["value"] as? NSNumber)?.doubleValue, 2.5, file: file, line: line)
        XCTAssertEqual(properties["showclock"]?["type"] as? String, "bool", file: file, line: line)
        XCTAssertEqual((properties["mode"]?["value"] as? NSNumber)?.intValue, 1, file: file, line: line)
        XCTAssertEqual(properties["title"]?["value"] as? String, "</script>\"');window.escaped=true;//", file: file, line: line)
    }

    func testWallpaperEnginePropertyDefaultsReachTheListenerOnceAfterLoad() async throws {
        let early = """
        <!doctype html><script>
        window.calls = [];
        window.wallpaperPropertyListener = { applyUserProperties(p) { window.calls.push(p); } };
        window.addEventListener('load', () => { window.pageReady = true; });
        </script>
        """
        assertDefaults(try await propertyCalls(page: early, project: Self.projectJSON))

        let declared = """
        <!doctype html><script>
        window.calls = [];
        var wallpaperPropertyListener = { applyUserProperties(p) { window.calls.push(p); } };
        window.addEventListener('load', () => { window.pageReady = true; });
        </script>
        """
        assertDefaults(try await propertyCalls(page: declared, project: Self.projectJSON))

        let late = """
        <!doctype html><script>
        window.calls = [];
        window.addEventListener('load', () => setTimeout(() => {
          window.wallpaperPropertyListener = { applyUserProperties(p) { window.calls.push(p); } };
          window.pageReady = true;
        }, 100));
        </script>
        """
        let lateCalls = try await propertyCalls(page: late, project: Self.projectJSON)
        assertDefaults(lateCalls)
    }

    func testBooleanPropertiesStayBooleansAndCallsComeAfterLoad() async throws {
        let (model, folder) = try folder([
            "index.html": """
            <!doctype html><script>
            window.wallpaperPropertyListener = { applyUserProperties(p) {
              window.afterLoad = document.readyState === 'complete'; window.boolType = typeof p.showclock.value;
              window.numberType = typeof p.speed.value;
            } };
            </script>
            """,
            "project.json": Self.projectJSON
        ])
        defer { try? FileManager.default.removeItem(at: folder) }
        let renderer = WebRenderer(wallpaper: model, allowsNetwork: false)
        defer { renderer.dispose() }
        try await renderer.prepare()
        let window = host(renderer)
        defer { window.close() }
        try await waitUntil(5) { ((try? await self.javascript("window.afterLoad", in: renderer)) as? Bool) != nil }
        let types = try await javascript("[window.afterLoad, window.boolType, window.numberType]", in: renderer) as? [Any]
        XCTAssertEqual(types?[0] as? Bool, true)
        XCTAssertEqual(types?[1] as? String, "boolean")
        XCTAssertEqual(types?[2] as? String, "number")
    }

    func testMissingOrBrokenProjectJSONLeavesThePageAlone() async throws {
        let page = """
        <!doctype html><script>
        window.calls = [];
        window.wallpaperPropertyListener = { applyUserProperties(p) { window.calls.push(p); throw new Error('listener failure'); } };
        window.addEventListener('load', () => { window.pageReady = true; });
        </script>
        """
        for project in [nil, "{ not json", #"{"general":{"properties":"nope"}}"#, #"{"general":{}}"#, "[]"] as [String?] {
            let calls = try await propertyCalls(page: page, project: project)
            XCTAssertEqual(calls.count, 0, project ?? "no project.json")
        }
        // A listener that throws does not stop the page.
        let thrown = try await propertyCalls(page: page.replacingOccurrences(of: "window.pageReady = true;",
                                                                             with: "setTimeout(() => { window.pageReady = true; }, 50);"),
                                             project: Self.projectJSON)
        XCTAssertEqual(thrown.count, 1)

        let (_, folder) = try folder(["index.html": page])
        let outside = folder.deletingLastPathComponent().appendingPathComponent("project-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: folder); try? FileManager.default.removeItem(at: outside) }
        try Self.projectJSON.write(to: outside, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("project.json"), withDestinationURL: outside)
        XCTAssertTrue(WebWallpaperProperties.defaults(forWallpaperAt: folder).isEmpty, "project.json outside the folder is ignored")
        XCTAssertNil(WebWallpaperProperties.script(forWallpaperAt: folder))
        try FileManager.default.removeItem(at: folder.appendingPathComponent("project.json"))
        let huge = Self.projectJSON.replacingOccurrences(of: "\"title\": \"Properties\"",
                                                          with: "\"title\": \"" + String(repeating: "x", count: 1_100_000) + "\"")
        try huge.write(to: folder.appendingPathComponent("project.json"), atomically: true, encoding: .utf8)
        XCTAssertTrue(WebWallpaperProperties.defaults(forWallpaperAt: folder).isEmpty, "project.json over 1 MB is ignored")
        try ("\u{FEFF}" + Self.projectJSON).write(to: folder.appendingPathComponent("project.json"), atomically: true, encoding: .utf8)
        XCTAssertEqual(WebWallpaperProperties.defaults(forWallpaperAt: folder).count, 5, "A UTF-8 byte order mark is accepted")
    }

    /// The card hover preview loads through the same scheme and gets the same defaults.
    func testHoverPreviewUsesTheSchemeWorkerChoiceAndProperties() async throws {
        var files = Self.issueReproFiles
        files["project.json"] = Self.projectJSON
        files["index.html"]! += """
        <script>
        window.calls = [];
        window.wallpaperPropertyListener = { applyUserProperties(p) { window.calls.push(p); } };
        </script>
        """
        let (model, folder) = try folder(files)
        defer { try? FileManager.default.removeItem(at: folder) }
        let previous = WebRenderer.optionsProvider
        defer { WebRenderer.optionsProvider = previous }
        for workers in [false, true] {
            WebRenderer.optionsProvider = { _ in var options = WebPlaybackOptions(); options.workersEnabled = workers; return options }
            let session = try XCTUnwrap(WebPreviewSession(wallpaper: model))
            let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 320, height: 200),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            session.contentView.frame = window.contentView?.bounds ?? .zero
            window.contentView?.addSubview(session.contentView)
            window.orderFrontRegardless()
            defer { session.invalidate(); window.close() }
            session.start()
            try await waitUntil(15) { session.state == .playing }
            let web = try XCTUnwrap(session.webView)
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            var state: [Any] = []
            repeat {
                state = (try await web.evaluateJavaScript("""
                [document.getElementById('module').textContent, document.getElementById('fetch').textContent,
                 window.calls.length, typeof Worker, typeof SharedWorker, location.protocol]
                """) as? [Any]) ?? []
                if (state.first as? String) == "module: ok", (state[safe: 2] as? NSNumber)?.intValue == 1 { break }
                try await Task.sleep(nanoseconds: 30_000_000)
            } while ProcessInfo.processInfo.systemUptime < deadline
            XCTAssertEqual(state[safe: 0] as? String, "module: ok")
            XCTAssertEqual(state[safe: 1] as? String, "fetch: ok")
            XCTAssertEqual((state[safe: 2] as? NSNumber)?.intValue, 1)
            XCTAssertEqual(state[safe: 3] as? String, workers ? "function" : "undefined")
            XCTAssertEqual(state[safe: 4] as? String, "undefined")
            XCTAssertEqual(state[safe: 5] as? String, "kinetic-wallpaper:")
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
