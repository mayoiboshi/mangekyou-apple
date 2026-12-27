import Foundation
import MangekyouCore

extension ScriptImageRecipe {
    /// The pinned default action has three literal tracks. Compare the
    /// current sample with its phase and two loop boundaries. The caller
    /// separately checks binding, visibility and projection.
    package func hasLiteralUnboundTextLoop(_ container: ScriptLocation, time: Int32) -> Bool {
        guard time >= 0 else { return false }
        let phase = time % 1000
        let digest = "cd20f60e0984abd828a5f8c8567335a385339372dd99c2731def35ac4b4e972b"
        guard container.sourceSHA256 == digest, container.rangeSHA256 == digest,
              container.byteOffset == 0, container.byteLength == 42028,
              let layers = validTimelines[digest]?[0], layers.count == 3,
              zip(layers, [(Int32(16), 521), (4, 1034), (17, 1707)]).allSatisfy({ layer, expected in
                  guard layer.count >= 2, layer[0].time == 0, layer[0].type == expected.0,
                        layer[0].offset == expected.1, layer[1].time == 1000, layer[1].type == 0,
                        layer[1].time_control_inputs == [1, 0, 0, 0],
                        layer[0].position_mode_input == 0, layer[0].opacity_mode_input == 0,
                        layer[0].source_area_mode_input == 0 else { return false }
                  return layer.dropFirst(2).allSatisfy { $0.time_control_inputs == [0, 0, 0, 0] }
              }),
              let current = motionKeys(container, selectedMember: 0, time: time),
              let first = motionKeys(container, selectedMember: 0, time: phase),
              let second = motionKeys(container, selectedMember: 0, time: phase + 1000),
              let third = motionKeys(container, selectedMember: 0, time: phase + 2000),
              current.count == 3, first.count == 3, second.count == 3, third.count == 3 else { return false }
        func sameSample(_ a: MotionKey, _ b: MotionKey) -> Bool {
            a.type == b.type && a.offset == b.offset && a.time == b.time &&
                a.texture_numbers == b.texture_numbers && a.transform_fields == b.transform_fields &&
                a.source_areas == b.source_areas && a.sampledOpacity == b.sampledOpacity &&
                a.sampledRotationZ == b.sampledRotationZ && a.sampledFirstSourceArea == b.sampledFirstSourceArea
        }
        return zip(current, first).allSatisfy(sameSample) &&
            zip(first, second).allSatisfy(sameSample) && zip(first, third).allSatisfy(sameSample)
    }
}
