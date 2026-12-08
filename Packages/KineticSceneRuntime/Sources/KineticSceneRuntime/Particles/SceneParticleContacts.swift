import Foundation
import Metal
import simd

/// A compact, alpha-weighted sampling table in the source layer's local coordinates.
struct SceneParticleImageSource {
    struct Pixel { let xy: SIMD2<Float>, rgb: SIMD3<Float>, upper: Int }
    let pixels: [Pixel]
    let size: SIMD2<Float>
    init(stack: SceneImageStack, queue: MTLCommandQueue, pool: SceneTargetPool, fallback: SceneSample, assets: SceneDeviceAssets) throws {
        guard let material = stack.base.first?.material, let name = material.defaults.textures.first ?? nil else {
            throw SceneRuntimeError.unsupported("particle source layer has no texture")
        }
        let image = try assets.image(name)
        size = stack.surface.size ?? image.logical
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:64,height:64,mipmapped:false)
        d.storageMode = .shared; d.usage = [.renderTarget,.shaderRead]
        guard let t = assets.device.makeTexture(descriptor:d), let command = queue.makeCommandBuffer() else { throw SceneRuntimeError.graphics("particle image source") }
        let frame = SceneFrameEncoder(command:command,assets:assets,pool:pool,sampler:image.sampler,fallback:fallback,time:0,pointer:.zero,spectrum:.silence)
        let program = try assets.program(shader:"scene/composite",combos:[:],format:.rgba8Unorm,blend:"disabled")
        try frame.quad(program,target:t,inputs:[0:try .init(image:image,time:0)],clear:true)
        command.commit(); command.waitUntilCompleted(); frame.finish()
        guard command.status == .completed else { throw SceneRuntimeError.graphics("particle image sampling") }
        var rgba = [UInt8](repeating:0,count:64*64*4)
        rgba.withUnsafeMutableBytes { t.getBytes($0.baseAddress!,bytesPerRow:256,from:MTLRegionMake2D(0,0,64,64),mipmapLevel:0) }
        var points = [Pixel](), upper = 0
        for p in 0..<4096 where rgba[p*4+3]>0 {
            upper += Int(rgba[p*4+3])
            let color = SIMD3(Float(rgba[p*4]),Float(rgba[p*4+1]),Float(rgba[p*4+2]))/255
            points.append(.init(xy:SIMD2(Float(p%64)/64,1-Float(p/64)/64),rgb:color,upper:upper))
        }
        pixels = points
    }
    func select(_ rng: inout SceneEmissionRandom, matrix: simd_float4x4) -> (SIMD3<Float>,SIMD3<Float>)? {
        guard let end = pixels.last else { return nil }
        let r = Int(rng.unit()*Float(end.upper))
        var lo = 0, hi = pixels.count-1
        while lo < hi { let mid = lo+(hi-lo)/2; if pixels[mid].upper <= r { lo=mid+1 } else { hi=mid } }
        let p = pixels[lo], uv = p.xy+SIMD2(rng.unit(),-rng.unit())/64
        let local = (uv-SIMD2(repeating:0.5))*size
        let pos = matrix*SIMD4(local.x,local.y,0,1)
        return (SIMD3(pos.x,pos.y,pos.z),p.rgb)
    }
}

/// A bounding-volume hierarchy for swept particle contacts with immutable model triangles.
final class SceneParticleCollisionMesh {
    private struct Triangle { let a: SIMD3<Float>, b: SIMD3<Float>, c: SIMD3<Float> }
    private struct Node { let low: SIMD3<Float>, high: SIMD3<Float>, range: Range<Int>, children: (Int,Int)? }
    private var triangles = [Triangle](), nodes = [Node]()
    init(model: SceneModelFile, limits: SceneLimits) throws {
        let count = model.meshes.reduce(0) { $0+$1.indices.count/3 }
        guard count > 0, count <= min(limits.maximumPuppetVertices*4,limits.maximumResidentBytes/160) else { throw SceneRuntimeError.budgetExceeded("particle collision mesh") }
        for mesh in model.meshes {
            let positions = (0..<mesh.vertexCount).map { v in SIMD3(mesh.float(.position,vertex:v,component:0) ?? 0,
                                                                     mesh.float(.position,vertex:v,component:1) ?? 0,
                                                                     mesh.float(.position,vertex:v,component:2) ?? 0) }
            for i in stride(from:0,to:mesh.indices.count-2,by:3) {
                triangles.append(.init(a:positions[Int(mesh.indices[i])],b:positions[Int(mesh.indices[i+1])],c:positions[Int(mesh.indices[i+2])]))
            }
        }
        func build(_ r:Range<Int>) -> Int {
            var low = SIMD3<Float>(repeating:.greatestFiniteMagnitude), high = -low
            for t in triangles[r] { low = simd_min(low,simd_min(t.a,simd_min(t.b,t.c))); high = simd_max(high,simd_max(t.a,simd_max(t.b,t.c))) }
            let index = nodes.count
            nodes.append(.init(low:low,high:high,range:r,children:nil))
            if r.count > 8 {
                let v = high-low, axis = v.x>max(v.y,v.z) ? 0 : v.y>v.z ? 1 : 2
                triangles[r].sort { a,b in a.a[axis]+a.b[axis]+a.c[axis] < b.a[axis]+b.b[axis]+b.c[axis] }
                let mid = r.lowerBound+r.count/2
                let l = build(r.lowerBound..<mid), h = build(mid..<r.upperBound)
                nodes[index] = .init(low:low,high:high,range:r,children:(l,h))
            }
            return index
        }
        _ = build(triangles.indices)
    }
    func intersect(_ a: SIMD3<Float>,_ b: SIMD3<Float>, work: inout Int) -> (Float,SIMD3<Float>)? {
        let dir = b-a, low = simd_min(a,b), high = simd_max(a,b)
        guard simd_length_squared(dir)>1e-12 else { return nil }
        var stack = [0], best: Float = 1.00001, normal = SIMD3<Float>.zero
        while let i = stack.popLast() {
            work -= 1
            if work < 0 { return nil }
            let n = nodes[i]
            if any(low .> n.high) || any(high .< n.low) { continue }
            if let (l,h) = n.children { stack.append(l); stack.append(h); continue }
            for t in triangles[n.range] {
                let u = t.b-t.a, v = t.c-t.a, p = simd_cross(dir,v), det = simd_dot(u,p)
                guard abs(det) > 1e-7 else { continue }
                let s = a-t.a, x = simd_dot(s,p)/det
                guard (0...1).contains(x) else { continue }
                let q = simd_cross(s,u), y = simd_dot(dir,q)/det, weight = simd_dot(v,q)/det
                if y>=0, x+y<=1, weight>=0, weight<=1, weight<best {
                    best = weight; normal = SceneParticleParameters.normal(simd_cross(u,v))
                    if simd_dot(normal,dir)>0 { normal = -normal }
                }
            }
        }
        return best<=1 ? (best,normal) : nil
    }
}

final class SceneParticleContacts {
    var image: SceneParticleImageSource?, collider: SceneParticleCollisionMesh?
    var imageMatrix = matrix_identity_float4x4, toCollider = matrix_identity_float4x4, toParticle = matrix_identity_float4x4
    var work = 0
    func collide(_ p: inout SceneParticleState, bounce: Float) {
        guard let collider else { return }
        func xyz(_ v: SIMD4<Float>) -> SIMD3<Float> { SIMD3(v.x,v.y,v.z) }
        let a = xyz(toCollider*SIMD4(p.previous,1)), b = xyz(toCollider*SIMD4(p.position,1))
        guard let (t,n) = collider.intersect(a,b,work:&work) else { return }
        let normal = SceneParticleParameters.normal(xyz(simd_transpose(toCollider)*SIMD4(n,0)))
        p.position = xyz(toParticle*SIMD4(a+(b-a)*t,1))+normal*0.001
        let toward = simd_dot(p.velocity,normal)
        if toward<0 { p.velocity -= normal*((1+bounce)*toward) }
    }
}
