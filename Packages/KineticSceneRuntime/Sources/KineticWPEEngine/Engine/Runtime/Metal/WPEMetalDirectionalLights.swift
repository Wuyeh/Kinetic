#if !LITE_BUILD
import Foundation
import simd

/// Native generic4's directional lighting, resolved through the same live
/// parent matrices as its model meshes. The first row is the count, followed
/// by direction/radiance pairs; the bounded payload fits Metal's inline bytes.
struct WPEMetalDirectionalLights: Equatable {
    static let maximumCount = 64
    var rows: [SIMD4<Float>] = [.zero]

    init() {}

    init(
        lights: [WPESceneLightObject],
        localTransforms: [String: WPERenderObjectTransform],
        parentByID: [String: String],
        origins: [String: SIMD3<Double>] = [:],
        scales: [String: SIMD3<Double>] = [:],
        angles: [String: SIMD3<Double>] = [:],
        visibility: [String: Bool] = [:]
    ) {
        var resolver = WPEObjectModelMatrixResolver(
            localTransforms: localTransforms, parentByID: parentByID,
            origins: origins, scales: scales, angles: angles
        )
        for light in lights where light.type == .directional && (visibility[light.id] ?? light.visible) {
            guard rows.count / 2 < Self.maximumCount,
                  light.intensity.isFinite, light.intensity > 0,
                  let world = resolver.resolve(light.id, requiringCompleteHierarchy: true) else { continue }
            // WPE's directional light emits along local +X: the surface-to-light
            // vector is -X. w=0 excludes translations, including animated origins.
            let vector = world * SIMD4<Double>(-1, 0, 0, 0)
            let direction = SIMD3<Double>(vector.x, vector.y, vector.z)
            let length = simd_length(direction)
            let radiance = SIMD3<Float>(
                Float(max(0, light.color.x) * light.intensity),
                Float(max(0, light.color.y) * light.intensity),
                Float(max(0, light.color.z) * light.intensity)
            )
            guard direction.x.isFinite, direction.y.isFinite, direction.z.isFinite,
                  length.isFinite, length > 1e-12,
                  light.color.x.isFinite, light.color.y.isFinite, light.color.z.isFinite,
                  radiance.x.isFinite, radiance.y.isFinite, radiance.z.isFinite else { continue }
            let unit = SIMD3<Float>(direction / length)
            rows.append(SIMD4<Float>(unit.x, unit.y, unit.z, 0))
            rows.append(SIMD4<Float>(radiance.x, radiance.y, radiance.z, 0))
        }
        rows[0].x = Float((rows.count - 1) / 2)
    }
}
#endif
