import Foundation
import CoreGraphics
import MangekyouCore
import MangekyouMedia

/// The two settings tracks have transparent texture margins. The script
/// places the logical canvas, and the knob is anchored at its center.
/// Share this geometry between drawing, pointer input and accessibility.
struct PlayerBarLayout {
    let track: SIMD2<Int32>
    let control: SIMD2<Int32>
    let size: SIMD2<Int32>
    let maximum: Int32
    private var knobWidth: Int32 = 32

    init(_ bar: ScriptMachine.SoundmodeBarControl) {
        maximum = bar.maximum
        if ThirdDesktop.bundled, bar.knob == nil, bar.progress != nil {
            // Both V5 music tracks bind a left-to-right fill. The seek
            // strip is 400 × 16, the volume strip is 192 × 16.
            let seek = bar.callbackName == "@@!seek"
            track = bar.origin &- (seek ? SIMD2(0, 6) : SIMD2(6, 8))
            control = bar.origin &+ (seek ? SIMD2(0, 2) : SIMD2(2, 0))
            size = SIMD2(seek ? 400 : 192, 16)
            knobWidth = 0
            return
        }
        guard ThirdDesktop.bundled, bar.knob != nil else {
            track = bar.origin
            control = bar.origin
            size = bar.trackSize
            return
        }
        // Raw type-4 offsets, motion_canvas_inputs and the knob's 50/50
        // anchor from the two V5 tracks accepted by soundmodeBarControls.
        let wide = bar.trackSize.x == 480
        track = bar.origin &- (wide ? SIMD2(10, 11) : SIMD2(8, 10))
        control = bar.origin &- SIMD2(16, 10)
        size = SIMD2((wide ? 461 : 241) + 32, 32)
    }

    var hitRect: CGRect {
        CGRect(x: Int(control.x), y: Int(control.y), width: Int(size.x), height: Int(size.y))
    }

    func knob(at value: Int32) -> SIMD2<Int32> {
        let offset = Double(size.x - 32) * Double(value) / Double(max(1, maximum))
        return control &+ SIMD2(Int32(offset.rounded(.toNearestOrEven)), 0)
    }

    func value(at fraction: CGFloat) -> Int32? {
        guard fraction.isFinite, let geometry = BarPointerGeometry(
            knobLength: knobWidth, trackLength: size.x, maximum: maximum) else { return nil }
        let x = Int32((min(1, max(0, fraction)) * CGFloat(size.x)).rounded())
        return geometry.value(pointer: x, origin: 0, rounding: .nearestEven)
    }
}

extension ScriptMachine.StaticImageLayer {
    /// The V5 sampler includes the nearest integral camera translation in
    /// (x,y). The game canvas is pixel-aligned. Never consume unknown 3D
    /// transforms, rotation or scale as a translation.
    var playerNeedsTransform: Bool {
        unappliedTransform && !(ThirdDesktop.bundled &&
            unappliedTransformReasons == ["camera_unresolved:fractional_camera_translation"])
    }
}

extension ThirdDesktop {
    static let speedLines = "488462b39df28fe5047727fb8c2733eb2efc3cd88ec85028d2cc7e8d91a03d34"
    static let whiteTransition = "19c2c0c204442a0dc9abd2fc98741ed7a9394f6b171b6a703c5338328c569a99"
    static let expression = "bc57a36db245b73d43dd71bbb7ee41ca3fa79c2f68eefd70b121f51cd3399cdf"
    static let messageCursor = "a40c5989018b75a364f921f032e4fde202dc5a0c845bffc02f0e50cd6b9e928d"
    static let expressionSlots = ["怒り_1.png", "喜びアニメ_1.png", "喜びアニメ_2.png", "驚き_3.png",
                                  "汗_1.png", "？__.png", "びっくり_1.png", "パク_1.png"]
    static let effects: Set<String> = [speedLines, whiteTransition, expression]
    static let storyMovie = "73278542dd4389b874b3175ee2367f24d5c506f94adb4e219b7e716b68e3011c"
    static let introMovie = "e52769880624a89f3c1bef1e16f8d1a73b7b9841eca3cbae706eb38fbb7c0cff"
    static let mainTitle = "7156cb718e6377d36dcab1f6d60917c6f55863496d529a23b88af516faaa3631"
    static let caution = "b214644ca77b96630888fe89b3cdbd1d13ae0d7b8ae11dcac6ab7fc7384a0d8d"
    static let cover = "674a784f25fbc9a302d04a99aa4c39f9590ce80c0f38f3d72edd36613592d3e6"
    static let maker = "a41ba7dc86dfbefbbe0d34e1e175cf75876ff07580d5069dfbadb9a3482bd7a3"

    // These presentation curves follow the V5 title track's key times.
    static func ramp(_ t: Int32, _ start: Int32, _ span: Int32) -> CGFloat {
        min(1, max(0, CGFloat(t - start) / CGFloat(span)))
    }

    static func introFrame(_ t: Int32, underlying: CGImage?,
                           raster: (String) throws -> CGImage) throws -> CGImage {
        guard let ctx = CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8,
            bytesPerRow: 1280 * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        else { throw ResourceError.rejected("third_title_canvas") }
        let rect = CGRect(x: 0, y: 0, width: 1280, height: 720)
        func draw(_ name: String, center: CGPoint, alpha: CGFloat, scale: CGFloat = 1,
                  wipe: (file: String, mode: UInt32, transfer: CGFloat)? = nil) throws {
            guard alpha > 0 else { return }
            let source = try raster(name)
            let image: CGImage
            if let wipe {
                image = try maskedLogo(source, mask: raster(wipe.file), mode: wipe.mode,
                                       value: Int32((255 * wipe.transfer).rounded()))
            } else { image = source }
            let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
            ctx.setAlpha(alpha)
            ctx.draw(image,in: CGRect(x: center.x - w/2, y: 720 - center.y - h/2, width: w, height: h))
        }
        if t < 14_500 {
            ctx.setFillColor(CGColor(gray: 0, alpha: 1))
            ctx.fill(rect)
            let tower = try raster("塔外観タイトル前.png")
            let progress = ramp(t, 7_000, 6_000)
            let offset = 360 * pow(1 - progress, 2.4)
            ctx.setAlpha(ramp(t, 7_000, 1_000))
            ctx.draw(tower, in: CGRect(x: 0, y: 720 - CGFloat(tower.height) + offset,
                                       width: CGFloat(tower.width), height: CGFloat(tower.height)))
            try draw("クレジット.png", center: CGPoint(x: 634,y: 222), alpha: ramp(t, 9_500, 1_000))
        } else if let underlying {
            ctx.draw(underlying, in: rect)
            // Nested slot 2 begins at 16,500 ms. The type-10 pairs use
            // independent fog and diamond masks. At each endpoint the
            // composited type-4 key takes over at full scale.
            if (16_500..<18_500).contains(t) {
                try draw("ロゴ_0000s_0002_タイトル蝶.png", center: CGPoint(x: logoX, y: logoY),
                         alpha: 1, wipe: ("fade_fog.png", 1, ramp(t, 16_500, 2000)))
            }
            if (18_000..<19_000).contains(t) {
                let fraction = ramp(t, 18_000, 1000)
                try draw("ロゴ_0000s_0001_タイトル文字.png", center: CGPoint(x: logoX, y: logoY - 9),
                         alpha: 1, scale: 1 - 0.1 * pow(1 - fraction, 2.4),
                         wipe: ("fade_dia.png", 2, fraction))
            }
            if (19_000..<20_000).contains(t) {
                let fraction = ramp(t, 19_000, 1000)
                try draw("ロゴ_0000s_0000_サブタイぼかし.png", center: CGPoint(x: logoX - 7, y: logoY + 59),
                         alpha: fraction, scale: 1 - 0.2 * pow(1 - fraction, 2.4))
            }
        } else { throw ResourceError.rejected("third_title_missing_composition") }
        let fade = ramp(t, 13_000, 1_000) * (1 - ramp(t, 14_500, 2_500))
        ctx.setAlpha(fade)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(rect)
        guard let output = ctx.makeImage() else { throw ResourceError.rejected("third_title_image") }
        return output
    }
}

extension ThirdDesktop {
    /// The matched V5 portrait has an embedded RGBA PNG. Preserve its
    /// transparent RGB until all of the scripted operations have run.
    static func filteredPNG(_ payload: Data, descriptor: String) throws -> CGImage {
        var width, height: Int
        var pixels: Data
        if payload.starts(with: Data("DPNG".utf8)) {
            let source = try DPNGDescriptor.parse(payload)
            width = source.width
            height = source.height
            guard width <= 4096 && height <= 4096 && height <= 4_194_304 / width else {
                throw ResourceError.rejected("third_dpng_filter_bounds")
            }
            // Preserve the transparent gutters around sparse strips. The
            // clear-band flag and copy order match the regular DPNG renderer.
            pixels = Data(count: width * height * 4)
            for tile in source.tiles {
                if tile.flags.first == 1 && tile.height > 0 {
                    pixels.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                        for i in tile.y * width..<(tile.y + tile.height) * width {
                            let start = 4 * i
                            bytes[start] = 136
                            bytes[start + 1] = 136
                            bytes[start + 2] = 136
                            bytes[start + 3] = 0
                        }
                    }
                }
                guard !tile.payload.isEmpty else { continue }
                let rows = try ResourceImage.straightPNGPixels(payload.subdata(in: tile.payload))
                guard rows.count == tile.height, rows.allSatisfy({ $0.count == tile.width }) else {
                    throw ResourceError.rejected("third_dpng_strip_dimensions")
                }
                pixels.withUnsafeMutableBytes { (output: UnsafeMutableRawBufferPointer) in
                    for (index, row) in rows.enumerated() {
                        let pos = 4 * ((tile.y + index) * width + tile.x)
                        row.withUnsafeBytes { input in
                            UnsafeMutableRawBufferPointer(rebasing: output[pos..<(pos + 4 * tile.width)]).copyMemory(from: input)
                        }
                    }
                }
            }
        } else {
            let rows = try ResourceImage.straightPNGPixels(payload)
            width = rows.first?.count ?? 0
            height = rows.count
            guard width > 0 && height > 0 && height <= 4096 && width <= 4096 &&
                    height <= 4_194_304 / width && rows.allSatisfy({ $0.count == width }) else {
                throw ResourceError.rejected("third_png_filter_bounds")
            }
            pixels = Data(capacity: width * height * 4)
            for row in rows { row.withUnsafeBytes { pixels.append(contentsOf: $0) } }
        }
        let ops = descriptor.split(separator: "\\", omittingEmptySubsequences: false)
        guard (1...8).contains(ops.count) else { throw ResourceError.rejected("third_filter_count") }
        for op in ops {
            if op == "canvas,10,10,10,0" || op == "canvas,20,20,20,0" {
                // The character filters expand both sides and the top
                // before blurring. The sprite's bottom-center anchor stays
                // fixed. Preserve straight RGBA, including transparent RGB.
                let border = op == "canvas,10,10,10,0" ? 10 : 20
                let w = width + 2 * border, h = height + border
                guard w <= 4096, h <= 4096, h <= 4_194_304 / w else {
                    throw ResourceError.rejected("third_portrait_canvas_dimensions")
                }
                var padded = Data(count: w * h * 4)
                pixels.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                    padded.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                        for y in 0..<height {
                            let from = y * width * 4, to = ((y+border) * w + border) * 4
                            let row = UnsafeRawBufferPointer(rebasing: src[from..<(from + width*4)])
                            UnsafeMutableRawBufferPointer(rebasing: dst[to..<(to + width*4)]).copyMemory(from: row)
                        }
                    }
                }
                if ThirdDesktop.check != nil {
                    FileHandle.standardError.write(Data("third_canvas_pad=\(border) before=\(width)x\(height) after=\(w)x\(h)\n".utf8))
                }
                pixels = padded
                width = w
                height = h
            } else if op == "chroma,-100" {
                pixels = try ChromaFilterCandidate.desaturate(pixels, width: width, height: height)
            } else if let blur = BlurFilterCandidate.parameters(String(op)) {
                pixels = try BlurFilterCandidate.apply(pixels, width: width, height: height,
                                                       horizontal: blur.horizontal, vertical: blur.vertical)
            } else {
                let fields = op.split(separator: ",", omittingEmptySubsequences: false)
                guard fields.count == 3 && fields[0] == "colorfill" && fields[1].count == 9,
                      fields[1].first == "$", fields[2] == "2", let rgb = UInt32(fields[1].dropFirst(), radix: 16) else {
                    throw ResourceError.rejected("third_portrait_filter_unmapped")
                }
                pixels = try ChromaFilterCandidate.screenFill(pixels, width: width, height: height, color: rgb)
            }
        }
        guard let provider = CGDataProvider(data: pixels as CFData),
              let result = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.first.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { throw ResourceError.rejected("third_filtered_png_unavailable") }
        return result
    }
}

extension ThirdDesktop {
    /// Use the same command-3 threshold and integer weight as the series
    /// mask scanner. Both source assets are read from the title container.
    private static func maskedLogo(_ source: CGImage, mask: CGImage, mode: UInt32, value: Int32) throws -> CGImage {
        let w = source.width, h = source.height
        let valid = (mode == 1 && w == 540 && h == 217 && mask.width == 256 && mask.height == 256) ||
                    (mode == 2 && w == 531 && h == 158 && mask.width == 500 && mask.height == 252)
        guard valid, let curve = TwoTexturePixel.command3Threshold(value: value, rawMode: mode) else {
            throw ResourceError.rejected("third_title_wipe_profile")
        }
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        func buffer(_ image: CGImage) throws -> CGContext {
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { throw ResourceError.rejected("third_title_wipe_buffer") }
            ctx.setBlendMode(.copy)
            ctx.interpolationQuality = mode == 2 ? .high : .none
            ctx.draw(image, in: bounds)
            return ctx
        }
        let pixels = try buffer(source), weights = try buffer(mask)
        guard let rgb = pixels.data?.assumingMemoryBound(to: UInt8.self),
              let gray = weights.data?.assumingMemoryBound(to: UInt8.self) else {
            throw ResourceError.rejected("third_title_wipe_pixels")
        }
        let lookup = (0...255).map { x -> Int in
            let m = TwoTexturePixel.command3Mask(sample: UInt8(x), threshold: curve.threshold,
                                                   gain: curve.gain, inverted: curve.inverted)
            return (Int(m) >> 1) + (Int(m) >> 7)
        }
        var partial = 0
        withExtendedLifetime(weights) {
            for i in stride(from: 0, to: w * h * 4, by: 4) where rgb[i + 3] != 0 {
                let alpha = Int(gray[i + 3])
                let blue = alpha == 0 ? 0 : min(255, (255 * Int(gray[i + 2]) + alpha / 2) / alpha)
                let k = lookup[blue]
                if (1..<128).contains(k) { partial += 1 }
                for lane in 0..<4 { rgb[i + lane] = UInt8((Int(rgb[i + lane]) * k) >> 7) }
            }
        }
        if ThirdDesktop.check != nil {
            let line = "third_wipe=\(mode) value=\(value) partial=\(partial)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        guard let output = pixels.makeImage() else { throw ResourceError.rejected("third_title_wipe_output") }
        return output
    }
}
