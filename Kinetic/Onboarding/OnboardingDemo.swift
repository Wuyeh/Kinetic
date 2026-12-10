import Foundation

/// Module 20：随 App 打包的演示壁纸。原创、程序生成的无缝循环视频（生成脚本见 `Tools/DemoWallpapers/`），
/// 不依赖网络。网页演示要等 Web Renderer（Module 4，已暂缓）接入后再加。
struct OnboardingDemo: Identifiable, Equatable {
    let id: String
    let name: String
    let videoURL: URL
    let posterURL: URL?

    /// 引导页卡片用的临时模型：直接指向 App 包内的文件，只用于缩略图与悬停预览，不加入资料库。
    var previewWallpaper: Wallpaper {
        Wallpaper(id: Self.previewID(for: id), name: name, type: .video, source: .local,
                  resourceURL: videoURL, thumbnailURL: posterURL)
    }

    /// 同一演示每次得到相同的标识，悬停预览据此对应卡片。
    static func previewID(for id: String) -> UUID {
        var bytes = [UInt8](repeating: 0, count: 16)
        for (index, byte) in Array("kinetic.demo.\(id)".utf8).enumerated() {
            bytes[index % 16] = bytes[index % 16] &* 31 &+ byte
        }
        return bytes.withUnsafeBufferPointer { NSUUID(uuidBytes: $0.baseAddress) as UUID }
    }
}

enum OnboardingDemoCatalog {
    static let identifiers = ["aurora", "dawn", "drift"]
    static let subdirectory = "Demos"

    /// App 包中实际存在的演示；缺少视频的项目直接略过（例如不含视频的公开源码构建）。
    static func bundled(in bundle: Bundle = .main) -> [OnboardingDemo] {
        identifiers.compactMap { id in
            guard let video = bundle.url(forResource: id, withExtension: "mp4", subdirectory: subdirectory) else {
                return nil
            }
            return OnboardingDemo(
                id: id,
                name: NSLocalizedString("onboarding.demo.\(id)", comment: "Demo wallpaper name"),
                videoURL: video,
                posterURL: bundle.url(forResource: id, withExtension: "jpg", subdirectory: subdirectory)
            )
        }
    }
}

/// 用户要求（2026-12-10）：新装的 Kinetic 打开时，本地资料库里已经有这三张原创演示视频，和其他本地视频一样
/// 应用、分屏、加入列表。每个资料库只放一次（记在 `seededKey`），之后启动不再复制，用户删掉的也不会加回来。
/// 已经有内容的资料库（升级上来的老用户）不加，只记下已经检查过；只有教学留下的演示视频不算已有内容。
@MainActor
enum BundledDemoSeeder {
    static let seededKey = "Kinetic.BundledDemos.v1"
    private static var running: Task<[Wallpaper], Never>?

    /// 启动时调用：立即登记这次放入，引导的第一步会先等它放完（`waitUntilIdle`），不会再导入一份。
    @discardableResult
    static func start(library: WallpaperLibrary, importer: LocalImportService,
                      defaults: UserDefaults = .standard,
                      demos: [OnboardingDemo] = OnboardingDemoCatalog.bundled()) -> Task<[Wallpaper], Never> {
        let previous = running
        let task = Task { @MainActor in
            _ = await previous?.value
            return await seed(library: library, importer: importer, defaults: defaults, demos: demos)
        }
        running = task
        return task
    }

    @discardableResult
    static func seedIfNeeded(library: WallpaperLibrary, importer: LocalImportService,
                             defaults: UserDefaults = .standard,
                             demos: [OnboardingDemo] = OnboardingDemoCatalog.bundled()) async -> [Wallpaper] {
        await start(library: library, importer: importer, defaults: defaults, demos: demos).value
    }

    static func waitUntilIdle() async { _ = await running?.value }

    private static func seed(library: WallpaperLibrary, importer: LocalImportService,
                             defaults: UserDefaults, demos: [OnboardingDemo]) async -> [Wallpaper] {
        let key = library.storage.rootURL.standardizedFileURL.path
        var seeded = defaults.stringArray(forKey: seededKey) ?? []
        guard !seeded.contains(key) else { return [] }
        seeded.append(key)
        defaults.set(seeded, forKey: seededKey)
        guard library.wallpapers.allSatisfy({ $0.acquisitionOrigin == .bundledDemo }) else { return [] }
        var added: [Wallpaper] = []
        for demo in demos {
            let file = demo.videoURL.lastPathComponent
            guard !library.wallpapers.contains(where: {
                $0.acquisitionOrigin == .bundledDemo && $0.resourceURL.lastPathComponent == file
            }) else { continue }
            guard var wallpaper = await importer.importItem(at: demo.videoURL, origin: .bundledDemo).wallpaper else { continue }
            wallpaper.name = demo.name
            if (try? library.update(wallpaper)) != nil { added.append(wallpaper) }
        }
        return added
    }
}
