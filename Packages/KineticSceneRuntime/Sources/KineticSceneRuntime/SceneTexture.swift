import Compression
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Metal

enum SceneTextureFormat: UInt32, Sendable {
    case rgba = 0, bc3 = 4, bc2 = 6, bc1 = 7, rg = 8, r = 9, bc7 = 12, rgb10a2 = 13
    var metal: MTLPixelFormat {
        switch self {
        case .rgba: return .rgba8Unorm
        case .bc3: return .bc3_rgba
        case .bc2: return .bc2_rgba
        case .bc1: return .bc1_rgba
        case .rg: return .rg8Unorm
        case .r: return .r8Unorm
        case .bc7: return .bc7_rgbaUnorm
        case .rgb10a2: return .rgb10a2Unorm
        }
    }
    var isBlockCompressed: Bool { [.bc1, .bc2, .bc3, .bc7].contains(self) }
    func rowBytes(_ width: Int) -> Int {
        if isBlockCompressed { return ((width + 3) / 4) * (self == .bc1 ? 8 : 16) }
        return width * (self == .r ? 1 : self == .rg ? 2 : 4)
    }
    func byteCount(width: Int, height: Int) -> Int { rowBytes(width) * (isBlockCompressed ? (height + 3) / 4 : height) }
}

struct SceneTexture: Sendable {
    struct Mip: Sendable { let width: Int; let height: Int; let bytes: Data }
    let format: SceneTextureFormat
    let mips: [Mip]
    let logicalSize: SIMD2<Float>
    let clamp: Bool
    let nearest: Bool
    var residentBytes: Int { mips.reduce(0) { $0 + $1.bytes.count } }

    static func decode(_ data: Data, limits: SceneLimits) throws -> SceneTexture {
        if data.starts(with: Data("TEXV".utf8)) { return try decodeTEX(data, limits: limits) }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else {
            throw SceneRuntimeError.unsupported("raster / animated texture format")
        }
        try validateSize(width, height, limits: limits)
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else {
            throw SceneRuntimeError.malformed("raster pixels")
        }
        guard image.width == width, image.height == height else { throw SceneRuntimeError.malformed("raster dimensions changed") }
        return try raster(image, limits: limits)
    }

    static func raster(_ image: CGImage, limits: SceneLimits) throws -> SceneTexture {
        let width = image.width, height = image.height
        try validateSize(width, height, limits: limits)
        var bytes = Data(count: width * height * 4)
        let success = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: .init(x: 0, y: 0, width: width, height: height))
            // GPU uses straight-alpha sampling for TEX and raster alike.
            let pointer = buffer.bindMemory(to: UInt8.self)
            for pixel in stride(from: 0, to: pointer.count, by: 4) {
                let alpha = Int(pointer[pixel + 3])
                if alpha > 0 && alpha < 255 {
                    for component in 0..<3 { pointer[pixel + component] = UInt8(min(255, Int(pointer[pixel + component]) * 255 / alpha)) }
                }
            }
            return true
        }
        guard success else { throw SceneRuntimeError.graphics("raster allocation") }
        return .init(format: .rgba, mips: [.init(width: width, height: height, bytes: bytes)],
                     logicalSize: SIMD2(Float(width), Float(height)), clamp: true, nearest: false)
    }

    /// Windows fonts the Mac does not have, mapped to the closest installed family.
    private static let windowsFonts = ["consolas": "Menlo", "lucida console": "Menlo", "cascadia mono": "Menlo",
                                       "cascadia code": "Menlo", "segoe ui": "Helvetica Neue", "calibri": "Helvetica Neue",
                                       "tahoma": "Verdana", "segoe ui emoji": "Apple Color Emoji"]

    /// A system font named by the scene (`systemfont_<name>`). Wallpaper Engine authors pick from the fonts of
    /// Windows, so a name the Mac lacks takes its nearest Mac family, or else the system font, instead of failing.
    static func installedFont(_ name: String, size: CGFloat) -> CTFont {
        func named(_ family: String) -> CTFont? {
            let font = CTFontCreateWithName(family as CFString, size, nil)
            let actual = CTFontCopyPostScriptName(font) as String, found = CTFontCopyFamilyName(font) as String
            return actual.caseInsensitiveCompare(family) == .orderedSame || found.caseInsensitiveCompare(family) == .orderedSame ? font : nil
        }
        if let font = named(name) { return font }
        if let family = windowsFonts[name.lowercased()], let font = named(family) { return font }
        return CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
    }

    /// - Parameters:
    ///   - pointSize: the height of the font's em square in texture pixels.
    ///   - alignment: how the lines of a paragraph sit beside each other (`left`, `center` or `right`).
    static func text(_ text: String, font: String, pointSize: Float, size: SIMD2<Float>?, limits: SceneLimits, fontData: Data? = nil,
                     alignment: String = "left") throws -> SceneTexture {
        guard (1...2_200).contains(pointSize) else { throw SceneRuntimeError.budgetExceeded("text point size") }
        let ctFont: CTFont
        if let data = fontData {
            guard let descriptors = CTFontManagerCreateFontDescriptorsFromData(data as CFData) as? [CTFontDescriptor],
                  descriptors.count == 1, let descriptor = descriptors.first else { throw SceneRuntimeError.malformed("Scene font data") }
            // No global font registration: the descriptor lives only in this Scene preparation.
            ctFont = CTFontCreateWithFontDescriptor(descriptor, CGFloat(pointSize), nil)
        } else {
            ctFont = installedFont(font, size: CGFloat(pointSize))
        }
        var side: CTTextAlignment = alignment == "center" ? .center : alignment == "right" ? .right : .left
        let paragraph = withUnsafePointer(to: &side) { pointer in
            CTParagraphStyleCreate([CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: pointer)], 1)
        }
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): ctFont,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1),
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph
        ]
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let setter = CTFramesetterCreateWithAttributedString(attributed)
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil,
            CGSize(width: size.map { CGFloat($0.x) } ?? 4_096, height: 4_096), nil)
        // A free-standing raster leaves a quarter em on every side, because some faces draw past the line height they declare.
        // Its middle is the middle of the text from the top of the first line to the last baseline: what hangs below the
        // baseline does not count towards centring, so the same room is added above.
        let margin = size == nil ? ceil(CGFloat(pointSize) / 4) : 0
        let hang = size == nil ? ceil(CTFontGetDescent(ctFont) + CTFontGetLeading(ctFont)) : 0
        let block = CGSize(width: ceil(size.map { CGFloat($0.x) } ?? max(1, suggested.width + 4)),
                           height: ceil(size.map { CGFloat($0.y) } ?? max(1, suggested.height + 2)))
        let width = Int(block.width + margin * 2)
        let height = Int(block.height + margin * 2 + (size == nil ? hang + 2 : 0))
        try validateSize(width, height, limits: limits)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw SceneRuntimeError.graphics("text allocation")
        }
        let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: CGRect(x: margin, y: margin, width: block.width, height: block.height), transform: nil), nil)
        CTFrameDraw(frame, context)
        guard let image = context.makeImage() else { throw SceneRuntimeError.graphics("text rasterization") }
        return try raster(image, limits: limits)
    }

    static func validateSize(_ width: Int, _ height: Int, limits: SceneLimits) throws {
        guard width > 0, height > 0, width <= limits.maximumTextureEdge, height <= limits.maximumTextureEdge else {
            throw SceneRuntimeError.budgetExceeded("texture dimensions \(width)×\(height)")
        }
        guard width <= limits.maximumTextureBytes / 4 / height else { throw SceneRuntimeError.budgetExceeded("decoded texture bytes") }
    }

    /// The bounded runtime draws one still image per texture; animated, video and volume textures are left
    /// to a tier that can play them.
    private static func decodeTEX(_ data: Data, limits: SceneLimits) throws -> SceneTexture {
        let file = try SceneTextureFile.read(data, limits: limits)
        guard file.containerRevision == 5, file.headerRevision == 1 else {
            throw SceneRuntimeError.unsupported("TEX container / info version")
        }
        guard let format = file.format else { throw SceneRuntimeError.unsupported("TEX format \(file.formatCode)") }
        guard !file.options.contains(.volume) else { throw SceneRuntimeError.unsupported("volume TEX") }
        guard file.pictures.count == 1 else { throw SceneRuntimeError.unsupported("animated TEX images") }
        guard file.content != .video else { throw SceneRuntimeError.unsupported("video TEX") }
        guard file.frames.isEmpty, file.trailingByteCount == 0 else { throw SceneRuntimeError.unsupported("TEX trailing animation data") }
        let levels = file.pictures[0]
        guard levels.count <= 14 else { throw SceneRuntimeError.malformed("TEX mip count") }
        if file.content == .picture {
            // Each level of an embedded picture (PNG / JPEG …) is its own image file; the first is the full picture.
            var first: Data?
            for level in levels {
                guard !level.stored.isEmpty, level.stored.count <= limits.maximumAssetBytes else {
                    throw SceneRuntimeError.budgetExceeded("TEX stored bytes")
                }
                let bytes = try level.bytes(budget: limits.maximumTextureBytes)
                guard !SceneTextureFile.isTextureFile(bytes) else { throw SceneRuntimeError.malformed("nested TEX payload") }
                if first == nil { first = Data(bytes) }
            }
            return try decode(first!, limits: limits)
        }
        var mips: [Mip] = [], total = 0
        for (index, level) in levels.enumerated() {
            guard level.width == max(1, file.storageWidth >> index), level.height == max(1, file.storageHeight >> index) else {
                throw SceneRuntimeError.malformed("TEX mip geometry")
            }
            let expected = format.byteCount(width: level.width, height: level.height)
            guard expected <= limits.maximumTextureBytes - total else { throw SceneRuntimeError.budgetExceeded("TEX mip bytes") }
            guard !level.stored.isEmpty, level.stored.count <= limits.maximumAssetBytes else {
                throw SceneRuntimeError.budgetExceeded("TEX stored bytes")
            }
            guard level.byteCount == expected else {
                throw SceneRuntimeError.malformed(level.isCompressed ? "TEX inflated size" : "TEX mip byte count")
            }
            mips.append(.init(width: level.width, height: level.height, bytes: Data(try level.bytes(budget: expected))))
            total += expected
        }
        guard file.pictureWidth > 0, file.pictureHeight > 0, file.pictureWidth <= file.storageWidth,
              file.pictureHeight <= file.storageHeight else { throw SceneRuntimeError.malformed("TEX logical dimensions") }
        return .init(format: format, mips: mips, logicalSize: SIMD2(Float(file.pictureWidth), Float(file.pictureHeight)),
                     clamp: file.options.contains(.clamp), nearest: file.options.contains(.nearest))
    }
}
