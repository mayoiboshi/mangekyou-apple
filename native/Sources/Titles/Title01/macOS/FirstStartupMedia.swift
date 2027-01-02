import Foundation
import MangekyouCore

/// Convert only the two known startup files while the notice is visible.
/// Playback still waits for the script to request the very same whole file.
enum FirstStartupMedia {
    static let logoPath = "movie/ロゴ.ogv"
    static let musicPath = "data1.pack/music/nbgm04.ogg"
    private static let musicDigest = "9436d283cd2ce62062401f8c79687ed78974088e9cc9a725e1d08371da2a821c"

    static func isLogo(_ source: ScriptLocation?, at location: ScriptLocation?) -> Bool {
        // A Windows installation may expose a different spelling of the
        // movie path. Check the whole file and the script that requested it.
        source?.sourceSHA256 == PlayerMovie.makerLogoDigest && source?.rangeSHA256 == PlayerMovie.makerLogoDigest &&
            source?.byteOffset == 0 &&
            location?.sourceFile == "data7.pack/script/makerlogo/layout.s" &&
            location?.sourceSHA256 == "77db17fcee7a5c6888db6c8fde160798046aae547aa7b67fcb0000d95a766278"
    }

    typealias Supplier = @Sendable (String) throws -> ScriptLocation

    // Direct reads already supply the bytes needed to identify a track.
    // Asking for a file descriptor just to get the length would materialize
    // the whole pack member a second time on the playback actor.
    static func directSupplier(_ runtime: QlieRuntimeCatalog, assets: SafeDirectory) -> Supplier {
        let index = runtime.resourceIndex
        return { logical in
            guard let entry = index[try ScriptModuleCatalog.key(logical)] else {
                throw ResourceError.rejected("first_media_not_indexed")
            }
            try Task.checkCancellation()
            let bytes = try assets.read(entry.sourceFile, limit: 8 * 1024 * 1024)
            let ref = ScriptModuleReference(logicalPath: entry.logicalPath, sourceFile: entry.sourceFile,
                                             sourceSHA256: bytes.sha256Hex)
            return ref.wholeFileLocation(byteLength: bytes.count)
        }
    }

    static func preparedLocation(_ path: String, catalog: ScriptModuleCatalog?,
                                 assets: SafeDirectory) -> ScriptLocation? {
        guard let ref = catalog?.reference(forPhysical: path),
              let size = try? assets.withFile(path, { _, length in Int(length) }) else { return nil }
        return ref.wholeFileLocation(byteLength: size)
    }

    static func prepare(catalog: ScriptModuleCatalog, supplier: Supplier?, assets: SafeDirectory,
                        ffmpeg: URL) -> [ScriptLocation: Task<PlayerMovie, Error>] {
        var pending: [ScriptLocation: Task<PlayerMovie, Error>] = [:]
        for (path, digest) in [(logoPath, PlayerMovie.makerLogoDigest), (musicPath, musicDigest)] {
            let logical = path == logoPath ? path : "music/nbgm04.ogg"
            guard let source = preparedLocation(path, catalog: catalog, assets: assets) ?? (try? supplier?(logical)),
                  source.sourceSHA256 == digest else { continue }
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
    typealias Job = Task<(source: ScriptLocation, movie: PlayerMovie), Error>
    private var jobs: [String: Job] = [:]

    mutating func take(_ source: ScriptLocation) -> Job? {
        jobs.removeValue(forKey: source.sourceFile)
    }

    mutating func update(_ candidates: [String], catalog: ScriptModuleCatalog?, supplier: FirstStartupMedia.Supplier?,
                         assets: SafeDirectory, ffmpeg: URL,
                         cached: (ScriptLocation) -> Bool) {
        var next: [String: Job] = [:]
        for logical in candidates {
            let path = "data1.pack/" + logical
            if let pending = jobs.removeValue(forKey: path) {
                next[path] = pending
                continue
            }
            let known = FirstStartupMedia.preparedLocation(path, catalog: catalog, assets: assets)
            if let known, cached(known) { continue }
            guard known != nil || supplier != nil else { continue }
            next[path] = Task.detached(priority: .utility) {
                guard let source = try known ?? supplier?(logical), source.sourceFile == path,
                      (1...8 * 1024 * 1024).contains(source.byteLength) else {
                    throw ResourceError.rejected("first_skip_hint_unavailable")
                }
                let movie = try PlayerMovie.prepareAudio(source, assets: assets, ffmpeg: ffmpeg,
                    fastLossless: logical.hasPrefix("music/"))
                return (source, movie)
            }
        }
        cancel()
        jobs = next
    }

    mutating func cancel() {
        for job in jobs.values {
            job.cancel()
            Task.detached { (try? await job.value)?.movie.remove() }
        }
        jobs.removeAll()
    }
}
