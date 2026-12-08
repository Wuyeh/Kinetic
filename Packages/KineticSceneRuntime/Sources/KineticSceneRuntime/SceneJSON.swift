import Foundation
import CoreFoundation

public indirect enum SceneJSON: Sendable, Equatable {
    case null, bool(Bool), number(Double), string(String), array([SceneJSON]), object([String: SceneJSON])
    public subscript(_ key: String) -> SceneJSON { if case .object(let fields) = self { return fields[key] ?? .null }; return .null }
    public var object: [String: SceneJSON]? { if case .object(let value) = self { return value }; return nil }
    public var array: [SceneJSON]? { if case .array(let value) = self { return value }; return nil }
    public var string: String? { if case .string(let value) = self { return value }; return nil }
    public var number: Double? { if case .number(let value) = self { return value }; return nil }
    public var bool: Bool? { if case .bool(let value) = self { return value }; return nil }
    public var seed: SceneJSON { if object?["value"] != nil { return self["value"] }; return self }

    public static func parse(_ data: Data, limits: SceneLimits = .init()) throws -> SceneJSON {
        try limits.validate()
        guard data.count <= limits.maximumJSONBytes else { throw SceneRuntimeError.budgetExceeded("JSON bytes") }
        let data = strict(data)
        var depth = 0, inString = false, escaped = false
        // Reject excessive nesting before JSONSerialization constructs the object graph.
        for byte in data {
            if inString {
                if escaped { escaped = false } else if byte == 92 { escaped = true } else if byte == 34 { inString = false }
            } else if byte == 34 { inString = true }
            else if byte == 123 || byte == 91 {
                depth += 1
                guard depth <= limits.maximumJSONDepth else { throw SceneRuntimeError.budgetExceeded("JSON nesting") }
            } else if byte == 125 || byte == 93 { depth -= 1 }
        }
        let raw: Any
        do { raw = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) }
        catch { throw SceneRuntimeError.malformed("invalid JSON") }
        var nodes = 0
        func convert(_ raw: Any) throws -> SceneJSON {
            nodes += 1
            guard nodes <= limits.maximumJSONNodes else { throw SceneRuntimeError.budgetExceeded("JSON node count") }
            if raw is NSNull { return .null }
            if let value = raw as? String { return .string(value) }
            if let value = raw as? NSNumber {
                if CFGetTypeID(value) == CFBooleanGetTypeID() { return .bool(value.boolValue) }
                guard value.doubleValue.isFinite else { throw SceneRuntimeError.malformed("non-finite JSON number") }
                return .number(value.doubleValue)
            }
            if let value = raw as? [Any] { return .array(try value.map(convert)) }
            if let value = raw as? [String: Any] { return .object(try value.mapValues(convert)) }
            throw SceneRuntimeError.malformed("invalid JSON value")
        }
        return try convert(raw)
    }

    /// Wallpaper Engine's own files are not always strict JSON: its editor writes `//` and `/* */` comments
    /// (a commented-out key in an effect, for example) and leaves a comma before a closing bracket. Both are
    /// removed outside string literals, along with a UTF-8 byte order mark; everything else is left for the
    /// strict parser to judge. Strict input is returned untouched.
    static func strict(_ data: Data) -> Data {
        let bytes = [UInt8](data)
        let slash = UInt8(ascii: "/"), star = UInt8(ascii: "*"), quote = UInt8(ascii: "\""), backslash = UInt8(ascii: "\\")
        let comma = UInt8(ascii: ","), newline = UInt8(ascii: "\n")
        let hasMark = bytes.starts(with: [0xEF, 0xBB, 0xBF])
        var needsWork = hasMark
        if !needsWork {
            var inString = false, escaped = false, afterComma = false
            scan: for (index, byte) in bytes.enumerated() {
                if inString {
                    if escaped { escaped = false } else if byte == backslash { escaped = true } else if byte == quote { inString = false }
                    continue
                }
                switch byte {
                case quote: inString = true; afterComma = false
                case slash where index + 1 < bytes.count && (bytes[index + 1] == slash || bytes[index + 1] == star):
                    needsWork = true; break scan
                case comma: afterComma = true
                case UInt8(ascii: "}"), UInt8(ascii: "]"):
                    if afterComma { needsWork = true; break scan }
                case 0x20, 0x09, 0x0A, 0x0D: break
                default: afterComma = false
                }
            }
        }
        guard needsWork else { return data }
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var index = hasMark ? 3 : 0
        var inString = false, escaped = false
        var pendingComma: Int?  // position in `output` of a comma not yet followed by a value
        var last: UInt8 = 0     // last byte outside strings that was not white space
        while index < bytes.count {
            let byte = bytes[index]
            if inString {
                output.append(byte)
                if escaped { escaped = false } else if byte == backslash { escaped = true } else if byte == quote { inString = false }
                index += 1
                continue
            }
            if byte == slash, index + 1 < bytes.count, bytes[index + 1] == slash {
                while index < bytes.count, bytes[index] != newline { index += 1 }
                continue
            }
            if byte == slash, index + 1 < bytes.count, bytes[index + 1] == star {
                index += 2
                while index + 1 < bytes.count, !(bytes[index] == star && bytes[index + 1] == slash) { index += 1 }
                index = min(bytes.count, index + 2)
                output.append(0x20)
                continue
            }
            switch byte {
            case quote: inString = true; pendingComma = nil; last = byte
            case comma:
                // Only a comma that follows a value can be a trailing one; `{,}` and `,,` stay invalid.
                let followsValue = last != 0 && last != comma && last != UInt8(ascii: "{") && last != UInt8(ascii: "[")
                pendingComma = followsValue ? output.count : nil
                last = byte
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                if let position = pendingComma { output[position] = 0x20 }
                pendingComma = nil; last = byte
            case 0x20, 0x09, 0x0A, 0x0D: break
            default: pendingComma = nil; last = byte
            }
            output.append(byte)
            index += 1
        }
        return Data(output)
    }
}
