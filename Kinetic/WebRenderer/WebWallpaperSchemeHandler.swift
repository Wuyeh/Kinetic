import Foundation
import UniformTypeIdentifiers
import WebKit

/// Serves one web wallpaper's folder to WebKit as `kinetic-wallpaper://<wallpaper id>/…`.
///
/// WebKit gives `file://` pages an opaque origin, so module scripts and `fetch()` of files in the
/// wallpaper's own folder fail there. This scheme gives every wallpaper its own origin instead.
/// The handler is read-only and bound to one root: it answers 404 for another host, for a path
/// that leaves the root after `..` and symbolic links are resolved, and for anything that is not
/// a regular file. Nothing outside the root is ever read.
@MainActor
final class WebWallpaperSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "kinetic-wallpaper"
    nonisolated static let chunkSize = 1 << 20

    let host: String
    let root: URL
    /// Tasks WebKit has started and not stopped. A task leaves this table before its last call,
    /// so nothing is sent to WebKit after `webView(_:stop:)`.
    private var running: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(wallpaperID: Wallpaper.ID, root: URL) {
        host = Self.host(for: wallpaperID)
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
    }

    /// One origin per wallpaper.
    nonisolated static func host(for id: Wallpaper.ID) -> String { id.uuidString.lowercased() }

    /// `kinetic-wallpaper://<host>/<path>`, with the path percent-encoded.
    nonisolated static func url(host: String, path: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.path = "/" + path
        return components.url
    }

    /// Registers a handler for `root` on `configuration`; call before the WKWebView is created.
    static func install(on configuration: WKWebViewConfiguration, wallpaperID: Wallpaper.ID, root: URL) -> WebWallpaperSchemeHandler {
        let handler = WebWallpaperSchemeHandler(wallpaperID: wallpaperID, root: root)
        configuration.setURLSchemeHandler(handler, forURLScheme: scheme)
        return handler
    }

    /// The file a request names, or nil when the host differs or the path leaves the root.
    /// Does not check that the file exists.
    nonisolated static func mappedFile(for url: URL, host: String, root: URL) -> URL? {
        guard url.scheme?.lowercased() == scheme, let urlHost = url.host, urlHost.lowercased() == host.lowercased(),
              let path = url.path(percentEncoded: true).removingPercentEncoding, !path.contains("\0") else { return nil }
        let relative = String(path.drop { $0 == "/" })
        guard !relative.isEmpty else { return nil }
        let candidate = root.appendingPathComponent(relative)
        guard WebWallpaperPolicy.isInside(candidate, root: root) else { return nil }
        return candidate.standardizedFileURL.resolvingSymlinksInPath()
    }

    /// The regular file a request names, or nil (answered with 404).
    nonisolated static func servedFile(for url: URL, host: String, root: URL) -> URL? {
        guard let file = mappedFile(for: url, host: host, root: root),
              (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        return file
    }

    nonisolated static func mimeType(for file: URL) -> String {
        switch file.pathExtension.lowercased() {
        case "js", "mjs": return "text/javascript"
        case "wasm": return "application/wasm"
        case "json": return "application/json"
        case "html", "htm": return "text/html"
        case "css": return "text/css"
        case "svg": return "image/svg+xml"
        case let ext: return UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        }
    }

    enum ByteRange: Equatable {
        /// No usable Range header: the whole file, 200.
        case whole
        /// One satisfiable range: 206.
        case partial(offset: Int64, length: Int64)
        /// 416.
        case unsatisfiable
    }

    /// Single ranges only (`bytes=a-b`, `bytes=a-`, `bytes=-n`). A malformed or multi-range header
    /// is ignored and the whole file is sent, as HTTP allows.
    nonisolated static func byteRange(_ header: String?, fileSize: Int64) -> ByteRange {
        guard let header else { return .whole }
        let value = header.trimmingCharacters(in: .whitespaces)
        guard value.lowercased().hasPrefix("bytes=") else { return .whole }
        let spec = value.dropFirst("bytes=".count).trimmingCharacters(in: .whitespaces)
        guard !spec.contains(","), let dash = spec.firstIndex(of: "-") else { return .whole }
        let first = spec[..<dash].trimmingCharacters(in: .whitespaces)
        let last = spec[spec.index(after: dash)...].trimmingCharacters(in: .whitespaces)
        func number(_ text: String) -> Int64? {
            guard !text.isEmpty, text.allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
            return Int64(text)
        }
        if first.isEmpty {
            guard let suffix = number(last) else { return .whole }
            guard suffix > 0, fileSize > 0 else { return .unsatisfiable }
            let length = min(suffix, fileSize)
            return .partial(offset: fileSize - length, length: length)
        }
        guard let start = number(first) else { return .whole }
        var end = fileSize - 1
        if !last.isEmpty {
            guard let requested = number(last), requested >= start else { return .whole }
            end = min(requested, fileSize - 1)
        }
        guard start < fileSize else { return .unsatisfiable }
        return .partial(offset: start, length: end - start + 1)
    }

    private enum Plan: Sendable {
        case notFound
        case unsatisfiable(size: Int64)
        case file(URL, mimeType: String, size: Int64, range: ByteRange)
    }

    private nonisolated static func plan(for url: URL, host: String, root: URL, range: String?) -> Plan {
        guard let file = servedFile(for: url, host: host, root: root),
              let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return .notFound }
        let range = byteRange(range, fileSize: Int64(size))
        if range == .unsatisfiable { return .unsatisfiable(size: Int64(size)) }
        return .file(file, mimeType: mimeType(for: file), size: Int64(size), range: range)
    }

    private nonisolated static func read(_ file: URL, offset: Int64, count: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(offset))
        return try handle.read(upToCount: count) ?? Data()
    }

    // MARK: WKURLSchemeHandler

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        let id = ObjectIdentifier(urlSchemeTask)
        let request = urlSchemeTask.request
        guard let url = request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let host = host, root = root, range = request.value(forHTTPHeaderField: "Range")
        let sendsBody = request.httpMethod?.uppercased() != "HEAD"
        // The task body runs on the main actor after this method returns, so the entry exists by then.
        running[id] = Task { [weak self] in
            let plan = await Task.detached(priority: .userInitiated) {
                Self.plan(for: url, host: host, root: root, range: range)
            }.value
            await self?.serve(plan, url: url, sendsBody: sendsBody, to: urlSchemeTask, id: id)
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        running.removeValue(forKey: ObjectIdentifier(urlSchemeTask))?.cancel()
    }

    /// `task` stays referenced until this returns, so its identifier cannot be reused meanwhile.
    private func serve(_ plan: Plan, url: URL, sendsBody: Bool, to task: WKURLSchemeTask, id: ObjectIdentifier) async {
        guard running[id] != nil else { return }
        switch plan {
        case .notFound:
            task.didReceive(Self.response(url, status: 404, headers: ["Content-Type": "text/plain", "Content-Length": "0"]))
            running[id] = nil
            task.didFinish()
        case .unsatisfiable(let size):
            task.didReceive(Self.response(url, status: 416, headers: [
                "Content-Range": "bytes */\(size)", "Content-Length": "0", "Accept-Ranges": "bytes"
            ]))
            running[id] = nil
            task.didFinish()
        case .file(let file, let mimeType, let size, let range):
            var headers = ["Content-Type": mimeType, "Accept-Ranges": "bytes", "Cache-Control": "no-cache"]
            var offset: Int64 = 0, remaining = size, status = 200
            if case .partial(let start, let length) = range {
                offset = start; remaining = length; status = 206
                headers["Content-Range"] = "bytes \(start)-\(start + length - 1)/\(size)"
            }
            headers["Content-Length"] = String(remaining)
            task.didReceive(Self.response(url, status: status, headers: headers))
            if !sendsBody { remaining = 0 }
            while remaining > 0 {
                let count = Int(min(Int64(Self.chunkSize), remaining)), at = offset
                let chunk: Result<Data, Error> = await Task.detached(priority: .userInitiated) {
                    Result { try Self.read(file, offset: at, count: count) }
                }.value
                guard running[id] != nil else { return }
                switch chunk {
                case .success(let data) where !data.isEmpty:
                    task.didReceive(data)
                    offset += Int64(data.count); remaining -= Int64(data.count)
                case .success:
                    // The file got shorter after the response was sent.
                    running[id] = nil
                    task.didFailWithError(CocoaError(.fileReadCorruptFile))
                    return
                case .failure(let error):
                    running[id] = nil
                    task.didFailWithError(error)
                    return
                }
            }
            guard running[id] != nil else { return }
            running[id] = nil
            task.didFinish()
        }
    }

    private static func response(_ url: URL, status: Int, headers: [String: String]) -> URLResponse {
        HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
            ?? URLResponse(url: url, mimeType: headers["Content-Type"], expectedContentLength: -1, textEncodingName: nil)
    }
}
