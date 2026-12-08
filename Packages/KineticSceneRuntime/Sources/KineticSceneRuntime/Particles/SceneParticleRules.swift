import Foundation
import simd

struct SceneEmissionRandom {
    var state: UInt64
    mutating func unit() -> Float {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Float(state >> 40) / 16777216
    }
    mutating func direction() -> SIMD3<Float> {
        let azimuth = unit()*2*Float.pi, z = 2*unit()-1, radius = sqrt(max(0,1-z*z))
        return SIMD3(cos(azimuth)*radius,sin(azimuth)*radius,z)
    }
}

struct SceneParticleState {
    var id = 0
    var position = SIMD3<Float>.zero, velocity = SIMD3<Float>.zero
    var rotation = SIMD3<Float>.zero, spin = SIMD3<Float>.zero
    var tint = SIMD3<Float>.one, initialTint = SIMD3<Float>.one
    var size: Float = 20, initialSize: Float = 20, alpha: Float = 1, initialAlpha: Float = 1
    var age: Float = 0, life: Float = 1, noise: Float = 0
    var previous = SIMD3<Float>.zero, offset = SIMD3<Float>.zero
    var trail1 = SIMD3<Float>.zero, trail2 = SIMD3<Float>.zero, trail3 = SIMD3<Float>.zero, trailAge: Float = 0
    var inherited: SIMD4<Float> = .one
    var phase: Float { min(1,age/max(0.001,life)) }
    /// A number in 0..<1 that stays the same for this particle's whole life and differs for each `salt`.
    func chance(_ salt: UInt32) -> Float {
        var x = UInt32(truncatingIfNeeded:id) &* 0x9E3779B1 ^ noise.bitPattern ^ (salt &* 0x85EBCA6B)
        x ^= x >> 16; x = x &* 0x7FEB352D; x ^= x >> 15; x = x &* 0x846CA68B; x ^= x >> 16
        return Float(x >> 8)/16777216
    }
}

struct SceneParticleEnvironment {
    var time: Float = 0, delta: Float = 0
    var points = [Int:SIMD3<Float>](), velocities = [Int:SIMD3<Float>]()
    var center = SIMD3<Float>.zero, flow = SIMD3<Float>.zero, event: SceneParticleState?
    var bounds = SIMD3<Float>(128,128,128)
    var contacts: SceneParticleContacts?
}

struct SceneParticleParameters {
    let json: SceneJSON
    func n(_ key: String, _ fallback: Float = 0) -> Float { SceneField.number(json[key]) ?? fallback }
    func i(_ key: String, _ fallback: Int = 0) -> Int { SceneField.integer(json[key]) ?? fallback }
    func v(_ key: String, _ fallback: SIMD3<Float> = .zero) -> SIMD3<Float> {
        if let v = SceneField.vector3(json[key]) { return v }
        if let v = SceneField.number(json[key]) { return .init(repeating:v) }
        return fallback
    }
    static func ramp(_ x: Float,_ lo: Float,_ hi: Float) -> Float {
        guard hi != lo else { return x < hi ? 0 : 1 }
        return min(1,max(0,(x-lo)/(hi-lo)))
    }
    static func normal(_ v: SIMD3<Float>) -> SIMD3<Float> {
        let length = simd_length(v)
        return length > 0.00001 ? v / length : .zero
    }

    typealias Birth = (inout SceneParticleState, inout SceneEmissionRandom, SceneParticleEnvironment) -> Void
    typealias Update = (inout SceneParticleState, SceneParticleEnvironment) -> Void

    func birth(_ kind: SceneParticleFile.Initializer) -> Birth {
        // A bound the file leaves out takes the rule's own default, not the other bound.
        let exponent = max(0.001,n("exponent",1)), spin = kind == .angularvelocityrandom, turn = kind == .rotationrandom
        let lo = v("min",kind == .velocityrandom ? SIMD3(-32,-32,0) : spin ? SIMD3(0,0,-5) : .zero)
        let hi = v("max",kind == .velocityrandom ? SIMD3(32,32,0) : spin ? SIMD3(0,0,5) : turn ? SIMD3(0,0,2*Float.pi) : lo)
        func between(_ rng: inout SceneEmissionRandom,_ a: Float,_ b: Float) -> Float { a+(b-a)*pow(rng.unit(),exponent) }
        func vector(_ rng: inout SceneEmissionRandom) -> SIMD3<Float> {
            SIMD3(between(&rng,lo.x,hi.x),between(&rng,lo.y,hi.y),between(&rng,lo.z,hi.z))
        }
        let cp = i("controlpoint")
        switch kind {
        case .lifetimerandom:
            let a = n("min",1), b = n("max",a)
            return { p,r,_ in p.life = max(0.001,between(&r,a,b)) }
        case .sizerandom:
            let a = n("min",20), b = n("max",a)
            return { p,r,_ in p.size = max(0,between(&r,a,b)) }
        case .alpha,.alpharandom:
            let a = kind == .alpha ? n("value",1) : n("min",0.05), b = kind == .alpha ? a : n("max",1)
            return { p,r,_ in p.alpha = between(&r,a,b) }
        case .colorrandom,.color:
            let white = SIMD3<Float>(repeating:255), a = v("min",v("color",white)), b = kind == .color ? a : v("max",white)
            return { p,r,_ in p.tint = (a+(b-a)*r.unit())/255 }
        case .hsvcolorrandom:
            let h = n("huemin"), h1 = n("huemax",1), s = n("saturationmin",1), s1 = n("saturationmax",1)
            let l = n("valuemin",1), l1 = n("valuemax",1), steps = n("huesteps")
            return { p,r,_ in
                var hue = between(&r,h,h1)
                if steps > 1 { hue = round(hue*steps)/steps }
                let sat = between(&r,s,s1), val = between(&r,l,l1)
                func channel(_ k: Float) -> Float {
                    let x = (k+hue*6).truncatingRemainder(dividingBy:6)
                    return val*(1-sat*max(0,min(1,min(x,4-x))))
                }
                p.tint = SIMD3(channel(5),channel(3),channel(1))
            }
        case .velocityrandom: return { p,r,_ in p.velocity += vector(&r) }
        case .rotationrandom: return { p,r,_ in p.rotation = vector(&r) }
        case .angularvelocityrandom: return { p,r,_ in p.spin = vector(&r) }
        case .positionoffsetrandom:
            let distance = n("distance",1)
            return { p,r,_ in p.position += r.direction()*distance*r.unit() }
        case .turbulentvelocityrandom:
            // Particles born close together in time leave in similar directions. The direction wanders inside a cone
            // around `forward` whose opening follows `scale`, and `offset` then turns the cone about `right`.
            let low = n("speedmin",100), high = n("speedmax",250), spread = min(1,max(0,n("scale",1))), rate = n("timescale",1)
            let first = n("phasemin"), last = n("phasemax",0.1), turn = n("offset")
            let forward = Self.normal(v("forward",SIMD3(0,1,0))), right = Self.normal(v("right",SIMD3(0,0,1)))
            return { p,r,e in
                let s = e.time*rate*2+(first+(last-first)*r.unit())*2*Float.pi
                var d = Self.normal(SIMD3(sin(s+0.3)+0.5*sin(s*2.33+1.7),sin(s*1.37+2.1)+0.5*sin(s*2.91+0.4),sin(s*1.71+4.2)+0.5*sin(s*3.17+5.3)))
                let angle = acos(min(1,max(-1,simd_dot(d,forward)))), axis = Self.normal(simd_cross(forward,d))
                d = simd_length_squared(axis) > 0 ? simd_quatf(angle:angle*spread,axis:axis).act(forward) : forward
                if turn != 0, simd_length_squared(right) > 0 { d = simd_quatf(angle:turn,axis:right).act(d) }
                p.velocity += d*between(&r,low,high)
            }
        case .colorlist:
            let colors = (json["colors"].array ?? []).compactMap(SceneField.vector3)
            return { p,r,_ in if !colors.isEmpty { p.tint = colors[min(colors.count-1,Int(r.unit()*Float(colors.count)))] } }
        case .inheritcontrolpointvelocity:
            return { p,r,e in p.velocity += (e.velocities[cp] ?? .zero)*between(&r,lo.x,hi.x) }
        case .inheritinitialvaluefromevent:
            return { p,_,e in if let parent = e.event { p.tint = parent.tint; p.alpha = parent.alpha; p.velocity += parent.velocity; p.size = parent.size } }
        case .mapsequencebetweencontrolpoints,.mapsequencearoundcontrolpoint:
            let a = i("controlpointstart"), b = i("controlpointend",1), count = max(1,n("count",8)), arc = n("arcamount")
            let axis = Self.normal(v("axis",SIMD3(0,0,1)))
            return { p,_,e in
                let t = (Float(p.id)/count).truncatingRemainder(dividingBy:1)
                let start = e.points[a] ?? .zero, end = e.points[b] ?? .zero
                if kind == .mapsequencebetweencontrolpoints {
                    p.position += start+(end-start)*t+SIMD3(0,4*t*(1-t)*arc*simd_distance(start,end),0)
                } else { p.position = start + simd_quatf(angle: t*2*Float.pi,axis:axis).act(p.position-start) }
            }
        case .remapinitialvalue:
            let change = remap()
            return { p,_,e in change(&p,e) }
        }
    }

    func remap() -> Update {
        let input = json["input"].string, output = json["output"].string
        let a = n("inputrangemin"), b = n("inputrangemax",1), start = v("outputrangemin"), end = v("outputrangemax",.one)
        let cp = i("inputcontrolpoint0"), multiply = json["operation"].string == "multiply"
        let noise = json["transformfunction"].string == "simplexnoise", scale = n("transforminputscale",1)
        return { p,e in
            var value: Float
            switch input {
            case "distancetocontrolpoint": value = simd_distance(p.position,e.points[cp] ?? .zero)
            case "particlesystemtime": value = e.time
            case "speed": value = simd_length(p.velocity)
            default: value = p.phase
            }
            if noise { value = sin(value*scale+p.noise*17)*0.5+0.5 }
            let v = start+(end-start)*Self.ramp(value,a,b)
            switch output {
            case "velocity": p.velocity = multiply ? p.velocity*v : v
            case "size": p.size = multiply ? p.size*v.x : v.x
            case "alpha": p.alpha = multiply ? p.alpha*v.x : v.x
            case "position": p.position = multiply ? p.position*v : v
            default: p.tint = multiply ? p.tint*v : v
            }
        }
    }

    func update(_ kind: SceneParticleFile.Operator) -> Update {
        let cp = i("controlpoint"), origin = v("origin"), start = n("starttime"), end = n("endtime",1)
        // A size or alpha change runs from 1 down to 0 unless the file says otherwise.
        let a = n("startvalue",1), b = n("endvalue"), drag = max(0,n("drag")), gravity = v("gravity")
        let inside = n("distanceinner"), outside = n("distanceouter",100)
        switch kind {
        case .movement: return { p,e in p.velocity = (p.velocity+gravity*e.delta)*exp(-drag*e.delta); p.position += p.velocity*e.delta }
        case .angularmovement:
            let force = v("force")
            return { p,e in p.spin = (p.spin+force*e.delta)*exp(-drag*e.delta); p.rotation += p.spin*e.delta }
        case .sizechange: return { p,_ in p.size = p.initialSize*(a+(b-a)*Self.ramp(p.phase,start,end)) }
        case .alphachange: return { p,_ in p.alpha = p.initialAlpha*(a+(b-a)*Self.ramp(p.phase,start,end)) }
        case .alphafade:
            // Both are points in the particle's life: the fade-in is complete at the first, the fade-out begins at the second
            // and always ends with the particle.
            let fadeIn = min(1,max(0,n("fadeintime",0.5))), fadeOut = min(1,max(0,n("fadeouttime",0.5)))
            return { p,_ in
                let t = p.phase
                if t < fadeIn { p.alpha *= t/fadeIn }
                if t > fadeOut { p.alpha *= (1-t)/max(0.0001,1-fadeOut) }
            }
        case .colorchange:
            let c = v("startvalue",.one), d = v("endvalue",.one)
            return { p,_ in p.tint = p.initialTint*(c+(d-c)*Self.ramp(p.phase,start,end)) }
        case .oscillateposition,.oscillatesize,.oscillatealpha:
            // Rates are radians per second. Each particle keeps its own rate, starting angle and (for positions) reach.
            let size = kind == .oscillatesize, moves = kind == .oscillateposition
            let f = n("frequencymin",n("frequency")), top = n("frequencymax",n("frequency",moves ? 5 : 10)), g = top == 0 ? f : top
            let lo = n("scalemin",n("scale",size ? 0.8 : 0)), hi = n("scalemax",moves ? n("scale",lo) : size ? 1.2 : 1)
            let angle = n("phasemin",n("phase")), angle2 = n("phasemax",moves ? n("phase",angle) : 2*Float.pi)
            let mask = v("mask",SIMD3(1,1,0)), salt: UInt32 = size ? 20 : moves ? 30 : 10
            return { p,_ in
                let turn = p.age*(f+(g-f)*p.chance(salt))+angle+(angle2-angle)*p.chance(salt+1)
                if moves { p.offset += mask*(sin(turn)*(lo+(hi-lo)*p.chance(salt+2))) }
                else if size { p.size *= max(0,lo+(hi-lo)*(0.5+0.5*cos(turn))) }
                else { p.alpha *= min(1,max(0,lo+(hi-lo)*(0.5+0.5*cos(turn)))) }
            }
        case .turbulence:
            // Pushes particles along a smooth field that changes across space and slides along with time.
            let low = n("speedmin",500), high = n("speedmax",1000), scale = n("scale",0.01)*2, rate = n("timescale",20)
            let first = n("phasemin"), last = n("phasemax",first), mask = v("mask",SIMD3(1,1,0))
            return { p,e in
                let q = (p.position+SIMD3(repeating:e.time*rate+first+(last-first)*p.noise))*scale
                let field = SIMD3(sin(q.y*1.3+q.z*0.7)+cos(q.z*1.9-q.x*0.4),sin(q.z*1.1+q.x*0.9)+cos(q.x*1.7-q.y*0.6),
                                  sin(q.x*1.5+q.y*0.8)+cos(q.y*2.1-q.z*0.5))*0.5
                p.velocity += field*mask*((low+(high-low)*p.chance(40))*e.delta)
            }
        case .controlpointattract,.maintaindistancetocontrolpoint,.maintaindistancebetweencontrolpoints,.reducemovementnearcontrolpoint:
            let factor = n("scale",n("variablestrength",1)), threshold = max(0.001,n("threshold",1))
            let far = n("reductionouter"), near = n("reductioninner",1), radius = n("distance",threshold)
            let endCP = i("controlpointend",1)
            return { p,e in
                let target = (e.points[cp] ?? .zero)+origin
                let d = target-p.position, len = simd_length(d)
                if kind == .reducemovementnearcontrolpoint {
                    p.velocity *= exp(-max(0,near+(far-near)*Self.ramp(len,inside,outside))*e.delta)
                } else if kind == .controlpointattract {
                    p.velocity += Self.normal(d)*(factor*e.delta/max(threshold,len))
                } else {
                    let wanted = kind == .maintaindistancebetweencontrolpoints ? simd_distance(target,e.points[endCP] ?? target) : radius
                    p.velocity += Self.normal(d)*((len-wanted)*factor*e.delta)
                }
            }
        case .vortex,.vortex_v2:
            let axis = Self.normal(v("axis",SIMD3(0,0,1))), low = n("speedinner"), high = n("speedouter",1)
            let radius = n("ringradius"), pull = n("ringpulldistance")
            return { p,e in
                let relative = p.position-(e.points[cp] ?? .zero)-origin
                let radial = relative-axis*simd_dot(axis,relative), d = simd_length(radial)
                let speed = low+(high-low)*Self.ramp(d,inside,outside)
                let towards = radius > 0 ? Self.normal(radial)*(radius-d)*pull/max(1,radius) : .zero
                p.velocity += (Self.normal(simd_cross(axis,radial))*speed+towards)*e.delta
            }
        case .boids:
            let alignment = n("alignmentfactor",1), cohesion = n("cohesionfactor",1), separation = n("separationfactor")
            let limit = n("neighborthreshold",150)
            return { p,e in
                let d = e.center-p.position, l = simd_length(d)
                if l <= limit { p.velocity += ((e.flow-p.velocity)*alignment+d*cohesion-Self.normal(d)*separation/max(l,1))*e.delta }
            }
        case .capvelocity:
            let cap = max(0,n("maxspeed",100))
            return { p,_ in if simd_length_squared(p.velocity)>cap*cap { p.velocity = Self.normal(p.velocity)*cap } }
        case .remapvalue: return remap()
        case .inheritvaluefromevent: return { p,_ in p.tint *= SIMD3(p.inherited.x,p.inherited.y,p.inherited.z); p.alpha *= p.inherited.w }
        case .collisionplane,.collisionquad,.collisionbounds,.collisionsphere,.collisionmodel:
            let normal = Self.normal(v("normal",SIMD3(0,1,0))), distance = n("distance"), radius = max(0.01,n("radius",100))
            let bounce = json["collisionbehavior"].string == "slide" ? 0 : n("bouncefactor",0.5)
            let half = (SceneField.vector2(json["size"]) ?? .init(repeating:200))/2
            return { p,e in
                if kind == .collisionmodel { e.contacts?.collide(&p,bounce:bounce); return }
                let relative = p.position-origin-(e.points[cp] ?? .zero)
                var n = normal, depth: Float
                switch kind {
                case .collisionsphere,.collisionmodel: n = Self.normal(relative); depth = radius-simd_length(relative)
                case .collisionbounds:
                    let over = abs(relative)-e.bounds
                    let i = over.x > max(over.y,over.z) ? 0 : over.y > over.z ? 1 : 2
                    depth = over[i]; n = .zero; n[i] = relative[i] > 0 ? -1 : 1
                default:
                    if kind == .collisionquad && (abs(relative.x)>half.x || abs(relative.z)>half.y) { return }
                    depth = distance-simd_dot(relative,n)
                }
                if depth > 0 { p.position += n*depth; let speed = simd_dot(p.velocity,n); if speed < 0 { p.velocity -= n*((1+bounce)*speed) } }
            }
        }
    }
}
