import CoreGraphics
import Foundation
import MangekyouCore
import MangekyouMedia

/// One cache per session. The host owns the VM, video view and raster cache.
final class FifthLayerRenderer {
    private let fifthEffects = FifthEffectCache()
    private var recordedEffects = Set<String>()
    private var portraitAuditKeys = Set<String>()

    func notePortraitFallback(_ layer: ScriptMachine.StaticImageLayer, member: Int32, tick: Int32) {
        let mark = String(layer.id) + "-" + String(member)
        guard portraitAuditKeys.count < 2048, portraitAuditKeys.insert(mark).inserted else { return }
        FifthRoute.record("portraitState",["id":String(layer.id),"action":member,"time":tick,
            "reason":layer.unappliedTransformReasons,"binding":layer.boundTextureLocations[0]?.rangeSHA256 ?? "",
            "filters":layer.filterOverrides.values.map { Data($0.utf8).sha256Hex },
            "scale":[layer.scaleXPercent,layer.scaleYPercent],"priority":layer.priority])
    }

    func effectLayer(_ effect: FifthEffect, _ layer: ScriptMachine.StaticImageLayer,
                     recipe: ScriptImageRecipe, assets: SafeDirectory, ffmpeg: URL, step: @autoclosure () -> Int,
                     pixel: (Bool) -> CGImage?, texture: (String) throws -> CGImage,
                     raster: (ScriptLocation, String?) throws -> CGImage,
                     bytes: (ScriptLocation) throws -> Data, table: () throws -> Data?) throws -> PlayerLayer? {
        // The bitmap filter belongs to the bound texture. A K05 switch
        // from the neutral action to action 35 retains that binding.
        let filter = effect == .portrait ? try FifthImageFilters.portrait(layer) : nil
        let draws = try fifthEffects.resolve(effect, layer:layer, recipe:recipe, assets:assets, ffmpeg:ffmpeg,
            pixel: pixel, texture: texture, raster: { try raster($0, filter) },
            bytes: bytes, table: table, portraitFilter: filter)
        if let filter, FifthRoute.selected != nil, let binding = layer.boundTextureLocations[0] {
            let signature = "filtered-" + String(layer.id)
            if recordedEffects.insert(signature).inserted {
                FifthRoute.record("filteredAction",["source":binding.sourceSHA256,
                    "descriptor":Data(filter.utf8).sha256Hex,"member":layer.selectedMember ?? -1,
                    "time":layer.motionElapsedTicks ?? -1,"step":step()])
            }
        }
        if FifthRoute.selected != nil, let ticks = layer.motionElapsedTicks {
            let sample = effect == .interlude ? min(10,ticks/500) : 0
            let signature = effect.rawValue + "-" + String(layer.selectedMember ?? -1) + "-" + String(sample)
            if !draws.isEmpty, recordedEffects.insert(signature).inserted {
                FifthRoute.record("effect",["kind":String(describing:effect),"source":effect.rawValue,
                    "member":layer.selectedMember ?? -1,"time":ticks,"draws":draws.count,
                    "step":step(),"rects":draws.prefix(3).map {
                        [$0.rect.minX,$0.rect.minY,$0.rect.width,$0.rect.height] }])
            }
        }
        guard let first = draws.first else { return nil }
        return PlayerLayer(id:layer.id, image:first.image, hoverImage:nil, x:layer.x, y:layer.y,
            priority:layer.priority, opacity:layer.opacity, scaleXPercent:100, scaleYPercent:100, fifthDraws:draws,
            alignmentXPercent:0, alignmentYPercent:0, usesVolumeButtonOffsets:false, isWindowControl:false)
    }

    static let portraitDigest =
        "52d65f9113d5c32e62800398ffcda3a3046a248e9c6098fa5cb583dfc86fdc11"

    // Original V11 slots keep the unused portrait objects allocated. Their
    // 444 × 379 sample texture is absent from the corresponding backgrounds,
    // including slots with several idle objects over a real bound character.
    static func isUnboundPortrait(_ layer: ScriptMachine.StaticImageLayer, recipe: ScriptImageRecipe) -> Bool {
        guard layer.resource.sourceSHA256 == Self.portraitDigest,
              layer.resource.rangeSHA256 == Self.portraitDigest, layer.selectedMember == 0,
              layer.boundTextureLocations.isEmpty, layer.boundRasterPreview == nil,
              layer.resource.byteOffset == 0, layer.resource.byteLength == 34_183,
              let sample = recipe.embeddedTexture(layer.resource,slot:0) else { return false }
        return sample.location.rangeSHA256 == "1dcb770069825256418412db3817754705a51bd23f44c97809adacb7705d793d" &&
            sample.size == CGSize(width:444,height:379) && sample.hasZeroAnchorOffset
    }

    func interfaceLayer(_ layer: ScriptMachine.StaticImageLayer, recipe: ScriptImageRecipe,
                        titleFrame: () throws -> PlayerLayer?, texture: (String) throws -> CGImage,
                        raster: (ScriptLocation, String?) throws -> CGImage) throws -> PlayerLayer? {
        let source = layer.resource
        var x: Int32 = 0, y: Int32 = 0
        var alpha = Int(layer.opacity)
        var hover: CGImage?
        var disabled = false
        let image: CGImage
        switch source.sourceSHA256 {
        case FifthTitleScene.background:
            return try titleFrame()
        case Self.portraitDigest:
            guard let action = layer.selectedMember, let clock = layer.motionElapsedTicks else { return nil }
            #if TITLE05_DESKTOP
            let sampled = recipe.fifthMotionKeys(source, member:action, ticks:clock)
            #else
            let sampled = recipe.motionKeys(source, selectedMember:action, time:clock)
            #endif
            guard let keys = sampled, let entries = recipe.scopedTextureKeys(keys), entries.count == 1,
                  let entry = entries.first, entry.texture.texture_numbers?.first == 0,
                  entry.texture.literalAnchorRatio?.x == 0.5, entry.texture.literalAnchorRatio?.y == 1,
                  entry.texture.source_areas?.first == [0, 0, 0, 0],
                  let transform = recipe.axisAlignedState(entry.states + [entry.texture]),
                  let opacity = recipe.composedOpacity(texture: entry.texture, states: entry.states),
                  let modes = recipe.composedRasterModes(texture: entry.texture, states: entry.states),
                  modes.blend == 1,
                  !layer.unappliedTransform || (layer.fractionalScalePercent != nil &&
                    layer.unappliedTransformReasons == ["placement_scale_transition"]) else { return nil }
            guard let ref = layer.boundTextureLocations[0] ?? layer.boundRasterPreview else { return nil }
            let filter = try FifthImageFilters.portrait(layer)
            image = try raster(ref, filter)
            let sx = layer.fractionalScalePercent.map { Double($0.x) } ?? Double(layer.scaleXPercent)
            let sy = layer.fractionalScalePercent.map { Double($0.y) } ?? Double(layer.scaleYPercent)
            guard let scaleX = Int32(exactly: (sx * transform.scaleX).rounded()),
                  let scaleY = Int32(exactly: (sy * transform.scaleY).rounded()) else { return nil }
            return PlayerLayer(id: layer.id, image: image, hoverImage: nil, x: layer.x, y: layer.y,
                priority: layer.priority, opacity: UInt8(clamping: (alpha * Int(opacity) + 127) / 255),
                scaleXPercent: scaleX, scaleYPercent: scaleY,
                motionOffset: CGPoint(x: transform.x * sx / 100, y: transform.y * sy / 100),
                sampledScale: SIMD2(Float(sx * transform.scaleX), Float(sy * transform.scaleY)), isSampledPortrait: true,
                alignmentXPercent: 50, alignmentYPercent: 100, textureFilter: Int32(modes.sampling),
                usesVolumeButtonOffsets: false, isWindowControl: false)
        case "b1a61b289885d5ccb9d64ea6174adec53a0afddf2d317d87751b4fdbd9057d23":
            image = try texture("仕切り線.png")
            x = 50
            y = 50
            alpha = (alpha * 63 + 127) / 255
        case FifthTitleScene.dialog:
            image = try texture("確認_フレーム.png")
            x = 50
            y = 50
        case FifthTitleScene.caution:
            image = try texture("警告文.png")
        case FifthTitleScene.frame:
            image = try texture("frame.png")
            alpha = alpha * 102 / 255
        case FifthTitleScene.button, FifthTitleScene.quit:
            let quit = source.sourceSHA256 == FifthTitleScene.quit
            x = quit ? 50 : 0
            y = 50
            disabled = layer.researchButtonLocked == true
            if let idle = layer.boundTextureLocations[0] {
                image = try raster(idle, nil)
            } else {
                image = try texture(quit ? "quit_off.png" : "album_off.png")
            }
            if disabled {
                hover = nil
            } else if let active = layer.boundTextureLocations[1] {
                hover = try raster(active, nil)
            } else {
                hover = try texture(quit ? "quit_on.png" : "album_on.png")
            }
        default:
            return nil
        }
        return PlayerLayer(id: layer.id, image: image, hoverImage: hover, x: layer.x, y: layer.y,
            priority: layer.priority, opacity: UInt8(clamping: alpha), scaleXPercent: layer.scaleXPercent,
            scaleYPercent: layer.scaleYPercent, alignmentXPercent: x, alignmentYPercent: y,
            textureFilter: layer.textureFilter, usesVolumeButtonOffsets: false, isWindowControl: false,
            isLockedTitleLabel: disabled)
    }

    static let windowControl = "b5fc319a125f6b956448c68b9ed0c9bdcc9e6c36a921e99dc761940413f8e5b8"
    private static let upperControl = "8b6f871a0a54047558bd8c4c3d8da41c3bffe4acd71823a33763ab95080c7b4e"

    static func isDialogControl(_ digest: String) -> Bool {
        digest == windowControl || digest == upperControl ||
            digest == FifthTitleScene.option || digest == FifthTitleScene.saveFooter ||
            digest == FifthTitleScene.extraControl || digest == FifthTitleScene.trackPage ||
            digest == FifthTitleScene.yes || digest == FifthTitleScene.no
    }

    static func dialogTexture(_ layer: ScriptMachine.StaticImageLayer, recipe: ScriptImageRecipe) -> ScriptLocation? {
        let selected = layer.researchButtonChecked == true && layer.researchButtonLocked != true
        let slot: Int32 = selected ? 1 : 0
        return layer.boundTextureLocations[slot] ?? recipe.embeddedTexture(layer.resource, slot: slot)?.location
    }

    static func shouldOmit(_ layer: ScriptMachine.StaticImageLayer, recipe: ScriptImageRecipe,
                           moviePrepared: Bool, machine: ScriptMachine,
                           messages: [ScriptMachine.MessageTextLayer], textEffect: Bool) -> Bool {
        // Only the movie object owned by the prepared video view bypasses raster decoding.
        if moviePrepared, layer.isTheoraResource,
           let request = machine.moviePlaybackRequest, layer.resource == request.resource {
            let owners = machine.theoraObjectSnapshots.filter {
                $0.enabled && $0.sourceFile == request.resource.sourceFile && $0.placement == request.placement
            }
            if owners.count == 1, owners[0].id == layer.id { return true }
        }
        // The unbound V11 text, portrait and choice objects contain sample images.
        if textEffect, layer.priority == 1109,
           layer.boundTextureLocations.isEmpty, layer.boundRasterPreview == nil,
           !messages.contains(where: { $0.id == layer.id && $0.isVisible }) { return true }
        if isUnboundPortrait(layer, recipe: recipe) { return true }
        return FifthChoiceMotion(layer) != nil && recipe.embeddedTexture(layer.resource, slot: 0)?.location.rangeSHA256 ==
            "61ae34b4f81013fb72105d737736d5326b5a29848df4e2690be17f8e4d7b00c5"
    }
}
