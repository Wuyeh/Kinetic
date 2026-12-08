import Foundation

/// Evaluates the expression language of project.json without running scene code.
struct ScenePropertyCondition {
    private var input: Substring
    private let values: [String: ScenePropertyValue]
    private var depth = 0

    static func allows(_ expression: String?, values: [String: ScenePropertyValue]) -> Bool {
        guard let expression, !expression.isEmpty, expression.utf8.count <= 16_384 else { return true }
        var evaluator = Self(input: expression[...], values: values)
        do {
            let value = try evaluator.disjunction()
            return evaluator.remainder.isEmpty ? truth(value) : true
        } catch { return true }
    }

    private enum Syntax: Error { case invalid }

    private var remainder: Substring { input.drop(while: \.isWhitespace) }

    private mutating func take(_ spelling: String) -> Bool {
        let rest = remainder
        guard rest.hasPrefix(spelling) else { return false }
        input = rest.dropFirst(spelling.count)
        return true
    }

    private static func truth(_ value: ScenePropertyValue?) -> Bool {
        switch value {
        case .bool(let v): return v
        case .number(let v): return v != 0
        case .string(let v): return !v.isEmpty
        case nil: return false
        }
    }

    private mutating func disjunction() throws -> ScenePropertyValue? {
        var value = try conjunction()
        while take("||") {
            let right = try conjunction()
            value = .bool(Self.truth(value) || Self.truth(right))
        }
        return value
    }

    private mutating func conjunction() throws -> ScenePropertyValue? {
        var value = try comparison()
        while take("&&") {
            let right = try comparison()
            value = .bool(Self.truth(value) && Self.truth(right))
        }
        return value
    }

    private mutating func comparison() throws -> ScenePropertyValue? {
        let left = try operand()
        for op in ["!==", "===", "!=", "==", "<=", ">=", "<", ">"] where take(op) {
            let right = try operand()
            switch op {
            case "==", "===", "!=", "!==":
                let equal = right.map { left?.looselyMatches($0) == true } ?? (left == nil)
                return .bool(op.hasPrefix("!") ? !equal : equal)
            default:
                guard let a = left?.numberValue, let b = right?.numberValue else { return .bool(false) }
                switch op {
                case "<": return .bool(a < b)
                case ">": return .bool(a > b)
                case "<=": return .bool(a <= b)
                default: return .bool(a >= b)
                }
            }
        }
        return left
    }

    private mutating func operand() throws -> ScenePropertyValue? {
        guard depth < 64 else { throw Syntax.invalid }
        depth += 1
        defer { depth -= 1 }
        if take("!") { return .bool(!Self.truth(try operand())) }
        if take("(") {
            let value = try disjunction()
            guard take(")") else { throw Syntax.invalid }
            return value
        }
        if take("[") {
            var members = [ScenePropertyValue]()
            if !take("]") {
                repeat {
                    guard let member = try operand() else { throw Syntax.invalid }
                    members.append(member)
                } while take(",")
                guard take("]") else { throw Syntax.invalid }
            }
            guard take(".includes"), take("(") else { throw Syntax.invalid }
            let needle = try operand()
            guard take(")") else { throw Syntax.invalid }
            return .bool(needle.map { item in members.contains { $0.looselyMatches(item) } } ?? false)
        }
        input = remainder
        if let quote = input.first, quote == "'" || quote == "\"" {
            input.removeFirst()
            var text = ""
            while let next = input.popFirst() {
                if next == quote { return .string(text) }
                if next == "\\" {
                    guard let escaped = input.popFirst() else { throw Syntax.invalid }
                    text.append(escaped)
                } else { text.append(next) }
            }
            throw Syntax.invalid
        }
        let word = input.prefix { $0.isLetter || $0.isNumber || "_.$-+".contains($0) }
        guard !word.isEmpty else { throw Syntax.invalid }
        input = input[word.endIndex...]
        switch word {
        case "true": return .bool(true)
        case "false": return .bool(false)
        case "null": return nil
        default:
            if let number = Double(word), number.isFinite { return .number(number) }
            let key = word.hasSuffix(".value") ? word.dropLast(6) : word
            guard !key.isEmpty, !key.contains(".") else { throw Syntax.invalid }
            return values[String(key)]
        }
    }
}
