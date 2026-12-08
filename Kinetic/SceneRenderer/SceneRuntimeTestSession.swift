#if DEBUG
import AppKit
import Combine
import Foundation
import SwiftUI

/// Explicit isolated scene acceptance. No real library, assignments, Steam, login service,
/// or user wallpaper files are read or changed. Desktop mode needs an explicit button.
@MainActor
final class SceneRuntimeTestSession {
    private var window: NSWindow?
    private var model: SceneAcceptanceModel?
    func start(fixtureSet: SceneAcceptanceFixtureSet = .bounded) {
        do {
            let model = try SceneAcceptanceModel(fixtureSet: fixtureSet)
            self.model = model
            let window = NSWindow(contentRect: .init(x: 100, y: 220, width: 960, height: 610),
                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            window.title = fixtureSet.windowTitle
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SceneAcceptancePanel(model: model))
            self.window = window
            window.makeKeyAndOrderFront(nil)
            model.applyFirst()
        } catch { NSLog("Scene acceptance setup: %@", error.localizedDescription) }
    }
    func stop() { model?.stop(); window?.close(); window = nil; model = nil }
}

/// Module 28 acceptance fixture sets (all self-generated, bundled in Debug only).
enum SceneAcceptanceFixtureSet {
    /// Kinetic's bounded runtime (`scene-sample`).
    case bounded
    /// Ported render graph / GLSL / named FBO (`scene-graph-sample`).
    case graph
    /// Module 28.3 complete engine: SceneScript through JavaScriptCore, built-in effects, particles (`scene-full-sample`).
    case full

    var folder: String {
        switch self { case .bounded: "scene-sample"; case .graph: "scene-graph-sample"; case .full: "scene-full-sample" }
    }
    var windowTitle: String {
        switch self {
        case .bounded: "Kinetic — 独立 Scene Runtime 验收"
        case .graph: "Kinetic — Scene Render Graph 验收"
        case .full: "Kinetic — 完整 Scene 引擎验收"
        }
    }
    var loopingButton: String {
        switch self { case .bounded: "脚本超时 A"; case .graph: "拒绝扩展脚本 A"; case .full: "失控脚本 A" }
    }
    var note: String {
        switch self {
        case .bounded: "自生成图片 / 文字 / 粒子 / Puppet / 隔离脚本；复杂 Scene 兼容性仍在补齐。"
        case .graph: "移植 Render Graph / GLSL / 命名 FBO：实时生成，两屏独立；复杂对象仍在接入。"
        case .full: "完整引擎：SceneScript（JavaScriptCore）/ 内置效果 / 粒子；两屏独立，缺失资源保留旧壁纸。"
        }
    }
}

@MainActor
private final class SceneAcceptanceModel: ObservableObject {
    let a = DisplayID("scene-acceptance-A"), b = DisplayID("scene-acceptance-B")
    let runtime = WallpaperRuntimeManager(makeRenderer: { SceneRenderer(wallpaper: $0) })
    let first = SceneAcceptanceHost(), second = SceneAcceptanceHost()
    let warm: Wallpaper, cool: Wallpaper, invalid: Wallpaper, looping: Wallpaper
    let root: URL
    let fixtureSet: SceneAcceptanceFixtureSet
    @Published var desktopStatus = "实际桌面未启用"
    private var liveRuntime: WallpaperRuntimeManager?
    private var subscriptions = Set<AnyCancellable>()
    init(fixtureSet: SceneAcceptanceFixtureSet) throws {
        self.fixtureSet = fixtureSet
        guard let fixtures = Bundle.main.url(forResource: fixtureSet.folder, withExtension: nil, subdirectory: "Fixtures") else {
            throw NSError(domain: "SceneAcceptance", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing generated Scene fixtures"])
        }
        root = fixtures
        let files = SceneAcceptanceFixtures.Projects(warm: root.appendingPathComponent("warm"),
            cool: root.appendingPathComponent("cool"), invalid: root.appendingPathComponent("invalid"))
        warm = Wallpaper(name: "自包含暖色 Scene", type: .scene, source: .local, resourceURL: files.warm)
        cool = Wallpaper(name: "自包含冷色 Scene", type: .scene, source: .local, resourceURL: files.cool)
        invalid = Wallpaper(name: "缺少引擎资源 Scene", type: .scene, source: .local, resourceURL: files.invalid)
        looping = Wallpaper(name: "无限循环脚本 Scene", type: .scene, source: .local, resourceURL: root.appendingPathComponent("looping"))
        runtime.addDisplay(a, name: "模拟显示器 A", host: CrossfadeDesktopHost(desktop: first))
        runtime.addDisplay(b, name: "模拟显示器 B", host: CrossfadeDesktopHost(desktop: second))
        runtime.$summary.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
    }
    func applyFirst() { runtime.apply(warm, to: a); runtime.apply(cool, to: b) }
    func startDesktop() {
        guard liveRuntime == nil, let display = DisplayRegistry.systemDisplays().first else { return }
        let desktop = DesktopWindowRuntime(identifier: .init("Kinetic.SceneAcceptance.Desktop"), primaryDisplay: { display.desktop })
        let runtime = WallpaperRuntimeManager(makeRenderer: { SceneRenderer(wallpaper: $0) })
        liveRuntime = runtime
        runtime.addDisplay(display.id, name: display.name, host: CrossfadeDesktopHost(desktop: desktop))
        runtime.$summary.sink { [weak self] summary in
            self?.desktopStatus = "实际桌面：" + (summary.displays.first?.runtime.playbackState.rawValue ?? "—")
        }.store(in: &subscriptions)
        runtime.apply(warm, to: display.id)
    }
    func pauseDesktop() { liveRuntime?.pause(.allDisplays) }
    func resumeDesktop() { liveRuntime?.resume(.allDisplays) }
    func stopDesktop() { liveRuntime?.shutdown(); liveRuntime = nil; desktopStatus = "实际桌面已停止" }
    func stop() {
        stopDesktop(); runtime.shutdown(); subscriptions.removeAll()
    }
    func state(_ id: DisplayID) -> String { runtime.state(of: id)?.playbackState.rawValue ?? "—" }
}

@MainActor
private struct SceneAcceptancePanel: View {
    @ObservedObject var model: SceneAcceptanceModel
    var body: some View {
        VStack(spacing: 18) {
            Text("自生成 Scene / 原逐屏 Session / 原 Crossfade；无资料库写入")
            HStack(spacing: 20) {
                VStack { Text("显示器 A"); SceneAcceptanceHostView(host: model.first).frame(width: 420, height: 240); Text(model.state(model.a)) }
                VStack { Text("显示器 B"); SceneAcceptanceHostView(host: model.second).frame(width: 420, height: 240); Text(model.state(model.b)) }
            }
            HStack {
                Button("冷色应用 A") { model.runtime.apply(model.cool, to: model.a) }
                Button("暖色应用 A") { model.runtime.apply(model.warm, to: model.a) }
                Button("暂停 A") { model.runtime.pause(.display(model.a)) }
                Button("继续 A") { model.runtime.resume(.display(model.a)) }
                Button("失败场景应用 A") { model.runtime.apply(model.invalid, to: model.a) }
                Button(model.fixtureSet.loopingButton) { model.runtime.apply(model.looping, to: model.a) }
            }
            HStack {
                Button("停止 A") { model.runtime.stop(.display(model.a)) }
                Button("重新启用 A") { model.runtime.reenable(.display(model.a)) }
                Button("停止全部") { model.runtime.stop(.allDisplays) }
            }
            Text(model.runtime.lastFailure?.message ?? "无失败").foregroundStyle(.secondary)
            Divider()
            Text(model.desktopStatus)
            HStack {
                Button("启用实际桌面 Scene") { model.startDesktop() }
                Button("暂停桌面") { model.pauseDesktop() }
                Button("继续桌面") { model.resumeDesktop() }
                Button("停止桌面") { model.stopDesktop() }
            }
            Text(model.fixtureSet.note)
                .font(.caption).foregroundStyle(.secondary)
        }.padding(24)
    }
}

@MainActor
private final class SceneAcceptanceHost: DesktopContentHost {
    let view = NSView()
    func present(_ contentView: NSView) -> Bool {
        view.subviews.forEach { $0.removeFromSuperview() }
        contentView.frame = view.bounds; contentView.autoresizingMask = [.width, .height]
        view.addSubview(contentView); return true
    }
    func stop() { view.subviews.forEach { $0.removeFromSuperview() } }
}
private struct SceneAcceptanceHostView: NSViewRepresentable {
    let host: SceneAcceptanceHost
    func makeNSView(context: Context) -> NSView { host.view }
    func updateNSView(_ view: NSView, context: Context) {}
}

enum SceneAcceptanceFixtures {
    struct Projects { let warm: URL; let cool: URL; let invalid: URL }
    /// Small scenes in Wallpaper Engine's own format: a coloured background, a scripted text line and a particle
    /// emitter. The invalid one points its background at a model that does not exist; `looping` is warm with a
    /// script that never returns.
    static func create(in root: URL) throws -> Projects {
        let warm = root.appendingPathComponent("warm"), cool = root.appendingPathComponent("cool"), invalid = root.appendingPathComponent("invalid")
        for (folder, color, name) in [(warm, [0.92, 0.35, 0.12], "KINETIC · SCENE"), (cool, [0.12, 0.5, 0.82], "独立 Scene Runtime"), (invalid, [0, 0, 0], "invalid")] {
            func write(_ path: String, _ value: Any) throws {
                let target = folder.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]).write(to: target)
            }
            try write("project.json", ["type": "scene", "file": "scene.json"])
            let image = folder == invalid ? "models/missing-engine-resource.json" : "models/background.json"
            var objects: [[String: Any]] = [["id": 1, "image": image, "origin": "480 270 0", "size": "960 540 0"],
                ["id": 2, "text": ["value": name], "font": "systemfont_Helvetica", "pointsize": 45,
                 "origin": ["value": "480 270 0", "script": "export function update(value){value.x=480+80*Math.sin(engine.runtime);return value;}"],
                 "size": "780 80 0"]]
            if folder != invalid { objects.append(["id": 3, "particle": "particles/sparks.json", "origin": "480 150 0"]) }
            try write("scene.json", ["camera": ["center": "0 0 0"],
                "general": ["orthogonalprojection": ["width": 960, "height": 540], "clearcolor": "0.03 0.05 0.08"], "objects": objects])
            try write("models/background.json", ["material": "materials/background.json"])
            try write("materials/background.json", ["passes": [["shader": "solidcolor", "blending": "disabled",
                "constantshadervalues": ["g_Color": color + [1]]]]])
            try write("materials/spark.json", ["passes": [["shader": "genericparticle", "blending": "additive"]]])
            try write("particles/sparks.json", ["material": "materials/spark.json", "maxcount": 128,
                "emitter": [["name": "sphererandom", "rate": 12]],
                "initializer": [["name": "lifetimerandom", "min": 2, "max": 2], ["name": "velocityrandom", "min": "-64 24 0", "max": "64 80 0"],
                                ["name": "sizerandom", "min": 3, "max": 7]],
                "operator": [["name": "movement"], ["name": "alphafade", "fadeintime": 0.2, "fadeouttime": 0.4]]])
        }
        let looping = root.appendingPathComponent("looping")
        try FileManager.default.copyItem(at: warm, to: looping)
        let loopingURL = looping.appendingPathComponent("scene.json")
        var scene = try JSONSerialization.jsonObject(with: Data(contentsOf: loopingURL)) as! [String: Any]
        var objects = scene["objects"] as! [[String: Any]]
        objects[1]["origin"] = ["value": "480 270 0", "script": "export function update(v){while(true){}}"]
        scene["objects"] = objects
        try JSONSerialization.data(withJSONObject: scene).write(to: loopingURL)
        return .init(warm: warm, cool: cool, invalid: invalid)
    }
}
#endif
