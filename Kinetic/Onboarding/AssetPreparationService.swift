import Combine
import Foundation

/// A bounded inspection of defined, existing resources, not another downloader.
@MainActor
final class AssetPreparationService: ObservableObject {
    struct Check: Identifiable, Equatable {
        let id: String
        let title: String
        let available: Bool
    }
    @Published private(set) var checks: [Check] = []
    @Published private(set) var isChecking = false
    let engineAssets: EngineAssetsStore?
    private let bundle: Bundle
    init(bundle: Bundle = .main, engineAssets: EngineAssetsStore?) { self.bundle = bundle; self.engineAssets = engineAssets }
    var allReady: Bool { !checks.isEmpty && checks.allSatisfy(\.available) }
    var progress: Double { checks.isEmpty ? 0 : Double(checks.count) / 4 }
    func inspect() async {
        guard !isChecking else { return }
        isChecking = true; checks = []
        defer { isChecking = false }
        let demos = OnboardingDemoCatalog.bundled(in: bundle)
        checks.append(.init(id: "demo", title: String(localized: "内置备用演示"), available: !demos.isEmpty))
        await Task.yield(); guard !Task.isCancelled else { return }
        checks.append(.init(id: "posters", title: String(localized: "内置演示海报"), available: demos.contains { $0.posterURL != nil }))
        await Task.yield(); guard !Task.isCancelled else { return }
        let resources = bundle.resourceURL
        let shaderBundle = resources?.appendingPathComponent("KineticSceneRuntime_KineticWPEEngine.bundle")
        checks.append(.init(id: "shaders", title: String(localized: "内置场景运行资源"), available: shaderBundle.map { FileManager.default.fileExists(atPath: $0.path) } ?? false))
        engineAssets?.refresh()
        let ready: Bool
        if case .ready? = engineAssets?.status { ready = true } else { ready = false }
        checks.append(.init(id: "engine", title: String(localized: "场景支持素材（可稍后）"), available: ready))
    }
}
