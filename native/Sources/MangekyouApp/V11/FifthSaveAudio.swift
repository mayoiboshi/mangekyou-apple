import Foundation
import MangekyouCore

/// A save can be published long after the player first opened the menu.
/// Observe the player cursors at publication, on the main actor that owns them.
final class FifthSaveAudio: Sendable {
    typealias Extents = [ScriptLocation: ScriptMovieHeader.VorbisFrameExtent]
    typealias Sampler = @MainActor @Sendable (ScriptMachine, Extents) throws -> SystemSaveAudioObservation
    private let sampler: Sampler

    init(_ sampler: @escaping Sampler) { self.sampler = sampler }

    static func extents(for sources: [ScriptLocation], in assets: SafeDirectory,
                        cached: Extents = [:]) throws -> Extents {
        var result = Extents()
        for source in Set(sources) {
            if let extent = cached[source] {
                result[source] = extent
                continue
            }
            let data = try assets.read(source.sourceFile, limit: 16 * 1024 * 1024)
            guard source.byteOffset == 0, source.rangeSHA256 == source.sourceSHA256,
                  data.count == source.byteLength, data.sha256Hex == source.sourceSHA256 else {
                throw ResourceError.rejected("saved_stream_extent_source_changed")
            }
            result[source] = try ScriptMovieHeader.vorbisFrameExtent(data)
        }
        return result
    }

    func observe(_ snapshot: ScriptMachine, assets: SafeDirectory) -> SystemSaveAudioObservation {
        do {
            let sources = snapshot.activeStreamPlaybackSnapshots.values.compactMap(\.source)
            let extents = try Self.extents(for: sources, in: assets)
            if Thread.isMainThread {
                return try MainActor.assumeIsolated { try sampler(snapshot, extents) }
            }
            return try DispatchQueue.main.sync { try sampler(snapshot, extents) }
        } catch {
            return .init(machine: snapshot, issue: String(describing: error))
        }
    }
}
