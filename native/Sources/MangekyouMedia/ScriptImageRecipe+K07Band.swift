import CoreGraphics
import Foundation
import MangekyouCore

extension ScriptImageRecipe {
    package struct K07BandGeometry {
        package let targetWidth: Int
        package let targetHeight: Int
        package let authoredWidth: Int32
        package let authoredHeight: Int32
        package let evaluatedWidth: Int
        package let local: [CGRect]
        package let projected: [CGRect]
    }

    /// The native second reference bank starts at 0x10000100. Its slots 7/8
    /// describe the authored canvas and 9/10 the current render target.
    /// Only the two observed, unmodified solid keys are admitted here.
    package func k07BandGeometry(_ keys: [MotionKey], container: ScriptLocation, member: Int32,
                                 target: CGSize, origin: CGPoint, alignment: SIMD2<Int32>,
                                 camera: CGAffineTransform, sampling: UInt8?) -> K07BandGeometry? {
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256,
              container.sourceSHA256 == "214a30cc24ba75c16d1e1464467c42cbf4867739a3704ad985a6e3efbfddb983",
              member == 0, extendedValues(container)?.isEmpty == true,
              let authored = motionCanvasInputs(container), authored.width > 0, authored.height > 0,
              target.width.isFinite, target.height.isFinite, target.width > 0, target.height > 0,
              target.width <= 8192, target.height <= 8192,
              origin.x.isFinite, origin.y.isFinite, (0...100).contains(alignment.x), (0...100).contains(alignment.y),
              camera.isIdentity, sampling == 2,
              keys.map(\.type) == [1, 0, 1], keys.map(\.offset) == [87, 1410, 2085] else { return nil }
        func resolve(_ value: Int32) -> CGFloat? {
            if (-32768...32767).contains(value) { return CGFloat(value) }
            let base: CGFloat
            switch value {
            case 0x10000107: base = CGFloat(authored.width)
            case 0x10000108: base = CGFloat(authored.height)
            case 0x10000109: base = target.width
            case 0x1000010a: base = target.height
            default: return nil
            }
            // 0x59ddbc initializes both the multiplier and additive bank to
            // 1.0. The pinned container has no *const/*scale overrides.
            let evaluated = Float(base) * 1 + 1
            guard evaluated.isFinite, abs(evaluated) < 16_777_215 else { return nil }
            return CGFloat(evaluated.rounded(.toNearestOrAwayFromZero))
        }
        let parent = CGPoint(x: origin.x - CGFloat(authored.width) * CGFloat(alignment.x) / 100,
                             y: origin.y - CGFloat(authored.height) * CGFloat(alignment.y) / 100)
        var local: [CGRect] = [], projected: [CGRect] = []
        for (key, anchorY) in [(keys[0], Int32(0)), (keys[2], Int32(100))] {
            guard key.blend == 0, key.sampling == 0, key.type1_color_inputs == [0, 0],
                  key.literalOpacityInputIsOpaqueBand, key.position_mode_input == 0,
                  let anchor = key.literalAnchorRatio, anchor.x == 0, anchor.y == Double(anchorY) / 100,
                  let f = key.transform_fields, f["0x84"] == 0, f["0x88"] == 0, f["0x8c"] == 0,
                  f["0x90"] == 0x10000109, f["0x94"] == 85, f["0x98"] == 100,
                  f["0x9c"] == 0, f["0xa0"] == 0, f["0xa4"] == 0, f["0xa8"] == 0,
                  let width = resolve(f["0x90"]!), let height = resolve(f["0x94"]!),
                  width > 0, height > 0 else { return nil }
            // The key anchor selects the corresponding point on the authored
            // canvas and on the rectangle. Translation is in canvas units.
            let rect = CGRect(x: parent.x + CGFloat(anchor.x) * (CGFloat(authored.width) - width),
                              y: parent.y + CGFloat(anchor.y) * (CGFloat(authored.height) - height),
                              width: width, height: height)
            let mapped = rect.applying(camera)
            guard [mapped.minX, mapped.minY, mapped.width, mapped.height].allSatisfy(\.isFinite) else { return nil }
            local.append(rect); projected.append(mapped)
        }
        guard let width = Int(exactly: target.width), let height = Int(exactly: target.height),
              let resolved = resolve(0x10000109), let evaluated = Int(exactly: resolved) else { return nil }
        return K07BandGeometry(targetWidth: width, targetHeight: height, authoredWidth: authored.width,
                               authoredHeight: authored.height, evaluatedWidth: evaluated,
                               local: local, projected: projected)
    }
}

private extension ScriptImageRecipe.MotionKey {
    var literalOpacityInputIsOpaqueBand: Bool {
        literal_opacity_input == 255 && opacity_mode_input == 0 && sampledOpacity == 255
    }
}
