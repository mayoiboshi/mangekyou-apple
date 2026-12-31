import Foundation
import MangekyouCore

/// Frame clocks and member ranges from the installed, pinned movie profile.
/// The main ending and standalone cut-in use their own AVPlayer requests.
package struct SecondClip: Sendable, Decodable {
    private let offset, bytes, width, height: Int
    private let numerator, denominator: Int64
    package let frames: Int64
    private let loop: Int32?
    private let sha: String

    package static func load(from folder: URL) throws -> [String: SecondClip] {
        let raw = try SafeDirectory(folder).read("scene-movies-02/clips.json", limit: 64 * 1024)
        guard raw.sha256Hex == "44259ce38d035d6ec6fa9a048f8d0d04652254493d948d2b80eef4c9305b523f" else {
            throw ResourceError.rejected("second_clip_index_identity")
        }
        var table = try JSONDecoder().decode([String: Self].self, from: raw)
        guard table.count == 38 else { throw ResourceError.rejected("second_clip_count") }
        table.removeValue(forKey: "06e44e46d8ba357eb49f61bfca45c320aa0f281f3ec3656e1717f648edc13050")
        return table
    }

    /// The media index is pinned at load time. Check the container member
    /// and its clock independently before the host opens the decoder.
    package func payload(in container: Data, source: ScriptLocation) throws -> Data {
        guard source.sourceFile.hasPrefix("data3.pack/image/"), source.sourceFile.hasSuffix(".b"),
            offset > 0, bytes > 0, offset <= container.count - bytes
        else {
            throw ResourceError.rejected("second_video_range")
        }
        let member = container.subdata(in: offset..<(offset + bytes))
        guard member.sha256Hex == sha else { throw ResourceError.rejected("second_video_identity") }
        return member
    }

    package func validate(width w: Int, height h: Int, numerator n: UInt32, denominator d: UInt32) throws {
        guard w == width, h == height, (1...1280).contains(w), (1...720).contains(h),
            n == numerator, d == denominator, n > 0, d > 0, (1...3200).contains(frames)
        else {
            throw ResourceError.rejected("second_clip_geometry")
        }
    }

    package func sample(at time: Int32) -> (cycle: Int64, index: Int64) {
        let ticks = Int64(max(0, time))
        let period = Int64(loop ?? 0)
        let relative = period > 0 ? ticks % period : ticks
        let index = min(frames - 1, (relative * numerator) / (1000 * denominator))
        return (period > 0 ? ticks / period : 0, index)
    }
}
