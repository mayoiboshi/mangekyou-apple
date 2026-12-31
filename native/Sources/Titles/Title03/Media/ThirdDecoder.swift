import Foundation

package enum ThirdDecoder {
    package static func configure(_ process: Process, ffmpeg: URL) {
        let runtime = ffmpeg.deletingLastPathComponent().deletingLastPathComponent()
        let media = runtime.deletingLastPathComponent().deletingLastPathComponent()
        let libs = [runtime.appendingPathComponent("lib"), media.appendingPathComponent("x265/4.3/lib")]
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                               "DYLD_LIBRARY_PATH": libs.map(\.path).joined(separator: ":")]
    }
}
