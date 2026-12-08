import CoreGraphics
import Foundation
import ImageIO
import JavaScriptCore
import simd

/// One JavaScript context per scene. Authors' scripts run as written; `SceneScriptHost` gives them Wallpaper Engine's
/// documented surroundings. All JavaScriptCore entry points are called serially by the owning render actor.
///
/// A script that cannot be read, throws while it loads or runs past the time limit is switched off on its own; the scene
/// and the other scripts go on. A hook that throws only loses that call.
final class SceneScriptMachine {
    struct Frame {
        var values = [String:SceneJSON](), created = [Int:SceneJSON](), order = [Int]()
    }
    /// What a script failed with, for diagnostics.
    struct Failure: Equatable { var label: String, alive: Bool, error: String }

    private let context: JSContext, limits: SceneLimits
    private let deadline: @convention(c) (OpaquePointer?,Double,UnsafeRawPointer?,UnsafeMutableRawPointer?) -> Void
    private let group: JSContextGroupRef
    private var lastTime: Double?
    private var last = Frame()
    private var sentProperties: [String:ScenePropertyValue]
    private var sentMedia: [String:Any]?
    private var artwork: (key: String, colors: [String:[Double]]?)?
    /// Seconds a frame's scripts may run, and the first frame's, which also runs every `init`.
    static let frameLimit = 0.075, firstFrameLimit = 0.5, loadLimit = 0.5

    static func prepare(scene: SceneFile, ordered: [SceneFile.Object], assets: SceneDeviceAssets,
                        properties: [String:ScenePropertyValue] = [:], colorProperties: Set<String> = []) throws -> SceneScriptMachine? {
        let limits = assets.limits
        var programs = [[String:Any]](), scriptBytes = 0
        func source(_ json: SceneJSON) throws -> String? {
            guard var text = json.string, !text.isEmpty else { return nil }
            if text.hasSuffix(".js") && !text.contains("\n") {
                let bytes: Data
                do { bytes = try assets.resolver.read(text,maximumBytes:limits.maximumShaderBytes) }
                catch SceneRuntimeError.missingAsset { return nil }
                guard let file = String(data:bytes,encoding:.utf8) else { return nil }
                text = file
            }
            scriptBytes += text.utf8.count
            guard scriptBytes <= limits.maximumShaderBytes, programs.count < min(128,limits.maximumObjects) else {
                throw SceneRuntimeError.budgetExceeded("SceneScript programs")
            }
            return text
        }
        func settings(_ json: SceneJSON) -> (values: [String:Any], bindings: [String:String]) {
            var values = [String:Any](), bindings = [String:String]()
            for (key,entry) in json.object ?? [:] {
                values[key] = entry.seed.scriptObject
                if let name = entry["user"].string ?? entry["user"]["name"].string, !name.isEmpty { bindings[key] = name }
            }
            return (values,bindings)
        }
        func add(_ object: SceneFile.Object?, key: String, target: String, direct: Bool, value: Any, script: String, properties: SceneJSON) {
            let (values,bindings) = settings(properties)
            programs.append(["layer":object.map { $0.id as Any } ?? NSNull(),"key":key,"target":target,"direct":direct,"value":value,
                             "source":script,"settings":values,"bindings":bindings,
                             "label":"\(object.map { $0.name.isEmpty ? String($0.id) : $0.name } ?? "scene").\(key)"])
        }
        /// A value an author scripted, anywhere below a layer: the renderer reads it by the layer and the field's own name.
        func walk(_ json: SceneJSON, object: SceneFile.Object, field: String) throws {
            if let fields = json.object {
                if let script = try source(json["script"]) {
                    add(object,key:field,target:"\(object.id).\(field)",direct:false,value:json["value"].scriptObject,script:script,properties:json["scriptproperties"])
                    return
                }
                for (name,inner) in fields.sorted(by: { $0.key < $1.key }) where !["scriptproperties","animation","script"].contains(name) {
                    try walk(inner,object:object,field:name)
                }
            } else if let list = json.array {
                for inner in list { try walk(inner,object:object,field:field) }
            }
        }
        var rows = [[String:Any]]()
        for object in ordered {
            var values = [String:Any]()
            for (key,v) in object.source.object ?? [:] {
                switch v.seed {
                case .number(let n): values[key] = n
                case .bool(let b): values[key] = b
                case .string(let s): values[key] = s
                default: break
                }
            }
            values["origin"] = object.origin.value.list
            values["scale"] = object.scale.value.list
            values["angles"] = object.angles.value.degrees
            values["visible"] = object.visible.value
            let effects = (object.source["effects"].array ?? []).map { effect -> [String:Any] in
                let file = effect["file"].string ?? ""
                let name = effect["name"].string ?? URL(fileURLWithPath:file).deletingLastPathComponent().lastPathComponent
                return ["name":name,"visible":SceneField.flag(effect["visible"].seed) ?? true]
            }
            rows.append(["id":object.id,"name":object.name,"parent":object.parent.map { $0 as Any } ?? NSNull(),"values":values,"effects":effects])
            for (key,v) in (object.source.object ?? [:]).sorted(by: { $0.key < $1.key }) {
                switch key {
                case "script":
                    if let script = try source(v) {
                        add(object,key:"$layer",target:"",direct:false,value:NSNull(),script:script,properties:object.source["scriptproperties"])
                    }
                case "scriptproperties","animation": continue
                case "effects":
                    for (index,effect) in (v.array ?? []).enumerated() {
                        for (name,inner) in (effect.object ?? [:]).sorted(by: { $0.key < $1.key }) {
                            if name == "visible", let script = try source(inner["script"]) {
                                add(object,key:"visible",target:"\(object.id).effect\(index)",direct:false,value:inner["value"].scriptObject,
                                    script:script,properties:inner["scriptproperties"])
                            } else if !["scriptproperties","animation","script"].contains(name) {
                                try walk(inner,object:object,field:name)
                            }
                        }
                    }
                default:
                    if v.object != nil, let script = try source(v["script"]) {
                        let value: Any = key == "angles" ? (SceneField.vector3(v["value"]) ?? .zero).degrees : v["value"].scriptObject
                        add(object,key:key,target:"\(object.id).\(key)",direct:true,value:value,script:script,properties:v["scriptproperties"])
                    } else {
                        try walk(v,object:object,field:key)
                    }
                }
            }
        }
        guard !programs.isEmpty else { return nil }
        var modules = [String:String](), checked = Set<String>(), pending = programs.compactMap { $0["source"] as? String }
        let imports = try NSRegularExpression(pattern:#"(?<![\w$.])(?:import\s+[\w$*{}\s,]+?\s+from\s*|import\s*)(['"])([^'"\n]+)\1"#)
        while let text = pending.popLast() {
            let ns = text as NSString
            for match in imports.matches(in:text,range:NSRange(location:0,length:ns.length)) {
                let name = ns.substring(with:match.range(at:2))
                let key = Self.moduleKey(name)
                guard !key.isEmpty, checked.insert(key).inserted else { continue }
                guard checked.count <= limits.maximumReferenceDepth else { throw SceneRuntimeError.budgetExceeded("SceneScript modules") }
                for path in Self.modulePaths(name) {
                    guard let bytes = try? assets.resolver.read(path,maximumBytes:limits.maximumShaderBytes),
                          let module = String(data:bytes,encoding:.utf8) else { continue }
                    scriptBytes += bytes.count
                    guard scriptBytes <= limits.maximumShaderBytes else { throw SceneRuntimeError.budgetExceeded("SceneScript modules") }
                    modules[key] = module; pending.append(module); break
                }
            }
        }
        let base = (try? assets.resolver.read("scripts/jsclasses/baseclasses.js",maximumBytes:limits.maximumShaderBytes))
            .flatMap { String(data:$0,encoding:.utf8) }
        var general = [String:Any]()
        for (key,v) in scene.generalSource.object ?? [:] {
            switch v.seed {
            case .number(let n): general[key] = n
            case .bool(let b): general[key] = b
            case .string(let s): general[key] = s
            default: break
            }
        }
        let install: [String:Any] = ["maxLayers":limits.maximumObjects,"colorKeys":Array(colorProperties),"general":general,
                                     "props":properties.mapValues(\.scriptObject),"modules":modules,"layers":rows,"programs":programs]
        return try Self(base:base,install:install,count:programs.count,properties:properties,limits:limits)
    }

    private init(base: String?, install: [String:Any], count: Int, properties: [String:ScenePropertyValue], limits: SceneLimits) throws {
        self.limits = limits
        sentProperties = properties
        guard let context = JSContext(), let group = JSContextGetGroup(context.jsGlobalContextRef),
              let symbol = dlsym(UnsafeMutableRawPointer(bitPattern:-2),"JSContextGroupSetExecutionTimeLimit") else {
            throw SceneRuntimeError.unsupported("SceneScript execution limits")
        }
        self.context = context; self.group = group
        deadline = unsafeBitCast(symbol,to:type(of:deadline))
        deadline(group,Self.loadLimit,nil,nil)
        if let base {
            // The engine's own vector classes. A copy that does not run leaves Kinetic's stand-ins in their place.
            _ = context.evaluateScript(base,withSourceURL:URL(string:"scene:///scripts/jsclasses/baseclasses.js"))
            context.exception = nil
        }
        deadline(group,Self.loadLimit,nil,nil)
        _ = context.evaluateScript(SceneScriptHost.source,withSourceURL:URL(string:"kinetic:///scene-script-host.js"))
        try check()
        let data = try JSONSerialization.data(withJSONObject:install)
        guard data.count <= limits.maximumJSONBytes else { throw SceneRuntimeError.budgetExceeded("SceneScript definitions") }
        _ = context.objectForKeyedSubscript("__kineticInstall")?.call(withArguments:[String(decoding:data,as:UTF8.self)])
        try check()
        for index in 0..<count {
            deadline(group,Self.loadLimit,nil,nil)
            _ = context.objectForKeyedSubscript("__kineticLoad")?.call(withArguments:[index])
            if context.exception != nil { try abandon() }
        }
    }

    func frame(inputs: SceneFrameInputs, canvas: CGSize, screen: CGSize? = nil, media: SceneExternalInputs.Media, wallTime: Date = Date()) throws -> Frame {
        try Task.checkCancellation()
        let screen = screen ?? canvas
        var input: [String:Any] = [
            "time":inputs.time,"delta":lastTime.map { max(0,inputs.time-$0) } ?? 0,"wall":wallTime.timeIntervalSince1970*1000,
            "canvas":[canvas.width,canvas.height],"screen":[screen.width,screen.height],
            "pointer":[Double(inputs.pointer.x),Double(inputs.pointer.y)],
            "spectrum":["left":inputs.spectrum.left,"right":inputs.spectrum.right]
        ]
        if inputs.properties != sentProperties || lastTime == nil {
            input["props"] = inputs.properties.mapValues(\.scriptObject); sentProperties = inputs.properties
        }
        let described = describe(media)
        if sentMedia.map({ !NSDictionary(dictionary:$0).isEqual(to:described) }) ?? true {
            input["media"] = described; sentMedia = described
        }
        let data = try JSONSerialization.data(withJSONObject:input)
        guard data.count <= min(limits.maximumJSONBytes,2*1024*1024) else { throw SceneRuntimeError.budgetExceeded("SceneScript inputs") }
        deadline(group,lastTime == nil ? Self.firstFrameLimit : Self.frameLimit,nil,nil)
        let result = context.objectForKeyedSubscript("__kineticFrame")?.call(withArguments:[String(decoding:data,as:UTF8.self)])
        lastTime = inputs.time
        let output = context.exception == nil && result?.isString == true ? result?.toString() : nil
        guard let string = output, context.exception == nil else {
            // The time limit stopped a script: it is switched off and this frame keeps the values of the last one. A stop
            // while promise callbacks ran after the frame leaves no exception, and the result can no longer be read.
            try abandon(stopped: context.exception == nil)
            return last
        }
        guard string.utf8.count <= min(limits.maximumJSONBytes,2*1024*1024) else {
            throw SceneRuntimeError.budgetExceeded("SceneScript output")
        }
        let json = try SceneJSON.parse(Data(string.utf8),limits:limits)
        var frame = Frame(values:json["values"].object ?? [:])
        for (k,v) in json["created"].object ?? [:] {
            guard let id = Int(k), id <= -2000000000, v.object != nil else { continue }
            frame.created[id] = v
        }
        frame.order = (json["order"].array ?? []).compactMap(SceneField.integer)
        last = frame
        return frame
    }

    /// The scripts that failed, and whether each still runs.
    var failures: [Failure] {
        deadline(group,Self.frameLimit,nil,nil)
        guard let text = context.objectForKeyedSubscript("__kineticFailures")?.call(withArguments:[])?.toString(),
              let list = try? JSONSerialization.jsonObject(with:Data(text.utf8)) as? [[String:Any]] else { context.exception = nil; return [] }
        return list.map { Failure(label:$0["label"] as? String ?? "",alive:$0["alive"] as? Bool ?? false,error:$0["error"] as? String ?? "") }
    }

    /// After an exception escaped the host, the script that was running is switched off (all of them when the time limit
    /// stopped a promise callback). Any other exception with no script running is a failure of the host, which is reported.
    private func abandon(stopped known: Bool = false) throws {
        let message = String((context.exception?.toString() ?? "JavaScriptCore").prefix(240))
        context.exception = nil
        deadline(group,Self.frameLimit,nil,nil)
        let stopped = known || message.localizedCaseInsensitiveContains("terminated")
        let blamed = context.objectForKeyedSubscript("__kineticAbandon")?.call(withArguments:[stopped])?.toBool() ?? false
        context.exception = nil
        if !blamed { throw SceneRuntimeError.unsupported("SceneScript: \(message)") }
    }

    private func check() throws {
        guard let error = context.exception else { return }
        let message = String((error.toString() ?? "JavaScriptCore").prefix(240))
        context.exception = nil
        throw SceneRuntimeError.unsupported("SceneScript: \(message)")
    }

    private func describe(_ media: SceneExternalInputs.Media) -> [String:Any] {
        var out: [String:Any] = ["playing":media.playing]
        if let title = media.title { out["title"] = title }
        if let artist = media.artist { out["artist"] = artist }
        if let album = media.album { out["album"] = album }
        if let duration = media.duration, duration.isFinite { out["duration"] = duration }
        if let position = media.position, position.isFinite { out["position"] = position }
        if let picture = media.artwork {
            let key = "\(media.trackID ?? "")|\(media.title ?? "")|\(picture.count)"
            if artwork?.key != key { artwork = (key,Self.thumbnailColors(picture)) }
            if let colors = artwork?.colors { out["thumbnail"] = colors }
        }
        return out
    }

    /// The colours of a cover picture, by Kinetic's own simple reading: the whole picture's average, the averages of its
    /// lighter and darker halves, a text colour that stands out from the average, and the sample furthest from it.
    static func thumbnailColors(_ data: Data) -> [String:[Double]]? {
        guard let source = CGImageSourceCreateWithData(data as CFData,nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,
                                                                       kCGImageSourceThumbnailMaxPixelSize:32] as CFDictionary) else { return nil }
        let side = 8
        var pixels = [UInt8](repeating:0,count:side*side*4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data:buffer.baseAddress,width:side,height:side,bitsPerComponent:8,bytesPerRow:side*4,
                                          space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image,in:CGRect(x:0,y:0,width:side,height:side))
            return true
        }
        guard drawn else { return nil }
        let samples = stride(from:0,to:pixels.count,by:4).map { SIMD3(Double(pixels[$0]),Double(pixels[$0+1]),Double(pixels[$0+2]))/255 }
        func mean(_ list: [SIMD3<Double>]) -> SIMD3<Double> { list.isEmpty ? .zero : list.reduce(.zero,+)/Double(list.count) }
        func light(_ c: SIMD3<Double>) -> Double { 0.2126*c.x+0.7152*c.y+0.0722*c.z }
        let primary = mean(samples)
        let sorted = samples.sorted { light($0) > light($1) }
        let secondary = mean(Array(sorted.prefix(sorted.count/2))), tertiary = mean(Array(sorted.suffix(sorted.count/2)))
        let text: SIMD3<Double> = light(primary) > 0.5 ? .zero : .one
        let contrast = samples.max { simd_distance($0,primary) < simd_distance($1,primary) } ?? text
        func list(_ c: SIMD3<Double>) -> [Double] { [c.x,c.y,c.z] }
        return ["primary":list(primary),"secondary":list(secondary),"tertiary":list(tertiary),"text":list(text),"contrast":list(contrast)]
    }

    static func moduleKey(_ name: String) -> String {
        var key = name.replacingOccurrences(of:"\\",with:"/")
        if key.hasPrefix("./") { key.removeFirst(2) }
        if key.lowercased().hasSuffix(".js") { key.removeLast(3) }
        return (key.split(separator:"/").last.map(String.init) ?? "").lowercased()
    }
    static func modulePaths(_ name: String) -> [String] {
        var path = name.replacingOccurrences(of:"\\",with:"/")
        if path.hasPrefix("./") { path.removeFirst(2) }
        if path.contains("/") || path.lowercased().hasSuffix(".js") {
            if !path.lowercased().hasSuffix(".js") { path += ".js" }
            return ["scripts/"+path,path]
        }
        return ["scripts/jsmodules/\(path.lowercased()).js","scripts/jsmodules/\(path).js","scripts/\(path).js"]
    }
}

private extension SIMD3 where Scalar == Float {
    var list: [Double] { [Double(x),Double(y),Double(z)] }
    /// A scene file keeps a turn in radians; scripts read and write it in degrees.
    var degrees: [Double] { list.map { $0*180 / .pi } }
}

private extension ScenePropertyValue {
    var scriptObject: Any {
        switch self {
        case .number(let n): return n
        case .bool(let b): return b
        case .string(let s): return s
        }
    }
}

private extension SceneJSON {
    var scriptObject: Any {
        switch self {
        case .null: return NSNull()
        case .string(let s): return s
        case .number(let n): return n
        case .bool(let b): return b
        case .array(let a): return a.map(\.scriptObject)
        case .object(let o): return o.mapValues(\.scriptObject)
        }
    }
}
