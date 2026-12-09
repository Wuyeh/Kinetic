import AppKit
import Combine
import ImageIO
import UniformTypeIdentifiers

/// 「从系统墙纸设置切换」（Wu，2026-12-09）：资料库里每张能播放的壁纸在「图片 › Kinetic」里有一张封面，
/// 系统设置 › 墙纸添加这个文件夹后就和「你的照片」排在一起。增删、改名、内容更新后自动同步。
///
/// 封面是 16:10 的 JPEG：视频取一帧有代表性的画面（与资料库海报同样的选法，但分辨率更高），其他类型用海报；
/// 比例差得多时像资料库海报那样完整居中，背景用同一张图模糊铺满。文件名是「壁纸名 (ID 前 8 位).jpg」。
/// 只动 Kinetic 自己写的文件（记在资料库目录的清单里），文件夹里别的文件不碰。
@MainActor
final class SystemWallpaperCovers: ObservableObject {
    struct Entry: Codable, Equatable, Sendable {
        var file: String
        var signature: String
    }
    private struct Document: Codable {
        var version = 1
        /// 壁纸 ID → 封面。
        var entries: [String: Entry] = [:]
    }
    typealias Render = @Sendable (Wallpaper) async -> CGImage?

    nonisolated static let canvas = CGSize(width: 2560, height: 1600)
    /// 封面样式变了就改这个，已有封面会重画。
    nonisolated static let style = "1"

    let folder: URL
    @Published private(set) var lastError: String?
    @Published private(set) var coverCount = 0
    private let library: WallpaperLibrary
    private let manifestURL: URL
    private let render: Render
    private var document = Document()
    private var subscription: AnyCancellable?
    private var syncTask: Task<Void, Never>?
    private var needsAnotherPass = false

    init(storage: LibraryStorageLocation, library: WallpaperLibrary, folder: URL = SystemPictureShare.coversFolder,
         render: @escaping Render = SystemWallpaperCovers.renderCover) {
        self.library = library; self.folder = folder; self.render = render
        manifestURL = storage.rootURL.appendingPathComponent("system-wallpaper-covers.json")
        load()
        coverCount = document.entries.count
    }

    func isCover(_ url: URL) -> Bool { SystemPictureShare.isFile(url, directlyIn: folder) }

    func wallpaperID(forCover url: URL) -> Wallpaper.ID? {
        guard isCover(url) else { return nil }
        let name = url.lastPathComponent
        return document.entries.first { $0.value.file == name }.flatMap { UUID(uuidString: $0.key) }
    }

    func coverURL(for id: Wallpaper.ID) -> URL? {
        document.entries[id.uuidString].map { folder.appendingPathComponent($0.file) }
    }

    /// 开始跟随资料库（马上同步一次）。
    func start() {
        guard subscription == nil else { return }
        subscription = library.$wallpapers.dropFirst().debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.scheduleSync() }
        scheduleSync()
    }

    func stop() {
        subscription = nil
        syncTask?.cancel(); syncTask = nil; needsAnotherPass = false
    }

    /// 开关关掉：删掉 Kinetic 写的封面；文件夹空了也删掉，系统设置里就不会再列出它们。
    func removeAll() {
        stop()
        for entry in document.entries.values { try? FileManager.default.removeItem(at: folder.appendingPathComponent(entry.file)) }
        document.entries = [:]
        persist()
        coverCount = 0
        if let rest = try? FileManager.default.contentsOfDirectory(atPath: folder.path),
           rest.allSatisfy({ $0 == ".DS_Store" }) {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    func scheduleSync() {
        guard syncTask == nil else { needsAnotherPass = true; return }
        syncTask = Task { [weak self] in
            repeat {
                self?.needsAnotherPass = false
                await self?.syncNow()
            } while self?.needsAnotherPass == true && !Task.isCancelled
            // `stop()` already cleared a cancelled task (a newer one may be running).
            if !Task.isCancelled { self?.syncTask = nil }
        }
    }

    /// 让文件夹与资料库一致：新壁纸写封面，改名的改文件名，内容变了的重画，不在资料库里的删掉。
    func syncNow() async {
        guard !Task.isCancelled else { return }
        let wanted = library.wallpapers.filter(Self.isPlayable)
        let wantedIDs = Set(wanted.map(\.id.uuidString))
        var failure: String?
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            lastError = String(localized: "无法创建封面文件夹：") + error.localizedDescription
            return
        }
        for (key, entry) in document.entries where !wantedIDs.contains(key) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(entry.file))
            document.entries[key] = nil
        }
        persist()
        for wallpaper in wanted {
            guard !Task.isCancelled else { break }
            let key = wallpaper.id.uuidString
            let name = Self.fileName(for: wallpaper)
            let signature = Self.signature(of: wallpaper)
            if let entry = document.entries[key],
               FileManager.default.fileExists(atPath: folder.appendingPathComponent(entry.file).path) {
                if entry.signature == signature {
                    guard entry.file != name else { continue }
                    // 只改了名字：移动文件，不重画。
                    if (try? FileManager.default.moveItem(at: folder.appendingPathComponent(entry.file),
                                                          to: folder.appendingPathComponent(name))) != nil {
                        document.entries[key] = Entry(file: name, signature: signature)
                        persist()
                        continue
                    }
                }
            }
            let render = self.render
            let image = await Task.detached(priority: .utility) { await render(wallpaper) }.value
            guard !Task.isCancelled, library.wallpaper(id: wallpaper.id) != nil else { continue }
            guard let image else { continue }
            let destination = folder.appendingPathComponent(name)
            do {
                try await Task.detached(priority: .utility) { try Self.writeJPEG(image, to: destination) }.value
                if let old = document.entries[key]?.file, old != name {
                    try? FileManager.default.removeItem(at: folder.appendingPathComponent(old))
                }
                document.entries[key] = Entry(file: name, signature: signature)
                persist()
            } catch {
                failure = failure ?? error.localizedDescription
            }
        }
        coverCount = document.entries.count
        lastError = failure.map { String(localized: "有些封面没能写入：") + $0 }
    }

    static func isPlayable(_ wallpaper: Wallpaper) -> Bool {
        wallpaper.supportState == .supported && WallpaperRuntimeManager.isRendererAvailable(for: wallpaper.type)
    }

    /// 「壁纸名 (ID 前 8 位).jpg」：Finder 里看得懂，ID 保证不重名，改名后跟着改。
    nonisolated static func fileName(for wallpaper: Wallpaper) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines)
        var title = wallpaper.name.components(separatedBy: forbidden).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while title.hasPrefix(".") { title.removeFirst() }
        if title.count > 80 { title = String(title.prefix(80)).trimmingCharacters(in: .whitespaces) }
        if title.isEmpty { title = "Kinetic" }
        return "\(title) (\(wallpaper.id.uuidString.prefix(8).lowercased())).jpg"
    }

    /// 内容来源变了（海报、文件、更新时间）就重画。
    nonisolated static func signature(of wallpaper: Wallpaper) -> String {
        [style, wallpaper.type.rawValue, wallpaper.resourceURL.path, wallpaper.thumbnailURL?.path ?? "",
         String(wallpaper.updatedAt?.timeIntervalSince1970 ?? 0)].joined(separator: "|")
    }

    nonisolated static func renderCover(_ wallpaper: Wallpaper) async -> CGImage? {
        var source: CGImage?
        if wallpaper.type == .video {
            source = await PosterFrameSelector.representativeFrame(of: wallpaper.resourceURL,
                                                                  maximumSize: CGSize(width: canvas.width, height: canvas.width))
        }
        if source == nil, let url = wallpaper.thumbnailURL, let images = CGImageSourceCreateWithURL(url as CFURL, nil),
           CGImageSourceGetCount(images) > 0 {
            source = CGImageSourceCreateImageAtIndex(images, 0, nil)
        }
        return source.flatMap { compose($0) }
    }

    /// 比例与 16:10 相差不大时铺满；否则完整居中，背景是同一张图的模糊铺满（与资料库海报一致）。
    nonisolated static func compose(_ image: CGImage, canvas: CGSize = canvas) -> CGImage? {
        let width = Int(canvas.width), height = Int(canvas.height)
        guard width > 0, height > 0, image.width > 0, image.height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height)
        let size = CGSize(width: image.width, height: image.height)
        context.interpolationQuality = .high
        context.setFillColor(CGColor(gray: 0, alpha: 1)); context.fill(bounds)
        let ratio = (size.width / size.height) / (canvas.width / canvas.height)
        if abs(ratio - 1) <= 0.12 {
            context.draw(image, in: fillRect(size, in: bounds))
        } else {
            if let backdrop = PosterBackdrop.make(from: image) {
                context.draw(backdrop, in: fillRect(CGSize(width: backdrop.width, height: backdrop.height), in: bounds))
            }
            context.draw(image, in: PosterGeometry.foregroundRect(imageSize: size, in: bounds).integral)
        }
        return context.makeImage()
    }

    nonisolated static func fillRect(_ size: CGSize, in bounds: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return bounds }
        let scale = max(bounds.width / size.width, bounds.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: bounds.midX - fitted.width / 2, y: bounds.midY - fitted.height / 2,
                      width: fitted.width, height: fitted.height)
    }

    /// 先写临时文件再换上，系统设置不会读到写了一半的图。
    nonisolated static func writeJPEG(_ image: CGImage, to url: URL) throws {
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).jpg")
        guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.88] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: temporary)
            throw CocoaError(.fileWriteUnknown)
        }
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: url)
        }
    }

    private func persist() {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: manifestURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(document).write(to: manifestURL, options: .atomic)
    }

    private func load() {
        guard let data = try? Data(contentsOf: manifestURL),
              let value = try? JSONDecoder().decode(Document.self, from: data), value.version == 1 else { return }
        document = value
    }
}
