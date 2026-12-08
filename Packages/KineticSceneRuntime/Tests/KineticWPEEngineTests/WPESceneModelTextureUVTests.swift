import Metal
import XCTest
import simd
@testable import KineticWPEEngine

final class WPESceneModelTextureUVTests: XCTestCase {
    func testPaddedAlbedoStaysOpaqueAtBothUVEdgesAndOutsideTheImage() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let albedo = try texture(device, width: 16, height: 8, imageWidth: 12, imageHeight: 6)
        let mask = try texture(device, width: 8, height: 8, imageWidth: 8, imageHeight: 8)
        for uv in [SIMD2<Float>(0, 0), SIMD2(0.99, 0.99), SIMD2(1, 1), SIMD2(2, -1)] {
            XCTAssertEqual(try pixel(device, albedo: albedo, mask: mask, uv: uv), [255, 255, 255, 255])
        }
    }

    func testComponentMapUsesItsOwnLogicalExtent() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let albedo = try texture(device, width: 8, height: 8, imageWidth: 8, imageHeight: 8)
        let mask = try texture(device, width: 16, height: 8, imageWidth: 4, imageHeight: 4)
        XCTAssertEqual(try pixel(device, albedo: albedo, mask: mask, uv: SIMD2(1, 1), emissive: true), [255, 255, 255, 255])
    }

    func testUnregisteredAndDownsampledTexturesHaveLevelConsistentBounds() throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 16, height: 8, mipmapped: false)
        let map = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        XCTAssertEqual(WPESceneModelTextureUVUniforms(albedo: map, componentMap: map).albedo, SIMD4(1, 1, 0.03125, 0.0625))
        WPEMetalTextureMetadataRegistry.shared.register(texture: map, imageWidth: 12, imageHeight: 6,
                                                       worldWidth: 48, worldHeight: 24, sourceMipLevel: 2)
        XCTAssertEqual(WPESceneModelTextureUVUniforms(albedo: map, componentMap: map).albedo, SIMD4(0.75, 0.75, 0.03125, 0.0625))
        XCTAssertEqual(MemoryLayout<WPESceneModelTextureUVUniforms>.stride, 32)
    }

    private func texture(_ device: MTLDevice, width: Int, height: Int, imageWidth: Int, imageHeight: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared; descriptor.usage = .shaderRead
        let map = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<imageHeight {
            for x in 0..<imageWidth {
                for c in 0..<4 { bytes[(y * width + x) * 4 + c] = 255 }
            }
        }
        bytes.withUnsafeBytes { map.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                                            withBytes: $0.baseAddress!, bytesPerRow: width * 4) }
        WPEMetalTextureMetadataRegistry.shared.register(texture: map, imageWidth: imageWidth, imageHeight: imageHeight)
        return map
    }

    /// Executes the compiled production fragment shader with transparent padded maps.
    private func pixel(_ device: MTLDevice, albedo: MTLTexture, mask: MTLTexture,
                       uv: SIMD2<Float>, emissive: Bool = false) throws -> [UInt8] {
        let executor = try WPEMetalRenderExecutor(device: device)
        let library = try device.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;
        struct WPESceneModelVertexOut {
            float4 position [[position]];
            float2 uv; float3 worldNormal; float3 worldPos; float3 screenPos;
        };
        vertex WPESceneModelVertexOut testUVVertex(uint id [[vertex_id]], constant float2& uv [[buffer(0)]]) {
            float2 points[3] = {float2(-1,-1), float2(3,-1), float2(-1,3)};
            WPESceneModelVertexOut o;
            o.position = float4(points[id], 0, 1); o.uv = uv;
            o.worldNormal = float3(-1,0,0); o.worldPos = float3(0); o.screenPos = float3(0,0,1);
            return o;
        }
        """, options: nil)
        let pipeline = MTLRenderPipelineDescriptor()
        pipeline.vertexFunction = library.makeFunction(name: "testUVVertex")
        let constants = MTLFunctionConstantValues()
        var unorm = true
        constants.setConstantValue(&unorm, type: .bool, index: 1023)
        pipeline.fragmentFunction = try executor.defaultLibrary.makeFunction(name: "wpe_scene_model_generic4_fragment", constantValues: constants)
        pipeline.colorAttachments[0].pixelFormat = .rgba8Unorm
        let state = try device.makeRenderPipelineState(descriptor: pipeline)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 2, height: 2, mipmapped: false)
        descriptor.storageMode = .shared; descriptor.usage = [.shaderRead, .renderTarget]
        let output = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = output
        pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
        let command = try XCTUnwrap(executor.commandQueue.makeCommandBuffer())
        let encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: pass))
        encoder.setRenderPipelineState(state)
        var coord = uv
        encoder.setVertexBytes(&coord, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
        encoder.setFragmentTexture(albedo, index: 0); encoder.setFragmentTexture(mask, index: 1)
        encoder.setFragmentTexture(albedo, index: 3)
        var uniforms = WPESceneModelGenericUniforms(
            tintColorAlpha: SIMD4(1,1,1,1), emissive: SIMD4(1,1,1,1),
            ambientLighting: SIMD4(0,0,0,emissive ? 1 : 0),
            brightnessFlags: SIMD4(1,emissive ? 1 : 0,0,0), skylightColor: .zero,
            reflection: SIMD4(0,1,0,0), screen: SIMD4(2,2,1,0),
            chromaTintFront: .zero, chromaTintBack: .zero, chromaNoise: .zero)
        var mesh = WPESceneModelMeshUniforms(modelViewProjectionMatrix: matrix_identity_float4x4,
            modelMatrix: matrix_identity_float4x4, viewProjectionMatrix: matrix_identity_float4x4,
            normalMatrix: matrix_identity_float3x3, modeAndPadding: .zero, eyeAndPadding: SIMD4(-10,0,0,0))
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<WPESceneModelGenericUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&mesh, length: MemoryLayout<WPESceneModelMeshUniforms>.stride, index: 1)
        var lights = SIMD4<Float>.zero
        encoder.setFragmentBytes(&lights, length: MemoryLayout<SIMD4<Float>>.stride, index: 2)
        var textureUV = WPESceneModelTextureUVUniforms(albedo: albedo, componentMap: mask)
        encoder.setFragmentBytes(&textureUV, length: MemoryLayout<WPESceneModelTextureUVUniforms>.stride, index: 3)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding(); command.commit(); command.waitUntilCompleted()
        XCTAssertNil(command.error)
        var pixel = [UInt8](repeating: 0, count: 4)
        output.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0)
        return pixel
    }
}
