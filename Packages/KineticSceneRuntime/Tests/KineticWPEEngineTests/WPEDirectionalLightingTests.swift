import Metal
import XCTest
import simd
@testable import KineticWPEEngine

final class WPEDirectionalLightingTests: XCTestCase {
    private struct NoScriptResolver: WPESceneTransformScriptResolving {
        func resolveVec3(script: String, properties: [String: WPESceneScriptPropertyValue], seed: SIMD3<Double>) -> SIMD3<Double>? { nil }
    }

    private func document(_ objects: [[String: Any]]) throws -> WPESceneDocument {
        try WPESceneDocumentParser.parse(
            data: JSONSerialization.data(withJSONObject: [
                "camera": ["eye": "0 0 4", "center": "0 0 0", "up": "0 1 0"],
                "general": ["orthogonalprojection": ["width": 16, "height": 16]],
                "objects": objects
            ]),
            userValues: [:], makeTransformScriptResolver: { _, _ in NoScriptResolver() }
        )
    }

    private func frame(_ doc: WPESceneDocument, angles: [String: SIMD3<Double>] = [:]) -> WPEMetalDirectionalLights {
        WPEMetalDirectionalLights(lights: doc.lightObjects,
            localTransforms: WPEMetalSceneRenderer.ancestorLocalTransforms(in: doc),
            parentByID: doc.objectParentByID, angles: angles)
    }

    func testLightAndAnimatedParentUseLiveLocalAnglesWithoutTranslation() throws {
        let doc = try document([
            ["id": 10, "name": "Parent", "origin": "500 -200 80", "scale": "2 3 4"],
            ["id": 1, "parent": 10, "light": "ldirectional", "color": "1 0.5 0.25", "intensity": 5,
             "angles": ["value": "0 0 0", "script": "export function update(v){v.y = engine.runtime * 90; return v;}"]]
        ])
        XCTAssertNotNil(doc.transformHostObjects.first { $0.id == "1" }?.anglesScript)
        let original = frame(doc)
        XCTAssertEqual(original.rows[0].x, 1)
        XCTAssertEqual(original.rows[1], SIMD4<Float>(-1, 0, 0, 0))
        XCTAssertEqual(original.rows[2], SIMD4<Float>(5, 2.5, 1.25, 0))
        let rotated = frame(doc, angles: ["1": SIMD3<Double>(0, .pi / 2, 0)])
        XCTAssertEqual(rotated.rows[1].x, 0, accuracy: 0.0001)
        XCTAssertEqual(rotated.rows[1].z, 1, accuracy: 0.0001)
        let parentRotated = frame(doc, angles: ["10": SIMD3<Double>(0, 0, .pi / 2)])
        XCTAssertEqual(parentRotated.rows[1].x, 0, accuracy: 0.0001)
        XCTAssertEqual(parentRotated.rows[1].y, -1, accuracy: 0.0001)
    }

    func testHiddenPointInvalidAndTooManyLightsDoNotEnterTheGPUBuffer() throws {
        var objects: [[String: Any]] = [
            ["id": 1, "light": "ldirectional", "visible": false],
            ["id": 2, "light": "lpoint", "intensity": 100],
            ["id": 3, "light": "ldirectional", "intensity": -1],
            ["id": 4, "light": "ldirectional", "intensity": 1e300]
        ]
        XCTAssertEqual(frame(try document(objects)).rows, [.zero])
        objects += (10..<100).map { ["id": $0, "light": "ldirectional"] }
        let lights = frame(try document(objects))
        XCTAssertEqual(lights.rows[0].x, Float(WPEMetalDirectionalLights.maximumCount))
        XCTAssertLessThan(lights.rows.count * MemoryLayout<SIMD4<Float>>.stride, 4096)
    }

    func testRealGeneric4GPUIsBlackWithoutLightAndLitWithAuthoredDirectionalLight() throws {
        let doc = try document([["id": 1, "light": "ldirectional", "color": "1 0 0", "intensity": 2]])
        let noLight = try pixel(lights: .init())
        XCTAssertEqual(noLight, [0, 0, 0, 255])
        let lit = try pixel(lights: frame(doc))
        XCTAssertGreaterThan(lit[0], 100)
        XCTAssertEqual(lit[1], 0); XCTAssertEqual(lit[2], 0); XCTAssertEqual(lit[3], 255)
        let away = try pixel(lights: frame(doc, angles: ["1": SIMD3<Double>(0, .pi, 0)]))
        XCTAssertEqual(away, noLight)
    }

    func testUnlitMaterialAndEmissiveKeepTheirPreviousAppearance() throws {
        let doc = try document([["id": 1, "light": "ldirectional", "intensity": 5]])
        XCTAssertEqual(try pixel(lights: frame(doc), lighting: false), try pixel(lights: .init(), lighting: false))
        let emissive = try pixel(lights: .init(), emissive: true)
        XCTAssertEqual(emissive, [255, 255, 255, 255])
        XCTAssertEqual(try pixel(lights: frame(doc), emissive: true), emissive)
    }

    /// Test vertex function feeds the exact compiled package fragment shader;
    /// input light payload uses the production parent/script transform resolver.
    private func pixel(lights: WPEMetalDirectionalLights, lighting: Bool = true, emissive: Bool = false) throws -> [UInt8] {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let executor = try WPEMetalRenderExecutor(device: device)
        let vertexLibrary = try device.makeLibrary(source: """
        #include <metal_stdlib>
        using namespace metal;
        struct WPESceneModelVertexOut {
            float4 position [[position]];
            float2 uv; float3 worldNormal; float3 worldPos; float3 screenPos;
        };
        vertex WPESceneModelVertexOut testLightVertex(uint id [[vertex_id]]) {
            float2 points[3] = {float2(-1,-1), float2(3,-1), float2(-1,3)};
            WPESceneModelVertexOut o;
            o.position = float4(points[id], 0, 1); o.uv = float2(0.5);
            o.worldNormal = float3(-1,0,0); o.worldPos = float3(0); o.screenPos = float3(0,0,1);
            return o;
        }
        """, options: nil)
        let pipeline = MTLRenderPipelineDescriptor()
        pipeline.vertexFunction = vertexLibrary.makeFunction(name: "testLightVertex")
        let constants = MTLFunctionConstantValues()
        var unorm = true
        constants.setConstantValue(&unorm, type: .bool, index: 1023)
        pipeline.fragmentFunction = try executor.defaultLibrary.makeFunction(
            name: "wpe_scene_model_generic4_fragment", constantValues: constants)
        pipeline.colorAttachments[0].pixelFormat = .rgba8Unorm
        let state = try device.makeRenderPipelineState(descriptor: pipeline)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 2, height: 2, mipmapped: false)
        descriptor.storageMode = .shared; descriptor.usage = [.shaderRead, .renderTarget]
        let white = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let bytes = [UInt8](repeating: 255, count: 16)
        bytes.withUnsafeBytes { white.replace(region: MTLRegionMake2D(0, 0, 2, 2), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 8) }
        let output = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
        let renderPass = MTLRenderPassDescriptor()
        renderPass.colorAttachments[0].texture = output
        renderPass.colorAttachments[0].loadAction = .clear; renderPass.colorAttachments[0].storeAction = .store
        let command = try XCTUnwrap(executor.commandQueue.makeCommandBuffer())
        let encoder = try XCTUnwrap(command.makeRenderCommandEncoder(descriptor: renderPass))
        encoder.setRenderPipelineState(state)
        for index in [0, 1, 3] { encoder.setFragmentTexture(white, index: index) }
        var uniforms = WPESceneModelGenericUniforms(
            tintColorAlpha: SIMD4<Float>(1,1,1,1), emissive: SIMD4<Float>(1,1,1,1),
            ambientLighting: SIMD4<Float>(0,0,0,lighting ? 1 : 0),
            brightnessFlags: SIMD4<Float>(1,emissive ? 1 : 0,0,0), skylightColor: .zero,
            reflection: SIMD4<Float>(0,1,0,0), screen: SIMD4<Float>(2,2,1,0),
            chromaTintFront: .zero, chromaTintBack: .zero, chromaNoise: .zero)
        var mesh = WPESceneModelMeshUniforms(modelViewProjectionMatrix: matrix_identity_float4x4,
            modelMatrix: matrix_identity_float4x4, viewProjectionMatrix: matrix_identity_float4x4,
            normalMatrix: matrix_identity_float3x3, modeAndPadding: .zero, eyeAndPadding: SIMD4<Float>(-10,0,0,0))
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<WPESceneModelGenericUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&mesh, length: MemoryLayout<WPESceneModelMeshUniforms>.stride, index: 1)
        lights.rows.withUnsafeBytes { encoder.setFragmentBytes($0.baseAddress!, length: $0.count, index: 2) }
        var textureUV = WPESceneModelTextureUVUniforms(albedo: white, componentMap: white)
        encoder.setFragmentBytes(&textureUV, length: MemoryLayout<WPESceneModelTextureUVUniforms>.stride, index: 3)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding(); command.commit(); command.waitUntilCompleted()
        XCTAssertNil(command.error)
        var pixel = [UInt8](repeating: 0, count: 4)
        output.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0)
        return pixel
    }
}
