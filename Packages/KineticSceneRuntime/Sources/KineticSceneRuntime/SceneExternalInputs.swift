import Foundation
import KineticWPEEngine

/// Optional host inputs. These APIs never capture audio or request player permissions.
@MainActor public enum SceneExternalInputs {
    public private(set) static var systemAudio: SceneAudioSpectrum?
    public static func publishSystemAudio(_ value: SceneAudioSpectrum?) {
        systemAudio = value
        let spectrum = value ?? .silence
        KineticWPEAudioInput.publish(left: spectrum.left, right: spectrum.right)
    }
    /// A recording pins the pointer (across the view from its top left corner, 0 to 1) so that a frame does not depend on
    /// where the mouse happens to be. nil follows the mouse.
    static var pinnedPointer: SIMD2<Double>?
    struct Media: Sendable, Equatable {
        var playing = false
        var title: String?, artist: String?, album: String?, duration: Double?, position: Double?, trackID: String?, playerBundleID: String?, artwork: Data?
    }
    private(set) static var media = Media()
    public static func publishMedia(playing: Bool, title: String?, artist: String? = nil, album: String? = nil,
                                    duration: Double? = nil, position: Double? = nil, trackID: String? = nil,
                                    playerBundleID: String? = nil, artwork: Data? = nil) {
        media = Media(playing:playing,title:title,artist:artist,album:album,duration:duration,position:position,trackID:trackID,
                      playerBundleID:playerBundleID,artwork:artwork.flatMap { $0.count <= 8*1024*1024 ? $0 : nil })
        KineticWPENowPlayingInput.publish(playing: playing, title: title, artist: artist, album: album,
            duration: duration, position: position, trackID: trackID, playerBundleID: playerBundleID, artwork: artwork)
    }
}
