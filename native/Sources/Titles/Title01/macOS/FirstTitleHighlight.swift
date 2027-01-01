import SwiftUI

/// Presentation of the first title's *OnMouse and *OnClick members. The
/// script can stay at its input wait while the selected label is animated.
struct FirstTitleHighlight {
    private var entered: TimeInterval = 0
    private var click: (id: UInt64, time: TimeInterval)?
    private(set) var leaving: UInt64?
    private(set) var transition: TimeInterval?

    mutating func enter(at time: TimeInterval, from previous: UInt64? = nil) {
        entered = time
        leaving = previous
        transition = time
    }

    mutating func settle() {
        leaving = nil
        transition = nil
    }
    mutating func select(_ id: UInt64, at time: TimeInterval) { click = (id, time) }
    func elapsed(at time: TimeInterval) -> TimeInterval { max(0, time - entered) }

    // Both gold layers have separate intensity variation. Sample the observed
    // cadence on the display clock, not on pointer events or script ticks.
    private static let noise: [SIMD2<Double>] = (0..<256).map { _ in
        SIMD2(.random(in: 0...1), .random(in: 0...1))
    }

    struct Sample {
        let base, glow: Double
        let echoOpacity, echoScale: Double
        let bandOpacity, bandHeight: Double
    }

    func sample(id: UInt64, hovered: Bool, at time: TimeInterval, held: Bool = false) -> Sample? {
        let age = elapsed(at: time)
        let sinceClick = click.flatMap { $0.id == id ? time - $0.time : nil }
        let clicked = sinceClick.map { (0..<0.15).contains($0) } ?? false
        let pressed = held || clicked
        guard hovered || pressed else { return nil }
        let flicker = Self.noise[Int(age * 24) % Self.noise.count]
        let depth = pressed ? 60.0 : 50.0
        let echo = hovered && !pressed ? max(0, 1 - age / 0.5) : 0
        let band = clicked ? 1 - (sinceClick ?? 0) / 0.15 : 0
        return Sample(
            base: (255 - flicker.x * depth) / 255,
            glow: ((pressed ? 191 : 63) - flicker.y * depth) / 255,
            echoOpacity: echo * 127 / 255, echoScale: 1 + 0.2 * (1 - pow(echo, 2.4)),
            bandOpacity: band * 191 / 255, bandHeight: 40 - 30 * band)
    }
}

extension FirstTitleHighlight.Sample {
    func draw(in baseContext: GraphicsContext, image: Image, resting: CGImage,
              frame: CGRect, canvas: CGRect, scale: CGFloat) {
        var context = baseContext
        context.blendMode = .plusLighter
        if echoOpacity > 0 {
            context.opacity = baseContext.opacity * echoOpacity
            let wide = frame.insetBy(dx: frame.width * (1 - echoScale) / 2, dy: 0)
            context.draw(Image(decorative: resting, scale: 1).interpolation(.low), in: wide)
        }
        context.opacity = baseContext.opacity * base
        context.draw(image, in: frame)
        context.opacity = baseContext.opacity * glow
        context.draw(image, in: frame)
        if bandOpacity > 0 {
            let height = bandHeight * scale
            let band = CGRect(x: canvas.minX, y: frame.midY - height / 2,
                              width: canvas.width, height: height)
            context.opacity = baseContext.opacity * bandOpacity
            context.fill(Path(band), with: .color(Color(red: 1, green: 127.0 / 255, blue: 0)))
        }
    }
}
