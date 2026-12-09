import Foundation
import XCTest
@testable import Kinetic

/// 假的 DepotDownloader 进程：记录参数与写入标准输入的内容，由测试脚本输出文字、结束进程。
@MainActor
final class FakeSteamDownloaderProcess: SteamDownloaderProcess {
    var onOutput: (@MainActor (String) -> Void)?
    var onExit: (@MainActor (Int32) -> Void)?
    let arguments: [String]
    private(set) var written: [String] = []
    private(set) var started = false
    private(set) var terminated = false
    private var exited = false
    /// 进程启动后执行。
    var script: (@MainActor (FakeSteamDownloaderProcess) -> Void)?
    /// 每次写入标准输入后执行。
    var onWrite: (@MainActor (FakeSteamDownloaderProcess, String) -> Void)?

    init(arguments: [String]) { self.arguments = arguments }

    /// `-pubfile <编号>` 下载的创意工坊编号。
    var pubfileID: String? {
        arguments.firstIndex(of: "-pubfile").flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
    }

    /// `-dir <目录>`。
    var directory: URL? {
        arguments.firstIndex(of: "-dir").flatMap { $0 + 1 < arguments.count ? URL(fileURLWithPath: arguments[$0 + 1]) : nil }
    }

    func start() throws {
        started = true
        let script = script
        DispatchQueue.main.async { script?(self) }
    }

    func writeLine(_ line: String) {
        written.append(line)
        onWrite?(self, line)
    }

    func terminate() {
        guard !terminated else { return }
        terminated = true
        DispatchQueue.main.async { self.finish(143) }
    }

    func emit(_ text: String) { onOutput?(text) }

    func finish(_ status: Int32) {
        guard !exited else { return }
        exited = true
        onExit?(status)
    }
}

@MainActor
final class FakeSteamDownloader {
    var processes: [FakeSteamDownloaderProcess] = []
    /// 按启动顺序为每个进程配置脚本。
    var configure: (FakeSteamDownloaderProcess) -> Void = { $0.script = { $0.finish(0) } }

    var factory: SteamDownloaderProcessFactory {
        { [unowned self] _, arguments in
            let process = FakeSteamDownloaderProcess(arguments: arguments)
            self.processes.append(process)
            self.configure(process)
            return process
        }
    }
}

/// 测试用：一个看起来已经安装好的 DepotDownloader（程序与版本号都在，但不会真的运行）。
@MainActor
func makeInstalledSteamDownloader(at root: URL) -> SteamDownloaderInstallation {
    let installation = SteamDownloaderInstallation(rootURL: root)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: installation.executableURL.path, contents: Data("#!/bin/sh\n".utf8),
                                   attributes: [.posixPermissions: 0o755])
    try? Data(SteamHelperConstants.downloaderVersion.utf8).write(to: installation.versionURL)
    return installation
}

@MainActor
func waitForSteam(timeout: TimeInterval = 10, _ predicate: () -> Bool) async throws {
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    while !predicate() {
        guard ProcessInfo.processInfo.systemUptime < deadline else {
            XCTFail("Timed out")
            throw CancellationError()
        }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
}

/// 1.0 Module 9 — Steam Acquisition Core：DepotDownloader 输出解析、登录（密码、Steam 令牌、扫码）、安装、退出登录。
final class SteamDownloaderTests: XCTestCase {
    private var temporaryRoots: [URL] = []
    private var suites: [String] = []

    override func tearDown() {
        for root in temporaryRoots { try? FileManager.default.removeItem(at: root) }
        for suite in suites { UserDefaults().removePersistentDomain(forName: suite) }
        super.tearDown()
    }

    private func makeRoot() -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("KineticSteam-\(UUID().uuidString)",
                                                                                  isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        temporaryRoots.append(root)
        return root
    }

    private func makeDefaults() -> UserDefaults {
        let name = "KineticSteamTests-\(UUID().uuidString)"
        suites.append(name)
        return UserDefaults(suiteName: name)!
    }

    @MainActor
    private func makeService(installed: Bool = true, fake: FakeSteamDownloader,
                             defaults: UserDefaults? = nil,
                             installer: @escaping SteamDownloaderInstaller = { _ in throw URLError(.notConnectedToInternet) })
    -> (SteamAcquisitionService, WallpaperLibrary) {
        let root = makeRoot()
        let folder = root.appendingPathComponent("DepotDownloader", isDirectory: true)
        let installation = installed ? makeInstalledSteamDownloader(at: folder) : SteamDownloaderInstallation(rootURL: folder)
        let library = WallpaperLibrary(storage: LibraryStorageLocation(rootURL: root.appendingPathComponent("Library")))
        let service = SteamAcquisitionService(installation: installation, library: library,
                                              defaults: defaults ?? makeDefaults(),
                                              makeProcess: fake.factory, installer: installer)
        service.progressInterval = 0.02
        return (service, library)
    }

    /// QRCoder 的逐行字符画：每个模块两个字符（`██` 或两个空格），含静区。
    private static func qrArt(_ rows: [String]) -> String {
        rows.map { row in row.map { $0 == "#" ? "\u{2588}\u{2588}" : "  " }.joined() }.joined(separator: "\n") + "\n"
    }

    private static let qrRows = ["#####", "#...#", "#.#.#", "#...#", "#####"]

    /// DepotDownloader 的 `account.config`：DEFLATE 压缩的 protobuf，字段 4 是「账户名称 → 登录令牌」。
    private static func accountConfig(_ accounts: [(String, String)]) throws -> Data {
        func lengthDelimited(_ field: UInt8, _ payload: [UInt8]) -> [UInt8] {
            precondition(payload.count < 128)
            return [field << 3 | 2, UInt8(payload.count)] + payload
        }
        var bytes: [UInt8] = [2 << 3 | 0, 7] // 其他字段（这里是一个 varint），读取时应跳过。
        for (name, token) in accounts {
            bytes += lengthDelimited(4, lengthDelimited(1, Array(name.utf8)) + lengthDelimited(2, Array(token.utf8)))
        }
        return try (Data(bytes) as NSData).compressed(using: .zlib) as Data
    }

    // MARK: - 输出解析

    func testParserRecognisesDepotDownloaderOutputInArbitraryChunks() {
        var parser = DepotDownloaderOutputParser()
        var events: [SteamDownloaderEvent] = []
        let output = "\u{1B}]0;DepotDownloader\u{07}Connecting to Steam3... Done!\r\nLogging 'wu' into Steam3...\n"
            + "Enter account password for \"wu\": "
        for chunk in output.map(String.init) { events += parser.consume(chunk) }
        XCTAssertEqual(events, [.passwordPrompt], "Prompts without a newline are recognised once")

        XCTAssertEqual(parser.consume("\nSTEAM GUARD! Please enter your 2-factor auth code from your authenticator app: "),
                       [.guardCodePrompt(.twoFactor)])
        XCTAssertEqual(parser.consume("\nThe previous 2-factor auth code you have provided is incorrect.\n"),
                       [.guardCodeRejected])
        XCTAssertEqual(parser.consume("STEAM GUARD! Please enter the auth code sent to the email at w***@example.com: "),
                       [.guardCodePrompt(.email)])
        XCTAssertEqual(parser.consume("\nSTEAM GUARD! Use the Steam Mobile App to confirm your sign in...\n"),
                       [.mobileConfirmationRequested])
        XCTAssertEqual(parser.consume("Done!\nGot 12 licenses for account!\n"), [.loginSucceeded])

        XCTAssertEqual(parser.consume("Failed to authenticate with Steam: Authentication failed with result InvalidPassword\n"),
                       [.loginFailed(.invalidPassword)])
        XCTAssertEqual(parser.consume("Failed to authenticate with Steam: RateLimitExceeded\n"), [.loginFailed(.rateLimited)])
        XCTAssertEqual(parser.consume("Unable to login to Steam3: TwoFactorCodeMismatch\n"), [.loginFailed(.invalidGuardCode)])
        XCTAssertEqual(parser.consume("Access token was rejected (AccessDenied).\n"), [.loginFailed(.passwordRequired)])
        XCTAssertEqual(parser.consume("Unable to login to Steam3: ServiceUnavailable\n"), [.loginFailed(.noConnection)])
        XCTAssertEqual(parser.consume("Could not connect to Steam after 10 tries\n"), [.loginFailed(.noConnection)])
        XCTAssertEqual(parser.consume("Unable to login to Steam3: Banned\n"), [.loginFailed(.other("Banned"))])

        XCTAssertEqual(parser.consume("App 431960 (Wallpaper Engine) is not available from this account.\n"), [.noLicense])
        XCTAssertEqual(parser.consume(" 12.34% assets/a b.png\n100.00% project.json\n"), [.progress(12.34 / 100), .progress(1)])
        XCTAssertEqual(parser.consume("Download failed to due to an unhandled exception: Connection reset\n"),
                       [.downloadFailed("Connection reset")])
        XCTAssertEqual(parser.consume("Success! Next time you can login with -username wu -remember-password instead of -qr.\n"),
                       [.accountName("wu")])
        // 其余输出（例如完成时的统计）不产生事件。
        XCTAssertEqual(parser.consume("Total downloaded: 33 bytes (33 bytes uncompressed) from 1 depots\n"), [])
        XCTAssertEqual(parser.finish(), [])
    }

    func testParserReassemblesTheQRCodeAndItsReplacements() throws {
        var parser = DepotDownloaderOutputParser()
        let art = Self.qrArt(Self.qrRows)
        var events: [SteamDownloaderEvent] = []
        // 字符画按字节切开也能还原。
        for chunk in ("Logging in with QR code...\nUse the Steam Mobile App to sign in with this QR code:\n" + art).map(String.init) {
            events += parser.consume(chunk)
        }
        guard case .qrCode(let code) = try XCTUnwrap(events.first), events.count == 1 else {
            return XCTFail("Expected one QR code, got \(events)")
        }
        XCTAssertEqual(code.size, 5)
        XCTAssertTrue(code.isDark(row: 0, column: 0))
        XCTAssertFalse(code.isDark(row: 1, column: 1))
        XCTAssertTrue(code.isDark(row: 2, column: 2))
        XCTAssertFalse(code.isDark(row: 9, column: 9), "Outside the code is light")

        // Steam 更换二维码；说明与字符画之间有空行也能识别。
        let changed = parser.consume("\nThe QR code has changed:\n\n" + Self.qrArt(["##.", "#.#", ".##"]))
        guard case .qrCode(let next) = try XCTUnwrap(changed.first) else { return XCTFail("\(changed)") }
        XCTAssertEqual(next.size, 3)
        XCTAssertNotEqual(next, code)

        // 不完整的字符画不会变成二维码，之后的输出照常识别。
        XCTAssertEqual(parser.consume("Use the Steam Mobile App to sign in with this QR code:\n\u{2588}\u{2588}  \nGot 1 licenses for account!\n"),
                       [.loginSucceeded])
        XCTAssertNil(SteamQRCode(lines: ["\u{2588}\u{2588}", "  "]), "Codes must be square")
        XCTAssertNotNil(SteamQRSignInPanel.image(for: code))
    }

    func testUTF8ChunkDecoderKeepsCharactersSplitBetweenReads() {
        var decoder = UTF8ChunkDecoder()
        let bytes = Array("a█b你".utf8)
        var text = ""
        for byte in bytes { text += decoder.decode(Data([byte])) }
        XCTAssertEqual(text, "a█b你")
        XCTAssertEqual(decoder.decode(Data()), "")
    }

    func testAccountStoreReadsOnlyAccountNames() throws {
        let data = try Self.accountConfig([("wu", "eyJ.refresh.token"), ("second", "t")])
        XCTAssertEqual(DepotDownloaderAccountStore.accountNames(in: data), ["wu", "second"])
        XCTAssertEqual(DepotDownloaderAccountStore.accountNames(in: Data("not deflate".utf8)), [])
        XCTAssertEqual(DepotDownloaderAccountStore.accountNames(in: try Self.accountConfig([])), [])
    }

    // MARK: - 登录

    @MainActor
    func testSignInAnswersPromptsAndNeverStoresThePassword() async throws {
        let fake = FakeSteamDownloader()
        fake.configure = { process in
            process.script = { $0.emit("Connecting to Steam3... Done!\nLogging 'wu' into Steam3...\nEnter account password for \"wu\": ") }
            process.onWrite = { process, _ in
                if process.written.count == 1 {
                    process.emit("\nSTEAM GUARD! Please enter the auth code sent to the email at w***@example.com: ")
                } else {
                    process.emit("\nDone!\nGot 3 licenses for account!\nUsing app branch: public.\n")
                }
            }
        }
        let defaults = makeDefaults()
        let (service, _) = makeService(fake: fake, defaults: defaults)
        XCTAssertEqual(service.signInState, .signedOut)
        // 旧的登录令牌在登录前删除（一次只登录一个账号）。
        try FileManager.default.createDirectory(at: service.installation.credentialsURL, withIntermediateDirectories: true)

        let signIn = Task { await service.signIn(username: " wu ", password: "hunter2") }
        try await waitForSteam { service.signInState == .needsGuardCode(.email) }
        service.submitGuardCode(" ABCDE ")
        await signIn.value

        XCTAssertEqual(service.signInState, .signedIn)
        XCTAssertEqual(service.username, "wu")
        XCTAssertEqual(defaults.string(forKey: SteamAcquisitionService.usernameKey), "wu")
        let process = try XCTUnwrap(fake.processes.last)
        XCTAssertEqual(process.written, ["hunter2", "ABCDE"], "Password and code go to DepotDownloader's input")
        XCTAssertEqual(process.arguments, ["-username", "wu", "-remember-password", "-app", "431960", "-os", "windows",
                                           "-manifest-only", "-dir", service.installation.workURL.path])
        XCTAssertTrue(process.terminated, "Kinetic stops DepotDownloader as soon as the sign-in is saved")
        XCTAssertFalse(process.arguments.contains("hunter2"), "The password is never a command-line argument")
        XCTAssertFalse(FileManager.default.fileExists(atPath: service.installation.credentialsURL.path))
        let stored = defaults.dictionaryRepresentation().values.map { "\($0)" }.joined()
        XCTAssertFalse(stored.contains("hunter2"), "The password is never saved")
        XCTAssertFalse(stored.contains("ABCDE"), "The Steam Guard code is never saved")

        // 重新创建服务：记住的是用户名，不是密码。
        let reopened = SteamAcquisitionService(installation: service.installation,
                                               library: WallpaperLibrary(storage: LibraryStorageLocation(rootURL: makeRoot())),
                                               defaults: defaults, makeProcess: fake.factory)
        XCTAssertEqual(reopened.signInState, .signedIn)
        XCTAssertEqual(reopened.username, "wu")
    }

    @MainActor
    func testAnIncorrectGuardCodeCanBeTypedAgain() async throws {
        let fake = FakeSteamDownloader()
        let prompt = "STEAM GUARD! Please enter your 2-factor auth code from your authenticator app: "
        fake.configure = { process in
            process.script = { $0.emit("Enter account password for \"wu\": ") }
            process.onWrite = { process, _ in
                switch process.written.count {
                case 1: process.emit("\n" + prompt)
                case 2: process.emit("\nThe previous 2-factor auth code you have provided is incorrect.\n" + prompt)
                default: process.emit("\nGot 1 licenses for account!\n")
                }
            }
        }
        let (service, _) = makeService(fake: fake)
        let signIn = Task { await service.signIn(username: "wu", password: "pw") }
        try await waitForSteam { service.signInState == .needsGuardCode(.twoFactor) }
        service.submitGuardCode("WRONG")
        try await waitForSteam { service.guardCodeRejected && service.signInState == .needsGuardCode(.twoFactor) }
        service.submitGuardCode("RIGHT")
        await signIn.value
        XCTAssertEqual(service.signInState, .signedIn)
        XCTAssertFalse(service.guardCodeRejected)
        XCTAssertEqual(try XCTUnwrap(fake.processes.last).written, ["pw", "WRONG", "RIGHT"])
    }

    @MainActor
    func testSignInFailuresAreReportedAndNothingIsRemembered() async throws {
        let fake = FakeSteamDownloader()
        fake.configure = { process in
            process.script = { $0.emit("Enter account password for \"wu\": ") }
            process.onWrite = { process, _ in
                process.emit("\nFailed to authenticate with Steam: Authentication failed with result InvalidPassword\n")
            }
        }
        let defaults = makeDefaults()
        let (service, _) = makeService(fake: fake, defaults: defaults)
        await service.signIn(username: "wu", password: "wrong")
        XCTAssertEqual(service.signInState, .failed(.invalidPassword))
        XCTAssertNil(service.username)
        XCTAssertNil(defaults.string(forKey: SteamAcquisitionService.usernameKey))
        XCTAssertTrue(try XCTUnwrap(fake.processes.last).terminated)
        XCTAssertEqual(SteamLoginFailure.describe(.invalidPassword), "用户名或密码不正确。")

        // 第二次要求密码同样说明密码错误；密码只交出一次。
        fake.configure = { process in
            process.script = { $0.emit("Enter account password for \"wu\": ") }
            process.onWrite = { process, _ in process.emit("\nEnter account password for \"wu\": ") }
        }
        await service.signIn(username: "wu", password: "again")
        XCTAssertEqual(service.signInState, .failed(.invalidPassword))
        XCTAssertEqual(try XCTUnwrap(fake.processes.last).written, ["again"])

        // 手机确认可以取消。
        fake.configure = { process in
            process.script = { $0.emit("Enter account password for \"wu\": ") }
            process.onWrite = { process, _ in process.emit("\nSTEAM GUARD! Use the Steam Mobile App to confirm your sign in...\n") }
        }
        let signIn = Task { await service.signIn(username: "wu", password: "pw") }
        try await waitForSteam { service.signInState == .waitingForMobileConfirmation }
        service.cancelSignIn()
        await signIn.value
        XCTAssertEqual(service.signInState, .signedOut)
        XCTAssertNil(defaults.string(forKey: SteamAcquisitionService.usernameKey))
    }

    // MARK: - 扫码登录

    @MainActor
    func testQRSignInShowsTheCodeAndSignsInWithTheScannedAccount() async throws {
        let fake = FakeSteamDownloader()
        let art = Self.qrArt(Self.qrRows)
        var scanned: (@MainActor () -> Void)?
        fake.configure = { process in
            process.script = { process in
                process.emit("Logging in with QR code...\nUse the Steam Mobile App to sign in with this QR code:\n" + art)
                scanned = {
                    process.emit("Success! Next time you can login with -username wu_steam -remember-password instead of -qr.\n")
                    process.emit("Logging 'wu_steam' into Steam3...\nDone!\nGot 4 licenses for account!\n")
                }
            }
        }
        let defaults = makeDefaults()
        let (service, _) = makeService(fake: fake, defaults: defaults)
        let qr = Task { await service.startQRSignIn() }
        try await waitForSteam { if case .showing = service.qrSignIn { return true } else { return false } }
        if case .showing(let code) = service.qrSignIn { XCTAssertEqual(code.size, 5) }
        XCTAssertEqual(service.signInState, .signedOut, "Showing the code does not change the account panel")
        let process = try XCTUnwrap(fake.processes.last)
        XCTAssertEqual(process.arguments, ["-qr", "-remember-password", "-app", "431960", "-os", "windows",
                                           "-manifest-only", "-dir", service.installation.workURL.path])

        try XCTUnwrap(scanned)()
        await qr.value
        XCTAssertEqual(service.signInState, .signedIn)
        XCTAssertEqual(service.username, "wu_steam")
        XCTAssertEqual(defaults.string(forKey: SteamAcquisitionService.usernameKey), "wu_steam")
        XCTAssertEqual(service.qrSignIn, .idle)
        XCTAssertTrue(process.terminated)
        XCTAssertTrue(process.written.isEmpty, "Nothing is typed for a QR sign-in")

        // 已登录时不再显示二维码。
        await service.startQRSignIn()
        XCTAssertEqual(fake.processes.count, 1)
    }

    @MainActor
    func testQRSignInReadsTheAccountNameFromTheSavedSignIn() async throws {
        let fake = FakeSteamDownloader()
        let (service, _) = makeService(fake: fake)
        let config = try Self.accountConfig([("from_token", "eyJ.token")])
        fake.configure = { [unowned service] process in
            process.script = { process in
                // DepotDownloader 只在 Steam 发来新的令牌数据时打印账户名称；否则从保存的登录读取。
                let folder = service.installation.credentialsURL
                    .appendingPathComponent("abc/def/Url.xyz/AssemFiles", isDirectory: true)
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try? config.write(to: folder.appendingPathComponent("account.config"))
                process.emit("Got 1 licenses for account!\n")
            }
        }
        await service.startQRSignIn()
        XCTAssertEqual(service.signInState, .signedIn)
        XCTAssertEqual(service.username, "from_token")
    }

    @MainActor
    func testQRSignInFailuresOfferARefreshAndStoppingEndsTheSession() async throws {
        let fake = FakeSteamDownloader()
        fake.configure = { process in
            process.script = { $0.emit("Failed to authenticate with Steam: The operation has timed out\n") }
        }
        let (service, _) = makeService(fake: fake)
        await service.startQRSignIn()
        XCTAssertEqual(service.qrSignIn, .failed(SteamLoginFailure.describe(.noConnection)))
        XCTAssertEqual(service.signInState, .signedOut)

        // 界面消失时结束等待扫码的进程，不留下任何状态。
        fake.configure = { process in
            process.script = { $0.emit("Use the Steam Mobile App to sign in with this QR code:\n" + Self.qrArt(Self.qrRows)) }
        }
        let waiting = Task { await service.startQRSignIn() }
        try await waitForSteam { if case .showing = service.qrSignIn { return true } else { return false } }
        service.stopQRSignIn()
        await waiting.value
        XCTAssertEqual(service.qrSignIn, .idle)
        XCTAssertTrue(try XCTUnwrap(fake.processes.last).terminated)

        // 改用密码登录会先结束二维码。
        let again = Task { await service.startQRSignIn() }
        try await waitForSteam { if case .showing = service.qrSignIn { return true } else { return false } }
        let qrProcess = try XCTUnwrap(fake.processes.last)
        fake.configure = { process in
            process.script = { $0.emit("Enter account password for \"wu\": ") }
            process.onWrite = { process, _ in process.emit("\nGot 1 licenses for account!\n") }
        }
        await service.signIn(username: "wu", password: "pw")
        await again.value
        XCTAssertTrue(qrProcess.terminated)
        XCTAssertEqual(service.signInState, .signedIn)
        XCTAssertEqual(service.qrSignIn, .idle)
    }

    /// DepotDownloader 的输入提示没有换行：小助手在伪终端中运行它，提示立即送达、回显关闭。
    func testTerminalDeliversPromptsWithoutNewlineAndDoesNotEchoInput() throws {
        let queue = DispatchQueue(label: "terminal-test")
        let terminal: SteamTerminalProcess
        do {
            // awk 用 stdio 缓冲输出：通过管道时这个没有换行的提示要等进程结束才出现。
            terminal = try SteamTerminalProcess(executable: URL(fileURLWithPath: "/usr/bin/awk"),
                arguments: ["BEGIN { printf \"Enter account password for \\\"wu\\\": \" } { print \"got:\" $0; exit }"],
                directory: FileManager.default.temporaryDirectory, environment: [:], queue: queue)
        } catch {
            throw XCTSkip("Pseudo-terminals are not available to this test host: \(error)")
        }
        XCTAssertTrue(terminal.isEchoDisabled, "echo is switched off before DepotDownloader starts")
        let output = NSMutableString()
        let prompted = expectation(description: "prompt arrives before any input")
        let exited = expectation(description: "exit")
        var promptSeen = false
        terminal.onOutput = { [unowned terminal] data in
            output.append(String(decoding: data, as: UTF8.self))
            if !promptSeen, output.contains("password for") {
                promptSeen = true
                prompted.fulfill()
                terminal.writeLine("hunter2")
            }
        }
        var status: Int32 = -1
        terminal.onExit = { status = $0; exited.fulfill() }
        do { try terminal.start() } catch { throw XCTSkip("Cannot launch awk here: \(error)") }
        wait(for: [prompted, exited], timeout: 10, enforceOrder: true)
        let text = output as String
        XCTAssertEqual(status, 0)
        XCTAssertTrue(text.contains("got:hunter2"), text)
        XCTAssertEqual(text.components(separatedBy: "hunter2").count - 1, 1, "The input is not echoed: \(text)")
    }

    @MainActor
    func testSignOutForgetsTheAccountAndTheSavedSignIn() throws {
        let fake = FakeSteamDownloader()
        let defaults = makeDefaults()
        defaults.set("wu", forKey: SteamAcquisitionService.usernameKey)
        let (service, _) = makeService(fake: fake, defaults: defaults)
        XCTAssertTrue(service.isSignedIn)
        let credentials = service.installation.credentialsURL.appendingPathComponent("a/b/AssemFiles", isDirectory: true)
        try FileManager.default.createDirectory(at: credentials, withIntermediateDirectories: true)
        try Self.accountConfig([("wu", "token")]).write(to: credentials.appendingPathComponent("account.config"))
        XCTAssertEqual(service.installation.storedAccountNames(), ["wu"])
        let other = service.installation.homeURL.appendingPathComponent("other.txt")
        FileManager.default.createFile(atPath: other.path, contents: Data("x".utf8))

        service.signOut()
        XCTAssertEqual(service.signInState, .signedOut)
        XCTAssertNil(service.username)
        XCTAssertNil(defaults.string(forKey: SteamAcquisitionService.usernameKey))
        XCTAssertFalse(FileManager.default.fileExists(atPath: service.installation.credentialsURL.path))
        XCTAssertEqual(service.installation.storedAccountNames(), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path), "Only the saved sign-in is removed")
        XCTAssertTrue(service.installation.isInstalled, "DepotDownloader itself stays installed")
    }

    // MARK: - 安装

    @MainActor
    func testInstallExtractsThePinnedReleaseAndChecksThatItRuns() async throws {
        // 用一个假的发布包模拟 SteamRE 的 DepotDownloader-macos-*.zip。
        let source = makeRoot()
        FileManager.default.createFile(atPath: source.appendingPathComponent("DepotDownloader").path,
                                       contents: Data("#!/bin/sh\n".utf8))
        FileManager.default.createFile(atPath: source.appendingPathComponent("LICENSE").path,
                                       contents: Data("GNU GENERAL PUBLIC LICENSE Version 2".utf8))
        let archive = makeRoot().appendingPathComponent("DepotDownloader-macos-arm64.zip")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", source.path, archive.path]
        try ditto.run()
        ditto.waitUntilExit()
        XCTAssertEqual(ditto.terminationStatus, 0)
        XCTAssertEqual(try DepotDownloaderArchive.sha256(of: archive).count, 64)

        let fake = FakeSteamDownloader()
        fake.configure = { process in process.script = { $0.emit("DepotDownloader v3.4.0\n"); $0.finish(0) } }
        // 正式环境由 Steam 小助手下载发布包、校验 SHA-256 并用同一个 DepotDownloaderArchive 解压；这里用本地文件代替下载。
        let (service, _) = makeService(installed: false, fake: fake, installer: { installation in
            try DepotDownloaderArchive.extract(archive: archive, into: installation.rootURL,
                                               version: SteamHelperConstants.downloaderVersion)
        })
        XCTAssertEqual(service.installState, .notInstalled)
        let installed = await service.install()
        XCTAssertTrue(installed)
        XCTAssertEqual(service.installState, .installed)
        XCTAssertTrue(service.installation.isInstalled)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: service.installation.executableURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: service.installation.rootURL.appendingPathComponent("LICENSE").path),
                      "The GPL licence text stays next to the program")
        XCTAssertEqual(fake.processes.map(\.arguments), [["-V"]], "Kinetic checks once that the program runs")

        // 固定版本的官方发布包，Apple 芯片用原生版本。
        let arm = SteamHelperConstants.downloaderPackage(appleSilicon: true)
        let intel = SteamHelperConstants.downloaderPackage(appleSilicon: false)
        XCTAssertEqual(arm.url.host, "github.com")
        XCTAssertTrue(arm.url.path.hasPrefix("/SteamRE/DepotDownloader/releases/download/DepotDownloader_3.4.0/"))
        XCTAssertTrue(arm.url.lastPathComponent.hasSuffix("macos-arm64.zip"))
        XCTAssertTrue(intel.url.lastPathComponent.hasSuffix("macos-x64.zip"))
        XCTAssertEqual(Set([arm.sha256.count, intel.sha256.count]), [64])
        XCTAssertEqual(SteamHelperConstants.serviceName, "com.kinetic.app.SteamHelper")
        XCTAssertTrue(SteamHelperConstants.downloaderRootURL().path.hasSuffix("/Library/Application Support/Kinetic Steam/DepotDownloader"))
        XCTAssertFalse(SteamHelperConstants.downloaderRootURL().path.contains("/Library/Containers/"),
                       "The helper and the sandboxed app share a folder outside the container")

        // 另一个版本视为未安装（升级时重新下载）。
        try Data("3.3.0".utf8).write(to: service.installation.versionURL)
        XCTAssertFalse(service.installation.isInstalled)

        // 下载失败不会留下半安装的状态。
        let offlineFake = FakeSteamDownloader()
        let (offline, _) = makeService(installed: false, fake: offlineFake)
        let offlineInstalled = await offline.install()
        XCTAssertFalse(offlineInstalled)
        XCTAssertFalse(offline.installation.isInstalled)
        if case .failed = offline.installState {} else { XCTFail("Expected a failure state") }

        // 能下载但运行失败时报告原因。
        let broken = FakeSteamDownloader()
        broken.configure = { process in process.script = { $0.emit("Killed: 9\n"); $0.finish(137) } }
        let (failing, _) = makeService(installed: false, fake: broken, installer: { installation in
            try DepotDownloaderArchive.extract(archive: archive, into: installation.rootURL,
                                               version: SteamHelperConstants.downloaderVersion)
        })
        let failed = await failing.install()
        XCTAssertFalse(failed)
        guard case .failed(let reason) = failing.installState else { return XCTFail("Expected a failure state") }
        XCTAssertTrue(reason.contains("137"), reason)
        withExtendedLifetime(offlineFake) {}
    }

    @MainActor
    func testConcurrentInstallsShareOneDownload() async throws {
        var installs = 0
        // 工厂只弱持有（unowned）这个假下载器，所以测试要一直持有它，直到安装跑完 -V。
        let fake = FakeSteamDownloader()
        let (service, _) = makeService(installed: false, fake: fake, installer: { installation in
            installs += 1
            try await Task.sleep(nanoseconds: 50_000_000)
            _ = makeInstalledSteamDownloader(at: installation.rootURL)
        })
        async let first = service.install()
        async let second = service.install()
        let results = await [first, second]
        XCTAssertEqual(results, [true, true])
        XCTAssertEqual(installs, 1)
        XCTAssertEqual(fake.processes.count, 1, "Both callers wait for the same install and its single version check")
    }
}
