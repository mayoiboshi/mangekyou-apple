import Foundation
import MangekyouCore

/// Convert only the two known startup files while the notice is visible.
/// Playback still waits for the script to request the very same whole file.
enum FirstStartupMedia {
    static let logoPath = "movie/ロゴ.ogv"
    static let musicPath = "data1.pack/music/nbgm04.ogg"
    private static let musicDigest = "9436d283cd2ce62062401f8c79687ed78974088e9cc9a725e1d08371da2a821c"

    static func isLogo(_ source: ScriptLocation?, at location: ScriptLocation?) -> Bool {
        source?.sourceFile == logoPath && source?.sourceSHA256 == PlayerMovie.makerLogoDigest &&
            location?.sourceFile == "data7.pack/script/makerlogo/layout.s" &&
            location?.sourceSHA256 == "77db17fcee7a5c6888db6c8fde160798046aae547aa7b67fcb0000d95a766278"
    }

    static func prepare(catalog: ScriptModuleCatalog, assets: SafeDirectory,
                        ffmpeg: URL) -> [ScriptLocation: Task<PlayerMovie, Error>] {
        var pending: [ScriptLocation: Task<PlayerMovie, Error>] = [:]
        for (path, digest) in [(logoPath, PlayerMovie.makerLogoDigest), (musicPath, musicDigest)] {
            guard let reference = catalog.reference(forPhysical: path), reference.sourceSHA256 == digest,
                  let size = try? assets.withFile(path, { _, length in Int(length) }) else { continue }
            let source = reference.wholeFileLocation(byteLength: size)
            pending[source] = Task.detached(priority: .utility) {
                if path == logoPath {
                    return try await PlayerMovie.prepare(resource: source, assets: assets, ffmpeg: ffmpeg)
                }
                return try PlayerMovie.prepareAudio(source, assets: assets, ffmpeg: ffmpeg)
            }
        }
        return pending
    }
}
