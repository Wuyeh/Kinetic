import Foundation

/// Lowers the semantic-bearing HLSL stage ABI to the same interface used by scene materials.
/// Register aliases retain the authored texture/sampler pair even when a texture is sampled twice.
struct SceneShaderSemantics {
    typealias Node = SceneShaderModule.Syntax
    private struct Field {
        let type: String, name: String, semantic: String
        var position: Bool { semantic == "SV_POSITION" }
        var link: String { "semantic_" + semantic }
    }
    private var records = [String: [Field]]()
    private var textures = [String: Int]()
    private var samplers = [String: Int]()
    private var pairs = [String: (Int, Int)]()
    private let stage: String

    init(stage: String) { self.stage = stage }

    mutating func lower(_ input: [Node]) throws -> [Node] {
        var prefix = "", program = [Node](), at = 0
        while at < input.count {
            let item = input[at].word
            if item == "struct", at + 2 < input.count, let name = input[at+1].word, let body = input[at+2].group("{") {
                var fields = [Field]()
                for decl in body.split(separator: .word(";")) {
                    let words = decl.compactMap(\.word)
                    guard words.count == 4, words[2] == ":" else { throw SceneRuntimeError.unsupported("shader semantic field \(name)") }
                    fields.append(.init(type: Self.dialect(words[0]), name: words[1], semantic: words[3].uppercased()))
                }
                records[name] = fields
                if stage != "geom" {
                    prefix += "struct \(name) { " + fields.map { "\($0.type) \($0.name);" }.joined() + " }; "
                }
                at += 3
                if at < input.count, input[at] == .word(";") { at += 1 }
            } else if item == "cbuffer" {
                guard let end = input[at...].firstIndex(where: { $0.group("{") != nil }) else { throw SceneRuntimeError.malformed("shader cbuffer") }
                for field in input[end].group("{")!.split(separator: .word(";")) {
                    guard field.count == 3, field.first == .word("const"), let type = field[field.startIndex + 1].word, let name = field.last?.word else {
                        throw SceneRuntimeError.unsupported("shader cbuffer member")
                    }
                    prefix += "uniform \(Self.dialect(type)) \(name); "
                }
                at = end + 1
            } else if item == "Texture2D" || item == "SamplerState" {
                guard at + 5 < input.count, let name = input[at+1].word, input[at+3] == .word("register"),
                      let word = input[at+4].group("(")?.first?.word, let slot = Int(word.dropFirst()), (0..<16).contains(slot),
                      input[at+5] == .word(";") else { throw SceneRuntimeError.malformed("shader register") }
                if item == "Texture2D" { textures[name] = slot } else { samplers[name] = slot }
                at += 6
            } else {
                program.append(input[at])
                at += 1
            }
        }
        guard let entry = program.firstIndex(of: .word("main")), entry > 0, entry+2 < program.count,
              let parameters = program[entry+1].group("("), let result = program[entry-1].word else {
            throw SceneRuntimeError.malformed("HLSL entry point")
        }
        var wrapper = ""
        if stage == "geom" {
            guard parameters.count >= 4, let record = parameters[1].word, let incoming = records[record],
                  let stream = parameters.last?.word, let angle = parameters.firstIndex(of: .word("<")),
                  angle+1 < parameters.count, let outName = parameters[angle+1].word, let outgoing = records[outName] else {
                throw SceneRuntimeError.malformed("HLSL geometry interface")
            }
            for field in incoming { prefix += "in \(field.type) \(field.name); " }
            for field in outgoing { prefix += "out \(field.type) \(field.name); " }
            program[entry+1] = .group("(", [])
            program = try rewrite(program, aliases: [record:"VS_OUTPUT",outName:"PS_INPUT",stream:"sceneEmitter"])
        } else {
            guard parameters.count == 2, let record = parameters[0].word, let incoming = records[record],
                  let outgoing = records[result] else { throw SceneRuntimeError.malformed("HLSL stage interface") }
            program[entry] = .word("authoredEntry")
            wrapper = "void main() { \(record) inputData; "
            for field in incoming {
                let variable = stage == "vert" ? field.name : field.position ? "gl_Position" : field.link
                if stage == "vert" || !field.position { prefix += "\(stage == "vert" ? "attribute" : "varying") \(field.type) \(variable); " }
                wrapper += "inputData.\(field.name) = \(variable); "
            }
            wrapper += "\(result) resultData = authoredEntry(inputData); "
            for field in outgoing {
                let variable = stage == "frag" ? "gl_FragColor" : field.position ? "gl_Position" : field.link
                if stage == "vert" && !field.position { prefix += "varying \(field.type) \(variable); " }
                wrapper += "\(variable) = resultData.\(field.name); "
            }
            wrapper += "}"
            program = try rewrite(program, aliases: [:])
        }
        for name in pairs.keys.sorted() { prefix += "uniform sampler2D \(name); " }
        return try Node.parse(SceneShaderSource.lex(prefix)) + program + Node.parse(SceneShaderSource.lex(wrapper))
    }

    private static func dialect(_ word: String) -> String {
        switch word {
        case "float2": return "vec2"
        case "float3": return "vec3"
        case "float4": return "vec4"
        case "float4x4": return "mat4"
        case "float3x3": return "mat3"
        default: return word
        }
    }

    private mutating func rewrite(_ nodes: [Node], aliases: [String: String]) throws -> [Node] {
        var result = [Node](), at = 0
        while at < nodes.count {
            if let word = nodes[at].word, let slot = textures[word], at+3 < nodes.count, nodes[at+1] == .word("."),
               let method = nodes[at+2].word, let args = nodes[at+3].group("(") {
                if method == "GetDimensions" {
                    let key = "sceneImage\(slot)State0"
                    pairs[key] = (slot, 0)
                    result += [.word(key), .word("."), .word("GetDimensions"), .group("(", try rewrite(args, aliases: aliases))]
                } else {
                    guard ["SampleLevel","Sample"].contains(method), args.count >= 3, let first = args[0].word,
                          let sampler = samplers[first], args[1] == .word(",") else { throw SceneRuntimeError.unsupported("HLSL texture method \(method)") }
                    let key = "sceneImage\(slot)State\(sampler)"
                    pairs[key] = (slot, sampler)
                    let call = [.word(key), Node.word(",")] + (try rewrite(Array(args.dropFirst(2)), aliases: aliases))
                    result += [.word(method == "SampleLevel" ? "texSample2DLod" : "texSample2D"), .group("(",call)]
                }
                at += 4
                continue
            }
            if nodes[at] == .word("TriangleStream"), at+3 < nodes.count, nodes[at+1] == .word("<"), nodes[at+3] == .word(">") {
                result.append(.word("SceneStrip")); at += 4; continue
            }
            switch nodes[at] {
            case .word("static"): break
            case let .word(word): result.append(.word(aliases[word] ?? Self.dialect(word)))
            case let .group(op, children): result.append(.group(op,try rewrite(children, aliases: aliases)))
            }
            at += 1
        }
        return result
    }
}
