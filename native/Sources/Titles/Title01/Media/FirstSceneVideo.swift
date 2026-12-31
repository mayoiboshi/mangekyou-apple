import Foundation
import MangekyouCore

/// First-title clips that run alongside the script use a 24 Hz timeline.
/// The platform stream still checks the complete source, dimensions and rate.
package enum FirstSceneVideo {
    package static let frameRate: Int64 = 24

    package static let titleBackgroundSHA256 =
        "73278542dd4389b874b3175ee2367f24d5c506f94adb4e219b7e716b68e3011c"

    package static func accepts(_ source: ScriptLocation) -> Bool {
        source.sourceFile.hasPrefix("data1.pack/image/") ||
            source.sourceFile == "movie/万華鏡.ogv" ||
            source.sourceSHA256 == titleBackgroundSHA256
    }

    package static func frameCount(_ bytes: Data, height: Int, embedded: Bool) throws -> Int64 {
        let timing = try ScriptMovieHeader.theoraVideoTiming(bytes)
        guard !embedded, height == 720, (1...720).contains(timing.frameCount) else {
            throw ResourceError.rejected("first_scene_video_bounds")
        }
        return timing.frameCount
    }
}
