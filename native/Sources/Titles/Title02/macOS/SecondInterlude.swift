import CoreGraphics
import Foundation
import MangekyouCore
import MangekyouMedia

extension SecondLayerRenderer {
    static let interludeSHA = "b207917296a23d8d17c104a2e9d3d165419cc8cd7aa6ec9a4cf88b32eb5f6cee"

    /// The early interlude has one masked logo and a nested pair of 640x1000
    /// film strips. Sort by encoded depth, not by the order of the tracks.
    func interludeDraws(
        _ layer: ScriptMachine.StaticImageLayer, recipe: ScriptImageRecipe,
        texture: (String) throws -> CGImage,
        raster: (ScriptLocation) throws -> CGImage
    ) throws -> [FifthDraw] {
        let ref = layer.resource
        guard ref.sourceSHA256 == Self.interludeSHA, ref.rangeSHA256 == Self.interludeSHA,
            ref.byteOffset == 0, ref.byteLength == 1_559_804, layer.selectedMember == 0,
            let ticks = layer.motionElapsedTicks, ticks >= 0, !layer.unappliedTransform,
            layer.filterOverrides.isEmpty, layer.scaleXPercent == 100, layer.scaleYPercent == 100,
            let frames = recipe.motionKeys(ref, selectedMember: 0, time: ticks)
        else {
            throw ResourceError.rejected("second_interlude_identity_or_transform")
        }
        let time = Double(ticks)
        let left: CGFloat = CGFloat(layer.x) - 12.8 * CGFloat(layer.alignmentXPercent)
        let top: CGFloat = CGFloat(layer.y) - 7.2 * CGFloat(layer.alignmentYPercent)
        let origin = CGAffineTransform(translationX: left, y: top)
        var result = [FifthDraw]()
        var active = frames.filter { $0.type != 0 }
        active.sort { a, b in
            let first = a.transform_fields?["0xa8"] ?? 0
            let second = b.transform_fields?["0xa8"] ?? 0
            return first < second
        }
        for key in active {
            guard key.type == 4, key.literalAnchorRatio?.x == 0.5, key.literalAnchorRatio?.y == 0.5,
                let alpha = recipe.composedOpacity(texture: key, states: [])
            else {
                throw ResourceError.rejected("second_interlude_key")
            }
            switch key.texture_numbers?.first {
            case 0:
                let base: CGImage
                if let bound = layer.boundTextureLocations[0] ?? layer.boundRasterPreview {
                    base = try raster(bound)
                } else {
                    base = try texture("bg01.jpg")
                }
                let slide = CGFloat(pow(max(0.0, 1.0 - time / 500.0), 2.4))
                let scale: CGFloat = 1.0 + 0.1 * slide
                let width = CGFloat(base.width) * scale
                let height = CGFloat(base.height) * scale
                let centerY: CGFloat = 360 - 50 * slide
                let target = CGRect(x: 640 - width / 2, y: centerY - height / 2, width: width, height: height)
                result.append(.init(image: base, rect: target.applying(origin), alpha: alpha))
            case 1:
                // 500→2500 advances 0→1500, then hold to 3250 before
                // advancing to 3000. The last key inverts the mask.
                let child: Double
                if ticks < 2500 { child = max(0.0, time - 500) * 0.75 } else { child = 1500 + max(0.0, time - 3250) }
                let distance = min(child, 3000.0 - child)
                let progress: Double = min(1.0, max(0.0, distance / 1000))
                let mode: UInt32 = child < 1000 ? 3 : (child < 2000 ? 2 : 132)
                let logo = try interlude.title(
                    "Logo.png", mask: "fade.png",
                    value: Int32((255 * progress).rounded(.toNearestOrEven)), mode: mode, texture: texture)
                guard (logo.width == 395 && logo.height == 161) || (logo.width == 672 && logo.height == 270) else {
                    throw ResourceError.rejected("second_logo_geometry")
                }
                let target = CGRect(x: 832.5, y: 499.5, width: 395, height: 161)
                result.append(.init(image: logo, rect: target.applying(origin), alpha: alpha))
            case 2:
                let film = try texture("film.png")
                guard film.width == 640, film.height == 1000,
                    recipe.composedRasterModes(texture: key, states: [])?.blend == 5
                else {
                    throw ResourceError.rejected("second_film_geometry")
                }
                let child = (time * 3000.0 / 3750.0).truncatingRemainder(dividingBy: 1000.0)
                let top: CGFloat = -360.0 - 2.2 * CGFloat(child)
                let parent = origin.translatedBy(x: 640, y: 360).scaledBy(x: 2.1, y: 2)
                for offset: CGFloat in [0, 2200] {
                    let tile = CGRect(x: -672, y: top + offset, width: 1344, height: 2200)
                    if tile.maxY > -180 && tile.minY < 180 {
                        result.append(.init(image: film, rect: tile.applying(parent), alpha: alpha, blend: 5))
                    }
                }
            default: throw ResourceError.rejected("second_interlude_slot")
            }
        }
        return result
    }
}
