import Combine
import Foundation

enum SteamAcquisitionError: LocalizedError, Equatable {
    /// 下载工具（DepotDownloader）无法安装或运行。
    case downloaderUnavailable(String)
    /// 没有登录，或保存的登录已失效，需要在设置中重新登录。
    case signInRequired
    /// Steam 拒绝下载：这个账号没有 Wallpaper Engine。
    case noLicense
    case network
    case downloadFailed(String)
    case invalidPackage(String)
    case importFailed(String)
    /// 已在本地资料库（规格 10：双击不重复下载）。
    case alreadyInLibrary(Wallpaper.ID)
    case alreadyInProgress

    var errorDescription: String? {
        switch self {
        case .downloaderUnavailable(let reason): return reason
        case .signInRequired: return NSLocalizedString("steam.error.signInRequired", comment: "")
        case .noLicense: return NSLocalizedString("steam.error.noLicense", comment: "")
        case .network: return NSLocalizedString("steam.error.network", comment: "")
        case .downloadFailed(let reason):
            return String(format: NSLocalizedString("steam.error.download", comment: ""), reason)
        case .invalidPackage(let reason), .importFailed(let reason): return reason
        case .alreadyInLibrary: return NSLocalizedString("steam.store.inLibrary", comment: "")
        case .alreadyInProgress: return NSLocalizedString("steam.error.inProgress", comment: "")
        }
    }
}

/// Kinetic 1.0 Module 9 — Steam Acquisition Core（规格 37：Downloader / Login / Guard / Download / Verify / Import Local）。
///
/// - 下载工具（用户决定 2026-12-09）：DepotDownloader，替换原来的 SteamCMD。第一次使用时由 Steam 小助手下载固定版本的
///   官方发布包到 Kinetic 自己的数据目录（`SteamDownloaderInstallation`）。
/// - 登录：账户名称 + 密码（需要时 Steam 令牌代码或在 Steam 手机应用中批准），或用 Steam 手机应用扫描二维码。
///   Kinetic 只保存账户名称；密码与令牌代码只通过标准输入交给 DepotDownloader，不保存、不写日志。
///   之后由 DepotDownloader 保存的登录令牌完成下载（`-remember-password`）。
/// - 下载：同一时间只运行一个 DepotDownloader；其余任务排队。
/// - 下载完成后校验 `project.json` 与内容，复制进本地资料库（`SteamWorkshopImporter`），再删除下载副本。
/// - 规格 11：下载 = 添加到本地资料库，绝不应用、不改变任何显示器。
@MainActor
final class SteamAcquisitionService: ObservableObject {
    enum InstallState: Equatable {
        case notInstalled
        case installing
        case installed
        case failed(String)
    }

    enum SignInState: Equatable {
        case signedOut
        case signingIn
        case needsGuardCode(SteamGuardKind)
        case waitingForMobileConfirmation
        case signedIn
        case failed(SteamLoginFailure)
    }

    /// 扫码登录（与账户名称登录并排显示，和 Steam 官方登录相同）。
    enum QRSignInState: Equatable {
        case idle
        /// 正在准备下载工具或连接 Steam。
        case preparing
        case showing(SteamQRCode)
        /// 已扫描，正在完成登录。
        case finishing
        case failed(String)
    }

    enum TaskPhase: Equatable {
        case queued
        case downloading(progress: Double?)
        case verifying
        case importing
        case finished(Wallpaper.ID)
        case failed(String)

        var isActive: Bool {
            switch self {
            case .queued, .downloading, .verifying, .importing: return true
            case .finished, .failed: return false
            }
        }
    }

    /// 登录的 Steam 账户名称（DepotDownloader 保存了它的登录令牌）。SteamCMD 时期用的是 `Kinetic.Steam.Username`，
    /// 那份登录对 DepotDownloader 无效，所以换了新键：升级后显示未登录，而不是显示已登录、下载时才失败。
    static let usernameKey = "Kinetic.Steam.Account"

    @Published private(set) var installState: InstallState
    @Published private(set) var signInState: SignInState
    @Published private(set) var qrSignIn: QRSignInState = .idle
    /// 上一次输入的 Steam 令牌代码不正确（DepotDownloader 会再次询问，不需要重新输入密码）。
    @Published private(set) var guardCodeRejected = false
    /// 最近一次成功登录的 Steam 用户名（登录失效后仍保留，方便重新登录）。
    @Published private(set) var username: String?
    /// 按创意工坊编号记录的下载任务状态（Module 14 / 15 的卡片据此显示进度）。
    @Published private(set) var tasks: [String: TaskPhase] = [:]
    /// Module 28：最近一次没能下载的 Scene 依赖项（创意工坊编号 → 原因）。壁纸照常入库，播放时报告缺少的依赖项。
    @Published private(set) var dependencyFailures: [String: String] = [:]
    /// Module 28.4：设置 › Steam「下载缺少的依赖项」的进度。
    @Published private(set) var dependencyDownload: DependencyDownloadPhase = .idle

    enum DependencyDownloadPhase: Equatable {
        case idle
        /// 已处理 `completed` 个（成功或失败），共 `total` 个。
        case downloading(completed: Int, total: Int)
    }

    /// 资料库中 Scene 壁纸缺少的创意工坊依赖项。
    struct MissingDependencies: Equatable {
        /// 去重后的编号（按资料库顺序）。
        var ids: [String] = []
        /// 因此无法播放的 Scene 壁纸数量。
        var wallpaperCount = 0
        var isEmpty: Bool { ids.isEmpty }
    }

    let installation: SteamDownloaderInstallation
    private let library: WallpaperLibrary
    private let makeProcess: SteamDownloaderProcessFactory
    private let installer: SteamDownloaderInstaller
    private let defaults: UserDefaults
    private let isInUse: @MainActor (Wallpaper.ID) -> Bool
    /// 进度条动画的更新间隔。
    var progressInterval: TimeInterval = SteamDownloadProgressCurve.updateInterval
    /// 进度条估时用的以往下载速度（只影响进度动画，不影响下载）。
    private var downloadPace: SteamDownloadPace { SteamDownloadPace(defaults: defaults) }

    private var signInProcess: SteamDownloaderProcess?
    /// 正在等待扫码的 DepotDownloader；`qrCancelled` 表示界面已不需要二维码。
    private var qrProcess: SteamDownloaderProcess?
    private var qrCancelled = false
    private var isRunningQR = false
    /// Module 28：正在下载 Wallpaper Engine 引擎素材的 DepotDownloader（用于取消）。
    private var engineAssetsProcess: SteamDownloaderProcess?
    private var isRunningDownloader = false
    private var installTask: Task<Bool, Never>?
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(installation: SteamDownloaderInstallation,
         library: WallpaperLibrary,
         defaults: UserDefaults = .standard,
         isInUse: @escaping @MainActor (Wallpaper.ID) -> Bool = { _ in false },
         makeProcess: @escaping SteamDownloaderProcessFactory = { XPCSteamDownloaderProcess(installation: $0, arguments: $1) },
         installer: @escaping SteamDownloaderInstaller = { try await SteamHelperClient.shared.install(into: $0.rootURL) }) {
        self.installation = installation
        self.library = library
        self.defaults = defaults
        self.isInUse = isInUse
        self.makeProcess = makeProcess
        self.installer = installer
        installState = installation.isInstalled ? .installed : .notInstalled
        let saved = defaults.string(forKey: Self.usernameKey)
        username = saved
        signInState = saved == nil ? .signedOut : .signedIn
    }

    var isSignedIn: Bool { signInState == .signedIn }

    // MARK: - 下载工具

    /// 下载并解压固定版本的 DepotDownloader（由 Steam 小助手完成并校验 SHA-256），然后确认它能运行。
    /// 已安装时只确认能运行；`reinstall` 为 true 时重新下载。正在安装时等待那一次的结果（例如二维码在准备时用户改用密码登录）。
    @discardableResult
    func install(reinstall: Bool = false) async -> Bool {
        if let installTask { return await installTask.value }
        let task = Task { await self.performInstall(reinstall: reinstall) }
        installTask = task
        let result = await task.value
        installTask = nil
        return result
    }

    private func performInstall(reinstall: Bool) async -> Bool {
        installState = .installing
        do {
            if reinstall || !installation.isInstalled {
                try await installer(installation)
            }
            await acquireDownloader()
            defer { releaseDownloader() }
            var lastLine = ""
            let status = try await run(["-V"], onLine: { lastLine = $0 }) { _, _ in false }
            guard status == 0 else { throw SteamDownloaderInstallError.launchFailed(Self.exitReason(status, lastLine: lastLine)) }
            installState = .installed
            return true
        } catch {
            installState = .failed(error.localizedDescription)
            return false
        }
    }

    /// 需要时先安装下载工具。失败时返回给用户看的原因。
    private func ensureInstalled() async -> String? {
        guard !installation.isInstalled || installState != .installed else { return nil }
        guard await install() else {
            if case .failed(let reason) = installState { return reason }
            return NSLocalizedString("steam.install.required", comment: "")
        }
        return nil
    }

    // MARK: - 登录

    /// 登录用的 DepotDownloader 参数：登录后只检查 Wallpaper Engine 的清单（`-manifest-only`，不下载内容），
    /// Kinetic 在登录成功后立即结束它。
    private func signInArguments(_ credentials: [String]) -> [String] {
        credentials + ["-remember-password", "-app", SteamWorkshop.wallpaperEngineAppID, "-os", "windows",
                       "-manifest-only", "-dir", installation.workURL.path]
    }

    /// 用账户名称与密码登录。密码只写给 DepotDownloader 的输入提示一次，随后丢弃。
    func signIn(username rawUsername: String, password: String) async {
        let username = rawUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !username.isEmpty, !password.isEmpty, signInProcess == nil else { return }
        stopQRSignIn()
        signInState = .signingIn
        guardCodeRejected = false
        if let reason = await ensureInstalled() {
            signInState = .failed(.other(reason))
            return
        }
        await acquireDownloader()
        defer { releaseDownloader() }
        // Kinetic 一次只登录一个账号：换账号或重新登录前先删除旧的登录令牌，DepotDownloader 才会询问密码。
        installation.removeCachedCredentials()

        let secret = SecretBox(password)
        var succeeded = false
        do {
            let status = try await run(signInArguments(["-username", username]),
                                       onStart: { [weak self] in self?.signInProcess = $0 }) { [weak self] event, process in
                guard let self else { return true }
                switch event {
                case .passwordPrompt:
                    // 第二次要求密码说明密码错误。
                    guard let password = secret.take() else {
                        self.signInState = .failed(.invalidPassword)
                        return true
                    }
                    process.writeLine(password)
                case .guardCodePrompt(let kind):
                    self.signInState = .needsGuardCode(kind)
                case .guardCodeRejected:
                    self.guardCodeRejected = true
                case .mobileConfirmationRequested:
                    self.signInState = .waitingForMobileConfirmation
                case .loginSucceeded:
                    succeeded = true
                    self.completeSignIn(username: username)
                    // 登录令牌已保存，不需要继续检查清单。
                    return true
                case .loginFailed(let failure):
                    self.signInState = .failed(failure)
                    return true
                case .qrCode, .accountName, .noLicense, .progress, .downloadFailed:
                    break
                }
                return false
            }
            if !succeeded, signInState == .signingIn || signInState.isWaitingForUser {
                signInState = .failed(.other(String(format: NSLocalizedString("steam.exitCode", comment: ""), status)))
            }
        } catch {
            signInState = .failed(.other(error.localizedDescription))
        }
        secret.clear()
        signInProcess = nil
        try? FileManager.default.removeItem(at: installation.workURL)
    }

    private func completeSignIn(username: String) {
        signInState = .signedIn
        guardCodeRejected = false
        self.username = username
        defaults.set(username, forKey: Self.usernameKey)
    }

    /// 回答 Steam 令牌代码提示。
    func submitGuardCode(_ code: String) {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let process = signInProcess, case .needsGuardCode = signInState else { return }
        signInState = .signingIn
        guardCodeRejected = false
        process.writeLine(trimmed)
    }

    /// 取消正在进行的登录（例如不想输入令牌代码）。保留用户名，方便再次登录。
    func cancelSignIn() {
        signInProcess?.terminate()
        signInProcess = nil
        guardCodeRejected = false
        signInState = .signedOut
    }

    /// 退出登录：忘记用户名，并删除 DepotDownloader 保存的登录令牌。
    func signOut() {
        signInProcess?.terminate()
        signInProcess = nil
        stopQRSignIn()
        installation.removeCachedCredentials()
        defaults.removeObject(forKey: Self.usernameKey)
        username = nil
        guardCodeRejected = false
        signInState = .signedOut
    }

    // MARK: - 扫码登录

    /// 显示登录二维码（设置 › Steam 的登录表单出现时调用）。用 Steam 手机应用扫描并批准后自动完成登录；
    /// Steam 定期更换二维码，界面随之更新。表单消失或改用密码登录时调用 `stopQRSignIn()`。
    func startQRSignIn() async {
        // 密码登录还没结束时（例如刚报告密码错误），二维码排在它后面，等它结束后再显示。
        guard !isRunningQR, !isSignedIn else { return }
        isRunningQR = true
        qrCancelled = false
        qrSignIn = .preparing
        defer { isRunningQR = false; qrProcess = nil }
        if let reason = await ensureInstalled() {
            if !qrCancelled { qrSignIn = .failed(reason) }
            return
        }
        guard !qrCancelled else { qrSignIn = .idle; return }
        await acquireDownloader()
        defer { releaseDownloader() }
        guard !qrCancelled, !isSignedIn else { qrSignIn = .idle; return }
        installation.removeCachedCredentials()

        var succeeded = false
        var accountName: String?
        var failure: String?
        do {
            let status = try await run(signInArguments(["-qr"]),
                                       onStart: { [weak self] in self?.qrProcess = $0 }) { [weak self] event, _ in
                guard let self else { return true }
                if self.qrCancelled { return true }
                switch event {
                case .qrCode(let code):
                    if !self.qrCancelled { self.qrSignIn = .showing(code) }
                case .accountName(let name):
                    accountName = name
                case .loginSucceeded:
                    succeeded = true
                    return true
                case .loginFailed(let reason):
                    failure = SteamLoginFailure.describe(reason)
                    return true
                case .passwordPrompt, .guardCodePrompt:
                    // 扫码登录不会要求输入；出现时说明 DepotDownloader 的行为变了，停止并报告。
                    failure = NSLocalizedString("steam.qr.error", comment: "")
                    return true
                case .mobileConfirmationRequested:
                    // 已扫描，正在手机上确认。
                    self.qrSignIn = .finishing
                case .guardCodeRejected, .noLicense, .progress, .downloadFailed:
                    break
                }
                return false
            }
            if !succeeded, failure == nil, !qrCancelled {
                failure = String(format: NSLocalizedString("steam.exitCode", comment: ""), status)
            }
        } catch {
            failure = error.localizedDescription
        }
        try? FileManager.default.removeItem(at: installation.workURL)
        if succeeded {
            qrSignIn = .finishing
            if let name = accountName ?? installation.storedAccountNames().first {
                qrSignIn = .idle
                completeSignIn(username: name)
            } else {
                installation.removeCachedCredentials()
                qrSignIn = .failed(NSLocalizedString("steam.qr.error", comment: ""))
            }
        } else if qrCancelled {
            qrSignIn = .idle
        } else {
            qrSignIn = .failed(failure ?? NSLocalizedString("steam.qr.error", comment: ""))
        }
    }

    /// 不再需要二维码：结束等待扫码的 DepotDownloader。
    func stopQRSignIn() {
        qrCancelled = true
        qrProcess?.terminate()
        if !isRunningQR { qrSignIn = .idle }
    }

    // MARK: - 获取（下载 → 校验 → 入库）

    /// 把一个创意工坊项目加入本地资料库。已在资料库时不重复下载（`allowUpdate` 为 true 时更新现有记录）。
    /// 绝不应用、不改变任何显示器。
    func acquire(_ item: SteamWorkshopItemInfo, allowUpdate: Bool = false) async -> Result<Wallpaper, SteamAcquisitionError> {
        let id = item.workshopID
        if let existing = library.wallpaper(workshopID: id), !allowUpdate { return .failure(.alreadyInLibrary(existing.id)) }
        if tasks[id]?.isActive == true { return .failure(.alreadyInProgress) }
        tasks[id] = .queued
        let result = await performAcquire(item)
        switch result {
        case .success(let wallpaper): tasks[id] = .finished(wallpaper.id)
        case .failure(let error): tasks[id] = .failed(error.localizedDescription)
        }
        return result
    }

    private func performAcquire(_ item: SteamWorkshopItemInfo) async -> Result<Wallpaper, SteamAcquisitionError> {
        if let reason = await ensureInstalled() { return .failure(.downloaderUnavailable(reason)) }
        guard let username, isSignedIn else { return .failure(.signInRequired) }

        await acquireDownloader()
        let downloaded: URL
        do {
            tasks[item.workshopID] = .downloading(progress: nil)
            downloaded = try await download(item, username: username)
        } catch let error as SteamAcquisitionError {
            releaseDownloader()
            return .failure(error)
        } catch {
            releaseDownloader()
            return .failure(.downloadFailed(error.localizedDescription))
        }
        releaseDownloader()
        defer {
            if installation.isManagedDownload(downloaded) { try? FileManager.default.removeItem(at: downloaded) }
        }

        tasks[item.workshopID] = .verifying
        let package: SteamWorkshopPackage
        do {
            package = try await SteamWorkshopPackage.verify(folder: downloaded)
        } catch {
            return .failure(.invalidPackage(error.localizedDescription))
        }

        tasks[item.workshopID] = .importing
        let wallpaper: Wallpaper
        do {
            wallpaper = try await SteamWorkshopImporter(library: library)
                .importPackage(package, item: item, isInUse: isInUse)
        } catch {
            return .failure(.importFailed(error.localizedDescription))
        }
        await acquireDependencies(of: wallpaper, username: username)
        return .success(wallpaper)
    }

    /// Module 28：本地导入的 Scene 列出创意工坊依赖项时，若下载工具已安装且已登录，在后台下载缺少的那些。
    /// 不安装下载工具、不要求登录、不改动资料库记录。
    func fetchMissingDependencies(of wallpaper: Wallpaper) async {
        guard wallpaper.type == .scene, installation.isInstalled, installState == .installed,
              let username, isSignedIn else { return }
        await acquireDependencies(of: wallpaper, username: username)
    }

    /// Module 28：Scene 在 `project.json` 中列出的创意工坊依赖项（素材包）用同一个账号一起下载（与 Wallpaper Engine
    /// 订阅时相同），放进 `WorkshopDependencyStore`。依赖项下载失败不影响壁纸入库；播放时会明确报告缺少哪一个。
    private func acquireDependencies(of wallpaper: Wallpaper, username: String) async {
        let missing = WorkshopDependencyStore(storage: library.storage).missingDependencies(of: wallpaper, library: library)
        await downloadDependencies(missing, username: username)
    }

    /// Module 28.4：资料库中所有 Scene 壁纸缺少的依赖项（只读本地 `project.json`，不联网）。
    func missingLibraryDependencies() -> MissingDependencies {
        let store = WorkshopDependencyStore(storage: library.storage)
        var result = MissingDependencies()
        var seen = Set<String>()
        for wallpaper in library.wallpapers where wallpaper.type == .scene {
            let missing = store.missingDependencies(of: wallpaper, library: library)
            guard !missing.isEmpty else { continue }
            result.wallpaperCount += 1
            for id in missing where seen.insert(id).inserted { result.ids.append(id) }
        }
        return result
    }

    /// Module 28.4：设置 › Steam「下载缺少的依赖项」。未登录时导入、或当时下载失败的 Scene 依赖项在这里补下。
    /// 需要已安装下载工具并已登录；不会弹出登录、不改动资料库记录。返回是否全部下载成功。
    @discardableResult
    func downloadMissingLibraryDependencies() async -> Bool {
        guard dependencyDownload == .idle, installation.isInstalled, installState == .installed,
              let username, isSignedIn else { return false }
        let missing = missingLibraryDependencies().ids
        guard !missing.isEmpty else { return true }
        return await downloadDependencies(missing, username: username, reportsProgress: true)
    }

    @discardableResult
    private func downloadDependencies(_ ids: [String], username: String, reportsProgress: Bool = false) async -> Bool {
        guard !ids.isEmpty else { return true }
        if reportsProgress { dependencyDownload = .downloading(completed: 0, total: ids.count) }
        await acquireDownloader()
        defer {
            releaseDownloader()
            if reportsProgress { dependencyDownload = .idle }
        }
        let store = WorkshopDependencyStore(storage: library.storage)
        var succeeded = true
        for (index, id) in ids.enumerated() {
            do {
                let downloaded = try await download(SteamWorkshopItemInfo(workshopID: id), username: username)
                defer { if installation.isManagedDownload(downloaded) { try? FileManager.default.removeItem(at: downloaded) } }
                try await store.install(downloaded, workshopID: id)
                dependencyFailures[id] = nil
            } catch {
                dependencyFailures[id] = error.localizedDescription
                succeeded = false
            }
            if reportsProgress { dependencyDownload = .downloading(completed: index + 1, total: ids.count) }
        }
        return succeeded
    }

    private func download(_ item: SteamWorkshopItemInfo, username: String) async throws -> URL {
        let id = item.workshopID
        let folder = installation.contentURL(for: id)
        // 每次从空目录开始：上次没下完的内容不会混进来。
        try? FileManager.default.removeItem(at: folder)
        var failure: SteamAcquisitionError?
        let startedAt = Date()
        let progress = startProgressPolling(item, startedAt: startedAt)
        defer { progress.cancel() }
        let arguments = ["-username", username, "-remember-password",
                         "-app", SteamWorkshop.wallpaperEngineAppID, "-pubfile", id,
                         "-dir", folder.path]
        var lastLine = ""
        let status = try await run(arguments, onLine: { lastLine = $0 }) { [weak self] event, _ in
            guard let self else { return true }
            failure = Self.downloadFailure(for: event)
            if failure == .signInRequired { self.signInState = .failed(.passwordRequired) }
            return failure != nil
        }
        if let failure {
            try? FileManager.default.removeItem(at: folder)
            throw failure
        }
        guard status == 0 else {
            try? FileManager.default.removeItem(at: folder)
            throw SteamAcquisitionError.downloadFailed(Self.exitReason(status, lastLine: lastLine))
        }
        // DepotDownloader 的清单与暂存文件不属于壁纸。
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(SteamHelperConstants.downloaderMetadataFolder))
        downloadPace.record(bytes: item.fileSize, duration: Date().timeIntervalSince(startedAt))
        return folder
    }

    /// 下载工具没有报告已知的错误却以非 0 退出：附上它最后输出的一行（例如「Couldn't find any depots to download…」）。
    private static func exitReason(_ status: Int32, lastLine: String) -> String {
        let reason = String(format: NSLocalizedString("steam.exitCode", comment: ""), status)
        return lastLine.isEmpty ? reason : reason + " " + lastLine
    }

    /// 下载过程中的事件对应的失败；nil = 继续。登录相关的提示说明保存的登录已失效，需要在设置中重新登录。
    private static func downloadFailure(for event: SteamDownloaderEvent) -> SteamAcquisitionError? {
        switch event {
        case .passwordPrompt, .guardCodePrompt, .mobileConfirmationRequested, .qrCode:
            return .signInRequired
        case .loginFailed(let failure):
            switch failure {
            case .passwordRequired, .invalidPassword, .invalidGuardCode: return .signInRequired
            case .noConnection: return .network
            case .rateLimited, .other: return .downloadFailed(SteamLoginFailure.describe(failure))
            }
        case .noLicense:
            return .noLicense
        case .downloadFailed(let reason):
            return .downloadFailed(reason)
        case .guardCodeRejected, .accountName, .loginSucceeded, .progress:
            return nil
        }
    }

    // MARK: - Module 28：Wallpaper Engine 引擎素材

    /// 用已登录的账号下载 Wallpaper Engine（应用 431960，Windows 版本）的 `assets/` 到 `installFolder`（Kinetic 管理的目录）。
    /// 需要账号拥有 Wallpaper Engine。只下载、不应用、不改动资料库；调用方随后删除 `assets/` 以外的文件。
    func downloadEngineAssets(into installFolder: URL,
                              onProgress: @escaping @MainActor (Double?) -> Void) async -> Result<Void, SteamAcquisitionError> {
        if let reason = await ensureInstalled() { return .failure(.downloaderUnavailable(reason)) }
        guard let username, isSignedIn else { return .failure(.signInRequired) }
        do {
            try FileManager.default.createDirectory(at: installFolder, withIntermediateDirectories: true)
            // 只取 assets/：不需要下载整个 Wallpaper Engine。
            try Data("regex:^assets/\n".utf8).write(to: installation.engineAssetsFileListURL, options: .atomic)
        } catch {
            return .failure(.downloadFailed(error.localizedDescription))
        }
        await acquireDownloader()
        defer { releaseDownloader(); engineAssetsProcess = nil }
        // Wallpaper Engine 只有 Windows 版本；引擎素材与平台无关。
        let arguments = ["-username", username, "-remember-password",
                         "-app", SteamWorkshop.wallpaperEngineAppID, "-os", "windows",
                         "-filelist", installation.engineAssetsFileListURL.path,
                         "-dir", installFolder.path]
        var failure: SteamAcquisitionError?
        var lastLine = ""
        do {
            let status = try await run(arguments, onStart: { [weak self] in self?.engineAssetsProcess = $0 },
                                       onLine: { lastLine = $0 }) { [weak self] event, _ in
                guard let self else { return true }
                if case .progress(let fraction) = event {
                    onProgress(fraction)
                    return false
                }
                failure = Self.downloadFailure(for: event)
                if failure == .signInRequired { self.signInState = .failed(.passwordRequired) }
                return failure != nil
            }
            if let failure { return .failure(failure) }
            guard status == 0 else { return .failure(.downloadFailed(Self.exitReason(status, lastLine: lastLine))) }
            return .success(())
        } catch {
            return .failure(.downloadFailed(error.localizedDescription))
        }
    }

    /// 取消引擎素材下载（结束 DepotDownloader；已下载的部分留给下一次继续）。
    func cancelEngineAssetsDownload() {
        engineAssetsProcess?.terminate()
    }

    /// 进度条只是动画，不是真实进度（按已下载的字节数估计会从 0 直接跳到 100%）：
    /// 按文件大小与以往的下载速度估计用时，先快后慢，到预计用时停在约 90% 后缓慢爬升；
    /// 下载完成进入校验时才到 100%（`SteamDownloadProgressCurve`）。
    private func startProgressPolling(_ item: SteamWorkshopItemInfo, startedAt: Date) -> Task<Void, Never> {
        let id = item.workshopID
        let expected = downloadPace.expectedDuration(bytes: item.fileSize)
        let interval = progressInterval
        return Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if case .downloading = self.tasks[id] {
                    let elapsed = Date().timeIntervalSince(startedAt)
                    self.tasks[id] = .downloading(progress: SteamDownloadProgressCurve.fraction(elapsed: elapsed, expected: expected))
                }
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
            }
        }
    }

    // MARK: - 运行下载工具

    /// 同一时间只运行一个 DepotDownloader（同一个登录不能同时连接两次）。
    private func acquireDownloader() async {
        if !isRunningDownloader { isRunningDownloader = true; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func releaseDownloader() {
        if waiters.isEmpty { isRunningDownloader = false } else { waiters.removeFirst().resume() }
    }

    /// 运行一次 DepotDownloader，把解析出的事件交给 `onEvent`；`onEvent` 返回 true 时结束进程。返回退出码。
    private func run(_ arguments: [String],
                     onStart: (@MainActor (SteamDownloaderProcess) -> Void)? = nil,
                     onLine: (@MainActor (String) -> Void)? = nil,
                     onEvent: @escaping @MainActor (SteamDownloaderEvent, SteamDownloaderProcess) -> Bool) async throws -> Int32 {
        let process = makeProcess(installation, arguments)
        onStart?(process)
        let state = RunState()
        return try await withCheckedThrowingContinuation { continuation in
            process.onOutput = { text in
                state.tail = String((state.tail + text).suffix(4000))
                // 最后一行非空输出，用于说明下载工具为什么没能运行。
                if let line = DepotDownloaderOutputParser.clean(state.tail).split(separator: "\n")
                    .last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                    let text = line.trimmingCharacters(in: .whitespaces)
                    // 「路径: 原因」只显示原因，不在界面上显示完整路径。
                    let reason = text.components(separatedBy: ": ").last ?? text
                    onLine?(String(reason.suffix(200)))
                }
                guard !state.stopped else { return }
                for event in state.parser.consume(text) where onEvent(event, process) {
                    state.stopped = true
                    process.terminate()
                    break
                }
            }
            process.onExit = { status in
                if !state.stopped {
                    for event in state.parser.finish() { _ = onEvent(event, process) }
                }
                guard !state.finished else { return }
                state.finished = true
                if status == SteamHelperClient.helperLostStatus {
                    let reason = DepotDownloaderOutputParser.clean(state.tail).split(separator: "\n").last.map(String.init) ?? ""
                    continuation.resume(throwing: SteamDownloaderInstallError.helperUnavailable(reason))
                } else {
                    continuation.resume(returning: status)
                }
            }
            do {
                try process.start()
            } catch {
                state.finished = true
                continuation.resume(throwing: SteamDownloaderInstallError.launchFailed(error.localizedDescription))
            }
        }
    }

    @MainActor
    private final class RunState {
        var parser = DepotDownloaderOutputParser()
        var tail = ""
        var finished = false
        /// 已要求结束进程：之后的输出不再解析。
        var stopped = false
    }

    /// 只在一次登录中使用的密码；取出后立即清空。
    private final class SecretBox {
        private var value: String?
        /// 已经交给下载工具的输入提示。
        private(set) var wasTaken = false
        init(_ value: String) { self.value = value }
        func take() -> String? { defer { value = nil; wasTaken = true }; return value }
        func clear() { value = nil }
    }
}

extension SteamAcquisitionService.SignInState {
    /// 正在等用户输入令牌代码或在手机上确认。
    var isWaitingForUser: Bool {
        switch self {
        case .needsGuardCode, .waitingForMobileConfirmation: return true
        default: return false
        }
    }
}

extension SteamLoginFailure {
    static func describe(_ failure: SteamLoginFailure) -> String {
        switch failure {
        case .invalidPassword: return NSLocalizedString("steam.login.error.password", comment: "")
        case .invalidGuardCode: return NSLocalizedString("steam.login.error.guard", comment: "")
        case .rateLimited: return NSLocalizedString("steam.login.error.rateLimit", comment: "")
        case .passwordRequired: return NSLocalizedString("steam.login.error.expired", comment: "")
        case .noConnection: return NSLocalizedString("steam.error.network", comment: "")
        case .other(let reason): return String(format: NSLocalizedString("steam.login.error.other", comment: ""), reason)
        }
    }
}
