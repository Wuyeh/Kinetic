import XCTest
import Metal
import AVFoundation
import simd
@testable import KineticSceneRuntime

final class SceneMeshMediaTests: XCTestCase {
    private func root() throws -> URL {
        guard let path = ProcessInfo.processInfo.environment["KINETIC_ENGINE_ASSETS"] else { throw XCTSkip("Set KINETIC_ENGINE_ASSETS for model and font resources") }
        return URL(fileURLWithPath:path).appendingPathComponent("assets")
    }
    func testSharingEndsWithLastMeshAndDeviceBuffer() throws {
        let path = try root().appendingPathComponent("scenes/particleelementpreviews/collisionmodel/models/sphere/sphere.mdl")
        let bytes = try Data(contentsOf:path), gpu = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        weak var observed: SceneMeshResource?
        try autoreleasepool {
            let a = try SceneMeshResource.load(bytes,device:gpu,limits:.init())
            let b = try SceneMeshResource.load(Data(bytes),device:gpu,limits:.init())
            XCTAssertTrue(a === b); observed = a
            let inputs = ["a_Position","a_Normal"]
            let v1 = try a.vertexBuffer(mesh:0,attributes:inputs,skin:[],device:gpu,limits:.init())
            let v2 = try b.vertexBuffer(mesh:0,attributes:inputs,skin:[],device:gpu,limits:.init())
            XCTAssertTrue(v1 === v2)
        }
        XCTAssertNil(observed)
    }
    func testMovieFramesLoopAndMalformedMediaFails() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".mp4")
        defer { try? FileManager.default.removeItem(at:url) }
        let writer = try AVAssetWriter(outputURL:url,fileType:.mp4)
        let input = AVAssetWriterInput(mediaType:.video,outputSettings:[AVVideoCodecKey:AVVideoCodecType.h264,AVVideoWidthKey:64,AVVideoHeightKey:64])
        let adapter = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput:input,sourcePixelBufferAttributes:nil)
        writer.add(input)
        XCTAssertTrue(writer.startWriting()); writer.startSession(atSourceTime:.zero)
        for frame in 0..<4 {
            var image: CVPixelBuffer?
            XCTAssertEqual(CVPixelBufferCreate(nil,64,64,kCVPixelFormatType_32BGRA,nil,&image),kCVReturnSuccess)
            let pixel = try XCTUnwrap(image)
            CVPixelBufferLockBaseAddress(pixel,[])
            let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixel))
            for y in 0..<64 {
                let row = base.advanced(by:y*CVPixelBufferGetBytesPerRow(pixel)).assumingMemoryBound(to:UInt32.self)
                for x in 0..<64 { row[x] = frame < 2 ? 0xFFFF0000 : 0xFF00FF00 }
            }
            CVPixelBufferUnlockBaseAddress(pixel,[])
            let deadline = Date().addingTimeInterval(4)
            while !input.isReadyForMoreMediaData && Date() < deadline { try await Task.sleep(nanoseconds:5_000_000) }
            XCTAssertTrue(adapter.append(pixel,withPresentationTime:CMTime(value:Int64(frame),timescale:4)))
        }
        writer.endSession(atSourceTime:CMTime(value:1,timescale:1)); input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status,.completed)
        let gpu = try XCTUnwrap(MTLCreateSystemDefaultDevice()), bytes = try Data(contentsOf:url)
        let movie = try SceneMovieTexture(bytes,device:gpu,limits:.init(),available:1_048_576)
        // A texture file can hold the stream as its one level without setting the video flag.
        var tex = Data()
        func tag(_ text: String) { tex.append(contentsOf: text.utf8); tex.append(0) }
        func word(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { tex.append(contentsOf: $0) } }
        tag("TEXV0005"); tag("TEXI0001"); for value: UInt32 in [0,0,64,64,64,64,0] { word(value) }
        tag("TEXB0003"); word(1); word(UInt32.max); word(1); word(64); word(64); word(0)
        word(UInt32(bytes.count)); word(UInt32(bytes.count)); tex.append(bytes)
        XCTAssertNotNil(try SceneGPUTexture.upload(tex,device:gpu,limits:.init(),available:SceneLimits().maximumResidentBytes).movie)
        func pixel() -> [UInt8] {
            var p = [UInt8](repeating:0,count:4)
            p.withUnsafeMutableBytes { movie.texture.getBytes($0.baseAddress!,bytesPerRow:4,from:MTLRegionMake2D(0,0,1,1),mipmapLevel:0) }
            return p
        }
        let first = pixel()
        try movie.advance(to:0.75); XCTAssertNotEqual(first,pixel())
        try movie.advance(to:1); XCTAssertEqual(first,pixel())
        XCTAssertThrowsError(try SceneMovieTexture(Data(),device:gpu,limits:.init(),available:1_048_576))
    }

    func testModelLightingAndTextResources() async throws {
        let base = try root(), gpu = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:128,height:128,mipmapped:false)
        desc.storageMode = .shared; desc.usage = [.renderTarget,.shaderRead]
        let target = try XCTUnwrap(gpu.makeTexture(descriptor:desc))
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:temporary,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:temporary) }
        let source = base.appendingPathComponent("scenes/particleelementpreviews/collisionmodel")
        for path in ["models","materials"] { try FileManager.default.copyItem(at:source.appendingPathComponent(path),to:temporary.appendingPathComponent(path)) }
        try Data(#"{"type":"scene"}"#.utf8).write(to:temporary.appendingPathComponent("project.json"))
        var samples = [[UInt8]]()
        for intensity in [0,4] {
            let json = """
            {"general":{"ambientcolor":"0 0 0","skylightcolor":"0 0 0","clearcolor":"0 0 0","orthogonalprojection":{"width":256,"height":256}},"objects":[{"id":1,"model":"models/sphere/sphere.mdl","origin":"128 128 0","scale":"0.67 0.67 0.67"},{"id":2,"light":"ldirectional","color":"1 1 1","intensity":\(intensity)}]}
            """
            try Data(json.utf8).write(to:temporary.appendingPathComponent("scene.json"))
            let engine = try ScenePlaybackEngine(root:temporary,engineAssets:base,limits:.init(),viewport:CGSize(width:128,height:128))
            try await engine.render(into:target,time:0,pointer:.init(repeating:0.5))
            var pixels = [UInt8](repeating:0,count:128*128*4)
            pixels.withUnsafeMutableBytes { target.getBytes($0.baseAddress!,bytesPerRow:512,from:MTLRegionMake2D(0,0,128,128),mipmapLevel:0) }
            samples.append(pixels)
            await engine.dispose()
        }
        let changed = zip(samples[0],samples[1]).filter { $0.0 != $0.1 }.count
        XCTAssertGreaterThan(changed,100)
        for folder in ["presets/clock/previewclock","presets/clock/preview3dclock","presets/countdown/previewcountdown"] {
            let engine = try ScenePlaybackEngine(root:base.appendingPathComponent(folder),engineAssets:base,limits:.init(),viewport:CGSize(width:128,height:128))
            try await engine.render(into:target,time:0,pointer:.zero)
            await engine.dispose()
        }
    }
}
