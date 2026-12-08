import Foundation
import simd

struct SceneModelRig {
    struct Bone {
        let name: String
        let parent: Int?
        let bind: simd_float4x4
        let simulation: UInt32
        let settings: String
        var worldBind: simd_float4x4?
    }
    struct Anchor { let bone: Int, name: String, bind: simd_float4x4 }
    struct Pose { let translation: SIMD3<Float>, euler: SIMD3<Float>, scale: SIMD3<Float> }
    struct Clip {
        let id: Int
        let name: String
        let mode: String
        let fps: Float
        let frameCount: Int
        let tracks: [[Pose]]
        let events: [(UInt32, String)]
        let auxiliary: Data
    }

    var bones = [Bone]()
    var anchors = [Anchor]()
    var clips = [Clip]()
    var extras = [String: Data]()

    static func read(from file: inout SceneByteReader, limits: SceneLimits) throws -> Self {
        var rig = Self()
        var seen = Set<String>()
        while file.remaining > 0 {
            if file.data[file.offset] == 0 { _ = try file.uint8(); continue }
            let tag = try file.tag()
            let kind = String(tag.prefix(4))
            guard let version = Int(tag.suffix(4)), version > 0, seen.insert(kind).inserted else {
                throw SceneRuntimeError.malformed("MDL section \(tag)")
            }
            let end = Int(try file.uint32())
            let length = end == 0 ? file.remaining : end - file.offset
            var body = try SceneByteReader(data: file.read(length))
            switch kind {
            case "MDLS":
                try rig.readSkeleton(&body, version: version, limits: limits)
            case "MDAT":
                let count = Int(try body.uint16())
                guard count <= limits.maximumObjects else { throw SceneRuntimeError.budgetExceeded("MDL attachments") }
                for _ in 0..<count {
                    let bone = Int(try body.uint16())
                    guard rig.bones.indices.contains(bone) else { throw SceneRuntimeError.malformed("MDL anchor bone") }
                    rig.anchors.append(try Anchor(bone: bone, name: body.cString(), bind: body.matrix()))
                }
            case "MDLE":
                guard try body.uint32() == rig.bones.count * 64 else { throw SceneRuntimeError.malformed("MDL world binds") }
                for i in rig.bones.indices { rig.bones[i].worldBind = try body.matrix() }
            case "MDLA":
                try rig.readClips(&body, version: version, limits: limits)
            default: break
            }
            if body.remaining > 0 { rig.extras[tag] = try body.read(body.remaining) }
        }
        return rig
    }

    private mutating func readSkeleton(_ input: inout SceneByteReader, version: Int, limits: SceneLimits) throws {
        let count = Int(try input.uint16())
        _ = try input.uint16()
        guard count <= limits.maximumPuppetBones else { throw SceneRuntimeError.budgetExceeded("MDL bones") }
        for index in 0..<count {
            let name = try input.cString(), simulation = try input.uint32(), parent = try input.uint32()
            guard parent == .max || parent < index, try input.uint32() == 64 else {
                throw SceneRuntimeError.malformed("MDL bone hierarchy or bind")
            }
            bones.append(try Bone(name: name, parent: parent == .max ? nil : Int(parent),
                                  bind: input.matrix(), simulation: simulation, settings: input.cString()))
        }
        if version == 2 && input.remaining >= 3 {
            _ = try input.uint16()
            if try input.presence() {
                for i in bones.indices { bones[i].worldBind = try input.matrix() }
            }
        }
    }

    private mutating func readClips(_ input: inout SceneByteReader, version: Int, limits: SceneLimits) throws {
        guard version <= 6 else { throw SceneRuntimeError.unsupported("MDLA \(version)") }
        let count = try input.count32(upTo: limits.maximumObjects)
        var budget = limits.maximumPuppetKeys
        var ids = Set<Int>()
        for index in 0..<count {
            let id = Int(Int32(bitPattern: try input.uint32()))
            guard ids.insert(id).inserted, try input.uint32() == 0 else { throw SceneRuntimeError.malformed("MDL animation id") }
            var name = try input.cString()
            if name.isEmpty { name = try input.cString() }
            let mode = try input.cString(), fps = try input.float32()
            let frames = try input.count32(upTo: budget)
            _ = try input.uint32()
            let channels = try input.count32(upTo: bones.count)
            guard frames > 0, fps > 0, channels > 0 else { throw SceneRuntimeError.malformed("MDL animation timing") }
            let samples = channels * (frames + 1)
            guard samples <= budget else { throw SceneRuntimeError.budgetExceeded("MDL keyframes") }
            budget -= samples
            var tracks = [[Pose]]()
            for _ in 0..<channels {
                _ = try input.uint32()
                let size = Int(try input.uint32())
                guard size == (frames + 1) * 36, size <= input.remaining else { throw SceneRuntimeError.malformed("MDL track length") }
                tracks.append(try (0...frames).map { _ in
                    try Pose(translation: input.vector3(), euler: input.vector3(), scale: input.vector3())
                })
            }
            let start = input.offset
            if version >= 3 { try input.animationExtras(version: version, channels: channels, frames: frames, limits: limits) }
            let auxiliary = input.data.subdata(in: start..<input.offset)
            let eventCount = try input.count32(upTo: limits.maximumPuppetKeys)
            let events = try (0..<eventCount).map { _ in try (input.uint32(), input.cString()) }
            clips.append(.init(id: id, name: name, mode: mode, fps: fps, frameCount: frames,
                               tracks: tracks, events: events, auxiliary: auxiliary))
            if index + 1 < count, input.peekWord() == 0, (input.peekWord(4) ?? 0) > 0, input.peekWord(8) == 0 {
                _ = try input.uint32()
            }
        }
    }
}

private extension SceneByteReader {
    func peekWord(_ advance: Int = 0) -> UInt32? {
        guard remaining >= advance + 4 else { return nil }
        return data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset + advance, as: UInt32.self)) }
    }

    mutating func vector3() throws -> SIMD3<Float> { try SIMD3(float32(), float32(), float32()) }
    mutating func matrix() throws -> simd_float4x4 {
        func column(_ reader: inout Self) throws -> SIMD4<Float> {
            try SIMD4(reader.float32(), reader.float32(), reader.float32(), reader.float32())
        }
        return try simd_float4x4(column(&self), column(&self), column(&self), column(&self))
    }

    @discardableResult
    mutating func floatPayload() throws -> Int {
        let length = Int(try uint32())
        guard length.isMultiple(of: 4) else { throw SceneRuntimeError.malformed("MDL curve byte count") }
        _ = try read(length)
        return length
    }

    mutating func curveSet(_ channels: Int) throws {
        if try presence() {
            for _ in 0..<channels {
                _ = try uint32()
                try floatPayload()
            }
        }
    }

    mutating func animationExtras(version: Int, channels: Int, frames: Int, limits: SceneLimits) throws {
        let kind = try uint32()
        switch kind {
        case 0:
            let lengths = [4, 36].map { UInt32((frames + 1) * $0) }
            if let bytes = peekWord(), lengths.contains(bytes) {
                try floatPayload()
                while peekWord() == 0, let bytes = peekWord(4), lengths.contains(bytes) {
                    _ = try uint32()
                    try floatPayload()
                }
            }
        case 1:
            let extra = try floatPayload()
            if extra > 0 { _ = try uint32() }
            try floatPayload()
            if extra > 0 { _ = try uint32() }
        default: throw SceneRuntimeError.unsupported("MDL animation track \(kind)")
        }
        try curveSet(channels)
        if version >= 4, try presence() {
            let events = try count32(upTo: limits.maximumPuppetKeys)
            for _ in 0..<events {
                _ = try float32()
                let curves = Int(try uint16())
                _ = try uint16()
                for curve in 0..<curves {
                    if curve > 0 { _ = try uint16() }
                    try floatPayload()
                }
            }
        }
        if version >= 5 { _ = try read(24) }
        if version >= 6 { try curveSet(channels) }
    }
}
