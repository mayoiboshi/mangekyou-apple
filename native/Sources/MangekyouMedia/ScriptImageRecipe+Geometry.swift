import Foundation
import CryptoKit
import CoreGraphics
import MangekyouCore

extension ScriptImageRecipe {
    /// Scope each supported texture command with the active type-16 keys.
    /// Type 17 removes the innermost scope, saturating at the base state.
    public func scopedTextureKeys(_ keys: [MotionKey]) -> [(texture: MotionKey, states: [MotionKey])]? {
        var states: [MotionKey] = []
        var textures: [(texture: MotionKey, states: [MotionKey])] = []
        for key in keys {
            switch key.type {
            case 0: continue
            case 4: textures.append((key, states))
            case 15: states.removeAll(keepingCapacity: true) // 0x586488 → backend command 13.
            case 16:
                // 0x55b8cb allocates 64 entries including the base state.
                // The overflow behavior is outside the preview profile.
                guard states.count < 63 else { return nil }
                states.append(key)
            case 17: _ = states.popLast()
            default: return nil
            }
        }
        return textures
    }

    public func composedRasterModes(texture: MotionKey, states: [MotionKey]) -> (blend: Int32, sampling: UInt8)? {
        guard let rawBlend = texture.blend, let rawSampling = texture.sampling else { return nil }
        func backendBlend(_ raw: Int32) -> Int32 {
            // 0x57e299 uses a lookup table rather than a linear numbering scheme.
            let modes: [Int32] = [1, 3, 4, 5, 6, 7, 8, 9, 10, 11, 14, 12, 13, 15, 16]
            let code = Int(raw & 0x7f)
            return code < modes.count ? modes[code] : 3
        }
        func backendSampling(_ raw: UInt8) -> UInt8 { (1...4).contains(raw) ? raw : 0 }
        var blend = backendBlend(rawBlend)
        var sampling = backendSampling(rawSampling)
        for state in states {
            guard let rawBlend = state.blend, let rawSampling = state.sampling else { return nil }
            let stateBlend = backendBlend(rawBlend)
            let stateSampling = backendSampling(rawSampling)
            if stateBlend != 1 { blend = stateBlend }
            if stateSampling != 0 { sampling = stateSampling }
        }
        return (blend, sampling)
    }

    public func composedOpacity(texture: MotionKey, states: [MotionKey]) -> UInt8? {
        guard let alpha = texture.sampledOpacity else { return nil }
        var parent = 255
        for state in states {
            guard let opacity = state.sampledOpacity else { return nil }
            parent = parent * Int(opacity) / 255
        }
        return UInt8(Int(alpha) * parent / 255)
    }

    /// Axis-aligned state only. Keep references and nonzero angles outside this profile.
    public func axisAlignedState(_ states: [MotionKey]) -> (x: Double, y: Double, scaleX: Double, scaleY: Double)? {
        axisAlignedState(states, acceptingTitleDepth: false)
    }

    func axisAlignedState(_ states: [MotionKey], acceptingTitleDepth: Bool)
        -> (x: Double, y: Double, scaleX: Double, scaleY: Double)? {
        var result = (x: 0.0, y: 0.0, scaleX: 1.0, scaleY: 1.0)
        for state in states {
            guard !state.translationUnsupported, let fields = state.transform_fields,
                  let z = fields["0x8c"], acceptingTitleDepth || (state.sampledTranslationZ ?? Double(z)) == 0,
                  fields["0x98"] == 100,
                  fields["0x9c"] == 0, fields["0xa0"] == 0,
                  let rotation = fields["0xa4"],
                  (Double(rotation) == 0 && state.sampledRotationZ == nil ||
                   state.type == 4 && state.sampledRotationZ.map {
                       $0.isFinite && $0.truncatingRemainder(dividingBy: 360) == 0
                   } == true),
                  !state.rotationUnsupported, let order = fields["0xa8"],
                  // Type 4 submits this field with the host depth at 0x58573d–0x585749.
                  (order == 0 || state.type == 4),
                  let x = fields["0x84"], let y = fields["0x88"],
                  let scaleX = fields["0x90"], let scaleY = fields["0x94"],
                  [x, y, scaleX, scaleY].allSatisfy({ (-32768...32767).contains($0) }) else { return nil }
            result.x += state.sampledTranslation?.x ?? Double(x)
            result.y += state.sampledTranslation?.y ?? Double(y)
            result.scaleX *= (state.sampledMaskScale?.x ?? Double(scaleX)) / 100
            result.scaleY *= (state.sampledMaskScale?.y ?? Double(scaleY)) / 100
        }
        return result.scaleX.isFinite && result.scaleY.isFinite ? result : nil
    }

    /// Apply the backend's axis-aligned stack after the caller computes the host-space rectangle.
    public func applyingAxisAlignedState(_ states: [MotionKey], to rect: CGRect, target: CGSize) -> CGRect? {
        guard let state = axisAlignedState(states) else { return nil }
        let centerX = target.width / 2
        let centerY = target.height / 2
        let transform = CGAffineTransform(a: state.scaleX, b: 0, c: 0, d: state.scaleY,
            tx: centerX + (state.x - centerX) * state.scaleX,
            ty: centerY + (state.y - centerY) * state.scaleY)
        let result = rect.applying(transform)
        guard [result.minX, result.minY, result.width, result.height].allSatisfy(\.isFinite) else { return nil }
        return result
    }

    /// Geometry candidate for a literal, full-raster key with no additional texture offset.
    /// The caller supplies the host transform. Interpolated local geometry is separate.
    public func fullTextureRectangle(_ key: MotionKey, size: CGSize, host: CGAffineTransform) -> CGRect? {
        key.type == 4 ? fullTextureRectangle(key, size: size, host: host, anchorOverride: nil) : nil
    }

    func fullTextureRectangle(_ key: MotionKey, size: CGSize, host: CGAffineTransform,
                                      anchorOverride: SIMD2<Double>?) -> CGRect? {
        let areaIsFull = key.source_area_mode_input == nil
            ? key.source_areas?.first == [0, 0, 0, 0]
            : key.sampledFirstSourceArea == [0, 0, 0, 0]
        guard areaIsFull,
              let anchor = key.literalAnchorRatio, let local = axisAlignedState([key]),
              local.scaleX > 0, local.scaleY > 0 else { return nil }
        // 0x584b75–0x584bc5 applies anchor translation, scale, then position.
        let width = size.width * local.scaleX
        let height = size.height * local.scaleY
        return CGRect(x: local.x - (anchorOverride?.x ?? anchor.x) * width,
                      y: local.y - (anchorOverride?.y ?? anchor.y) * height,
                      width: width, height: height).applying(host)
    }

    /// Geometry for an unscaled, unrotated type-11 key with two full textures.
    /// The caller supplies the sizes of the resolved images and the target origin.
    package func fullTwoTextureGeometry(_ key: MotionKey, first: CGSize, second: CGSize,
                                        origin: CGPoint) -> (target: CGRect, scanSelector: Int)? {
        guard key.type == 11, key.source_areas == [[0, 0, 0, 0], [0, 0, 0, 0]],
              let anchor = key.literalAnchorRatio, anchor.x == 0, anchor.y == 0,
              let local = axisAlignedState([key]), local.x == 0, local.y == 0,
              local.scaleX == 1, local.scaleY == 1,
              [first.width, first.height, second.width, second.height].allSatisfy({ (1...8192).contains($0) }),
              origin.x.isFinite, origin.y.isFinite else { return nil }
        // 0x584164 expands each zero rectangle using its own image handle.
        // 0x585ea9 uses the first rectangle's dimensions for the target.
        func quad(_ rect: CGRect) -> TwoTextureScanQuad {
            TwoTextureScanQuad(x: SIMD4(Float(rect.minX), Float(rect.maxX), Float(rect.maxX), Float(rect.minX)),
                               y: SIMD4(Float(rect.minY), Float(rect.minY), Float(rect.maxY), Float(rect.maxY)))
        }
        let target = CGRect(origin: origin, size: first)
        let selector = TwoTextureScanQuad.selector(target: quad(target),
            first: quad(CGRect(origin: .zero, size: first)), second: quad(CGRect(origin: .zero, size: second)))
        return (target, selector)
    }

    /// Default-blend preview for a literal, untranslated-in-Z type-4 raster key.
    /// Returns whether a nontransparent sample reached the canvas.
    /// Actual scanner selection and color preparation remain unverified.
    @discardableResult
    package func windowTextureIsOffCanvas(_ layer: ScriptMachine.StaticImageLayer, offsetY: CGFloat, canvasHeight: Int) -> Bool {
        guard layer.resource.sourceSHA256 == "49c040e37eebc295e9fc2b8fdf9db40e70cc773dd41ab9ae486e95dd84cdda39",
              layer.priority == 1500, layer.selectedMember == 0, layer.boundRasterPreview == nil,
              !layer.unappliedTransform, layer.alignmentXPercent == 0, layer.alignmentYPercent == 0,
              layer.scaleXPercent == 100, layer.scaleYPercent == 100,
              let time = layer.motionElapsedTicks, let keys = motionKeys(layer.resource, selectedMember: 0, time: time),
              keys.map(\.type) == [16, 4, 17],
              let texture = embeddedTexture(layer.resource, slot: 0), texture.hasZeroAnchorOffset,
              let size = texture.size, keys[1].texture_numbers == [0, 0],
              let rect = fullTextureRectangle(keys[1], size: size,
                  host: CGAffineTransform(translationX: CGFloat(layer.x), y: CGFloat(layer.y))) else { return false }
        // In this audited action the scope changes Y and alpha only.
        return rect.minY + offsetY >= CGFloat(canvasHeight)
    }

    package static func sampleDialogueWindow(closing: Bool, ticks: Int32) -> (y: CGFloat, alpha: UInt8) {
        // The audited *Enable and *Disable keys use modes 3 and 4, respectively.
        let fraction = Float(min(ticks, 250)) / 250
        let progress = closing ? fraction : 1 - fraction
        return (CGFloat(40 * pow(progress, 2.4)),
                UInt8(clamping: Int((255 * (1 - progress)).rounded(.toNearestOrEven))))
    }
}
