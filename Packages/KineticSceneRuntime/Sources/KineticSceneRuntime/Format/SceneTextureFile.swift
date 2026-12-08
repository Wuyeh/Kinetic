import Compression
import Foundation

/// A Wallpaper Engine `.tex` file split into its parts. Nothing is decoded here: block-compressed and raw
/// pixel levels, embedded pictures (PNG, JPEG …) and video streams are handed on as stored, and LZ4 levels
/// are inflated only when a caller asks for them, so reading a large animated texture costs its index, not
/// its pixels.
///
/// Layout (little-endian, every tag is eight ASCII characters and a zero byte):
/// - `TEXV`: container tag.
/// - `TEXI`: pixel format, option bits, storage size (the allocated texture), picture size (the part of
///   it that holds the image) and the image's average colour. A volume texture (option bit 6, used for
///   colour lookup cubes) has its depth before the colour, and its picture is the slices side by side.
/// - `TEXB` 1–4: picture count, then for each picture its levels from largest to smallest. Revision 2 adds
///   the LZ4 flag and inflated size per level, revision 3 the embedded picture type, revision 4 a video flag;
///   the levels of a video carry three extra words and a zero-terminated string each, and the levels of
///   a volume texture have a depth after their height.
/// - `TEXS` 1–3 (animated textures): frame count, then per frame the picture it is cut from, its duration and
///   a rectangle given as an origin and two edge vectors — integers in revision 1, floats later. Revision 3
///   starts with the size of the animation the frames were packed from.
struct SceneTextureFile: Sendable {
    struct Options: OptionSet, Sendable {
        let rawValue: UInt32
        static let nearest = Options(rawValue: 1 << 0)
        static let clamp = Options(rawValue: 1 << 1)
        static let animated = Options(rawValue: 1 << 2)
        static let volume = Options(rawValue: 1 << 6)
    }

    enum Content: Sendable, Equatable {
        /// Levels are pixels in the header's format.
        case pixels
        /// Each level is a complete image file (PNG, JPEG, GIF …) of that level's size.
        case picture
        /// The single level is an MPEG-4 stream.
        case video
    }

    struct Level: Sendable {
        let width: Int
        let height: Int
        /// Size once inflated; equal to `stored.count` for a level that is not LZ4-compressed.
        let byteCount: Int
        let isCompressed: Bool
        let stored: Data

        /// The level's bytes, inflated when stored with LZ4. `budget` caps the inflated size.
        func bytes(budget: Int) throws -> Data {
            guard isCompressed else { return stored }
            guard byteCount > 0, byteCount <= budget else { throw SceneRuntimeError.budgetExceeded("TEX decompression") }
            var output = Data(count: byteCount)
            let written = output.withUnsafeMutableBytes { target in
                stored.withUnsafeBytes { source in
                    compression_decode_buffer(target.bindMemory(to: UInt8.self).baseAddress!, byteCount,
                                              source.bindMemory(to: UInt8.self).baseAddress!, stored.count, nil, COMPRESSION_LZ4_RAW)
                }
            }
            guard written == byteCount else { throw SceneRuntimeError.malformed("TEX LZ4 payload") }
            return output
        }
    }

    struct Frame: Sendable, Equatable {
        /// Index into `pictures`.
        let picture: Int
        let seconds: Float
        /// The frame's corner and its two edges, in pixels of the picture. A frame stored upright has
        /// `across == (width, 0)` and `down == (0, height)`; a rotated one has the off-axis parts set.
        let origin: SIMD2<Float>
        let across: SIMD2<Float>
        let down: SIMD2<Float>
    }

    let containerRevision: Int
    let headerRevision: Int
    let pictureRevision: Int
    let formatCode: UInt32
    var format: SceneTextureFormat? { SceneTextureFormat(rawValue: formatCode) }
    let options: Options
    let storageWidth: Int
    let storageHeight: Int
    let pictureWidth: Int
    let pictureHeight: Int
    /// Number of slices of a volume texture; 1 otherwise.
    let depth: Int
    /// The image's average colour as stored (red in the low byte).
    let averageColor: UInt32
    let content: Content
    /// One level chain per stored picture; an animated texture has several.
    let pictures: [[Level]]
    let frames: [Frame]
    /// Size of the animation the frames were packed from, when the file records it.
    let animationSize: SIMD2<Float>?
    /// Bytes after the last block this reader understands.
    let trailingByteCount: Int

    var isAnimated: Bool { pictures.count > 1 || !frames.isEmpty }
    var duration: Float { frames.reduce(0) { $0 + $1.seconds } }

    static func isTextureFile(_ data: Data) -> Bool { data.starts(with: Data("TEXV".utf8)) }

    static func read(_ data: Data, limits: SceneLimits) throws -> SceneTextureFile {
        var input = Cursor(data: data)
        let containerRevision = try input.revision(of: "TEXV")
        let headerRevision = try input.revision(of: "TEXI")
        let formatCode = try input.unsigned()
        let options = Options(rawValue: try input.unsigned())
        let storageWidth = try input.count(), storageHeight = try input.count()
        let pictureWidth = try input.count(), pictureHeight = try input.count()
        let depth = options.contains(.volume) ? try input.count() : 1
        let averageColor = try input.unsigned()
        guard storageWidth > 0, storageHeight > 0, (1...4_096).contains(depth) else {
            throw SceneRuntimeError.malformed("TEX dimensions")
        }
        try SceneTexture.validateSize(storageWidth, storageHeight, limits: limits)

        let pictureRevision = try input.revision(of: "TEXB")
        guard (1...4).contains(pictureRevision) else { throw SceneRuntimeError.unsupported("TEXB revision \(pictureRevision)") }
        let pictureCount = try input.count()
        guard (1...4_096).contains(pictureCount) else { throw SceneRuntimeError.malformed("TEX picture count") }
        var content = Content.pixels
        if pictureRevision >= 3, try input.unsigned() != UInt32.max { content = .picture }
        if pictureRevision >= 4, try input.unsigned() == 1 { content = .video }

        var pictures: [[Level]] = []
        pictures.reserveCapacity(pictureCount)
        var inflatedTotal = 0
        for _ in 0..<pictureCount {
            let levelCount = try input.count()
            guard (1...32).contains(levelCount) else { throw SceneRuntimeError.malformed("TEX mip count") }
            var levels: [Level] = []
            levels.reserveCapacity(levelCount)
            for _ in 0..<levelCount {
                if content == .video {
                    _ = try input.unsigned(); _ = try input.unsigned()
                    try input.skipText()
                    _ = try input.unsigned()
                }
                let width = try input.count(), height = try input.count()
                if options.contains(.volume), try input.count() > depth { throw SceneRuntimeError.malformed("TEX mip depth") }
                guard width > 0, height > 0, width <= storageWidth, height <= storageHeight else {
                    throw SceneRuntimeError.malformed("TEX mip geometry")
                }
                var compressed = false, inflated = 0
                if pictureRevision >= 2 {
                    let flag = try input.unsigned()
                    guard flag <= 1 else { throw SceneRuntimeError.unsupported("TEX compression") }
                    compressed = flag == 1
                    inflated = try input.count()
                }
                let storedCount = try input.count()
                let stored = try input.slice(storedCount)
                let byteCount = compressed ? inflated : storedCount
                inflatedTotal += byteCount
                guard inflatedTotal >= 0 else { throw SceneRuntimeError.budgetExceeded("TEX bytes") }
                levels.append(Level(width: width, height: height, byteCount: byteCount, isCompressed: compressed, stored: stored))
            }
            pictures.append(levels)
        }

        var frames: [Frame] = [], animationSize: SIMD2<Float>?
        if input.remaining >= 9, input.peekTag(hasPrefix: "TEXS") {
            let revision = try input.revision(of: "TEXS")
            guard (1...3).contains(revision) else { throw SceneRuntimeError.unsupported("TEXS revision \(revision)") }
            let frameCount = try input.count()
            guard (1...4_096).contains(frameCount) else { throw SceneRuntimeError.malformed("TEX frame count") }
            if revision == 3 { animationSize = SIMD2(Float(try input.count()), Float(try input.count())) }
            func number() throws -> Float { revision == 1 ? Float(try input.signed()) : try input.float() }
            for _ in 0..<frameCount {
                let picture = try input.count()
                let seconds = try input.float()
                let x = try number(), y = try number()
                let acrossX = try number(), acrossY = try number(), downX = try number(), downY = try number()
                guard picture < pictures.count else { throw SceneRuntimeError.malformed("TEX frame picture") }
                guard [seconds, x, y, acrossX, acrossY, downX, downY].allSatisfy(\.isFinite), seconds >= 0 else {
                    throw SceneRuntimeError.malformed("TEX frame geometry")
                }
                frames.append(Frame(picture: picture, seconds: seconds, origin: SIMD2(x, y),
                                    across: SIMD2(acrossX, acrossY), down: SIMD2(downX, downY)))
            }
        }
        return SceneTextureFile(containerRevision: containerRevision, headerRevision: headerRevision,
                                pictureRevision: pictureRevision, formatCode: formatCode, options: options,
                                storageWidth: storageWidth, storageHeight: storageHeight,
                                pictureWidth: pictureWidth, pictureHeight: pictureHeight, depth: depth,
                                averageColor: averageColor, content: content,
                                pictures: pictures, frames: frames, animationSize: animationSize,
                                trailingByteCount: input.remaining)
    }

    /// Little-endian reader over the file's bytes; payloads are returned as slices that share its storage.
    private struct Cursor {
        let data: Data
        private var position: Int
        init(data: Data) { self.data = data; position = data.startIndex }
        var remaining: Int { data.endIndex - position }

        mutating func slice(_ count: Int) throws -> Data {
            guard count >= 0, count <= remaining else { throw SceneRuntimeError.malformed("truncated TEX") }
            defer { position += count }
            return data[position..<(position + count)]
        }
        mutating func unsigned() throws -> UInt32 {
            let bytes = try slice(4)
            return bytes.enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (UInt32($1.offset) * 8) }
        }
        mutating func signed() throws -> Int32 { Int32(bitPattern: try unsigned()) }
        mutating func float() throws -> Float { Float(bitPattern: try unsigned()) }
        /// A size or count: a word that must fit a non-negative 31-bit value.
        mutating func count() throws -> Int {
            let value = try unsigned()
            guard value <= UInt32(Int32.max) else { throw SceneRuntimeError.malformed("TEX count") }
            return Int(value)
        }
        func peekTag(hasPrefix prefix: String) -> Bool {
            remaining >= prefix.utf8.count && data[position..<(position + prefix.utf8.count)].elementsEqual(prefix.utf8)
        }
        /// Reads a nine-byte tag such as `TEXB0003` + zero and returns its number.
        mutating func revision(of prefix: String) throws -> Int {
            let bytes = try slice(9)
            guard bytes.last == 0, let text = String(data: bytes.dropLast(), encoding: .ascii), text.hasPrefix(prefix),
                  text.dropFirst(prefix.count).allSatisfy(\.isNumber), let revision = Int(text.dropFirst(prefix.count)) else {
                throw SceneRuntimeError.malformed("TEX tag, expected \(prefix)")
            }
            return revision
        }
        mutating func skipText() throws {
            while true {
                guard remaining > 0 else { throw SceneRuntimeError.malformed("truncated TEX text") }
                defer { position += 1 }
                if data[position] == 0 { return }
            }
        }
    }
}
