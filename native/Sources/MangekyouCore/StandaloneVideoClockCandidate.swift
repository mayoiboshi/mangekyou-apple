import Foundation

/// Explicitly supplied research identity; never enabled by the player by default.
package struct ResearchVideoSaveProfile: Sendable {
    package let sourceSHA256: String
    package let filterSHA256: String
    package let duration: Int32
    package let maximumStaleSnapshotTicks: Int64

    package init(sourceSHA256: String, filterSHA256: String, duration: Int32,
                 maximumStaleSnapshotTicks: Int64 = 0) {
        self.sourceSHA256 = sourceSHA256
        self.filterSHA256 = filterSHA256
        self.duration = duration
        self.maximumStaleSnapshotTicks = maximumStaleSnapshotTicks
    }

    func matches(_ source: ScriptLocation, filters: [Int32: String]) -> Bool {
        guard source.sourceSHA256 == sourceSHA256, source.rangeSHA256 == sourceSHA256,
              source.byteOffset == 0, source.sourceFile.lowercased().hasSuffix(".ogv") else { return false }
        if filters.isEmpty { return filterSHA256 == Data().sha256Hex }
        guard filters.count == 1, let descriptor = filters[0] else { return false }
        return Data(descriptor.utf8).sha256Hex == filterSHA256
    }
}

/// Candidate for the first layer of a standalone looping video.
/// The duration and identity must be independently verified by the caller.
package enum StandaloneVideoClockCandidate {
    // The original standalone Theora surface bypasses the static-image filter
    // copy. Preserve the descriptor observed in this title for script and save
    // state while sampling the decoder's video surface.
    static func supportsDirectSurfaceFilters(_ filters: [Int32: String],
                                             source: ScriptLocation?, duration: Int32) -> Bool {
        if filters.isEmpty { return true }
        guard filters.count == 1, let descriptor = filters[0] else { return false }
        // K07 and K09 retain the slot-zero descriptor when the script
        // loads these ten-second video surfaces on the same layer.
        if descriptor == "blur,5,5" {
            guard let source, duration == 10_000, source.byteOffset == 0,
                  source.rangeSHA256 == source.sourceSHA256 else { return false }
            switch source.sourceSHA256 {
            case "21993ef14f8f3efa9239f52cbb0335616d4760e89f4e7d6c70b19b745de08a9d":
                return source.sourceFile == "data3.pack/画像/movie/nofox_s.ogv" && source.byteLength == 8_265_705
            case "c23da02eb63e115c854321a871c17a4d7451543dc819b0cf8594d987471517e7":
                return source.sourceFile == "data3.pack/画像/movie/波羅密多改.ogv" && source.byteLength == 7_768_681
            default: return false
            }
        }
        guard descriptor.utf8.count == 33 else { return false }
        return Data(descriptor.utf8).sha256Hex == "b9b034a63dd1b677f362afed77e9819175c37db49f175c9b869b349ffa20bb6c"
    }

    package static func advance(times: [Int32], auxiliary: [Int32], delta: Int32,
                                duration: Int32) -> (times: [Int32], auxiliary: [Int32])? {
        guard times.count == 256, auxiliary.count == 256, duration >= 51,
              (0...50).contains(delta), auxiliary[0] == 0 else { return nil }
        let current = Float(bitPattern: UInt32(bitPattern: times[0]))
        guard current.isFinite, current >= 0, current < Float(duration) else { return nil }
        var next = current + Float(delta)
        guard next.isFinite else { return nil }
        if next >= Float(duration) { next -= Float(duration) }
        var updated = times
        updated[0] = Int32(bitPattern: next.bitPattern)
        return (updated, auxiliary)
    }
}
