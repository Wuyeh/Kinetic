import Combine
import Foundation
import XCTest
@testable import Kinetic

/// 1.0 Module 28 — Wallpaper Engine 引擎素材：链接用户的文件夹、用 Steam 下载并只保留 assets、恢复与失效、解析下载进度。
@MainActor
final class EngineAssetsTests: XCTestCase {
    private var root: URL!
    private var suites: [String] = []

    /// 测试用书签：只记录路径（正式环境使用只读安全范围书签）。
    private static let pathBookmarks = EngineAssetsBookmarks(
        make: { Data($0.path.utf8) },
        resolve: { (URL(fileURLWithPath: String(decoding: $0, as: UTF8.self), isDirectory: true), false) })

    override func setUp() async throws {
        root = TestWorkspaceDirectory.make(".build/Module28/EngineAssets")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for suite in suites { UserDefaults().removePersistentDomain(forName: suite) }
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func makeDefaults() -> UserDefaults {
        let name = "KineticEngineAssetsTests-\(UUID().uuidString)"
        suites.append(name)
        return UserDefaults(suiteName: name)!
    }

    @discardableResult
    private func makeInstall(_ relative: String, withAssets: Bool = true) throws -> URL {
        let install = root.appendingPathComponent(relative, isDirectory: true)
        try FileManager.default.createDirectory(at: install, withIntermediateDirectories: true)
        if withAssets {
            for child in ["assets/shaders", "assets/materials"] {
                try FileManager.default.createDirectory(at: install.appendingPathComponent(child, isDirectory: true),
                                                        withIntermediateDirectories: true)
            }
        }
        return install
    }

    func testAssetsFolderAcceptsInstallFolderOrAssetsFolderOnly() throws {
        let install = try makeInstall("wallpaper_engine")
        let assets = install.appendingPathComponent("assets", isDirectory: true)
        XCTAssertEqual(EngineAssetsStore.assetsFolder(in: install)?.standardizedFileURL, assets.standardizedFileURL)
        XCTAssertEqual(EngineAssetsStore.assetsFolder(in: assets)?.standardizedFileURL, assets.standardizedFileURL)
        let other = try makeInstall("other", withAssets: false)
        XCTAssertNil(EngineAssetsStore.assetsFolder(in: other))
        try FileManager.default.createDirectory(at: other.appendingPathComponent("assets/shaders"), withIntermediateDirectories: true)
        XCTAssertNil(EngineAssetsStore.assetsFolder(in: other), "assets without materials is not a Wallpaper Engine folder")
    }

    func testLinkPersistsAcrossLaunchesAndMovedFolderIsReportedNotReplaced() throws {
        let defaults = makeDefaults()
        let managed = root.appendingPathComponent("managed/wallpaper_engine", isDirectory: true)
        let install = try makeInstall("wallpaper_engine")
        let store = EngineAssetsStore(defaults: defaults, managedInstallURL: managed, bookmarks: Self.pathBookmarks)
        XCTAssertEqual(store.status, .notConfigured)
        XCTAssertNil(store.assetsURL)

        XCTAssertThrowsError(try store.link(folder: try makeInstall("plain", withAssets: false))) {
            XCTAssertEqual($0 as? EngineAssetsError, .notWallpaperEngineFolder)
        }
        XCTAssertEqual(store.status, .notConfigured)

        try store.link(folder: install)
        XCTAssertEqual(store.status, .ready(.linked, name: "wallpaper_engine"))
        XCTAssertEqual(store.assetsURL?.standardizedFileURL, install.appendingPathComponent("assets").standardizedFileURL)

        let relaunched = EngineAssetsStore(defaults: defaults, managedInstallURL: managed, bookmarks: Self.pathBookmarks)
        XCTAssertEqual(relaunched.status, .ready(.linked, name: "wallpaper_engine"))

        let moved = root.appendingPathComponent("moved", isDirectory: true)
        try FileManager.default.moveItem(at: install, to: moved)
        relaunched.refresh()
        guard case .unavailable(.linked, _) = relaunched.status else { return XCTFail("\(relaunched.status)") }
        XCTAssertNil(relaunched.assetsURL)

        relaunched.unlink()
        XCTAssertEqual(relaunched.status, .notConfigured)
        XCTAssertFalse(relaunched.hasLink)
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.appendingPathComponent("assets/shaders").path),
                      "Unlinking never touches the user's folder")
    }

    func testPruneKeepsOnlyAssetsAndRefusesFoldersWithoutAssets() throws {
        let install = try makeInstall("managed/wallpaper_engine")
        try Data("x".utf8).write(to: install.appendingPathComponent("assets/shaders/genericimage2.frag"))
        try Data("exe".utf8).write(to: install.appendingPathComponent("wallpaper64.exe"))
        try FileManager.default.createDirectory(at: install.appendingPathComponent("steamapps/downloading"), withIntermediateDirectories: true)
        try EngineAssetsStore.prune(installFolder: install)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: install.path), ["assets"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: install.appendingPathComponent("assets/shaders/genericimage2.frag").path))

        let broken = try makeInstall("broken", withAssets: false)
        try Data("exe".utf8).write(to: broken.appendingPathComponent("wallpaper64.exe"))
        XCTAssertThrowsError(try EngineAssetsStore.prune(installFolder: broken))
        XCTAssertTrue(FileManager.default.fileExists(atPath: broken.appendingPathComponent("wallpaper64.exe").path))
    }

    func testDownloadFetchesTheWindowsAssetsThenKeepsOnlyAssets() async throws {
        let defaults = makeDefaults()
        defaults.set("wu", forKey: SteamAcquisitionService.usernameKey)
        let fake = FakeSteamDownloader()
        let managed = root.appendingPathComponent("managed/wallpaper_engine", isDirectory: true)
        fake.configure = { process in
            process.script = { process in
                process.emit("Logging 'wu' into Steam3...\nDone!\nGot 3 licenses for account!\n")
                process.emit(" 50.00% assets/shaders/genericimage2.frag\n")
                // DepotDownloader 只下载文件清单匹配的 assets/，另外在下载目录中留下自己的清单文件夹。
                for child in ["assets/shaders", "assets/materials", ".DepotDownloader"] {
                    try? FileManager.default.createDirectory(at: managed.appendingPathComponent(child), withIntermediateDirectories: true)
                }
                process.emit("100.00% assets/materials/a.json\nTotal downloaded: 2048 bytes (4096 bytes uncompressed) from 1 depots\n")
                process.finish(0)
            }
        }
        let installation = makeInstalledSteamDownloader(at: root.appendingPathComponent("DepotDownloader", isDirectory: true))
        let library = WallpaperLibrary(storage: LibraryStorageLocation(rootURL: root.appendingPathComponent("Library")))
        let steam = SteamAcquisitionService(installation: installation, library: library, defaults: defaults,
                                            makeProcess: fake.factory, installer: { _ in })
        XCTAssertTrue(steam.isSignedIn)

        let store = EngineAssetsStore(defaults: defaults, managedInstallURL: managed, bookmarks: Self.pathBookmarks)
        var sawProgress = false
        let observation = store.$downloadPhase.sink { if case .downloading(let value?) = $0, value == 0.5 { sawProgress = true } }
        defer { observation.cancel() }
        store.startDownload(using: steam)
        try await waitForSteam { store.status == .ready(.downloaded, name: nil) && store.downloadPhase == .idle }

        let arguments = try XCTUnwrap(fake.processes.first).arguments
        XCTAssertEqual(arguments, ["-username", "wu", "-remember-password", "-app", "431960", "-os", "windows",
                                   "-filelist", installation.engineAssetsFileListURL.path, "-dir", managed.path])
        XCTAssertEqual(try String(contentsOf: installation.engineAssetsFileListURL, encoding: .utf8), "regex:^assets/\n",
                       "Only the assets folder is downloaded, not the whole of Wallpaper Engine")
        XCTAssertTrue(sawProgress)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: managed.path), ["assets"])
        XCTAssertEqual(store.assetsURL?.lastPathComponent, "assets")
        XCTAssertTrue(library.wallpapers.isEmpty, "Downloading engine assets never adds library items")

        // 链接优先于下载；取消链接后回到下载的素材。
        try store.link(folder: try makeInstall("wallpaper_engine"))
        XCTAssertEqual(store.status, .ready(.linked, name: "wallpaper_engine"))
        store.unlink()
        XCTAssertEqual(store.status, .ready(.downloaded, name: nil))
    }

    func testDownloadWithoutLicenseFailsAndKeepsPreviousState() async throws {
        let defaults = makeDefaults()
        defaults.set("wu", forKey: SteamAcquisitionService.usernameKey)
        let fake = FakeSteamDownloader()
        fake.configure = { process in
            process.script = { process in
                process.emit("Got 3 licenses for account!\nApp 431960 (Wallpaper Engine) is not available from this account.\n")
                process.finish(0)
            }
        }
        let installation = makeInstalledSteamDownloader(at: root.appendingPathComponent("DepotDownloader", isDirectory: true))
        let library = WallpaperLibrary(storage: LibraryStorageLocation(rootURL: root.appendingPathComponent("Library")))
        let steam = SteamAcquisitionService(installation: installation, library: library, defaults: defaults,
                                            makeProcess: fake.factory, installer: { _ in })
        let store = EngineAssetsStore(defaults: defaults, managedInstallURL: root.appendingPathComponent("managed/wallpaper_engine"),
                                      bookmarks: Self.pathBookmarks)
        store.startDownload(using: steam)
        try await waitForSteam { if case .failed = store.downloadPhase { return true }; return false }
        XCTAssertEqual(store.downloadPhase, .failed(SteamAcquisitionError.noLicense.localizedDescription))
        XCTAssertEqual(store.status, .notConfigured)
    }

    /// 用户决定（2026-12-09）：登录 Steam 后，还没有引擎素材时自动下载；已有素材或链接了文件夹时不下载。
    func testSigningInDownloadsMissingEngineAssetsAutomatically() async throws {
        let defaults = makeDefaults()
        let fake = FakeSteamDownloader()
        let managed = root.appendingPathComponent("managed/wallpaper_engine", isDirectory: true)
        fake.configure = { process in
            if process.arguments.contains("-filelist") {
                process.script = { process in
                    // Wallpaper Engine 的 assets 至少包含 shaders 与 materials（EngineAssetsStore.assetsFolder）。
                    for child in ["assets/shaders", "assets/materials"] {
                        try? FileManager.default.createDirectory(at: managed.appendingPathComponent(child),
                                                                 withIntermediateDirectories: true)
                    }
                    process.emit("100.00% assets/shaders/a.frag\n")
                    process.finish(0)
                }
            } else {
                process.script = { $0.emit("Logging 'wu' into Steam3...\nEnter account password for \"wu\": ") }
                process.onWrite = { process, _ in process.emit("\nDone!\nGot 3 licenses for account!\n") }
            }
        }
        let installation = makeInstalledSteamDownloader(at: root.appendingPathComponent("DepotDownloader", isDirectory: true))
        let library = WallpaperLibrary(storage: LibraryStorageLocation(rootURL: root.appendingPathComponent("Library")))
        let steam = SteamAcquisitionService(installation: installation, library: library, defaults: defaults,
                                            makeProcess: fake.factory, installer: { _ in })
        let store = EngineAssetsStore(defaults: defaults, managedInstallURL: managed, bookmarks: Self.pathBookmarks)
        store.downloadAutomatically(afterSignInTo: steam)
        XCTAssertTrue(store.needsAutomaticDownload)
        func assetDownloads() -> Int { fake.processes.filter { $0.arguments.contains("-filelist") }.count }

        await steam.signIn(username: "wu", password: "pw")
        XCTAssertTrue(steam.isSignedIn)
        try await waitForSteam { store.status == .ready(.downloaded, name: nil) && store.downloadPhase == .idle }
        XCTAssertEqual(assetDownloads(), 1)
        XCTAssertFalse(store.needsAutomaticDownload)

        // 已有素材：再次登录不会重新下载。
        steam.signOut()
        await steam.signIn(username: "wu", password: "pw")
        XCTAssertTrue(steam.isSignedIn)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(assetDownloads(), 1)

        // 用户链接了自己的 Wallpaper Engine 文件夹时也不下载。
        let linked = EngineAssetsStore(defaults: makeDefaults(), managedInstallURL: root.appendingPathComponent("other/wallpaper_engine"),
                                       bookmarks: Self.pathBookmarks)
        XCTAssertTrue(linked.needsAutomaticDownload)
        try linked.link(folder: try makeInstall("wallpaper_engine"))
        XCTAssertFalse(linked.needsAutomaticDownload)
    }

    func testDownloadProgressParsing() {
        var parser = DepotDownloaderOutputParser()
        XCTAssertEqual(parser.consume(" 25.00% assets/shaders/a.frag\n"), [.progress(0.25)])
        XCTAssertEqual(parser.consume("  0.00% assets/b.json\n"), [.progress(0)])
        XCTAssertEqual(parser.consume("Pre-allocating assets/c.png\n"), [], "Other lines are not progress")
        XCTAssertEqual(parser.consume("Depot 431961 is not available from this account.\n"), [.noLicense])
        XCTAssertEqual(parser.consume("Encountered 404 for depot manifest 431961 123. Aborting.\n"),
                       [.downloadFailed("Encountered 404 for depot manifest 431961 123. Aborting.")])
    }
}
