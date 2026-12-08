import Foundation

/// A component track uses frame numbers; optional incoming and outgoing handles share the key's coordinate system.
struct SceneKeyframes {
    private struct Key {
        let t: Float, value: Float
        let incoming: SIMD2<Float>?, outgoing: SIMD2<Float>?
    }
    private let channels: [[Key]], fps: Double, length: Double, mode: String, relative: Bool
    private let wrap: Bool

    init(_ raw: SceneJSON, limit: inout Int) throws {
        let options = raw["options"]
        fps = Double(SceneField.number(options["fps"]) ?? 30)
        mode = options["mode"].string ?? "loop"
        relative = SceneField.flag(raw["relative"]) ?? false
        wrap = SceneField.flag(options["wraploop"]) ?? false
        var tracks = [[Key]](), last: Float = 0
        for i in 0..<4 {
            guard let list = raw["c\(i)"].array else { break }
            limit -= list.count
            guard limit >= 0 else { throw SceneRuntimeError.budgetExceeded("scene timeline keys") }
            var keys = [Key]()
            for item in list {
                guard let frame = SceneField.number(item["frame"]), let value = SceneField.number(item["value"]), frame>=0,
                      keys.last.map({ $0.t<frame }) ?? true else { throw SceneRuntimeError.malformed("scene timeline key order") }
                func handle(_ json: SceneJSON) -> SIMD2<Float>? {
                    guard SceneField.flag(json["enabled"]) == true, let x = SceneField.number(json["x"]), let y = SceneField.number(json["y"]) else { return nil }
                    return SIMD2(x,y)
                }
                keys.append(.init(t:frame,value:value,incoming:handle(item["back"]),outgoing:handle(item["front"])))
                last = max(last,frame)
            }
            tracks.append(keys)
        }
        channels = tracks
        length = Double(SceneField.number(options["length"]) ?? last)
        guard !channels.isEmpty, fps > 0, length >= 0, length <= Double(Int32.max) else { throw SceneRuntimeError.malformed("scene timeline timing") }
    }

    func sample(time: Double, seed: SceneJSON) -> SceneJSON {
        let end = max(1,length)
        let raw = time*fps
        let frame: Float
        switch mode {
        case "mirror","pingpong":
            let t = raw.truncatingRemainder(dividingBy:2*end)
            frame = Float(min(t,2*end-t))
        case "once","clamp": frame = Float(min(end,max(0,raw)))
        default: frame = Float(raw.truncatingRemainder(dividingBy:end))
        }
        let base = SceneField.numbers(seed) ?? []
        let values = channels.enumerated().map { index,keys -> SceneJSON in
            let original = base.indices.contains(index) ? base[index] : 0
            guard let first = keys.first, let last = keys.last else { return .number(Double(original)) }
            var lo = 0, hi = keys.count
            while lo<hi { let mid = lo+(hi-lo)/2; if keys[mid].t<=frame { lo=mid+1 } else { hi=mid } }
            var result: Float
            if lo==0 { result=first.value }
            else if lo==keys.count {
                if wrap, frame>last.t, length>Double(last.t) {
                    result = last.value+(first.value-last.value)*(frame-last.t)/(Float(length)-last.t)
                } else { result=last.value }
            } else {
                let a=keys[lo-1], b=keys[lo], span=b.t-a.t
                let t=(frame-a.t)/span
                if a.outgoing != nil || b.incoming != nil {
                    let p=a.outgoing ?? SIMD2(span/3,(b.value-a.value)/3), q=b.incoming ?? SIMD2(-span/3,(a.value-b.value)/3)
                    func cubic(_ a:Float,_ b:Float,_ c:Float,_ d:Float,_ t:Float) -> Float {
                        let s=1-t; return s*s*s*a+3*s*s*t*b+3*s*t*t*c+t*t*t*d
                    }
                    var low: Float=0, high: Float=1
                    for _ in 0..<12 {
                        let m=(low+high)/2
                        if cubic(a.t,min(b.t,max(a.t,a.t+p.x)),min(b.t,max(a.t,b.t+q.x)),b.t,m)<frame { low=m } else { high=m }
                    }
                    result=cubic(a.value,a.value+p.y,b.value+q.y,b.value,(low+high)/2)
                } else { result=a.value+(b.value-a.value)*t }
            }
            if relative { result += original }
            return .number(Double(result))
        }
        return values.count==1 ? values[0] : .array(values)
    }
}
