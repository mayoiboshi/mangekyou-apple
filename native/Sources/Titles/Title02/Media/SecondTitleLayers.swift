import CoreGraphics
import Foundation
import MangekyouCore

extension ScriptImageRecipe {
    package static let secondPortrait = "ed77786a088a111da1ecc83079d626547c50a4a3f3e02d6600ff4ebf82764866"

    package static func isSecondLetterbox(_ source: ScriptLocation) -> Bool {
        source.byteOffset == 0 && source.byteLength == 282_544 && source.sourceSHA256 == source.rangeSHA256
            && source.sourceSHA256 == "2b5d08ea64bada52e8e591182215c1a16b146ec738038ce75e9bf09c78333d96"
    }

    /// Each band has its own embedded texture. The second track is anchored
    /// at its bottom edge. The common motion geometry applies that transform.
    package func secondLetterboxTexture(_ source: ScriptLocation, key: MotionKey) throws -> ScriptLocation {
        guard Self.isSecondLetterbox(source), key.type == 4, let slot = key.texture_numbers?.first,
              (slot == 0 && key.offset == 227) || (slot == 1 && key.offset == 902),
              let texture = embeddedTexture(source, slot: slot), texture.hasZeroAnchorOffset,
              texture.size == CGSize(width: 1280, height: slot == 0 ? 101 : 200),
              texture.location.rangeSHA256 == (slot == 0
                  ? "71f62618ad207da77d320724bb8cc6e3b57913fff9fbe95a6d442d7087dc051d"
                  : "05372105b6834925b674db30843e14d22fe9393b6ebaa8bad861dc6e0fa1ec3d")
        else { throw ResourceError.rejected("second_letterbox_texture") }
        return texture.location
    }

    // The four idle character objects are templates. Their internal crop is
    // an opaque white layout guide. A bound portrait must always win.
    package func isUnusedSecondPortrait(_ layer: ScriptMachine.StaticImageLayer) -> Bool {
        guard layer.resource.sourceSHA256 == Self.secondPortrait,
              layer.resource.rangeSHA256 == Self.secondPortrait,
              layer.resource.byteOffset == 0, layer.resource.byteLength == 20814,
              layer.selectedMember == 0, layer.boundTextureLocations.isEmpty, layer.boundRasterPreview == nil,
              let sample = embeddedTexture(layer.resource,slot:0) else { return false }
        return sample.location.rangeSHA256 == "6fac7fc213e2b3526fb521475d0fc301aa49db7993076d65d6d467a3bfc25ee6" &&
            sample.size == CGSize(width:444,height:379) && sample.hasZeroAnchorOffset
    }

    static let secondOpening = "1562788a59bf58b0668c62c13e650bd8afa00479541e06b49beee645e37ce951"
    static let secondCursor = "a40c5989018b75a364f921f032e4fde202dc5a0c845bffc02f0e50cd6b9e928d"
    static let secondWindow = "8ad6397cfdb2e0e06235ba2a7540361c33fc87a4efca770d9b7f15ab8bc5c04d"
    static let secondHover = "23c7ee6621e95fb3d4d37306f2d589bfc5402d1562f6363c6e14b1795bef817f"

    package static func hasSecondSceneLayer(_ layer: ScriptMachine.StaticImageLayer) -> Bool {
        switch layer.resource.sourceSHA256 {
        case secondOpening: return layer.selectedMember == 0
        case secondWindow: return layer.selectedMember == nil
        case secondHover: return layer.selectedMember == 0 || layer.selectedMember == 1
        case secondCursor: return layer.selectedMember == 1 || layer.selectedMember == 2
        default: return false
        }
    }

    package static func isSecondTimedLayer(_ layer: ScriptMachine.StaticImageLayer) -> Bool {
        hasSecondSceneLayer(layer) &&
            (layer.resource.sourceSHA256 == secondOpening || layer.resource.sourceSHA256 == secondCursor)
    }

    /// Produce a separate surface for the live compositor. A screen-blended
    /// cursor needs only a small, black-backed quad centered at its origin.
    package func secondPresentation(
        _ layer: ScriptMachine.StaticImageLayer, data: Data, table: Data?
    ) throws -> (pixels: [[SIMD4<UInt8>]], x: Int32, y: Int32, screen: Bool)? {
        if layer.resource.sourceSHA256 == Self.secondCursor {
            let black = SIMD4<UInt8>(0,0,0,255)
            var tile = Array(repeating: Array(repeating: black, count: 128), count: 128)
            guard try drawSecondLayer(layer, data: data, table: table, cursorCenter: SIMD2(64,64), canvas: &tile)
                else { return nil }
            return (tile, layer.x - 64, layer.y - 64, true)
        }
        var canvas = Array(repeating: Array(repeating: SIMD4<UInt8>.zero, count: 1280), count: 720)
        guard try drawSecondLayer(layer, data: data, table: table, canvas: &canvas) else { return nil }
        return (canvas, 0, 0, false)
    }

    /// The single-file legacy particle track uses a direct PNG sprite. It has
    /// no child animation. Its 16-second control returns to the first key.
    private func drawOpening(
        _ layer: ScriptMachine.StaticImageLayer, data: Data, table: Data?,
        time: Int, canvas: inout [[SIMD4<UInt8>]]
    ) throws -> Bool {
        let tick = time % 16000
        let resource = layer.resource
        guard let members = texturesByContainer[resource.sourceSHA256],
            let first = members[0], let next = members[1], let sprite = members[2],
            first.width == 1280, first.height == 720, next.width == 1280, next.height == 720,
            sprite.width == 5, sprite.height == 505,
            let sourceKeys = validTimelines[resource.sourceSHA256]?[0], sourceKeys.count == 4,
            let emitter = sourceKeys[3].first, emitter.type == 20, emitter.offset == 2414,
            emitter.texture_numbers?.first == 2, emitter.blend == 8, let seed = emitter.dual_texture_raw_inputs?.key_cc,
            seed == 17, let areas = emitter.source_areas, areas.count == 2,
            let opacity = emitter.literal_opacity_input, let values = emitter.transform_fields,
            let width = values["0x90"], let height = values["0x94"], let depth = values["0x98"],
            let particleCount = areas.first?.first, particleCount == 40
        else {
            throw ResourceError.rejected("title02_opening_inputs")
        }
        let center = CGPoint(x: Int(layer.x), y: Int(layer.y))
        let factor = Double(layer.opacity) / 255
        let mix = max(0, min(1, Double(tick - 4000) / 3000))
        var covered = false
        if tick < 7000 {
            let scale = 1 + 0.05 * pow(max(0, 1 - Double(tick) / 4000), 2.4)
            let rect = CGRect(
                x: center.x - 640 * scale, y: center.y - 360 * scale, width: 1280 * scale, height: 720 * scale)
            let image = try ResourceImage.decode(first.payload(data))
            covered = try image.drawRasterPreview(
                bounds: rect, opacity: layer.opacity, interpolation: .low, canvas: &canvas)
        }
        if mix > 0 {
            let rect = CGRect(x: center.x - 640, y: center.y - 360, width: 1280, height: 720)
            let image = try ResourceImage.decode(next.payload(data))
            let alpha = UInt8(clamping: Int((mix * 255 * factor).rounded()))
            if try image.drawRasterPreview(bounds: rect, opacity: alpha, canvas: &canvas) { covered = true }
        }
        let input = Type20Motion.Input(
            first_area: areas[0].map(Float.init), second_area: areas[1].map(Float.init),
            first_area_interpolates: false, second_area_interpolates: false,
            volume: [Float(width), Float(height), Float(depth)],
            seed: UInt32(seed), clock_interpolates: false, clock_range: [0, 0])
        let instances = try Type20Motion.instances(
            input, table: Type20Motion.RandomTable(table), actionCount: 1,
            childSize: SIMD2(5, 505), opacity: UInt8(clamping: Int(Double(opacity) * factor)))
        let pixels = try ResourceImage.straightPNGPixels(sprite.payload(data))
        for item in instances where item.opacity > 0 {
            let scale = 1000 / max(10, 1000 + item.offset[2] - Float(depth) / 2)
            let x = Float(layer.x) + (item.offset[0] - Float(width) / 2) * scale
            let y = Float(layer.y) + (item.offset[1] - Float(height) / 2) * scale
            let w = 5 * scale * item.scale, h = 505 * scale * item.scale
            let points = [SIMD2(x, y), SIMD2(x + w, y), SIMD2(x + w, y + h), SIMD2(x, y + h)]
            // Raw blend 8 uses the weighted subtractive pixel callback.
            let quad = TextureQuadRaster(
                pixels: pixels, vertices: points, opacity: item.opacity,
                blend: .subtractive, multiplierRGB: 0xffffff)
            if quad.draw(canvas: &canvas) { covered = true }
        }
        return covered
    }

    private func drawSecondCursor(
        _ layer: ScriptMachine.StaticImageLayer, data: Data, time: Int, center: SIMD2<Float>?,
        canvas: inout [[SIMD4<UInt8>]]
    ) throws -> Bool {
        guard let sprite = texturesByContainer[layer.resource.sourceSHA256]?[1],
            sprite.width == 48, sprite.height == 48,
            let action = layer.selectedMember, let tracks = validTimelines[layer.resource.sourceSHA256]?[Int(action)],
            tracks.count == 4
        else { throw ResourceError.rejected("title02_cursor_layout") }
        let pixels = try ResourceImage.straightPNGPixels(sprite.payload(data))
        let tick = time % 2000, i = tick / 1000
        let t = Float(tick % 1000) / 1000
        let eased = i == 0 ? 1 - pow(1 - t, 1.35) : pow(t, 1.35)
        var coverage = false
        for track in tracks.suffix(2) {
            guard track.count >= 3, track[i].type == 4, track[i].time == Int32(i * 1000),
                track[i].blend == 2, track[i].sampling == 0, track[i].texture_numbers?.first == 1,
                let from = track[i].transform_fields, let to = track[i + 1].transform_fields,
                let a = from["0xa4"], let b = to["0xa4"], let s = from["0x90"], let e = to["0x90"]
            else {
                throw ResourceError.rejected("title02_cursor_key")
            }
            let z = Float(a) + (Float(b) - Float(a)) * eased
            let radius = 24 * (Float(s) + (Float(e) - Float(s)) * eased) / 100
            let pose = Type20Motion.Pose(
                translation: center ?? SIMD2(Float(layer.x), Float(layer.y)),
                scale: SIMD2(repeating: 1), anchor: SIMD2(repeating: 0.5), angle: z, depth: 0, tilt: nil)
            let corners = [
                SIMD2(-radius, -radius), SIMD2(radius, -radius), SIMD2(radius, radius), SIMD2(-radius, radius),
            ]
            let quad = TextureQuadRaster(
                pixels: pixels, vertices: corners.map { pose.rotate($0) + pose.translation },
                opacity: layer.opacity, blend: .screen, multiplierRGB: 0xffffff)
            if quad.draw(canvas: &canvas) { coverage = true }
        }
        return coverage
    }

    package func drawSecondLayer(
        _ layer: ScriptMachine.StaticImageLayer, data: Data, table: Data?,
        cursorCenter: SIMD2<Float>? = nil, canvas: inout [[SIMD4<UInt8>]]
    ) throws -> Bool {
        let r = layer.resource
        let time = Int(layer.motionElapsedTicks ?? 0)
        guard Self.hasSecondSceneLayer(layer), r.byteOffset == 0, r.byteLength == data.count,
            r.sourceSHA256 == r.rangeSHA256, r.sourceSHA256 == data.sha256Hex, time >= 0,
            layer.boundTextureLocations.isEmpty, layer.fractionalScalePercent == nil,
            !layer.unappliedTransform, layer.scaleXPercent == 100, layer.scaleYPercent == 100,
            layer.filterOverrides.isEmpty
        else { throw ResourceError.rejected("title02_layer_identity_or_transform") }
        switch r.sourceSHA256 {
        case Self.secondOpening: return try drawOpening(layer, data: data, table: table, time: time, canvas: &canvas)
        case Self.secondCursor: return try drawSecondCursor(layer, data: data, time: time, center: cursorCenter, canvas: &canvas)
        case Self.secondHover:
            guard let action = layer.selectedMember,
                let keys = motionKeys(r, selectedMember: action, time: Int32(time)),
                keys.filter({ $0.type != 0 }).map(\.type) == [6], let hit = keys.first(where: { $0.type == 6 }),
                hit.transform_fields?["0x90"] == 1280, hit.transform_fields?["0x94"] == 100
            else {
                throw ResourceError.rejected("title02_upper_menu_region")
            }
            // The idle upper menu contains one hit polygon and no raster.
            return false
        case Self.secondWindow:
            guard let keys = motionKeys(r, selectedMember: 0, time: 0), let scoped = scopedTextureKeys(keys),
                scoped.count == 2, scoped.compactMap({ $0.texture.texture_numbers?.first }) == [0, 1]
            else {
                throw ResourceError.rejected("title02_window_default_key")
            }
            return try drawScopedTexturePreview(
                scoped, container: data, boundTextures: [:],
                origin: SIMD2(Int(layer.x), Int(layer.y)), hostScale: SIMD2(1, 1), anchorOverride: nil,
                layerOpacity: layer.opacity, canvas: &canvas)
        default: throw ResourceError.rejected("unknown_title02_layer")
        }
    }
}
