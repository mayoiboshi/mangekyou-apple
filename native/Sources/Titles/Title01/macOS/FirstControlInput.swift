import SwiftUI
import MangekyouCore
import MangekyouMedia

extension PlayerLayer {
    /// Parts of a single bar share one pointer target and presentation clock.
    var firstControlID: UInt64 {
        if let firstSlider { return firstSlider.handle }
        if id == Self.logScrollbarThumbID && firstControlArt != nil { return Self.logScrollbarTrackID }
        return id
    }

    mutating func setFirstHit(_ size: CGSize?, offset: CGPoint? = nil) {
        guard let size else { return }
        let dx = offset?.x ?? -(size.width * CGFloat(alignmentXPercent) / 100)
        let dy = offset?.y ?? -(size.height * CGFloat(alignmentYPercent) / 100)
        firstLocalHit = CGRect(x:dx, y:dy, width:size.width, height:size.height)
    }
}

/// New.b has a centered texture and a single red pulse in the last
/// second of the loop. Use the presentation clock at script input waits.
struct FirstSavePulse: Sendable {
    let started = ProcessInfo.processInfo.systemUptime
    let start, duration: TimeInterval
    let red: Float

    init(_ motion: FirstLegacyMotion) throws {
        guard motion.version == 15, let layer = motion.members.first?.layers.first,
              layer.enabled, layer.keys.count == 4, layer.keys[0].time == 0,
              layer.keys.prefix(3).allSatisfy({ $0.type == 4 && $0.slot == 0 }),
              layer.keys[2].clock == 1, layer.keys[2].target == 0,
              layer.keys[2].add == 0 else { throw ResourceError.rejected("first_slot_badge") }
        start = Double(layer.keys[1].time)/1000
        duration = Double(layer.keys[2].time)/1000
        red = Float((layer.keys[1].add >> 16) & 255)/255
    }

    func tint(at elapsed: TimeInterval) -> Float {
        let time = max(0,elapsed).truncatingRemainder(dividingBy:duration)
        return time < start ? 0 : red * Float((duration - time) / (duration - start))
    }
}

/// Placement is the top-left of the type-6 rail. Settings move a knob
/// inside the rail. Music controls use its full width for the fill.
struct FirstSlider: Sendable, Equatable {
    let handle: UInt64
    let track: CGRect
    let maximum: Int32
    let value: Int32
    let locked: Bool
    let hasKnob: Bool

    init(_ bar: ScriptMachine.SoundmodeBarControl, hit: CGSize) throws {
        guard bar.maximum > 0, (0...bar.maximum).contains(bar.value) else {
            throw ResourceError.rejected("first_bar_range")
        }
        hasKnob = bar.knob != nil
        if hasKnob {
            guard bar.maximum == 20,
                  (bar.trackSize.x == 480 && hit == CGSize(width:465, height:12)) ||
                  (bar.trackSize.x == 256 && hit == CGSize(width:245, height:13)) else {
                throw ResourceError.rejected("first_config_bar_region")
            }
        } else {
            guard bar.progress != nil,
                  let size = FirstTitleProfile.musicRailSize(callback:bar.callbackName,
                      digest:bar.track.sourceSHA256,bitmap:bar.trackSize),
                  hit == CGSize(width:Int(size.x),height:Int(size.y))
            else { throw ResourceError.rejected("first_music_bar_region") }
        }
        handle = bar.handle
        maximum = bar.maximum
        value = bar.value
        locked = bar.locked
        track = CGRect(origin:CGPoint(x:Int(bar.origin.x), y:Int(bar.origin.y)), size:hit)
    }

    func thumb(at value: Int32) -> CGRect {
        guard hasKnob else { return .zero }
        let x = (CGFloat(value) * (track.width - 32) / CGFloat(maximum)).rounded()
        // Scroll_Button.b's visible track is shifted one pixel down.
        return CGRect(x:track.minX + x, y:track.midY.rounded() - 16 + 1, width:32, height:32)
    }

    func value(at x: CGFloat) -> Int32? {
        guard x.isFinite, !locked,
              let geometry = BarPointerGeometry(knobLength:hasKnob ? 32 : 0,trackLength:Int32(track.width),maximum:maximum)
        else { return nil }
        let local = min(track.width, max(0,x - track.minX))
        return geometry.value(pointer:Int32(local.rounded()),origin:0,rounding:.nearestEven)
    }

    func fillWidth(_ pixels: Int, preview: Int32?) -> CGFloat {
        (CGFloat(pixels) * CGFloat(preview ?? value) / CGFloat(maximum)).rounded(.toNearestOrEven)
    }

    func continuesDrag(from start: Self) -> Bool {
        // While playing, the script refreshes the seek value on its own clock.
        if hasKnob { return self == start }
        return !start.hasKnob && !locked && handle == start.handle && track == start.track &&
            maximum == start.maximum
    }
}

/// Button events continue to SwiftUI, which owns activation. A slider captures
/// the drag until release. Intermediate values affect the local preview only.
struct FirstControlInput: Equatable {
    enum Event { case down, dragged, up, cancel }
    enum Result: Equatable {
        case pass, consumed, commit(UInt64,Int32)
    }
    private struct Drag: Equatable {
        let slider: FirstSlider
        let grabOffset: CGFloat
        var value: Int32
    }
    private var drag: Drag?
    private(set) var pressed: UInt64?
    private(set) var inside = false
    var capturedSlider: UInt64? { drag?.slider.handle }

    func preview(for id: UInt64) -> Int32? {
        guard let drag, id == drag.slider.handle else { return nil }
        return drag.value
    }

    func isPressed(_ id: UInt64) -> Bool { id == pressed && inside }

    mutating func change(_ event: Event, at point: CGPoint, target: UInt64?,
                         slider: FirstSlider?) -> Result {
        if event == .cancel || !point.x.isFinite || !point.y.isFinite {
            let taken = drag != nil
            self = Self()
            return taken ? .consumed : .pass
        }
        if event == .down {
            self = Self()
            pressed = target
            inside = target != nil
            guard let slider, target == slider.handle, !slider.locked else { return .pass }
            let thumb = slider.thumb(at:slider.value)
            let grab = thumb.contains(point)
            guard grab || slider.track.contains(point) else { self = Self(); return .pass }
            let offset = grab ? point.x - thumb.midX : 0
            drag = Drag(slider:slider, grabOffset:offset, value:slider.value)
        }
        if var current = drag {
            guard let bar = slider, bar.continuesDrag(from:current.slider) else {
                self = Self()
                return .consumed
            }
            current.value = bar.value(at:point.x - current.grabOffset) ?? current.value
            if event != .up { drag = current; return .consumed }
            self = Self()
            guard current.value != bar.value else { return .consumed }
            return .commit(bar.handle,current.value)
        }
        if let pressed {
            inside = target == pressed
            if event == .up {
                self.pressed = nil
                inside = false
            }
        }
        return .pass
    }
}

/// The same artwork may be used for two states but with different color keys.
struct FirstControlArt: Sendable {
    let motion: FirstButtonMotion
    let pressedImage: CGImage
    var locked = false
    var fades = false

    // Button_Data.b's *OnLock key uses add 0x1f0000 and multiply
    // 0x5f6060. It affects the frame only, never the labels or thumbnail.
    static func shadeEmptySlot(_ context: inout GraphicsContext) {
        var matrix = ColorMatrix()
        matrix.r1 = 95.0 / 255
        matrix.g2 = 96.0 / 255
        matrix.b3 = 96.0 / 255
        matrix.r4 = 31.0 / 255
        context.addFilter(.colorMatrix(matrix))
    }

    func apply(to context: inout GraphicsContext, hovered: Bool, held: Bool, leaving: Bool,
               elapsed: TimeInterval) {
        guard hovered || held || leaving || locked || fades else { return }
        let active = held ? motion.down : (hovered ? motion.hover : motion.idle)
        let paint = locked ? (motion.locked ?? motion.idle) : active
        let time = hovered || held || leaving ? elapsed : .infinity
        if fades { context.opacity *= paint.opacity(at:time) }
        let tint = paint.additive(at:time)
        guard tint != .zero || locked else { return }
        var matrix = ColorMatrix()
        if locked {
            matrix.r1 = Float((paint.multiplier >> 16) & 255) / 255
            matrix.g2 = Float((paint.multiplier >> 8) & 255) / 255
            matrix.b3 = Float(paint.multiplier & 255) / 255
        }
        matrix.r4 = Float(tint.x)
        matrix.g4 = Float(tint.y)
        matrix.b4 = Float(tint.z)
        context.addFilter(.colorMatrix(matrix))
    }
}
