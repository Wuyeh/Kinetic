import AppKit
import Combine

/// One macOS desktop picture: the file plus the options NSWorkspace stores with it.
struct SystemDesktopPicture: Codable, Equatable, Sendable {
    var url: URL
    var scaling: UInt?
    var allowClipping: Bool?
    var fillColor: Data?

    init(url: URL, scaling: UInt? = nil, allowClipping: Bool? = nil, fillColor: Data? = nil) {
        self.url = url; self.scaling = scaling; self.allowClipping = allowClipping; self.fillColor = fillColor
    }

    init(url: URL, options: [NSWorkspace.DesktopImageOptionKey: Any]) {
        self.url = url
        scaling = (options[.imageScaling] as? NSNumber)?.uintValue
        allowClipping = (options[.allowClipping] as? NSNumber)?.boolValue
        fillColor = (options[.fillColor] as? NSColor).flatMap {
            try? NSKeyedArchiver.archivedData(withRootObject: $0, requiringSecureCoding: true)
        }
    }

    var options: [NSWorkspace.DesktopImageOptionKey: Any] {
        var value: [NSWorkspace.DesktopImageOptionKey: Any] = [:]
        if let scaling { value[.imageScaling] = NSNumber(value: scaling) }
        if let allowClipping { value[.allowClipping] = NSNumber(value: allowClipping) }
        if let fillColor, let color = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: fillColor) {
            value[.fillColor] = color
        }
        return value
    }
}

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

/// 用户要求（2026-12-10）：删除「同步为系统壁纸」（原 Module 53）。Kinetic 不再更改 macOS 系统壁纸。
///
/// 只为用过它的人收尾：哪台显示器的系统壁纸还是 Kinetic 留下的静止画面，就换回当时记住的原来的系统壁纸
/// （原来的文件已不存在时换成 macOS 默认壁纸）；用户之后在系统设置里自己选的壁纸不动。
/// 当时没连接的显示器在重新连接时换回。全部换回后删掉记录 system-wallpaper.json 和 SystemWallpapers 文件夹。
@MainActor
final class SystemWallpaperCleanup {
    private struct Provided: Codable, Equatable {
        var wallpaperID: Wallpaper.ID
        var file: String
    }
    /// The record the removed feature kept (same file and format).
    private struct Document: Codable {
        var version = 1
        var originals: [String: SystemDesktopPicture] = [:]
        var provided: [String: Provided] = [:]
    }

    /// Stands in for an original whose file is gone (NSWorkspace refuses missing files with NSCocoaErrorDomain 4).
    nonisolated static let macOSDefaultPicture = SystemDesktopPicture(
        url: URL(fileURLWithPath: "/System/Library/CoreServices/DefaultDesktop.heic"),
        scaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue, allowClipping: true)

    let folder: URL
    private let fileURL: URL
    private let pictures: SystemDesktopPictures
    private let fallback: SystemDesktopPicture
    private var document = Document()
    private var subscription: AnyCancellable?
    private(set) var isFinished = false

    init(storage: LibraryStorageLocation, pictures: SystemDesktopPictures,
         fallback: SystemDesktopPicture = SystemWallpaperCleanup.macOSDefaultPicture) {
        self.pictures = pictures; self.fallback = fallback
        folder = storage.rootURL.appendingPathComponent("SystemWallpapers", isDirectory: true)
        fileURL = storage.rootURL.appendingPathComponent("system-wallpaper.json")
        if let data = try? Data(contentsOf: fileURL), let value = try? JSONDecoder().decode(Document.self, from: data) {
            document = value
        }
    }

    /// Whether anything is left from the removed feature.
    var hasLeftovers: Bool {
        FileManager.default.fileExists(atPath: fileURL.path) || FileManager.default.fileExists(atPath: folder.path)
    }

    /// Restores the connected displays now and the others when they connect, then stops watching.
    func start(runtime: WallpaperRuntimeManager) {
        guard hasLeftovers else { isFinished = true; return }
        subscription = runtime.$summary.map { $0.displays.map(\.displayID) }.removeDuplicates()
            .sink { [weak self] displays in self?.restore(connected: displays) }
    }

    /// Hands every connected display back; deletes the stills once no display needs them.
    func restore(connected displays: [DisplayID]) {
        guard !isFinished else { return }
        for display in displays {
            let key = display.rawValue
            let current = pictures.current(on: display)
            let showsStill = current.map { isOurs($0.url) } ?? false
            guard showsStill || document.originals[key] != nil || document.provided[key] != nil else { continue }
            if showsStill {
                let original = document.originals[key]
                let restored = original.map { (try? pictures.set($0, on: display)) != nil } ?? false
                // Keep the record (and the still it shows) when not even the default picture can be set; retry later.
                if !restored, (try? pictures.set(fallback, on: display)) == nil { continue }
            } else if current == nil {
                continue // display not resolvable right now; keep its record
            }
            document.originals[key] = nil
            document.provided[key] = nil
        }
        if document.originals.isEmpty && document.provided.isEmpty {
            try? FileManager.default.removeItem(at: fileURL)
            try? FileManager.default.removeItem(at: folder)
            subscription = nil
            isFinished = true
        } else {
            try? persist()
        }
    }

    private func isOurs(_ url: URL) -> Bool {
        url.standardizedFileURL.deletingLastPathComponent().path == folder.standardizedFileURL.path
    }

    private func persist() throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(document).write(to: fileURL, options: .atomic)
    }
}
