import Foundation
import Metal
import simd

final class SceneMeshLayer {
    let resource: SceneMeshResource
    private let materials: [SceneMaterialFile]
    let surface: SceneFile.Surface
    private var pose = [simd_float4x4]()
    init(path: String, surface: SceneFile.Surface, material: String? = nil, assets: SceneDeviceAssets) throws {
        self.surface = surface
        let data = try assets.resolver.read(path,maximumBytes: assets.limits.maximumAssetBytes)
        resource = try SceneMeshResource.load(data,device:assets.device,limits:assets.limits)
        try assets.account(resource)
        materials = try resource.model.meshes.map { mesh in
            guard let name = material ?? mesh.materials.first else { throw SceneRuntimeError.malformed("mesh material") }
            return try assets.material(name)
        }
    }

    func update(inputs: SceneFrameInputs, object: Int) throws {
        pose = try resource.pose(time:inputs.time,layers:surface.animationLayers,inputs:inputs,object:object)
    }
    func anchor(_ name: String) -> simd_float4x4? {
        guard let anchor = resource.model.rig.anchors.first(where: { $0.name == name }), pose.indices.contains(anchor.bone) else { return nil }
        return pose[anchor.bone]*anchor.bind
    }

    func draw(object: SceneFile.Object, world: simd_float4x4, projection: SceneProjection, canvas: MTLTexture,
              inputs: SceneFrameInputs, lights: [String:[Float]], frame: SceneFrameEncoder) throws {
        let skin = zip(pose,resource.inverseBind).map { $0.0 * $0.1 }
        let matrix = SceneProjection.translation(SIMD3(-projection.shift*object.parallaxDepth,0))*world
        let normal = simd_transpose(simd_inverse(matrix))
        let color = inputs.read(surface.color,key:"\(object.id).color",as:SceneField.vector3)
        let alpha = inputs.read(surface.alpha,key:"\(object.id).alpha",as:SceneField.number)
        for (i,material) in materials.enumerated() {
            let mesh = resource.model.meshes[i]
            for pass in material.passes {
                var combos = pass.defaults.combos
                combos["SKINNING"] = 0
                var samples = [Int:SceneSample]()
                // A sampler given a picture turns on the part of the shader that reads it, and the shader is told each picture's format.
                let notes = try frame.assets.samplers(shader:pass.shader)
                for (n,path) in pass.defaults.resolvingTextures(inputs.properties).enumerated() {
                    guard let path, !path.isEmpty, !path.hasPrefix("_rt_"), let image = try frame.assets.pictureIfPresent(path) else { continue }
                    let sample = try SceneSample(image:image,time:inputs.time)
                    samples[n] = sample
                    if let name = notes[n]?.combo, combos[name] == nil { combos[name] = 1 }
                    if let code = sample.formatCode, combos["TEX\(n)FORMAT"] == nil { combos["TEX\(n)FORMAT"] = code }
                }
                let program = try frame.assets.program(shader:pass.shader,combos:combos,format:canvas.pixelFormat,blend:pass.blending,
                                                       alpha:pass.alphaWriting,depth:pass.depthTest || pass.depthWrite)
                var values = lights
                values["g_ModelMatrix"] = SceneProjection.values(matrix)
                values["g_ModelMatrixInverse"] = SceneProjection.values(simd_inverse(matrix))
                values["g_NormalModelMatrix"] = (0..<3).flatMap { [normal[$0].x,normal[$0].y,normal[$0].z] }
                values["g_ViewProjectionMatrix"] = SceneProjection.values(projection.viewProjection)
                values["g_Color"] = [color.x,color.y,color.z,alpha]; values["g_Alpha"] = [alpha]
                for stage in [program.vertex,program.fragment] {
                    for binding in stage.bindings {
                        let name = binding.field.name
                        if let field = pass.defaults.constants[binding.field.annotation["material"].string ?? name] {
                            values[name] = inputs.read(field,key:"\(object.id).\(name)",as:SceneField.numbers)
                        }
                    }
                }
                let buffer = try resource.vertexBuffer(mesh:i,attributes:program.vertex.module.attributes.map(\.name),skin:skin,
                                                       device:frame.assets.device,limits:frame.assets.limits)
                try frame.assets.account(resource)
                try frame.encode(program,target:canvas,inputs:samples,clear:false,matrix:projection.viewProjection*matrix,values:values,
                                 cull:pass.cullMode,depthTest:pass.depthTest,depthWrite:pass.depthWrite) { encoder in
                    encoder.setVertexBuffer(buffer,offset:0,index:0)
                    encoder.drawIndexedPrimitives(type:.triangle,indexCount:mesh.indices.count,indexType:.uint32,indexBuffer:resource.indices[i],indexBufferOffset:0)
                }
            }
        }
    }

    static func lighting(scene: SceneFile, inputs: SceneFrameInputs,
                         world: (SceneFile.Object) throws -> (simd_float4x4,Bool)) throws -> [String:[Float]] {
        var energy = [Float](), position = [Float](), axis = [Float]()
        let eye = scene.camera.eye, ambient = inputs.read(scene.general.ambientColor,key:"general.ambientcolor",as:SceneField.vector3)
        let sky = inputs.read(scene.general.skylightColor,key:"general.skylightcolor",as:SceneField.vector3)
        for object in scene.objects {
            guard case .light(let light) = object.content, energy.count < 32 else { continue }
            let (matrix,visible) = try world(object)
            guard visible else { continue }
            let c = inputs.read(light.color,key:"\(object.id).color",as:SceneField.vector3) * inputs.read(light.intensity,key:"\(object.id).intensity",as:SceneField.number)
            let range = inputs.read(light.radius,key:"\(object.id).radius",as:SceneField.number)
            let source = matrix.columns.3, ray = matrix*SIMD4<Float>(0,0,-1,0)
            let n = SceneParticleParameters.normal(SIMD3(ray.x,ray.y,ray.z))
            let kind = light.kind.lowercased()
            energy += [c.x,c.y,c.z,max(0.001,range)]
            position += kind.contains("direction") ? [n.x,n.y,n.z,0] : [source.x,source.y,source.z,kind.contains("spot") ? 2 : 1]
            axis += [n.x,n.y,n.z,0.75]
        }
        return ["sceneLightEnergy":energy,"sceneLightAxis":axis,"sceneLightPosition":position,"g_EyePosition":[eye.x,eye.y,eye.z],
                "g_LightAmbientColor":[ambient.x,ambient.y,ambient.z],"g_LightSkylightColor":[sky.x,sky.y,sky.z]]
    }
}
