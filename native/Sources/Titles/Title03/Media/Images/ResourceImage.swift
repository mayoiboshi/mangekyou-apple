import Foundation
import CoreGraphics
import CoreText
import ImageIO
import zlib
import MangekyouCore

public struct ResourceImage: Sendable {
    public let image: CGImage
    public let format: String
    public let notes: [String]
    public let originalRendererEquivalence: EvidenceStatus = .notTested

    package init(image: CGImage, format: String, notes: [String]) {
        self.image = image
        self.format = format
        self.notes = notes
    }

    package static func savedDisplayRectPreview(_ rect: SaveStatePrefix.DisplaySummary.ProceduralRect,
                                                width: Int, height: Int) throws -> CGImage {
        guard (1...4096).contains(width), (1...4096).contains(height),
              let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ResourceError.rejected("saved_display_preview_canvas_limit")
        }
        func component(_ shift: Int) -> CGFloat {
            CGFloat((rect.colorARGB >> shift) & 255) / 255
        }
        canvas.setFillColor(red: component(16), green: component(8), blue: component(0), alpha: component(24))
        canvas.fill(CGRect(x: CGFloat(rect.left), y: CGFloat(height) - CGFloat(rect.bottom),
                           width: CGFloat(rect.right) - CGFloat(rect.left),
                           height: CGFloat(rect.bottom) - CGFloat(rect.top)))
        guard let result = canvas.makeImage() else {
            throw ResourceError.rejected("saved_display_preview_image_failed")
        }
        return result
    }

    package func savedDisplayPreview(transform: SaveStatePrefix.DisplaySummary.Reload.Transform,
                                     width: Int, height: Int) throws -> CGImage {
        guard (1...4096).contains(width), (1...4096).contains(height),
              let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else {
            throw ResourceError.rejected("saved_display_preview_canvas_limit")
        }
        let w = CGFloat(width), h = CGFloat(height)
        // Native vertices are in top-left coordinates. Draw CGImage in its
        // usual bottom-left convention and convert translation and rotation.
        canvas.translateBy(x: w / 2 + CGFloat(transform.translationX),
                           y: h / 2 - CGFloat(transform.translationY))
        canvas.rotate(by: -CGFloat(transform.rotationTurns) * 2 * .pi)
        canvas.scaleBy(x: transform.scaleX, y: transform.scaleY)
        // The restore call selects the filtered scanner family at 0x5344ab.
        // Core Graphics approximates its fixed-point weights for the preview.
        canvas.interpolationQuality = .low
        canvas.setBlendMode(.copy)
        for row in -2...2 {
            for column in -2...2 {
                canvas.draw(image, in: CGRect(x: (CGFloat(column) - 0.5) * w,
                                              y: (CGFloat(row) - 0.5) * h, width: w, height: h))
            }
        }
        // 0x536968 scans alpha extrema. 0x5369f0 normalizes nontrivial
        // ranges in fixed point while keeping straight RGB unchanged.
        if let bytes = canvas.data?.assumingMemoryBound(to: UInt8.self) {
            let count = width * height * 4
            var minimum = 255, maximum = 0
            for offset in stride(from: 3, to: count, by: 4) {
                let alpha = Int(bytes[offset])
                minimum = min(minimum, alpha)
                maximum = max(maximum, alpha)
            }
            let range = maximum - minimum
            if range > 1, range != 255 {
                let multiplier = 0xff00 / range
                for offset in stride(from: 0, to: count, by: 4) {
                    let original = Int(bytes[offset + 3])
                    let alpha = (original - minimum) * multiplier / 256
                    for channel in offset..<(offset + 3) {
                        bytes[channel] = original == 0 ? 0 : UInt8((Int(bytes[channel]) * alpha + original / 2) / original)
                    }
                    bytes[offset + 3] = UInt8(alpha)
                }
            }
        }
        guard let result = canvas.makeImage() else {
            throw ResourceError.rejected("saved_display_preview_image_failed")
        }
        return result
    }

    public static func decode(_ data: Data) throws -> Self {
        guard data.count <= 16 * 1024 * 1024 else { throw ResourceError.rejected("image_source_limit") }
        let format = InventoryScanner.signature(data)
        if format == "DPNG" { return try decodeDPNG(data) }
        if format == "ARGB" {
            let header = try SaveStatePrefix.ARGBHeader(data)
            if (2...4).contains(header.mode) {
                let split = data.startIndex + 25 + header.firstPayloadLength
                let first = Data(data[(data.startIndex + 25)..<split])
                let second = Data(data[split...])
                return try decodeARGBPlanes(color: header.mode == 4 ? second : first,
                                            mask: header.mode == 4 ? first : second, mode: header.mode)
            }
            guard header.mode == 1, header.secondPayloadLength == 0,
                  header.firstPayloadLength >= 33 else {
                throw ResourceError.rejected("saved_argb_mode_outside_profile")
            }
            let png = Data(data.dropFirst(25))
            guard InventoryScanner.signature(png) == "PNG",
                  png[12..<16].elementsEqual("IHDR".utf8), png[24] == 8, png[25] == 6 else {
                throw ResourceError.rejected("saved_argb_mode_one_requires_rgba_png")
            }
            return Self(image: try decodeStandard(png, identifier: "public.png"), format: "ARGB",
                        notes: ["argb_mode_one_rgba_png"])
        }

        let identifiers = ["PNG": "public.png", "JPEG": "public.jpeg", "BMP": "com.microsoft.bmp"]
        guard let identifier = identifiers[format] else { throw ResourceError.rejected("unsupported_image_format") }
        return Self(image: try decodeStandard(data, identifier: identifier), format: format, notes: [])
    }

    public static func jpegRepresentation(_ data: Data) throws -> Data {
        let decoded = try decode(data)
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else {
            throw ResourceError.rejected("image_jpeg_destination_unavailable")
        }
        CGImageDestinationAddImage(destination, decoded.image,
            [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ResourceError.rejected("image_jpeg_encode_failed")
        }
        let jpeg = output as Data
        guard jpeg.count <= 16 * 1024 * 1024,
              InventoryScanner.signature(Data(jpeg.prefix(16))) == "JPEG" else {
            throw ResourceError.rejected("image_jpeg_output_outside_profile")
        }
        return jpeg
    }

    /// Read straight BGRA for CPU texture sampling. Drawing into a premultiplied
    /// CGContext would erase RGB in fully transparent mask pixels.
    package static func straightPNGPixels(_ data: Data) throws -> [[SIMD4<UInt8>]] {
        guard data.count <= 16 * 1024 * 1024 else { throw ResourceError.rejected("image_source_limit") }
        guard data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) else {
            throw ResourceError.rejected("straight_texture_requires_png")
        }
        let image = try decodeStandard(data, identifier: "public.png")
        let width = image.width
        let height = image.height
        let alpha = image.alphaInfo
        guard image.bitsPerComponent == 8, image.bitsPerPixel == 32,
              image.bitmapInfo.rawValue == alpha.rawValue,
              alpha == .last || alpha == .noneSkipLast,
              width > 0, height <= 16_777_216 / width,
              image.bytesPerRow >= width * 4,
              let provider = image.dataProvider?.data else {
            return try straightPNGScanlines(data, width: width, height: height)
        }
        let stride = image.bytesPerRow
        guard height <= CFDataGetLength(provider) / stride, let bytes = CFDataGetBytePtr(provider) else {
            throw ResourceError.rejected("truncated_straight_texture")
        }
        return (0..<height).map { y in
            (0..<width).map { x in
                let index = y * stride + x * 4
                return SIMD4(bytes[index + 2], bytes[index + 1], bytes[index],
                             alpha == .last ? bytes[index + 3] : 255)
            }
        }
    }

    // ImageIO can return premultiplied pixels on iOS. Decode this PNG
    // profile directly to retain the RGB channels of transparent texels.
    private static func straightPNGScanlines(_ data: Data, width: Int, height: Int) throws -> [[SIMD4<UInt8>]] {
        let unsupported = ResourceError.rejected("unsupported_straight_texture_layout")
        guard data.count >= 33, data[12..<16].elementsEqual("IHDR".utf8), data[24] == 8,
              (data[25] == 2 || data[25] == 6), data[26...28].allSatisfy({ $0 == 0 }),
              width > 0, height > 0, height <= 16_000_000 / width else { throw unsupported }
        let channels = data[25] == 6 ? 4 : 3
        let rowSize = width * channels
        let stride = rowSize + 1
        var compressed = Data()
        var offset = 8
        while offset <= data.count - 12 {
            let length = data[offset..<(offset + 4)].reduce(0) { ($0 << 8) | Int($1) }
            let payload = offset + 8
            guard length <= data.count - payload - 4 else { throw unsupported }
            let type = data[(offset + 4)..<payload]
            // RGB with a transparency key needs a different alpha reconstruction.
            guard !type.elementsEqual("tRNS".utf8) else { throw unsupported }
            if type.elementsEqual("IEND".utf8) { break }
            if type.elementsEqual("IDAT".utf8) {
                compressed.append(data[payload..<(payload + length)])
            }
            offset = payload + length + 4
        }
        var scanlines = [UInt8](repeating: 0, count: stride * height)
        var size = uLongf(scanlines.count)
        let status = compressed.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
            scanlines.withUnsafeMutableBufferPointer { output in
                uncompress(output.baseAddress, &size, input.bindMemory(to: UInt8.self).baseAddress, uLong(input.count))
            }
        }
        guard status == Z_OK, size == scanlines.count else { throw unsupported }

        var rows: [[SIMD4<UInt8>]] = []
        rows.reserveCapacity(height)
        for y in 0..<height {
            let start = y * stride
            let filter = scanlines[start]
            guard filter <= 4 else { throw unsupported }
            for x in 0..<rowSize where filter != 0 {
                let index = start + 1 + x
                let left = x >= channels ? scanlines[index - channels] : 0
                let above = y > 0 ? scanlines[index - stride] : 0
                let diagonal = y > 0 && x >= channels ? scanlines[index - stride - channels] : 0
                let predictor: UInt8
                switch filter {
                case 1: predictor = left
                case 2: predictor = above
                case 3: predictor = UInt8((Int(left) + Int(above)) / 2)
                default:
                    let leftDistance = abs(Int(above) - Int(diagonal))
                    let aboveDistance = abs(Int(left) - Int(diagonal))
                    let diagonalDistance = abs(Int(left) + Int(above) - 2 * Int(diagonal))
                    if leftDistance <= min(aboveDistance, diagonalDistance) {
                        predictor = left
                    } else {
                        predictor = aboveDistance <= diagonalDistance ? above : diagonal
                    }
                }
                scanlines[index] &+= predictor
            }
            rows.append((0..<width).map { x in
                let pixel = start + 1 + x * channels
                return SIMD4(scanlines[pixel + 2], scanlines[pixel + 1], scanlines[pixel],
                             channels == 4 ? scanlines[pixel + 3] : 255)
            })
        }
        return rows
    }

    /// Assemble only complete, disjoint, unflagged tiles without passing
    /// through a premultiplied canvas. Native DPNG equivalence remains open.
    package static func straightDPNGBytes(_ data: Data, pixelLimit: Int = 4_194_304) throws
        -> (width: Int, height: Int, bgra: Data) {
        let descriptor = try DPNGDescriptor.parse(data)
        let width = descriptor.width, height = descriptor.height
        guard width <= 4096, height <= 4096, width <= pixelLimit / height,
              !descriptor.tiles.isEmpty,
              descriptor.tiles.allSatisfy({ !$0.payload.isEmpty && $0.width > 0 && $0.height > 0 && $0.flags == [0, 0] }) else {
            throw ResourceError.rejected("straight_dpng_layout_outside_profile")
        }
        for y in 0..<height {
            let spans = descriptor.tiles.filter { y >= $0.y && y < $0.y + $0.height }
                .map { ($0.x, $0.x + $0.width) }.sorted { $0.0 < $1.0 }
            var end = 0
            for span in spans {
                guard span.0 == end else { throw ResourceError.rejected("straight_dpng_incomplete_or_overlapping") }
                end = span.1
            }
            guard end == width else { throw ResourceError.rejected("straight_dpng_incomplete_or_overlapping") }
        }
        var output = Data(count: width * height * 4)
        for tile in descriptor.tiles {
            let rows = try straightPNGPixels(data.subdata(in: tile.payload))
            guard rows.count == tile.height, rows.allSatisfy({ $0.count == tile.width }) else {
                throw ResourceError.rejected("straight_dpng_tile_shape")
            }
            output.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                for (row, pixels) in rows.enumerated() {
                    var index = ((tile.y + row) * width + tile.x) * 4
                    for pixel in pixels {
                        bytes[index] = pixel.x; bytes[index + 1] = pixel.y
                        bytes[index + 2] = pixel.z; bytes[index + 3] = pixel.w
                        index += 4
                    }
                }
            }
        }
        return (width, height, output)
    }

    package static func blurredStraightDPNGCandidate(_ data: Data, horizontal: Int, vertical: Int) throws -> Self {
        let decoded = try straightDPNGBytes(data)
        return try blurredRasterCandidate(decoded.bgra, width: decoded.width, height: decoded.height,
                                          horizontal: horizontal, vertical: vertical, sourceFormat: "DPNG")
    }

    private static func rasterCandidate(_ pixels: Data, width: Int, height: Int,
                                        sourceFormat: String, candidateFormat: String) throws -> Self {
        guard width > 0, height > 0, width <= 4096, height <= 4096,
              width <= 4_194_304 / height, pixels.count == width * height * 4,
              let provider = CGDataProvider(data: pixels as CFData),
              let result = CGImage(width: width, height: height, bitsPerComponent: 8,
                  bitsPerPixel: 32, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.first.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw ResourceError.rejected("saved_image_filter_candidate_image_creation")
        }
        return Self(image: result, format: "\(sourceFormat)\(candidateFormat)",
                    notes: ["filter_and_native_renderer_equivalence_not_tested"])
    }

    private static func blurredRasterCandidate(_ bgra: Data, width: Int, height: Int,
                                               horizontal: Int, vertical: Int, sourceFormat: String) throws -> Self {
        let pixels = try BlurFilterCandidate.apply(bgra, width: width, height: height,
                                                   horizontal: horizontal, vertical: vertical)
        return try rasterCandidate(pixels, width: width, height: height,
                                   sourceFormat: sourceFormat, candidateFormat: "BlurCandidate")
    }

    package static func savedImageFilterRaster(_ data: Data, source: ScriptLocation,
                                               descriptor: String) throws -> Self {
        guard data.count <= 16 * 1024 * 1024, source.byteOffset == 0,
              source.byteLength == data.count, source.rangeSHA256 == source.sourceSHA256,
              data.sha256Hex == source.sourceSHA256 else {
            throw ResourceError.rejected("saved_blur_resource_identity")
        }
        guard !descriptor.isEmpty, descriptor.utf8.count <= 8192,
              descriptor.unicodeScalars.allSatisfy({ (0x20...0x7e).contains($0.value) }) else {
            throw ResourceError.rejected("saved_image_filter_descriptor_outside_profile")
        }
        let operations = descriptor.split(separator: "\\", omittingEmptySubsequences: false)
        guard (1...8).contains(operations.count), operations.allSatisfy({ !$0.isEmpty }) else {
            throw ResourceError.rejected("saved_image_filter_descriptor_outside_profile")
        }

        let sourceFormat: String
        let width: Int
        let height: Int
        var pixels: Data
        switch InventoryScanner.signature(data) {
        case "DPNG":
            let decoded = try straightDPNGBytes(data)
            width = decoded.width
            height = decoded.height
            pixels = decoded.bgra
            sourceFormat = "DPNG"
        case "JPEG":
            let image = try decodeStandard(data, identifier: "public.jpeg",
                                           maximumDimension: 4_096, maximumPixels: 4_194_304)
            width = image.width
            height = image.height
            let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo),
                let bytes = context.data else {
                throw ResourceError.rejected("saved_blur_jpeg_bitmap_allocation")
            }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            pixels = Data(bytes: bytes, count: width * height * 4)
            sourceFormat = "JPEG"
        default:
            throw ResourceError.rejected("saved_blur_source_format_unsupported")
        }

        var containsBlur = false
        for operation in operations {
            let fields = operation.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            guard let kind = fields.first else {
                throw ResourceError.rejected("saved_image_filter_operation_outside_profile")
            }
            switch kind {
            case "blur":
                guard fields.count == 3,
                      let horizontal = Int(fields[1]), let vertical = Int(fields[2]),
                      (0...128).contains(horizontal), (0...128).contains(vertical) else {
                    throw ResourceError.rejected("saved_image_filter_operation_outside_profile")
                }
                pixels = try BlurFilterCandidate.apply(pixels, width: width, height: height,
                                                       horizontal: horizontal, vertical: vertical)
                containsBlur = true
            case "chroma":
                guard fields.count == 2, fields[1] == "-100" else {
                    throw ResourceError.rejected("saved_image_filter_operation_outside_profile")
                }
                pixels = try ChromaFilterCandidate.desaturate(pixels, width: width, height: height)
            case "colorfill":
                guard fields.count == 3, fields[1].hasPrefix("$"), fields[1].count == 9,
                      let color = UInt32(fields[1].dropFirst(), radix: 16), fields[2] == "2" else {
                    throw ResourceError.rejected("saved_image_filter_operation_outside_profile")
                }
                pixels = try ChromaFilterCandidate.screenFill(pixels, width: width, height: height, color: color)
            default:
                throw ResourceError.rejected("saved_image_filter_operation_outside_profile")
            }
        }
        let candidateFormat: String
        if containsBlur {
            candidateFormat = operations.count == 1 ? "BlurCandidate" : "BlurFilterChainCandidate"
        } else {
            candidateFormat = "ImageFilterChainCandidate"
        }
        return try rasterCandidate(pixels, width: width, height: height, sourceFormat: sourceFormat,
                                   candidateFormat: candidateFormat)
    }

    package static func savedBlurRaster(_ data: Data, source: ScriptLocation, descriptor: String)
        throws -> (raster: Self, horizontal: Int, vertical: Int) {
        let raster = try savedImageFilterRaster(data, source: source, descriptor: descriptor)
        let blur = BlurFilterCandidate.parameters(descriptor)
        return (raster, blur?.horizontal ?? 0, blur?.vertical ?? 0)
    }

    /// Return an opaque PNG in the scene canvas's top-down BGRA lane order without drawing through a color-managed context.
    package static func opaquePNGCanvasPixels(_ data: Data, width: Int, height: Int) throws -> [[SIMD4<UInt8>]] {
        guard (1...4096).contains(width), (1...4096).contains(height), height <= 16_777_216 / width else {
            throw ResourceError.rejected("opaque_png_canvas_dimensions")
        }
        let bgra = try straightPNGPixels(data)
        guard bgra.count == height, bgra.allSatisfy({ $0.count == width }),
              bgra.allSatisfy({ row in row.allSatisfy { $0.w == 255 } }) else {
            throw ResourceError.rejected("opaque_png_canvas_requires_full_opaque_raster")
        }
        return bgra
    }

    /// Build an opaque CPU destination from an already decoded background image.
    package func opaqueCanvas(over background: CGColor) throws -> [[SIMD4<UInt8>]] {
        let width = image.width
        let height = image.height
        guard background.alpha == 1, width > 0, height <= 16_777_216 / width,
              let context = CGContext(data: nil, width: width, height: height,
                  bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let storage = context.data else {
            throw ResourceError.rejected("unsupported_opaque_canvas")
        }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(background)
        context.fill(bounds)
        context.interpolationQuality = .none
        context.draw(image, in: bounds)
        let bytes = storage.assumingMemoryBound(to: UInt8.self)
        return (0..<height).map { y in
            (0..<width).map { x in
                let index = (y * width + x) * 4
                return SIMD4(bytes[index + 2], bytes[index + 1], bytes[index], 255)
            }
        }
    }

    /// Composite a translated raster with normal premultiplied source-over.
    @discardableResult
    package func drawRasterPreview(origin: SIMD2<Int>, opacity: UInt8,
                                   size: SIMD2<Int>? = nil, flipX: Bool = false, flipY: Bool = false,
                                   interpolation: CGInterpolationQuality = .none, canvas: inout [[SIMD4<UInt8>]]) throws -> Bool {
        try drawRasterPreview(bounds: CGRect(x: origin.x, y: origin.y,
            width: size?.x ?? image.width, height: size?.y ?? image.height),
            opacity: opacity, flipX: flipX, flipY: flipY, interpolation: interpolation, canvas: &canvas)
    }

    /// Some compositors only need the canvas mutation, others also inspect coverage.
    @discardableResult
    package func drawRasterPreview(bounds: CGRect, opacity: UInt8,
                                   flipX: Bool = false, flipY: Bool = false,
                                   interpolation: CGInterpolationQuality = .none, canvas: inout [[SIMD4<UInt8>]]) throws -> Bool {
        let width = bounds.size.width
        let height = bounds.size.height
        guard width > 0, width <= 65_536, height > 0, height <= 65_536,
              bounds.origin.x.isFinite, bounds.origin.y.isFinite else {
            throw ResourceError.rejected("raster_preview_size_outside_profile")
        }
        let clipped = bounds.intersection(CGRect(x: 0, y: 0, width: canvas.first?.count ?? 0, height: canvas.count))
        guard opacity > 0, !clipped.isEmpty else { return false }
        let pixels = clipped.integral
        let left = Int(pixels.minX)
        let top = Int(pixels.minY)
        let right = Int(pixels.maxX)
        let bottom = Int(pixels.maxY)
        let stride = (right - left) * 4
        guard let context = CGContext(data: nil, width: right - left, height: bottom - top,
            bitsPerComponent: 8, bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
            let data = context.data else { throw ResourceError.rejected("raster_preview_context") }
        context.clear(CGRect(x: 0, y: 0, width: right - left, height: bottom - top))
        context.interpolationQuality = interpolation
        context.setAlpha(CGFloat(opacity) / 255)
        let x = bounds.minX - CGFloat(left)
        let y = CGFloat(bottom) - bounds.maxY
        context.translateBy(x: CGFloat(x + (flipX ? width : 0)), y: CGFloat(y + (flipY ? height : 0)))
        context.scaleBy(x: flipX ? -1 : 1, y: flipY ? -1 : 1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var coveredPixels = false
        for y in top..<bottom {
            for x in left..<right {
                let i = (y - top) * stride + (x - left) * 4
                let alpha = Int(bytes[i + 3])
                guard alpha != 0 else { continue }
                coveredPixels = true
                let target = canvas[y][x]
                func channel(_ source: UInt8, _ destination: UInt8) -> UInt8 {
                    UInt8(clamping: Int(source) + (Int(destination) * (255 - alpha) + 127) / 255)
                }
                canvas[y][x] = SIMD4(channel(bytes[i + 2], target.x), channel(bytes[i + 1], target.y),
                                     channel(bytes[i], target.z), 255)
            }
        }
        return coveredPixels
    }

    private static func decodeARGBPlanes(color: Data, mask: Data, mode: UInt8) throws -> Self {
        let colorImage = try decodeStandard(color, identifier: "public.jpeg")
        let usesPNGMask = mode != 2
        let alphaImage = try decodeStandard(mask, identifier: usesPNGMask ? "public.png" : "public.jpeg")
        if usesPNGMask {
            guard alphaImage.alphaInfo == .first || alphaImage.alphaInfo == .last ||
                  alphaImage.alphaInfo == .premultipliedFirst || alphaImage.alphaInfo == .premultipliedLast else {
                throw ResourceError.rejected("saved_argb_png_mask_requires_alpha")
            }
        }
        let width = colorImage.width, height = colorImage.height
        guard alphaImage.width == width, alphaImage.height == height else {
            throw ResourceError.rejected("saved_argb_jpeg_size_mismatch")
        }
        let space = CGColorSpaceCreateDeviceRGB()
        let rowBytes = width * 4
        func raster(_ image: CGImage, preserveAlpha: Bool = false) throws -> Data {
            var pixels = Data(count: rowBytes * height)
            try pixels.withUnsafeMutableBytes { bytes in
                guard let context = CGContext(data: bytes.baseAddress, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: rowBytes, space: space,
                    bitmapInfo: (preserveAlpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue |
                        CGBitmapInfo.byteOrder32Big.rawValue) else {
                    throw ResourceError.rejected("saved_argb_plane_context_failed")
                }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            return pixels
        }
        var pixels = try raster(colorImage)
        let maskPixels = try raster(alphaImage, preserveAlpha: usesPNGMask)
        let maskChannel = usesPNGMask ? 3 : 2
        pixels.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
            maskPixels.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
                for offset in stride(from: 0, to: out.count, by: 4) {
                    // The JPEG path uses BGR's first byte. PNG supplies its alpha plane.
                    let a = Int(input[offset + maskChannel])
                    for channel in offset..<(offset + 3) {
                        out[channel] = UInt8((Int(out[channel]) * a + 127) / 255)
                    }
                    out[offset + 3] = UInt8(a)
                }
            }
        }
        guard let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                 bytesPerRow: rowBytes, space: space,
                 bitmapInfo: [.byteOrder32Big, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)],
                 provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw ResourceError.rejected("saved_argb_jpeg_image_failed")
        }
        return Self(image: image, format: "ARGB", notes: ["argb_mode_\(mode)_color_and_alpha"])
    }

    private static func decodeStandard(_ data: Data, identifier: String,
                                       maximumDimension: Int64 = 16_000, maximumPixels: Int64 = 16_000_000) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
              let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
              width.int64Value > 0, height.int64Value > 0,
              width.int64Value <= maximumDimension, height.int64Value <= maximumDimension,
              width.int64Value * height.int64Value <= maximumPixels,
              let type = CGImageSourceGetType(source) as String?,
              type == identifier
        else { throw ResourceError.rejected("image_metadata_or_pixel_limit") }
        guard let image = CGImageSourceCreateImageAtIndex(source, 0,
            [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              image.width == width.intValue, image.height == height.intValue
        else { throw ResourceError.rejected("image_decode_failed") }
        return image
    }

    private static func decodeDPNG(_ data: Data) throws -> Self {
        let descriptor = try DPNGDescriptor.parse(data)
        guard let context = CGContext(data: nil, width: descriptor.width, height: descriptor.height,
            bitsPerComponent: 8, bytesPerRow: descriptor.width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw ResourceError.rejected("image_allocation_failed") }
        context.clear(CGRect(x: 0, y: 0, width: descriptor.width, height: descriptor.height))
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        // Source coordinates are top-down. Quartz's bitmap drawing coordinates are bottom-up.
        for tile in descriptor.tiles {
            if tile.flags[0] == 1, tile.height > 0 {
                context.setFillColor(CGColor(red: 136.0/255, green: 136.0/255, blue: 136.0/255, alpha: 0))
                context.fill(CGRect(x: 0, y: descriptor.height - tile.y - tile.height,
                    width: descriptor.width, height: tile.height))
            }
            if !tile.payload.isEmpty {
                let image = try decodeStandard(data.subdata(in: tile.payload), identifier: "public.png")
                guard image.width == tile.width, image.height == tile.height else { throw ResourceError.rejected("dpng_decoded_tile_shape") }
                context.draw(image, in: CGRect(x: tile.x, y: descriptor.height - tile.y - tile.height,
                    width: tile.width, height: tile.height))
            }
        }
        guard let image = context.makeImage() else { throw ResourceError.rejected("image_creation_failed") }
        return Self(image: image, format: "DPNG", notes: [
            "研究性图片预览，尚未通过原引擎画面对照。",
            "显示缓冲使用预乘透明度；不保留 alpha 为零处的原始 RGB。",
            "拼片按文件顺序替换；重叠和原程序并行时序尚未验证。"
        ])
    }
}

extension ResourceImage {
    public static func encodeSaveThumbnailJPEG(_ image: CGImage, width: Int = 160, height: Int = 90) throws -> Data {
        guard (1...512).contains(width), (1...512).contains(height),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ResourceError.rejected("save_thumbnail_context_unavailable")
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage() else {
            throw ResourceError.rejected("save_thumbnail_image_unavailable")
        }
        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(encoded, "public.jpeg" as CFString, 1, nil) else {
            throw ResourceError.rejected("save_thumbnail_encoder_unavailable")
        }
        CGImageDestinationAddImage(destination, scaled,
            [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ResourceError.rejected("save_thumbnail_encode_failed")
        }
        return encoded as Data
    }

    /// Decode the optional JPEG carried by a validated original save slot.
    public static func decodeSaveThumbnail(_ data: Data) throws -> Self? {
        guard let slot = try SaveEnvelope(data).slot else {
            throw ResourceError.rejected("save_slot_required")
        }
        let section = slot.thumbnail
        guard section.length > 0 else { return nil }
        let start = data.startIndex + section.offset
        let jpeg = Data(data[start..<(start + section.length)])
        guard InventoryScanner.signature(jpeg) == "JPEG" else {
            throw ResourceError.rejected("save_thumbnail_requires_jpeg")
        }
        return try decode(jpeg)
    }
}
