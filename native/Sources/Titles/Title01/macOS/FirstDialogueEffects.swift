import SwiftUI
import MangekyouCore
import CoreText

#if os(macOS)
/// The settings samples are text surfaces within their own preview frames.
/// Only these two resources use the original preview pen and line offsets.
enum FirstPreviewText {
    case opacity, font

    init?(_ layer: ScriptMachine.MessageTextLayer) {
        switch layer.backgroundResource?.sourceSHA256 {
        case ScriptMachine.firstConfigurationOpacityPreview: self = .opacity
        case ScriptMachine.firstConfigurationFontPreview: self = .font
        default: return nil
        }
    }

    func rect(_ layer: ScriptMachine.MessageTextLayer) -> CGRect {
        let x = Int(layer.x), y = Int(layer.y)
        switch self {
        case .opacity: return CGRect(x:x + 23, y:y + 7, width:178, height:24)
        case .font: return CGRect(x:x + 16, y:y - 4, width:300, height:40)
        }
    }

    // The patch uses ASCII spaces for half-cells. Their natural width on
    // macOS varies by font. Align them to the configured half-cell advance.
    func adjustSpaces(_ text: NSMutableAttributedString) {
        guard self == .font else { return }
        let source = text.string as NSString
        for index in 0..<source.length where source.character(at:index) == 32 {
            guard let font = text.attribute(.font, at:index, effectiveRange:nil) as? NSFont else { continue }
            let range = NSRange(location:index,length:1)
            let glyph = CTLineCreateWithAttributedString(text.attributedSubstring(from:range))
            let width = CTLineGetTypographicBounds(glyph,nil,nil,nil)
            text.addAttribute(.kern,value:font.pointSize / 2 - width,range:range)
        }
    }

    static func baselineOffset(_ frame: CTFrame, height: CGFloat, topRow: CGFloat? = nil) -> CGFloat {
        guard let lines = CTFrameGetLines(frame) as? [CTLine], lines.count == 1,
              let line = lines.first else { return 0 }
        let bounds = CTLineGetBoundsWithOptions(line,.useGlyphPathBounds)
        guard !bounds.isEmpty else { return 0 }
        var origin = CGPoint.zero
        CTFrameGetLineOrigins(frame,CFRange(location:0,length:1),&origin)
        // Core Text measures upward from the bottom of the text surface.
        let center = topRow.map { height - $0 / 2 } ?? height / 2
        return center - origin.y - bounds.midY
    }
}
#endif

/// The first title has separate motion assets for the dialogue toolbar
/// and the wait marker. Both continue playing during a script input wait.
enum FirstDialogueEffects {
    // Button_i.b, *OnMouse, track 1. The lower right corner stays fixed as
    // the hint grows vertically. The button and its hit key do not scale.
    static func drawTip(_ image: CGImage, in base: GraphicsContext,
                        center: CGPoint, scale: CGFloat, elapsed: TimeInterval) {
        let progress = min(1, max(0, elapsed / 0.05))
        guard progress > 0 else { return }
        let width = CGFloat(image.width) * scale
        let height = CGFloat(image.height) * scale * (1 - 0.8 * pow(1 - progress, 2.4))
        let bounds = CGRect(x: center.x + 15 * scale - width, y: center.y - 4 * scale - height,
                            width: width, height: height)
        var context = base
        context.opacity *= progress * 208 / 255
        context.draw(Image(decorative: image, scale: 1).interpolation(.low), in: bounds)
    }

    // Click.b uses slot 1 on two centered tracks. The ordinary wait grows
    // from 50% to 100% and back over two seconds. Auto keeps the full size.
    static func drawMarker(_ image: Image, in base: GraphicsContext, frame: CGRect,
                           uptime: TimeInterval, auto: Bool) {
        let time = uptime.truncatingRemainder(dividingBy: 2)
        // Click.b's parent track multiplies green by 0 → 255 → 0 at
        // 0/1000/2000 ms. The two child rotations use different easing.
        var tint = ColorMatrix()
        tint.g2 = Float(time < 1 ? time : 2 - time)
        let fraction = time < 1 ? time : time - 1
        let weight = time < 1 ? 1 - pow(1 - fraction, 1.35) : pow(fraction, 1.35)
        let phase = time < 1 ? weight : 1 - weight
        let shrink = auto ? 0 : (1 - phase) * 0.25
        let rect = frame.insetBy(dx: frame.width * shrink, dy: frame.height * shrink)
        func draw(_ angle: Double, alpha: Double) {
            var context = base
            context.blendMode = .screen
            context.addFilter(.colorMatrix(tint))
            context.opacity *= alpha
            context.translateBy(x: frame.midX, y: frame.midY)
            context.rotate(by: .degrees(angle))
            context.translateBy(x: -frame.midX, y: -frame.midY)
            context.draw(image, in: rect)
        }
        let alpha = time < 1 ? 128.0 / 255 : 1
        if auto {
            draw(720 * fraction, alpha: 128.0 / 255)
            draw(time < 1 ? 360 * weight : 360 + 1080 * weight, alpha: alpha)
        } else {
            let cycle = time < 1 ? weight : 1 + weight
            draw(360 * cycle, alpha: alpha)
            draw(180 * cycle, alpha: alpha)
        }
    }
}
