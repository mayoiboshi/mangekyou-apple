import CoreGraphics
import Foundation
import MangekyouCore
import MangekyouMedia

/// One renderer per session. The host supplies verified resource reads and
/// the shared compositor. All title-specific caches expire with the session.
final class SecondLayerRenderer {
    typealias Layer = ScriptMachine.StaticImageLayer
    typealias Raster = (ScriptLocation) throws -> CGImage

    /// Only the eight save/load slots share this two-column layout. The
    /// number/date row has just 20 design pixels above the preview.
    static func slotText(_ layer: ScriptMachine.MessageTextLayer, in frame: PlayerState)
        -> (dx: Int32, dy: Int32, maxHeight: Int32)?
    {
        guard frame.second, frame.isSystemLoadFrame,
            !frame.loadMenuButtons.isEmpty || !frame.saveMenuButtons.isEmpty,
            layer.priority == 110, layer.backgroundResource == nil,
            (198...199).contains(layer.x) || (829...834).contains(layer.x),
            (133...561).contains(layer.y)
        else { return nil }
        if layer.text.hasPrefix("No.") {
            let column: Int32 = layer.x < 640 ? 198 : 834
            let row: Int32 = 136 + ((layer.y - 133) / 135) * 135
            return (column - layer.x, row - layer.y, 16)
        }
        return (0, 8, 18)
    }

    static let caution = "b214644ca77b96630888fe89b3cdbd1d13ae0d7b8ae11dcac6ab7fc7384a0d8d"
    static let titleButton = "558f0734ff5ef5672058deafec76d8d0ec128446bfb9ad57b81307efe691a8e4"
    static let titleFrame = "557864bfb5f82d8a63156542bd6697c89b79cac00032b4eb9df56439c2285895"
    static let dialogButtons: Set<String> = [
        "5d3dd3a776f72bd36c6d27fa87a3d255c17e9cfcfabb4ccaeaea9fd55cf3dbe1",
        "33c58beca2899fa597660cab219ffa1fecda5401544f00e954a5a23309cbde3d",
    ]
    static let dialogFrame = "8eebcdec175050a8304d016092815ef3f27da8b7ba572f96b6bdd65ae659b56a"
    static let portrait = ScriptImageRecipe.secondPortrait
    static let windowFrame = "8ad6397cfdb2e0e06235ba2a7540361c33fc87a4efca770d9b7f15ab8bc5c04d"
    static let configButton = "b113d335b3f66e3132fd9ab84cc8ff7083ae79246575ee666368a138c41a5abe"
    static let windowMotion = "49c040e37eebc295e9fc2b8fdf9db40e70cc773dd41ab9ae486e95dd84cdda39"
    static let whiteFlashDigest = "dea47b18a5dac17a733523ca0a8c00167bf24217b168bf5330e8f11097f0d354"
    static let selection = "65158f5c7c6854bdf90fba7d96f562b7231511c0837464bebf7b24412b3549e9"

    static func handlesInterface(_ layer: Layer) -> Bool {
        let sha = layer.resource.sourceSHA256
        return effectApplies(layer) || sha == interludeSHA || sha == caution || sha == titleButton || sha == titleFrame
            || sha == dialogFrame || sha == portrait
    }

    static func isTimed(_ layer: Layer) -> Bool {
        effectApplies(layer) || ScriptImageRecipe.isSecondTimedLayer(layer)
            || layer.resource.sourceSHA256 == interludeSHA
    }

    func localizedRaster(
        _ source: ScriptLocation, container containerData: Data, payload: Data,
        recipe: ScriptImageRecipe, language: SecondLocalization
    ) throws -> Data {
        if let overlay = try language.picture(
            file: source.sourceFile,
            offset: source.byteOffset, hash: source.rangeSHA256)
        {
            return overlay
        }
        // This button's li resolves its own embedded 戻る textures before
        // the identically named sibling files. 1.03 supplies the siblings.
        // Bind only a verified member of this container in the same folder.
        if source.sourceSHA256 == Self.configButton, source.byteOffset > 0,
            let slash = source.sourceFile.lastIndex(of: "/")
        {
            let container = ScriptLocation(
                sourceFile: source.sourceFile, sourceSHA256: source.sourceSHA256,
                byteOffset: 0, byteLength: containerData.count, rangeSHA256: source.sourceSHA256, lineNumber: 1)
            for slot: Int32 in [0, 1] {
                guard let entry = recipe.embeddedTexture(container, slot: slot), entry.location == source,
                    entry.name == (slot == 0 ? "戻る_off.png" : "戻る_on.png")
                else { continue }
                let sibling = String(source.sourceFile[...slash]) + entry.name
                guard let overlay = try language.picture(file: sibling, offset: 0, hash: source.rangeSHA256),
                    payload.count >= 24, overlay.count >= 24, overlay[16..<24] == payload[16..<24]
                else {
                    throw ResourceError.rejected("second_config_return_texture")
                }
                return overlay
            }
        }
        return payload
    }

    private static let secondScreenEffect = "2f1b5f23d5addc9e3443d6d6cff8aa7f46b7755d4ea06ba6355f4ba1cc90d6f5"
    static func effectApplies(_ layer: ScriptMachine.StaticImageLayer) -> Bool {
        let ref = layer.resource
        return ref.byteOffset == 0 && ref.sourceSHA256 == ref.rangeSHA256
            && ((ref.sourceSHA256 == Self.secondScreenEffect && ref.byteLength == 67_338)
                || (ref.sourceSHA256 == Self.whiteFlashDigest && ref.byteLength == 766)
                || ScriptImageRecipe.isSecondLetterbox(ref))
    }

    private func effect(
        _ layer: Layer, recipe: ScriptImageRecipe, raster: Raster,
        whitePixel: CGImage?
    ) throws -> PlayerLayer? {
        let source = layer.resource
        guard Self.effectApplies(layer), let member = layer.selectedMember, let time = layer.motionElapsedTicks,
            let keys = recipe.motionKeys(source, selectedMember: member, time: time),
            layer.filterOverrides.isEmpty, !layer.unappliedTransform
        else {
            throw ResourceError.rejected("second_effect_binding")
        }
        let sx = CGFloat(layer.scaleXPercent) / 100
        let sy = CGFloat(layer.scaleYPercent) / 100
        let left = CGFloat(layer.x) - CGFloat(layer.alignmentXPercent) * 12.8 * sx
        let top = CGFloat(layer.y) - CGFloat(layer.alignmentYPercent) * 7.2 * sy
        let host = CGAffineTransform(translationX: left, y: top).scaledBy(x: sx, y: sy)
        var commands = [(Int32, FifthDraw)]()
        var stack = [ScriptImageRecipe.MotionKey]()
        for key in keys {
            let z = key.transform_fields?["0xa8"] ?? 0
            switch key.type {
            case 0: continue
            case 15: stack.removeAll(keepingCapacity: true)
            case 16: stack.append(key)
            case 17: _ = stack.popLast()
            case 4:
                if recipe.isEmptyFlashTexture(key, layer: layer) { continue }
                let texture: ScriptLocation
                if ScriptImageRecipe.isSecondLetterbox(source) {
                    guard member == 0 else { throw ResourceError.rejected("second_letterbox_action") }
                    texture = try recipe.secondLetterboxTexture(source, key: key)
                } else {
                    guard key.texture_numbers?.first == 0,
                        let first = layer.boundTextureLocations[0] ?? layer.boundRasterPreview
                            ?? recipe.embeddedTexture(source, slot: 0)?.location
                    else { throw ResourceError.rejected("second_effect_texture") }
                    texture = first
                }
                guard let alpha = recipe.composedOpacity(texture: key, states: stack),
                    let modes = recipe.composedRasterModes(texture: key, states: stack),
                    [1, 3, 4, 5].contains(modes.blend)
                else {
                    throw ResourceError.rejected("second_effect_texture")
                }
                let image = try raster(texture)
                let size = CGSize(width: image.width, height: image.height)
                guard let raw = recipe.fullTextureRectangle(key, size: size, host: .identity),
                    let box = recipe.applyingAxisAlignedState(stack, to: raw, target: CGSize(width: 1280, height: 720))
                else {
                    throw ResourceError.rejected("second_effect_geometry")
                }
                commands.append(
                    (
                        z,
                        .init(
                            image: image, rect: box.applying(host), alpha: alpha,
                            blend: modes.blend, sampling: Int32(modes.sampling))
                    ))
            case 1:
                guard let alpha = recipe.composedOpacity(texture: key, states: stack),
                    key.transform_fields?["0x90"] == 0x10000107,
                    key.transform_fields?["0x94"] == 0x10000108
                else {
                    throw ResourceError.rejected("second_effect_solid")
                }
                let rect = CGRect(x: 0, y: 0, width: 1280, height: 720).applying(host)
                if source.sourceSHA256 == Self.whiteFlashDigest, let pixel = whitePixel,
                    recipe.whiteFlashPreview(key, container: source) != nil
                {
                    commands.append((z, .init(image: pixel, rect: rect, alpha: alpha, blend: 3)))
                } else if source.sourceSHA256 == Self.secondScreenEffect && member == 10 {
                    // The second-title flash has black and white end colors.
                    let pixel = try Self.image(
                        (0..<256).map { row in
                            [SIMD4<UInt8>(UInt8(row), UInt8(row), UInt8(row), 255)]
                        })
                    commands.append((z, .init(image: pixel, rect: rect, alpha: alpha, blend: 4)))
                } else {
                    throw ResourceError.rejected("second_effect_style")
                }
            default: throw ResourceError.rejected("second_effect_key")
            }
        }
        let draws = commands.sorted { $0.0 < $1.0 }.map { $0.1 }
        guard let first = draws.first else { return nil }
        return PlayerLayer(
            id: layer.id, image: first.image, hoverImage: nil, x: layer.x, y: layer.y,
            priority: layer.priority, opacity: layer.opacity, scaleXPercent: 100, scaleYPercent: 100,
            fifthDraws: draws, alignmentXPercent: 0, alignmentYPercent: 0,
            usesVolumeButtonOffsets: false, isWindowControl: false, isSecondMotion: true)
    }

    let interlude = FifthInterlude()
    private var observedInterlude = Set<Int32>()

    func interface(
        _ layer: Layer, recipe: ScriptImageRecipe, raster: Raster,
        texture: (String) throws -> CGImage, whitePixel: CGImage?
    ) throws -> PlayerLayer? {
        let ref = layer.resource
        if Self.effectApplies(layer) {
            return try effect(layer, recipe: recipe, raster: raster, whitePixel: whitePixel)
        }
        if ref.sourceSHA256 == Self.interludeSHA {
            let draws = try interludeDraws(layer, recipe: recipe, texture: texture, raster: raster)
            guard let first = draws.first else { return nil }
            if SecondLocalLaunch.checking, let time = layer.motionElapsedTicks,
                observedInterlude.insert(time / 500).inserted
            {
                let count = draws.filter { $0.blend == 5 }.count
                FileHandle.standardError.write(
                    Data("second_interlude time=\(time) draws=\(draws.count) film=\(count)\n".utf8))
            }
            return PlayerLayer(
                id: layer.id, image: first.image, hoverImage: nil, x: layer.x, y: layer.y,
                priority: layer.priority, opacity: layer.opacity, scaleXPercent: 100, scaleYPercent: 100,
                fifthDraws: draws,
                alignmentXPercent: 0, alignmentYPercent: 0, usesVolumeButtonOffsets: false, isWindowControl: false)
        }
        if ref.sourceSHA256 == Self.caution {
            guard layer.selectedMember == 0, let time = layer.motionElapsedTicks, layer.x == 0, layer.y == 0,
                let sprite = recipe.embeddedTexture(ref, slot: 0), sprite.size == CGSize(width: 1280, height: 720)
            else {
                throw ResourceError.rejected("second_caution_binding")
            }
            guard time < 4000 else { return nil }
            let image = try raster(sprite.location)
            return PlayerLayer(
                id: layer.id, image: image, hoverImage: nil, x: 0, y: 0, priority: layer.priority,
                opacity: layer.opacity, scaleXPercent: 100, scaleYPercent: 100, alignmentXPercent: 0,
                alignmentYPercent: 0,
                usesVolumeButtonOffsets: false, isWindowControl: false)
        }
        let title = ref.sourceSHA256 == Self.titleButton
        let portrait = ref.sourceSHA256 == Self.portrait
        if portrait && recipe.isUnusedSecondPortrait(layer) { return nil }
        let disabled = title && layer.researchButtonLocked == true
        let member = disabled ? Int32(6) : (layer.selectedMember ?? 0)
        let time = layer.motionElapsedTicks ?? 0
        let sample = portrait ? time : min(time, ref.sourceSHA256 == Self.dialogFrame ? 250 : 500)
        guard let keys = recipe.motionKeys(ref, selectedMember: member, time: sample),
            let scoped = recipe.scopedTextureKeys(keys.filter { $0.type != 6 })
        else {
            throw ResourceError.rejected("second_interface_timeline")
        }
        guard !scoped.isEmpty else { return nil }
        guard scoped.count == 1, let draw = scoped.first,
            draw.texture.texture_numbers?.first == 0, draw.texture.source_areas?.first == [0, 0, 0, 0],
            let transform = recipe.axisAlignedState(draw.states + [draw.texture]),
            let alpha = recipe.composedOpacity(texture: draw.texture, states: draw.states),
            let modes = recipe.composedRasterModes(texture: draw.texture, states: draw.states),
            modes.blend == 1, let anchor = draw.texture.literalAnchorRatio,
            !layer.unappliedTransform
                || (layer.fractionalScalePercent != nil
                    && layer.unappliedTransformReasons == ["placement_scale_transition"])
        else {
            throw ResourceError.rejected("second_interface_transform")
        }
        let bound = layer.boundTextureLocations[0] ?? layer.boundRasterPreview
        guard let origin = bound ?? recipe.embeddedTexture(ref, slot: 0)?.location, !title || bound != nil else {
            throw ResourceError.rejected("second_interface_texture")
        }
        let image = try raster(origin)
        let sx = Double(layer.fractionalScalePercent?.x ?? Float(layer.scaleXPercent))
        let sy = Double(layer.fractionalScalePercent?.y ?? Float(layer.scaleYPercent))
        var hover: CGImage?
        var mark: CGImage?
        if title && !disabled {
            guard let lit = layer.boundTextureLocations[1], let flower = recipe.embeddedTexture(ref, slot: 2) else {
                throw ResourceError.rejected("second_title_hover")
            }
            hover = try raster(lit)
            mark = try raster(flower.location)
        }
        return PlayerLayer(
            id: layer.id, image: image, hoverImage: hover, x: layer.x, y: layer.y,
            priority: layer.priority, opacity: UInt8(clamping: Int(layer.opacity) * Int(alpha) / 255),
            scaleXPercent: layer.scaleXPercent, scaleYPercent: layer.scaleYPercent,
            motionOffset: CGPoint(x: transform.x * sx / 100, y: transform.y * sy / 100),
            sampledScale: SIMD2(Float(transform.scaleX * sx), Float(transform.scaleY * sy)),
            alignmentXPercent: Int32((anchor.x * 100).rounded()), alignmentYPercent: Int32((anchor.y * 100).rounded()),
            textureFilter: Int32(modes.sampling), usesVolumeButtonOffsets: false, isWindowControl: false,
            isSecondMotion: portrait, secondTitleButton: title, titleHoverMark: mark)
    }

    private var sceneSources: [ScriptLocation: Data] = [:]
    func story(
        _ layer: Layer, recipe: ScriptImageRecipe, machine: ScriptMachine,
        payload: (ScriptLocation) throws -> Data
    ) throws -> PlayerLayer? {
        let bytes: Data
        if let cached = sceneSources[layer.resource] {
            bytes = cached
        } else {
            bytes = try payload(layer.resource)
            if sceneSources.count < 4 { sceneSources[layer.resource] = bytes }
        }
        guard let sample = try recipe.secondPresentation(layer, data: bytes, table: machine.particleRandomTable())
        else { return nil }
        return PlayerLayer(
            id: layer.id, image: try Self.image(sample.pixels), hoverImage: nil,
            x: sample.x, y: sample.y, priority: layer.priority, opacity: 255, scaleXPercent: 100, scaleYPercent: 100,
            alignmentXPercent: 0, alignmentYPercent: 0, usesVolumeButtonOffsets: false, isWindowControl: false,
            isScreenParticleOverlay: sample.screen, isSecondMotion: true)
    }

    private let titleTexturePixels = ScriptImageRecipe.TexturePixelsCache()
    private var titleSceneSample: (id: UInt64, tick: Int32, frame: PlayerLayer?)?
    private var titleScenePayload: (source: ScriptLocation, data: Data)?

    func backdrop(
        _ layer: Layer, elapsed: Int32, recipe: ScriptImageRecipe, machine: ScriptMachine,
        localization chinese: SecondLocalization?, load: (ScriptLocation) throws -> Data
    ) throws -> PlayerLayer? {
        let tick = elapsed / 33
        if let sample = titleSceneSample, sample.id == layer.id, sample.tick == tick { return sample.frame }
        let payload: Data
        if let cached = titleScenePayload, cached.source == layer.resource {
            payload = cached.data
        } else {
            payload = try load(layer.resource)
            titleScenePayload = (layer.resource, payload)
        }
        let canvas = try recipe.secondTitleBackdrop(
            layer, data: payload,
            table: machine.particleRandomTable(), cache: titleTexturePixels, localization: chinese)
        let frame = PlayerLayer(
            id: layer.id, image: try Self.image(canvas), hoverImage: nil,
            x: 0, y: 0, priority: layer.priority, opacity: 255, scaleXPercent: 100, scaleYPercent: 100,
            alignmentXPercent: 0, alignmentYPercent: 0, usesVolumeButtonOffsets: false, isWindowControl: false,
            titleSceneTick: elapsed)
        titleSceneSample = (layer.id, tick, frame)
        return frame
    }

    /// BGRA rows in the same top-down order used by the saved-frame renderer.
    static func image(_ canvas: [[SIMD4<UInt8>]]) throws -> CGImage {
        guard let width = canvas.first?.count, width > 0, width <= 1280, canvas.count <= 720,
            canvas.allSatisfy({ $0.count == width })
        else { throw ResourceError.rejected("second_canvas_size") }
        let stride = width * 4
        var data = Data(capacity: stride * canvas.count)
        for row in canvas { row.withUnsafeBytes { data.append(contentsOf: $0) } }
        guard let provider = CGDataProvider(data: data as CFData),
            let image = CGImage(
                width: width, height: canvas.count, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)],
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else {
            throw ResourceError.rejected("second_canvas_image")
        }
        return image
    }
}
