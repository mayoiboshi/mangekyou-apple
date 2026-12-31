import CoreGraphics
import Foundation
import MangekyouCore

extension ScriptImageRecipe {
    // Full-container identities with independently inspected solid-key and
    // reference-bank layouts. Geometry and blend capabilities are checked
    // separately below; an unreviewed container cannot enter by shape alone.
    private static let auditedSolidMotionContainers: Set<String> = [
        "dea47b18a5dac17a733523ca0a8c00167bf24217b168bf5330e8f11097f0d354",
        "fec9d49e9c5fe248bb6ec76d6c60b87f93c87ed70533a9c829c6e8621d811370",
        "1ac81465631f953bcd762639ea41a940a5c9ae1bc42ce438fdf776a88f4ab497",
        "7f71b227e46a73da8b74bb720dafc1875ff971eaf85e1dc10a12a5a9a51e69c1",
        "19c2c0c204442a0dc9abd2fc98741ed7a9394f6b171b6a703c5338328c569a99",
        "214a30cc24ba75c16d1e1464467c42cbf4867739a3704ad985a6e3efbfddb983",
    ]

    /// A bounded projection of literal solid keys. The caller has verified the
    /// container bytes and supplies the host state independently of the keys.
    package struct SolidMotionPlan {
        package enum Blend: String {
            case normal, additive
        }
        package struct Draw {
            package let offset: Int
            package let keyBlend: Int32
            package let hostBlend: Int32
            package let keyOpacity: UInt8
            package let opacity: UInt8
            package let white: Bool
            package let blend: Blend
            package let local: CGRect
            package let projected: CGRect
        }
        package let width: Int
        package let height: Int
        package let draws: [Draw]

        /// Pixel centers determine coverage after projection and viewport
        /// intersection. A fully clipped rectangle remains a valid draw.
        package func composite(into canvas: inout [[SIMD4<UInt8>]]) throws -> (clips: [CGRect?], changed: Int) {
            guard canvas.count == height, canvas.allSatisfy({ $0.count == width }) else {
                throw ResourceError.rejected("solid_motion_canvas_shape")
            }
            let viewport = CGRect(x: 0, y: 0, width: width, height: height)
            var clips: [CGRect?] = []
            var changed = 0
            for draw in draws {
                let clip = draw.projected.intersection(viewport)
                guard !clip.isNull, !clip.isEmpty else { clips.append(nil); continue }
                clips.append(clip)
                let left = max(0, Int(ceil(clip.minX - 0.5)))
                let right = min(width, Int(ceil(clip.maxX - 0.5)))
                let top = max(0, Int(ceil(clip.minY - 0.5)))
                let bottom = min(height, Int(ceil(clip.maxY - 0.5)))
                guard left < right, top < bottom, draw.opacity != 0 else { continue }
                let alpha = Int(draw.opacity)
                let source = draw.white ? 255 : 0
                let contribution = (source * (alpha + (alpha >> 7))) >> 8
                func channel(_ value: UInt8) -> UInt8 {
                    switch draw.blend {
                    case .normal:
                        return UInt8((Int(value) * (255 - alpha) + source * alpha + 127) / 255)
                    case .additive:
                        return UInt8(clamping: Int(value) + contribution)
                    }
                }
                for y in top..<bottom {
                    for x in left..<right {
                        let old = canvas[y][x]
                        let next = SIMD4(channel(old.x), channel(old.y), channel(old.z), 255)
                        if next != old { changed += 1 }
                        canvas[y][x] = next
                    }
                }
            }
            return (clips, changed)
        }
    }

    /// Native 0x5a7fc4 replaces the key's blend when the host blend is
    /// nonzero. Native 0x5a7fa4 multiplies the accumulated key opacity by
    /// host opacity with integer division. Only the observed normal and
    /// additive solid operations are admitted here.
    package func solidMotionPlan(_ keys: [MotionKey], container: ScriptLocation, member: Int32,
                                 target: CGSize, origin: CGPoint, alignment: SIMD2<Int32>,
                                 hostOpacity: UInt8, hostBlend: Int32?,
                                 camera: CGAffineTransform, sampling: UInt8?) -> SolidMotionPlan? {
        let host = hostBlend ?? 0
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256,
              member == 0, Self.auditedSolidMotionContainers.contains(container.sourceSHA256) else { return nil }
        ensureParsed(container: container)
        guard validTimelines[container.sourceSHA256]?[Int(member)] != nil,
              extendedValues(container)?.isEmpty == true,
              let authored = motionCanvasInputs(container),
              (1...8192).contains(authored.width), (1...8192).contains(authored.height),
              let width = Int(exactly: target.width), let height = Int(exactly: target.height),
              (1...8192).contains(width), (1...8192).contains(height),
              [origin.x, origin.y, camera.a, camera.b, camera.c, camera.d, camera.tx, camera.ty].allSatisfy(\.isFinite),
              abs(origin.x) <= 32768, abs(origin.y) <= 32768,
              camera.b == 0, camera.c == 0, camera.a > 0, camera.d > 0,
              camera.a <= 16, camera.d <= 16, abs(camera.tx) <= 32768, abs(camera.ty) <= 32768,
              sampling == nil || sampling == 2,
              [0, 50, 100].contains(alignment.x), [0, 50, 100].contains(alignment.y),
              (1...64).contains(keys.count),
              [0, 1, 7].contains(host) else { return nil }

        func dimension(_ value: Int32?) -> CGFloat? {
            guard let value else { return nil }
            if (1...32767).contains(value) { return CGFloat(value) }
            let base: Int
            switch value {
            case 0x10000107: base = Int(authored.width)
            case 0x10000108: base = Int(authored.height)
            case 0x10000109: base = width
            case 0x1000010a: base = height
            default: return nil
            }
            // The native reference bank defaults to multiplier 1 and addend 1.
            return CGFloat(Float(base) + 1)
        }
        let parent = CGPoint(x: origin.x - CGFloat(authored.width) * CGFloat(alignment.x) / 100,
                             y: origin.y - CGFloat(authored.height) * CGFloat(alignment.y) / 100)
        var draws: [SolidMotionPlan.Draw] = []
        for key in keys {
            guard key.type == 1, let blend = key.blend, [0, 1, 7].contains(blend), key.sampling == 0,
                  key.position_mode_input == 0, key.opacity_mode_input == 0 || key.opacity_mode_input == 1,
                  let alpha = key.sampledOpacity, let colors = key.type1_color_inputs,
                  colors.count == 2, colors[0] == colors[1], colors[0] == 0 || colors[0] == 0xffffff,
                  key.source_areas == [[0, 0, 0, 0], [0, 0, 0, 0]],
                  !key.translationUnsupported, !key.rotationUnsupported,
                  key.sampledTranslation == nil || (key.sampledTranslation?.x == 0 && key.sampledTranslation?.y == 0),
                  key.sampledRotationZ == nil || key.sampledRotationZ == 0,
                  let anchor = key.literalAnchorRatio, [0.0, 0.5, 1.0].contains(anchor.x),
                  [0.0, 0.5, 1.0].contains(anchor.y),
                  let f = key.transform_fields, f["0x84"] == 0, f["0x88"] == 0, f["0x8c"] == 0,
                  f["0x98"] == 100, f["0x9c"] == 0, f["0xa0"] == 0, f["0xa4"] == 0, f["0xa8"] == 0,
                  let w = dimension(f["0x90"]), let h = dimension(f["0x94"]),
                  w <= 32768, h <= 32768 else { return nil }
            let local = CGRect(x: parent.x + CGFloat(anchor.x) * (CGFloat(authored.width) - w),
                               y: parent.y + CGFloat(anchor.y) * (CGFloat(authored.height) - h),
                               width: w, height: h)
            let projected = local.applying(camera)
            guard [projected.minX, projected.minY, projected.width, projected.height].allSatisfy(\.isFinite) else {
                return nil
            }
            let effectiveBlend = host == 0 ? blend : host
            let opacity = UInt8(Int(alpha) * Int(hostOpacity) / 255)
            draws.append(.init(offset: key.offset, keyBlend: blend, hostBlend: host, keyOpacity: alpha,
                               opacity: opacity, white: colors[0] == 0xffffff,
                               blend: effectiveBlend == 7 ? .additive : .normal,
                               local: local, projected: projected))
        }
        return .init(width: width, height: height, draws: draws)
    }
}
