import AppKit
import ColorSync
import Security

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

/// 「从系统墙纸设置切换」（Wu，2026-12-09）：Kinetic 与后台小助手 KineticWallpaperAgent 共用的约定。
///
/// Kinetic 把资料库里每张壁纸的封面放进「图片 › Kinetic」。用户在 系统设置 › 墙纸 用「添加文件夹…」加入这个文件夹后，
/// 点哪张封面，那台显示器就播放对应的动态壁纸。Kinetic 没在运行时由小助手（登录项）发现并在后台启动 Kinetic。
/// macOS 没有系统壁纸变化的通知，两边都每秒读一次各显示器的系统壁纸。
enum SystemPictureShare {
    /// 小助手的 bundle ID 是 Kinetic 的 bundle ID 加上这个后缀。
    static let agentBundleIdentifierSuffix = ".WallpaperAgent"
    /// 封面文件夹的名字，也是它在系统设置 › 墙纸里显示的标题。
    static let coversFolderName = "Kinetic"
    static let pollInterval: TimeInterval = 1
    /// 小助手请求启动 Kinetic 后，在这段时间内启动的 Kinetic 当作后台启动（不弹出主窗口）。
    static let launchRequestLifetime: TimeInterval = 30

    static func agentBundleIdentifier(appBundleIdentifier: String) -> String {
        appBundleIdentifier + agentBundleIdentifierSuffix
    }

    /// 用户真正的个人文件夹：沙盒里 HOME 指向 App 的容器。
    static var userHome: URL {
        if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: directory), isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    /// ~/Pictures/Kinetic
    static var coversFolder: URL {
        userHome.appendingPathComponent("Pictures", isDirectory: true)
            .appendingPathComponent(coversFolderName, isDirectory: true)
    }

    /// `url` 是 `folder` 里的文件（不看子文件夹）。
    static func isFile(_ url: URL, directlyIn folder: URL) -> Bool {
        guard url.isFileURL else { return false }
        return url.resolvingSymlinksInPath().deletingLastPathComponent().path == folder.resolvingSymlinksInPath().path
    }

    static func samePicture(_ a: URL, _ b: URL) -> Bool {
        a.standardizedFileURL.path == b.standardizedFileURL.path
    }

    /// 与 DisplayRegistry.systemDisplays() 相同的显示器标识（硬件 UUID；没有时只在本次有效）。
    static func displayKey(for screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        return displayKey(directID: number.uint32Value)
    }

    static func displayKey(directID: CGDirectDisplayID) -> String {
        if let uuid = CGDisplayCreateUUIDFromDisplayID(directID)?.takeRetainedValue(),
           let string = CFUUIDCreateString(nil, uuid) {
            return "display-" + (string as String).lowercased()
        }
        return "session-display-\(directID)"
    }

    /// 每台已连接显示器现在的系统壁纸（小助手用；Kinetic 里经过 SystemDesktopPictures）。
    @MainActor
    static func currentScreenPictures() -> [String: SystemDesktopPicture] {
        var result: [String: SystemDesktopPicture] = [:]
        for screen in NSScreen.screens {
            guard let key = displayKey(for: screen), let url = NSWorkspace.shared.desktopImageURL(for: screen) else { continue }
            result[key] = SystemDesktopPicture(url: url, options: NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:])
        }
        return result
    }
}

/// Kinetic 与小助手共用的少量状态，放在两者共用的群组容器里。
struct SystemPictureState: Codable, Equatable, Sendable {
    var version = 1
    /// 每台显示器最近一张不是 Kinetic 的系统壁纸：选了封面之后，停止或退出时换回它。
    var userPictures: [String: SystemDesktopPicture] = [:]
    /// 小助手启动 Kinetic 的时间；Kinetic 启动时读取后清除。
    var launchRequestedAt: Date?
    /// 「同步为系统壁纸」的静止画面文件夹：小助手不把它们当作用户自己的壁纸。
    var stillsFolder: String?
    /// 设置里的开关；关掉后小助手自行退出。
    var enabled = true

    init() {}

    private enum CodingKeys: String, CodingKey { case version, userPictures, launchRequestedAt, stillsFolder, enabled }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        userPictures = try container.decodeIfPresent([String: SystemDesktopPicture].self, forKey: .userPictures) ?? [:]
        launchRequestedAt = try container.decodeIfPresent(Date.self, forKey: .launchRequestedAt)
        stillsFolder = try container.decodeIfPresent(String.self, forKey: .stillsFolder)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }
}

struct SystemPictureStateStore: Sendable {
    static let fileName = "system-pictures.json"
    static let maximumBytes = 256 * 1_024
    let fileURL: URL

    init(directory: URL) { fileURL = directory.appendingPathComponent(Self.fileName) }

    /// 当前程序签名里带的、有团队前缀的群组容器（`<团队 ID>.com.kinetic.app`）；没有时为 nil，不去访问。
    static func shared() -> SystemPictureStateStore? {
        guard let task = SecTaskCreateFromSelf(nil),
              let groups = SecTaskCopyValueForEntitlement(task, "com.apple.security.application-groups" as CFString, nil) as? [String],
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

    func load() -> SystemPictureState {
        guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              (values.fileSize ?? Int.max) <= Self.maximumBytes,
              let data = try? Data(contentsOf: fileURL),
              let state = try? JSONDecoder().decode(SystemPictureState.self, from: data), state.version == 1 else { return .init() }
        return state
    }

    func save(_ state: SystemPictureState) {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(state), data.count <= Self.maximumBytes else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    func update(_ change: (inout SystemPictureState) -> Void) {
        var state = load()
        let before = state
        change(&state)
        if state != before { save(state) }
    }

    /// Kinetic 启动时调用：小助手刚请求过启动就返回 true（这次在后台启动）。读过就清除。
    func consumeLaunchRequest(now: Date = Date()) -> Bool {
        var requested = false
        update {
            if let date = $0.launchRequestedAt {
                requested = now.timeIntervalSince(date) >= -5 && now.timeIntervalSince(date) <= SystemPictureShare.launchRequestLifetime
                $0.launchRequestedAt = nil
            }
        }
        return requested
    }
}

/// 每秒读一次各显示器的系统壁纸，报告用户在系统设置里的选择。Kinetic 与小助手都用它。
///
/// 只报告变化：开始时的画面、新接上的显示器和 Kinetic 自己换上的画面（`expect`）都不算。
/// 看到的每张不是 Kinetic 的壁纸都记作这台显示器「用户自己的壁纸」，选了封面后停止或退出时换回它。
@MainActor
final class SystemPictureWatcher {
    enum Change: Equatable, Sendable {
        /// 换成了 Kinetic 的一张封面。`previous`：这台显示器最近一张不是 Kinetic 的系统壁纸。
        case cover(display: String, url: URL, previous: SystemDesktopPicture?)
        /// 换成了一张不是 Kinetic 的壁纸。`replacedKinetic`：被换掉的是 Kinetic 的封面或静止画面。
        case other(display: String, picture: SystemDesktopPicture, replacedKinetic: Bool)
    }
    typealias Read = @MainActor () -> [String: SystemDesktopPicture]

    var onChange: ((Change) -> Void)?
    private let read: Read
    private let isCover: (URL) -> Bool
    private let isKinetic: (URL) -> Bool
    private let store: SystemPictureStateStore?
    private let interval: TimeInterval
    private var last: [String: URL] = [:]
    private var userPictures: [String: SystemDesktopPicture]
    private var timer: Timer?

    /// `isKinetic`：Kinetic 的封面或静止画面（包括 `isCover`）。
    init(read: @escaping Read, isCover: @escaping (URL) -> Bool, isKinetic: @escaping (URL) -> Bool,
         store: SystemPictureStateStore?, interval: TimeInterval = SystemPictureShare.pollInterval) {
        self.read = read; self.isCover = isCover; self.isKinetic = isKinetic; self.store = store; self.interval = interval
        userPictures = store?.load().userPictures ?? [:]
    }

    var isRunning: Bool { timer != nil }

    func start() {
        guard timer == nil else { return }
        // 另一个进程（Kinetic 或后台助手）可能在这期间记下了更新的照片。
        if let saved = store?.load().userPictures { userPictures.merge(saved) { _, stored in stored } }
        baseline()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer.tolerance = interval * 0.25
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate(); timer = nil
        last = [:]
    }

    /// 以现在的画面为起点，不报告变化。
    func baseline() {
        let now = read()
        last = now.mapValues(\.url)
        remember(now)
    }

    /// Kinetic 自己刚换上的画面：下次读到它时不算用户的选择。
    func expect(_ url: URL, on display: String) {
        last[display] = url
    }

    /// 最近一张不是 Kinetic 的系统壁纸。
    func userPicture(on display: String) -> SystemDesktopPicture? { userPictures[display] }

    func poll() {
        let now = read()
        var changes: [Change] = []
        for (display, picture) in now.sorted(by: { $0.key < $1.key }) {
            let previous = last[display]
            last[display] = picture.url
            guard let previous, !SystemPictureShare.samePicture(previous, picture.url) else { continue }
            if isCover(picture.url) {
                changes.append(.cover(display: display, url: picture.url, previous: userPictures[display]))
            } else if !isKinetic(picture.url) {
                changes.append(.other(display: display, picture: picture, replacedKinetic: isKinetic(previous)))
            }
        }
        last = last.filter { now[$0.key] != nil }
        remember(now)
        changes.forEach { onChange?($0) }
    }

    private func remember(_ pictures: [String: SystemDesktopPicture]) {
        var changed: [String: SystemDesktopPicture] = [:]
        for (display, picture) in pictures where !isKinetic(picture.url) && userPictures[display] != picture {
            userPictures[display] = picture
            changed[display] = picture
        }
        guard !changed.isEmpty, let store else { return }
        store.update { state in
            for (display, picture) in changed { state.userPictures[display] = picture }
        }
    }
}
