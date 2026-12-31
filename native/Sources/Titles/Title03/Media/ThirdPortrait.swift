import Foundation
import CoreGraphics
import MangekyouCore

/// Geometry retained alongside the general image sampler. The sampler
/// resolves visibility, selected texture, animation clocks and key alpha.
/// This adapter also interpolates zero-size entrance and exit keys.
package struct ThirdPortrait: Sendable {
    private static let digest = "5b0f2bc31cc6b14311642df53590c1efd3edec3b6a032e13b90424ce70e99b03"
    private struct Key: Decodable, Sendable {
        let offset: Int
        let time: Int32
        let position_mode_input: Int?
        let position_strength_input: Int?
        let time_control_inputs: [Int32]?
        let transform_fields: [String: Int32]
    }
    private struct Track: Sendable {
        let key: Key
        let end: Key?
        let period: Int32?
        let base: Int32

        func value(_ field: String, time: Int32) throws -> CGFloat {
            guard let a = key.transform_fields[field], abs(Int64(a)) <= 32768 else {
                throw ResourceError.rejected("third_portrait_key_field")
            }
            guard let end, let b = end.transform_fields[field], a != b, end.time > key.time else {
                return CGFloat(a)
            }
            guard abs(Int64(b)) <= 32768 else { throw ResourceError.rejected("third_portrait_end_field") }
            var position = time
            if let period, time >= base { position = base + (time - base) % period }
            let t = min(1, max(0, CGFloat(position - key.time) / CGFloat(end.time - key.time)))
            let exponent = 1 + 1.4 * CGFloat(key.position_strength_input ?? 100) / 100
            let progress: CGFloat
            switch key.position_mode_input {
            case 0: progress = 0
            case 1: progress = t
            case 3: progress = 1 - pow(1 - t, exponent)
            case 4: progress = pow(t, exponent)
            // ImoScripter_MoveModeList identifies outback and inback.
            // The back constant is a host estimate pending a recording.
            case 17, 18:
                let x = key.position_mode_input == 17 ? 1 - t : t
                let back = 1.70158 * CGFloat(key.position_strength_input ?? 100) / 100
                let value = x*x*((back + 1)*x - back)
                progress = key.position_mode_input == 17 ? 1 - value : value
            default: throw ResourceError.rejected("third_portrait_curve")
            }
            return CGFloat(a) + (CGFloat(b) - CGFloat(a)) * progress
        }
    }

    private let frames: [Int: Track]

    package init(recipe: Data) throws {
        guard let rows = try JSONSerialization.jsonObject(with: recipe) as? [[String:Any]],
              let selected = rows.first(where: { $0["container_sha256"] as? String == Self.digest }),
              let table = selected["motion_timelines"] else {
            throw ResourceError.rejected("third_portrait_profile")
        }
        let data = try JSONSerialization.data(withJSONObject: table)
        let tracks = try JSONDecoder().decode([String:[[Key]]].self, from: data)
        var index = [Int:Track]()
        for groups in tracks.values {
            for keys in groups {
                var base: Int32 = 0
                var period: Int32?
                if let jump = keys.first(where: { ($0.time_control_inputs?.first ?? 0) != 0 }),
                   let fields = jump.time_control_inputs, fields.count == 4, fields[0] == 1,
                   fields[2] == 0, fields[3] == 0, keys.indices.contains(Int(fields[1])) {
                    base = keys[Int(fields[1])].time
                    if jump.time > base { period = jump.time - base }
                }
                for (i,key) in keys.enumerated() {
                    guard index[key.offset] == nil else { throw ResourceError.rejected("third_portrait_key_collision") }
                    let end = i + 1 < keys.count ? keys[i+1] : nil
                    index[key.offset] = Track(key: key, end: end, period: period, base: base)
                }
            }
        }
        frames = index
    }

    package static func supports(_ layer: ScriptMachine.StaticImageLayer) -> Bool {
        guard layer.resource.sourceSHA256 == digest, let member = layer.selectedMember else { return false }
        return member != 27 && (0...35).contains(member)
    }

    package static func active(_ layer: ScriptMachine.StaticImageLayer) -> Bool {
        guard supports(layer), layer.motionIsAdvancing, let member = layer.selectedMember else { return false }
        if [4,5,8,12,16,18,20].contains(member) { return true }
        return member != 0 && (layer.motionElapsedTicks ?? .max) < 2500
    }

    package func draws(_ layer: ScriptMachine.StaticImageLayer, recipe: ScriptImageRecipe,
               position: SIMD2<Float>?, scale: SIMD2<Float>?,
               raster: (ScriptLocation,String?) throws -> CGImage) throws -> [ThirdDraw] {
        let preciseScale = (scale != nil || layer.fractionalScalePercent != nil) &&
            layer.unappliedTransformReasons == ["scale_transition_unresolved"]
        guard !layer.requiresThirdTransform || preciseScale, let tick = layer.motionElapsedTicks,
              let member = layer.selectedMember, layer.filterOverrides.keys.allSatisfy({ $0 == 0 }),
              let keys = recipe.motionKeys(layer.resource, selectedMember: member, time: tick) else {
            let info = layer.unappliedTransformReasons.joined(separator: ",")
            throw ResourceError.rejected("third_portrait_placement_\(info)")
        }
        let widthScale = scale?.x ?? layer.fractionalScalePercent?.x ?? Float(layer.scaleXPercent)
        let heightScale = scale?.y ?? layer.fractionalScalePercent?.y ?? Float(layer.scaleYPercent)
        let sx = CGFloat(widthScale) / 100, sy = CGFloat(heightScale) / 100
        let px = CGFloat(position?.x ?? Float(layer.x)), py = CGFloat(position?.y ?? Float(layer.y))
        var result: [ThirdDraw] = []
        for key in keys where key.type != 0 {
            guard key.type == 4, key.texture_numbers?.first == 0,
                  key.source_areas?.first == [0,0,0,0], let anchor = key.literalAnchorRatio,
                  let entry = frames[key.offset],
                  let source = layer.boundTextureLocations[0] ?? recipe.embeddedTexture(layer.resource,slot:0)?.location,
                  let opacity = recipe.composedOpacity(texture: key, states: []),
                  let mode = recipe.composedRasterModes(texture: key, states: []), mode.blend == 1 else {
                throw ResourceError.rejected("third_portrait_texture_\(key.offset)")
            }
            let x = try entry.value("0x84", time: tick) * sx + px
            let y = try entry.value("0x88", time: tick) * sy + py
            let scaleX = try entry.value("0x90", time: tick) * sx / 100
            let scaleY = try entry.value("0x94", time: tick) * sy / 100
            if scaleX == 0 || scaleY == 0 || opacity == 0 { continue }
            guard scaleY > 0 else { throw ResourceError.rejected("third_portrait_vertical_mirror") }
            let image = try raster(source, layer.filterOverrides[0])
            let width = CGFloat(image.width) * abs(scaleX)
            let height = CGFloat(image.height) * scaleY
            let rect = CGRect(x: x - CGFloat(anchor.x)*width, y: y - CGFloat(anchor.y)*height,
                              width: width, height: height)
            result.append(.init(image: image, rect: rect, alpha: opacity, mirrored: scaleX < 0))
        }
        return result
    }
}
