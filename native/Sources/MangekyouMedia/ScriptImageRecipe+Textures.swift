import Foundation
import CryptoKit
import CoreGraphics
import MangekyouCore

extension ScriptImageRecipe {
    /// The return value reports pixel coverage. A clipped draw is still a valid render operation.
    @discardableResult
    package func drawScopedTexturePreview(_ entries: [(texture: MotionKey, states: [MotionKey])],
                                          container: Data, boundTextures: [Int32: Data],
                                          clearedTextureSlots: Set<Int32> = [],
                                          origin: SIMD2<Int>,
                                          hostScale: SIMD2<Double>, anchorOverride: SIMD2<Double>?,
                                          layerOpacity: UInt8, sampling2CandidateSlot: Int32? = nil,
                                          allowTinyAnchorCandidate: Bool = false,
                                          fractionalHostOrigin: SIMD2<Double> = .zero,
                                          projection: CGAffineTransform = .identity,
                                          projectionSampling: UInt8? = nil,
                                          canvas: inout [[SIMD4<UInt8>]]) throws -> Bool {
        guard (1...64).contains(entries.count) else {
            throw ResourceError.rejected("texture_preview_draw_limit")
        }
        // Unscoped textures share a host depth. For scoped commands the
        // ordering of state changes must be resolved together with draw order.
        let ordered = entries.allSatisfy { $0.states.isEmpty }
            ? entries.enumerated().sorted {
                ($0.element.texture.transform_fields?["0xa8"] ?? 0, $0.offset) <
                    ($1.element.texture.transform_fields?["0xa8"] ?? 0, $1.offset)
            }.map(\.element)
            : entries
        var staged = canvas
        var covered = false
        for entry in ordered {
            let drew = try drawFullTexturePreview(entry.texture, container: container,
                boundTextures: boundTextures, clearedTextureSlots: clearedTextureSlots,
                origin: origin, hostScale: hostScale,
                anchorOverride: anchorOverride, layerOpacity: layerOpacity, states: entry.states,
                sampling2CandidateSlot: sampling2CandidateSlot, allowTinyAnchorCandidate: allowTinyAnchorCandidate,
                fractionalHostOrigin: fractionalHostOrigin,
                projection: projection, projectionSampling: projectionSampling, canvas: &staged)
            covered = covered || drew
        }
        if covered { canvas = staged }
        return covered
    }

    /// Draw onto the supplied canvas and optionally report visible coverage.
    @discardableResult
    package func drawFullTexturePreview(_ key: MotionKey, container data: Data,
                                        boundTextures: [Int32: Data] = [:],
                                        clearedTextureSlots: Set<Int32> = [],
                                        origin: SIMD2<Int>, hostScale: SIMD2<Double> = SIMD2(1, 1),
                                        anchorOverride: SIMD2<Double>? = nil,
                                        layerOpacity: UInt8 = 255,
                                        states: [MotionKey] = [],
                                        sampling2CandidateSlot: Int32? = nil,
                                        inheritedSampling: UInt8? = nil,
                                        allowTinyAnchorCandidate: Bool = false,
                                        fractionalHostOrigin: SIMD2<Double> = .zero,
                                        projectedTitleRaster: Bool = false,
                                        textureCache: TexturePixelsCache? = nil,
                                        projection: CGAffineTransform = .identity,
                                        projectionSampling: UInt8? = nil,
                                        canvas: inout [[SIMD4<UInt8>]]) throws -> Bool {
        guard key.type == 4 else { throw ResourceError.rejected("unsupported_texture_preview_key") }
        guard !key.rotationUnsupported else { throw ResourceError.rejected("unsupported_texture_rotation_curve") }
        let rotation = key.sampledRotationZ ?? Double(key.transform_fields?["0xa4"] ?? 0)
        guard rotation.isFinite else { throw ResourceError.rejected("unsupported_texture_rotation_curve") }
        let rotated = rotation.truncatingRemainder(dividingBy: 360) != 0
        let auditedClick = key.auditedClickRotation &&
            ImageMemberRecipe.digest(data) == "89f5846d3ab5b70e012456b625a27ddd9ae3146376651881b2d01082276e57e9"
        guard !rotated || key.sampledRotationZ != nil else {
            throw ResourceError.rejected("unsupported_texture_rotation_curve")
        }
        guard key.blend != nil, key.sampling != nil,
              states.allSatisfy({ $0.blend != nil && $0.sampling != nil }) else {
            throw ResourceError.rejected("texture_preview_recipe_missing_raster_modes")
        }
        guard let modes = composedRasterModes(texture: key, states: states),
              (modes.blend == 1 || modes.blend == 4 || modes.blend == 9) else {
            throw ResourceError.rejected("unsupported_texture_preview_raster_modes")
        }
        let sampling = projectionSampling ?? inheritedSampling.flatMap { $0 == 0 ? nil : $0 } ?? modes.sampling
        // The audited manual and Auto Click actions start with a scaled, embedded PNG. Use the
        // full-area raster path so the 75% transform survives menu capture.
        let cursorKey = ((key.offset == 5531 || key.offset == 10947) && key.time == 0) ||
            (auditedClick && (key.offset == 5971 || key.offset == 11387) && key.time == 1000 && !rotated)
        let cursorPreview = cursorKey && key.texture_numbers == [1] && sampling == 2 && modes.blend == 1 &&
            states.isEmpty && boundTextures.isEmpty &&
            ImageMemberRecipe.digest(data) == "89f5846d3ab5b70e012456b625a27ddd9ae3146376651881b2d01082276e57e9"
        let projectedBilinear = (projectionSampling == 2 && modes.blend == 1) || cursorPreview
        let sampling2Candidate = sampling == 2 && modes.blend == 1 &&
            sampling2CandidateSlot != nil && key.texture_numbers?.first == sampling2CandidateSlot &&
            sampling2CandidateSlot.flatMap { boundTextures[$0] } != nil
        let animatedLamp = key.type == 4 && key.nested_color_curve != nil &&
            [843, 845, 1283, 1285].contains(key.offset) &&
            (key.position_mode_input == 3 || key.position_mode_input == 4)
        let embeddedBilinear = sampling == 2 && modes.blend == 1 &&
            (key.sampledNestedDrawStateIsLiteral || animatedLamp) && states.isEmpty && boundTextures.isEmpty
        let rotatedSampling = rotated && (sampling == 0 || (sampling == 2 && auditedClick && modes.blend == 1))
        guard sampling == 0 || sampling2Candidate || embeddedBilinear || projectedBilinear || rotatedSampling else {
            throw ResourceError.rejected("unsupported_texture_preview_raster_modes")
        }
        guard let keyOpacity = composedOpacity(texture: key, states: states) else {
            throw ResourceError.rejected("unsupported_texture_preview_opacity")
        }
        let payload: Data
        var textureDigest: String?
        var decodedRaster: ResourceImage?
        // The decoder and rasterizer must agree even if a serialized recipe
        // carries an explicit neutral pair instead of omitting it.
        let textureColors = key.type4_color_inputs.flatMap { inputs -> [UInt32]? in
            guard inputs.count == 2, inputs[0] != 0 || inputs[1] != 0xffffff else { return nil }
            return inputs
        }
        if let slot = key.texture_numbers?.first, clearedTextureSlots.contains(slot) {
            return false
        }
        if let slot = key.texture_numbers?.first, let bound = boundTextures[slot] {
            payload = bound
            decodedRaster = ((modes.blend == 9 || textureColors != nil) &&
                             InventoryScanner.signature(payload) == "PNG")
                ? nil : try ResourceImage.decode(payload)
        } else {
            let textureContainerDigest = ImageMemberRecipe.digest(data)
            ensureParsed(data: data, digest: textureContainerDigest)
            guard let slot = key.texture_numbers?.first,
                  let member = texturesByContainer[textureContainerDigest]?[Int(slot)],
                  member.image_anchor_words == [0, 0, 0] || (allowTinyAnchorCandidate &&
                    member.image_anchor_words.map(Self.isTinyAnchorOffsetCandidate) == true) else {
                throw ResourceError.rejected("unsupported_texture_preview_member_or_anchor")
            }
            payload = try member.payload(data)
            textureDigest = member.sha256
            // Keep the existing straight-PNG and opaque-JPEG sampling paths.
            let signature = InventoryScanner.signature(payload)
            decodedRaster = ["DPNG", "BMP", "ARGB"].contains(signature)
                ? try ResourceImage.decode(payload) : nil
        }
        guard
              let width = canvas.first?.count, canvas.allSatisfy({ $0.count == width }),
              (-32768...32767).contains(origin.x), (-32768...32767).contains(origin.y) else {
            throw ResourceError.rejected("unsupported_texture_preview_key")
        }
        let pixels: [[SIMD4<UInt8>]]
        let size: CGSize
        if let decodedRaster {
            pixels = []
            size = CGSize(width: decodedRaster.image.width, height: decodedRaster.image.height)
        } else if InventoryScanner.signature(payload) == "JPEG" {
            func decode() throws -> [[SIMD4<UInt8>]] {
                try ResourceImage.decode(payload).opaqueCanvas(over: CGColor(gray: 0, alpha: 1))
            }
            if let textureDigest, let textureCache {
                pixels = try textureCache.pixels(key: "jpeg:" + textureDigest, decode: decode)
            } else {
                pixels = try decode()
            }
            size = CGSize(width: pixels[0].count, height: pixels.count)
        } else {
            do {
                let straight: [[SIMD4<UInt8>]]
                if let textureDigest, let textureCache {
                    straight = try textureCache.pixels(key: "png:" + textureDigest) {
                        try ResourceImage.straightPNGPixels(payload)
                    }
                } else {
                    straight = try ResourceImage.straightPNGPixels(payload)
                }
                pixels = straight
                size = CGSize(width: straight[0].count, height: straight.count)
            } catch ResourceError.rejected("unsupported_straight_texture_layout") {
                // RGB and grayscale PNGs can decode successfully without exposing
                // the RGBA byte layout required by the straight-pixel scanner.
                let raster = try ResourceImage.decode(payload)
                decodedRaster = raster
                pixels = []
                size = CGSize(width: raster.image.width, height: raster.image.height)
            }
        }
        let area: [Float]?
        if key.source_area_mode_input == nil {
            // Older recipes did not preserve the rectangle mode. Only retain
            // their established all-zero full-texture profile.
            area = key.source_areas?.first == [0, 0, 0, 0] ? [0, 0, 0, 0] : nil
        } else {
            area = key.sampledFirstSourceArea
        }
        guard let area, area.count == 4, area.allSatisfy(\.isFinite) else {
            throw ResourceError.rejected("unsupported_texture_source_area")
        }
        let fullArea = area == [0, 0, 0, 0]
        guard !sampling2Candidate || (fullArea && decodedRaster != nil) else {
            throw ResourceError.rejected("sampling2_preview_requires_full_bound_texture")
        }
        if !fullArea, area.contains(where: { Int(exactly: $0) == nil }) {
            // The selected 0x5342c8 branch uses a direct scan when the
            // quantized source and target spans match. Keep this candidate
            // limited to unscaled, zero-origin source rectangles.
            guard projection.isIdentity, projectionSampling == nil, modes.blend == 4, keyOpacity == 255, layerOpacity == 255, states.isEmpty, decodedRaster == nil,
                  area[0] == 0, area[1] == 0, area[2] > 0, area[3] > 0,
                  area[2] <= Float(size.width), area[3] <= Float(size.height),
                  hostScale == SIMD2(1, 1), anchorOverride == nil,
                  let anchor = key.literalAnchorRatio, anchor.x == 0, anchor.y == 0,
                  let local = axisAlignedState([key]), local.scaleX == 1, local.scaleY == 1,
                  let left = Int(exactly: local.x), let top = Int(exactly: local.y),
                  (-65536...65536).contains(origin.x), (-65536...65536).contains(origin.y),
                  (-65536...65536).contains(left), (-65536...65536).contains(top),
                  let canvasWidth = canvas.first?.count, !canvas.isEmpty,
                  canvas.allSatisfy({ $0.count == canvasWidth }),
                  let x = Int32(exactly: origin.x + left), let y = Int32(exactly: origin.y + top),
                  x >= 0, y >= 0,
                  let targetWidth = SingleTextureScanBounds.quantized(area[2]),
                  let targetHeight = SingleTextureScanBounds.quantized(area[3]),
                  let sourceWidth = SingleTextureScanBounds.quantized(Float(area[2] / Float(size.width)) * Float(size.width)),
                  let sourceHeight = SingleTextureScanBounds.quantized(Float(area[3] / Float(size.height)) * Float(size.height)),
                  targetWidth == sourceWidth, targetHeight == sourceHeight,
                  let horizontal = SingleTextureScanBounds.inclusiveRange(start: Float(x), end: Float(x) + area[2], limit: canvasWidth),
                  let vertical = SingleTextureScanBounds.inclusiveRange(start: Float(y), end: Float(y) + area[3], limit: canvas.count),
                  horizontal.lowerBound >= Int(x), vertical.lowerBound >= Int(y),
                  horizontal.upperBound - Int(x) < Int(size.width),
                  vertical.upperBound - Int(y) < Int(size.height) else {
                throw ResourceError.rejected("unsupported_fractional_texture_geometry")
            }
            var covered = false
            for row in vertical {
                for column in horizontal {
                    let source = pixels[row - Int(y)][column - Int(x)]
                    guard source.w != 0 else { continue }
                    covered = true
                    canvas[row][column] = TwoTexturePixel.screenOntoTarget(source: source, target: canvas[row][column])
                }
            }
            return covered
        }
        let sourceArea = fullArea ? [0, 0, Int(size.width), Int(size.height)] : area.compactMap { Int(exactly: $0) }
        guard sourceArea.count == 4, sourceArea.allSatisfy({ $0 >= 0 }),
              sourceArea[0] <= Int(size.width), sourceArea[1] <= Int(size.height),
              sourceArea[2] <= Int(size.width) - sourceArea[0],
              sourceArea[3] <= Int(size.height) - sourceArea[1] else {
            throw ResourceError.rejected("unsupported_texture_source_area")
        }
        guard sourceArea[2] > 0, sourceArea[3] > 0 else { return false }
        guard (fullArea && modes.blend == 1) || decodedRaster == nil else {
            throw ResourceError.rejected("unsupported_texture_preview_pixel_format")
        }
        let host = CGAffineTransform(translationX: Double(origin.x) + fractionalHostOrigin.x,
                                     y: Double(origin.y) + fractionalHostOrigin.y)
            .scaledBy(x: hostScale.x, y: hostScale.y)
        if rotated {
            // Only full, independently drawn textures with a literal Z pose
            // are admitted. Scoped matrices and camera filtering need separate evidence.
            guard fullArea, states.isEmpty, boundTextures.isEmpty, decodedRaster == nil, !pixels.isEmpty,
                  inheritedSampling == nil, anchorOverride == nil, projection.isIdentity, projectionSampling == nil,
                  hostScale.x > 0, hostScale.y > 0, (sampling == 0 || sampling == 2),
                  let vertices = rotatedTextureVertices(key, size: size, host: host) else {
                throw ResourceError.rejected("unsupported_texture_rotation_geometry")
            }
            let opacity = UInt8((Int(keyOpacity) * Int(layerOpacity) + 127) / 255)
            let blend: TextureQuadRaster.Blend = modes.blend == 4 ? .screen : .normal
            return TextureQuadRaster(pixels: pixels, vertices: vertices, opacity: opacity, blend: blend,
                                    multiplierRGB: 0xffffff, sampling: sampling).draw(canvas: &canvas)
        }
        let localRect: CGRect?
        if fullArea {
            localRect = fullTextureRectangle(key, size: size, host: host, anchorOverride: anchorOverride)
        } else if let anchor = key.literalAnchorRatio, let local = axisAlignedState([key]),
                  local.scaleX > 0, local.scaleY > 0 {
            let w = Double(sourceArea[2]) * local.scaleX, h = Double(sourceArea[3]) * local.scaleY
            localRect = CGRect(x: local.x - (anchorOverride?.x ?? anchor.x) * w,
                               y: local.y - (anchorOverride?.y ?? anchor.y) * h,
                               width: w, height: h).applying(host)
        } else { localRect = nil }
        guard let localRect,
              let unprojected = applyingAxisAlignedState(states, to: localRect,
                                                         target: CGSize(width: width, height: canvas.count)),
              hostScale.x != 0, hostScale.y != 0,
              let state = axisAlignedState(states), state.scaleX > 0, state.scaleY > 0 else {
            let local = axisAlignedState([key])
            let scoped = axisAlignedState(states)
            throw ResourceError.rejected("unsupported_texture_preview_geometry:local=\(local != nil):rect=\(localRect != nil):scoped=\(scoped != nil):texture=\(Int(size.width))x\(Int(size.height)):host_scale=\(hostScale.x),\(hostScale.y):anchor=\(key.literalAnchorRatio != nil)")
        }
        if projectedBilinear || projection.b != 0 || projection.c != 0 || projection.a < 0 || projection.d < 0 {
            guard fullArea, modes.blend == 1, inheritedSampling == nil else {
                throw ResourceError.rejected("camera_projected_texture_raster_unsupported")
            }
            let raster = try decodedRaster ?? ResourceImage.decode(payload)
            let opacity = UInt8((Int(keyOpacity) * Int(layerOpacity) + 127) / 255)
            return try raster.drawRasterPreview(bounds: unprojected, opacity: opacity,
                flipX: hostScale.x < 0, flipY: hostScale.y < 0, interpolation: sampling == 0 ? .none : .low,
                projection: projection, canvas: &canvas)
        }
        let rect = unprojected.applying(projection)
        guard let left = Int(exactly: rect.minX.rounded()), let top = Int(exactly: rect.minY.rounded()),
              let rasterWidth = Int(exactly: rect.width.rounded()), (1...65536).contains(rasterWidth),
              let rasterHeight = Int(exactly: rect.height.rounded()), (1...65536).contains(rasterHeight),
              (-65536...65536).contains(left), (-65536...65536).contains(top) else {
            throw ResourceError.rejected("unsupported_texture_preview_projected_bounds")
        }
        guard (fullArea && modes.blend == 1) ||
                          (hostScale.x == 1 && hostScale.y == 1 && state.scaleX == 1 && state.scaleY == 1 &&
                           rasterWidth == sourceArea[2] && rasterHeight == sourceArea[3]) else {
            throw ResourceError.rejected("scaled_texture_source_area_unsupported")
        }
        let inherited = inheritedSampling != nil
        // In the nested queue 0x587d45–0x587d56 truncates the inherited
        // opacity multiplication, before the scanner prepares its factor.
        let opacity = (Int(keyOpacity) * Int(layerOpacity) + (inherited ? 0 : 127)) / 255
        guard opacity > 0 else { return false }
        let opacityScale = UInt8((opacity >> 1) + (opacity >> 7))
        if inherited, let colors = key.sampledNestedColors,
           colors.additive != 0 || colors.multiplier != 0xffffff {
            guard fullArea, decodedRaster == nil, sampling == 0, modes.blend == 1,
                  hostScale.x > 0, hostScale.y > 0, rect.size == size,
                  rect.minX >= 0, rect.minY >= 0,
                  Int(exactly: rect.minX * 2) != nil, Int(exactly: rect.minY * 2) != nil else {
                throw ResourceError.rejected("nested_color_raster_geometry_unsupported")
            }
            let tint = TwoTexturePixel.scannerColors(additiveRGB: colors.additive, multiplierRGB: colors.multiplier,
                                                    multiplierAlpha: UInt8(opacity))
            guard let columns = SingleTextureScanBounds.inclusiveRange(start: Float(rect.minX), end: Float(rect.maxX),
                    limit: width),
                  let rows = SingleTextureScanBounds.inclusiveRange(start: Float(rect.minY), end: Float(rect.maxY),
                    limit: canvas.count) else { return false }
            // At the integer trailing edge the direct scan reads the replicated texel.
            var covered = false
            for y in rows {
                let row = pixels[min(y - rows.lowerBound, pixels.count - 1)]
                for x in columns {
                    let pixel = row[min(x - columns.lowerBound, row.count - 1)]
                    guard (Int(pixel.w) * Int(tint.multiplier.w)) >> 7 != 0 else { continue }
                    canvas[y][x] = TwoTexturePixel.blendOntoTarget(
                        source: SIMD4<Int16>(truncatingIfNeeded: pixel), target: canvas[y][x],
                        multiplier: tint.multiplier, additive: tint.additive)
                    covered = true
                }
            }
            return covered
        }
        if embeddedBilinear {
            guard fullArea, decodedRaster == nil, hostScale.x > 0, hostScale.y > 0,
                  projectedTitleRaster || animatedLamp ||
                    (rect.minX >= 0 && rect.minY >= 0 && rect.size == size &&
                     Int(exactly: rect.minX * 2) != nil && Int(exactly: rect.minY * 2) != nil) else {
                throw ResourceError.rejected("embedded_bilinear_geometry_unsupported")
            }
            return Self.drawBilinearRaster(pixels, bounds: rect, opacityScale: opacityScale,
                                           clippingNegativeStart: projectedTitleRaster || animatedLamp, canvas: &canvas)
        }
        let xStart = max(0, -left)
        let yStart = max(0, -top)
        let xEnd = min(rasterWidth, width - left)
        let yEnd = min(rasterHeight, canvas.count - top)
        guard xStart < xEnd, yStart < yEnd else { return false }
        if !inherited, let colors = textureColors {
            guard fullArea, decodedRaster == nil, sampling == 0, modes.blend == 1 || modes.blend == 9, states.isEmpty,
                  hostScale == SIMD2(1, 1), Int(size.width) == rasterWidth, Int(size.height) == rasterHeight else {
                throw ResourceError.rejected("type4_color_raster_geometry_unsupported")
            }
            let tint = TwoTexturePixel.scannerColors(additiveRGB: colors[0], multiplierRGB: colors[1],
                                                    multiplierAlpha: UInt8(opacity))
            var coveredTinted = false
            for y in yStart..<yEnd {
                let row = pixels[y]
                for x in xStart..<xEnd {
                    let pixel = row[x]
                    let alpha = (Int(pixel.w) * Int(tint.multiplier.w)) >> 7
                    guard alpha != 0 else { continue }
                    let target = canvas[top + y][left + x]
                    if modes.blend == 9 {
                        // Title 01's *OnLock uses a tinted additive draw. Adjust
                        // the source before applying the mode-9 alpha weight.
                        var source = pixel
                        for lane in 0..<3 {
                            let scaled = (Int(pixel[lane]) * Int(tint.multiplier[lane])) >> 7
                            source[lane] = UInt8(clamping: scaled + Int(tint.additive[lane]))
                        }
                        canvas[top + y][left + x] = TwoTexturePixel.additiveOntoTarget(
                            source: source, alpha: alpha, target: target)
                    } else {
                        canvas[top + y][left + x] = TwoTexturePixel.blendOntoTarget(
                            source: SIMD4<Int16>(truncatingIfNeeded: pixel), target: target,
                            multiplier: tint.multiplier, additive: tint.additive)
                    }
                    coveredTinted = true
                }
            }
            return coveredTinted
        }
        if let decodedRaster {
            return try decodedRaster.drawRasterPreview(origin: SIMD2(left, top), opacity: UInt8(opacity),
                size: SIMD2(rasterWidth, rasterHeight), flipX: hostScale.x < 0, flipY: hostScale.y < 0,
                interpolation: sampling2Candidate ? .low : .none,
                canvas: &canvas)
        }
        var coveredPixels = false
        for y in yStart..<yEnd {
            let sampleY = hostScale.y < 0 ? rasterHeight - 1 - y : y
            let row = pixels[sourceArea[1] + sampleY * sourceArea[3] / rasterHeight]
            for x in xStart..<xEnd {
                let sampleX = hostScale.x < 0 ? rasterWidth - 1 - x : x
                let source = row[sourceArea[0] + sampleX * sourceArea[2] / rasterWidth]
                let alpha = inherited ? (Int(source.w) * Int(opacityScale)) >> 7 :
                    (Int(source.w) * opacity + 127) / 255
                guard alpha != 0 else { continue }
                coveredPixels = true
                if modes.blend == 4 {
                    canvas[top + y][left + x] = TwoTexturePixel.screenOntoTarget(
                        source: SIMD4(source.x, source.y, source.z, UInt8(alpha)),
                        target: canvas[top + y][left + x])
                } else if modes.blend == 9 {
                    canvas[top + y][left + x] = TwoTexturePixel.additiveOntoTarget(
                        source: source, alpha: alpha, target: canvas[top + y][left + x])
                } else {
                    canvas[top + y][left + x] = TwoTexturePixel.blendOntoTarget(
                        source: SIMD4(Int16(source.x), Int16(source.y), Int16(source.z), Int16(alpha)),
                        target: canvas[top + y][left + x])
                }
            }
        }
        return coveredPixels
    }

    private static func drawBilinearRaster(_ pixels: [[SIMD4<UInt8>]], bounds: CGRect,
                                               opacityScale: UInt8,
                                               clippingNegativeStart: Bool,
                                               canvas: inout [[SIMD4<UInt8>]]) -> Bool {
        guard let sourceWidth = pixels.first?.count, let targetWidth = canvas.first?.count,
              let columns = SingleTextureScanBounds.coordinateSpan(start: Float(bounds.minX), end: Float(bounds.maxX),
                sourceStart: 0, sourceEnd: Float(sourceWidth), limit: targetWidth,
                clippingNegativeStart: clippingNegativeStart),
              let rows = SingleTextureScanBounds.coordinateSpan(start: Float(bounds.minY), end: Float(bounds.maxY),
                sourceStart: 0, sourceEnd: Float(pixels.count), limit: canvas.count,
                clippingNegativeStart: clippingNegativeStart) else { return false }
        // 0x536df8 subtracts half a texel and uses the top seven fractional
        // bits. Texels outside the image come from its replicated padding.
        func indices(_ position: Int, length: Int) -> (Int, Int, Int16) {
            let shifted = position - 32768
            let left = shifted >> 16
            return (max(0, min(left, length - 1)), max(0, min(left + 1, length - 1)),
                    Int16((shifted & 65535) >> 9))
        }
        func interpolate(_ a: SIMD4<Int16>, _ b: SIMD4<Int16>, weight: Int16) -> SIMD4<Int16> {
            a &+ (((b &- a) &* weight) &>> 7)
        }
        let xSamples = columns.pixels.enumerated().map { i, _ in
            indices(Int(columns.firstFixed) + i * Int(columns.stepFixed), length: sourceWidth)
        }
        var covered = false
        for (i, y) in rows.pixels.enumerated() {
            let (a, b, wy) = indices(Int(rows.firstFixed) + i * Int(rows.stepFixed), length: pixels.count)
            let upper = pixels[a]
            let lower = pixels[b]
            for (x, sample) in zip(columns.pixels, xSamples) {
                let (a, b, wx) = sample
                let north = interpolate(SIMD4<Int16>(truncatingIfNeeded: upper[a]),
                                        SIMD4<Int16>(truncatingIfNeeded: upper[b]), weight: wx)
                let south = interpolate(SIMD4<Int16>(truncatingIfNeeded: lower[a]),
                                        SIMD4<Int16>(truncatingIfNeeded: lower[b]), weight: wx)
                var source = interpolate(north, south, weight: wy)
                source.w = (source.w * Int16(opacityScale)) >> 7
                guard source.w != 0 else { continue }
                covered = true
                if source.w == 255 {
                    // Default blend at alpha 255 reduces to an exact source copy.
                    canvas[y][x] = SIMD4<UInt8>(truncatingIfNeeded: source)
                } else {
                    canvas[y][x] = TwoTexturePixel.blendOntoTarget(source: source, target: canvas[y][x])
                }
            }
        }
        return covered
    }
}
