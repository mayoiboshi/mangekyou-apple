import CoreGraphics
import Foundation
import MangekyouCore
import MangekyouMedia

/// One cache per first-title session. The host supplies validated rasters and
/// text surfaces for both the live window and its off-screen refreshes.
final class FirstLayerRenderer {
    private var trackCaptions: [UInt64: (text: String, image: CGImage)] = [:]
    private var intro: FirstTitleIntro?
    private var lastFrame: (tick: Int32, image: CGImage)?

    func leaveMusicPage() {
        if !trackCaptions.isEmpty { trackCaptions.removeAll() }
    }

    func portrait(_ layer: ScriptMachine.StaticImageLayer, recipe: ScriptImageRecipe,
                  raster: (ScriptLocation) throws -> CGImage) throws -> PlayerLayer? {
        guard !layer.clearedBoundTextureSlots.contains(0),
              let reference = layer.boundTextureLocations[0] ?? layer.boundRasterPreview else { return nil }
        guard let member = layer.selectedMember, let ticks = layer.motionElapsedTicks,
              let keys = recipe.motionKeys(layer.resource, selectedMember: member, time: ticks),
              keys.count <= 1 else { throw ResourceError.rejected("first_portrait_motion") }
        guard let key = keys.first, key.type != 0 else { return nil }
        guard key.type == 4, key.texture_numbers?.first == 0,
              key.literalAnchorRatio.map({ $0.x == 0.5 && $0.y == 1 }) == true,
              let transform = recipe.axisAlignedState([key]),
              let alpha = recipe.composedOpacity(texture:key,states:[]),
              let modes = recipe.composedRasterModes(texture:key,states:[]), modes.blend == 1,
              !layer.unappliedTransform || (layer.fractionalScalePercent != nil &&
                layer.unappliedTransformReasons == ["placement_scale_transition"])
        else { throw ResourceError.rejected("first_portrait_transform:" + layer.unappliedTransformReasons.joined(separator:",")) }
        let image = try raster(reference)
        let sx = layer.fractionalScalePercent.map { Double($0.x) } ?? Double(layer.scaleXPercent)
        let sy = layer.fractionalScalePercent.map { Double($0.y) } ?? Double(layer.scaleYPercent)
        return PlayerLayer(id:layer.id, image:image, hoverImage:nil, x:layer.x, y:layer.y,
            priority:layer.priority, opacity:UInt8((Int(layer.opacity)*Int(alpha)+127)/255),
            scaleXPercent:layer.scaleXPercent, scaleYPercent:layer.scaleYPercent,
            motionOffset:CGPoint(x:transform.x*sx/100,y:transform.y*sy/100),
            sampledScale:SIMD2(Float(sx*transform.scaleX),Float(sy*transform.scaleY)), isSampledPortrait:true,
            alignmentXPercent:50, alignmentYPercent:100, textureFilter:Int32(modes.sampling),
            usesVolumeButtonOffsets:false, isWindowControl:false)
    }

    // The 01 player uses the original layered assets. A non-drawing
    // controller or an explicitly cleared slot must not show its sample CG.
    func render(_ layer: ScriptMachine.StaticImageLayer, surface: FirstTitleSurface, recipe: ScriptImageRecipe,
                machine: ScriptMachine, accelerated: Bool, raster: (ScriptLocation) throws -> CGImage,
                payload: (ScriptLocation) throws -> Data,
                labelSurface: ((layer: ScriptMachine.MessageTextLayer, leadingVerticalOffset: Int32), Int) throws -> CGContext,
                whitePixel: @autoclosure () -> CGImage?) throws -> PlayerLayer? {
        let source = layer.resource
        let member = layer.selectedMember ?? 0
        let ticks = max(0, layer.motionElapsedTicks ?? 0)
        func texture(_ slot: Int32) throws -> CGImage {
            if let bound = layer.boundTextureLocations[slot] {
                return try raster(bound)
            }
            guard let ref = recipe.embeddedTexture(source, slot: slot) else {
                throw ResourceError.rejected("first_texture_slot_missing")
            }
            return try raster(ref.location)
        }
        func still(_ image: CGImage, x: Int32, y: Int32, anchor: (Int32,Int32) = (0,0),
                   hover: CGImage? = nil, opacity: UInt8? = nil) -> PlayerLayer {
            PlayerLayer(id: layer.id, image: image, hoverImage: hover, x: x, y: y,
                priority: layer.priority, opacity: opacity ?? layer.opacity, scaleXPercent: layer.scaleXPercent,
                scaleYPercent: layer.scaleYPercent, alignmentXPercent: anchor.0, alignmentYPercent: anchor.1,
                textureFilter: layer.textureFilter, usesVolumeButtonOffsets: false,
                isWindowControl: [.window, .button, .face, .cursor, .upperBar].contains(surface))
        }
        switch surface {
        case .slotPage, .slotDelete:
            // Both layouts position the type-4 bitmap and type-6 hit area
            // around the same center. The transparent bitmap margins are not clickable.
            let page = surface == .slotPage
            if page {
                guard let index = machine.loadPageIndex(layer.id), (0..<15).contains(index),
                      layer.boundTextureLocations[0] != nil, layer.boundTextureLocations[1] != nil else {
                    throw ResourceError.rejected("first_slot_page_binding")
                }
            }
            // Page numbers share a container but each has its own pair of
            // bound images. Resolve them before the generic button raster cache.
            let checked = page && layer.researchButtonChecked == true
            let normal = try texture(0), active = try texture(1)
            var result = still(checked ? active : normal, x: layer.x, y: layer.y, anchor: (50, 50),
                               hover: checked || layer.researchButtonLocked == true ? nil : active)
            result.firstHitSize = page ? CGSize(width: 28, height: 36) : CGSize(width: 30, height: 30)
            return result
        case .albumBack:
            return still(try texture(0), x: layer.x, y: layer.y, anchor: (50, 50), hover: try texture(1))
        case .albumCounter:
            // *MesSurface is filled by the current script's message renderer.
            return nil
        case .albumView:
            guard layer.boundTextureLocations[0] != nil else { throw ResourceError.rejected("first_view_icon") }
            return still(try texture(0), x: layer.x, y: layer.y, anchor: (50, 50),
                         hover: try texture(0), opacity: UInt8((Int(layer.opacity) * 95 + 127) / 255))
        case .albumThumb, .memoryThumb:
            // Always use the image selected by the guest. Its locked state
            // selects the unearned thumbnail and cannot be overridden here.
            let image = try texture(0), frame = try texture(1), focus = try texture(2)
            let cg = surface == .albumThumb
            let canSelect = layer.researchButtonLocked == false
            var result = still(image, x: layer.x, y: layer.y, hover: canSelect ? image : nil)
            result.firstHitSize = cg ? CGSize(width:160,height:90) : CGSize(width:206,height:116)
            result.firstThumbnail = (frame,focus, cg ? CGPoint(x:-7,y:-19) : CGPoint(x:-9,y:-22),
                                     cg ? .zero : CGPoint(x:-1,y:-6))
            return result
        case .soundBack:
            return still(try texture(0), x: layer.x, y: layer.y,
                         opacity: UInt8((Int(layer.opacity) * 127 + 127) / 255))
        case .soundPlay:
            let active = layer.researchButtonChecked == true
            return still(try texture(active ? 2 : 0), x: layer.x, y: layer.y,
                         anchor:(50,50), hover:try texture(active ? 3 : 1))
        case .soundTrack:
            let locked = layer.researchButtonLocked != false
            let slot: Int32 = locked ? 2 : (layer.researchButtonChecked == true ? 1 : 0)
            var line = still(try texture(slot), x: layer.x, y: layer.y, anchor:(50,50),
                             hover: locked ? nil : try texture(1))
            if !locked, let label = machine.researchButtonTextLayer(layer.id), !label.layer.text.isEmpty {
                // Only the button background changes during playback. Avoid
                // rasterizing the same sixteen labels on every seek sample.
                let name = label.layer.text
                if let saved = trackCaptions[layer.id], saved.text == name {
                    line.firstCaption = saved.image
                } else {
                    let context = try labelSurface(label, 298)
                    let caption = try trackInk(context)
                    trackCaptions[layer.id] = (name, caption)
                    line.firstCaption = caption
                }
            }
            return line
        case .logLine:
            return still(try texture(0), x: layer.x, y: layer.y, anchor: (50, 50))
        case .logBack, .logVoice:
            return still(try texture(0), x: layer.x, y: layer.y, anchor: (50, 50), hover: try texture(1))
        case .settingButtonLarge, .settingButtonMedium:
            if source.sourceFile == "data7.pack/script/replaymode/button_l.b" {
                return still(try texture(0), x: layer.x, y: layer.y, anchor:(50,50), hover:try texture(1))
            }
            guard layer.boundTextureLocations[0] != nil, layer.boundTextureLocations[1] != nil,
                  let checked = layer.researchButtonChecked else {
                throw ResourceError.rejected("first_settings_button_binding")
            }
            let on = try texture(1)
            return still(checked ? on : try texture(0), x: layer.x, y: layer.y,
                         anchor: (50, 50), hover: on)
        case .titleButton:
            // Display the selected page's own pair. The menu changes pages
            // after 500 ms, while the type-6 hit key first appears at 750 ms.
            guard layer.boundTextureLocations[0] != nil, layer.boundTextureLocations[1] != nil else {
                throw ResourceError.rejected("first_title_label_binding")
            }
            let normal = try texture(0), hover = try texture(1)
            // The accelerated menu probe has no idle display timer. At the
            // input boundary use the entrance endpoint for presentation only.
            let labelTime = accelerated && member == 0 && machine.phase == .waitingForEvent
                ? max(ticks, 750) : ticks
            let locked = member == 6
            var result = still(normal, x: layer.x, y: layer.y, anchor: (50, 50),
                               hover: locked ? nil : hover)
            result.firstTimed = true
            result.firstTitleHit = true
            result.firstTitleEntering = locked || member == 1 || (member == 0 && labelTime < 750)
            if member == 0 || member == 1 || locked {
                let end: Int32 = member == 0 ? 750 : 500
                if member == 1 && labelTime >= end { return nil }
                guard let key = recipe.motionKeys(source, selectedMember: member, time: min(labelTime, end))?
                        .first(where: { $0.type == 4 }),
                      let alpha = recipe.composedOpacity(texture: key, states: []) else {
                    throw ResourceError.rejected("first_title_label_motion")
                }
                let t = Float(min(labelTime, end)) / Float(end)
                let scale: SIMD2<Float>
                switch member {
                case 0:
                    let rest = pow(1 - t, 2.4)
                    scale = SIMD2(100 + 300 * rest, 100 - 100 * rest)
                case 1:
                    scale = SIMD2(100 + 60 * pow(t, 2.4), 100)
                default:
                    scale = SIMD2(100 + 60 * pow(1 - t, 1.7), 100)
                }
                result.sampledScale = scale
                result.opacity = UInt8((Int(layer.opacity) * Int(alpha) + 127) / 255)
            }
            return result
        case .shake, .shakeShort, .shakeLong:
            // The controller brackets an inactive sample bitmap with state
            // stack commands. Do not composite the embedded test texture.
            guard recipe.motionLayerFlags(source, selectedMember: member) == [1, 0, 1],
                  let keys = recipe.motionKeys(source, selectedMember: member, time: ticks),
                  let active = recipe.scopedTextureKeys(keys), active.isEmpty else {
                throw ResourceError.rejected("first_shake_draw_state")
            }
            return nil
        case .speedLines:
            // The literal loop runs from the first key at 6 ms to 150 ms.
            let time = ticks < 150 ? ticks : 6 + (ticks - 150) % 144
            guard let keys = recipe.motionKeys(source, selectedMember: member, time: time) else {
                throw ResourceError.rejected("first_lines_motion")
            }
            guard let key = keys.first else { return nil }
            guard key.type == 9, key.texture_numbers == [0, 1],
                  let transfer = key.sampledDualTransferValue.flatMap(UInt8.init(exactly:)),
                  let alpha = recipe.composedOpacity(texture: key, states: []) else {
                throw ResourceError.rejected("first_lines_binding")
            }
            let a = try texture(0), b = try texture(1)
            guard a.width == 1280, a.height == 720, a.width == b.width, a.height == b.height else {
                throw ResourceError.rejected("first_lines_geometry")
            }
            var result = still(a, x: layer.x, y: layer.y, anchor: (50, 50),
                               opacity: UInt8((Int(layer.opacity) * Int(alpha) + 127) / 255))
            result.firstCrossfade = (b, transfer)
            result.firstTimed = true
            return result
        case .selectButton:
            var result = still(try texture(0), x:layer.x, y:layer.y, anchor:(50,50), hover:try texture(1))
            result.firstSelection = true
            return result
        case .selectBack:
            let image = try texture(0)
            var result = still(image, x:layer.x, y:layer.y, anchor:(50,50))
            if let key = recipe.motionKeys(source, selectedMember: member, time: ticks)?.first,
               let transform = recipe.axisAlignedState([key]) {
                result.sampledScale = SIMD2(Float(transform.scaleX*100),Float(transform.scaleY*100))
            }
            return result
        case .logo:
            guard let key = recipe.motionKeys(source, selectedMember:member, time:ticks)?.first,
                  key.type == 9, key.texture_numbers == [0,0],
                  let alpha = recipe.composedOpacity(texture:key,states:[]) else { return nil }
            return still(try texture(0),x:layer.x,y:layer.y,opacity:UInt8((Int(layer.opacity)*Int(alpha)+127)/255))
        case .newSave:
            return still(try texture(0), x:layer.x, y:layer.y)
        case .cursor:
            var marker = still(try texture(1), x:layer.x, y:layer.y, anchor:(50,50))
            marker.isDialogueCursor = true
            return marker
        case .petals:
            let values = try FirstTitlePetals(source: source, ticks: ticks, recipe: recipe,
                                              first: texture(1), second: texture(2))
            var result = still(try texture(1), x: 0, y: 0)
            result.firstPetals = values
            return result
        case .intro:
            if ticks >= 5000 { return still(try texture(1), x: 0, y: 0) }
            if intro == nil {
                intro = try FirstTitleIntro(recipe: recipe, source: source, container: payload(source))
            }
            let tick = min(116, ticks * 24 / 1000)
            if let cached = lastFrame, cached.tick == tick { return still(cached.image, x: 0, y: 0) }
            guard let intro else { throw ResourceError.rejected("first_intro_unavailable") }
            let image = try ResourceImage.decode(intro.jpeg(at: ticks)).image
            lastFrame = (tick, image)
            return still(image, x: 0, y: 0)
        case .illustration:
            return still(try texture(0), x: 0, y: 0)
        case .dialogSurface:
            // The text renderer owns this script-provided message surface.
            return nil
        case .dialogFrame:
            return still(try texture(0), x:layer.x, y:layer.y, anchor:(50,50))
        case .yes, .no:
            return still(try texture(0), x:layer.x, y:layer.y, anchor:(50,50), hover:try texture(1))
        case .controller, .dialogController, .saveController, .selectController:
            // The only raster layer in the window controller is disabled.
            return nil
        case .face:
            guard !layer.clearedBoundTextureSlots.contains(0), layer.boundTextureLocations[0] != nil else { return nil }
            return still(try texture(0), x: layer.x, y: layer.y, anchor: (50,100))
        case .window:
            let alpha = machine.configurationMessageAlpha ?? 255
            return still(try texture(0), x: layer.x, y: layer.y, anchor: (0,100),
                         opacity: UInt8(clamping: (Int(layer.opacity) * Int(alpha) + 127) / 255))
        case .upperBar:
            var result = still(try texture(0), x: layer.x, y: layer.y)
            result.isUpperDialogueMenu = true
            return result
        case .button:
            guard let bound = layer.boundTextureLocations[0], layer.boundTextureLocations[1] != nil else {
                throw ResourceError.rejected("first_window_button_unbound")
            }
            let skip = bound.sourceFile.hasSuffix("/スキップ_off.png")
            let active = (skip && machine.liveDialogueSkipIsActive) ||
                (bound.sourceFile.hasSuffix("/オートプレイ_off.png") && machine.isDialogueAutoActive)
            var button = still(try texture(active ? 1 : 0), x: layer.x, y: layer.y,
                               anchor:(50,50), hover:try texture(1))
            button.isFastForwardButton = skip
            return button
        case .flash:
            let keys = recipe.motionKeys(source, selectedMember: member, time: ticks) ?? []
            guard let key = keys.first(where: { $0.type == 1 }),
                  let flash = recipe.topLeftWhiteFlashPreview(key, container: source),
                  let white = whitePixel() else { return nil }
            var result = still(white, x: layer.x, y: layer.y, opacity: flash.alpha)
            result.scaleXPercent = Int32(flash.size.x * 100)
            result.scaleYPercent = Int32(flash.size.y * 100)
            result.isWhiteFlash = true
            result.isAdditiveFlash = flash.additive
            return result
        case .zoomInAlt, .zoomOutAlt:
            // Both pinned tracks have a 1000 ms linear segment. The variable
            // endpoint indexes exv[0...4] for geometry, raw alpha 0x105
            // selects exv[5]. Read the live script bindings, never defaults
            // from another scene or the embedded preview.
            let entering = surface == .zoomInAlt
            let endpoint: Int32 = entering ? 0 : 1_000
            let values = layer.extendedMotionValues
            guard member == 0,
                  let key = recipe.motionKeys(source, selectedMember: member, time: endpoint)?.first,
                  key.type == 4, key.texture_numbers?.first == 0,
                  let fields = key.transform_fields,
                  ["0x84","0x88","0x90","0x94","0xa4"].enumerated().allSatisfy({
                      fields[$0.element] == 0x10000000 + Int32($0.offset)
                  }), key.literal_opacity_input == nil, !layer.clearedBoundTextureSlots.contains(0),
                  let x = values[0], let y = values[1], let sx = values[2], let sy = values[3],
                  values[4] == 0, let opacity = values[5], (0...255).contains(opacity),
                  (-32768...32767).contains(x), (-32768...32767).contains(y),
                  (1...400).contains(sx), (1...400).contains(sy) else {
                throw ResourceError.rejected("first_zoom_arguments")
            }
            let image = try texture(0)
            let t = CGFloat(min(1_000, ticks)) / 1_000
            let p = entering ? 1 - t : t
            func sample(_ plain: CGFloat, _ extended: Int32) -> CGFloat {
                plain + (CGFloat(extended) - plain) * p
            }
            let w = CGFloat(image.width) * sample(100, sx) / 100
            let h = CGFloat(image.height) * sample(100, sy) / 100
            let bounds = CGRect(x: CGFloat(layer.x) + sample(640, x) - w / 2,
                                y: CGFloat(layer.y) + sample(360, y) - h / 2, width: w, height: h)
            var result = still(image, x: layer.x, y: layer.y)
            result.dialogueFrameTextures = [.init(image: image, bounds: bounds,
                alpha: UInt8(clamping: Int(sample(255, opacity).rounded())))]
            result.firstTimed = true
            return result
        case .caution, .wander, .eyeCatch, .zoomOut, .zoomIn:
            break
        }
        guard let keys = recipe.motionKeys(source, selectedMember: member, time: ticks) else {
            throw ResourceError.rejected("first_motion_sample_unavailable")
        }
        var textures: [DialogueFrameTexture] = []
        let origin = CGAffineTransform(translationX: CGFloat(layer.x), y: CGFloat(layer.y))
        for key in keys where key.type == 4 {
            guard let slot = key.texture_numbers?.first, !layer.clearedBoundTextureSlots.contains(slot) else { continue }
            if surface == .eyeCatch && (1...2).contains(slot) { continue } // 3D tracks are drawn together below.
            guard let alpha = recipe.composedOpacity(texture: key, states: []) else {
                throw ResourceError.rejected("first_texture_opacity_unavailable")
            }
            guard alpha > 0 else { continue }
            let image = try texture(slot)
            let size = CGSize(width: image.width, height: image.height)
            let rotated = surface == .zoomIn && key.offset == 210
            let rectangle = rotated
                ? recipe.firstZoomRectangle(key, source: source, size: size, host: origin)
                : recipe.fullTextureRectangle(key, size: size, host: origin)
            guard let rectangle else { throw ResourceError.rejected("first_texture_rectangle_unavailable") }
            textures.append(.init(image: image, bounds: rectangle, alpha: alpha,
                                  rotation: rotated ? key.sampledRotationZ ?? 0 : 0,
                                  beforePetals: surface == .eyeCatch && slot == 0))
        }
        guard let image = textures.first?.image else { return nil }
        var result = still(image, x: layer.x, y: layer.y)
        if surface == .eyeCatch {
            result.firstPetals = try FirstTitlePetals(source: source, ticks: ticks, recipe: recipe,
                                                       first: texture(1), second: texture(2))
        }
        result.firstTimed = surface.sampleDuration != nil
        result.dialogueFrameTextures = textures
        return result
    }

    private func trackInk(_ context: CGContext) throws -> CGImage {
        // The script's text buffer has asymmetric line padding. Centre the
        // visible rows, preserving the authored left inset and track bounds.
        guard let image = context.makeImage(), let data = context.data else {
            throw ResourceError.rejected("first_track_surface")
        }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        func hasInk(_ y: Int) -> Bool {
            let row = bytes.advanced(by: context.bytesPerRow * y)
            return (0..<context.width).contains { row[$0 * 4 + 3] != 0 }
        }
        let rows = 0..<context.height
        guard let top = rows.first(where: hasInk), let bottom = rows.last(where: hasInk),
              let ink = image.cropping(to: CGRect(x: 0, y: top, width: image.width, height: bottom - top + 1))
        else { throw ResourceError.rejected("first_track_label_empty") }
        return ink
    }
}
