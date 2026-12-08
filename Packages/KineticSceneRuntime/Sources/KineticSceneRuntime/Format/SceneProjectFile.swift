import Foundation

/// A manifest value is also the on-disk representation used by the app's property presets.
public enum ScenePropertyValue: Hashable, Codable, Sendable {
    case bool(Bool), number(Double), string(String)

    init?(_ field: SceneJSON) {
        switch field {
        case .bool(let v): self = .bool(v)
        case .number(let v): self = .number(v)
        case .string(let v): self = .string(v)
        default: return nil
        }
    }

    public init(from decoder: Decoder) throws {
        let scalar = try decoder.singleValueContainer()
        if let text = try? scalar.decode(String.self) { self = .string(text) }
        else if let flag = try? scalar.decode(Bool.self) { self = .bool(flag) }
        else { self = .number(try scalar.decode(Double.self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var scalar = encoder.singleValueContainer()
        switch self {
        case let .string(text): try scalar.encode(text)
        case let .bool(flag): try scalar.encode(flag)
        case let .number(number): try scalar.encode(number)
        }
    }

    public var boolValue: Bool? {
        guard case let .bool(flag) = self else { return nil }
        return flag
    }

    public var numberValue: Double? {
        if case let .number(value) = self { return value }
        if case let .string(text) = self { return Double(text) }
        return nil
    }

    public var stringValue: String {
        switch self {
        case .string(let text): return text
        case .bool(let flag): return String(flag)
        case .number(let number):
            if let integer = Int64(exactly: number) { return String(integer) }
            return String(number)
        }
    }

    public static func conditionLiteral(_ raw: String) -> Self {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let flag = Bool(text) { return .bool(flag) }
        if let value = Double(text), value.isFinite { return .number(value) }
        if text.count >= 2, let first = text.first, first == text.last, first == "'" || first == "\"" {
            return .string(String(text.dropFirst().dropLast()))
        }
        return .string(text)
    }

    public func looselyMatches(_ other: Self) -> Bool {
        if let a = numberValue, let b = other.numberValue { return a == b }
        return stringValue == other.stringValue
    }
}

public struct SceneProperty: Identifiable, Equatable, Sendable {
    public struct Option: Equatable, Sendable {
        public let title: String
        public let value: ScenePropertyValue
    }

    public var id: String { key }
    public let key: String
    public let kind: String
    public let title: String
    public let defaultValue: ScenePropertyValue?
    public let minimum: Double?
    public let maximum: Double?
    public let step: Double?
    public let options: [Option]
    let condition: String?
    let order: Double?
    let index: Double?
    let precision: Double?
    let fraction: Bool?
    let fileType: String?
}

struct SceneProjectFile {
    let title: String?
    let entry: String
    let type: String
    let preview: String?
    let dependencies: [String]
    let properties: [SceneProperty]
    let defaults: [String: ScenePropertyValue]

    static let languages = ["zh-Hans", "zh-CN", "en"]
    private static let kinds: Set<String> = ["bool", "slider", "combo", "color", "textinput", "text",
        "file", "directory", "scenetexture", "usershortcut", "group"]

    static func read(_ data: Data, limits: SceneLimits = .init(),
                     languages: [String] = Self.languages) throws -> Self {
        let manifest = try SceneJSON.parse(data, limits: limits)
        guard let fields = manifest.object else { throw SceneRuntimeError.malformed("project.json") }
        guard fields["type"] == nil || manifest["type"].string != nil,
              fields["file"] == nil || manifest["file"].string != nil else {
            throw SceneRuntimeError.malformed("project.json")
        }
        let general = manifest["general"]
        let rawProperties = general["properties"]
        guard rawProperties == .null || rawProperties.object != nil else {
            throw SceneRuntimeError.malformed("Scene properties manifest")
        }
        let rows = rawProperties.object ?? [:]
        guard rows.count <= ScenePropertySchema.maximumProperties else {
            throw SceneRuntimeError.budgetExceeded("Scene properties")
        }
        let localized = languages.compactMap { general["localization"][$0].object }
        func authored(_ text: String) -> String {
            for table in localized {
                if let translated = table[text]?.string { return translated }
            }
            return text
        }
        func label(_ text: String, fallback: String) -> String {
            var result = text
            let prefix = "ui_browse_properties_"
            if result.hasPrefix(prefix) {
                result = result.dropFirst(prefix.count).split(separator: "_").map { $0.capitalized }.joined(separator: " ")
            }
            result = result.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&amp;", with: "&").trimmingCharacters(in: .whitespacesAndNewlines)
            return result.isEmpty ? fallback : result
        }
        var values = [String: ScenePropertyValue]()
        var controls = [SceneProperty]()
        for (key, row) in rows where row.object != nil {
            let value = ScenePropertyValue(row["value"])
            values[key] = value
            let rawKind = row["type"].string?.lowercased() ?? ""
            let caption = authored(row["text"].string ?? key)
            if rawKind == "text", caption.range(of: #"<\s*(a\b|img\b)"#, options: [.regularExpression, .caseInsensitive]) != nil {
                continue
            }
            let options = (row["options"].array ?? []).compactMap { option -> SceneProperty.Option? in
                guard let value = ScenePropertyValue(option["value"]) else { return nil }
                let name = authored(option["label"].string ?? value.stringValue)
                return .init(title: label(name, fallback: value.stringValue), value: value)
            }
            func numeric(_ key: String) -> Double? { ScenePropertyValue(row[key])?.numberValue }
            controls.append(.init(key: key, kind: kinds.contains(rawKind) ? rawKind : "unsupported",
                                  title: label(caption, fallback: key), defaultValue: value,
                                  minimum: numeric("min"), maximum: numeric("max"), step: numeric("step"), options: options,
                                  condition: row["condition"].string, order: numeric("order"), index: numeric("index"),
                                  precision: numeric("precision"), fraction: row["fraction"].bool, fileType: row["fileType"].string))
        }
        controls.sort {
            let lhs = ($0.order ?? $0.index ?? .infinity, $0.index ?? .infinity, $0.key)
            let rhs = ($1.order ?? $1.index ?? .infinity, $1.index ?? .infinity, $1.key)
            return lhs < rhs
        }
        let dependencyIDs = (manifest["dependencies"].array ?? []).compactMap { ScenePropertyValue($0)?.stringValue }
        return try Self(title: manifest["title"].string, entry: ScenePath.canonical(manifest["file"].string ?? "scene.json"),
                        type: manifest["type"].string?.lowercased() ?? "scene",
                        preview: manifest["preview"].string.map(ScenePath.canonical),
                        dependencies: dependencyIDs.map(ScenePath.canonical), properties: controls, defaults: values)
    }
}
