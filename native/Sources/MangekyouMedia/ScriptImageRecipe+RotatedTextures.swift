import CoreGraphics
import Foundation
import MangekyouCore

extension ScriptImageRecipe {
    /// Full type-4 texture, with a Z rotation about its authored anchor.
    /// Projection, nested transforms, perspective and cropped sources need their
    /// own evidence and remain outside this path.
    func rotatedTextureVertices(_ key: MotionKey, size: CGSize, host: CGAffineTransform) -> [SIMD2<Float>]? {
        guard key.type == 4, !key.rotationUnsupported, let angle = key.sampledRotationZ,
              angle.isFinite, abs(angle) <= 32768, let f = key.transform_fields,
              f["0x8c"] == 0, f["0x98"] == 100, f["0x9c"] == 0, f["0xa0"] == 0, f["0xa8"] == 0,
              let x = f["0x84"], let y = f["0x88"], let sx = f["0x90"], let sy = f["0x94"],
              (-32768...32767).contains(x), (-32768...32767).contains(y),
              (1...800).contains(sx), (1...800).contains(sy), key.sampledMaskScale == nil,
              let anchor = key.literalAnchorRatio, anchor.x == 0.5, anchor.y == 0.5,
              size.width > 0, size.height > 0, size.width <= 8192, size.height <= 8192 else { return nil }
        let position = key.sampledTranslation ?? (Double(x), Double(y))
        guard position.0.isFinite, position.1.isFinite,
              abs(position.0) <= 32768, abs(position.1) <= 32768 else { return nil }
        // The native pose composes the negated authored Z turn (5a448e–5a44c6)
        // before applying the row-vector matrix (4fc638, 4fc828).
        let turns = Float(-angle / 360)
        let radians = Double(turns) * 2 * 3.14159265
        let c = Double(Float(cos(radians))), s = Double(Float(sin(radians)))
        let width = Double(size.width) * Double(sx) / 100
        let height = Double(size.height) * Double(sy) / 100
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0),
                       CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)].map { p -> CGPoint in
            let dx = (Double(p.x) - anchor.x) * width
            let dy = (Double(p.y) - anchor.y) * height
            return CGPoint(x: position.0 + dx * c - dy * s,
                           y: position.1 + dx * s + dy * c).applying(host)
        }
        guard corners.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) <= 32768 && abs($0.y) <= 32768 }) else {
            return nil
        }
        return corners.map { SIMD2(Float($0.x), Float($0.y)) }
    }
}
