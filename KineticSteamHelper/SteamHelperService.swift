import Foundation

final class SteamHelperListenerDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let service = SteamHelperService(connection: connection)
        connection.exportedInterface = NSXPCInterface(with: SteamHelperProtocol.self)
        connection.remoteObjectInterface = NSXPCInterface(with: SteamHelperClientProtocol.self)
        connection.exportedObject = service
        connection.invalidationHandler = { service.terminateAll() }
        connection.resume()
        return true
    }
}

/// 运行 DepotDownloader。只接受 Kinetic 的下载工具目录（`~/Library/Application Support/Kinetic Steam/DepotDownloader`），
/// 不运行其他位置的任何程序；写入标准输入的内容（密码、令牌代码）不记录、不保存。
final class SteamHelperService: NSObject, SteamHelperProtocol {
    private weak var connection: NSXPCConnection?
    private let queue = DispatchQueue(label: "com.kinetic.app.SteamHelper.sessions")
    private var sessions: [String: Session] = [:]

    /// 下载工具在伪终端中运行（`SteamTerminalProcess`），输入提示能及时送达。
    private typealias Session = SteamTerminalProcess

    init(connection: NSXPCConnection) {
        self.connection = connection
    }

    private var client: SteamHelperClientProtocol? {
        connection?.remoteObjectProxy as? SteamHelperClientProtocol
    }

    /// 只允许 Kinetic 自己的 DepotDownloader 目录。
    private func validatedRoot(_ path: String) -> URL? {
        let expected = SteamHelperConstants.downloaderRootURL().standardizedFileURL.resolvingSymlinksInPath()
        let root = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        return root.path == expected.path ? root : nil
    }

    func installDownloader(rootPath: String, withReply reply: @escaping (String?) -> Void) {
        guard let root = validatedRoot(rootPath) else { reply("无效的下载组件位置"); return }
        Task {
            do {
                let package = SteamHelperConstants.downloaderPackage(appleSilicon: SteamHelperConstants.isAppleSilicon)
                let archive = try await DepotDownloaderArchive.download(package)
                defer { try? FileManager.default.removeItem(at: archive) }
                try DepotDownloaderArchive.extract(archive: archive, into: root, version: SteamHelperConstants.downloaderVersion)
                // 不再使用的 SteamCMD（连同它保存的登录）一并删除。
                try? FileManager.default.removeItem(at: SteamHelperConstants.legacySteamCMDRootURL())
                reply(nil)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }

    func startSession(_ sessionID: String, rootPath: String, arguments: [String],
                      withReply reply: @escaping (String?) -> Void) {
        guard let root = validatedRoot(rootPath) else { reply("无效的下载组件位置"); return }
        let executable = root.appendingPathComponent(SteamHelperConstants.downloaderExecutableName)
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { reply("下载组件尚未安装"); return }

        let home = root.appendingPathComponent("home", isDirectory: true)
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        var environment = ProcessInfo.processInfo.environment
        // 让 DepotDownloader 的用户目录（包括保存的登录令牌）留在 Kinetic 的目录里，不写入用户自己的目录。
        // macOS 上 .NET 按 CFFIXED_USER_HOME 找 ~/Library/Application Support。
        environment["HOME"] = home.path
        environment["CFFIXED_USER_HOME"] = home.path
        environment["DOTNET_CLI_TELEMETRY_OPTOUT"] = "1"
        let session: Session
        do {
            session = try Session(executable: executable, arguments: arguments,
                                  directory: root, environment: environment, queue: queue)
        } catch {
            reply(error.localizedDescription)
            return
        }
        var decoder = UTF8ChunkDecoder()
        session.onOutput = { [weak self] data in
            let text = decoder.decode(data)
            guard !text.isEmpty else { return }
            self?.client?.sessionOutput(sessionID, text: text)
        }
        session.onExit = { [weak self] status in
            guard let self else { return }
            self.client?.sessionExited(sessionID, status: status)
            self.sessions.removeValue(forKey: sessionID)
        }
        queue.sync { sessions[sessionID] = session }
        do {
            try session.start()
            reply(nil)
        } catch {
            _ = queue.sync { sessions.removeValue(forKey: sessionID) }
            reply(error.localizedDescription)
        }
    }

    func writeLine(_ line: String, sessionID: String) {
        queue.async {
            self.sessions[sessionID]?.writeLine(line)
        }
    }

    func terminateSession(_ sessionID: String) {
        queue.async {
            self.sessions[sessionID]?.terminate()
        }
    }

    /// App 断开时结束所有下载工具进程。
    func terminateAll() {
        queue.async {
            for session in self.sessions.values { session.terminate() }
        }
    }
}
