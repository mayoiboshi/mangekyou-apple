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

/// A bounded lookahead while Skip is active. No speculative playback:
/// the decoder output is used only for an identical whole-file request.
struct FirstSkipAudio: Sendable {
    private var jobs: [ScriptLocation: Task<PlayerMovie, Error>] = [:]

    mutating func take(_ source: ScriptLocation) -> Task<PlayerMovie, Error>? {
        jobs.removeValue(forKey: source)
    }

    mutating func update(_ candidates: [ScriptModuleReference], assets: SafeDirectory, ffmpeg: URL,
                         cached: (ScriptLocation) -> Bool) {
        var next: [ScriptLocation: Task<PlayerMovie, Error>] = [:]
        for reference in candidates {
            if let source = jobs.keys.first(where: {
                $0.sourceFile == reference.sourceFile && $0.sourceSHA256 == reference.sourceSHA256
            }) {
                next[source] = take(source)
                continue
            }
            guard let size = try? assets.withFile(reference.sourceFile, { _, size in Int(size) }),
                  (1...8 * 1024 * 1024).contains(size) else { continue }
            let source = reference.wholeFileLocation(byteLength: size)
            guard !cached(source) else { continue }
            next[source] = Task.detached(priority: .utility) {
                try PlayerMovie.prepareAudio(source, assets: assets, ffmpeg: ffmpeg,
                    fastLossless: source.sourceFile.hasPrefix("data1.pack/music/"))
            }
        }
        cancel()
        jobs = next
    }

    mutating func cancel() {
        for job in jobs.values {
            job.cancel()
            Task.detached { (try? await job.value)?.remove() }
        }
        jobs.removeAll()
    }
}
