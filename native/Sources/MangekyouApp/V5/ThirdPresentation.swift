import Foundation
import CoreGraphics
import MangekyouCore
import MangekyouMedia

extension ScriptMachine.StaticImageLayer {
    /// The V5 sampler includes the nearest integral camera translation in
    /// (x,y). The game canvas is pixel-aligned. Never consume unknown 3D
    /// transforms, rotation or scale as a translation.
    var playerNeedsTransform: Bool {
        unappliedTransform && !(ThirdDesktop.bundled &&
            unappliedTransformReasons == ["camera_unresolved:fractional_camera_translation"])
    }
}

extension ThirdDesktop {
    static let introMovie = "e52769880624a89f3c1bef1e16f8d1a73b7b9841eca3cbae706eb38fbb7c0cff"
    static let mainTitle = "7156cb718e6377d36dcab1f6d60917c6f55863496d529a23b88af516faaa3631"
    static let caution = "b214644ca77b96630888fe89b3cdbd1d13ae0d7b8ae11dcac6ab7fc7384a0d8d"
    static let cover = "674a784f25fbc9a302d04a99aa4c39f9590ce80c0f38f3d72edd36613592d3e6"
    static let maker = "a41ba7dc86dfbefbbe0d34e1e175cf75876ff07580d5069dfbadb9a3482bd7a3"

    // These presentation curves follow the V5 title track's key times.
    // The desktop host uses alpha ramps for the original two-texture wipes.
    static func ramp(_ t: Int32, _ start: Int32, _ span: Int32) -> CGFloat {
        min(1, max(0, CGFloat(t - start) / CGFloat(span)))
    }

    static func introFrame(_ t: Int32, underlying: CGImage?,
                           raster: (String) throws -> CGImage) throws -> CGImage {
        guard let ctx = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8,
            bytesPerRow: 1280 * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        else { throw ResourceError.rejected("third_title_canvas") }
        let rect = CGRect(x: 0, y: 0, width: 1280, height: 720)
        func draw(_ name: String, center: CGPoint, alpha: CGFloat) throws {
            guard alpha > 0 else { return }
            let image = try raster(name)
            let w = CGFloat(image.width), h = CGFloat(image.height)
            ctx.setAlpha(alpha)
            ctx.draw(image,in: CGRect(x: center.x - w/2, y: 720 - center.y - h/2, width: w, height: h))
        }
        if t < 14_500 {
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fill(rect)
            let tower = try raster("塔外観タイトル前.png")
            let progress = ramp(t, 7_000, 6_000)
            let offset = 360 * pow(1 - progress, 2.4)
            ctx.setAlpha(ramp(t, 7_000, 1_000))
            ctx.draw(tower, in: CGRect(x: 0, y: 720 - CGFloat(tower.height) + offset,
                                       width: CGFloat(tower.width), height: CGFloat(tower.height)))
            try draw("クレジット.png", center: CGPoint(x: 634,y: 222), alpha: ramp(t, 9_500, 1_000))
        } else if let underlying {
            ctx.draw(underlying, in: rect)
            // Type 10 pairs transition masks with the same label textures
            // used by the settled type 4 keys. Only fill unresolved masks.
            if t >= 16_500 && t < 18_500 {
                try draw("ロゴ_0000s_0002_タイトル蝶.png", center: CGPoint(x: 324,y: 154), alpha: ramp(t,16_500,2_000))
            }
            if t >= 18_000 && t < 19_000 {
                try draw("ロゴ_0000s_0001_タイトル文字.png", center: CGPoint(x: 324,y: 145), alpha: ramp(t,18_000,1_000))
            }
            if t >= 19_000 && t < 20_000 {
                try draw("ロゴ_0000s_0000_サブタイぼかし.png", center: CGPoint(x: 317,y: 213), alpha: ramp(t,19_000,1_000))
            }
        } else { throw ResourceError.rejected("third_title_missing_composition") }
        let fade = ramp(t, 13_000, 1_000) * (1 - ramp(t, 14_500, 2_500))
        ctx.setAlpha(fade)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(rect)
        guard let output = ctx.makeImage() else { throw ResourceError.rejected("third_title_image") }
        return output
    }
}
