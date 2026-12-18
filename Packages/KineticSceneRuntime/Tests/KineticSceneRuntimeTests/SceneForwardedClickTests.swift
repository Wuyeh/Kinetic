import AppKit
import CoreGraphics
import Foundation
import ImageIO
@_spi(KineticTesting) import KineticWPEEngine
import UniformTypeIdentifiers
import XCTest
@testable import KineticSceneRuntime

/// Kinetic 1.1.4: clicks on the desktop are forwarded to the scene while its window stays click-through.
final class SceneForwardedClickTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        root = package.appendingPathComponent(".build/ForwardedClickFixtures/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try write("project.json", ["type": "scene", "file": "scene.json", "title": "Forwarded click test"])
        try write("models/layer.json", ["material": "materials/base.json"])
        try write("materials/base.json", ["passes": [["shader": "solidcolor", "blending": "disabled",
            "textures": ["pixel.png"], "constantshadervalues": ["g_Color": [0, 1, 0, 1]]]]])
        let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1); context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        let output = try XCTUnwrap(CGImageDestinationCreateWithURL(root.appendingPathComponent("pixel.png") as CFURL,
                                                                    UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
    }

    override func tearDownWithError() throws { if let root { try? FileManager.default.removeItem(at: root) } }

    private func write(_ path: String, _ object: Any) throws {
        let target = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: object).write(to: target)
    }

    /// One 64×64 layer covering the canvas; `visibleScript` drives its visibility.
    private func writeScene(visibleScript: String?) throws {
        var layer: [String: Any] = ["id": 1, "name": "Layer", "image": "models/layer.json", "size": "64 64 0", "origin": "32 32 0"]
        if let visibleScript { layer["visible"] = ["value": true, "script": visibleScript] }
        try write("scene.json", ["camera": ["center": "0 0 0"],
            "general": ["orthogonalprojection": ["width": 64, "height": 64], "clearcolor": "0 0 0"],
            "objects": [layer]])
    }

    private func centerPixel(_ image: CGImage) throws -> [UInt8] {
        let context = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        let offset = ((image.height / 2) * image.width + image.width / 2) * 4
        return [data[offset], data[offset + 1], data[offset + 2], data[offset + 3]]
    }

    /// A press and release forwarded onto the layer reach its `cursorClick` handler; the scene draws without the
    /// wallpaper window taking the click. Scripts with cursor handlers skip the bounded tier for the complete engine.
    @MainActor func testForwardedClickReachesCursorClickScript() async throws {
        try writeScene(visibleScript: """
            'use strict';
            let clicked = false;
            export function cursorClick(event) { clicked = true; }
            export function update(value) { return !clicked; }
            """)
        let runtime = KineticSceneRuntime(root: root)
        defer { runtime.dispose() }
        runtime.displayView.frame = CGRect(x: 0, y: 0, width: 64, height: 64)
        try await runtime.prepare()
        let host = try XCTUnwrap(runtime.fullHostForTesting, "cursor handlers need the complete engine")
        runtime.setForwardedClicksEnabled(true)
        runtime.play()
        let view = CGRect(x: 1000, y: 500, width: 64, height: 64)
        let center = CGPoint(x: view.midX, y: view.midY)
        func settle(until predicate: ([UInt8]) -> Bool) async throws -> [UInt8] {
            var color: [UInt8] = []
            for _ in 0..<40 {
                host.simulatePointerForTesting(at: center, viewFrameInScreen: view)
                try await Task.sleep(nanoseconds: 40_000_000)
                await host.renderFrameNow()
                if let frame = await host.captureFrame() { color = try centerPixel(frame) }
                if color.count == 4, predicate(color) { break }
            }
            return color
        }
        let before = try await settle(until: { $0[1] > 200 })
        XCTAssertGreaterThan(before[1], 200, "layer shown before the click \(before)")
        host.forwardPointerForTesting(.down, at: center, viewFrameInScreen: view)
        await host.renderFrameNow()
        host.forwardPointerForTesting(.up, at: center, viewFrameInScreen: view)
        let after = try await settle(until: { $0[1] < 30 })
        XCTAssertLessThan(after[1], 30, "cursorClick hid the layer \(after)")
    }

    /// Without forwarding armed, a forwarded press does nothing (the setting is off).
    @MainActor func testForwardedClickIsIgnoredUntilArmed() async throws {
        try writeScene(visibleScript: """
            'use strict';
            let clicked = false;
            export function cursorClick(event) { clicked = true; }
            export function update(value) { return !clicked; }
            """)
        let runtime = KineticSceneRuntime(root: root)
        defer { runtime.dispose() }
        runtime.displayView.frame = CGRect(x: 0, y: 0, width: 64, height: 64)
        try await runtime.prepare()
        let host = try XCTUnwrap(runtime.fullHostForTesting)
        runtime.play()
        let view = CGRect(x: 1000, y: 500, width: 64, height: 64)
        let center = CGPoint(x: view.midX, y: view.midY)
        for _ in 0..<5 {
            host.simulatePointerForTesting(at: center, viewFrameInScreen: view)
            host.forwardPointerForTesting(.down, at: center, viewFrameInScreen: view)
            await host.renderFrameNow()
            host.forwardPointerForTesting(.up, at: center, viewFrameInScreen: view)
            try await Task.sleep(nanoseconds: 40_000_000)
            await host.renderFrameNow()
        }
        let frame = await host.captureFrame()
        let color = try centerPixel(try XCTUnwrap(frame))
        XCTAssertGreaterThan(color[1], 200, "no click input while forwarding is off \(color)")
    }

    /// Idle cost: arming forwarded clicks leaves a static scene's display link paused (upstream's Interaction mode
    /// would run it continuously); a forwarded press draws one frame on demand.
    @MainActor func testArmingKeepsStaticSceneOnDemand() async throws {
        try writeScene(visibleScript: nil)
        let host = try KineticWPESceneHost(sceneFolder: root, engineAssets: nil, size: CGSize(width: 64, height: 64),
                                           collectPerformanceDiagnostics: true)
        _ = try await host.prepare(timeout: 10)
        host.play()
        try await Task.sleep(nanoseconds: 500_000_000)
        let idleSnapshot = await host.performanceSnapshot()
        let idle = try XCTUnwrap(idleSnapshot)
        XCTAssertTrue(idle.isPaused, "a static scene draws on demand")
        host.setForwardedClicksEnabled(true)
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let armedSnapshot = await host.performanceSnapshot()
        let armed = try XCTUnwrap(armedSnapshot)
        XCTAssertTrue(armed.isPaused, "arming must not start continuous frames")
        XCTAssertLessThanOrEqual(armed.renderedFrames, idle.renderedFrames + 1, "no frames while idle and armed")
        let view = CGRect(x: 1000, y: 500, width: 64, height: 64)
        host.forwardPointerForTesting(.down, at: CGPoint(x: view.midX, y: view.midY), viewFrameInScreen: view)
        var pressed = armed
        for _ in 0..<50 where pressed.renderedFrames == armed.renderedFrames {
            try await Task.sleep(nanoseconds: 20_000_000)
            let snapshot = await host.performanceSnapshot()
            pressed = try XCTUnwrap(snapshot)
        }
        XCTAssertGreaterThan(pressed.renderedFrames, armed.renderedFrames, "a forwarded press draws a frame")
        XCTAssertTrue(pressed.isPaused)
        await host.dispose()
    }

    private func settle(_ host: KineticWPESceneHost, view: CGRect, at point: CGPoint,
                        until predicate: ([UInt8]) -> Bool) async throws -> [UInt8] {
        var color: [UInt8] = []
        for _ in 0..<40 {
            try await Task.sleep(nanoseconds: 40_000_000)
            await host.renderFrameNow()
            if let frame = await host.captureFrame() { color = try centerPixel(frame) }
            if color.count == 4, predicate(color) { break }
        }
        return color
    }

    /// The cursor over the desktop drives cursorEnter / cursorLeave scripts (hover highlights) while clicks are forwarded;
    /// leaving the desktop counts as leaving every layer.
    @MainActor func testForwardedHoverReachesCursorEnterAndLeave() async throws {
        try writeScene(visibleScript: """
            'use strict';
            let over = false;
            export function cursorEnter(event) { over = true; }
            export function cursorLeave(event) { over = false; }
            export function update(value) { return !over; }
            """)
        let runtime = KineticSceneRuntime(root: root)
        defer { runtime.dispose() }
        runtime.displayView.frame = CGRect(x: 0, y: 0, width: 64, height: 64)
        try await runtime.prepare()
        let host = try XCTUnwrap(runtime.fullHostForTesting, "hover handlers need the complete engine")
        runtime.setForwardedClicksEnabled(true)
        runtime.play()
        let view = CGRect(x: 1000, y: 500, width: 64, height: 64)
        let center = CGPoint(x: view.midX, y: view.midY)
        let shown = try await settle(host, view: view, at: center) { $0[1] > 200 }
        XCTAssertGreaterThan(shown[1], 200, "shown before the cursor arrives \(shown)")
        host.forwardPointerForTesting(.moved, at: center, viewFrameInScreen: view)
        let hovered = try await settle(host, view: view, at: center) { $0[1] < 30 }
        XCTAssertLessThan(hovered[1], 30, "cursorEnter hid the layer \(hovered)")
        host.forwardPointerForTesting(.exited, at: center, viewFrameInScreen: view)
        let left = try await settle(host, view: view, at: center) { $0[1] > 200 }
        XCTAssertGreaterThan(left[1], 200, "cursorLeave showed it again \(left)")
    }

    /// Visible layers whose scripts handle clicks are published as click regions, with the click test's box;
    /// layers without click handlers and hidden ones are not.
    @MainActor func testClickableLayersArePublishedAsRegions() async throws {
        try write("scene.json", ["camera": ["center": "0 0 0"],
            "general": ["orthogonalprojection": ["width": 128, "height": 128], "clearcolor": "0 0 0"],
            "objects": [
                ["id": 1, "name": "Button", "image": "models/layer.json", "size": "32 32 0", "origin": "32 96 0",
                 "visible": ["value": true, "script": "export function cursorClick(event) {}\nexport function update(value) { return true; }"]],
                ["id": 2, "name": "Plain", "image": "models/layer.json", "size": "32 32 0", "origin": "96 96 0",
                 "visible": ["value": true, "script": "export function update(value) { return true; }"]],
                ["id": 3, "name": "Hidden", "image": "models/layer.json", "size": "32 32 0", "origin": "96 32 0",
                 "visible": ["value": true, "script": "export function cursorClick(event) {}\nexport function update(value) { return false; }"]],
            ]])
        let runtime = KineticSceneRuntime(root: root)
        defer { runtime.dispose() }
        runtime.displayView.frame = CGRect(x: 0, y: 0, width: 128, height: 128)
        try await runtime.prepare()
        let host = try XCTUnwrap(runtime.fullHostForTesting)
        XCTAssertEqual(host.interactiveRegions(viewFrameInScreen: CGRect(x: 0, y: 0, width: 128, height: 128)), [],
                       "nothing until clicks are forwarded")
        runtime.setForwardedClicksEnabled(true)
        runtime.play()
        let view = CGRect(x: 1000, y: 500, width: 128, height: 128)
        var regions: [CGRect] = []
        for _ in 0..<40 {
            try await Task.sleep(nanoseconds: 40_000_000)
            await host.renderFrameNow()
            regions = host.interactiveRegions(viewFrameInScreen: view)
            if regions.count == 1 { break }
        }
        XCTAssertEqual(regions.count, 1, "only the visible button \(regions)")
        let button = try XCTUnwrap(regions.first)
        // Authored origin (32, 96) is Y-up: the button sits top-left, 32 points square.
        XCTAssertEqual(button.minX, view.minX + 16, accuracy: 1.5)
        XCTAssertEqual(button.maxX, view.minX + 48, accuracy: 1.5)
        XCTAssertEqual(button.minY, view.minY + 80, accuracy: 1.5)
        XCTAssertEqual(button.maxY, view.minY + 112, accuracy: 1.5)
        runtime.setForwardedClicksEnabled(false)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(host.interactiveRegions(viewFrameInScreen: view), [], "cleared when forwarding is switched off")
    }

    /// Idle cost: cursor moves over the desktop draw nothing in a scene without hover scripts.
    @MainActor func testHoverDrawsNothingWithoutHoverScripts() async throws {
        // Scripts tick every frame anyway; a scene without them draws only on demand.
        try writeScene(visibleScript: nil)
        let host = try KineticWPESceneHost(sceneFolder: root, engineAssets: nil, size: CGSize(width: 64, height: 64),
                                           collectPerformanceDiagnostics: true)
        _ = try await host.prepare(timeout: 10)
        host.play()
        host.setForwardedClicksEnabled(true)
        try await Task.sleep(nanoseconds: 800_000_000)
        let beforeSnapshot = await host.performanceSnapshot()
        let before = try XCTUnwrap(beforeSnapshot)
        let view = CGRect(x: 1000, y: 500, width: 64, height: 64)
        for step in 0..<30 {
            host.forwardPointerForTesting(.moved, at: CGPoint(x: view.minX + CGFloat(step), y: view.midY), viewFrameInScreen: view)
            try await Task.sleep(nanoseconds: 16_000_000)
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        let afterSnapshot = await host.performanceSnapshot()
        let after = try XCTUnwrap(afterSnapshot)
        XCTAssertTrue(after.isPaused)
        XCTAssertEqual(after.renderedFrames, before.renderedFrames, "no frames for cursor moves")
        await host.dispose()
    }
}
