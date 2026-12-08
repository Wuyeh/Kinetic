import Foundation
import simd

struct SceneFrameInputs {
    var time: Double
    var pointer: SIMD2<Float>
    var properties: [String: ScenePropertyValue]
    var scripted: [String: SceneJSON] = [:]
    var animated: [String: SceneJSON] = [:]
    var spectrum: SceneAudioSpectrum = .silence

    func read<T>(_ field: SceneAuthored<T>, key: String, as decode: (SceneJSON) -> T?) -> T {
        if let result = scripted[key].flatMap(decode) { return result }
        if let binding = field.user, let value = properties[binding.property] {
            if let condition = binding.condition {
                return decode(.bool(value.looselyMatches(.conditionLiteral(condition)))) ?? field.value
            }
            let json: SceneJSON
            switch value {
            case .bool(let v): json = .bool(v)
            case .number(let v): json = .number(v)
            case .string(let v): json = .string(v)
            }
            if let result = decode(json) { return result }
        }
        return animated[key].flatMap(decode) ?? field.value
    }
}

struct SceneProjection {
    let canvas: SIMD2<Float>
    let viewProjection: simd_float4x4
    let shift: SIMD2<Float>
    /// Where a perspective camera stands, in scene space. An orthographic scene looks straight along -z and has none.
    let eye: SIMD3<Float>?
    /// For a layer that asks for depth in a flat scene: a camera over the middle of the canvas, at the distance from which the
    /// canvas plane fills the frame exactly. Depth zero lands where the flat view puts it; nearer things grow and spread.
    let deep: (matrix: simd_float4x4, eye: SIMD3<Float>)?

    init(scene: SceneFile, size: SIMD2<Float>, inputs: SceneFrameInputs) throws {
        canvas = size
        let config = scene.general
        let shake = inputs.read(config.shake,key:"general.camerashake",as:SceneField.flag)
            ? inputs.read(config.shakeAmplitude,key:"general.camerashakeamplitude",as:SceneField.number) : 0
        let t = Float(inputs.time.truncatingRemainder(dividingBy: 86400)) * inputs.read(config.shakeSpeed,key:"general.camerashakespeed",as:SceneField.number)
        let r = max(0.1,inputs.read(config.shakeRoughness,key:"general.camerashakeroughness",as:SceneField.number))
        let vibration = SIMD2(sin(t*3.1)+sin(t*r*4.3)*0.3,cos(t*3.9)+cos(t*r*2.7)*0.3)*shake
        let parallax = inputs.read(config.parallax,key:"general.cameraparallax",as:SceneField.flag)
            ? inputs.read(config.parallaxAmount,key:"general.cameraparallaxamount",as:SceneField.number) *
            inputs.read(config.parallaxMouseInfluence,key:"general.cameraparallaxmouseinfluence",as:SceneField.number) : 0
        shift = (inputs.pointer-SIMD2(repeating: 0.5))*size*parallax + vibration
        if case .perspective = config.projection {
            let camera = scene.camera
            let direction = camera.center-camera.eye
            let near = max(0.001,config.nearZ.value), far = max(near+1,config.farZ.value)
            let f = 1/tan(min(175,max(1,config.perspectiveOverrideFieldOfView ?? config.fieldOfView.value)) * .pi / 360)
            let z = simd_length_squared(direction) > 1e-8 ? normalize(-direction) : SIMD3<Float>(0,0,1)
            let side = simd_cross(camera.up,z)
            guard simd_length_squared(side) > 1e-8 else { throw SceneRuntimeError.malformed("scene camera up") }
            let x = normalize(side), y = simd_cross(z,x)
            let view = simd_float4x4(rows: [SIMD4(x,-dot(x,camera.eye)),SIMD4(y,-dot(y,camera.eye)),SIMD4(z,-dot(z,camera.eye)),SIMD4(0,0,0,1)])
            let projection = simd_float4x4(SIMD4(f*size.y/size.x,0,0,0),SIMD4(0,f,0,0),
                                           SIMD4(0,0,far/(near-far),-1),SIMD4(0,0,near*far/(near-far),0))
            viewProjection = projection * view
            eye = camera.eye
            deep = nil
        } else {
            eye = nil
            let zoom = max(0.001,config.zoom.value)
            let f = 1/tan(min(175,max(1,config.perspectiveOverrideFieldOfView ?? config.fieldOfView.value)) * .pi / 360)
            let distance = size.y*f/(2*zoom), near = distance/1000, far = distance*1000
            let lens = simd_float4x4(SIMD4(f*size.y/size.x,0,0,0),SIMD4(0,f,0,0),SIMD4(0,0,far/(near-far),-1),SIMD4(0,0,near*far/(near-far),0))
            deep = (lens * Self.translation(SIMD3(-size.x/2,-size.y/2,-distance)),SIMD3(size.x/2,size.y/2,distance))
            viewProjection = Self.scale(SIMD3(2*zoom/size.x,2*zoom/size.y,-1/1_000_000)) *
                Self.translation(SIMD3(-size.x/2,-size.y/2,-500_000))
        }
    }

    private init(canvas: SIMD2<Float>, viewProjection: simd_float4x4, shift: SIMD2<Float>, eye: SIMD3<Float>?,
                 deep: (matrix: simd_float4x4, eye: SIMD3<Float>)?) {
        self.canvas = canvas; self.viewProjection = viewProjection; self.shift = shift; self.eye = eye; self.deep = deep
    }
    /// The view for layers drawn into another layer's surface instead of the scene: that layer's quad becomes the whole frame.
    /// - Parameters:
    ///   - quad: where the surface's quad lands in the scene.
    ///   - size: the surface's size in scene units.
    ///   - lean: how far the owning layer is moved by the pointer; what is drawn inside moves with it.
    func inside(_ quad: simd_float4x4, size: SIMD2<Float>, lean: SIMD2<Float>) -> SceneProjection {
        let enter = simd_inverse(quad) , moved = Self.translation(SIMD3(-lean,0))
        return .init(canvas: size,viewProjection: enter*viewProjection*moved,shift: .zero,eye: eye,
                     deep: deep.map { (enter*$0.matrix*moved,$0.eye) })
    }

    static func scale(_ value: SIMD3<Float>) -> simd_float4x4 { simd_float4x4(diagonal: SIMD4(value,1)) }
    static func translation(_ value: SIMD3<Float>) -> simd_float4x4 {
        var matrix = matrix_identity_float4x4
        matrix.columns.3 = SIMD4(value,1)
        return matrix
    }

    static func local(_ object: SceneFile.Object, inputs: SceneFrameInputs) -> simd_float4x4 {
        let prefix = String(object.id) + "."
        let p = inputs.read(object.origin,key: prefix+"origin",as: SceneField.vector3)
        let s = inputs.read(object.scale,key: prefix+"scale",as: SceneField.vector3)
        // The file keeps a turn in radians; a script hands it over in degrees.
        let r = inputs.scripted[prefix+"angles"].flatMap(SceneField.vector3).map { $0 * (.pi/180) }
            ?? inputs.read(object.angles,key: prefix+"angles",as: SceneField.vector3)
        let q = simd_quatf(angle: r.z,axis: SIMD3(0,0,1)) * simd_quatf(angle: r.y,axis: SIMD3(0,1,0)) * simd_quatf(angle: r.x,axis: SIMD3(1,0,0))
        return translation(p) * simd_float4x4(q) * scale(s)
    }

    static func values(_ matrix: simd_float4x4) -> [Float] {
        [matrix.columns.0,matrix.columns.1,matrix.columns.2,matrix.columns.3].flatMap { [$0.x,$0.y,$0.z,$0.w] }
    }

    static func display(canvas: CGSize, target: CGSize, fit: SceneDisplayFit, crop: SceneDisplayCrop?) -> simd_float4x4 {
        if let crop {
            let r = crop.region(canvas: canvas,viewport: target)
            return scale(.init(Float(1/r.width),Float(1/r.height),1)) *
                translation(.init(Float(1-2*r.midX),Float(2*r.midY-1),0))
        }
        let x = target.width/canvas.width, y = target.height/canvas.height
        let ratio = fit.letterboxes(canvas: canvas,viewport: target) ? min(x,y) : max(x,y)
        return scale(.init(Float(ratio/x),Float(ratio/y),1))
    }

    /// Stable order within the authored list with dependencies drawn first. The editor emits
    /// self dependencies for some layers; they have no ordering effect.
    static func ordered(_ scene: SceneFile, limit: Int) throws -> [SceneFile.Object] {
        let objects = Dictionary(uniqueKeysWithValues: scene.objects.map { ($0.id,$0) })
        var done = Set<Int>(), visiting = Set<Int>(), ordered = [SceneFile.Object]()
        func visit(_ o: SceneFile.Object) throws {
            if done.contains(o.id) { return }
            guard visiting.insert(o.id).inserted else { throw SceneRuntimeError.malformed("scene layer cycle") }
            guard visiting.count <= limit else { throw SceneRuntimeError.budgetExceeded("layer dependencies") }
            for id in o.dependencies where id != o.id { if let d = objects[id] { try visit(d) } }
            visiting.remove(o.id)
            ordered.append(o)
            done.insert(o.id)
        }
        for object in scene.objects { try visit(object) }
        return ordered
    }
}
