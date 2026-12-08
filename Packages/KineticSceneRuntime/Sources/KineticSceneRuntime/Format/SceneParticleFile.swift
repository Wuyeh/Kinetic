import Foundation

/// A particle resource defines a system shared by its emitters. Blocks execute in file order.
struct SceneParticleFile {
    enum Source: String { case sphererandom, boxrandom, layerimage }
    enum Initializer: String {
        case lifetimerandom, sizerandom, colorrandom, velocityrandom, rotationrandom, alpharandom
        case turbulentvelocityrandom, angularvelocityrandom, mapsequencebetweencontrolpoints
        case mapsequencearoundcontrolpoint, hsvcolorrandom, positionoffsetrandom, remapinitialvalue
        case colorlist, inheritinitialvaluefromevent, inheritcontrolpointvelocity
        case color, alpha
    }
    enum Operator: String {
        case movement, alphafade, sizechange, angularmovement, oscillatealpha, controlpointattract
        case colorchange, turbulence, oscillateposition, remapvalue, alphachange, vortex
        case reducemovementnearcontrolpoint, oscillatesize, vortex_v2, boids
        case maintaindistancebetweencontrolpoints, maintaindistancetocontrolpoint, capvelocity
        case collisionplane, collisionmodel, collisionquad, collisionbounds, collisionsphere
        case inheritvaluefromevent
    }
    enum Drawing: String { case sprite, spritetrail, rope, ropetrail }
    struct Block<Kind: RawRepresentable> where Kind.RawValue == String {
        let name: String
        let kind: Kind?
        let raw: SceneJSON
        var id: Int? { SceneField.integer(raw["id"]) }
    }
    struct Point {
        let id: Int
        let parent: Int?
        let offset: SIMD3<Float>
        let flags: Int
        let followsPointer: Bool
    }
    struct Child {
        let resource: String
        let id: Int?
        let event: String
        let capacity: Int?
        let flags: Int
        let firstPoint: Int
        let probability: Float
        let origin: SIMD3<Float>
        let scale: SIMD3<Float>
        let angles: SIMD3<Float>
    }

    let material: String
    let capacity: Int
    let startTime: Float
    let flags: Int
    let animationMode: String?
    let sequenceMultiplier: Float
    let emitters: [Block<Source>]
    let initializers: [Block<Initializer>]
    let operators: [Block<Operator>]
    let renderers: [Block<Drawing>]
    let controlPoints: [Point]
    let children: [Child]

    static func read(_ data: Data, limits: SceneLimits = .init()) throws -> Self {
        let row = try SceneJSON.parse(data, limits: limits)
        guard row.object != nil, let material = row["material"].string else {
            throw SceneRuntimeError.malformed("particle material")
        }
        func records(_ key: String) throws -> [SceneJSON] {
            if row[key] == .null { return [] }
            guard let records = row[key].array, records.allSatisfy({ $0.object != nil }) else {
                throw SceneRuntimeError.malformed("particle \(key)")
            }
            guard records.count <= limits.maximumObjects else { throw SceneRuntimeError.budgetExceeded("particle \(key)") }
            return records
        }
        func blocks<Kind>(_ key: String, _: Kind.Type) throws -> [Block<Kind>] {
            try records(key).map { record in
                guard let name = record["name"].string, !name.isEmpty else { throw SceneRuntimeError.malformed("particle \(key) name") }
                return .init(name: name, kind: Kind(rawValue: name.lowercased()), raw: record)
            }
        }
        func capacity(_ value: SceneJSON) throws -> Int? {
            guard value != .null else { return nil }
            guard let number = ScenePropertyValue(value)?.numberValue, let count = Int(exactly: number), count >= 0 else {
                throw SceneRuntimeError.malformed("particle maxcount")
            }
            guard count <= limits.maximumSceneParticles else { throw SceneRuntimeError.budgetExceeded("particle maxcount") }
            return count
        }
        let points = try records("controlpoint").map { item in
            guard let id = SceneField.integer(item["id"]) else { throw SceneRuntimeError.malformed("particle control point id") }
            return Point(id: id, parent: SceneField.integer(item["parentcontrolpoint"]),
                         offset: SceneField.vector3(item["offset"]) ?? .zero, flags: SceneField.integer(item["flags"]) ?? 0,
                         followsPointer: SceneField.flag(item["locktopointer"]) ?? false)
        }
        let children = try records("children").map { child in
            guard let path = child["name"].string else { throw SceneRuntimeError.malformed("particle child reference") }
            return try Child(resource: ScenePath.canonical(path), id: SceneField.integer(child["id"]),
                             event: child["type"].string ?? "static", capacity: capacity(child["maxcount"]),
                             flags: SceneField.integer(child["flags"]) ?? 0, firstPoint: SceneField.integer(child["controlpointstartindex"]) ?? 0,
                             probability: SceneField.number(child["probability"]) ?? 1, origin: SceneField.vector3(child["origin"]) ?? .zero,
                             scale: SceneField.vector3(child["scale"]) ?? .one, angles: SceneField.vector3(child["angles"]) ?? .zero)
        }
        let count = try capacity(row["maxcount"]) ?? 128
        guard count <= limits.maximumSceneParticles else { throw SceneRuntimeError.budgetExceeded("particle maxcount") }
        return try Self(material: ScenePath.canonical(material), capacity: count,
                        startTime: SceneField.number(row["starttime"]) ?? 0, flags: SceneField.integer(row["flags"]) ?? 0,
                        animationMode: row["animationmode"].string, sequenceMultiplier: SceneField.number(row["sequencemultiplier"]) ?? 1,
                        emitters: blocks("emitter", Source.self), initializers: blocks("initializer", Initializer.self),
                        operators: blocks("operator", Operator.self), renderers: blocks("renderer", Drawing.self),
                        controlPoints: points, children: children)
    }
}
