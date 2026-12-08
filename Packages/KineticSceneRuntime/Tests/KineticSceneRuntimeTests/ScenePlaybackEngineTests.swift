import XCTest
import Metal
@testable import KineticSceneRuntime

final class ScenePlaybackEngineTests: XCTestCase {
    func testLayerPlacementAndPropertyOverride() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root,withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ["project.json":#"{"general":{"properties":{"enabled":{"type":"bool","value":true}}}}"#,
                     "scene.json":#"{"general":{"orthogonalprojection":{"width":16,"height":16},"clearcolor":"0 0 0"},"objects":[{"id":10,"origin":"4 4 0"},{"id":3,"parent":10,"visible":{"value":true,"user":"enabled"},"image":"model.json","origin":"4 4 0","size":"8 8"}]}"#,
                     "model.json":#"{"material":"mat.json"}"#,
                     "mat.json":#"{"passes":[{"shader":"solidcolor","blending":"translucent","constantshadervalues":{"g_Color":"1 0 0 0.5"}}]}"#]
        for (name,source) in files { try Data(source.utf8).write(to: root.appendingPathComponent(name)) }
        let engine = try ScenePlaybackEngine(root: root,engineAssets: nil,limits: .init(),viewport: CGSize(width: 16,height: 16))
        let target = try target(engine.device)
        try await engine.render(into: target,time: 0,pointer: .zero)
        XCTAssertEqual(Int(pixel(target,8,8)[2]),128,accuracy: 1)
        XCTAssertEqual(pixel(target,0,0),[0,0,0,255])
        await engine.updateProperties(["enabled":.bool(false)])
        try await engine.render(into: target,time: 1,pointer: .zero)
        XCTAssertEqual(pixel(target,8,8),[0,0,0,255])
        await engine.dispose()
        do { try await engine.render(into: target,time: 1,pointer: .zero); XCTFail("Disposed renderer accepted a frame") }
        catch SceneRuntimeError.disposed {}
    }

    func testNamedEffectTargetsAndTimeline() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let files=["project.json":#"{}"#,
                   "scene.json":#"{"general":{"orthogonalprojection":{"width":16,"height":16},"clearcolor":"0 0 0"},"objects":[{"id":1,"image":"model.json","origin":"8 8 0","size":"16 16","alpha":{"value":1,"animation":{"c0":[{"frame":0,"value":0},{"frame":30,"value":1}],"options":{"length":30,"fps":30,"mode":"once"}}},"effects":[{"file":"effect.json"}]}]}"#,
                   "model.json":#"{"material":"red.json"}"#,
                   "red.json":#"{"passes":[{"shader":"solidcolor","constantshadervalues":{"g_Color":"1 0 0 1"}}]}"#,
                   "green.json":#"{"passes":[{"shader":"solidcolor","constantshadervalues":{"g_Color":"0 1 0 1"}}]}"#,
                   "effect.json":#"{"fbos":[{"name":"_rt_saved","format":"rgba8888","scale":2}],"passes":[{"command":"copy","source":"previous","target":"_rt_saved"},{"material":"green.json"},{"command":"swap","source":"previous","target":"_rt_saved"}]}"#]
        for (k,v) in files { try Data(v.utf8).write(to:root.appendingPathComponent(k)) }
        let engine=try ScenePlaybackEngine(root:root,engineAssets:nil,limits:.init(),viewport:CGSize(width:16,height:16))
        let output=try target(engine.device)
        try await engine.render(into:output,time:0.5,pointer:.zero)
        let p=pixel(output,8,8)
        XCTAssertEqual(p[1],0);XCTAssertEqual(Int(p[2]),128,accuracy:1)
        await engine.dispose()
        let bytes=await engine.residentBytes
        XCTAssertEqual(bytes,0)
    }

    func testMaterialTexturePropertyAndBudgetedTrack() throws {
        var pass=SceneFile.PassOverride()
        pass.textures=["base",nil]
        pass.userTextures=[.null,.object(["name":.string("movie")])]
        XCTAssertEqual(pass.resolvingTextures(["movie":.string("custom.mp4")]),["base","custom.mp4"])
        XCTAssertEqual(pass.resolvingTextures([:]),["base",nil])
        let data=Data(#"{"options":{"fps":1,"length":2,"mode":"mirror"},"c0":[{"frame":0,"value":0},{"frame":2,"value":10}]}"#.utf8)
        let value=try SceneJSON.parse(data)
        var budget=1
        XCTAssertThrowsError(try SceneKeyframes(value,limit:&budget))
        budget=2
        let track=try SceneKeyframes(value,limit:&budget)
        XCTAssertEqual(track.sample(time:3,seed:.number(0)),.number(5))
    }

    private func target(_ device: MTLDevice, size: Int = 16) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,width: size,height: size,mipmapped: false)
        d.storageMode = .shared
        d.usage = [.renderTarget,.shaderRead]
        return try XCTUnwrap(device.makeTexture(descriptor: d))
    }
    private func pixel(_ t: MTLTexture,_ x: Int,_ y: Int) -> [UInt8] {
        var p = [UInt8](repeating: 0,count: 4)
        p.withUnsafeMutableBytes { t.getBytes($0.baseAddress!,bytesPerRow: 4,from: MTLRegionMake2D(x,y,1,1),mipmapLevel: 0) }
        return p
    }
    private func assets() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["KINETIC_ENGINE_ASSETS"] else { throw XCTSkip("Set KINETIC_ENGINE_ASSETS for render corpus") }
        let folder = URL(fileURLWithPath: path,isDirectory: true)
        return folder.lastPathComponent == "assets" ? folder : folder.appendingPathComponent("assets",isDirectory: true)
    }

    func testUploadTextureCorpus() throws {
        let root = try assets(), device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let walk = try XCTUnwrap(FileManager.default.enumerator(at: root,includingPropertiesForKeys: nil))
        var verified = 0, counts = [String:Int]()
        for case let file as URL in walk where file.pathExtension == "tex" {
            try autoreleasepool {
                let data = try Data(contentsOf: file)
                let model = try SceneTextureFile.read(data,limits: .init())
                guard model.content != .video else { return }
                do {
                    let sample = try SceneGPUTexture.upload(data,device: device,limits: .init(),available: SceneLimits().maximumResidentBytes)
                    XCTAssertEqual(sample.pictures.count,model.pictures.count)
                    if model.options.contains(.volume) { XCTAssertEqual(sample.pictures.first?.textureType,.type3D); counts["volume",default:0] += 1 }
                    if !model.frames.isEmpty { XCTAssertEqual(sample.frameEnds.count,model.frames.count); counts["animated",default:0] += 1 }
                    verified += 1
                } catch { XCTFail("\(file.lastPathComponent): \(error)") }
            }
        }
        XCTAssertGreaterThan(verified,0)
        print("GPU uploaded \(verified) real textures \(counts)")
    }

    func testImageSceneCorpus() async throws {
        let root = try assets()
        let walk = try XCTUnwrap(FileManager.default.enumerator(at: root,includingPropertiesForKeys: nil))
        var verified = 0, failures = [String]()
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let output = try target(device,size: 256)
        for file in walk.allObjects.compactMap({ $0 as? URL }) where file.lastPathComponent == "scene.json" {
            let folder = file.deletingLastPathComponent()
            guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("project.json").path) else { continue }
            let scene = try SceneFile.read(Data(contentsOf: file))
            guard scene.objects.contains(where: { if case .image = $0.content { return true }; return false }),
                  scene.objects.allSatisfy({ switch $0.content { case .image,.light,.group: return true; default: return false } }) else { continue }
            do {
                let engine = try ScenePlaybackEngine(root: folder,engineAssets: root,limits: .init(),viewport: CGSize(width:256,height:256))
                try await engine.render(into: output,time: 0,pointer: .init(repeating:0.5))
                try await engine.render(into: output,time: 2,pointer: .init(repeating:0.5))
                await engine.dispose()
                verified += 1
            } catch { failures.append("\(folder.path.dropFirst(root.path.count+1)) \(error)") }
        }
        for item in failures { print("Image scene failure: \(item)") }
        print("Rendered first and playing frames of \(verified)/\(verified+failures.count) image scenes")
        XCTAssertGreaterThan(verified,0)
        XCTAssertTrue(failures.isEmpty)
    }
}
