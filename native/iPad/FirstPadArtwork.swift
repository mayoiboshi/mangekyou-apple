import CoreGraphics
import CoreText
import Foundation
import MangekyouCore
import MangekyouMedia

/// Render the live text attached to a music-room button. The common layer
/// renderer trims the visible rows and places them in the original texture.
func padCaption(_ label: (layer: ScriptMachine.MessageTextLayer, leadingVerticalOffset: Int32),
                width: Int) throws -> CGContext {
    guard let g = CGContext(data: nil, width: width, height: 64, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw ResourceError.rejected("ipad_caption_context") }
    let string = NSMutableAttributedString()
    for run in label.layer.runs {
        let size = min(28, max(10, CGFloat(run.height)))
        let f = CTFontCreateWithName("HiraginoSans-W4" as CFString, size, nil)
        let value = run.colorARGB
        let c = CGColor(red: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255,
                        blue: CGFloat(value & 255) / 255, alpha: 1)
        string.append(NSAttributedString(string: run.text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): f,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): c
        ]))
    }
    let line = CTLineCreateWithAttributedString(string)
    let length = CTLineGetTypographicBounds(line, nil, nil, nil)
    g.scaleBy(x: min(1, CGFloat(width - 5) / max(1, length)), y: 1)
    g.textPosition = CGPoint(x: 2, y: 21)
    CTLineDraw(line, g)
    return g
}

extension FirstPadRuntime {
    func specialLayer(_ layer: ScriptMachine.StaticImageLayer) throws -> PlayerLayer? {
        let ref = layer.resource
        let sha = ref.sourceSHA256
        func place(_ image: CGImage, alpha: UInt8) -> PlayerLayer {
            PlayerLayer(id: layer.id, image: image, hoverImage: nil, x: layer.x, y: layer.y,
                priority: layer.priority, opacity: alpha, scaleXPercent: 100, scaleYPercent: 100,
                alignmentXPercent: 0, alignmentYPercent: 0, usesVolumeButtonOffsets: false, isWindowControl: false)
        }
        let shade = sha == "19e2101c218c9be4f0b459d8b58ff5acb38a0151a66c2bced8de3304bdc6f6f6"
        if shade || FirstTitleSurface.isBackdrop(ref) {
            guard let key = recipe.motionKeys(ref, selectedMember: layer.selectedMember ?? 0,
                                             time: layer.motionElapsedTicks ?? 0)?.first,
                  key.type == 1, let alpha = recipe.composedOpacity(texture: key, states: []),
                  let black = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { throw ResourceError.rejected("ipad_dialog_backdrop") }
            black.setFillColor(gray: 0, alpha: 1)
            black.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard let pixel = black.makeImage() else { throw ResourceError.rejected("ipad_black_pixel") }
            var result = place(pixel, alpha: UInt8((Int(alpha) * Int(layer.opacity) + 127) / 255))
            result.scaleXPercent = 128000
            result.scaleYPercent = 72000
            return result
        }
        if sha == ScriptMachine.firstConfigurationOpacityPreview || sha == ScriptMachine.firstConfigurationFontPreview {
            guard let keys = recipe.motionKeys(ref, selectedMember: layer.selectedMember ?? 0,
                                               time: layer.motionElapsedTicks ?? 0),
                  let entries = recipe.scopedTextureKeys(keys) else {
                throw ResourceError.rejected("ipad_config_preview")
            }
            let host = CGAffineTransform(translationX: CGFloat(layer.x), y: CGFloat(layer.y))
            var textures: [DialogueFrameTexture] = []
            let ordered = entries.enumerated().sorted {
                ($0.element.texture.transform_fields?["0xa8"] ?? 0, $0.offset) <
                    ($1.element.texture.transform_fields?["0xa8"] ?? 0, $1.offset)
            }
            for entry in ordered.map(\.element) {
                let key = entry.texture
                guard entry.states.isEmpty, let slot = key.texture_numbers?.first,
                      let tex = recipe.embeddedTexture(ref, slot: slot),
                      let alpha = recipe.composedOpacity(texture: key, states: []) else {
                    throw ResourceError.rejected("ipad_config_texture")
                }
                if tex.name.hasPrefix("*MesSurface") { continue }
                let mask = tex.name == "*MesAlpha.png"
                let image = try raster(layer.boundTextureLocations[slot] ?? tex.location)
                guard let box = recipe.fullTextureRectangle(key, size: CGSize(width: image.width, height: image.height),
                                                            host: host) else {
                    throw ResourceError.rejected("ipad_config_bounds")
                }
                textures.append(.init(image: image, bounds: box.integral,
                                      alpha: mask ? vm.configurationMessageAlpha ?? alpha : alpha,
                                      firstSettingsMask: mask))
            }
            guard let first = textures.first else { throw ResourceError.rejected("ipad_preview_empty") }
            var result = place(first.image, alpha: layer.opacity)
            result.dialogueFrameTextures = textures
            return result
        }
        return nil
    }

    private func texture(_ source: ScriptLocation, _ slot: Int32) throws -> CGImage {
        guard let image = recipe.embeddedTexture(source, slot: slot) else {
            throw ResourceError.rejected("ipad_menu_art")
        }
        return try raster(image.location)
    }

    private func barLayer(_ id: UInt64, _ image: CGImage, _ x: Int32, _ y: Int32, _ z: Int32) -> PlayerLayer {
        PlayerLayer(id: id, image: image, hoverImage: nil, x: x, y: y, priority: z, opacity: 255,
                    scaleXPercent: 100, scaleYPercent: 100, alignmentXPercent: 0, alignmentYPercent: 0,
                    usesVolumeButtonOffsets: false, isWindowControl: false)
    }

    func appendBars(_ output: inout FirstPadFrame) throws {
        for bar in vm.soundmodeBarControls {
            let layers: [PlayerLayer]
            if bar.knob != nil {
                layers = try renderer.configurationSlider(bar, recipe: recipe, raster: raster)
            } else if let progress = bar.progress, output.page == .music {
                let seek = bar.callbackName == "@@!seek"
                var rail = try barLayer(bar.handle, texture(bar.track, 0), bar.origin.x + (seek ? 0 : -6),
                                       bar.origin.y + (seek ? -6 : -8), bar.priority)
                var fill = try barLayer(UInt64.max / 2 + bar.handle, texture(progress, 0),
                                       bar.origin.x + (seek ? 0 : 2), bar.origin.y + (seek ? 2 : 0), bar.priority + 1)
                try renderer.musicSlider(bar, recipe: recipe, frame: &rail, fill: &fill)
                layers = [rail, fill]
            } else { continue }
            output.layers += layers
            if !output.confirmation, let slider = layers.first?.firstSlider {
                output.sliders.append(slider)
                output.sliderNames[slider.handle] = String(bar.callbackName.dropFirst(3))
            }
        }
        if let bar = vm.dialogueLogScrollbar {
            var rail = try barLayer(PlayerLayer.logScrollbarTrackID, texture(bar.track, 0),
                                   bar.x - 8, bar.y - 6, bar.priority)
            let x = bar.x + (ScriptMachine.DialogueLogScrollbar.trackWidth - ScriptMachine.DialogueLogScrollbar.knobWidth) / 2
            var knob = try barLayer(PlayerLayer.logScrollbarThumbID, texture(bar.knob, 0), x - 4,
                                   bar.y + bar.knobOffset - 9, bar.priority + 10)
            try renderer.logSlider(bar, recipe: recipe, frame: &rail, thumb: &knob, active: texture(bar.knob, 1))
            output.layers += [rail, knob]
            if !output.confirmation { output.logBar = bar }
        }
    }

    // The game delegates these two windows to the OS on desktop. Reuse
    // the title's answer frame and textures for their touch counterparts.
    func hostDialog(_ kind: PadHostDialog.Kind, text: String) throws -> PadHostDialog {
        guard var repository = vm.repositoryForPreparation else { throw ResourceError.rejected("ipad_no_artwork") }
        func art(_ name: String, _ expected: FirstTitleSurface) throws -> CGImage {
            let (source, data) = try repository.readResource("library/dialog/" + name, byteLimit: 2 * 1024 * 1024)
            guard source.sourceSHA256 == expected.rawValue else { throw ResourceError.rejected("ipad_dialog_art") }
            let ref = source.wholeFileLocation(byteLength: data.count)
            _ = try recipe.dimensions(data)
            return try texture(ref, 0)
        }
        return try PadHostDialog(kind: kind, frame: art("frame.b", .dialogFrame),
                                confirm: art("button_yes.b", .yes), cancel: art("button_no.b", .no), message: text)
    }
}
