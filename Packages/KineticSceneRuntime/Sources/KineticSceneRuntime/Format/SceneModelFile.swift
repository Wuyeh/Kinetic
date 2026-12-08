import Foundation
import simd

/// Keeps the interleaved vertex buffer in its authored layout so renderers can upload it directly.
struct SceneModelFile {
    enum Attribute: CaseIterable {
        case position, normal, tangent, color, joints, weights, uv, secondUV

        var channel: (bit: UInt32, bytes: Int) {
            switch self {
            case .position: return (0, 12)
            case .normal: return (2, 12)
            case .tangent: return (4, 16)
            case .color: return (0x10000, 4)
            case .joints: return (0x800000, 16)
            case .weights: return (0x1000000, 16)
            case .uv: return (8, 8)
            case .secondUV: return (32, 8)
            }
        }
    }

    struct Mesh {
        let materials: [String]
        let bounds: [Float]
        let offsets: [Attribute: Int]
        let stride: Int
        let vertices: Data
        let indices: [UInt32]
        let indexWidth: Int
        var secondaryCoordinates = Data()
        var parts = [Part]()
        var masks = [Mask]()
        var vertexCount: Int { vertices.count / stride }

        func float(_ attribute: Attribute, vertex: Int, component: Int) -> Float? {
            guard vertex >= 0, vertex < vertexCount, let offset = offsets[attribute],
                  component >= 0, component < attribute.channel.bytes / 4 else { return nil }
            let index = vertex * stride + offset + component * 4
            return Float(bitPattern: vertices.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: index, as: UInt32.self)) })
        }
    }
    struct Part { let id: UInt32, start: Int, count: Int }
    struct Mask { let name: String, sources: [Int], targets: [Int] }

    let version: Int
    let meshes: [Mesh]
    let rig: SceneModelRig

    static func read(_ data: Data, limits: SceneLimits = .init()) throws -> Self {
        try limits.validate()
        guard data.count <= limits.maximumAssetBytes else { throw SceneRuntimeError.budgetExceeded("MDL bytes") }
        var input = SceneByteReader(data: Data(data))
        let tag = try input.tag()
        guard tag.hasPrefix("MDLV"), let version = Int(tag.suffix(4)), (4...23).contains(version) else {
            throw SceneRuntimeError.unsupported("MDL \(tag)")
        }
        let headerFlags = try input.uint32()
        let skins = try input.count32(upTo: limits.maximumObjects)
        let meshCount = try input.count32(upTo: limits.maximumObjects)
        guard skins > 0, meshCount > 0 else { throw SceneRuntimeError.malformed("MDL mesh count") }
        var vertexBudget = limits.maximumPuppetVertices
        var indexBudget = min(limits.maximumResidentBytes / 4, limits.maximumPuppetVertices * 12)
        var meshes = [Mesh]()
        for _ in 0..<meshCount {
            try Task.checkCancellation()
            let materials = try (0..<skins).map { _ in try ScenePath.canonical(input.cString()) }
            if try input.uint32() == 2 { _ = try input.uint32() }
            let bounds = try (0..<(version >= 17 ? 6 : 0)).map { _ in try input.float32() }
            let flags = version < 15 ? headerFlags : try input.uint32()
            guard flags & ~UInt32(0x181002f) == 0 else { throw SceneRuntimeError.unsupported("MDL vertex flags \(flags)") }
            var offsets = [Attribute: Int]()
            var stride = 0
            for attribute in Attribute.allCases where attribute == .position || flags & attribute.channel.bit != 0 {
                offsets[attribute] = stride
                stride += attribute.channel.bytes
            }
            let size = Int(try input.uint32())
            guard size > 0, size.isMultiple(of: stride) else { throw SceneRuntimeError.malformed("MDL vertex stride") }
            let count = size / stride
            guard count <= vertexBudget else { throw SceneRuntimeError.budgetExceeded("MDL vertices") }
            vertexBudget -= count
            let vertices = try input.read(size)
            let indexWidth = version >= 23 && count > 65_535 ? 4 : 2
            let sizeOfIndices = Int(try input.uint32())
            guard sizeOfIndices.isMultiple(of: 3 * indexWidth), sizeOfIndices <= input.remaining else {
                throw SceneRuntimeError.malformed("MDL triangle indices")
            }
            let numberOfIndices = sizeOfIndices / indexWidth
            guard numberOfIndices <= indexBudget else { throw SceneRuntimeError.budgetExceeded("MDL indices") }
            indexBudget -= numberOfIndices
            let indices = try (0..<numberOfIndices).map { _ -> UInt32 in
                let index = indexWidth == 4 ? try input.uint32() : UInt32(try input.uint16())
                guard index < count else { throw SceneRuntimeError.malformed("MDL vertex index") }
                return index
            }
            var mesh = Mesh(materials: materials, bounds: bounds, offsets: offsets, stride: stride,
                            vertices: vertices, indices: indices, indexWidth: indexWidth)
            if version >= 21 { try mesh.readParts(from: &input, limits: limits) }
            if version >= 22 { try mesh.readMasks(from: &input, limits: limits) }
            meshes.append(mesh)
        }
        let rig = try SceneModelRig.read(from: &input, limits: limits)
        // Validate floating point attributes and all active bone references before passing the bytes to Metal.
        for mesh in meshes {
            try mesh.vertices.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                for (attribute, offset) in mesh.offsets where attribute != .color && attribute != .joints {
                    for vertex in 0..<mesh.vertexCount {
                        for i in 0..<(attribute.channel.bytes / 4) {
                            let at = vertex * mesh.stride + i * 4
                            let value = Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: at + offset, as: UInt32.self)))
                            guard value.isFinite else { throw SceneRuntimeError.malformed("MDL non-finite vertex") }
                            if attribute == .weights, value != 0 {
                                guard value > 0, let joints = mesh.offsets[.joints],
                                      UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: at + joints, as: UInt32.self)) < rig.bones.count
                                else { throw SceneRuntimeError.malformed("MDL vertex bone") }
                            }
                        }
                    }
                }
            }
        }
        return Self(version: version, meshes: meshes, rig: rig)
    }
}

private extension SceneModelFile.Mesh {
    mutating func readParts(from input: inout SceneByteReader, limits: SceneLimits) throws {
        if try input.presence(), try input.presence() {
            _ = try input.read(3)
            let size = Int(try input.uint32())
            secondaryCoordinates = try input.read(max(size, vertexCount * 12))
        }
        guard try input.presence() else { return }
        let size = Int(try input.uint32())
        guard size.isMultiple(of: 16), size <= input.remaining else { throw SceneRuntimeError.malformed("MDL parts") }
        guard size / 16 <= limits.maximumObjects else { throw SceneRuntimeError.budgetExceeded("MDL parts") }
        for _ in 0..<(size / 16) {
            let id = try input.uint32()
            _ = try input.uint32()
            let start = Int(try input.uint32()), count = Int(try input.uint32())
            guard start + count <= indices.count else { throw SceneRuntimeError.malformed("MDL part range") }
            parts.append(.init(id: id, start: start, count: count))
        }
    }

    mutating func readMasks(from input: inout SceneByteReader, limits: SceneLimits) throws {
        func members(_ input: inout SceneByteReader) throws -> [Int] {
            let count = try input.count32(upTo: parts.count)
            return try (0..<count).map { _ in
                let index = Int(try input.uint32())
                guard parts.indices.contains(index) else { throw SceneRuntimeError.malformed("MDL mask part") }
                return index
            }
        }
        let count = try input.count32(upTo: limits.maximumObjects)
        for _ in 0..<count {
            _ = try input.read(8)
            let name = try input.cString()
            _ = try input.uint32()
            let targets = try members(&input), sources = try members(&input)
            masks.append(.init(name: name, sources: sources, targets: targets))
        }
    }
}

extension SceneByteReader {
    mutating func count32(upTo limit: Int) throws -> Int {
        let value = Int(try uint32())
        guard value <= limit else { throw SceneRuntimeError.budgetExceeded("MDL record count") }
        return value
    }

    mutating func presence() throws -> Bool {
        switch try uint8() {
        case 0: return false
        case 1: return true
        default: throw SceneRuntimeError.malformed("MDL presence flag")
        }
    }
}
