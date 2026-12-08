import Foundation
import simd

/// Compiles authored blocks once. Only simulation state and fractional emission counters change each tick.
final class SceneParticleSimulation {
    struct Source {
        let kind: SceneParticleFile.Source, origin: SIMD3<Float>, axes: SIMD3<Float>, sign: SIMD3<Float>
        let low: SIMD3<Float>, high: SIMD3<Float>, v0: Float, v1: Float, cp: Int
        let rate: Float, burst: Float, delay: Float, duration: Float, period: Float, quota: Float
        init(_ record: SceneParticleFile.Block<SceneParticleFile.Source>) throws {
            guard let kind = record.kind else { throw SceneRuntimeError.unsupported("particle emitter \(record.name)") }
            let p = SceneParticleParameters(json: record.raw)
            self.kind = kind
            // Left out, an emitter spreads across the picture plane only.
            origin = p.v("origin"); axes = abs(p.v("directions",SIMD3(1,1,0))); sign = p.v("sign")
            low = p.v("distancemin"); high = p.v("distancemax",low)
            v0 = p.n("speedmin"); v1 = p.n("speedmax",v0); cp = p.i("controlpoint")
            rate = max(0,p.n("rate",5)); burst = max(0,p.n("instantaneous"))
            delay = max(0,p.n("delay")); duration = max(0,p.n("duration",p.n("maxperiodicduration")))
            period = max(0,p.n("maxperiodicdelay")) + duration
            quota = max(0,p.n("maxtoemitperperiod",Float.greatestFiniteMagnitude))
        }
    }

    struct Overrides {
        var rate: Float = 1, count: Float = 1, size: Float = 1, speed: Float = 1, alpha: Float = 1, lifetime: Float = 1
        var tint = SIMD3<Float>.one
    }
    let file: SceneParticleFile
    let seed: UInt64
    let maximum: Int
    private let sources: [Source]
    private let initializers: [SceneParticleParameters.Birth], operators: [SceneParticleParameters.Update]
    private let needsFlock: Bool
    private var rng: SceneEmissionRandom
    private var carry: [Float], emitted: [Float], lastPeriod: [Int]
    private var lastPoints = [Int:SIMD3<Float>]()
    private var sequence = 0
    private(set) var particles = [SceneParticleState]()
    private(set) var births = [SceneParticleState](), deaths = [SceneParticleState]()
    private(set) var clock: Float = 0

    init(_ file: SceneParticleFile, capacity: Int, seed: UInt64) throws {
        self.file = file; self.seed = seed; maximum = min(file.capacity,capacity)
        rng = .init(state:seed)
        sources = try file.emitters.map(Source.init)
        carry = Array(repeating:0,count:sources.count); emitted = carry
        lastPeriod = Array(repeating:-1,count:sources.count)
        initializers = try file.initializers.map { block in
            guard let kind = block.kind else { throw SceneRuntimeError.unsupported("particle initializer \(block.name)") }
            return SceneParticleParameters(json:block.raw).birth(kind)
        }
        operators = try file.operators.map { block in
            guard let kind = block.kind else { throw SceneRuntimeError.unsupported("particle operator \(block.name)") }
            let params = SceneParticleParameters(json:block.raw)
            let apply = params.update(kind)
            let begin = params.n("blendinstart"), full = params.n("blendinend"), fade = params.n("blendoutstart",1), stop = params.n("blendoutend",1)
            guard begin != 0 || full != 0 || fade != 1 || stop != 1 else { return apply }
            return { p,e in
                let t = p.phase
                guard t >= begin, t <= stop else { return }
                let strength = SceneParticleParameters.ramp(t,begin,full)*(fade == stop ? 1 : 1-SceneParticleParameters.ramp(t,fade,stop))
                if strength >= 1 { apply(&p,e); return }
                let before = p
                apply(&p,e)
                p.velocity = before.velocity+(p.velocity-before.velocity)*strength
                p.position = before.position+(p.position-before.position)*strength
                p.tint = before.tint+(p.tint-before.tint)*strength
                p.size = before.size+(p.size-before.size)*strength
                p.alpha = before.alpha+(p.alpha-before.alpha)*strength
            }
        }
        needsFlock = file.operators.contains { $0.kind == .boids }
    }

    func reset() {
        rng = .init(state:seed); sequence = 0; clock = 0
        particles.removeAll(keepingCapacity:true); births.removeAll(); deaths.removeAll(); lastPoints.removeAll()
        carry = Array(repeating:0,count:sources.count); emitted = carry; lastPeriod = Array(repeating:-1,count:sources.count)
    }

    func step(delta: Float, pointer: SIMD3<Float>, bounds: SIMD3<Float>, overrides: Overrides,
              contacts: SceneParticleContacts? = nil, inheritedPoints: [Int:SIMD3<Float>] = [:], events: [SceneParticleState]? = nil,
              budget: inout Int) throws {
        births.removeAll(keepingCapacity:true); deaths.removeAll(keepingCapacity:true)
        var env = SceneParticleEnvironment(time:clock,delta:delta,bounds:bounds,contacts:contacts)
        var pending = Dictionary(file.controlPoints.map { ($0.id,$0) },uniquingKeysWith:{ _,new in new })
        func point(_ id: Int, depth: Int) throws -> SIMD3<Float> {
            if let value = env.points[id] { return value }
            guard depth <= 64 else { throw SceneRuntimeError.malformed("particle control point hierarchy") }
            guard let item = pending.removeValue(forKey:id) else { return inheritedPoints[id] ?? .zero }
            var value = item.offset + (inheritedPoints[id] ?? .zero)
            if let parent = item.parent, parent != id { value += try point(parent,depth:depth+1) }
            if item.followsPointer { value += pointer }
            env.points[id] = value
            return value
        }
        for item in file.controlPoints { _ = try point(item.id,depth:0) }
        env.points.merge(inheritedPoints) { own,_ in own }
        if delta > 0 { for (id,p) in env.points { env.velocities[id] = (p-(lastPoints[id] ?? p))/delta } }
        lastPoints = env.points
        if needsFlock && !particles.isEmpty {
            for p in particles { env.center += p.position; env.flow += p.velocity }
            env.center /= Float(particles.count); env.flow /= Float(particles.count)
        }
        budget -= particles.count * max(1,operators.count)
        guard budget >= 0 else { throw SceneRuntimeError.budgetExceeded("particle simulation work") }
        var keep = 0
        for index in particles.indices {
            var p = particles[index]
            p.age += delta
            if p.age >= p.life { deaths.append(p); continue }
            p.trailAge += delta
            if p.trailAge >= 0.06 {
                p.trail3 = p.trail2; p.trail2 = p.trail1; p.trail1 = p.previous
                p.trailAge = p.trailAge.truncatingRemainder(dividingBy:0.06)
            }
            p.previous = p.position+p.offset
            p.offset = .zero; p.alpha = p.initialAlpha; p.tint = p.initialTint; p.size = p.initialSize
            for update in operators { update(&p,env) }
            guard simd_length_squared(p.position).isFinite, simd_length_squared(p.velocity).isFinite, p.size.isFinite else {
                throw SceneRuntimeError.malformed("particle dynamics")
            }
            particles[keep] = p; keep += 1
        }
        particles.removeLast(particles.count-keep)
        let cap = Int(min(Float(maximum),max(0,Float(maximum)*overrides.count)))
        for (index,source) in sources.enumerated() {
            if let events {
                for event in events where particles.count < cap {
                    env.event = event
                    let n = min(Float(cap-particles.count),max(1,source.burst))
                    try spawn(Int(n),source:source,env:env,overrides:overrides,budget:&budget)
                }
                continue
            }
            let elapsed = clock+delta-source.delay
            guard elapsed >= 0 else { continue }
            let periodic = source.period > source.duration && source.duration > 0
            let cycle = periodic ? Int(min(Float(Int32.max),floor(elapsed/source.period))) : 0
            let t = periodic ? elapsed.truncatingRemainder(dividingBy:source.period) : elapsed
            guard source.duration == 0 || t <= source.duration else { continue }
            var remaining = carry[index] + source.rate*overrides.rate*min(delta,elapsed)
            if cycle != lastPeriod[index] { remaining += source.burst; lastPeriod[index] = cycle; emitted[index] = 0 }
            guard remaining.isFinite else { throw SceneRuntimeError.budgetExceeded("particle emission rate") }
            remaining = max(0,remaining)
            let whole = floor(remaining)
            carry[index] = remaining-whole
            let n = Int(min(Float(max(0,cap-particles.count)),min(whole,max(0,source.quota-emitted[index]))))
            emitted[index] += Float(n)
            try spawn(n,source:source,env:env,overrides:overrides,budget:&budget)
        }
        clock += delta
    }

    var controlPoints: [Int:SIMD3<Float>] { lastPoints }

    private func spawn(_ count: Int, source: Source, env: SceneParticleEnvironment, overrides: Overrides, budget: inout Int) throws {
        budget -= count*max(1,initializers.count)
        guard budget >= 0 else { throw SceneRuntimeError.budgetExceeded("particle initialization work") }
        let used = (0..<3).filter { source.axes[$0] > 0 }
        for _ in 0..<count {
            var p = SceneParticleState()
            p.id = sequence; sequence = sequence &+ 1; p.noise = rng.unit()
            // A direction of length one among the axes the emitter uses, so equal distances give a ring, not a filled disc.
            var dir = SIMD3<Float>.zero
            switch used.count {
            case 3: dir = rng.direction()
            case 2: let turn = rng.unit()*2*Float.pi; dir[used[0]] = cos(turn); dir[used[1]] = sin(turn)
            case 1: dir[used[0]] = rng.unit() < 0.5 ? -1 : 1
            default: break
            }
            var side = SIMD3<Float>(rng.unit() < 0.5 ? -1 : 1,rng.unit() < 0.5 ? -1 : 1,rng.unit() < 0.5 ? -1 : 1)
            for i in 0..<3 where source.sign[i] != 0 { side[i] = source.sign[i] < 0 ? -1 : 1 }
            dir = abs(dir)*side
            p.position = source.origin+(env.points[source.cp] ?? .zero)+(env.event?.position ?? .zero)
            switch source.kind {
            case .sphererandom: p.position += dir*source.axes*(source.low.x+(source.high.x-source.low.x)*rng.unit())
            case .layerimage:
                guard let contact = env.contacts, let image = contact.image else { throw SceneRuntimeError.missingAsset("particle emitter image") }
                guard let (position,color) = image.select(&rng,matrix:contact.imageMatrix) else { continue }
                p.position += position; p.tint = color
            case .boxrandom:
                let fraction = SIMD3(rng.unit(),rng.unit(),rng.unit())
                p.position += (source.low+(source.high-source.low)*fraction)*side
            }
            // Emitter speed carries a particle away from the emitter's centre, along the axes the emitter uses.
            p.velocity = dir*source.axes*(source.v0+(source.v1-source.v0)*rng.unit())
            if let event = env.event { p.inherited = SIMD4(event.tint,event.alpha) }
            for rule in initializers { rule(&p,&rng,env) }
            p.size *= overrides.size; p.velocity *= overrides.speed; p.life *= overrides.lifetime
            p.alpha *= overrides.alpha; p.tint *= overrides.tint
            p.initialAlpha = p.alpha; p.initialSize = p.size; p.initialTint = p.tint; p.previous = p.position
            p.trail1 = p.position; p.trail2 = p.position; p.trail3 = p.position
            particles.append(p); births.append(p)
        }
    }
}
