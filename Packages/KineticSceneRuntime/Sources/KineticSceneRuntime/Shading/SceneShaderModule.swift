import Foundation

/// A stage is a list of interface variables, private declarations and functions. Balanced groups
/// remain in the syntax tree until the Metal emitter lowers calls, output arguments and subscripts.
struct SceneShaderModule {
    indirect enum Syntax: Equatable {
        case word(String)
        case group(String, [Syntax])

        var word: String? { if case let .word(value) = self { return value }; return nil }
        func group(_ opener: String) -> [Self]? {
            if case let .group(kind, nodes) = self, kind == opener { return nodes }
            return nil
        }
        static func parse(_ tokens: [String]) throws -> [Self] {
            var stack = [(String, [Self])](), nodes = [Self]()
            let closes = [")":"(", "]":"[", "}":"{"]
            for token in tokens {
                if ["(", "[", "{"].contains(token) {
                    guard stack.count < 96 else { throw SceneRuntimeError.budgetExceeded("shader syntax depth") }
                    stack.append((token, nodes))
                    nodes = []
                } else if let opener = closes[token] {
                    guard let (kind, parent) = stack.popLast(), kind == opener else { throw SceneRuntimeError.malformed("shader \(token)") }
                    let node = Self.group(kind, nodes)
                    nodes = parent
                    nodes.append(node)
                } else { nodes.append(.word(token)) }
            }
            guard stack.isEmpty else { throw SceneRuntimeError.malformed("shader grouping") }
            return nodes
        }
    }

    struct Variable: Equatable {
        let type: String
        let name: String
        let count: Int?
        let annotation: SceneJSON
    }
    struct Function {
        let result: String, name: String
        let parameters: [Syntax], body: [Syntax]
    }

    var uniforms = [Variable]()
    var varyings = [Variable]()
    var attributes = [Variable]()
    var geometryInputs = [Variable]()
    var geometryOutputs = [Variable]()
    var geometryCapacity: Int?
    var functions = [Function]()
    var globals = [[Syntax]]()
    var requirements: Set<String>
    private static let precision = ["lowp", "mediump", "highp"]

    init(_ source: SceneShaderSource) throws {
        requirements = source.requirements
        var declaration = [Syntax]()
        var nodes = try Syntax.parse(source.tokens.filter { !Self.precision.contains($0) })
        if nodes.contains(.word("cbuffer")) || nodes.contains(.word("Texture2D")) ||
            nodes.contains(where: { $0.group("{")?.contains(.word("SV_POSITION")) == true }) {
            var semantics = SceneShaderSemantics(stage: ((source.entryPath ?? "") as NSString).pathExtension)
            nodes = try semantics.lower(nodes)
        }
        for node in nodes {
            if let body = node.group("{"), declaration.last?.group("(") != nil {
                if let annotation = declaration.first?.group("["), annotation.first?.word == "maxvertexcount",
                   annotation.count == 2, let value = annotation[1].group("(") {
                    var expression = try SceneShaderCondition(value.compactMap(\.word).joined(separator: " "))
                    let capacity = try expression.evaluate()
                    guard (1...1024).contains(capacity) else { throw SceneRuntimeError.budgetExceeded("geometry output count") }
                    geometryCapacity = Int(capacity)
                    declaration.removeFirst()
                }
                guard declaration.count == 3, let result = declaration[0].word, let name = declaration[1].word,
                      let parameters = declaration[2].group("(") else { throw SceneRuntimeError.unsupported("shader function signature") }
                functions.append(.init(result: result, name: name, parameters: parameters, body: body))
                declaration.removeAll(keepingCapacity: true)
            } else if node.word == ";" {
                defer { declaration.removeAll(keepingCapacity: true) }
                guard let storage = declaration.first?.word else { continue }
                if ["uniform", "varying", "attribute", "in", "out"].contains(storage) {
                    guard declaration.count >= 3, let type = declaration[1].word, let name = declaration[2].word,
                          SceneShaderSource.identifier(name) else { throw SceneRuntimeError.malformed("shader variable") }
                    var count: Int?
                    if declaration.count > 3 {
                        guard declaration.count == 4, let subscriptNodes = declaration[3].group("[") else {
                            throw SceneRuntimeError.malformed("shader variable \(name)")
                        }
                        let spelling = subscriptNodes.compactMap(\.word).joined(separator: " ")
                        var expression = try SceneShaderCondition(spelling)
                        let size = try expression.evaluate()
                        guard (1...65_536).contains(size) else { throw SceneRuntimeError.budgetExceeded("shader array \(name)") }
                        count = Int(size)
                    }
                    let variable = Variable(type: type, name: name, count: count, annotation: source.parameters[name] ?? .null)
                    switch storage {
                    case "uniform": try Self.insert(variable, into: &uniforms)
                    case "attribute": try Self.insert(variable, into: &attributes)
                    case "in": try Self.insert(variable, into: &geometryInputs)
                    case "out": try Self.insert(variable, into: &geometryOutputs)
                    default: try Self.insert(variable, into: &varyings)
                    }
                } else {
                    globals.append(declaration)
                }
            } else { declaration.append(node) }
        }
        guard declaration.isEmpty else { throw SceneRuntimeError.malformed("shader declaration terminator") }
        if requirements.contains("LightingV1") {
            for name in ["sceneLightPosition", "sceneLightEnergy", "sceneLightAxis"] {
                try Self.insert(.init(type: "vec4", name: name, count: 8, annotation: .null), into: &uniforms)
            }
        }
        guard functions.contains(where: { $0.name == "main" }) else { throw SceneRuntimeError.malformed("shader main") }
    }

    private static func insert(_ variable: Variable, into fields: inout [Variable]) throws {
        if let prior = fields.first(where: { $0.name == variable.name }) {
            guard prior.type == variable.type, prior.count == variable.count else { throw SceneRuntimeError.malformed("shader variable \(variable.name)") }
        } else { fields.append(variable) }
    }
}
