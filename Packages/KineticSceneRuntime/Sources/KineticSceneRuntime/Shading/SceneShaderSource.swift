import Foundation

/// Turns an authored stage and its dependencies into a single token stream. Includes use the
/// scene resolver, so project overrides and package entries follow the same rules as textures.
struct SceneShaderSource {
    private(set) var entryPath: String?
    private(set) var files = Set<String>()
    var tokens = [String]()
    var parameters = [String: SceneJSON]()
    var requirements = Set<String>()

    private struct Macro {
        let arguments: [String]?
        let body: [String]
    }
    private struct Branch {
        let parent: Bool
        var taken: Bool
        var active: Bool
    }

    private var macros = [String: Macro]()
    private var openFiles = Set<String>()
    private var inputBytes = 0
    private var outputBytes = 0
    private var expansionBudget: Int
    private let limits: SceneLimits
    private let read: (String) throws -> Data

    init(combos: [String: Int], limits: SceneLimits, read: @escaping (String) throws -> Data) throws {
        self.read = read
        self.limits = limits
        self.expansionBudget = limits.maximumShaderBytes * 24
        guard combos.count <= 256, combos.keys.allSatisfy(Self.identifier) else { throw SceneRuntimeError.malformed("shader combo") }
        for (key, value) in combos { macros[key] = .init(arguments: nil, body: [String(value)]) }
        for i in 0..<16 where macros["TEX\(i)FORMAT"] == nil {
            macros["TEX\(i)FORMAT"] = .init(arguments: nil, body: ["0"])
        }
        for key in ["BONECOUNT", "BLENDROWCOUNT"] where macros[key] == nil { macros[key] = .init(arguments: nil, body: ["1"]) }
        macros["GLSL"] = .init(arguments: nil, body: ["1"])
        // Pictures here have their first row on top and clip space points up, the arrangement shaders mark with `HLSL`: under it
        // they turn a clip-space height into a row of the scene behind them the right way round.
        macros["HLSL"] = .init(arguments: nil, body: ["1"])
    }

    private static let scanner = try! NSRegularExpression(pattern:
        #"[A-Za-z_][A-Za-z0-9_]*|0[xX][A-Fa-f0-9]+[uU]?|(?:[0-9]+(?:\.[0-9]*)?|\.[0-9]+)(?:[eE][+-]?[0-9]+)?[fFuU]?|&&|\|\||==|!=|<=|>=|<<|>>|\+\+|--|[+*/%&|^-]=|[{}()\[\],.;:?~+*/%&|^!<>=-]"#)
    static func identifier(_ s: String) -> Bool {
        guard let first = s.utf8.first, (65...90).contains(first) || (97...122).contains(first) || first == 95 else { return false }
        return s.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || $0 == 95 || (48...57).contains($0) }
    }
    static func lex(_ line: String) throws -> [String] {
        let source = line as NSString
        let full = NSRange(location: 0, length: source.length)
        var at = 0, result = [String]()
        for token in scanner.matches(in: line, range: full) {
            let gap = source.substring(with: NSRange(location: at, length: token.range.location - at))
            guard gap.allSatisfy(\.isWhitespace) else { throw SceneRuntimeError.unsupported("shader token \(gap.prefix(32))") }
            result.append(source.substring(with: token.range))
            at = NSMaxRange(token.range)
        }
        guard source.substring(from: at).allSatisfy(\.isWhitespace) else { throw SceneRuntimeError.malformed("shader token") }
        return result
    }

    /// A backslash at the end of a preprocessor line continues it on the next line. Elsewhere, as in the GLSL
    /// Wallpaper Engine reads, a trailing backslash is plain text: a line comment ending in one hides nothing.
    static func joiningDirectiveContinuations(_ text: String) -> String {
        var output = [String](), directive = false
        for line in text.components(separatedBy: "\n") {
            let starts = line.trimmingCharacters(in: .whitespaces).hasPrefix("#")
            let continues = (directive || starts) && line.hasSuffix("\\") && !line.contains("//")
            if directive, let last = output.popLast() { output.append(last + " " + line) } else { output.append(line) }
            if continues, let last = output.popLast() { output.append(String(last.dropLast())) }
            directive = continues
        }
        return output.joined(separator: "\n")
    }

    /// Block comments become one space each, as in C. A `/*` inside a line comment opens nothing; line comments
    /// stay, since uniform annotations live in them.
    static func withoutBlockComments(_ text: String) -> String {
        var output = String.UnicodeScalarView(), scalars = Array(text.unicodeScalars), index = 0
        var lineComment = false
        while index < scalars.count {
            let c = scalars[index], next = index + 1 < scalars.count ? scalars[index + 1] : " "
            if lineComment {
                if c == "\n" { lineComment = false }
                output.append(c); index += 1
            } else if c == "/", next == "/" {
                lineComment = true
                output.append(c); output.append(next); index += 2
            } else if c == "/", next == "*" {
                // The comment becomes one space; its line breaks stay so error line numbers match the file.
                index += 2
                output.append(" ")
                while index < scalars.count && !(scalars[index] == "*" && index + 1 < scalars.count && scalars[index + 1] == "/") {
                    if scalars[index] == "\n" { output.append("\n") }
                    index += 1
                }
                index += 2
            } else {
                output.append(c); index += 1
            }
        }
        return String(output)
    }

    mutating func load(_ path: String) throws {
        let name = try ScenePath.canonical(path)
        guard openFiles.count < limits.maximumReferenceDepth else { throw SceneRuntimeError.budgetExceeded("shader include depth") }
        guard openFiles.insert(name).inserted else { throw SceneRuntimeError.malformed("shader include cycle") }
        defer { openFiles.remove(name) }
        let bytes = try read(name)
        if entryPath == nil { entryPath = name }
        files.insert(name)
        inputBytes += bytes.count
        guard inputBytes <= limits.maximumShaderBytes else { throw SceneRuntimeError.budgetExceeded("shader source") }
        guard let text = String(data: bytes, encoding: .utf8) else { throw SceneRuntimeError.malformed("shader encoding") }
        let lines = Self.withoutBlockComments(Self.joiningDirectiveContinuations(
            text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")))
            .components(separatedBy: "\n")
        try applyDefaults(lines)
        if openFiles.count == 1 {
            let base = (name as NSString).deletingPathExtension
            for ext in ["frag","vert","geom"] where name != base + "." + ext {
                let sibling = base + "." + ext
                do {
                    let source = try read(sibling)
                    guard source.count <= limits.maximumShaderBytes else { throw SceneRuntimeError.budgetExceeded("shader combo source") }
                    if let text = String(data: source, encoding: .utf8) { try applyDefaults(text.components(separatedBy: .newlines)) }
                } catch SceneRuntimeError.missingAsset(let path) where path == sibling { continue }
            }
        }

        var stack = [Branch]()
        var pending = [String]()
        func flush(_ selfValue: inout Self, _ pending: inout [String]) throws {
            let expanded = try selfValue.expand(pending)
            selfValue.outputBytes += expanded.reduce(0) { $0 + 1 + $1.utf8.count }
            guard selfValue.outputBytes <= selfValue.limits.maximumShaderBytes * 4 else {
                throw SceneRuntimeError.budgetExceeded("shader expanded source")
            }
            selfValue.tokens += expanded
            pending.removeAll(keepingCapacity: true)
        }
        for (number, line) in lines.enumerated() {
            let split = line.range(of: "//")
            let code = (split.map { String(line[..<$0.lowerBound]) } ?? line).trimmingCharacters(in: .whitespaces)
            if code.isEmpty { continue }
            let active = stack.last?.active ?? true
            guard code.hasPrefix("#") else {
                if active {
                    let words = try Self.lex(code)
                    if words.first == "uniform", let split, let end = words.firstIndex(of: ";"), end >= 2 {
                        let annotation = line[split.upperBound...].trimmingCharacters(in: .whitespaces)
                        if annotation.hasPrefix("{"), let field = try? SceneJSON.parse(Data(annotation.utf8)) {
                            let name = words.firstIndex(of: "[").map { words[$0 - 1] } ?? words[end - 1]
                            parameters[name] = field
                        }
                    }
                    pending.append(contentsOf: words)
                }
                continue
            }
            try flush(&self, &pending)
            let raw = code.dropFirst().drop(while: \.isWhitespace)
            let key = raw.prefix { $0.isLetter }
            let body = raw.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
            switch key {
            case "if", "ifdef", "ifndef":
                guard stack.count < 64 else { throw SceneRuntimeError.budgetExceeded("shader conditions") }
                var matched = false
                if active {
                    if key == "if" { matched = try lenientCondition(body) }
                    else { matched = (macros[body] != nil) == (key == "ifdef") }
                }
                stack.append(.init(parent: active, taken: matched, active: matched))
            // Like Wallpaper Engine, a stray #else, #elif or #endif is skipped rather than failing the scene.
            case "else", "elif":
                guard var branch = stack.popLast() else { continue }
                branch.active = branch.parent && !branch.taken
                if key == "elif", branch.active { branch.active = try lenientCondition(body) }
                branch.taken = branch.taken || branch.active
                stack.append(branch)
            case "endif":
                _ = stack.popLast()
            default:
                guard active else { continue }
                switch key {
                case "undef": macros.removeValue(forKey: body)
                case "define": try define(body)
                case "require": requirements.insert(body)
                case "include":
                    guard body.count > 2, body.first == "\"", body.last == "\"" else { throw SceneRuntimeError.malformed("shader include") }
                    let child = try ScenePath.canonical(String(body.dropFirst().dropLast()))
                    let folder = (name as NSString).deletingLastPathComponent
                    let local = folder.isEmpty ? child : folder + "/" + child
                    // Only a missing entry point permits the global include path. Errors inside an include propagate.
                    if local == "shaders/" + child { try load(local) }
                    else {
                        do { try load(local) }
                        catch SceneRuntimeError.missingAsset(let missing) where missing == local { try load("shaders/" + child) }
                    }
                default: throw SceneRuntimeError.unsupported("shader #\(key)")
                }
            }
        }
        // A condition left open at the end of a file closes there.
        try flush(&self, &pending)
    }

    private mutating func applyDefaults(_ lines: [String]) throws {
        // COMBO declarations may follow their first conditional.
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("//"), let mark = trimmed.range(of: "[COMBO]") else { continue }
            let annotation = String(trimmed[mark.upperBound...])
            guard let json = try? SceneJSON.parse(Data(annotation.utf8)), let key = json["combo"].string,
                  Self.identifier(key), macros[key] == nil else { continue }
            let value = SceneField.integer(json["default"]) ?? 0
            macros[key] = .init(arguments: nil, body: [String(value)])
        }

    }

    private mutating func define(_ body: String) throws {
        let name = String(body.prefix { $0.isLetter || $0.isNumber || $0 == "_" })
        guard Self.identifier(name), macros.count < 2048 else { throw SceneRuntimeError.malformed("shader macro") }
        var rest = body.dropFirst(name.count)
        var args: [String]?
        if rest.first == "(" {
            guard let end = rest.firstIndex(of: ")") else { throw SceneRuntimeError.malformed("shader macro parameters") }
            let names = rest[rest.index(after: rest.startIndex)..<end].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard names.count <= 32, names.allSatisfy(Self.identifier), Set(names).count == names.count else { throw SceneRuntimeError.malformed("shader macro parameters") }
            args = names
            rest = rest[rest.index(after: end)...]
        }
        macros[name] = try .init(arguments: args, body: Self.lex(String(rest)))
    }

    /// A condition that cannot be read counts as false, as in Wallpaper Engine; only budgets still stop the shader.
    /// Text after a `;` is not part of the condition.
    private mutating func lenientCondition(_ source: String) throws -> Bool {
        let source = String(source.prefix { $0 != ";" })
        do { return try condition(source) }
        catch SceneRuntimeError.malformed { return false }
        catch SceneRuntimeError.unsupported { return false }
    }

    private mutating func condition(_ source: String) throws -> Bool {
        let words = try Self.lex(source)
        var at = 0, replaced = [String]()
        while at < words.count {
            if words[at] != "defined" { replaced.append(words[at]); at += 1; continue }
            at += 1
            let paren = at < words.count && words[at] == "("
            if paren { at += 1 }
            guard at < words.count, Self.identifier(words[at]) else { throw SceneRuntimeError.malformed("shader defined") }
            replaced.append(macros[words[at]] == nil ? "0" : "1")
            at += 1
            if paren {
                guard at < words.count, words[at] == ")" else { throw SceneRuntimeError.malformed("shader defined") }
                at += 1
            }
        }
        let expanded = try expand(replaced).map { Self.identifier($0) ? "0" : $0 }
        var condition = try SceneShaderCondition(expanded.joined(separator: " "))
        return try condition.evaluate() != 0
    }

    private mutating func expand(_ input: [String], disabled: Set<String> = []) throws -> [String] {
        guard disabled.count < 32 else { throw SceneRuntimeError.budgetExceeded("shader macro depth") }
        var words = input, at = 0, result = [String]()
        while at < words.count {
            let token = words[at]
            at += 1
            expansionBudget -= token.utf8.count + 1
            guard expansionBudget >= 0 else { throw SceneRuntimeError.budgetExceeded("shader macros") }
            guard !disabled.contains(token), let macro = macros[token] else { result.append(token); continue }
            var body = macro.body
            if let names = macro.arguments {
                guard at < words.count, words[at] == "(" else { result.append(token); continue }
                at += 1
                var args = [[String]](), argument = [String](), level = 0
                while at < words.count {
                    let next = words[at]
                    if next == ")", level == 0 { break }
                    if next == ",", level == 0 { args.append(argument); argument = [] }
                    else {
                        argument.append(next)
                        if next == "(" { level += 1 }
                        if next == ")" { level -= 1 }
                    }
                    at += 1
                }
                guard at < words.count else { throw SceneRuntimeError.malformed("shader macro call \(token)") }
                at += 1
                if !argument.isEmpty || !names.isEmpty { args.append(argument) }
                guard args.count == names.count else { throw SceneRuntimeError.malformed("shader macro arity \(token)") }
                let bindings = Dictionary(uniqueKeysWithValues: zip(names, args))
                body = []
                for item in macro.body {
                    let replacement = bindings[item] ?? [item]
                    guard replacement.count <= limits.maximumShaderBytes - body.count else { throw SceneRuntimeError.budgetExceeded("shader substitution") }
                    body += replacement
                }
            }
            var expanded = try expand(body, disabled: disabled.union([token]))
            // As in C, the expansion is read again together with what follows it: `#define BlendDarken BlendDarkenf`
            // makes `BlendDarken(a, b)` a call of the function-like `BlendDarkenf`.
            if let last = expanded.last, !disabled.contains(last), macros[last]?.arguments != nil, at < words.count, words[at] == "(" {
                expanded.removeLast()
                words.insert(last, at: at)
            }
            result += expanded
        }
        return result
    }
}
