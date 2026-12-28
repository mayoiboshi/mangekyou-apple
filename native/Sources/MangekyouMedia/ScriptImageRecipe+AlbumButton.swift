import Foundation
import MangekyouCore

extension ScriptImageRecipe {
    /// Bounded pointer region for the fifth-title album viewer's pinned button.
    /// All five motion members must agree on the literal type-6 rectangle.
    public func albumViewerButtonRegionCandidate(_ container: ScriptLocation, origin: SIMD2<Int32>,
                                                  scale: SIMD2<Int32>) -> (x: [Float], y: [Float])? {
        guard container.sourceSHA256 == "c2aefb35556c243767e41d161ae1e610bcef639d0b1f15f5d343e08029fbd61e",
              container.byteOffset == 0, container.rangeSHA256 == container.sourceSHA256,
              scale == SIMD2(100, 100), (-32768...32767).contains(origin.x),
              (-32768...32767).contains(origin.y) else { return nil }
        var geometry: [Int32]?
        for member: Int32 in 0..<5 {
            guard let keys = motionKeys(container, selectedMember: member, time: 0) else { return nil }
            let regions = keys.filter { $0.type == 6 }
            guard regions.count == 1, let key = regions.first, key.time == 0,
                  !key.translationUnsupported, key.position_mode_input == 0,
                  key.time_control_inputs == [0, 0, 0, 0],
                  key.dual_texture_raw_inputs?.output_b2 == 0,
                  let anchor = key.literalAnchorRatio, anchor.x == 0.5, anchor.y == 0.5,
                  let f = key.transform_fields, f["0x8c"] == 0, f["0x98"] == 100,
                  ["0x9c", "0xa0", "0xa4", "0xa8"].allSatisfy({ f[$0] == 0 }),
                  let dx = f["0x84"], let dy = f["0x88"], let w = f["0x90"], let h = f["0x94"],
                  (-8192...8192).contains(dx), (-8192...8192).contains(dy),
                  (1...8192).contains(w), (1...8192).contains(h) else { return nil }
            let current = [dx, dy, w, h]
            if let geometry, geometry != current { return nil }
            geometry = current
        }
        guard let geometry else { return nil }
        let w = Float(geometry[2]), h = Float(geometry[3])
        // Match the literal centered texture transform used by the renderer.
        let x = Float(origin.x) + Float(geometry[0]) - w * 0.5
        let y = Float(origin.y) + Float(geometry[1]) - h * 0.5
        return ([x, x+w, x+w, x], [y, y, y+h, y+h])
    }
}
