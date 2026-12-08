import Foundation
import Metal

/// Opt-in measurements from this renderer, rather than system-wide GPU utilisation.
/// Texture estimates exclude render targets; deviceAllocatedBytes is a device total
/// and must not be added to either estimate. Unsupported GPU timing stays nil.
public struct KineticScenePerformanceSnapshot: Codable, Sendable {
    public let rendererID: UUID
    public let renderedFrames: UInt64
    public let frameWallSeconds: Double
    public let completedGPUFrames: UInt64
    public let gpuSeconds: Double?
    public let preferredFPS: Int
    public let isPaused: Bool
    public let textureBytes: Int
    public let renderTargetBytes: Int
    public let deviceAllocatedBytes: Int
    public let activeParticles: Int
    public let rendererCount: Int
}

/// Only installed by an explicit diagnostics consumer. Completion handlers retain
/// this small counter, never the renderer, view, texture, or command buffer.
final class WPEPerformanceRecorder: @unchecked Sendable {
    let rendererID = UUID()
    private let lock = NSLock()
    private var frames: UInt64 = 0
    private var frameSeconds = 0.0
    private var gpuFrames: UInt64 = 0
    private var gpuSeconds = 0.0

    func recordFrame(seconds: Double) {
        lock.lock(); defer { lock.unlock() }
        frames &+= 1; frameSeconds += max(0, seconds)
    }
    func attach(to commandBuffer: MTLCommandBuffer) {
        commandBuffer.addCompletedHandler { [self] buffer in
            let seconds = buffer.gpuEndTime - buffer.gpuStartTime
            guard buffer.status == .completed, buffer.gpuStartTime > 0, seconds > 0, seconds.isFinite else { return }
            lock.lock(); defer { lock.unlock() }
            gpuFrames &+= 1; gpuSeconds += seconds
        }
    }
    func values() -> (frames: UInt64, wall: Double, gpuFrames: UInt64, gpu: Double?) {
        lock.lock(); defer { lock.unlock() }
        return (frames, frameSeconds, gpuFrames, gpuFrames == 0 ? nil : gpuSeconds)
    }
}
