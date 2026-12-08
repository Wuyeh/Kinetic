import Foundation
import Metal

/// A linked pair of authored stages. Interface reflection drives the vertex layout and
/// uniform packing so the same compiled program can be used by a layer or an effect pass.
final class SceneSurfaceProgram {
    let vertex: SceneShaderMetal
    let fragment: SceneShaderMetal
    let pipeline: MTLRenderPipelineState
    let vertexStride: Int

    init(device: MTLDevice, vertex: SceneShaderMetal, fragment: SceneShaderMetal,
         pixelFormat: MTLPixelFormat, depthFormat: MTLPixelFormat = .invalid,
         blending: String = "normal", writeAlpha: Bool = true) throws {
        self.vertex = vertex
        self.fragment = fragment
        let config = MTLRenderPipelineDescriptor()
        do {
            config.vertexFunction = try device.makeLibrary(source: vertex.metal, options: nil).makeFunction(name: "sceneStage")
            config.fragmentFunction = try device.makeLibrary(source: fragment.metal, options: nil).makeFunction(name: "sceneStage")
        } catch { throw SceneRuntimeError.graphics("Metal: \(error.localizedDescription)") }
        let inputs = MTLVertexDescriptor()
        vertexStride = max(1,vertex.module.attributes.count) * 16
        for (i, attr) in vertex.module.attributes.enumerated() {
            let format: MTLVertexFormat
            switch attr.type {
            case "vec2": format = .float2
            case "vec3": format = .float3
            case "vec4": format = .float4
            case "uvec4": format = .uint4
            case "float": format = .float
            default: throw SceneRuntimeError.unsupported("vertex input \(attr.type)")
            }
            inputs.attributes[i].format = format
            inputs.attributes[i].offset = i * 16
            inputs.attributes[i].bufferIndex = 0
        }
        inputs.layouts[0].stride = vertexStride
        config.vertexDescriptor = inputs
        config.depthAttachmentPixelFormat = depthFormat
        let color = config.colorAttachments[0]!
        color.pixelFormat = pixelFormat
        color.writeMask = writeAlpha ? .all : [.red,.green,.blue]
        switch blending {
        case "normal", "disabled": break
        case "translucent","additive":
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .sourceAlpha
            color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = blending == "additive" ? .one : .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        case "premultiplied":
            // A picture whose colour already carries its coverage, as a surface other layers were blended into does.
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .one
            color.sourceAlphaBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        default: throw SceneRuntimeError.unsupported("material blending \(blending)")
        }
        do { pipeline = try device.makeRenderPipelineState(descriptor: config) }
        catch { throw SceneRuntimeError.graphics("Metal: \(error.localizedDescription)") }
    }

    /// Build GPU storage from tightly packed authored values. Metal aligns float3 and each
    /// matrix column to 16 bytes; array stride follows the element's Metal ABI.
    static func uniforms(for stage: SceneShaderMetal, values: [String: [Float]]) throws -> Data {
        var data = Data(count: stage.bufferLength)
        try data.withUnsafeMutableBytes { raw in
            for binding in stage.bindings {
                let field = binding.field
                let value = values[field.name] ?? field.annotation["material"].string.flatMap { values[$0] }
                    ?? SceneField.numbers(field.annotation["default"]) ?? []
                guard value.allSatisfy(\.isFinite) else { throw SceneRuntimeError.malformed("shader uniform \(field.name)") }
                let columns = field.type == "mat3" ? 3 : field.type.hasPrefix("mat4") ? 4 : 1
                let lanes: Int
                switch field.type {
                case "vec2": lanes = 2
                case "vec3", "mat3", "mat4x3": lanes = 3
                case "vec4", "uvec4", "mat4": lanes = 4
                default: lanes = 1
                }
                let numericCount = columns * lanes
                for element in 0..<(field.count ?? 1) {
                    let base = binding.offset + element * binding.stride
                    for column in 0..<columns {
                        for lane in 0..<lanes {
                            let i = element * numericCount + column * lanes + lane
                            guard i < value.count else { continue }
                            let at = base + column * 16 + lane * 4
                            switch field.type {
                            case "bool": raw.storeBytes(of: UInt8(value[i] != 0 ? 1 : 0), toByteOffset: at, as: UInt8.self)
                            case "uint","uvec4":
                                guard let n = UInt32(exactly: value[i]) else { throw SceneRuntimeError.malformed("shader uint \(field.name)") }
                                raw.storeBytes(of: n, toByteOffset: at, as: UInt32.self)
                            case "int":
                                guard let n = Int32(exactly: value[i]) else { throw SceneRuntimeError.malformed("shader int \(field.name)") }
                                raw.storeBytes(of: n, toByteOffset: at, as: Int32.self)
                            default: raw.storeBytes(of: value[i], toByteOffset: at, as: Float.self)
                            }
                        }
                    }
                }
            }
        }
        return data
    }

    func bind(_ encoder: MTLRenderCommandEncoder, values: [String: [Float]]) throws {
        encoder.setRenderPipelineState(pipeline)
        for stage in [vertex, fragment] {
            let bytes = try Self.uniforms(for: stage, values: values)
            try bytes.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { throw SceneRuntimeError.graphics("shader uniform bytes") }
                if raw.count <= 4096 {
                    if stage.stage == .vertex { encoder.setVertexBytes(base, length: raw.count, index: 1) }
                    else { encoder.setFragmentBytes(base, length: raw.count, index: 1) }
                } else {
                    guard let buffer = pipeline.device.makeBuffer(bytes: base, length: raw.count) else { throw SceneRuntimeError.graphics("shader uniform buffer") }
                    if stage.stage == .vertex { encoder.setVertexBuffer(buffer, offset: 0, index: 1) }
                    else { encoder.setFragmentBuffer(buffer, offset: 0, index: 1) }
                }
            }
        }
    }
}
