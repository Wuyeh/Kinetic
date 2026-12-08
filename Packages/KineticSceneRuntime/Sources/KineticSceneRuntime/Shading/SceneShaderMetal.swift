import Foundation
import Metal

struct SceneShaderMetal {
    enum Stage: String { case vertex, fragment, geometry }
    struct Binding {
        let field: SceneShaderModule.Variable
        let offset: Int
        let stride: Int
    }
    let stage: Stage
    let module: SceneShaderModule
    let bindings: [Binding]
    let bufferLength: Int
    let textureSlots: [String: Int]
    let samplerSlots: [String: Int]
    let metal: String

    init(module: SceneShaderModule, stage: Stage) throws {
        self.stage = stage
        self.module = module
        var members = [Binding](), textures = [String: Int]()
        var samplers = [String: Int]()
        var offset = 0, alignment = 1
        for field in module.uniforms {
            if field.type.hasPrefix("sampler") {
                let pair: (Int, Int)
                if field.name.hasPrefix("g_Texture"), let slot = Int(field.name.dropFirst(9)), field.name == "g_Texture\(slot)" {
                    pair = (slot,slot)
                } else if field.name.hasPrefix("sceneImage") {
                    let parts = String(field.name.dropFirst(10)).components(separatedBy: "State")
                    guard parts.count == 2, let texture = Int(parts[0]), let sampler = Int(parts[1]) else { throw SceneRuntimeError.malformed("shader sampler register") }
                    pair = (texture,sampler)
                } else { throw SceneRuntimeError.unsupported("shader sampler \(field.name)") }
                guard (0..<16).contains(pair.0), (0..<16).contains(pair.1), field.count == nil else { throw SceneRuntimeError.unsupported("shader sampler range") }
                textures[field.name] = pair.0
                samplers[field.name] = pair.1
            } else {
                guard let (size, align) = Self.layout[field.type] else { throw SceneRuntimeError.unsupported("shader uniform \(field.type)") }
                offset = (offset + align - 1) / align * align
                members.append(.init(field: field, offset: offset, stride: size))
                offset += size * (field.count ?? 1)
                alignment = max(alignment, align)
            }
        }
        for texture in module.uniforms where texture.type == "sampler2D" || texture.type == "sampler2DBackBuffer" {
            let key = "sceneBounds" + texture.name
            guard !module.uniforms.contains(where: { $0.name == key }) else { throw SceneRuntimeError.malformed("shader reserved sampling bounds") }
            offset = (offset + 15) / 16 * 16
            members.append(.init(field: .init(type: "vec4", name: key, count: nil, annotation: .null), offset: offset,stride: 16))
            offset += 16
            alignment = 16
        }
        guard offset <= 4 * 1024 * 1024 else { throw SceneRuntimeError.budgetExceeded("shader uniform bytes") }
        bindings = members
        bufferLength = max(4, (offset + alignment - 1) / alignment * alignment)
        textureSlots = textures
        samplerSlots = samplers
        metal = try Self.emit(stage: stage, module: module, uniforms: members, textures: textures, samplers: samplers)
    }

    private static let layout: [String: (Int, Int)] = [
        "float": (4,4), "int": (4,4), "uint": (4,4), "bool": (1,1),
        "vec2": (8,8), "vec3": (16,16), "vec4": (16,16), "uvec4": (16,16),
        "mat3": (48,16), "mat4": (64,16), "mat4x3": (64,16)
    ]
    private static let names = [
        "vec2":"float2", "vec3":"float3", "vec4":"float4", "uvec4":"uint4", "mat3":"float3x3", "mat4":"float4x4", "mat4x3":"float4x3",
        "CAST2":"float2", "CAST3":"float3", "CAST4":"float4", "CAST3X3":"sceneMat3", "CASTU":"uint", "CASTF":"float",
        "SceneStrip":"Strip", "inverse":"sceneInverse", "min":"sceneMin", "max":"sceneMax", "clamp":"sceneClamp", "frac":"fract", "lerp":"mix", "ddx":"dfdx", "ddy":"dfdy", "mod":"sceneMod", "mul":"sceneMul",
        "clip":"sceneClip", "texSample2D":"sceneRead", "texSample3D":"sceneRead", "texSample2DLod":"sceneLod",
        "texLoad2D":"sceneLoad", "texSample2DBackBuffer":"sceneDepth", "texSample2DCompare":"sceneCompare",
        "DECLARE_SAMPLER2D_PARAMETER":"SceneImage", "MAKE_SAMPLER2D_ARGUMENT":"", "sampler2D":"SceneImage",
        "sampler2DBackBuffer":"SceneImage", "sampler2DComparison":"SceneShadow", "sampler3D":"SceneVolume"
    ]
    private static let standard: Set<String> = ["void","float","uint","int","bool","true","false","for","if","else","return",
        "break","continue","const","while","do","struct","switch","case","default","float2","float3","float4",
        "acos","asin","atan","atan2","ceil","clamp","cos","cosh","cross","distance","dot","exp","exp2","floor","fmod","fract",
        "fwidth","length","log","log2","max","min","mix","normalize","pow","reflect","refract","round","rsqrt","saturate",
        "sign","sin","sinh","smoothstep","sqrt","step","tan","tanh","transpose","trunc","abs","all","any"]
    private static func type(_ word: String) -> String { names[word] ?? (standard.contains(word) ? word : "local_" + word) }

    private static func emit(stage: Stage, module: SceneShaderModule, uniforms: [Binding], textures: [String: Int], samplers: [String: Int]) throws -> String {
        let interface = module.attributes + module.varyings
        let resources = module.uniforms.filter { textures[$0.name] != nil }
        guard module.attributes.count <= 31, interface.allSatisfy({ layout[$0.type] != nil && ($0.count ?? 1) <= 32 }),
              module.attributes.allSatisfy({ $0.count == nil }) else {
            throw SceneRuntimeError.unsupported("shader stage interface")
        }
        func declaration(_ v: SceneShaderModule.Variable) -> String {
            "\(type(v.type)) local_\(v.name)" + (v.count.map { "[\($0)]" } ?? "")
        }
        let fields = uniforms.map { declaration($0.field) + ";" }.joined(separator: "\n")
        var output = library + "\nstruct Values { " + (fields.isEmpty ? "uint unused;" : fields) + " };\n"
        if !module.attributes.isEmpty {
            output += "struct Inputs {\n"
            for (i, attr) in module.attributes.enumerated() { output += "\(declaration(attr)) [[attribute(\(i))]];\n" }
            output += "};\n"
        }
        output += "struct Raster { float4 position [[position]];\n"
        func columns(_ v: SceneShaderModule.Variable) -> Int { v.type == "mat3" ? 3 : (v.type == "mat4" ? 4 : 1) }
        for v in module.varyings where v.name != "gl_ViewportIndex" {
            let count = columns(v)
            for i in 0..<(count * (v.count ?? 1)) {
                let key = "wire_" + v.name + "_\(i)"
                let wireType = v.type == "uint" ? "uint" : "float4"
                output += "\(wireType) \(key) [[user(\(key))]];\n"
            }
        }
        output += "};\n"
        if stage == .geometry {
            guard let capacity = module.geometryCapacity else { throw SceneRuntimeError.malformed("geometry capacity") }
            output += "struct local_VS_OUTPUT { " + module.geometryInputs.map { declaration($0) + ";" }.joined() + " };\n"
            output += "struct local_PS_INPUT { " + module.geometryOutputs.map { declaration($0) + ";" }.joined() + " };\n"
            output += "struct Strip { device local_PS_INPUT* out; uint count; void local_Append(local_PS_INPUT v) { if (count<\(capacity)) out[count++]=v; } void local_RestartStrip(){ if(count>0) ends[count-1]=1; } device uchar* ends; };\n"
        }
        output += "struct Shader { constant Values& uniforms;\n"
        for resource in resources { output += "\(declaration(resource));\n" }
        if stage == .geometry { output += "local_VS_OUTPUT local_IN[1]; Strip local_sceneEmitter;\n" }
        for v in interface { output += "\(declaration(v));\n" }
        output += "float4 local_gl_Position, local_gl_FragColor; uint local_gl_InstanceID, local_gl_VertexID; uint fuel = 65536;\n"
        let uniformNames = Set(uniforms.map { $0.field.name })
        if module.requirements.contains("LightingV1") { output += lighting }
        let writer = SceneShaderWriter(module: module, uniforms: uniformNames, name: { word in
            stage == .geometry && word == "OUT" && module.functions.first(where: { $0.name == "main" })?.body.contains(.word("sceneEmitter")) != true ? "local_sceneEmitter" : type(word)
        })
        for nodes in module.globals { output += try writer.write(nodes) + ";\n" }
        for function in module.functions {
            let parameters = try writer.parameters(function.parameters)
            if !parameters.generics.isEmpty { output += "template<" + parameters.generics.map { "typename " + $0 }.joined(separator: ", ") + "> " }
            output += try "\(type(function.result)) local_\(function.name)(\(parameters.list)) {\n" + writer.scoped(to: function).write(function.body) + "\n}\n"
        }
        output += "};\n"
        var arguments = ["constant Values& values [[buffer(1)]]"]
        var usedImages = Set<Int>(), usedStates = Set<Int>()
        for resource in resources {
            let slot = textures[resource.name]!, sampler = samplers[resource.name]!
            let image = resource.type == "sampler3D" ? "texture3d<float>" : resource.type == "sampler2DComparison" ? "depth2d<float>" : "texture2d<float>"
            if usedImages.insert(slot).inserted { arguments.append("\(image) image\(slot) [[texture(\(slot))]]") }
            if usedStates.insert(sampler).inserted { arguments.append("sampler state\(sampler) [[sampler(\(sampler))]]") }
        }
        func resourceArgument(_ field: SceneShaderModule.Variable) -> String {
            let bounds = field.type == "sampler2D" || field.type == "sampler2DBackBuffer" ? ",values.local_sceneBounds" + field.name : ""
            return "{image\(textures[field.name]!),state\(samplers[field.name]!)" + bounds + "}"
        }
        if stage == .geometry, let capacity = module.geometryCapacity {
            arguments += ["device const local_VS_OUTPUT* incoming [[buffer(2)]]", "device local_PS_INPUT* expanded [[buffer(3)]]",
                          "device uint* counts [[buffer(4)]]", "constant uint& primitives [[buffer(5)]]", "device uchar* ends [[buffer(6)]]", "uint id [[thread_position_in_grid]]"]
            let images = resources.map(resourceArgument)
            output += "kernel void sceneStage(" + arguments.joined(separator: ",") + ") { if(id>=primitives) return; "
            output += "Shader state{" + (["values"] + images).joined(separator: ",") + "}; "
            output += "state.local_IN[0]=incoming[id]; size_t start=size_t(id)*\(capacity); state.local_sceneEmitter.out=expanded+start; state.local_sceneEmitter.ends=ends+start; for(uint i=0;i<\(capacity);i++) ends[start+i]=0; state.local_main(); counts[id]=state.local_sceneEmitter.count; }"
            return output
        }
        if stage == .vertex {
            if !module.attributes.isEmpty { arguments.append("Inputs input [[stage_in]]") }
            arguments += ["uint vertexID [[vertex_id]]", "uint instanceID [[instance_id]]"]
        } else { arguments.append("Raster input [[stage_in]]") }
        let resultType = stage == .vertex ? "Raster" : "float4"
        output += "\(stage.rawValue) \(resultType) sceneStage(" + arguments.joined(separator: ", ") + ") {\n"
        let values = ["values"] + resources.map(resourceArgument)
        output += "Shader state{" + values.joined(separator: ",") + "};\n"
        if stage == .vertex {
            output += "state.local_gl_VertexID = vertexID; state.local_gl_InstanceID = instanceID;\n"
            for a in module.attributes { output += "state.local_\(a.name) = input.local_\(a.name);\n" }
        } else { output += "state.local_gl_Position = input.position;\n" }
        func copy(_ v: SceneShaderModule.Variable, outbound: Bool) -> String {
            var code = ""
            for i in 0..<(columns(v) * (v.count ?? 1)) {
                let element = v.count != nil ? "[\(i / columns(v))]" : ""
                let local = "state.local_" + v.name + element + (columns(v) > 1 ? "[\(i % columns(v))]" : "")
                let field = "wire_" + v.name + "_\(i)"
                let lanes = columns(v) > 1 ? columns(v) : v.type == "vec2" ? 2 : v.type == "vec3" ? 3 : v.type == "vec4" ? 4 : 1
                if v.type == "uint" { code += outbound ? "out.\(field) = \(local);\n" : "\(local) = input.\(field);\n" }
                else if outbound {
                    let padding = ["",",0,0,1",",0,1",",1",""][lanes]
                    code += "out.\(field) = float4(\(local)\(padding));\n"
                } else { code += "\(local) = input.\(field).\("xyzw".prefix(lanes));\n" }
            }
            return code
        }
        let varying = module.varyings.filter { $0.name != "gl_ViewportIndex" }
        if stage == .fragment { output += varying.map { copy($0, outbound: false) }.joined() }
        output += "state.local_main();\n"
        if stage == .vertex {
            output += "Raster out{}; out.position = state.local_gl_Position;\n"
            output += varying.map { copy($0, outbound: true) }.joined() + "return out;\n}"
        } else { output += "return state.local_gl_FragColor;\n}" }
        return output
    }

    // Position.w selects directional (0), point (1) or spot (2); energy.w is the effective range.
    // Axis.w stores the outer cone cosine. The caller leaves unused light slots at zero energy.
    private static let lighting = """
    float3 local_PerformLighting_V1(float3 p, float3 albedo, float3 normal, float3 view,
                                    float3 specular, float3 f0, float roughness, float metallic) {
        float3 color=0, n=normalize(normal), v=normalize(view);
        float a=max(0.0025f,roughness*roughness), a2=a*a;
        float nv=max(dot(n,v),0.0001f), k=(roughness+1)*(roughness+1)/8;
        for (uint i=0;i<8;i++) {
            float4 energy=uniforms.local_sceneLightEnergy[i];
            if (all(energy.rgb==0)) continue;
            float4 source=uniforms.local_sceneLightPosition[i], axis=uniforms.local_sceneLightAxis[i];
            float3 delta=source.w==0 ? -source.xyz : source.xyz-p;
            float d=max(length(delta),0.0001f), falloff=source.w==0 ? 1 : saturate(1-d/max(energy.w,0.0001f));
            float3 l=delta/d, h=normalize(v+l);
            if (source.w==2) falloff *= smoothstep(axis.w,min(1.0f,axis.w+0.05f),dot(-l,axis.xyz));
            float nl=saturate(dot(n,l)), nh=saturate(dot(n,h)), vh=saturate(dot(v,h));
            float den=nh*nh*(a2-1)+1; float distribution=a2/(M_PI_F*den*den);
            float3 fresnel=f0+(1-f0)*powr(1-vh,5.0f);
            float vis=0.25f/max((nv*(1-k)+k)*(nl*(1-k)+k),0.0001f);
            color+=energy.rgb*nl*falloff*falloff*((1-fresnel)*(1-metallic)*albedo/M_PI_F+specular*fresnel*distribution*vis);
        }
        return color;
    }
    """

    private static let library = """
    #include <metal_stdlib>
    using namespace metal;
    struct SceneImage { texture2d<float> image; sampler state; float4 bounds; float2 uv(float2 p) const { return bounds.z>0 ? clamp(p,bounds.xy,bounds.zw) : p; } void local_GetDimensions(thread float& w, thread float& h) { w=float(image.get_width()); h=float(image.get_height()); } };
    struct SceneVolume { texture3d<float> image; sampler state; };
    struct SceneShadow { depth2d<float> image; sampler state; };
    inline float4 sceneRead(SceneImage a, float2 uv) { return a.image.sample(a.state, a.uv(uv)); }
    inline float3 sceneRead(SceneVolume a, float3 uv) { return a.image.sample(a.state, uv).rgb; }
    inline float4 sceneLod(SceneImage a, float2 uv, float lod) { return a.image.sample(a.state, a.uv(uv), level(lod)); }
    inline float4 sceneLoad(SceneImage a, float2 uv, float2 size) { return a.image.read(uint2(clamp(uv*size, 0.0f, size-1.0f))); }
    inline float4 sceneDepth(SceneImage a, float2 uv, float2 size) { return sceneLoad(a, uv, size); }
    inline float4 sceneCompare(SceneShadow a, float2 uv, float depth) { return float4(a.image.sample_compare(a.state, uv, depth)); }
    template<typename A, typename B> inline auto sceneMul(A a, B b) -> decltype(b*a) { return b*a; }
    template<typename A, typename B> inline auto sceneMod(A a, B b) -> decltype(a-b*floor(a/b)) { return a-b*floor(a/b); }
    inline float3x3 sceneMat3(float4x4 m) { return float3x3(m[0].xyz,m[1].xyz,m[2].xyz); }
    inline float3x3 sceneMat3(float3x3 m) { return m; }
    inline float3x3 sceneMat3(float4x3 m) { return float3x3(m[0],m[1],m[2]); }
    template<typename A, typename B> inline auto sceneMin(A a, B b) -> decltype(a+b) { using T=decltype(a+b); return min(T(a),T(b)); }
    template<typename A, typename B> inline auto sceneMax(A a, B b) -> decltype(a+b) { using T=decltype(a+b); return max(T(a),T(b)); }
    template<typename A, typename B, typename C> inline auto sceneClamp(A a, B lo, C hi) -> decltype(a+lo+hi) { using T=decltype(a+lo+hi); return clamp(T(a),T(lo),T(hi)); }
    inline float3x3 sceneInverse(float3x3 a) {
        float3 x=cross(a[1],a[2]), y=cross(a[2],a[0]), z=cross(a[0],a[1]); float d=dot(a[0],x);
        return abs(d)<1e-12f ? float3x3(1) : transpose(float3x3(x/d,y/d,z/d));
    }
    inline float4x4 sceneInverse(float4x4 a) {
        float4x4 result(1);
        for (uint j=0;j<4;++j) {
            uint pivot=j;
            for (uint k=j+1;k<4;++k) if (abs(a[k][j])>abs(a[pivot][j])) pivot=k;
            if (abs(a[pivot][j])<1e-12f) return float4x4(1);
            float4 t=a[j]; a[j]=a[pivot]; a[pivot]=t;
            t=result[j]; result[j]=result[pivot]; result[pivot]=t;
            float divisor=a[j][j]; a[j]/=divisor; result[j]/=divisor;
            for (uint k=0;k<4;++k) if (k!=j) { float factor=a[k][j]; a[k]-=factor*a[j]; result[k]-=factor*result[j]; }
        }
        return result;
    }
    inline void sceneClip(float x) { if (x<0) discard_fragment(); }
    """
}

private struct SceneShaderWriter {
    typealias Node = SceneShaderModule.Syntax
    let uniforms: Set<String>
    let name: (String) -> String

    private var widths = [String: Int]()
    private var memberWidths = [String: Int]()
    private var arguments = [String: [Int]]()
    private var outputs = [String: [Int: (type: String, initialize: Bool)]]()
    private static let types = ["float":1, "vec2":2, "vec3":3, "vec4":4, "CAST2":2, "CAST3":3, "CAST4":4]

    init(module: SceneShaderModule, uniforms: Set<String>, name: @escaping (String) -> String) {
        self.uniforms = uniforms
        self.name = name
        widths = Self.types
        widths.merge(["texSample2D":4, "texSample2DLod":4, "texSample3D":3], uniquingKeysWith: { $1 })
        for v in module.geometryInputs + module.geometryOutputs + module.attributes + module.uniforms + module.varyings { widths[v.name] = Self.types[v.type] }
        for field in module.geometryOutputs { memberWidths[field.name] = Self.types[field.type] }
        for f in module.functions {
            widths[f.name] = Self.types[f.result]
            arguments[f.name] = f.parameters.split(separator: .word(",")).map { $0.compactMap { $0.word.flatMap { Self.types[$0] } }.first ?? 0 }
            for (i,p) in f.parameters.split(separator: .word(",")).enumerated() where p.first == .word("out") || p.first == .word("inout") {
                if p.count == 3, let type = p[p.startIndex+1].word { outputs[f.name, default: [:]][i] = (name(type), p.first == .word("inout")) }
            }
        }
    }

    func scoped(to function: SceneShaderModule.Function) -> Self {
        var scope = self
        scope.discover(function.parameters)
        scope.discover(function.body)
        return scope
    }

    private mutating func discover(_ nodes: [Node]) {
        for (i,node) in nodes.enumerated() {
            if let t = node.word, let width = Self.types[t], i+1 < nodes.count, let key = nodes[i+1].word,
               SceneShaderSource.identifier(key) { widths[key] = width }
            if case .group(_, let inner) = node { discover(inner) }
        }
    }

    private func width(_ nodes: [Node], depth: Int = 0) -> Int? {
        guard depth < 64, let last = nodes.last else { return nil }
        if nodes.count >= 2, nodes[nodes.count-2] == .word("."), let field = last.word {
            if field.count <= 4, field.allSatisfy({ "xyzwstpqrgba".contains($0) }) { return field.count }
            return memberWidths[field]
        }
        if nodes.count == 2, nodes[0].word == "mul", let args = last.group("(") {
            let operands = args.split(separator: .word(","))
            if let first = operands.first, let width = width(Array(first), depth: depth+1) { return width }
        }
        for op in ["*", "/","+","-"] {
            if let i = nodes.firstIndex(of: .word(op)), i > 0, let a = width(Array(nodes[..<i]), depth: depth+1) {
                return max(a, width(Array(nodes[(i+1)...]), depth: depth+1) ?? 1)
            }
        }
        if nodes.count == 1, let word = last.word { return widths[word] }
        if nodes.count == 2, last.group("(") != nil, let call = nodes.first?.word { return widths[call] }
        return nil
    }

    private func convert(_ expression: [Node], to target: Int?) throws -> String {
        if let target, target > 1, let index = expression.firstIndex(where: { $0 == .word("+") || $0 == .word("-") }), index > 0 {
            let a = Array(expression[..<index]), b = Array(expression[(index+1)...])
            if let left = width(a), let right = width(b), min(left,right) == target, left != right, max(left,right) > target {
                return try "(" + convert(a, to: target) + " " + expression[index].word! + " " + convert(b, to: target) + ")"
            }
        }
        let value = try write(expression)
        if let target, target > 0, target < 4, let actual = width(expression), actual > target {
            return "(" + value + ")." + "xyzw".prefix(target)
        }
        return value
    }

    /// The parameter list, and the generic types it needs. An array parameter (`float values[16]`) takes whatever
    /// array the caller passes, a uniform array in constant memory or a local one, as a pointer to its elements.
    func parameters(_ nodes: [Node]) throws -> (list: String, generics: [String]) {
        var rendered = [String](), generics = [String]()
        for parameter in nodes.split(separator: .word(",")) {
            var parts = Array(parameter)
            let reference = parts.first == .word("out") || parts.first == .word("inout")
            if reference || parts.first == .word("in") { parts.removeFirst() }
            parts.removeAll { $0 == .word("in") }
            if parts.first == .word("DECLARE_SAMPLER2D_PARAMETER"), parts.count == 2, let arg = parts[1].group("(") {
                rendered.append("SceneImage " + (try write(arg)))
            } else if reference {
                guard parts.count == 2, let t = parts[0].word, let field = parts[1].word else { throw SceneRuntimeError.unsupported("shader output parameter") }
                rendered.append("thread \(name(t))& \(name(field))")
            } else if parts.count == 3, parts[2].group("[") != nil, let field = parts[1].word {
                let generic = "A\(generics.count)"
                generics.append(generic)
                rendered.append("\(generic) \(name(field))")
            } else { rendered.append(try write(parts)) }
        }
        return (rendered.joined(separator: ", "), generics)
    }

    private func remainders(_ input: [Node]) throws -> [Node] {
        var nodes = input, index = 0, rewrites = 0
        while index < nodes.count {
            guard nodes[index] == .word("%"), index > 0, index+1 < nodes.count else { index += 1; continue }
            func operand(_ n: Node) -> Bool {
                guard let word = n.word else { return n.group("(") != nil || n.group("[") != nil }
                return word == "." || SceneShaderSource.identifier(word) || word.first?.isNumber == true
            }
            var lower = index-1, upper = index+1
            if nodes[upper] == .word("-") || nodes[upper] == .word("+") { upper += 1 }
            while upper < nodes.count && operand(nodes[upper]) { upper += 1 }
            while lower > 0 && (operand(nodes[lower-1]) || nodes[lower-1] == .word("*") || nodes[lower-1] == .word("/")) {
                if nodes[lower-1] == .word("return") { break }
                lower -= 1
            }
            let left = Array(nodes[lower..<index]), right = Array(nodes[(index+1)..<upper])
            let lanes = max(width(left) ?? 0,width(right) ?? 0)
            guard !right.isEmpty, lanes>0 else { index += 1; continue }
            let type = lanes==1 ? "float" : "vec"+String(lanes)
            nodes.replaceSubrange(lower..<upper,with:[.word("fmod"),.group("(",[.word(type),.group("(",left),.word(","),.word(type),.group("(",right)])])
            rewrites += 1
            guard rewrites <= 64 else { throw SceneRuntimeError.budgetExceeded("shader remainder expressions") }
            index = lower+2
        }
        return nodes
    }

    func write(_ input: [Node]) throws -> String {
        let nodes = input.contains(.word("%")) ? try remainders(input) : input
        var parts = [String](), previous = ""
        var index = 0
        while index < nodes.count {
            let node = nodes[index]
            index += 1
            switch node {
            case .word(let word):
                if ["=","+=","-=","*=","/="].contains(word), index >= 2 {
                    let lhsEnd = index - 1
                    let swizzle = lhsEnd >= 2 && nodes[lhsEnd-2] == .word(".")
                    let isChannels = swizzle && previous.count <= 4 && previous.allSatisfy { "xyzwrgbastpq".contains($0) }
                    let target = swizzle ? (isChannels ? previous.count : memberWidths[previous]) : widths[previous]
                    let end = nodes[index...].firstIndex { $0 == .word(";") || $0 == .word(",") } ?? nodes.endIndex
                    if let target, let actual = width(Array(nodes[index..<end])), actual > target {
                        parts.append(word)
                        parts.append(try convert(Array(nodes[index..<end]), to: target))
                        index = end
                        previous = ""
                        continue
                    }
                }
                var translated = word
                if SceneShaderSource.identifier(word) {
                    if previous == ".", word.count <= 4, word.allSatisfy({ "xyzwrgba stpq".contains($0) }) { translated = word }
                    else if uniforms.contains(word) { translated = "uniforms.local_" + word }
                    else if word == "discard" { translated = "discard_fragment()" }
                    else { translated = name(word) }
                }
                parts.append(translated)
                previous = word
            case let .group(opener, children):
                let end = opener == "(" ? ")" : opener == "[" ? "]" : "}"
                if opener == "(", let wanted = arguments[previous], !wanted.isEmpty {
                    let args = children.split(separator: .word(",")).map(Array.init)
                    if let refs = outputs[previous], index < nodes.count, nodes[index] == .word(";"),
                       refs.contains(where: { k,_ in k < args.count && args[k].contains(.word(".")) }) {
                        var before = [String](), after = [String](), passed = [String]()
                        for (i,arg) in args.enumerated() {
                            if let ref = refs[i], arg.contains(.word(".")) {
                                let target = try write(arg), tmp = "resultArg" + String(i)
                                before.append(ref.type + " " + tmp + (ref.initialize ? " = " + target : "") + ";")
                                after.append(target + " = " + tmp + ";")
                                passed.append(tmp)
                            } else { passed.append(try convert(arg, to: i < wanted.count ? wanted[i] : nil)) }
                        }
                        let function = parts.removeLast()
                        parts.append("{" + before.joined() + function + "(" + passed.joined(separator:",") + ");" + after.joined() + "}")
                        index += 1
                        previous = ""
                        continue
                    }
                    let call = try args.enumerated().map { i, arg in try convert(Array(arg), to: i < wanted.count ? wanted[i] : nil) }
                    parts.append("(" + call.joined(separator: ", ") + ")")
                } else if previous == "for", opener == "(" {
                    let clauses = children.split(separator: .word(";"), omittingEmptySubsequences: false)
                    guard clauses.count == 3 else { throw SceneRuntimeError.malformed("shader loop") }
                    let test = clauses[1].isEmpty ? "true" : try write(Array(clauses[1]))
                    parts.append(try "(" + write(Array(clauses[0])) + "; fuel && (--fuel, (" + test + ")); " + write(Array(clauses[2])) + ")")
                } else if previous == "while", opener == "(" {
                    parts.append(try "(fuel && (--fuel, (" + write(children) + ")))")
                } else { parts.append(try opener + write(children) + end) }
                previous = ""
            }
        }
        return parts.joined(separator: " ")
    }
}
