import Foundation
import MangekyouCore

extension ScriptImageRecipe {
    package static let fifthFontPreview = "bb2f0e86b62c7477f222aa6497026d42e18524f4eefdbaecc423063e9b6889b0"
    package static let fifthOpacityPreview = "218cc14aa407a8618b2d9af569de97ea238840ef83114a0ad064a43cec8699e7"

    /// The V11 profile stores these ABMP clocks separately from the draw
    /// keys. Apply a literal backward jump on each track, preserving elapsed
    /// time beyond the jump. The first unconditional jump makes any later
    /// jumps on that track unreachable.
    package func fifthMotionKeys(_ container: ScriptLocation, member: Int32, ticks: Int32) -> [MotionKey]? {
        let hash = container.sourceSHA256
        let portrait = hash == "52d65f9113d5c32e62800398ffcda3a3046a248e9c6098fa5cb583dfc86fdc11"
        let preview = hash == Self.fifthFontPreview || hash == Self.fifthOpacityPreview
        guard preview || portrait || hash == "a8f03fddcebe325fa03389283aea608c17736f71786671c20476dd43bec9fe9d" ||
                hash == "88e81e47401c1c4ad6affa5e3b2cb43eb4166c6392a0b5b72f057938296022d0" else {
            return motionKeys(container,selectedMember:member,time:ticks)
        }
        guard ticks >= 0, container.rangeSHA256 == hash, container.byteOffset == 0,
              let layers = validTimelines[hash]?[Int(member)],
              let clocks = validClockTimelines[hash]?[Int(member)], layers.count == clocks.count else { return nil }
        // Both *Enable previews jump back to key zero on all four tracks.
        // The later blank keys must never replace the live frame or alpha.
        if preview {
            guard member == 0, clocks.count == 4, clocks.allSatisfy({
                $0.count >= 2 && $0[0].time == 0 && $0[0].time_control_inputs == [0,0,0,0] &&
                $0[1].time == 1000 && $0[1].time_control_inputs == [1,0,0,0]
            }) else { return nil }
        }
        var times: [Double] = []
        for (layer,clock) in zip(layers,clocks) {
            guard layer.count == clock.count, zip(layer,clock).allSatisfy({ $0.time == $1.time }) else { return nil }
            var sample = ticks
            if let jump = clock.first(where: { ($0.time_control_inputs?.first ?? 0) != 0 }), sample >= jump.time {
                guard let control = jump.time_control_inputs, control.count == 4,
                      control[0] == 1, control[2] == 0, control[3] == 0,
                      clock.indices.contains(Int(control[1])) else { return nil }
                let start = clock[Int(control[1])].time
                guard start >= 0, start < jump.time else { return nil }
                sample = start + (sample - jump.time) % (jump.time - start)
            }
            times.append(Double(sample))
        }
        guard var keys = sampleMotion(layers, container:container, selectedMember:member, time:Double(ticks),
                                      savedLayerTimes:times) else { return nil }
        guard portrait else { return keys }
        for i in keys.indices where keys[i].type == 4 {
            guard let layerIndex = layers.firstIndex(where:{ line in line.contains { $0.offset == keys[i].offset } }),
                  let index = layers[layerIndex].firstIndex(where:{ $0.offset == keys[i].offset }),
                  index + 1 < layers[layerIndex].count else { continue }
            let a = keys[i], b = layers[layerIndex][index+1]
            let elapsed = times[layerIndex] - Double(a.time)
            guard elapsed > 0, b.type == 4, let f = a.transform_fields, let g = b.transform_fields,
                  let fraction = Self.fifthPositionProgress(a.offset,elapsed / Double(b.time-a.time)) else { continue }
            func sample(_ field: String) -> Double? {
                guard let low = f[field], let high = g[field] else { return nil }
                return Double(low) * (1 - fraction) + Double(high) * fraction
            }
            guard let x = sample("0x84"), let y = sample("0x88"),
                  let sx = sample("0x90"), let sy = sample("0x94") else { return nil }
            keys[i].sampledTranslation = (x,y)
            keys[i].sampledMaskScale = SIMD2(sx,sy)
        }
        return keys
    }

    /// Audited type-4 key offsets for this one motion container. The profile
    /// omits the position mode but retains the exact key offsets. These keys
    /// all carry strength 100. Other modes retain their discrete samples.
    private static func fifthPositionProgress(_ offset: Int, _ f: Double) -> Double? {
        guard (0...1).contains(f) else { return nil }
        switch offset {
        case 45943, 65367, 65827, 69174, 69634, 70554, 71014, 74361, 74821, 75741, 76201,
             77121, 77581, 80930, 81390:
            return f
        case 6295, 11020, 12400, 17125, 18505, 19885, 24612, 33598, 127020, 131293,
             142665, 144545, 158721, 176759:
            return 1 - pow(1 - f, 2.4)
        case 6755, 11480, 12860, 17585, 18965, 20345, 25072, 34058, 127480, 131753,
             150230, 152570, 165332, 177219:
            return pow(f, 2.4)
        default: return nil
        }
    }
}
