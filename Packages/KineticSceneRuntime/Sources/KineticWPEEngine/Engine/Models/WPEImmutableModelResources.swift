import CryptoKit
import Foundation

/// Only authored, immutable geometry/animation data is shared. Palettes,
/// transforms, uniforms, clocks and targets remain owned by each renderer.
final class WPEImmutableModelResource: Sendable, Equatable {
    let model: WPEPuppetModel
    init(model: WPEPuppetModel, retainsSourceBytes: Bool = false) {
        // The parser retains original bytes for inspection/round trips. Runtime
        // rendering uses the decoded meshes/bones/clips only; keep those values
        // but release the additional full serialized CPU copy after preparation.
        self.model = retainsSourceBytes ? model : WPEPuppetModel(version: model.version,
            meshes: model.meshes, bones: model.bones, animations: model.animations,
            attachments: model.attachments, authoredData: nil)
    }
    static func == (lhs: WPEImmutableModelResource, rhs: WPEImmutableModelResource) -> Bool {
        lhs === rhs || lhs.model == rhs.model
    }
}

/// Content-addressed weak interning: there is no warm cache after the final
/// scene/preview releases its lease, and replacing an asset changes its key.
final class WPEImmutableModelResources: @unchecked Sendable {
    private struct Entry { weak var resource: WPEImmutableModelResource? }
    private let lock = NSLock()
    private var entries: [SHA256.Digest: Entry] = [:]
    private let enabled: Bool
    private let retainsSourceBytes: Bool
    static let shared = WPEImmutableModelResources()

    init(enabled: Bool = true, retainsSourceBytes: Bool = false) {
        #if DEBUG
        self.enabled = enabled && ProcessInfo.processInfo.environment["WPE_SHARE_IMMUTABLE_MODELS"] != "0"
        self.retainsSourceBytes = retainsSourceBytes || ProcessInfo.processInfo.environment["WPE_RETAIN_MODEL_SOURCE_BYTES"] == "1"
        #else
        self.enabled = enabled
        self.retainsSourceBytes = retainsSourceBytes
        #endif
    }
    func load(data: Data, parse: (Data) throws -> WPEPuppetModel = { try WPEMdlParser.parse(data: $0) }) throws -> WPEImmutableModelResource {
        guard enabled else { return WPEImmutableModelResource(model: try parse(data), retainsSourceBytes: retainsSourceBytes) }
        let key = SHA256.hash(data: data)
        lock.lock()
        entries = entries.filter { $0.value.resource != nil }
        let existing = entries[key]?.resource
        lock.unlock()
        if let existing { return existing }
        // Parsing stays outside the lock. Concurrent first loads may prepare
        // twice, but publish one immutable value without blocking other assets.
        let candidate = WPEImmutableModelResource(model: try parse(data), retainsSourceBytes: retainsSourceBytes)
        lock.lock(); defer { lock.unlock() }
        if let winner = entries[key]?.resource { return winner }
        entries[key] = Entry(resource: candidate)
        return candidate
    }
    var liveResourceCount: Int {
        lock.lock(); defer { lock.unlock() }
        return entries.values.filter { $0.resource != nil }.count
    }
}
