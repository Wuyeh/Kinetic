import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers
import WebKit

/// The system calls, replaceable in tests so they never touch the real desktop picture.
@MainActor
protocol SystemDesktopPictures: AnyObject {
    func current(on display: DisplayID) -> SystemDesktopPicture?
    func set(_ picture: SystemDesktopPicture, on display: DisplayID) throws
}

@MainActor
final class WorkspaceDesktopPictures: SystemDesktopPictures {
    private func screen(for display: DisplayID) -> NSScreen? {
        guard let descriptor = DisplayRegistry.systemDisplays().first(where: { $0.id == display }) else { return nil }
        return NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == descriptor.desktop.id
        }
    }
    func current(on display: DisplayID) -> SystemDesktopPicture? {
        guard let screen = screen(for: display), let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return nil }
        return SystemDesktopPicture(url: url, options: NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:])
    }
    func set(_ picture: SystemDesktopPicture, on display: DisplayID) throws {
        guard let screen = screen(for: display) else { throw CocoaError(.fileNoSuchFile) }
        try NSWorkspace.shared.setDesktopImageURL(picture.url, for: screen, options: picture.options)
    }
}

enum SystemWallpaperFraming {
    /// 自定义 display region in image pixels (top-left origin): zoom 1 is the cover rect, centred on the frame's centre.
    static func customCrop(imageSize: CGSize, displayAspect: CGFloat, frame: CustomDisplayFrame) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, displayAspect.isFinite, displayAspect > 0 else {
            return CGRect(origin: .zero, size: imageSize)
        }
        var base = imageSize.width / imageSize.height > displayAspect
            ? CGSize(width: imageSize.height * displayAspect, height: imageSize.height)
            : CGSize(width: imageSize.width, height: imageSize.width / displayAspect)
        let zoom = CGFloat(min(max(frame.zoom, 1), CustomDisplayFrame.maximumZoom))
        base = CGSize(width: base.width / zoom, height: base.height / zoom)
        let x = min(max(CGFloat(frame.centerX) * imageSize.width - base.width / 2, 0), imageSize.width - base.width)
        let y = min(max(CGFloat(frame.centerY) * imageSize.height - base.height / 2, 0), imageSize.height - base.height)
        return CGRect(x: x, y: y, width: base.width, height: base.height).integral
            .intersection(CGRect(origin: .zero, size: imageSize))
    }

    /// How macOS should place a still taken from the video file, matching the display's 显示方式.
    static func options(for fit: VideoPlaybackOptions.DisplayFit) -> (scaling: NSImageScaling, clips: Bool) {
        switch fit {
        case .fill, .custom: return (.scaleProportionallyUpOrDown, true)
        case .fit: return (.scaleProportionallyUpOrDown, false)
        case .stretch: return (.scaleAxesIndependently, false)
        }
    }
}

/// Module 53：动态壁纸播放（含暂停）时把每台显示器的 macOS 系统壁纸换成 Kinetic 当前壁纸的静止画面
/// （设置 › 播放「同步为系统壁纸」，默认关）。
///
/// 第一次替换某台显示器前记住它原来的系统壁纸；这块屏幕停止 / 没有壁纸 / 出错、关闭开关或退出 Kinetic 时换回去
/// （当时没连接的显示器在重新连接时换回），并删掉 Kinetic 的静止画面。原来的文件已不存在时换成 macOS 默认壁纸。
/// 画面取自正在显示的渲染：场景与网页是桌面上的这一帧，视频是文件里当前时间的画面并按显示方式摆放。
/// 只在这块屏幕换了壁纸或应用了参数之后更新一次。
///
/// 「从系统墙纸设置切换」（2026-12-09）：用户在系统设置里选了 Kinetic 的封面时，这块屏幕记作「封面」：
/// 系统壁纸保持那张封面（不换成静止画面），开关关着也一样；停止、换了别的壁纸或退出时同样换回原来的壁纸，
/// 但封面文件留在封面文件夹里。
@MainActor
final class SystemWallpaperProvider: ObservableObject {
    struct Provided: Codable, Equatable, Sendable {
        var wallpaperID: Wallpaper.ID
        var file: String
        /// `file` 是封面文件夹里用户选中的封面，不是 Kinetic 的静止画面：换回时不删除。
        var isCover: Bool?
    }
    private struct Document: Codable {
        var version = 1
        var originals: [String: SystemDesktopPicture] = [:]
        var provided: [String: Provided] = [:]
    }
    struct Still {
        var image: CGImage
        var scaling: NSImageScaling = .scaleProportionallyUpOrDown
        var clips = true
    }
    typealias Capture = @MainActor (Wallpaper, DisplayID) async -> Still?

    nonisolated static let settleDelay: TimeInterval = 1.5
    /// Stands in for an original whose file is gone (NSWorkspace refuses missing files with NSCocoaErrorDomain 4).
    nonisolated static let macOSDefaultPicture = SystemDesktopPicture(
        url: URL(fileURLWithPath: "/System/Library/CoreServices/DefaultDesktop.heic"),
        scaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue, allowClipping: true)

    @Published private(set) var lastError: String?
    let folder: URL
    /// 「从系统墙纸设置切换」的封面文件夹。
    let coversFolder: URL
    /// Kinetic 每次换系统壁纸后调用：那次变化不是用户在系统设置里的选择。
    var didSetPicture: ((DisplayID, URL) -> Void)?
    private let fileURL: URL
    private let runtime: WallpaperRuntimeManager
    private let library: WallpaperLibrary
    private let pictures: SystemDesktopPictures
    private let capture: Capture
    private let fallback: SystemDesktopPicture
    private let settleDelay: TimeInterval
    private var document = Document()
    private var enabled: Bool
    private var forced = Set<DisplayID>()
    private var inFlight = Set<DisplayID>()
    private var pending: Task<Void, Never>?
    private var subscriptions = Set<AnyCancellable>()

    init(storage: LibraryStorageLocation, settings: SettingsStore, runtime: WallpaperRuntimeManager, library: WallpaperLibrary,
         editor: DisplayWallpaperEditor?, pictures: SystemDesktopPictures, capture: @escaping Capture,
         fallback: SystemDesktopPicture = SystemWallpaperProvider.macOSDefaultPicture,
         settleDelay: TimeInterval = SystemWallpaperProvider.settleDelay,
         coversFolder: URL = SystemPictureShare.coversFolder) {
        self.runtime = runtime; self.library = library; self.pictures = pictures; self.capture = capture
        self.fallback = fallback; self.settleDelay = settleDelay; self.coversFolder = coversFolder
        folder = storage.rootURL.appendingPathComponent("SystemWallpapers", isDirectory: true)
        fileURL = storage.rootURL.appendingPathComponent("system-wallpaper.json")
        enabled = settings.state.systemWallpaperSyncEnabled
        load()
        removeStrayStills()
        settings.$state.map(\.systemWallpaperSyncEnabled).removeDuplicates().dropFirst()
            .sink { [weak self] in self?.setEnabled($0) }.store(in: &subscriptions)
        runtime.$summary.sink { [weak self] _ in self?.scheduleUpdate() }.store(in: &subscriptions)
        // Parameters applied on the display page (显示方式, scene values …) change the picture without a new wallpaper.
        editor?.$applying.scan((Set<DisplayID>(), Set<DisplayID>())) { ($0.1, $1) }.sink { [weak self] previous, current in
            let finished = previous.subtracting(current)
            guard let self, !finished.isEmpty else { return }
            self.forced.formUnion(finished); self.scheduleUpdate()
        }.store(in: &subscriptions)
    }

    var isEnabled: Bool { enabled }
    func providedWallpaper(on display: DisplayID) -> Wallpaper.ID? { document.provided[display.rawValue]?.wallpaperID }
    func savedOriginal(on display: DisplayID) -> SystemDesktopPicture? { document.originals[display.rawValue] }
    /// 这块屏幕的系统壁纸是用户在系统设置里选的封面（还没换回）。
    func showsCover(on display: DisplayID) -> Bool { document.provided[display.rawValue]?.isCover == true }

    /// 用户在系统设置里选了 `cover`（`wallpaper` 的封面）：记下停止或退出时要换回的原壁纸，系统壁纸保持这张封面。
    /// 这块屏幕之前的静止画面不再显示，删掉。
    func adoptCover(_ cover: URL, wallpaper: Wallpaper.ID, on display: DisplayID, original: SystemDesktopPicture?) {
        let key = display.rawValue
        if document.originals[key] == nil, let original, !isKineticPicture(original.url) { document.originals[key] = original }
        let previous = document.provided[key]
        document.provided[key] = Provided(wallpaperID: wallpaper, file: cover.lastPathComponent, isCover: true)
        if let previous, previous.isCover != true, previous.file != cover.lastPathComponent {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(previous.file))
        }
        try? persist()
    }

    /// 「从系统墙纸设置切换」关掉了：选了封面的屏幕换回原来的壁纸（同步开着时随后换成静止画面）。
    func releaseCovers() {
        let displays = runtime.displayIDs.filter { showsCover(on: $0) }
        guard !displays.isEmpty else { return }
        report(displays.map { restore($0) })
        if enabled { forced.formUnion(displays); scheduleUpdate() }
    }

    func setEnabled(_ value: Bool) {
        guard enabled != value else { return }
        enabled = value
        if value { forced.formUnion(runtime.displayIDs); scheduleUpdate() } else { pending?.cancel(); restoreConnected() }
    }

    /// Waits for the crossfade and first frames, then updates whatever changed (tests call `updateNow`).
    private func scheduleUpdate() {
        guard enabled || !document.originals.isEmpty || !document.provided.isEmpty else { return }
        pending?.cancel()
        let delay = settleDelay
        pending = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled else { return }
            await self?.updateNow()
        }
    }

    /// Showing (playing or paused) displays get their still; stopped, empty or failed ones get their original back.
    /// A cover picked in System Settings stays while its wallpaper is showing on that display, even with sync off.
    func updateNow() async {
        guard enabled else { restoreConnected(); return }
        var restores: [RestoreResult] = []
        for display in runtime.displayIDs {
            guard !inFlight.contains(display), let state = runtime.state(of: display) else { continue }
            switch state.playbackState {
            case .playing, .manualPaused, .smartPaused:
                guard let wallpaper = runtime.activeWallpaper(on: display) else { continue }
                let force = forced.remove(display) != nil
                guard force || providedWallpaper(on: display) != wallpaper.id || !showsKineticStill(display) else { continue }
                inFlight.insert(display)
                await provide(wallpaper, on: display)
                inFlight.remove(display)
            case .preparing:
                continue
            case .noWallpaper, .stopped, .failed:
                restores.append(restore(display))
            }
        }
        report(restores)
    }

    /// False when the system picture is no longer one of Kinetic's stills (picked in System Settings, or left so by
    /// an earlier run); unknown counts as shown so nothing churns. The cover picked for this display counts as shown.
    private func showsKineticStill(_ display: DisplayID) -> Bool {
        guard let current = pictures.current(on: display) else { return true }
        return isOurs(current.url, on: display)
    }

    private func isShowing(_ display: DisplayID) -> Bool {
        guard let state = runtime.state(of: display)?.playbackState else { return false }
        return [.playing, .manualPaused, .smartPaused].contains(state)
    }

    private func provide(_ wallpaper: Wallpaper, on display: DisplayID) async {
        guard let still = await capture(wallpaper, display), enabled, isShowing(display),
              runtime.activeWallpaper(on: display)?.id == wallpaper.id else { return }
        do {
            // The picture shown before this still is the one to give back later, also when the person picked it in
            // System Settings after an earlier still. A Kinetic cover is never the one to give back.
            if let original = pictures.current(on: display), !isKineticPicture(original.url) {
                document.originals[display.rawValue] = original
                try persist()
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let name = Self.fileStem(display) + "-" + UUID().uuidString + ".png"
            let url = folder.appendingPathComponent(name)
            try Self.writePNG(still.image, to: url)
            try setPicture(SystemDesktopPicture(url: url, scaling: still.scaling.rawValue, allowClipping: still.clips,
                                                fillColor: try? NSKeyedArchiver.archivedData(withRootObject: NSColor.black,
                                                                                           requiringSecureCoding: true)),
                           on: display)
            let previous = document.provided[display.rawValue]
            document.provided[display.rawValue] = Provided(wallpaperID: wallpaper.id, file: name)
            try persist()
            if let previous, previous.isCover != true, previous.file != name {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(previous.file))
            }
            lastError = nil
        } catch {
            lastError = String(localized: "无法同步系统壁纸：") + error.localizedDescription
        }
    }

    private static var restoreFailurePrefix: String { String(localized: "无法换回原来的系统壁纸：") }
    private static var missingOriginalNotice: String { String(localized: "原来的系统壁纸文件已不存在，已换成 macOS 默认壁纸。") }

    private enum RestoreResult { case nothing, restored, fellBack, failed(Error) }

    /// Kinetic is quitting: puts every connected display's picture back now (NSWorkspace sets synchronously).
    func restoreForQuit() {
        pending?.cancel()
        enabled = false // a capture still in flight must not set a new still afterwards
        restoreConnected(keepingCovers: false)
    }

    /// Puts back the pictures Kinetic replaced on the displays connected now; others wait until they reconnect.
    /// A picked cover stays while its wallpaper is still showing there (unless Kinetic is quitting).
    private func restoreConnected(keepingCovers: Bool = true) {
        report(runtime.displayIDs.filter { !(keepingCovers && showsItsCover($0)) }.map { restore($0) })
    }

    private func showsItsCover(_ display: DisplayID) -> Bool {
        guard let provided = document.provided[display.rawValue], provided.isCover == true, isShowing(display) else { return false }
        return runtime.activeWallpaper(on: display)?.id == provided.wallpaperID
    }

    /// Hands one display back: its original, or the macOS default picture when the original's file is gone, or nothing
    /// when the user picked another wallpaper in System Settings meanwhile. Then Kinetic's still and records go away.
    private func restore(_ display: DisplayID) -> RestoreResult {
        let key = display.rawValue
        guard document.originals[key] != nil || document.provided[key] != nil else { return .nothing }
        let fellBack: Bool
        do { fellBack = try putBack(document.originals[key], on: display) } catch { return .failed(error) }
        document.originals[key] = nil
        if let provided = document.provided.removeValue(forKey: key), provided.isCover != true {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(provided.file))
        }
        try? persist()
        return fellBack ? .fellBack : .restored
    }

    /// Returns whether the fallback picture stood in for the original.
    private func putBack(_ original: SystemDesktopPicture?, on display: DisplayID) throws -> Bool {
        if let current = pictures.current(on: display), !isOurs(current.url, on: display) { return false }
        if let original, (try? setPicture(original, on: display)) != nil { return false }
        try setPicture(fallback, on: display)
        return true
    }

    private func setPicture(_ picture: SystemDesktopPicture, on display: DisplayID) throws {
        try pictures.set(picture, on: display)
        didSetPicture?(display, picture.url)
    }

    /// One round of restores: a failure wins over the fallback notice; clean restores clear an earlier message.
    private func report(_ results: [RestoreResult]) {
        var failure: Error?, fellBack = false, restored = false
        for result in results {
            switch result {
            case .nothing: break
            case .restored: restored = true
            case .fellBack: fellBack = true
            case .failed(let error): failure = failure ?? error
            }
        }
        if let failure { lastError = Self.restoreFailurePrefix + failure.localizedDescription }
        else if fellBack { lastError = Self.missingOriginalNotice }
        else if restored { lastError = nil }
    }

    /// Stills left behind by a crash or a failed restore: only the files some display still shows are kept.
    private func removeStrayStills() {
        let kept = Set(document.provided.values.map(\.file))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.lowercased().hasSuffix(".png") && !kept.contains(name) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    private func isOurs(_ url: URL) -> Bool {
        url.standardizedFileURL.deletingLastPathComponent().path == folder.standardizedFileURL.path
    }

    /// Kinetic's still, or the cover recorded for this display. Another cover is the user's newer pick: leave it.
    private func isOurs(_ url: URL, on display: DisplayID) -> Bool {
        if isOurs(url) { return true }
        guard let provided = document.provided[display.rawValue], provided.isCover == true else { return false }
        return SystemPictureShare.isFile(url, directlyIn: coversFolder) && url.lastPathComponent == provided.file
    }

    /// A still or any cover: never saved as the picture to restore.
    func isKineticPicture(_ url: URL) -> Bool {
        isOurs(url) || SystemPictureShare.isFile(url, directlyIn: coversFolder)
    }

    /// Kinetic's own still (「同步为系统壁纸」).
    func isStill(_ url: URL) -> Bool { isOurs(url) }

    private static func fileStem(_ display: DisplayID) -> String {
        String(display.rawValue.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }.prefix(48))
    }

    static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }

    private func persist() throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(document).write(to: fileURL, options: .atomic)
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL), let value = try? JSONDecoder().decode(Document.self, from: data),
              value.version == 1 else { return }
        document = value
    }

    func shutdown() { pending?.cancel(); subscriptions.removeAll() }
}

extension SystemWallpaperProvider {
    /// The frame on screen now: the scene's last rendered frame, a snapshot of the web page, or the video file
    /// at the current time placed by the display's 显示方式. Falls back to the wallpaper's poster.
    static func liveCapture(runtime: WallpaperRuntimeManager, editor: DisplayWallpaperEditor?) -> Capture {
        { [weak runtime, weak editor] wallpaper, display in
            guard let runtime else { return nil }
            var scene: SceneRenderer?, web: WKWebView?, videoTime: CMTime?
            _ = runtime.configureActive(wallpaper, on: display) { renderer, _ in
                if let value = renderer as? SceneRenderer { scene = value }
                else if let value = renderer as? WebRenderer { web = value.contentView.webView }
                else if let value = renderer as? VideoRenderer { videoTime = value.currentTime }
                return false
            }
            if let scene, let image = await scene.scene.capturePreviewFrame() { return Still(image: image) }
            if let web {
                let configuration = WKSnapshotConfiguration()
                configuration.afterScreenUpdates = false
                if let image = try? await web.takeSnapshot(configuration: configuration),
                   let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) { return Still(image: cgImage) }
            }
            if let videoTime {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: wallpaper.resourceURL))
                generator.appliesPreferredTrackTransform = true
                generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 2)
                generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 2)
                if let image = try? await generator.image(at: videoTime).image {
                    let options = editor?.configuration(for: wallpaper, on: display).video ?? VideoPlaybackOptions()
                    if options.displayFit == .custom, let frame = options.customFrame,
                       let size = runtime.summary.displays.first(where: { $0.id == display })?.frame?.size, size.height > 0 {
                        let rect = SystemWallpaperFraming.customCrop(imageSize: CGSize(width: image.width, height: image.height),
                                                                    displayAspect: size.width / size.height, frame: frame)
                        if let cropped = image.cropping(to: rect) { return Still(image: cropped) }
                    }
                    let placement = SystemWallpaperFraming.options(for: options.displayFit)
                    return Still(image: image, scaling: placement.scaling, clips: placement.clips)
                }
            }
            if let url = wallpaper.thumbnailURL, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               let image = CGImageSourceCreateImageAtIndex(source, 0, nil) { return Still(image: image) }
            return nil
        }
    }
}
