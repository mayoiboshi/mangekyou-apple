import Foundation
import MangekyouCore
import MangekyouMedia
import SwiftUI

// The desktop renderer is compiled from the same Swift sources on iPad.
// Its host layer keeps the first title's geometry and drops desktop-only
// window events and the other interpreters' scene state.
struct DialogueFrameTexture: Sendable {
    let image: CGImage
    let bounds: CGRect
    let alpha: UInt8
    var rotation: Double = 0
    var beforePetals = false
    var firstSettingsMask = false
}

struct PlayerLayer: Sendable, Identifiable {
    static let logScrollbarThumbID = UInt64.max - 3
    static let logScrollbarTrackID = UInt64.max - 4
    let id: UInt64
    var image: CGImage
    var hoverImage: CGImage?
    var x: Int32
    var y: Int32
    var priority: Int32
    var opacity: UInt8
    var scaleXPercent: Int32
    var scaleYPercent: Int32
    var motionOffset: CGPoint = .zero
    var sampledScale: SIMD2<Float>?
    var isSampledPortrait = false
    let alignmentXPercent: Int32
    let alignmentYPercent: Int32
    var textureFilter: Int32?
    let usesVolumeButtonOffsets: Bool
    let isWindowControl: Bool
    var isWhiteFlash = false
    var isAdditiveFlash = false
    var dialogueFrameTextures: [DialogueFrameTexture]?
    var isUpperDialogueMenu = false
    var isUpperScreenToggle = false
    var isFastForwardButton = false
    var isDialogueCursor = false
    var firstPetals: FirstTitlePetals?
    var firstCrossfade: (other: CGImage, transfer: UInt8)?
    var firstTimed = false
    var firstThumbnail: (rest: CGImage, hover: CGImage, frameOffset: CGPoint, artOffset: CGPoint)?
    var firstCaption: CGImage?
    var firstHoverTip: CGImage?
    var firstControlArt: FirstControlArt?
    var firstSlider: FirstSlider?
    var firstSavePulse: FirstSavePulse?
    var firstSlotLocked: Bool?
    var firstLocalHit: CGRect?
    var firstSelection = false
    var firstTitleHit = false
    var firstTitleEntering = false

    var bounds: CGRect {
        let sx = CGFloat(sampledScale?.x ?? Float(scaleXPercent))
        let sy = CGFloat(sampledScale?.y ?? Float(scaleYPercent))
        let width = CGFloat(image.width) * abs(sx) / 100
        let height = CGFloat(image.height) * abs(sy) / 100
        return CGRect(
            x: CGFloat(x) + motionOffset.x - (width * CGFloat(alignmentXPercent) / 100).rounded(),
            y: CGFloat(y) + motionOffset.y - (height * CGFloat(alignmentYPercent) / 100).rounded(),
            width: width, height: height)
    }
}


enum PadPage: String, Sendable {
    case startup, title, extras, story, choice, save, load, config, log, album, viewer, replay, music, prompt

    var files: Bool { self == .save || self == .load }
    var collection: Bool { self == .album || self == .replay || self == .music || self == .viewer }
    var room: Bool { files || collection || self == .config || self == .log }
}

struct PadHostDialog: Sendable {
    enum Kind: Sendable { case font, info, notice }
    let kind: Kind
    let frame: CGImage
    let confirm: CGImage
    let cancel: CGImage?
    let message: String
}

struct FirstPadFrame: Sendable {
    enum Action: String, Sendable {
        case start, resume, album, settings, exit, save, hide, auto, skip, next
        case script, yes, no, back, log, reset, screen, font, info, choice
    }

    struct Control: Identifiable, Sendable {
        let id: UInt64
        let action: Action
        let frame: CGRect
        let enabled: Bool
        let label: String
        let identifier: String
        var upper = false
    }

    struct Message: Sendable {
        let layer: ScriptMachine.MessageTextLayer
        let outline: UInt32?
        let isName: Bool
    }

    var layers: [PlayerLayer] = []
    var sceneLoop: PadSceneLoop?
    var messages: [Message] = []
    struct Choice: Sendable, Identifiable {
        let index: Int32
        let text: String
        let handle: UInt64
        let style: ScriptMachine.ChoiceTextStyle
        var id: Int32 { index }
    }
    var choices: [Choice] = []
    var mode: PadReadingMode = .manual
    var controls: [Control] = []
    var page: PadPage = .startup
    var confirmation = false
    var slotPage: Int?
    var title: Bool { page == .title }
    var waitingForTap = false
    var transitioning = false
    var step = 0
    var failures: [String] = []
    var sliders: [FirstSlider] = []
    var sliderNames: [UInt64: String] = [:]
    var logBar: ScriptMachine.DialogueLogScrollbar?
    var fontName: String?
    var reducedQuality = false
    var wide: Bool?
    var displayRequest: (revision: UInt64, wide: Int32?)?
    var hostDialog: PadHostDialog?
    var chinese = false
    var canLog = false
    var actions: [Control] { controls.filter(\.enabled) }
    var animated: Bool { layers.contains { $0.firstPetals != nil || $0.firstSavePulse != nil } }
    var marker: PlayerLayer? {
        guard (waitingForTap || confirmation), choices.isEmpty, mode != .skip else { return nil }
        return layers.first { $0.isDialogueCursor && $0.opacity > 0 }
    }
}


/// The game draws in the same 1280 × 720 coordinate space used by the
/// script's hit rectangles, including during split view and rotation.
struct FirstPadCanvas: View {
    let frame: FirstPadFrame
    let hidden: Bool
    let pressed: UInt64?
    let auto: Bool
    var upper = false
    var hover: UInt64?
    var highlight = FirstTitleHighlight()
    var sliderPreview: (handle: UInt64, value: Int32)?
    var logPreview: Int32?
    var host: PadHostDialog?
    var fontText = ""
    var fontPreview: String?

    var body: some View {
        ZStack {
            if (frame.animated || hover != nil || pressed != nil) && !hidden {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { clock in
                    scene(time: clock.date.timeIntervalSinceReferenceDate - Date.timeIntervalSinceReferenceDate +
                          ProcessInfo.processInfo.systemUptime)
                }
            } else {
                scene(time: 0)
            }
            if !hidden, host == nil, let marker = frame.marker {
                GeometryReader { geometry in
                    let scale = geometry.size.width / 1280
                    let box = marker.bounds
                    PadDialogueMarker(image: marker.image, auto: auto)
                        .frame(width: box.width * scale * 1.6, height: box.height * scale * 1.6)
                        .position(x: box.midX * scale, y: box.midY * scale)
                }
                .allowsHitTesting(false)
            }
        }
    }

    private func scene(time: TimeInterval) -> some View {
        Canvas(opaque: true, colorMode: .nonLinear) { canvas, size in
            canvas.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
            let scale = size.width / 1280
            canvas.scaleBy(x: scale, y: scale)
            var next = 0
            for layer in frame.layers where layer.opacity > 0 && !layer.isDialogueCursor {
                if layer.isUpperDialogueMenu && !upper { continue }
                if hidden && layer.priority >= 1000 { continue }
                // Text surfaces belong just above their own layer. A later
                // dialog must cover the labels without relaying out the page.
                while !hidden && next < frame.messages.count {
                    let message = frame.messages[next]
                    guard (message.layer.priority ?? 0, message.layer.id) < (layer.priority, layer.id) else { break }
                    draw(message, in: canvas)
                    next += 1
                }
                draw(layer, time: time, in: canvas)
            }
            if !hidden {
                for message in frame.messages.dropFirst(next) { draw(message, in: canvas) }
            }
            if let host { draw(host, in: canvas) }
        }
    }

    private func draw(_ layer: PlayerLayer, time: TimeInterval, in canvas: GraphicsContext) {
        var context = canvas
        context.opacity = Double(layer.opacity) / 255
        if layer.isAdditiveFlash { context.blendMode = .plusLighter }
        if let textures = layer.dialogueFrameTextures {
            for t in textures where t.beforePetals { draw(t, in: context) }
        }
        if let petals = layer.firstPetals {
            petals.draw(in: canvas, uptime: time, origin: CGPoint(x: Int(layer.x), y: Int(layer.y)),
                        scale: 1, opacity: layer.opacity)
        }
        if let textures = layer.dialogueFrameTextures {
            for t in textures where !t.beforePetals { draw(t, in: context) }
            return
        }
        guard layer.firstPetals == nil else { return }
        let held = pressed == layer.firstControlID
        let selected = held || hover == layer.firstControlID || (auto && frame.controls.contains {
            $0.id == layer.id && $0.action == .auto
        }) || (frame.mode == .skip && layer.isFastForwardButton)
        if let card = layer.firstThumbnail {
            for (image, offset) in [(selected ? card.hover : card.rest, card.frameOffset), (layer.image, card.artOffset)] {
                let box = CGRect(x: CGFloat(layer.x) + offset.x, y: CGFloat(layer.y) + offset.y,
                                 width: CGFloat(image.width), height: CGFloat(image.height))
                context.draw(Image(decorative: image, scale: 1), in: box)
            }
            return
        }
        let normal = selected ? (layer.hoverImage ?? layer.image) : layer.image
        let raster = held ? (layer.firstControlArt?.pressedImage ?? normal) : normal
        var box = layer.bounds
        if let bar = layer.firstSlider, bar.handle != layer.id {
            let value = sliderPreview?.handle == bar.handle ? sliderPreview?.value : nil
            if bar.hasKnob {
                if let value { box = bar.thumb(at: value) }
            } else {
                let width = bar.fillWidth(raster.width, preview: value)
                guard width > 0 else { return }
                context.clip(to: Path(CGRect(origin: box.origin, size: CGSize(width: width, height: box.height))))
                context.blendMode = .screen
            }
        }
        if layer.id == PlayerLayer.logScrollbarThumbID, let y = logPreview { box.origin.y = CGFloat(y) - 9 }
        if let badge = layer.firstSavePulse {
            var matrix = ColorMatrix()
            matrix.r4 = badge.tint(at: time - badge.started)
            if matrix.r4 > 0 { context.addFilter(.colorMatrix(matrix)) }
        }
        if layer.firstSlotLocked == true { FirstControlArt.shadeEmptySlot(&context) }
        if layer.firstTitleHit, let focus = layer.hoverImage,
           let sample = highlight.sample(id: layer.id, hovered: selected, at: time, held: held) {
            sample.draw(in: context, image: Image(decorative: focus, scale: 1), resting: layer.image,
                        frame: box, canvas: CGRect(x: 0, y: 0, width: 1280, height: 720), scale: 1)
            return
        }
        var painted = context
        let elapsed = highlight.elapsed(at: time)
        layer.firstControlArt?.apply(to: &painted, hovered: selected, held: held, leaving: false,
                                     elapsed: selected && (held || hover != nil) ? elapsed : 0.1)
        let quality: Image.Interpolation = layer.textureFilter == 1 ? .none : (frame.reducedQuality ? .low : .medium)
        painted.draw(Image(decorative: raster, scale: 1).interpolation(quality), in: box)
        if let cross = layer.firstCrossfade {
            context.opacity *= Double(cross.transfer) / 255
            context.draw(Image(decorative: cross.other, scale: 1), in: box)
        }
        if let caption = layer.firstCaption {
            let rect = CGRect(x: CGFloat(layer.x) - 150, y: CGFloat(layer.y) - CGFloat(caption.height) / 2,
                              width: CGFloat(caption.width), height: CGFloat(caption.height))
            context.draw(Image(decorative: caption, scale: 1), in: rect)
        }
        if selected && (held || hover != nil), let tip = layer.firstHoverTip {
            FirstDialogueEffects.drawTip(tip, in: context, center: CGPoint(x: box.midX, y: box.midY), scale: 1, elapsed: elapsed)
        }
        if layer.firstSelection, let option = frame.choices.first(where: { $0.handle == layer.id }) {
            center(option.text, in: box, size: CGFloat(option.style.height), font: option.style.fontName,
                   color: Color(uiColor: UIColor(padARGB: option.style.colorARGB)), context: context)
        }
    }

    private func draw(_ t: DialogueFrameTexture, in base: GraphicsContext) {
        var context = base
        var alpha = t.alpha
        if t.firstSettingsMask, let preview = sliderPreview, frame.sliderNames[preview.handle] == "windowalpha" {
            alpha = UInt8(clamping: preview.value * 255 / 20)
        }
        context.opacity *= Double(alpha) / 255
        if t.rotation != 0 {
            context.translateBy(x: t.bounds.midX, y: t.bounds.midY)
            context.rotate(by: .degrees(t.rotation))
            context.translateBy(x: -t.bounds.midX, y: -t.bounds.midY)
        }
        context.draw(Image(decorative: t.image, scale: 1).interpolation(.medium), in: t.bounds)
    }

    private func draw(_ message: FirstPadFrame.Message, in context: GraphicsContext) {
        let layer = message.layer
        guard let b = layer.canvasBounds, b.count == 4, b[2] > b[0], b[3] > b[1] else { return }
        var box = CGRect(x: CGFloat(b[0]), y: CGFloat(b[1]), width: CGFloat(b[2] - b[0]),
                         height: CGFloat(b[3] - b[1]))
        let source = layer.backgroundResource?.sourceSHA256
        let dialog = source == ScriptMachine.firstDialogSurface
        let preview = source == ScriptMachine.firstConfigurationFontPreview
        let mask = source == ScriptMachine.firstConfigurationOpacityPreview
        let slot = frame.page.files ? FirstTitleSurface.slotTextStyle(layer) : nil
        let clock = frame.page == .music && layer.x == 300 && layer.y == 78 && source == nil
        if dialog { box = CGRect(x: Int(layer.x) - 400, y: Int(layer.y) - 25, width: 800, height: 50) }
        if preview { box = CGRect(x: Int(layer.x) + 16, y: Int(layer.y) - 4, width: 300, height: 40) }
        if mask { box = CGRect(x: Int(layer.x) + 23, y: Int(layer.y) + 7, width: 178, height: 24) }
        let string = NSMutableAttributedString()
        for run in layer.runs {
            if let advance = run.horizontalAdvance {
                if !dialog && advance > 0 {
                    let space = UIFont.systemFont(ofSize: 12)
                    let width = (" " as NSString).size(withAttributes: [.font: space]).width
                    string.append(NSAttributedString(string: " ", attributes: [.font: space, .kern: CGFloat(advance) - width]))
                }
                continue
            }
            guard !run.text.isEmpty else { continue }
            let size = clock ? 14 : min(64, max(8, CGFloat(slot?.height ?? run.height)))
            let name = (preview || frame.page == .story || frame.page == .log) ? (frame.fontName ?? run.fontName) : run.fontName
            let font = name.flatMap { UIFont(name: $0, size: size) } ?? UIFont.systemFont(ofSize: size, weight: .medium)
            let ink = UIColor(padARGB: slot?.color ?? run.colorARGB)
            let kern = clock ? 0 : max(0, CGFloat(slot?.width ?? run.width) - size)
            string.append(NSAttributedString(string: run.text, attributes: [.font: font, .foregroundColor: ink, .kern: kern]))
        }
        guard string.length > 0 else { return }
        if dialog || preview || mask || clock {
            let paragraph = NSMutableParagraphStyle()
            if dialog { paragraph.alignment = .center }
            paragraph.lineBreakMode = .byClipping
            string.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: string.length))
            box.origin.y += max(0, (box.height - string.size().height) / 2)
        }
        context.withCGContext { graphics in
            UIGraphicsPushContext(graphics)
            defer { UIGraphicsPopContext() }
            let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
            if let outline = message.outline {
                let stroke = NSMutableAttributedString(attributedString: string)
                stroke.addAttributes([.strokeColor: UIColor(padARGB: outline), .strokeWidth: message.isName ? 12 : 15],
                                     range: NSRange(location: 0, length: stroke.length))
                graphics.setLineJoin(.round)
                stroke.draw(with: box, options: options, context: nil)
            }
            string.draw(with: box, options: options, context: nil)
        }
    }

    private func center(_ text: String, in box: CGRect, size: CGFloat, font: String? = nil,
                        color: Color = .white, context: GraphicsContext) {
        let type = font.map { Font.custom($0, size: size) } ?? .system(size: size, weight: .medium)
        var target = context
        target.clip(to: Path(box))
        let label = Text(verbatim: text).font(type).foregroundColor(color)
        let factor = min(1, (box.width - 10) / max(1, target.resolve(label).measure(in: CGSize(width: 8192, height: 150)).width))
        target.translateBy(x: box.midX, y: box.midY)
        target.scaleBy(x: factor, y: 1)
        target.draw(label, at: .zero)
    }

    private func draw(_ dialog: PadHostDialog, in canvas: GraphicsContext) {
        canvas.fill(Path(CGRect(x: 0, y: 0, width: 1280, height: 720)), with: .color(.black.opacity(0.42)))
        canvas.draw(Image(decorative: dialog.frame, scale: 1), at: CGPoint(x: 640, y: 350))
        let font = dialog.kind == .font
        let title = font ? (frame.chinese ? "〈  字体    \(fontText)  〉" : "〈  フォント    \(fontText)  〉") : dialog.message
        center(title, in: PadHostDialog.label, size: 24, font: font ? fontPreview : nil, context: canvas)
        for (id, rect) in dialog.buttons {
            guard let art = id == PadHostDialog.yes ? dialog.confirm : dialog.cancel else { continue }
            var paint = canvas
            if pressed == id { paint.addFilter(.brightness(0.35)) }
            paint.draw(Image(decorative: art, scale: 1), at: CGPoint(x: rect.midX, y: rect.midY))
        }
    }
}

extension PadHostDialog {
    static let yes = UInt64.max - 9
    static let no = UInt64.max - 10
    static let label = CGRect(x: 240, y: 299, width: 800, height: 52)
    var buttons: [(UInt64, CGRect)] {
        if kind == .font {
            return [(Self.yes, CGRect(x: 438, y: 356, width: 124, height: 44)),
                    (Self.no, CGRect(x: 718, y: 356, width: 124, height: 44))]
        }
        return [(Self.yes, CGRect(x: 578, y: 356, width: 124, height: 44))]
    }
}

// The wait flower must receive a changing value from TimelineView. Reading
// uptime inside a cached Canvas closure alone does not invalidate it on iOS.
private struct PadDialogueMarker: View {
    let image: CGImage
    let auto: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60)) { clock in
            let time = clock.date.timeIntervalSinceReferenceDate
            Canvas { canvas, size in
                let box = CGRect(origin: .zero, size: size).insetBy(dx: size.width * 0.1875, dy: size.height * 0.1875)
                FirstDialogueEffects.drawMarker(Image(decorative: image, scale: 1), in: canvas,
                                                frame: box, uptime: time, auto: auto)
            }
        }
        .blendMode(.screen)
    }
}

private extension UIColor {
    convenience init(padARGB argb: UInt32) {
        self.init(red: CGFloat(argb >> 16 & 255) / 255, green: CGFloat(argb >> 8 & 255) / 255,
                  blue: CGFloat(argb & 255) / 255, alpha: CGFloat(argb >> 24) / 255)
    }
}
