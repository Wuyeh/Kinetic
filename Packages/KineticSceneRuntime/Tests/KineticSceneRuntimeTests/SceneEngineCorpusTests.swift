import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import KineticSceneRuntime

/// Engine rewrite safety net. Renders a corpus of real scenes through the public `KineticSceneRuntime` API only, so the
/// same test records reference frames from the current engine and later checks a replacement engine against them.
///
/// Off unless `KINETIC_ENGINE_CORPUS_OUT` names an output folder (the corpus is the user's own Wallpaper Engine copy and
/// Workshop downloads, which never enter the repository). Other settings:
/// - `KINETIC_ENGINE_ASSETS`: the Wallpaper Engine folder (or its `assets` folder); its preview scenes form the default corpus.
/// - `KINETIC_ENGINE_CORPUS_SCENES`: extra scene folders, one per line (Workshop items).
/// - `KINETIC_ENGINE_CORPUS_FILTER`: only scenes whose path contains this text.
/// - `KINETIC_ENGINE_CORPUS_PLAY_SECONDS`: how long to play before the second capture (default 2).
/// - `KINETIC_ENGINE_CORPUS_BASELINE`: an earlier output folder; each first frame is compared with it.
final class SceneEngineCorpusTests: XCTestCase {
    private struct Settings {
        let output: URL
        let assets: URL?
        let scenes: [URL]
        let playSeconds: Double
        let baseline: URL?
    }

    struct Entry: Codable {
        var id: String
        var path: String
        var tier: String
        var error: String?
        var prepareSeconds: Double
        var canvas: [Double]?
        var firstFrame: String?
        var playingFrame: String?
        var playingFrameDiffersFromFirst: Bool?
        var baselineMeanError: Double?
        var baselineChangedFraction: Double?
        var baselineNote: String?
        var playbackMeanError: Double?, playbackChangedFraction: Double?
        var firstParticles: Int?, playingParticles: Int?
        var textureBytes: Int?, renderTargetBytes: Int?
        var playingLuma: Double?, referencePlayingLuma: Double?
        var playingBounds: [Int]?, referencePlayingBounds: [Int]?
    }

    @MainActor func testRecordSceneCorpus() async throws {
        let settings = try Self.settings()
        let choice = ProcessInfo.processInfo.environment["KINETIC_ENGINE_CORPUS_ENGINE"] ?? "reference"
        guard ["own","reference"].contains(choice) else { throw SceneRuntimeError.malformed("corpus engine selection") }
        let frames = settings.output.appendingPathComponent("frames", isDirectory: true)
        try FileManager.default.createDirectory(at: frames, withIntermediateDirectories: true)
        // `KINETIC_ENGINE_CORPUS_SIZE=1512x982` records at a desktop's size (in points) instead of the small default.
        let size = ProcessInfo.processInfo.environment["KINETIC_ENGINE_CORPUS_SIZE"].map { $0.split(separator: "x").compactMap { Double($0) } }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: size?.first ?? 640, height: size?.last ?? 360), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.orderFront(nil)
        defer { window.close() }
        // The recording window sits in a corner of the screen; the real mouse would lean every pointer-driven effect by chance.
        if choice == "own" { SceneExternalInputs.pinnedPointer = SIMD2(0.5,0.5) }
        defer { SceneExternalInputs.pinnedPointer = nil }

        var entries: [Entry] = []
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        for scene in settings.scenes {
            let id = Self.identifier(for: scene, assets: settings.assets)
            var entry = Entry(id: id, path: scene.path, tier: "none", prepareSeconds: 0)
            let runtime = KineticSceneRuntime(root: scene, engineAssets: settings.assets,collectPerformanceDiagnostics:choice == "own")
            runtime.engineForTesting = choice == "own" ? .own : .reference
            if choice == "own" { entry.tier = "own" }
            var playbackError: Error?
            runtime.onFailure = { playbackError = $0 }
            runtime.displayView.frame = window.contentView!.bounds
            window.contentView!.addSubview(runtime.displayView)
            let started = ProcessInfo.processInfo.systemUptime
            do {
                try await runtime.prepare()
                entry.prepareSeconds = ProcessInfo.processInfo.systemUptime - started
                entry.tier = runtime.usesOwnEngine ? "own" : runtime.usesFullEngine ? "full" : runtime.usesExtendedRenderGraph ? "extended" : "bounded"
                entry.canvas = KineticSceneRuntime.canvasSize(root: scene).map { [Double($0.width), Double($0.height)] }
                if let first = runtime.preparedFrame {
                    entry.firstFrame = "frames/\(id)-0.png"
                    try Self.writePNG(first, to: settings.output.appendingPathComponent(entry.firstFrame!))
                }
                if choice == "own" { entry.firstParticles = await runtime.performanceSnapshot()?.activeParticles }
                runtime.play()
                try await Task.sleep(nanoseconds: UInt64(settings.playSeconds * 1_000_000_000))
                if let playing = await runtime.capturePreviewFrame() {
                    entry.playingFrame = "frames/\(id)-play.png"
                    try Self.writePNG(playing, to: settings.output.appendingPathComponent(entry.playingFrame!))
                    if let first = runtime.preparedFrame {
                        entry.playingFrameDiffersFromFirst = (Self.difference(first, playing)?.mean ?? 0) > 0.5
                    }
                }
                if choice == "own" {
                    entry.playingParticles = await runtime.performanceSnapshot()?.activeParticles
                    let sample = await runtime.scenePerformanceSnapshot()
                    entry.textureBytes = sample?.textureBytes; entry.renderTargetBytes = sample?.renderTargetBytes
                }
                if let playbackError { throw playbackError }
                if entry.firstFrame == nil || entry.playingFrame == nil { throw SceneRuntimeError.graphics("corpus capture unavailable") }
            } catch {
                entry.prepareSeconds = ProcessInfo.processInfo.systemUptime - started
                entry.error = String(describing: error)
            }
            await runtime.disposeAwaitingResources()
            runtime.displayView.removeFromSuperview()
            if let baseline = settings.baseline { Self.compare(&entry, output: settings.output, baseline: baseline) }
            entries.append(entry)
            try encoder.encode(entries).write(to:settings.output.appendingPathComponent("corpus.json"),options:.atomic)
            print("corpus \(entries.count)/\(settings.scenes.count) \(id): \(entry.tier) \(entry.error ?? "ok")")
        }

        let failed = entries.filter { $0.error != nil }.count
        print("corpus: \(entries.count) scenes, \(failed) failed to prepare → \(settings.output.path)")
    }

    // MARK: - Settings

    private static func settings() throws -> Settings {
        let environment = ProcessInfo.processInfo.environment
        guard let out = environment["KINETIC_ENGINE_CORPUS_OUT"], !out.isEmpty else {
            throw XCTSkip("Set KINETIC_ENGINE_CORPUS_OUT to record the scene corpus.")
        }
        let assets = environment["KINETIC_ENGINE_ASSETS"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        var scenes: [URL] = []
        if let assets { scenes += previewScenes(in: assets) }
        if let list = environment["KINETIC_ENGINE_CORPUS_SCENES"], !list.isEmpty {
            let text = (try? String(contentsOfFile: list, encoding: .utf8)) ?? list
            scenes += text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") }.map { URL(fileURLWithPath: $0, isDirectory: true) }
        }
        if let filter = environment["KINETIC_ENGINE_CORPUS_FILTER"], !filter.isEmpty {
            scenes = scenes.filter { $0.path.contains(filter) }
        }
        guard !scenes.isEmpty else { throw XCTSkip("No scenes found for the corpus.") }
        let seconds = environment["KINETIC_ENGINE_CORPUS_PLAY_SECONDS"].flatMap(Double.init) ?? 2
        let baseline = environment["KINETIC_ENGINE_CORPUS_BASELINE"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
        return Settings(output: URL(fileURLWithPath: out, isDirectory: true), assets: assets, scenes: scenes,
                        playSeconds: max(0, seconds), baseline: baseline)
    }

    /// Every folder under the assets tree with a `project.json` next to a `scene.json` or `scene.pkg`, in path order.
    private static func previewScenes(in assets: URL) -> [URL] {
        guard let walker = FileManager.default.enumerator(at: assets, includingPropertiesForKeys: nil) else { return [] }
        var found: [URL] = []
        for case let url as URL in walker where url.lastPathComponent == "project.json" {
            let folder = url.deletingLastPathComponent()
            let manager = FileManager.default
            if manager.fileExists(atPath: folder.appendingPathComponent("scene.json").path)
                || manager.fileExists(atPath: folder.appendingPathComponent("scene.pkg").path) {
                found.append(folder)
            }
        }
        return found.sorted { $0.path < $1.path }
    }

    private static func identifier(for scene: URL, assets: URL?) -> String {
        var path = scene.standardizedFileURL.path
        if let assets, path.hasPrefix(assets.standardizedFileURL.path) {
            path = String(path.dropFirst(assets.standardizedFileURL.path.count))
        } else {
            path = scene.lastPathComponent
        }
        let parts = path.split(separator: "/").filter { $0 != "assets" }
        return parts.joined(separator: "_")
    }

    // MARK: - Images

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func readPNG(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// RGBA8 pixels of `image` drawn at `width` × `height` in sRGB.
    private static func pixels(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? data : nil
    }

    /// Mean absolute channel error (0–255) and the fraction of pixels whose largest channel error is above 24,
    /// both measured at the smaller image's size.
    static func difference(_ a: CGImage, _ b: CGImage) -> (mean: Double, changed: Double)? {
        let width = max(1, min(a.width, b.width, 960)), height = max(1, min(a.height, b.height, 540))
        guard let pa = pixels(a, width: width, height: height), let pb = pixels(b, width: width, height: height) else { return nil }
        var total = 0, changed = 0
        for pixel in 0..<(width * height) {
            var largest = 0
            for channel in 0..<3 {
                let delta = abs(Int(pa[pixel * 4 + channel]) - Int(pb[pixel * 4 + channel]))
                total += delta
                largest = max(largest, delta)
            }
            if largest > 24 { changed += 1 }
        }
        let count = Double(width * height)
        return (Double(total) / (count * 3), Double(changed) / count)
    }

    // Bounds are measured on a normalized 160×90 frame. A pixel belongs to the foreground
    // when it differs from the most frequent perimeter color by more than 24 in any RGB channel.
    private static func imageStats(_ image: CGImage) -> (Double,[Int]?)? {
        let w=160, h=90
        guard let data=pixels(image,width:w,height:h) else { return nil }
        var palette=[Int:Int]()
        for y in 0..<h { for x in 0..<w where y==0 || y==h-1 || x==0 || x==w-1 {
            let at=4*(y*w+x), key=Int(data[at])<<16 | Int(data[at+1])<<8 | Int(data[at+2])
            palette[key,default:0]+=1
        } }
        let base=palette.keys.sorted().max { palette[$0,default:0]<palette[$1,default:0] } ?? 0
        let rgb=[base>>16,(base>>8)&255,base&255]
        var total=0.0, left=w, top=h, right = -1, bottom = -1
        for y in 0..<h { for x in 0..<w {
            let at=4*(y*w+x)
            total += 0.2126*Double(data[at])+0.7152*Double(data[at+1])+0.0722*Double(data[at+2])
            if (0..<3).contains(where:{ abs(Int(data[at+$0])-rgb[$0])>24 }) {
                left=min(left,x);top=min(top,y);right=max(right,x);bottom=max(bottom,y)
            }
        } }
        return (total/Double(w*h),right>=0 ? [left,top,right,bottom] : nil)
    }

    private static func compare(_ entry: inout Entry, output: URL, baseline: URL) {
        if let file=entry.playingFrame, let image=readPNG(output.appendingPathComponent(file)), let stats=imageStats(image) {
            entry.playingLuma=stats.0; entry.playingBounds=stats.1
            if let ref=readPNG(baseline.appendingPathComponent("frames/\(entry.id)-play.png")),let prior=imageStats(ref),
               let diff=difference(ref,image) {
                entry.referencePlayingLuma=prior.0; entry.referencePlayingBounds=prior.1
                entry.playbackMeanError=(diff.mean*100).rounded()/100;entry.playbackChangedFraction=(diff.changed*10000).rounded()/10000
            }
        }
        let previous = baseline.appendingPathComponent("frames/\(entry.id)-0.png")
        guard FileManager.default.fileExists(atPath: previous.path) else {
            entry.baselineNote = entry.firstFrame == nil ? "no frame in either run" : "new: baseline has no frame"
            return
        }
        guard let path = entry.firstFrame else { entry.baselineNote = "regressed: baseline had a frame"; return }
        guard let old = readPNG(previous), let new = readPNG(output.appendingPathComponent(path)),
              let result = difference(old, new) else { entry.baselineNote = "unreadable"; return }
        entry.baselineMeanError = (result.mean * 100).rounded() / 100
        entry.baselineChangedFraction = (result.changed * 10_000).rounded() / 10_000
    }
}
