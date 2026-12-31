import Foundation
import MangekyouCore

extension ScriptImageRecipe {
    /// Sample the audited click action from its live or restored layer clocks.
    /// The action clock and layer clocks have distinct V11 rounding rules.
    package func auditedClickLayerKeys(_ container: ScriptLocation, member: Int32,
                                       times: [Int32]) -> [MotionKey]? {
        guard member == 1 else { return nil }
        ensureParsed(container: container)
        guard let layers = validTimelines[container.sourceSHA256]?[Int(member)], layers.count == 3,
              let clocks = validClockTimelines[container.sourceSHA256]?[Int(member)], clocks.count == 3,
              Self.auditedClickRotation(container: container, member: member, layerIndex: 2,
                                        keys: layers[2], clock: clocks[2]) != nil else { return nil }
        return motionKeysAtSavedLayerTimesCandidate(container, selectedMember: member, layerTimes: times)
    }

    /// The older recipe retains the clock table separately and omits the curve.
    /// These values are bound to the original click.b key bytes in R223A's
    /// rotation-source-proof.json. No other missing curve is supplied a default.
    static func auditedClickRotation(container: ScriptLocation, member: Int32, layerIndex: Int,
                                     keys: [MotionKey], clock: [ImageLayerClockKey]?) -> [UInt8]? {
        guard container.sourceSHA256 == "89f5846d3ab5b70e012456b625a27ddd9ae3146376651881b2d01082276e57e9",
              container.rangeSHA256 == container.sourceSHA256, container.byteOffset == 0,
              member == 1 || member == 2, layerIndex == 2, keys.count == 4,
              let clock, clock.count == 4,
              zip(clock, keys).allSatisfy({ $0.time == $1.time }),
              clock.map(\.time_control_inputs) == [[0, 0, 0, 0], [0, 0, 0, 0], [1, 0, 0, 0], [0, 0, 0, 0]] else { return nil }
        let offsets = member == 1 ? [5531, 5971, 6411, 6851] : [10947, 11387, 11827, 12267]
        let times: [Int32] = [0, 1000, 2000, 3000]
        let angles: [Int32] = [0, -360, -720]
        let blends: [Int32] = [0, 0, 2]
        let sampling: [UInt8] = [2, 2, 0]
        guard keys.indices.allSatisfy({ i in
            let k = keys[i]
            guard k.offset == offsets[i], k.time == times[i] else { return false }
            if i == 3 { return k.type == 0 }
            guard k.type == 4, k.texture_numbers == [1], k.blend == blends[i], k.sampling == sampling[i],
                  k.source_areas == [[0, 0, 0, 0], [0, 0, 0, 0]],
                  k.literalAnchorRatio?.x == 0.5, k.literalAnchorRatio?.y == 0.5,
                  let f = k.transform_fields else { return false }
            return ["0x84": Int32(0), "0x88": 0, "0x8c": 0, "0x90": 75, "0x94": 75,
                    "0x98": 100, "0x9c": 0, "0xa0": 0, "0xa4": angles[i], "0xa8": 0]
                .allSatisfy { f[$0.key] == $0.value }
        }) else { return nil }
        return [3, 4, 4, 0]
    }
}
