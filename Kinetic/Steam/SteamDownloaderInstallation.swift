import Foundation

enum SteamDownloaderInstallError: LocalizedError, Equatable {
    case downloadFailed(String)
    case launchFailed(String)
    /// Steam 小助手（XPC 服务）无法启动或连接中断。
    case helperUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .downloadFailed(let reason):
            return String(format: NSLocalizedString("steam.install.error.download", comment: ""), reason)
        case .launchFailed(let reason):
            return String(format: NSLocalizedString("steam.install.error.launch", comment: ""), reason)
        case .helperUnavailable(let reason):
            return String(format: NSLocalizedString("steam.install.error.helper", comment: ""), reason)
        }
    }
}

/// 安装 DepotDownloader（下载固定版本的官方发布包、校验 SHA-256 并解压）。正式环境由 Steam 小助手完成
/// （`SteamHelperClient`），测试注入替身。
typealias SteamDownloaderInstaller = @MainActor (SteamDownloaderInstallation) async throws -> Void

/// Kinetic 自己管理的下载工具 DepotDownloader（用户决定 2026-12-09：换掉 SteamCMD，支持 Steam 手机应用扫码登录；
/// 开源，GPL-2.0，SteamRE 发布；Apple 芯片用原生版本，不需要 Rosetta）。
///
/// 位于 `~/Library/Application Support/Kinetic Steam/DepotDownloader`（`SteamHelperConstants.downloaderRootURL()`），
/// 只由 Kinetic、Steam 小助手与它启动的 DepotDownloader 写入：
/// - `DepotDownloader`、`LICENSE` 与 `VERSION`（安装的版本）；
/// - `home/`：DepotDownloader 运行时的用户目录，保存的登录令牌在 `home/Library/Application Support/IsolatedStorage`，
///   不写入用户自己的目录；
/// - `Downloads/<编号>`：创意工坊内容的下载位置，校验并复制进资料库后删除；
/// - `Work/`：登录时使用的临时目录。
@MainActor
final class SteamDownloaderInstallation {
    let rootURL: URL

    init(rootURL: URL) {
        self.rootURL = rootURL.standardizedFileURL
    }

    /// 正式使用的位置（与 Steam 小助手约定的共享目录）。
    static func standard() -> SteamDownloaderInstallation {
        SteamDownloaderInstallation(rootURL: SteamHelperConstants.downloaderRootURL())
    }

    var executableURL: URL { rootURL.appendingPathComponent(SteamHelperConstants.downloaderExecutableName, isDirectory: false) }
    var versionURL: URL { rootURL.appendingPathComponent("VERSION", isDirectory: false) }
    var downloadsURL: URL { rootURL.appendingPathComponent("Downloads", isDirectory: true) }
    /// 登录时 DepotDownloader 需要一个下载目录（只用于检查，不保存内容）。
    var workURL: URL { rootURL.appendingPathComponent("Work", isDirectory: true) }
    /// DepotDownloader 运行时的用户目录（`CFFIXED_USER_HOME`），保存的登录令牌也在这里。
    var homeURL: URL { rootURL.appendingPathComponent("home", isDirectory: true) }
    /// 引擎素材下载只取 `assets/` 的文件清单（DepotDownloader `-filelist`）。
    var engineAssetsFileListURL: URL { rootURL.appendingPathComponent("engine-assets-filelist.txt", isDirectory: false) }
    /// DepotDownloader 保存登录令牌的位置（.NET 独立存储）。
    var credentialsURL: URL {
        homeURL.appendingPathComponent("Library/Application Support/IsolatedStorage", isDirectory: true)
    }

    /// 创意工坊内容的下载目录（DepotDownloader `-dir`）。
    func contentURL(for workshopID: String) -> URL {
        downloadsURL.appendingPathComponent(workshopID, isDirectory: true)
    }
    /// 下载过程中的暂存目录（DepotDownloader 写在下载目录的 `.DepotDownloader/staging`）。
    func partialDownloadURL(for workshopID: String) -> URL {
        contentURL(for: workshopID).appendingPathComponent(SteamHelperConstants.downloaderMetadataFolder, isDirectory: true)
            .appendingPathComponent("staging", isDirectory: true)
    }

    /// 程序存在、并且是 Kinetic 需要的版本时视为已安装；版本不同会重新安装。
    var isInstalled: Bool {
        guard FileManager.default.isExecutableFile(atPath: executableURL.path),
              let version = try? String(contentsOf: versionURL, encoding: .utf8) else { return false }
        return version.trimmingCharacters(in: .whitespacesAndNewlines) == SteamHelperConstants.downloaderVersion
    }

    /// 路径是否在 Kinetic 的 DepotDownloader 目录之内。只有这里的下载才会被复制进资料库、才会在入库后删除。
    func isManagedDownload(_ url: URL) -> Bool {
        WallpaperDeletionService.isInside(url, folder: rootURL)
    }

    /// 删除保存的登录令牌（退出登录）。只删除 Kinetic 自己的 DepotDownloader 目录中的文件，
    /// 不触碰用户电脑上的 Steam 客户端。
    func removeCachedCredentials() {
        try? FileManager.default.removeItem(at: credentialsURL)
    }

    /// 已保存登录令牌的 Steam 账户名称（读取 DepotDownloader 的 `account.config`）。扫码登录后用它得知账户名称。
    func storedAccountNames() -> [String] {
        guard let enumerator = FileManager.default.enumerator(at: credentialsURL, includingPropertiesForKeys: nil) else {
            return []
        }
        var names: [String] = []
        for case let url as URL in enumerator where url.lastPathComponent == "account.config" {
            guard let data = try? Data(contentsOf: url) else { continue }
            for name in DepotDownloaderAccountStore.accountNames(in: data) where !names.contains(name) {
                names.append(name)
            }
        }
        return names
    }
}

/// DepotDownloader 的 `account.config`：DEFLATE 压缩的 protobuf（protobuf-net 的 `AccountSettingsStore`），
/// 字段 4 是「账户名称 → 登录令牌」。这里只读账户名称，不读、不保留令牌。
enum DepotDownloaderAccountStore {
    static func accountNames(in compressed: Data) -> [String] {
        guard let data = try? (compressed as NSData).decompressed(using: .zlib) as Data else { return [] }
        var names: [String] = []
        var reader = ProtobufReader(data: data)
        while let (field, wireType) = reader.readTag() {
            guard wireType == 2 else {
                guard reader.skip(wireType: wireType) else { break }
                continue
            }
            guard let entry = reader.readLengthDelimited() else { break }
            guard field == 4 else { continue }
            var entryReader = ProtobufReader(data: entry)
            while let (entryField, entryWireType) = entryReader.readTag() {
                if entryField == 1, entryWireType == 2, let key = entryReader.readLengthDelimited() {
                    if let name = String(data: key, encoding: .utf8), !name.isEmpty { names.append(name) }
                    break
                }
                guard entryReader.skip(wireType: entryWireType) else { break }
            }
        }
        return names
    }

    /// 最小的 protobuf 读取：只支持读取账户名称所需的线类型。
    struct ProtobufReader {
        private let bytes: [UInt8]
        private var offset = 0

        init(data: Data) { bytes = [UInt8](data) }

        mutating func readVarint() -> UInt64? {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while offset < bytes.count, shift < 64 {
                let byte = bytes[offset]
                offset += 1
                result |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return result }
                shift += 7
            }
            return nil
        }

        mutating func readTag() -> (field: UInt64, wireType: UInt64)? {
            guard offset < bytes.count, let tag = readVarint(), tag > 0 else { return nil }
            return (tag >> 3, tag & 0x7)
        }

        mutating func readLengthDelimited() -> Data? {
            guard let length = readVarint(), length <= UInt64(bytes.count - offset) else { return nil }
            let end = offset + Int(length)
            defer { offset = end }
            return Data(bytes[offset..<end])
        }

        mutating func skip(wireType: UInt64) -> Bool {
            switch wireType {
            case 0: return readVarint() != nil
            case 1: return advance(8)
            case 2: return readLengthDelimited() != nil
            case 5: return advance(4)
            default: return false
            }
        }

        private mutating func advance(_ count: Int) -> Bool {
            guard offset + count <= bytes.count else { return false }
            offset += count
            return true
        }
    }
}
