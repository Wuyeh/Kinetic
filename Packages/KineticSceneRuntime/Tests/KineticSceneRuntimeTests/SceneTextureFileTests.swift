import Compression
import Foundation
import XCTest
@testable import KineticSceneRuntime
@testable import KineticWPEEngine

final class SceneTextureFileTests: XCTestCase {
    /// Builds `.tex` bytes field by field.
    private struct Writer {
        var data = Data()
        mutating func tag(_ text: String) { data.append(contentsOf: text.utf8); data.append(0) }
        mutating func word(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        mutating func float(_ value: Float) { word(value.bitPattern) }
        mutating func header(format: UInt32 = 0, options: UInt32 = 0, storage: (UInt32, UInt32), picture: (UInt32, UInt32)) {
            tag("TEXV0005"); tag("TEXI0001")
            word(format); word(options); word(storage.0); word(storage.1); word(picture.0); word(picture.1)
            if options & 0x40 != 0 { word(2) }
            word(0xFF10_2030)
        }
    }

    private func lz4(_ bytes: Data) -> Data {
        var output = Data(count: bytes.count + 64)
        let written = output.withUnsafeMutableBytes { target in
            bytes.withUnsafeBytes { source in
                compression_encode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, target.count,
                                          source.bindMemory(to: UInt8.self).baseAddress!, bytes.count, nil, COMPRESSION_LZ4_RAW)
            }
        }
        return output.prefix(written)
    }

    func testCompressedLevelsAndOptionBitsAreRead() throws {
        let top = Data((0..<64).map { UInt8($0 % 7) }), small = Data(repeating: 9, count: 16)
        var file = Writer()
        file.header(options: 0x43, storage: (4, 4), picture: (8, 4))
        file.tag("TEXB0003"); file.word(1); file.word(UInt32.max)
        file.word(2)
        let packed = lz4(top)
        file.word(4); file.word(4); file.word(2); file.word(1); file.word(UInt32(top.count)); file.word(UInt32(packed.count)); file.data.append(packed)
        file.word(2); file.word(2); file.word(1); file.word(0); file.word(0); file.word(UInt32(small.count)); file.data.append(small)

        let texture = try SceneTextureFile.read(file.data, limits: .init())
        XCTAssertEqual(texture.format, .rgba)
        XCTAssertTrue(texture.options.contains([.nearest, .clamp, .volume]))
        XCTAssertEqual(texture.depth, 2)
        XCTAssertEqual(texture.averageColor, 0xFF10_2030)
        XCTAssertFalse(texture.isAnimated)
        XCTAssertEqual([texture.storageWidth, texture.storageHeight, texture.pictureWidth, texture.pictureHeight], [4, 4, 8, 4])
        XCTAssertEqual(texture.content, .pixels)
        XCTAssertEqual(texture.pictures.count, 1)
        XCTAssertEqual(try texture.pictures[0][0].bytes(budget: 1_024), top)
        XCTAssertEqual(try texture.pictures[0][1].bytes(budget: 1_024), small)
        XCTAssertEqual(texture.trailingByteCount, 0)
        XCTAssertThrowsError(try texture.pictures[0][0].bytes(budget: 8), "inflation respects the caller's budget")
    }

    func testFramesAreReadAsIntegersInTheFirstRevisionAndFloatsLater() throws {
        func animated(revision: Int) -> Data {
            var file = Writer()
            file.header(options: 4, storage: (8, 4), picture: (8, 4))
            file.tag("TEXB0001"); file.word(2)
            for _ in 0..<2 { file.word(1); file.word(8); file.word(4); file.word(128); file.data.append(Data(repeating: 1, count: 128)) }
            file.tag("TEXS000\(revision)"); file.word(2)
            if revision == 3 { file.word(4); file.word(4) }
            for frame in 0..<2 {
                file.word(UInt32(frame)); file.float(0.25)
                let values: [Float] = [Float(frame) * 4, 0, 4, 0, 0, 4]
                for value in values { if revision == 1 { file.word(UInt32(value)) } else { file.float(value) } }
            }
            return file.data
        }
        for revision in 1...3 {
            let texture = try SceneTextureFile.read(animated(revision: revision), limits: .init())
            XCTAssertTrue(texture.isAnimated)
            XCTAssertEqual(texture.frames.count, 2)
            XCTAssertEqual(texture.frames[1], .init(picture: 1, seconds: 0.25, origin: SIMD2(4, 0), across: SIMD2(4, 0), down: SIMD2(0, 4)))
            XCTAssertEqual(texture.duration, 0.5)
            XCTAssertEqual(texture.animationSize, revision == 3 ? SIMD2(4, 4) : nil)
            XCTAssertEqual(texture.trailingByteCount, 0)
        }
    }

    func testEmbeddedPicturesAndVideoAreLabelledNotDecoded() throws {
        var picture = Writer()
        picture.header(storage: (16, 16), picture: (16, 16))
        picture.tag("TEXB0003"); picture.word(1); picture.word(13)
        picture.word(1); picture.word(16); picture.word(16); picture.word(0); picture.word(0); picture.word(5); picture.data.append(Data("\u{89}PNG!".utf8.prefix(5)))
        XCTAssertEqual(try SceneTextureFile.read(picture.data, limits: .init()).content, .picture)

        var video = Writer()
        video.header(storage: (16, 16), picture: (16, 16))
        video.tag("TEXB0004"); video.word(1); video.word(UInt32.max); video.word(1)
        video.word(1); video.word(0); video.word(0); video.data.append(contentsOf: "always".utf8); video.data.append(0); video.word(0)
        video.word(16); video.word(16); video.word(0); video.word(0); video.word(8); video.data.append(Data("....ftyp".utf8))
        let texture = try SceneTextureFile.read(video.data, limits: .init())
        XCTAssertEqual(texture.content, .video)
        XCTAssertEqual(texture.pictures[0][0].stored, Data("....ftyp".utf8))
    }

    func testDamagedFilesAreRejected() throws {
        var file = Writer()
        file.header(storage: (4, 4), picture: (4, 4))
        file.tag("TEXB0001"); file.word(1); file.word(1); file.word(4); file.word(4); file.word(64); file.data.append(Data(repeating: 0, count: 64))
        XCTAssertNoThrow(try SceneTextureFile.read(file.data, limits: .init()))
        for cut in [3, 12, 40, file.data.count - 1] {
            XCTAssertThrowsError(try SceneTextureFile.read(file.data.prefix(cut), limits: .init()), "cut at \(cut)")
        }
        var huge = Writer()
        huge.header(storage: (1 << 20, 4), picture: (4, 4))
        XCTAssertThrowsError(try SceneTextureFile.read(huge.data, limits: .init()))
        var level = Writer()
        level.header(storage: (4, 4), picture: (4, 4))
        level.tag("TEXB0001"); level.word(1); level.word(1); level.word(8); level.word(4); level.word(0)
        XCTAssertThrowsError(try SceneTextureFile.read(level.data, limits: .init()), "a level larger than the texture")
    }

    /// Every texture of the user's Wallpaper Engine copy is read and checked against the reference decoder.
    /// Runs only when `KINETIC_ENGINE_ASSETS` names that folder.
    func testEngineAssetTexturesMatchReferenceDecoder() throws {
        guard let root = ProcessInfo.processInfo.environment["KINETIC_ENGINE_ASSETS"], !root.isEmpty else {
            throw XCTSkip("Set KINETIC_ENGINE_ASSETS to check the engine's own textures.")
        }
        var limits = SceneLimits()
        limits.maximumTextureEdge = 16_384
        limits.maximumTextureBytes = 1_073_741_824
        let walker = try XCTUnwrap(FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil))
        var checked = 0, animated = 0, pictures = 0, videos = 0, volumes = 0, formats: [UInt32: Int] = [:]
        for case let url as URL in walker where url.pathExtension == "tex" {
            let data = try Data(contentsOf: url)
            let name = url.lastPathComponent
            let texture: SceneTextureFile
            do { texture = try SceneTextureFile.read(data, limits: limits) }
            catch { XCTFail("\(name): \(error)"); continue }
            checked += 1
            formats[texture.formatCode, default: 0] += 1
            XCTAssertEqual(texture.trailingByteCount, 0, name)
            if texture.options.contains(.volume) {
                // Colour lookup cubes: the reference decoder does not know the depth fields and misreads these.
                volumes += 1
                XCTAssertEqual(texture.content, .picture, name)
                XCTAssertEqual(texture.pictureWidth, texture.storageWidth * texture.depth, name)
                XCTAssertTrue(texture.pictures[0][0].stored.starts(with: [0x89, 0x50, 0x4E, 0x47]), name)
                continue
            }
            guard case .success(let reference) = WPETexDecoder().extractTexturePayload(data: data) else {
                XCTFail("\(name): the reference decoder rejects a file this reader accepts"); continue
            }
            XCTAssertEqual(Int(texture.formatCode), reference.info.textureFormatCode, name)
            XCTAssertEqual(texture.options.rawValue, reference.info.flags, name)
            XCTAssertEqual(texture.pictureWidth, reference.info.imageWidth, name)
            XCTAssertEqual(texture.pictureHeight, reference.info.imageHeight, name)
            XCTAssertEqual(texture.content == .video, reference.videoPayload != nil, name)
            switch texture.content {
            case .video: videos += 1
            case .picture: pictures += 1
            case .pixels:
                XCTAssertEqual(texture.storageWidth, reference.info.width, name)
                XCTAssertEqual(texture.storageHeight, reference.info.height, name)
                XCTAssertEqual(texture.pictures[0].count, reference.mipmaps.count, name)
                if let level = texture.pictures[0].first, let expected = reference.mipmaps.first {
                    XCTAssertEqual(level.width, expected.width, name)
                    XCTAssertEqual(level.height, expected.height, name)
                    XCTAssertEqual(try level.bytes(budget: limits.maximumTextureBytes), expected.bytes, name)
                }
            }
            if texture.isAnimated {
                animated += 1
                let track = reference.animationTrack
                XCTAssertEqual(texture.frames.isEmpty ? texture.pictures.count : texture.frames.count, track?.frames.count, name)
                for (frame, expected) in zip(texture.frames, track?.frames ?? []) {
                    XCTAssertEqual(frame.picture, expected.imageID, name)
                    // A stored duration of zero means "paced by whoever plays it"; the reference fills in 1/25 s.
                    if frame.seconds > 0 { XCTAssertEqual(Double(frame.seconds), expected.duration, accuracy: 0.0001, name) }
                }
            } else {
                XCTAssertNil(reference.animationTrack, name)
            }
        }
        print("engine textures: \(checked) read, \(animated) animated, \(pictures) embedded pictures, \(videos) videos, \(volumes) volumes, formats \(formats.sorted { $0.key < $1.key })")
        XCTAssertGreaterThan(checked, 0)
    }
}
