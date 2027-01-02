import CoreGraphics
import Foundation
import MangekyouCore
import MangekyouMedia

/// One live screen capture per player. Both Apple hosts hand the same
/// frozen layer stack to this compositor, below the message window.
final class FirstSceneTransition {
    private typealias Capture = ScriptMachine.FirstSceneCapture
    private typealias Fade = ScriptMachine.FirstSceneFade

    private static let screen = CGRect(x: 0, y: 0, width: 1280, height: 720)
    private static let baseID = UInt64.max - 128
    private var capture: Capture?
    private var plate: CGImage?
    private var rule: FirstTransitionMask?
    private var motion: FirstTransitionMotion?
    private var style: Fade.Style?

    var active: Bool { plate != nil }

    static func owns(_ id: UInt64) -> Bool {
        (baseID..<(baseID + 10)).contains(id)
    }

    func reset() {
        capture = nil
        plate = nil
        rule = nil
        motion = nil
        style = nil
    }

    func run(_ machine: inout ScriptMachine, presenting: Bool = true) throws {
        guard presenting, !machine.liveDialogueSkipIsActive else {
            reset()
            try machine.run()
            return
        }
        if let captured = try machine.runFirstSceneSlice() {
            reset()
            capture = captured
        }
    }

    /// Resolve the old bindings only once, even for a long scene wait.
    /// A freshly captured scene can have no layers (e.g. a cleared stage).
    func layers(machine: ScriptMachine, recipe: ScriptImageRecipe, white: CGImage?,
                title: [PlayerLayer] = [],
                raster: (ScriptLocation) throws -> CGImage,
                resolve: (ScriptMachine.StaticImageLayer) throws -> PlayerLayer?) throws -> [PlayerLayer] {
        guard let capture else { return [] }
        if machine.liveDialogueSkipIsActive { reset(); return [] }
        guard let fade = machine.firstSceneFade(for: capture) else { return [] }
        if capture.source == .title {
            guard case .animation = fade.style else { reset(); return [] }
        } else if fade.elapsed >= fade.duration { reset(); return [] }
        do {
            if plate == nil {
                let sources = capture.source == .title && !title.isEmpty ? title : try capture.layers.compactMap(resolve)
                let old = sources.filter { $0.priority <= capture.priority && !$0.isUpperDialogueMenu &&
                    !$0.isDialogueCursor && !Self.owns($0.id) && $0.opacity > 0 }
                guard !old.isEmpty else { reset(); return [] }
                plate = try Self.flatten(old)
            }
            if style != fade.style {
                rule = nil
                motion = nil
                switch fade.style {
                case .overlap: break
                case let .rule(source, _): rule = try FirstTransitionMask(image: raster(source))
                case let .animation(source): motion = try FirstTransitionMotion(source: source, recipe: recipe)
                }
                style = fade.style
            }
            return try sample(machine: machine, white: white)
        } catch {
            reset()
            throw error
        }
    }

    /// An asynchronous AVG transition continues while input is accepted.
    /// No guest input or extra wait is generated to drive it.
    func sample(machine: ScriptMachine, white: CGImage?) throws -> [PlayerLayer] {
        guard let capture, let plate, let fade = machine.firstSceneFade(for: capture),
              fade.style == style, motion?.isTitle == true || fade.elapsed < fade.duration else {
            reset()
            return []
        }
        func layer(_ image: CGImage, alpha: UInt8, index: Int = 0,
                   x: Double = 1, y: Double = 1) -> PlayerLayer {
            var result = PlayerLayer(id: Self.baseID + UInt64(index), image: image, hoverImage: nil,
                x: 640, y: 360, priority: fade.priority, opacity: alpha, scaleXPercent: 100, scaleYPercent: 100,
                sampledScale: SIMD2(Float(128000 * x / Double(image.width)), Float(72000 * y / Double(image.height))),
                alignmentXPercent: 50, alignmentYPercent: 50,
                textureFilter: 2, usesVolumeButtonOffsets: false, isWindowControl: false)
            result.firstTimed = true
            return result
        }
        switch fade.style {
        case .overlap:
            return [layer(plate, alpha: fade.outgoingOpacity)]
        case .rule(_, let power):
            guard let rule else { throw ResourceError.rejected("first_rule_missing") }
            if fade.elapsed == 0 { return [layer(plate, alpha: 255)] }
            return [layer(try rule.applying(to: plate, progress: fade.progress, power: power), alpha: 255)]
        case .animation:
            guard let motion else { throw ResourceError.rejected("first_animation_missing") }
            // The title tracks run on their own clock, independent of the
            // shorter eff.fdi operand and the longer surrounding click wait.
            let time = motion.isTitle ? min(fade.elapsed, motion.duration)
                : Int32((fade.progress * Double(motion.duration)).rounded(.down))
            let planes = try motion.sample(at: time)
            if motion.isTitle {
                guard let white, let tint = planes.first else {
                    throw ResourceError.rejected("first_title_white_missing")
                }
                return [layer(plate, alpha: 255), layer(white, alpha: tint.opacity, index: 1)]
            }
            return planes.enumerated().map { index, plane in
                layer(plate, alpha: plane.opacity, index: index, x: plane.scaleX, y: plane.scaleY)
            }
        }
    }

    /// Flatten artwork in game coordinates, before display scaling. Synthetic
    /// layers have no input binding and never enter save data or the VM.
    static func flatten(_ layers: [PlayerLayer]) throws -> CGImage {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8,
                bytesPerRow: 1280 * 4, space: space, bitmapInfo:
                    CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)
        else { throw ResourceError.rejected("first_capture_context") }
        ctx.translateBy(x: 0, y: screen.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(screen)
        let now = ProcessInfo.processInfo.systemUptime
        func draw(_ image: CGImage, _ rect: CGRect, alpha: Double, transform: CGAffineTransform = .identity) {
            guard !rect.isEmpty, alpha > 0 else { return }
            ctx.saveGState()
            ctx.concatenate(transform)
            ctx.setAlpha(alpha)
            ctx.translateBy(x: rect.minX, y: rect.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
            ctx.restoreGState()
        }
        for layer in layers.sorted(by: { ($0.priority, $0.id) < ($1.priority, $1.id) }) {
            let a = Double(layer.opacity) / 255
            ctx.setBlendMode(layer.isAdditiveFlash ? .plusLighter : .normal)
            ctx.interpolationQuality = layer.textureFilter == 1 ? .none : .medium
            func texture(_ t: DialogueFrameTexture) {
                let r = t.bounds
                let transform = CGAffineTransform(translationX: r.midX, y: r.midY)
                    .rotated(by: t.rotation * .pi / 180).translatedBy(x: -r.midX, y: -r.midY)
                draw(t.image, r, alpha: a * Double(t.alpha) / 255, transform: transform)
            }
            if let frames = layer.dialogueFrameTextures {
                for t in frames where t.beforePetals { texture(t) }
            }
            if let petals = layer.firstPetals {
                petals.forEachPetal(at: now) { image, transform, bounds in
                    draw(image, bounds, alpha: a, transform: transform)
                }
            }
            if let frames = layer.dialogueFrameTextures {
                for t in frames where !t.beforePetals { texture(t) }
            } else if layer.firstPetals == nil {
                #if os(macOS)
                let rect = layer.bounds(for: layer.image)
                #else
                let rect = layer.bounds
                #endif
                if let transfer = layer.firstCrossfade {
                    let weight = Double(transfer.transfer) / 255
                    draw(layer.image, rect, alpha: a * (1 - weight))
                    ctx.setBlendMode(.plusLighter)
                    draw(transfer.other, rect, alpha: a * weight)
                } else {
                    draw(layer.image, rect, alpha: a)
                }
            }
        }
        guard let image = ctx.makeImage() else { throw ResourceError.rejected("first_capture_output") }
        return image
    }
}
