import Foundation

/// Kinetic 1.0 Module 9 — Steam Acquisition Core。
/// Wallpaper Engine 在 Steam 上的应用编号；创意工坊内容都属于它。
enum SteamWorkshop {
    static let wallpaperEngineAppID = "431960"
}

/// Steam 令牌（Steam Guard）要求的代码类型。
enum SteamGuardKind: String, Equatable, Sendable {
    /// 邮件中的 Steam 令牌代码。
    case email
    /// Steam 手机令牌（两步验证）代码。
    case twoFactor
}

/// 登录失败的原因。
enum SteamLoginFailure: Equatable, Sendable {
    case invalidPassword
    case invalidGuardCode
    case rateLimited
    /// 没有保存的登录，或保存的登录已失效，需要重新登录。
    case passwordRequired
    case noConnection
    case other(String)
}

/// Steam 手机应用扫描的登录二维码。DepotDownloader 把二维码画成终端字符画（每个模块两个 `█` 或两个空格，
/// 每行一排模块，带静区），这里还原成模块矩阵，由界面清晰地画出来。
struct SteamQRCode: Equatable, Sendable {
    /// 每边的模块数（含静区）。
    let size: Int
    /// 按行排列，true = 深色模块。
    let modules: [Bool]

    func isDark(row: Int, column: Int) -> Bool {
        guard row >= 0, row < size, column >= 0, column < size else { return false }
        return modules[row * size + column]
    }

    /// 由字符画的各行还原。行数必须等于每行的模块数（正方形），否则返回 nil。
    init?(lines: [String]) {
        let rows = lines.map(Array.init)
        guard let first = rows.first, first.count >= 2, first.count % 2 == 0 else { return nil }
        let size = first.count / 2
        guard rows.count == size, rows.allSatisfy({ $0.count == first.count }) else { return nil }
        var modules: [Bool] = []
        modules.reserveCapacity(size * size)
        for row in rows {
            for column in 0..<size {
                let pair = (row[column * 2], row[column * 2 + 1])
                switch pair {
                case (Self.dark, Self.dark): modules.append(true)
                case (" ", " "): modules.append(false)
                default: return nil
                }
            }
        }
        self.size = size
        self.modules = modules
    }

    static let dark: Character = "\u{2588}"

    /// 这一行是否可能属于二维码字符画（只有 `█` 与空格，偶数个字符）。
    static func isArtLine(_ line: String) -> Bool {
        !line.isEmpty && line.count % 2 == 0 && line.allSatisfy { $0 == dark || $0 == " " }
    }
}

/// DepotDownloader 输出中 Kinetic 关心的事件。只识别已知的文案，其余输出忽略。
enum SteamDownloaderEvent: Equatable, Sendable {
    case passwordPrompt
    case guardCodePrompt(SteamGuardKind)
    /// 上一次输入的令牌代码不正确，DepotDownloader 会再次询问。
    case guardCodeRejected
    /// 需要在 Steam 手机应用中确认这次登录。
    case mobileConfirmationRequested
    /// 新的登录二维码（Steam 会定期更换）。
    case qrCode(SteamQRCode)
    /// 扫码登录后 DepotDownloader 报告的账户名称（不一定出现）。
    case accountName(String)
    case loginSucceeded
    case loginFailed(SteamLoginFailure)
    /// 这个账号没有 Wallpaper Engine（或没有对应的 depot）。
    case noLicense
    /// 下载进度（0…1）。
    case progress(Double)
    case downloadFailed(String)
}

/// 把 DepotDownloader 的输出流（可能被任意切分）解析为事件。
///
/// 输入提示（`Enter account password for "…": `、Steam 令牌代码）后面没有换行，所以除了完整的行，还要检查
/// 尚未结束的最后一段；识别出提示后丢弃这一段，避免后续输出到来时重复报告。
struct DepotDownloaderOutputParser {
    private var fragment = ""
    /// 正在收集的二维码字符画；nil = 没有在收集。
    private var qrLines: [String]?

    mutating func consume(_ chunk: String) -> [SteamDownloaderEvent] {
        var events: [SteamDownloaderEvent] = []
        // 在累积的文字上清理：控制序列与换行可能被切在两次输出之间。
        fragment = Self.clean(fragment + chunk)
        while let newline = fragment.firstIndex(of: "\n") {
            let line = String(fragment[..<newline])
            fragment = String(fragment[fragment.index(after: newline)...])
            events += handle(line: line)
        }
        if qrLines == nil, let prompt = Self.prompt(in: fragment) {
            events.append(prompt)
            fragment = ""
        }
        return events
    }

    /// 进程结束时处理最后一段没有换行的输出。
    mutating func finish() -> [SteamDownloaderEvent] {
        defer { fragment = ""; qrLines = nil }
        return fragment.isEmpty ? [] : handle(line: fragment)
    }

    private mutating func handle(line: String) -> [SteamDownloaderEvent] {
        if var lines = qrLines {
            // 说明与字符画之间可能有空行。
            if lines.isEmpty && line.isEmpty { return [] }
            if SteamQRCode.isArtLine(line) {
                lines.append(line)
                if lines.count == line.count / 2 {
                    qrLines = nil
                    return SteamQRCode(lines: lines).map { [.qrCode($0)] } ?? []
                }
                qrLines = lines
                return []
            }
            qrLines = nil
        }
        // 第一次显示与 Steam 更换二维码时，DepotDownloader 都先打印一行说明，再打印字符画。
        let lower = line.lowercased()
        if lower.contains("sign in with this qr code") || lower.contains("the qr code has changed") {
            qrLines = []
            return []
        }
        return Self.events(inLine: line)
    }

    // MARK: - 识别

    /// 去掉终端控制序列（CSI 与 OSC）与回车。
    static func clean(_ text: String) -> String {
        var result = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if result.contains("\u{1B}") {
            result = result.replacingOccurrences(of: "\u{1B}\\][^\u{07}\u{1B}]*(\u{07}|\u{1B}\\\\)", with: "", options: .regularExpression)
            result = result.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
        }
        return result
    }

    static func prompt(in text: String) -> SteamDownloaderEvent? {
        let trimmed = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard trimmed.hasSuffix(":") else { return nil }
        if trimmed.hasPrefix("enter account password for") { return .passwordPrompt }
        if trimmed.contains("2-factor auth code") || trimmed.contains("2 factor auth code") {
            return .guardCodePrompt(.twoFactor)
        }
        if trimmed.contains("auth code sent to the email") || trimmed.contains("authentication code sent to your email") {
            return .guardCodePrompt(.email)
        }
        return nil
    }

    static func events(inLine rawLine: String) -> [SteamDownloaderEvent] {
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return [] }
        if let prompt = prompt(in: line) { return [prompt] }
        let lower = line.lowercased()

        if let fraction = progress(in: line) { return [.progress(fraction)] }
        if lower.contains("use the steam mobile app to confirm your sign in") {
            return [.mobileConfirmationRequested]
        }
        if lower.contains("previous 2-factor auth code you have provided is incorrect") {
            return [.guardCodeRejected]
        }
        if lower.hasPrefix("success! next time you can login with -username "),
           let name = line.dropFirst("Success! Next time you can login with -username ".count)
            .split(separator: " ").first {
            return [.accountName(String(name))]
        }
        if lower.hasPrefix("got "), lower.hasSuffix("licenses for account!") {
            return [.loginSucceeded]
        }
        if lower.hasPrefix("access token was rejected") {
            return [.loginFailed(.passwordRequired)]
        }
        if lower.hasPrefix("failed to authenticate with steam:") {
            let reason = String(line.dropFirst("Failed to authenticate with Steam:".count)).trimmingCharacters(in: .whitespaces)
            return [.loginFailed(loginFailure(reason))]
        }
        if lower.hasPrefix("unable to login to steam3:") {
            let reason = String(line.dropFirst("Unable to login to Steam3:".count)).trimmingCharacters(in: .whitespaces)
            return [.loginFailed(loginFailure(reason))]
        }
        if lower.hasPrefix("could not connect to steam") {
            return [.loginFailed(.noConnection)]
        }
        if lower.contains("is not available from this account") {
            return [.noLicense]
        }
        if lower.hasPrefix("download failed to due to an unhandled exception:") || lower.hasPrefix("download failed due to an unhandled exception:") {
            let reason = line.components(separatedBy: "exception:").dropFirst().joined(separator: "exception:")
            return [.downloadFailed(reason.trimmingCharacters(in: .whitespaces))]
        }
        if lower.hasPrefix("unable to locate manifest id for published file")
            || (lower.hasPrefix("published file") && lower.contains("unsupported file type"))
            || lower.hasPrefix("couldn't find any depots to download")
            || lower.hasPrefix("unable to download manifest")
            || lower.hasPrefix("failed to find any server with chunk")
            || (lower.hasPrefix("encountered") && lower.contains("aborting"))
            || lower.hasPrefix("error: unable to create install directories") {
            return [.downloadFailed(line)]
        }
        return []
    }

    /// `Authentication failed with result InvalidPassword`、`ServiceUnavailable` 等：按 Steam 的结果代码分类。
    static func loginFailure(_ reason: String) -> SteamLoginFailure {
        let lower = reason.lowercased().replacingOccurrences(of: " ", with: "")
        if lower.contains("invalidpassword") { return .invalidPassword }
        if lower.contains("ratelimit") || lower.contains("throttle") { return .rateLimited }
        if lower.contains("twofactorcodemismatch") || lower.contains("invalidloginauthcode") || lower.contains("authcode") {
            return .invalidGuardCode
        }
        if lower.contains("expired") || lower.contains("revoked") || lower.contains("invalidsignature") {
            return .passwordRequired
        }
        if lower.contains("serviceunavailable") || lower.contains("timeout") || lower.contains("timedout") || lower.contains("tryanothercm")
            || lower.contains("noconnection") || lower.contains("connectfailed") {
            return .noConnection
        }
        return .other(reason)
    }

    /// `  12.34% /path/to/file`：DepotDownloader 下载每个文件后报告的总进度。
    static func progress(in line: String) -> Double? {
        guard let percent = line.firstIndex(of: "%") else { return nil }
        let number = line[..<percent].trimmingCharacters(in: .whitespaces)
        guard !number.isEmpty, number.allSatisfy({ $0.isNumber || $0 == "." }), let value = Double(number) else { return nil }
        let rest = line[line.index(after: percent)...]
        guard rest.first == " " || rest.isEmpty else { return nil }
        return min(1, max(0, value / 100))
    }
}
