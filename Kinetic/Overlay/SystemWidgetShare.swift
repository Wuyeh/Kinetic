import Foundation
import Security

/// 系统小组件库里的 Kinetic 小组件（WidgetKit 扩展，2026-12-09 Wu 选方案 A）与 App 共享的少量数据。
///
/// 系统数据（CPU、内存、网络、磁盘、电源）由小组件自己读，不经过这里。这里只放小组件自己拿不到的：
/// 当前界面语言，以及天气的来源、地点和 App 最近一次取到的结果。App 写，小组件只读。
struct SystemWidgetShare: Codable, Equatable, Sendable {
    var version = 1
    /// 当前界面语言："zh-Hans" 或 "en"。
    var language: String
    var weatherMode: WeatherMode = .off
    /// 手动地点，或系统定位最近一次得到的地点。
    var weatherPlace: WeatherPlace?
    /// App 最近一次取到的天气（只保留与 `weatherPlace` 相同地点的）。
    var weatherSnapshot: WeatherSnapshot?

    static let fileName = "system-widgets.json"
    static let maximumBytes = 64 * 1_024
    static let languages: Set<String> = ["zh-Hans", "en"]

    /// 放进系统小组件库的种类（方案 A）。Agent 会话要读你授权的文件夹、进程列表要读其他程序的信息，
    /// 系统小组件拿不到，所以不放。
    static let galleryKinds: [WidgetKind] = [.systemOverview, .cpu, .memory, .gpu, .network, .disk, .power, .weather]
    /// 系统登记小组件用的种类名；App 请系统刷新某一种时用同一个名字。
    static func galleryKind(_ kind: WidgetKind) -> String { "com.kinetic.app.widget." + kind.rawValue }

    func validated(now: Date) throws -> Self {
        guard version == 1, Self.languages.contains(language) else { throw SystemWidgetShareError.invalid }
        do {
            if let weatherPlace { _ = try weatherPlace.validated() }
            if let weatherSnapshot { _ = try weatherSnapshot.validated(now: now) }
        } catch { throw SystemWidgetShareError.invalid }
        return self
    }
    func encoded(now: Date) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(validated(now: now))
        guard data.count <= Self.maximumBytes else { throw SystemWidgetShareError.invalid }
        return data
    }
    static func decode(_ data: Data, now: Date) throws -> Self {
        guard data.count <= maximumBytes else { throw SystemWidgetShareError.invalid }
        do { return try JSONDecoder().decode(Self.self, from: data).validated(now: now) }
        catch { throw SystemWidgetShareError.invalid }
    }
}

enum SystemWidgetShareError: Error { case invalid }

/// 共享文件放在 App 与小组件共用的群组容器里。群组标识带团队前缀（`<团队 ID>.com.kinetic.app`），
/// macOS 只核对它与签名团队一致，不需要描述文件，免费的个人团队也能用。
struct SystemWidgetShareStore: Sendable {
    static let entitlement = "com.apple.security.application-groups"
    let fileURL: URL

    init(directory: URL) { fileURL = directory.appendingPathComponent(SystemWidgetShare.fileName) }

    /// 当前程序所在的群组容器，按签名里实际带的群组找；没有带团队前缀的群组（例如没有签名团队）时为 nil，不去访问。
    static func shared() -> SystemWidgetShareStore? {
        guard let task = SecTaskCreateFromSelf(nil),
              let groups = SecTaskCopyValueForEntitlement(task, entitlement as CFString, nil) as? [String],
              let group = groups.first(where: isTeamPrefixed),
              let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        return .init(directory: directory)
    }
    /// 只认 `<10 位团队 ID>.<名称>`：别的写法在 macOS 15 起会弹出“访问其他 App 的数据”的询问。
    static func isTeamPrefixed(_ group: String) -> Bool {
        let parts = group.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 10, !parts[1].isEmpty, !group.contains("$") else { return false }
        return parts[0].unicodeScalars.allSatisfy { ("A"..."Z").contains($0) || ("0"..."9").contains($0) }
    }

    func load(now: Date = Date()) -> SystemWidgetShare? {
        guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              (values.fileSize ?? Int.max) <= SystemWidgetShare.maximumBytes,
              let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? SystemWidgetShare.decode(data, now: now)
    }

    func save(_ share: SystemWidgetShare, now: Date = Date()) throws {
        if let values = try? fileURL.resourceValues(forKeys: [.isSymbolicLinkKey]), values.isSymbolicLink == true {
            throw SystemWidgetShareError.invalid
        }
        let data = try share.encoded(now: now)
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
    }
}
