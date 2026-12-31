import Foundation
import CryptoKit
import CoreGraphics
import MangekyouCore

extension ScriptImageRecipe {
    package static let k07LinesSHA256 = "bec439059b878c98dba37969b30e1cd87e689a385ada55d908d9aa5ed74ca786"

    /// The two full-size PNGs occupy identical rectangles. Project once,
    /// sample both on the same grid and combine their straight color lanes.
    package func drawK07Lines(_ key: MotionKey, container: Data, layer: ScriptMachine.StaticImageLayer,
                              projection: CGAffineTransform, sampling: UInt8?,
                              canvas: inout [[SIMD4<UInt8>]]) throws -> Bool {
        let location = layer.resource
        let hostBlend = layer.imageBlendMode ?? 0
        guard location.sourceSHA256 == Self.k07LinesSHA256, location.rangeSHA256 == Self.k07LinesSHA256,
              location.byteOffset == 0, location.byteLength == 726_997, container.count == location.byteLength,
              ImageMemberRecipe.digest(container) == location.sourceSHA256,
              layer.selectedMember == 0, layer.boundTextureLocations.isEmpty, layer.filterOverrides.isEmpty,
              !layer.unappliedTransform, layer.fractionalScalePercent == nil,
              (layer.generatorPositionOffset ?? .zero) == .zero,
              let color = layer.imageColor, color.add == 0, color.multiply == 0xffffff, color.duration == 0,
              [0, 1, 7].contains(hostBlend), [0, 2].contains(layer.textureFilter ?? 0),
              key.type == 9, [203, 365].contains(key.offset), key.texture_numbers == [0, 1],
              key.blend == 0, key.sampling == 0, key.sampledOpacity == 255, key.opacity_mode_input == 1,
              key.source_areas == [[0,0,0,0],[0,0,0,0]], let ratio = key.literalAnchorRatio,
              ratio.x == 0.5, ratio.y == 0.5,
              let raw = key.dual_texture_raw_inputs, raw.layout == "ablayer18", raw.key_cc == 0,
              let transfer = key.sampledDualTransferValue.flatMap(UInt8.init(exactly:)) else {
            throw ResourceError.rejected("k07_lines_binding_or_motion_unverified")
        }
        ensureParsed(data: container, digest: location.sourceSHA256)
        guard let members = texturesByContainer[location.sourceSHA256], members.count == 2,
              let first = members[0], let second = members[1],
              first.sha256 == "c69daad97132bc7ea28fe4b4cc078c59f62f95f716c3a198be21bf2b761b844d",
              second.sha256 == "e7f84290c2e433cad3c73eea9b5db5753cb0e0a2a3470df972920ae88ee8824f",
              first.image_anchor_words == [0,0,0], second.image_anchor_words == [0,0,0] else {
            throw ResourceError.rejected("k07_lines_binding_or_motion_unverified")
        }
        let width = 1280, height = 720
        let a = try ResourceImage.straightPNGPixels(first.payload(container))
        let b = try ResourceImage.straightPNGPixels(second.payload(container))
        let host = CGAffineTransform(translationX: CGFloat(layer.x), y: CGFloat(layer.y))
            .scaledBy(x: CGFloat(layer.scaleXPercent) / 100, y: CGFloat(layer.scaleYPercent) / 100)
        guard a.count == height, b.count == height, a.allSatisfy({ $0.count == width }),
              b.allSatisfy({ $0.count == width }), layer.scaleXPercent > 0, layer.scaleYPercent > 0,
              let rect = fullTextureRectangle(key, size: CGSize(width: width, height: height),
                  host: host, anchorOverride: nil), rect.width > 0, rect.height > 0 else {
            throw ResourceError.rejected("k07_lines_geometry_unverified")
        }
        let corners = [CGPoint(x: rect.minX,y: rect.minY), CGPoint(x: rect.maxX,y: rect.minY),
                       CGPoint(x: rect.maxX,y: rect.maxY), CGPoint(x: rect.minX,y: rect.maxY)]
        let vertices = corners.map { $0.applying(projection) }.map { SIMD2(Float($0.x), Float($0.y)) }
        guard vertices.allSatisfy({ abs($0.x) <= 65_536 && abs($0.y) <= 65_536 }) else {
            throw ResourceError.rejected("k07_lines_projection_bounds")
        }
        return TextureQuadRaster(pixels: a, vertices: vertices, opacity: layer.opacity,
            blend: hostBlend == 7 ? .additive : .normal, multiplierRGB: 0xffffff,
            sampling: sampling == 2 || layer.textureFilter == 2 ? 2 : 0,
            crossfade: (b, transfer)).draw(canvas: &canvas)
    }

    func drawDirectNestedMask(_ key: MotionKey, data: Data, state: DirectNestedDrawState,
                                      textureCache: TexturePixelsCache?,
                                      canvas: inout [[SIMD4<UInt8>]]) throws -> Bool {
        guard key.blend == 0, key.sampling == 0, state.sampling == 0, state.scale == SIMD2(1, 1),
              key.source_areas == [[0, 0, 0, 0], [0, 0, 0, 0]],
              let colors = key.sampledNestedColors, let opacity = key.sampledOpacity,
              let mode = key.nested_mask_mode, mode <= 7, let transfer = key.sampledDualTransferValue,
              let prepared = TwoTexturePixel.command3Threshold(value: transfer, rawMode: mode),
              let numbers = key.texture_numbers, numbers.count == 2, numbers[0] != numbers[1] else {
            throw ResourceError.rejected("nested_mask_inputs_unsupported")
        }
        let nestedMaskDigest = ImageMemberRecipe.digest(data)
        ensureParsed(data: data, digest: nestedMaskDigest)
        guard let members = texturesByContainer[nestedMaskDigest],
              let first = members[Int(numbers[0])], let second = members[Int(numbers[1])],
              first.image_anchor_words == [0, 0, 0], second.image_anchor_words == [0, 0, 0],
              first.format == "PNG", second.format == "PNG",
              let width = canvas.first?.count else {
            throw ResourceError.rejected("nested_mask_inputs_unsupported")
        }
        let sourcePayload = try first.payload(data)
        let source = try textureCache?.pixels(key: "png:" + first.sha256) {
            try ResourceImage.straightPNGPixels(sourcePayload)
        } ?? ResourceImage.straightPNGPixels(sourcePayload)
        let maskData = try second.payload(data)
        func decodeMask() throws -> [[SIMD4<UInt8>]] {
            do {
                return try ResourceImage.straightPNGPixels(maskData)
            } catch ResourceError.rejected("unsupported_straight_texture_layout") {
                let raster = try ResourceImage.decode(maskData)
                guard raster.image.alphaInfo == .none || raster.image.alphaInfo == .noneSkipLast ||
                      raster.image.alphaInfo == .noneSkipFirst else {
                    throw ResourceError.rejected("nested_mask_layout_unsupported")
                }
                return try raster.opaqueCanvas(over: CGColor(gray: 0, alpha: 1))
            }
        }
        let mask = try textureCache?.pixels(key: "mask:" + second.sha256, decode: decodeMask) ?? decodeMask()
        guard let sourceWidth = source.first?.count, let maskWidth = mask.first?.count,
              sourceWidth > 0, maskWidth > 0, !source.isEmpty, !mask.isEmpty,
              sourceWidth != maskWidth || source.count != mask.count else {
            throw ResourceError.rejected("nested_mask_scan_profile_unsupported")
        }
        let size = CGSize(width: sourceWidth, height: source.count)
        let host = CGAffineTransform(translationX: CGFloat(state.origin.x), y: CGFloat(state.origin.y))
        let titleMaskScale = ImageMemberRecipe.digest(data) ==
            "81989a64c16842b1924f17b05bacc467d8db6462373fc58ae41d5f5de2a911c8" &&
            key.offset == 3510 && key.position_mode_input == 8
        guard let bounds = fullTextureRectangle(key, size: size, host: host, anchorOverride: nil),
              bounds.size == size || titleMaskScale,
              bounds.minX >= 0, bounds.minY >= 0,
              titleMaskScale || (Int(exactly: bounds.minX * 2) != nil && Int(exactly: bounds.minY * 2) != nil) else {
            throw ResourceError.rejected("nested_mask_geometry_unsupported")
        }
        guard let columns = SingleTextureScanBounds.coordinateSpan(start: Float(bounds.minX), end: Float(bounds.maxX),
                sourceStart: 0, sourceEnd: Float(sourceWidth), limit: width),
              let maskColumns = SingleTextureScanBounds.coordinateSpan(start: Float(bounds.minX), end: Float(bounds.maxX),
                sourceStart: 0, sourceEnd: Float(maskWidth), limit: width),
              let rows = SingleTextureScanBounds.inclusiveRange(start: Float(bounds.minY), end: Float(bounds.maxY),
                limit: canvas.count) else { return false }
        let drawOpacity = UInt8(Int(opacity) * Int(state.opacity) / 255)
        let tint = TwoTexturePixel.scannerColors(additiveRGB: colors.additive, multiplierRGB: colors.multiplier,
                                                 multiplierAlpha: drawOpacity)
        // 0x53a870 advances Y in the edge table as Float; 0x53ac94
        // converts each row's values, and the per-pixel X steps, to 16.16.
        let topOffset = Float(rows.lowerBound) - Float(bounds.minY)
        let sourceStepY = Float(source.count) / Float(bounds.height)
        let maskStepY = Float(mask.count) / Float(bounds.height)
        var sourceY = topOffset * sourceStepY, maskY = topOffset * maskStepY
        var covered = false
        for y in rows {
            let row = source[min(Int((Double(sourceY) * 65536 + 0.5).rounded(.down)) >> 16, source.count - 1)]
            let maskRow = mask[min(Int((Double(maskY) * 65536 + 0.5).rounded(.down)) >> 16, mask.count - 1)]
            for (i, x) in columns.pixels.enumerated() {
                let sx = (Int(columns.firstFixed) + i * Int(columns.stepFixed)) >> 16
                let mx = (Int(maskColumns.firstFixed) + i * Int(maskColumns.stepFixed)) >> 16
                let pixel = row[min(sx, sourceWidth - 1)]
                guard pixel.w != 0 else { continue }
                let value = TwoTexturePixel.command3Mask(sample: maskRow[min(mx, maskWidth - 1)].x,
                    threshold: prepared.threshold, gain: prepared.gain, inverted: prepared.inverted)
                let weight = (Int(value) >> 1) + (Int(value) >> 7)
                let alpha = (Int(pixel.w) * weight) >> 7
                guard (alpha * Int(tint.multiplier.w)) >> 7 > 0 else { continue }
                canvas[y][x] = TwoTexturePixel.blendOntoTarget(
                    source: SIMD4(Int16(pixel.x), Int16(pixel.y), Int16(pixel.z), Int16(alpha)),
                    target: canvas[y][x], multiplier: tint.multiplier, additive: tint.additive)
                covered = true
            }
            sourceY += sourceStepY
            maskY += maskStepY
        }
        return covered
    }

    /// Explicit preview candidate for the audited center-text type-10 path.
    /// The direct command-3 mask is known; branch selection, filtering and
    /// final destination blending remain unverified against the original.
    private func centerTextTransitionInputs(_ key: MotionKey, data: Data) throws
        -> (fade: [[SIMD4<UInt8>]], threshold: Int16, gain: Int16, inverted: Bool) {
        let digest = ImageMemberRecipe.digest(data)
        guard digest == "97bb05fa8aaaff094f9ef12978d6fca0c7af6bd3081a01bbedd7ae5c02902a68",
              key.type == 10, key.blend == 0, key.sampling == 2,
              key.texture_numbers == [0, 1], key.source_areas == [[0, 0, 0, 0], [0, 0, 0, 0]],
              let anchor = key.literalAnchorRatio, anchor.x == 0.5, anchor.y == 0.5,
              let transform = axisAlignedState([key]), transform.x == 0, transform.y == 0,
              transform.scaleX == 1, transform.scaleY == 1, key.sampledOpacity == 255,
              let input = key.dual_texture_raw_inputs, input.layout == "ablayer18",
              input.output_b1 == 0, input.output_ac == 0, input.output_b2 == 0,
              (input.key_cc == 4 || input.key_cc == 132), let value = key.sampledDualTransferValue,
              let prepared = TwoTexturePixel.command3Threshold(value: value, rawMode: UInt32(input.key_cc)) else {
            throw ResourceError.rejected("center_transition_inputs_unsupported")
        }
        ensureParsed(data: data, digest: digest)
        guard let textures = texturesByContainer[digest], let surfaceMember = textures[0],
              surfaceMember.name?.lowercased().hasPrefix("*messurface") == true,
              let fadeMember = textures[1], fadeMember.name?.lowercased() == "fade.png" else {
            throw ResourceError.rejected("center_transition_inputs_unsupported")
        }
        let fade = try ResourceImage.decode(fadeMember.payload(data)).opaqueCanvas(over: CGColor(gray: 0, alpha: 1))
        guard let width = fade.first?.count, width > 0, fade.allSatisfy({ $0.count == width }) else {
            throw ResourceError.rejected("center_transition_texture_bounds")
        }
        return (fade, prepared.threshold, prepared.gain, prepared.inverted)
    }

    private static func centerTextFadeSample(_ fade: [[SIMD4<UInt8>]], x: Int, y: Int,
                                             width: Int, height: Int) -> UInt8 {
        // Local bilinear candidate. The original renderer's sampling branch remains unresolved.
        let fadeWidth = fade[0].count
        let fx = max(0, min(Double(fadeWidth - 1), (Double(x) + 0.5) * Double(fadeWidth) / Double(width) - 0.5))
        let fy = max(0, min(Double(fade.count - 1), (Double(y) + 0.5) * Double(fade.count) / Double(height) - 0.5))
        let ax = Int(fx), ay = Int(fy), bx = min(ax + 1, fadeWidth - 1), by = min(ay + 1, fade.count - 1)
        let dx = fx - Double(ax), dy = fy - Double(ay)
        let upper = Double(fade[ay][ax].x) * (1 - dx) + Double(fade[ay][bx].x) * dx
        let lower = Double(fade[by][ax].x) * (1 - dx) + Double(fade[by][bx].x) * dx
        return UInt8(clamping: Int((upper * (1 - dy) + lower * dy).rounded()))
    }

    package func centerTextTransitionMaskCandidate(_ key: MotionKey, container data: Data,
                                                  width: Int, height: Int) throws -> CGImage {
        guard (1...4096).contains(width), (1...4096).contains(height), height <= 4_194_304 / width else {
            throw ResourceError.rejected("center_transition_texture_bounds")
        }
        let prepared = try centerTextTransitionInputs(key, data: data)
        var coverage = Data(count: width * height)
        coverage.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            for y in 0..<height {
                for x in 0..<width {
                    let sample = Self.centerTextFadeSample(prepared.fade, x: x, y: y, width: width, height: height)
                    let mask = TwoTexturePixel.command3Mask(sample: sample, threshold: prepared.threshold,
                                                            gain: prepared.gain, inverted: prepared.inverted)
                    let weight = (Int(mask) >> 1) + (Int(mask) >> 7)
                    bytes[y * width + x] = UInt8(clamping: (weight * 255 + 64) >> 7)
                }
            }
        }
        guard let provider = CGDataProvider(data: coverage as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent) else {
            throw ResourceError.rejected("center_transition_mask_allocation")
        }
        return image
    }

    package func drawCenterTextTransitionCandidate(_ key: MotionKey, container data: Data,
                                                    messageSurface: Data, origin: SIMD2<Int>,
                                                    canvas: inout [[SIMD4<UInt8>]]) throws -> Bool {
        let prepared = try centerTextTransitionInputs(key, data: data)
        guard let canvasWidth = canvas.first?.count, (1...4096).contains(canvasWidth),
              (1...4096).contains(canvas.count), canvas.count <= 4_194_304 / canvasWidth,
              canvas.allSatisfy({ $0.count == canvasWidth }) else {
            throw ResourceError.rejected("center_transition_inputs_unsupported")
        }
        let source = try ResourceImage.straightPNGPixels(messageSurface)
        guard let sourceWidth = source.first?.count, (1...4096).contains(sourceWidth),
              (1...4096).contains(source.count), source.count <= 4_194_304 / sourceWidth,
              source.allSatisfy({ $0.count == sourceWidth }) else {
            throw ResourceError.rejected("center_transition_texture_bounds")
        }
        let left = Int((Double(origin.x) - Double(sourceWidth) * 0.5).rounded())
        let top = Int((Double(origin.y) - Double(source.count) * 0.5).rounded())
        let x0 = max(0, left), y0 = max(0, top)
        let x1 = min(canvasWidth, left + sourceWidth), y1 = min(canvas.count, top + source.count)
        guard x0 < x1, y0 < y1 else { return false }
        var covered = false
        for y in y0..<y1 {
            for x in x0..<x1 {
                let localX = x - left, localY = y - top
                let pixel = source[localY][localX]
                guard pixel.w > 0 else { continue }
                let sample = Self.centerTextFadeSample(prepared.fade, x: localX, y: localY,
                                                       width: sourceWidth, height: source.count)
                let mask = TwoTexturePixel.command3Mask(sample: sample,
                    threshold: prepared.threshold, gain: prepared.gain, inverted: prepared.inverted)
                let weight = (Int(mask) >> 1) + (Int(mask) >> 7)
                let alpha = (Int(pixel.w) * weight) >> 7
                guard alpha > 0 else { continue }
                covered = true
                canvas[y][x] = TwoTexturePixel.blendOntoTarget(
                    source: SIMD4(Int16(pixel.x), Int16(pixel.y), Int16(pixel.z), Int16(alpha)), target: canvas[y][x])
            }
        }
        return covered
    }

    /// Draw a full type-11 PNG pair over the existing pixels of a clipped canvas.
    @discardableResult
    package func drawFullTwoTextureKey(_ key: MotionKey, container data: Data,
                                      boundTextures: [Int32: (data: Data, location: ScriptLocation)] = [:],
                                      origin: SIMD2<Int>,
                                      canvas: inout [[SIMD4<UInt8>]]) throws -> Bool {
        guard let canvasWidth = canvas.first?.count, (1...8192).contains(canvasWidth),
              (1...8192).contains(canvas.count), canvas.count <= 16_777_216 / canvasWidth,
              canvas.allSatisfy({ $0.count == canvasWidth }),
              (-32768...32767).contains(origin.x), (-32768...32767).contains(origin.y) else {
            throw ResourceError.rejected("unsupported_two_texture_canvas")
        }
        guard key.type == 11, key.sampling == 0, key.blend == 0,
              key.opacity_mode_input == 0, let multiplierAlpha = key.sampledOpacity,
              let inputs = key.type11_color_inputs, inputs.count == 3,
              (0...0xffffff).contains(inputs[0]), (0...0xffffff).contains(inputs[1]),
              let rawWeight = UInt8(exactly: inputs[2]),
              let slots = key.texture_numbers, slots.count == 2 else {
            throw ResourceError.rejected("unsupported_two_texture_key")
        }
        let twoTextureDigest = ImageMemberRecipe.digest(data)
        ensureParsed(data: data, digest: twoTextureDigest)
        guard let textures = texturesByContainer[twoTextureDigest],
              let firstMember = textures[Int(slots[0])], let secondMember = textures[Int(slots[1])],
              firstMember.image_anchor_words == [0, 0, 0],
              secondMember.image_anchor_words == [0, 0, 0] else {
            throw ResourceError.rejected("unsupported_two_texture_key")
        }
        func pixels(_ slot: Int32, _ member: ImageMemberRecipe) throws -> [[SIMD4<UInt8>]] {
            guard let bound = boundTextures[slot] else {
                return try ResourceImage.straightPNGPixels(member.payload(data))
            }
            guard bound.data.count <= 16 * 1024 * 1024,
                  bound.data.count == bound.location.byteLength,
                  ImageMemberRecipe.digest(bound.data) == bound.location.rangeSHA256 else {
                throw ResourceError.rejected("two_texture_bound_member_identity")
            }
            if InventoryScanner.signature(bound.data) == "JPEG" {
                return try ResourceImage.decode(bound.data).opaqueCanvas(over: CGColor(gray: 0, alpha: 1))
            }
            return try ResourceImage.straightPNGPixels(bound.data)
        }
        let first = try pixels(slots[0], firstMember)
        let second = try pixels(slots[1], secondMember)
        let colors = TwoTexturePixel.scannerColors(additiveRGB: UInt32(inputs[0]),
            multiplierRGB: UInt32(inputs[1]), multiplierAlpha: multiplierAlpha)
        guard let firstRow = first.first, let secondRow = second.first,
              let geometry = fullTwoTextureGeometry(key,
                  first: CGSize(width: firstRow.count, height: first.count),
                  second: CGSize(width: secondRow.count, height: second.count), origin: .zero),
              (0...1).contains(geometry.scanSelector) else {
            throw ResourceError.rejected("unsupported_two_texture_geometry")
        }
        // 0x53ed38 advances both equal-span sources by one pixel. The same
        // rectangle sampler yields unit steps when both sources match the target.
        let size = SIMD2(Int(geometry.target.width), Int(geometry.target.height))
        let left = max(0, origin.x), top = max(0, origin.y)
        let right = min(canvasWidth, origin.x + size.x), bottom = min(canvas.count, origin.y + size.y)
        guard left < right, top < bottom else { return false }
        let columns = left..<right
        let rows = top..<bottom
        var target = rows.map { Array(canvas[$0][columns]) }
        guard TwoTexturePixel.drawFullTextures(first: first, second: second, fullSize: size,
                  clippedOrigin: SIMD2(left - origin.x, top - origin.y),
                  packedWeights: TwoTexturePixel.command4Weights(UInt32(rawWeight)),
                  multiplier: colors.multiplier, additive: colors.additive, target: &target) else {
            throw ResourceError.rejected("unsupported_two_texture_geometry")
        }
        for (index, row) in rows.enumerated() {
            canvas[row].replaceSubrange(columns, with: target[index])
        }
        return true
    }

    /// Candidate for the audited untextured white flash at its default dimension inputs.
    package func isEmptyFlashTexture(_ key: MotionKey, layer: ScriptMachine.StaticImageLayer) -> Bool {
        let container = layer.resource
        let auditedLength: Int
        let textureCommand: Int32
        switch container.rangeSHA256 {
        case "dea47b18a5dac17a733523ca0a8c00167bf24217b168bf5330e8f11097f0d354":
            auditedLength = 766
            textureCommand = 4
        case "1ac81465631f953bcd762639ea41a940a5c9ae1bc42ce438fdf776a88f4ab497":
            auditedLength = 514
            textureCommand = 4
        case "7f71b227e46a73da8b74bb720dafc1875ff971eaf85e1dc10a12a5a9a51e69c1":
            auditedLength = 684
            textureCommand = 2
        default:
            return false
        }
        // These identical descriptors have no payload or surface name. A zero
        // rectangle and no texture binding leave the submitted quad degenerate.
        return container.byteOffset == 0 && container.byteLength == auditedLength &&
            container.sourceSHA256 == container.rangeSHA256 &&
            layer.selectedMember == 0 && !layer.unappliedTransform && layer.boundRasterPreview == nil &&
            layer.boundTextureLocations[0] == nil && embeddedTexture(container, slot: 0) == nil &&
            key.type == textureCommand && key.offset == 87 && key.texture_numbers?.first == 0 &&
            key.sampledFirstSourceArea == [0, 0, 0, 0]
    }

    /// Bounded candidate for the two observed keys of the K07 whiteout action.
    package func k07WhiteoutPreview(_ key: MotionKey, container: ScriptLocation) -> (size: SIMD2<Int>, alpha: UInt8)? {
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256,
              container.sourceSHA256 == "19c2c0c204442a0dc9abd2fc98741ed7a9394f6b171b6a703c5338328c569a99",
              extendedValues(container)?.isEmpty == true,
              let canvas = motionCanvasInputs(container), canvas.width == 1280, canvas.height == 720,
              key.type == 1, key.blend == 1, key.sampling == 0,
              (key.offset == 87 && key.opacity_mode_input == 1 ||
               key.offset == 249 && key.opacity_mode_input == 0),
              key.type1_color_inputs == [0xffffff, 0xffffff], let alpha = key.sampledOpacity,
              let anchor = key.literalAnchorRatio, anchor.x == 0, anchor.y == 0,
              let f = key.transform_fields, f["0x84"] == 0, f["0x88"] == 0, f["0x8c"] == 0,
              f["0x90"] == 0x10000107, f["0x94"] == 0x10000108, f["0x98"] == 100,
              f["0x9c"] == 0, f["0xa0"] == 0, f["0xa4"] == 0, f["0xa8"] == 0 else { return nil }
        // The native reference banks default to multiplier 1 and constant 1.
        return (SIMD2(Int(canvas.width) + 1, Int(canvas.height) + 1), alpha)
    }

    package func whiteFlashPreview(_ key: MotionKey, container: ScriptLocation) -> (size: SIMD2<Int>, alpha: UInt8, additive: Bool)? {
        let additive = container.rangeSHA256 == "7f71b227e46a73da8b74bb720dafc1875ff971eaf85e1dc10a12a5a9a51e69c1"
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256,
              key.type == 1, key.blend == (additive ? 7 : 1), key.sampling == 0,
              let alpha = key.sampledOpacity, key.type1_color_inputs == [0xffffff, 0xffffff] else { return nil }
        ensureParsed(container: container)
        guard let size = entriesByContainer[container.sourceSHA256]?.compactMap(\.motion_canvas_inputs).first,
              size.width == 1280, size.height == 720 else { return nil }
        switch container.rangeSHA256 {
        case "dea47b18a5dac17a733523ca0a8c00167bf24217b168bf5330e8f11097f0d354":
            guard key.offset == 5649, key.opacity_mode_input == 0, alpha == 255,
                  key.transform_fields?["0x90"] == 0x10000107,
                  key.transform_fields?["0x94"] == 0x10000108 else { return nil }
        case "fec9d49e9c5fe248bb6ec76d6c60b87f93c87ed70533a9c829c6e8621d811370":
            guard key.offset == 5298, key.opacity_mode_input == 1,
                  key.transform_fields?["0x90"] == 1280,
                  key.transform_fields?["0x94"] == 720 else { return nil }
        case "1ac81465631f953bcd762639ea41a940a5c9ae1bc42ce438fdf776a88f4ab497":
            guard [762, 924].contains(key.offset), key.opacity_mode_input == 1,
                  key.transform_fields?["0x90"] == 0x10000107,
                  key.transform_fields?["0x94"] == 0x10000108 else { return nil }
        case "7f71b227e46a73da8b74bb720dafc1875ff971eaf85e1dc10a12a5a9a51e69c1":
            guard key.offset == 5298, key.opacity_mode_input == 1,
                  key.transform_fields?["0x90"] == 0x10000107,
                  key.transform_fields?["0x94"] == 0x10000108 else { return nil }
        default:
            return nil
        }
        return (SIMD2(size.width, size.height), alpha, additive)
    }

    package func topLeftWhiteFlashPreview(_ key: MotionKey, container: ScriptLocation) -> (size: SIMD2<Int>, alpha: UInt8, additive: Bool)? {
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256,
              container.rangeSHA256 == "10841de559b1b3288f24798c4743302a898bfc49eb2aa08806e82715416d244a",
              key.type == 1, key.offset == 804, key.blend == 7, key.sampling == 0,
              key.opacity_mode_input == 4, key.type1_color_inputs == [0, 0xffffff],
              key.transform_fields?["0x84"] == 0, key.transform_fields?["0x88"] == 0,
              key.transform_fields?["0x90"] == 1280, key.transform_fields?["0x94"] == 720,
              key.literalAnchorRatio?.x == 0, key.literalAnchorRatio?.y == 0,
              let alpha = key.sampledOpacity else { return nil }
        return (SIMD2(1280, 720), alpha, true)
    }

    package func galleryDarkFillPreview(_ key: MotionKey, container: ScriptLocation) -> (size: SIMD2<Int>, alpha: UInt8, color: SIMD4<UInt8>)? {
        guard container.byteOffset == 0, container.sourceSHA256 == container.rangeSHA256,
              container.rangeSHA256 == "1c77971ab0c6952b111e0109919b93d4461fe8d9e623edf646845c3c82bc0606",
              key.type == 1, key.offset == 88, key.blend == 0, key.sampling == 0,
              key.type1_color_inputs == [0, 4896],
              key.transform_fields?["0x84"] == 0, key.transform_fields?["0x88"] == 0,
              key.transform_fields?["0x90"] == 1280, key.transform_fields?["0x94"] == 720,
              let alpha = key.sampledOpacity else { return nil }
        // 0x001320 (4896) mapped in canvas (B, G, R, A) order matching TwoTexturePixel.scannerColors.
        return (SIMD2(1280, 720), alpha, SIMD4(0x20, 0x13, 0x00, 255))
    }
}
