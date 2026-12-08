import Foundation
import Metal
import CoreGraphics

/// Own renderer diagnostics, including only frames for which this command queue observed completion.
public struct ScenePerformanceSample: Codable, Sendable {
    public let rendererID: UUID
    public internal(set) var renderedFrames: UInt64 = 0, frameWallSeconds: Double = 0
    public internal(set) var completedGPUFrames: UInt64 = 0, gpuSeconds: Double? = nil
    public internal(set) var preferredFPS = 30, isPaused = true
    public internal(set) var textureBytes = 0, renderTargetBytes = 0, deviceAllocatedBytes = 0, activeParticles = 0, rendererCount = 1
}

struct ScenePresentedTexture: @unchecked Sendable {
    let texture: MTLTexture
    let bytes: Int
}

extension ScenePlaybackEngine {
    func presented(size: CGSize, time: Double, pointer: SIMD2<Float>, spectrum: SceneAudioSpectrum,
                   fit: SceneDisplayFit, crop: SceneDisplayCrop?) async throws -> ScenePresentedTexture {
        let target = try outputTarget(size:size)
        try await render(into:target,time:time,pointer:pointer,spectrum:spectrum,fit:fit,crop:crop)
        advanceOutput()
        return .init(texture:target,bytes:residentBytes)
    }
}
