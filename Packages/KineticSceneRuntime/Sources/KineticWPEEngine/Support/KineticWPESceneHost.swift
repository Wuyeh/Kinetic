import AppKit
import CoreImage
import Foundation
import Metal

public enum KineticWPESceneHostError: Error, Equatable, Sendable {
    case metalUnavailable
    case notAScene
    case unsupported(String)
    case entryMissing(String)
    /// A referenced texture / material / shader / model was found nowhere (scene, built-ins, engine assets).
    case missingAsset(String)
    /// A Workshop item listed in `project.json` `dependencies` is not available locally.
    case missingDependency(String)
    case firstFrameFailed
    case timedOut
    case disposed
}

/// Playback health read from the engine's own error sinks (no render-actor hop).
public struct KineticWPESceneHealth: Equatable, Sendable {
    /// GPU command-buffer / uniform-buffer failures since load.
    public let gpuErrorCount: Int
    public let lastGPUError: String?
    /// Custom shaders that failed to compile; the engine skips such a pass (upstream behaviour).
    public let skippedShaderCount: Int
}

/// Kinetic: a left-button gesture forwarded from the desktop to a scene (`KineticWPESceneHost.forwardPointer`).
public enum KineticScenePointerPhase: Sendable {
    case down, dragged, up
    /// The cursor moved over the desktop (hover scripts), or left it for a window, the Dock or the menu bar.
    case moved, exited
}

/// Engine-assets root for the upstream resolver, which appends `assets/` itself. Kinetic hands over the
/// `assets` folder (or, when the user linked a folder that is itself the assets tree, that folder).
enum WPEEngineAssetsRoot {
    static func assetsFolder(forRoot root: URL) -> URL {
        let nested = root.appendingPathComponent("assets", isDirectory: true)
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: nested.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return nested
        }
        return root
    }
}

/// Kinetic host for the complete ported renderer: effects and render graph, perspective cameras,
/// particles, puppets, text, scene sounds and SceneScript through upstream JavaScriptCore
/// (user decision, 2026-10-05). One host = one scene in one view.
///
/// Frames run on a dedicated render thread (upstream's default `.renderThread` backing), paced by a
/// display link — `CADisplayLink` on macOS 14+, a run-loop timer on macOS 13 (`WPEFrameLink`) — so the
/// app's main thread stays free. The host never creates windows, never writes caches outside the
/// engine's own defaults, starts no audio capture and starts muted.
@MainActor
public final class KineticWPESceneHost {
    private static let liveHosts = NSHashTable<KineticWPESceneHost>.weakObjects()
    public let view: NSView
    public private(set) var isLoaded = false
    public private(set) var isDisposed = false

    private let surface: WPERenderSurface
    private let renderActor: WPEDisplayRenderActor
    private var pendingRenderer: WPERendererHandoff?
    private var adopted = false
    private let gpuErrors: WPEGPUErrorSink
    private let shaderErrors: WPEShaderErrorSink
    private var descriptor: SceneDescriptor
    private let propertySchema: WallpaperEngineProjectPropertySchema
    private let propertyAuthority = ScenePropertyMutationAuthority()
    private var disposalTask: Task<Void, Never>?
    /// Button state of clicks forwarded from the desktop (`forwardPointer`), as the interactive view would keep it.
    private var forwardedFrame = WPEPointerFrame.neutral

    /// - Parameters:
    ///   - sceneFolder: wallpaper folder with `project.json` and the scene entry (loose or in `scene.pkg`).
    ///   - engineAssets: the user's Wallpaper Engine `assets` folder, searched after the scene's own files.
    ///   - size: initial view size in points; the view follows its superview afterwards.
    ///   - dependencyFolder: local folder of a Workshop item the scene lists in `dependencies`
    ///     (its `project.json` / `scene.pkg` root); nil when it is not available.
    public init(sceneFolder: URL, engineAssets: URL?, size: CGSize,
                dependencyFolder: ((String) -> URL?)? = nil,
                propertyValues: [String: WallpaperEngineProjectPropertyValue] = [:],
                collectPerformanceDiagnostics: Bool = false) throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw KineticWPESceneHostError.metalUnavailable }
        let project = try WallpaperEngineProject.read(from: sceneFolder)
        guard project.type == .scene else { throw KineticWPESceneHostError.notAScene }
        let propertySchema = try WallpaperEngineProjectPropertySchema.read(from: sceneFolder)
        let packageURL = sceneFolder.appendingPathComponent("scene.pkg", isDirectory: false)
        let provider: any WPESceneAssetProvider
        let storage: SceneAssetStorage
        if FileManager.default.fileExists(atPath: packageURL.path) {
            provider = try WPEPackageSceneAssetProvider(packageURL: packageURL)
            storage = .packageSource(fileName: "scene.pkg")
        } else {
            provider = WPEDirectorySceneAssetProvider(rootURL: sceneFolder)
            storage = .sourceDirectory
        }
        if project.scenePreset() != nil {
            // A preset is property values over another wallpaper (Module 29: properties / presets).
            throw KineticWPESceneHostError.unsupported("Wallpaper Engine preset")
        }
        // Every declared dependency must be mounted; never render around a missing one.
        let mounts = try Self.dependencyMounts(declaredIn: sceneFolder, folder: dependencyFolder)
        guard provider.exists(atRelativePath: project.entryFile) else {
            throw KineticWPESceneHostError.entryMissing(project.entryFile)
        }
        let workshopID = project.workshopID.isEmpty ? sceneFolder.lastPathComponent : project.workshopID
        let descriptor = SceneDescriptor(
            workshopID: workshopID,
            cacheRelativePath: "kinetic/\(workshopID)",
            entryFile: project.entryFile,
            capabilityTier: .degraded,
            assetStorage: storage,
            dependencyWorkshopIDs: mounts.map(\.workshopID),
            propertyOverrides: propertyValues
        )
        let frame = CGRect(origin: .zero, size: CGSize(width: max(1, size.width), height: max(1, size.height)))
        let surface = WPERenderSurface(frame: frame, device: device, targetScreen: nil, allowsHDR: false)
        let renderActor = WPEDisplayRenderActor(label: "com.kinetic.scene.render.\(workshopID)", backing: .renderThread)
        // The view stays paused; the render thread's display link drives frames (upstream session wiring).
        let pacer = WPERenderThreadFramePacer(surface: surface, renderActor: renderActor)
        let renderer = try WPEMetalSceneRenderer(
            descriptor: descriptor,
            cacheRootURL: sceneFolder,
            assetProvider: provider,
            projectManifestRootURL: sceneFolder,
            dependencyMounts: mounts,
            engineAssetsRootURL: engineAssets,
            surfaceControl: pacer,
            mailbox: surface.mailbox,
            presentLayer: WPEPresentLayer(layer: surface.metalLayer),
            drawableSize: surface.backingDrawableSize,
            presentFitMode: .cover,
            device: device
        )
        surface.attach(client: WPERenderSurfaceClientShim(renderActor: renderActor, backing: .renderThread), monitorsPointer: true)
        surface.startDisplayLinkDriver(renderActor: renderActor)
        self.surface = surface
        self.renderActor = renderActor
        self.pendingRenderer = WPERendererHandoff(renderer: renderer)
        self.gpuErrors = renderer.executor.gpuErrorSink
        self.shaderErrors = renderer.executor.shaderErrorSink
        self.descriptor = descriptor
        self.propertySchema = propertySchema
        self.view = surface.mtkView
        if collectPerformanceDiagnostics { renderer.executor.performanceRecorder = WPEPerformanceRecorder() }
        Self.liveHosts.add(self)
    }

    /// Pull-only; no sampling timer and no diagnostics HUD in normal playback.
    public func performanceSnapshot() async -> KineticScenePerformanceSnapshot? {
        guard adopted, !isDisposed else { return nil }
        let count = Self.liveHosts.allObjects.filter { !$0.isDisposed }.count
        return await renderActor.performanceSnapshot(rendererCount: count)
    }

    /// Workshop IDs listed in a scene folder's `project.json` `dependencies` (strings or numbers, in order).
    public nonisolated static func declaredDependencies(inSceneFolder folder: URL) -> [String] {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("project.json")),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = manifest["dependencies"] as? [Any] else { return [] }
        return list.map { entry in
            if let text = entry as? String { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let number = entry as? NSNumber { return number.stringValue }
            return String(describing: entry)
        }
    }

    /// A dependency folder is usable when it holds `scene.pkg` (mounted in place) or a loose `project.json` tree.
    nonisolated static func dependencyMounts(declaredIn sceneFolder: URL, folder: ((String) -> URL?)?) throws -> [WPEAssetMount] {
        var mounts: [WPEAssetMount] = []
        for id in declaredDependencies(inSceneFolder: sceneFolder) where !mounts.contains(where: { $0.workshopID == id }) {
            guard WPEPathSafety.isSafeProjectID(id), let root = folder?(id) else {
                throw KineticWPESceneHostError.missingDependency(id)
            }
            let package = root.appendingPathComponent("scene.pkg", isDirectory: false)
            if FileManager.default.fileExists(atPath: package.path) {
                mounts.append(WPEAssetMount(workshopID: id, packageURL: package))
            } else if FileManager.default.fileExists(atPath: root.appendingPathComponent("project.json").path) {
                mounts.append(WPEAssetMount(workshopID: id, rootURL: root))
            } else {
                throw KineticWPESceneHostError.missingDependency(id)
            }
        }
        return mounts
    }

    /// Loads the scene, renders and presents the first frame, then leaves it suspended (scene clock at 0)
    /// until `play()`. Returns the first frame as an image for the caller's fallback layer.
    /// - Parameter letterboxes: Kinetic's display fit, asked once the authored canvas size is known: true shows the
    ///   whole canvas (contain), false crops it to fill the view (cover, Wallpaper Engine's default).
    /// - Parameter crop: Kinetic's 自定义 display region; when set it replaces cover / contain from the first frame.
    public func prepare(timeout: TimeInterval, muted: Bool = true,
                        letterboxes: ((CGSize) -> Bool)? = nil, crop: KineticSceneCrop? = nil) async throws -> CGImage? {
        guard !isDisposed, let handoff = pendingRenderer else { throw KineticWPESceneHostError.disposed }
        pendingRenderer = nil
        await renderActor.adopt(handoff.renderer)
        adopted = true
        await renderActor.setAudioMuted(muted)
        await renderActor.applyPerformanceProfile(.suspended)
        try Task.checkCancellation()
        do { try await renderActor.load() }
        catch WPERenderPipelineError.shaderMissing(_, _, let path) { throw KineticWPESceneHostError.missingAsset(path) }
        catch WPERenderPipelineError.includeMissing(let path, _) { throw KineticWPESceneHostError.missingAsset(path) }
        try Task.checkCancellation()
        guard !isDisposed else { throw KineticWPESceneHostError.disposed }
        let canvas = await renderActor.sceneCanvasSize()
        canvasSize = canvas
        if let letterboxes, canvas.width > 1, canvas.height > 1, letterboxes(canvas) {
            isLetterboxed = true
            await renderActor.setPresentFitMode(.contain)
        }
        if let crop {
            self.crop = crop
            await renderActor.setPresentFitMode(.custom(crop))
        }
        // Required resources (scene entry, models, materials, shaders, a pass's primary texture) fail the load in
        // the engine itself (`SceneRenderingError.resourceFailed(.fileMissing)`). A missing *auxiliary* texture
        // slot stays unbound, as in Wallpaper Engine; nothing is replaced with substitute content.
        let deadline = ProcessInfo.processInfo.systemUptime + max(0.5, timeout)
        var attempts = 0
        while true {
            // Offscreen until the session shows the view: present explicitly instead of waiting for the view's own loop.
            if attempts % 8 == 0 { await renderActor.renderFrame() }
            attempts += 1
            guard !isDisposed, let snapshot = await renderActor.rendererStateSnapshot() else {
                throw KineticWPESceneHostError.disposed
            }
            if snapshot.isLoaded, snapshot.completedPresentGeneration == snapshot.currentLoadGeneration { break }
            if snapshot.failedPresentGeneration == snapshot.currentLoadGeneration { throw KineticWPESceneHostError.firstFrameFailed }
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw KineticWPESceneHostError.timedOut }
            try await Task.sleep(nanoseconds: 15_000_000)
        }
        isLoaded = true
        return await captureFrame()
    }

    public func play() {
        guard isLoaded, !isDisposed else { return }
        // Pace frames with the display the view is actually on (the link starts on the main screen).
        if let screen = view.window?.screen { surface.setSpanClockScreen(screen) }
        Task { [renderActor] in await renderActor.applyPerformanceProfile(.quality) }
    }

    /// Freezes the scene clock, particles, cameras and scripts; the view keeps its last frame.
    public func pause() {
        guard adopted, !isDisposed else { return }
        Task { [renderActor] in await renderActor.applyPerformanceProfile(.suspended) }
    }

    public func setMuted(_ muted: Bool) {
        guard adopted, !isDisposed else { return }
        Task { [renderActor] in await renderActor.setAudioMuted(muted) }
    }

    /// Host bridge to the engine's existing transactional patch capability.
    /// False means that authored binding needs a reload; nothing was changed.
    public func updatePropertyValues(_ overrides: [String: WallpaperEngineProjectPropertyValue]) async -> Bool {
        guard isLoaded, !isDisposed else { return false }
        let token = propertyAuthority.advance()
        let patch = WPEScenePropertyPatch(bindingsByProperty: await renderActor.scenePropertyBindings(),
            oldValues: propertySchema.effectiveValues(overrides: descriptor.propertyOverrides),
            newValues: propertySchema.effectiveValues(overrides: overrides))
        guard !isDisposed, propertyAuthority.isCurrent(token),
              let prepared = await renderActor.prepareScenePropertyPatch(patch, authority: propertyAuthority, expectedIntent: token),
              !isDisposed, propertyAuthority.isCurrent(token) else { return false }
        let updated = descriptor.withPropertyOverrides(overrides)
        guard await renderActor.commitScenePropertyPatch(prepared, updatedDescriptor: updated) else { return false }
        descriptor = updated
        return true
    }

    public func setFrameRateCeiling(_ framesPerSecond: Int) async {
        guard adopted, !isDisposed else { return }
        await renderActor.setFrameRateCeiling(framesPerSecond)
    }

    /// Kinetic Module 51: the renderer's existing adaptive throttle (half the rate, not below its floor).
    public func setAdaptiveFrameRateThrottle(_ active: Bool) async {
        guard adopted, !isDisposed else { return }
        await renderActor.setAdaptiveFrameRateThrottle(active)
    }

    /// The rate the scene draws at now (the ceiling, halved while throttled); nil before it is ready.
    public func effectiveFramesPerSecond() async -> Int? {
        guard adopted, !isDisposed else { return nil }
        return await renderActor.effectiveFramesPerSecond
    }

    /// Renders and presents one frame now (used by tests and by callers whose view is not on screen yet).
    public func renderFrameNow() async {
        guard adopted, !isDisposed else { return }
        await renderActor.renderFrame()
    }

    /// A steadily growing GPU error count means frames are failing (the caller decides when to give up).
    /// Kinetic: the scene's authored canvas (orthographic projection) size, known once loaded.
    public private(set) var canvasSize: CGSize?
    private var isLetterboxed = false
    private var crop: KineticSceneCrop?
    private var presentFitChange: Task<Void, Never>?

    /// Kinetic: show the whole canvas with bars (contain) or crop it to fill the view (cover).
    public func setLetterboxed(_ letterboxed: Bool) {
        guard adopted, !isDisposed, letterboxed != isLetterboxed else { return }
        isLetterboxed = letterboxed
        pushPresentFit()
    }

    /// Kinetic: show a user-chosen region of the canvas (显示方式 › 自定义); nil returns to cover / contain.
    public func setCrop(_ crop: KineticSceneCrop?) {
        guard adopted, !isDisposed, crop != self.crop else { return }
        self.crop = crop
        pushPresentFit()
    }

    /// Changes reach the render actor in the order they were made (a drag sends many in a row).
    private func pushPresentFit() {
        let mode: WPEPresentFitMode = crop.map { .custom($0) } ?? (isLetterboxed ? .contain : .cover)
        let previous = presentFitChange
        presentFitChange = Task { [renderActor] in
            await previous?.value
            await renderActor.setPresentFitMode(mode)
        }
    }

    public var health: KineticWPESceneHealth {
        let gpu = gpuErrors.summary
        return KineticWPESceneHealth(gpuErrorCount: gpu.count, lastGPUError: gpu.last,
                                     skippedShaderCount: shaderErrors.summary.count)
    }

    /// Kinetic: the wallpaper window stays click-through; clicks on the desktop are forwarded with `forwardPointer`.
    /// While enabled the engine's click input is armed (cursorDown / cursorUp / cursorClick scripts, click uniforms)
    /// without the continuous frames upstream's Interaction mode demands.
    public func setForwardedClicksEnabled(_ enabled: Bool) {
        guard !isDisposed else { return }
        if !enabled { forwardedFrame = .neutral }
        renderActor.submitConfig(.forwardedClicksEnabled(enabled))
    }

    /// Kinetic: a left-button press, drag or release at `screenLocation` (AppKit screen points), mapped onto the view
    /// the way the interactive view maps its own events. Ignored until `setForwardedClicksEnabled(true)` reached the engine.
    public func forwardPointer(_ phase: KineticScenePointerPhase, screenLocation: CGPoint) {
        forwardPointer(phase, screenLocation: screenLocation,
                       viewFrameInScreen: WPEPointerPublisher.geometry(of: view).viewFrameInScreen)
    }

    /// Test hook: `forwardPointer` with the view at `viewFrameInScreen` (the test view is in no window).
    @_spi(KineticTesting) public func forwardPointerForTesting(_ phase: KineticScenePointerPhase, at location: CGPoint,
                                                               viewFrameInScreen: CGRect) {
        surface.mailbox.publishGeometry(.init(viewFrameInScreen: viewFrameInScreen))
        forwardPointer(phase, screenLocation: location, viewFrameInScreen: viewFrameInScreen)
    }

    private func forwardPointer(_ phase: KineticScenePointerPhase, screenLocation: CGPoint, viewFrameInScreen rect: CGRect) {
        guard adopted, !isDisposed, rect.width > 0, rect.height > 0 else { return }
        // Top-left-origin UV, clamped, as `WPEInteractiveMTKView` reports its events.
        let position = SIMD2<Double>(min(max(Double((screenLocation.x - rect.minX) / rect.width), 0), 1),
                                     min(max(1 - Double((screenLocation.y - rect.minY) / rect.height), 0), 1))
        let inside = rect.contains(screenLocation)
        switch phase {
        case .exited:
            surface.mailbox.setForwardedHover(nil)
            renderActor.submitConfig(.forwardedPointerEvent(hover: true))
            return
        case .moved:
            forwardedFrame.position = position
            surface.mailbox.setForwardedHover(inside ? position : nil)
            surface.mailbox.publishMouseLocation(screenLocation, timestampNanos: DispatchTime.now().uptimeNanoseconds)
            surface.mailbox.publishPointerFrame(forwardedFrame, isInsideView: inside)
            renderActor.submitConfig(.forwardedPointerEvent(hover: true))
            return
        default:
            surface.mailbox.setForwardedHover(inside ? position : nil)
        }
        switch phase {
        case .down:
            forwardedFrame.position = position
            forwardedFrame.clickPosition = position
            forwardedFrame.isDown = true
        case .dragged:
            forwardedFrame.position = position
        case .up:
            forwardedFrame.position = position
            forwardedFrame.isDown = false
        case .moved, .exited:
            return
        }
        // The cursor sample decides whether click input is live; refresh it even when the pointer monitors are off.
        surface.mailbox.publishMouseLocation(screenLocation, timestampNanos: DispatchTime.now().uptimeNanoseconds)
        surface.mailbox.publishPointerFrame(forwardedFrame, isInsideView: inside)
        renderActor.submitConfig(.forwardedPointerEvent(hover: false))
    }

    /// Kinetic: where a click reaches a layer's click handlers, in AppKit screen points, as of the last frame drawn.
    public func interactiveScreenRegions() -> [CGRect] {
        interactiveRegions(viewFrameInScreen: WPEPointerPublisher.geometry(of: view).viewFrameInScreen)
    }

    /// Test hook: `interactiveScreenRegions` with the view at `viewFrameInScreen`.
    @_spi(KineticTesting) public func interactiveRegions(viewFrameInScreen rect: CGRect) -> [CGRect] {
        guard !isDisposed, rect.width > 0, rect.height > 0 else { return [] }
        return surface.mailbox.interactiveRegions().map {
            CGRect(x: rect.minX + $0.minX * rect.width, y: rect.minY + (1 - $0.maxY) * rect.height,
                   width: $0.width * rect.width, height: $0.height * rect.height)
        }
    }

    /// Test hook: places the cursor at `location` (screen points) with the view at `viewFrameInScreen`, as the
    /// pointer publisher would from the global mouse monitor.
    @_spi(KineticTesting) public func simulatePointerForTesting(at location: CGPoint, viewFrameInScreen: CGRect) {
        surface.mailbox.publishGeometry(.init(viewFrameInScreen: viewFrameInScreen))
        surface.mailbox.publishMouseLocation(location, timestampNanos: DispatchTime.now().uptimeNanoseconds)
    }

    /// Test hook: records one synthetic GPU command-buffer failure.
    @_spi(KineticTesting) public func recordGPUFailureForTesting(_ message: String) {
        gpuErrors.record(message)
    }

    /// The last presented frame (SDR, top-left origin).
    public func captureFrame() async -> CGImage? {
        guard adopted, !isDisposed, let capture = await renderActor.captureDisplayedFrame() else { return nil }
        return Self.image(from: capture.texture, colorSpace: capture.colorSpace)
    }

    public func dispose() async {
        if let disposalTask { await disposalTask.value; return }
        guard !isDisposed else { return }
        propertyAuthority.advance()
        isDisposed = true
        isLoaded = false
        surface.detach()
        view.removeFromSuperview()
        if let pending = pendingRenderer {
            pendingRenderer = nil
            pending.renderer.cleanup()
        }
        let adopted = adopted
        let disposal = Task { [renderActor] in
            if adopted { await renderActor.teardownRenderer() }
            _ = await renderActor.shutdown()
        }
        disposalTask = disposal
        await disposal.value
    }

    nonisolated static func image(from texture: MTLTexture, colorSpace: CGColorSpace?) -> CGImage? {
        let space = colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        // Sampling an `_srgb` texture already decodes to linear light; tag the samples as linear so Core Image
        // does not decode them a second time (that made the fallback frame darker than the screen).
        let source: CGColorSpace
        switch texture.pixelFormat {
        case .rgba8Unorm_srgb, .bgra8Unorm_srgb: source = CGColorSpaceCreateLinearized(space) ?? space
        default: source = space
        }
        guard let image = CIImage(mtlTexture: texture, options: [.colorSpace: source]) else { return nil }
        let context = CIContext(mtlDevice: texture.device, options: [.outputColorSpace: space])
        // Metal textures are top-left origin; Core Image is bottom-left.
        return context.createCGImage(image.oriented(.downMirrored), from: image.extent, format: .RGBA8, colorSpace: space)
    }
}
