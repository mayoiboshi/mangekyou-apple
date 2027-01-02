import SwiftUI
import MangekyouCore
import MangekyouMedia

#if os(macOS)
extension PlayerState {
    var acceptsFirstLogScroll: Bool {
        first && !isWaitingForLoadConfirmation && !firstAlbumViewer && !waitingForChoice &&
            (isDialogueLogFrame || canOpenDialogueLog)
    }

    // Ctrl uses the very same selectable SysButton[2] as the toolbar.
    // The VM omits the callback when unread text or the system lock blocks Skip.
    var firstControlSkip: PlayerSession.Input? {
        guard first, !isSystemLoadFrame, !waitingForChoice, !dialogueWindowHidden,
              !dialogueFastForwardActive, status.phase == .waitingForEvent,
              let layer = layers.first(where: { $0.isFastForwardButton }),
              let button = stopCallbackButtons[layer.id], button.array == "sysbutton", button.index == 2
        else { return nil }
        let center = CGPoint(x: layer.bounds.midX, y: layer.bounds.midY)
        guard layer.containsInteractivePoint(center) else { return nil }
        return .scriptButtonClick(x: Int32(center.x), y: Int32(center.y), array: button.array, index: button.index)
    }
}

/// A mouse detent is one command. A touch gesture yields a first command
/// promptly and then one per line of travel, independent of the window scale.
struct FirstLogScroll {
    enum Step { case earlier, later, laterOrExit }
    private var distance: CGFloat = 0
    private var sent = false
    private var lastTime: TimeInterval?

    mutating func read(x: CGFloat, y: CGFloat, precise: Bool, inverted: Bool, time: TimeInterval,
                       phase: NSEvent.Phase, momentum: NSEvent.Phase) -> [Step] {
        guard momentum.isEmpty, phase.isDisjoint(with: [.cancelled, .ended]) else {
            self = FirstLogScroll()
            return []
        }
        if phase.contains(.began) || lastTime.map({ time - $0 > 0.2 }) == true { self = FirstLogScroll() }
        guard y.isFinite, y != 0, abs(y) >= abs(x) else { return [] }
        // AppKit applies the user's natural-scroll preference to both
        // devices. Match the physical wheel/finger direction in the AVG.
        let delta = inverted ? -y : y
        if !precise { return [delta > 0 ? .earlier : .laterOrExit] }
        lastTime = time
        if distance.sign != delta.sign { distance = 0 }
        distance += delta
        let threshold: CGFloat = sent ? 36 : 5
        guard abs(distance) >= threshold else { return [] }
        let excess = abs(distance) - threshold
        let extra = Int(min(7, excess / 36))
        distance = excess.truncatingRemainder(dividingBy: 36) * (delta > 0 ? 1 : -1)
        // Reaching the newest entry must not dismiss it in the same swipe.
        let first: Step = delta > 0 ? .earlier : (sent ? .later : .laterOrExit)
        sent = true
        return [first] + Array(repeating: delta > 0 ? .earlier : .later, count: extra)
    }
}

/// Drain at script input boundaries, including after the log's opening
/// transition. Summing deltas loses steps because the script uses only the sign.
struct FirstDialogueInput {
    private enum Control { case idle, requested, started, released }
    private var control: Control = .idle
    private var scroll: [FirstLogScroll.Step] = []

    mutating func changeControl(_ down: Bool, in frame: PlayerState) {
        if down {
            if control == .idle, frame.firstControlSkip != nil || frame.canRevealLine {
                control = .requested
            }
        } else if control == .requested {
            control = .idle
        } else if control == .started {
            control = .released
        }
    }

    mutating func enqueue(_ steps: [FirstLogScroll.Step]) {
        guard let first = steps.first else { return }
        if let last = scroll.last, (first == .earlier) != (last == .earlier) { scroll.removeAll() }
        scroll.append(contentsOf: steps.prefix(16 - scroll.count))
    }

    mutating func next(in frame: PlayerState) -> PlayerSession.Input? {
        switch control {
        case .requested:
            if let action = frame.firstControlSkip {
                control = .started
                return action
            }
            control = .idle
        case .released:
            control = .idle
            if frame.dialogueFastForwardActive { return .firstStopSkip }
        case .started where !frame.dialogueFastForwardActive:
            control = .idle
        default: break
        }
        guard let step = scroll.first else { return nil }
        guard frame.acceptsFirstLogScroll else { scroll.removeAll(); return nil }
        if frame.dialogueFastForwardActive { return .firstStopSkip }
        scroll.removeFirst()
        if !frame.isDialogueLogFrame {
            guard step == .earlier else { scroll.removeAll(); return nil }
            return .openDialogueLog(playback: frame.playbackIdentity, steps: frame.status.steps)
        }
        guard let bar = frame.dialogueLogScrollbar else { scroll.removeAll(); return nil }
        if step == .earlier {
            guard !bar.locked, bar.value > 0 else { scroll.removeAll(); return nil }
            return .scrollDialogueLog(120)
        }
        if !bar.locked, bar.value < bar.maximum { return .scrollDialogueLog(-120) }
        // A short, locked log never dispatches a wheel callback in the script.
        let exit = scroll.contains(.laterOrExit) || step == .laterOrExit
        scroll.removeAll()
        return exit ? .loadMenuEscape : nil
    }
}

#endif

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
