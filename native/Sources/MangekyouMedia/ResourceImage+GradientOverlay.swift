import Foundation
import MangekyouCore
import zlib

extension ResourceImage {
    package struct GradientRaster: Sendable {
        package let png: Data
        package let rgbaSHA256: String
        package let partialAlphaPixels: Int
        package let changedVisiblePixels: Int
        package let width: Int
        package let height: Int
    }

    /// The native normal blend at 0x55dd64 operates on the bound bitmap
    /// before its motion transform. For the audited black stops, the gradient
    /// RGB is zero. Preserve the original alpha, including transparent texels.
    package static func savedK05GradientRaster(_ data: Data, source: ScriptLocation,
                                               descriptor: String) throws -> GradientRaster {
        guard ImageGradientOverlayCandidate.supports(descriptor), source.byteOffset == 0,
              source.byteLength == data.count, source.sourceSHA256 == source.rangeSHA256,
              data.sha256Hex == source.sourceSHA256 else {
            throw ResourceError.rejected("gradient_overlay_source_identity")
        }
        let layout = try DPNGDescriptor.parse(data)
        let width = layout.width, height = layout.height
        guard layout.headerField == 1, width <= 4096, height <= 4096,
              width <= 4_194_304 / height, !layout.tiles.isEmpty else {
            throw ResourceError.rejected("gradient_overlay_dpng_layout")
        }
        // Disjoint horizontal bands with flag 1 clear the full row band
        // before copying the tile. A flag-0 band is safe here only when
        // its PNG covers the complete width, so no earlier pixels matter.
        var nextRow = 0
        for tile in layout.tiles {
            let clearedBand = tile.flags == [1, 0]
            let completeBand = tile.flags == [0, 0] && tile.x == 0 && tile.width == width
            guard clearedBand || completeBand, tile.y == nextRow, tile.height > 0,
                  tile.width > 0, !tile.payload.isEmpty else {
                throw ResourceError.rejected("gradient_overlay_dpng_bands")
            }
            nextRow += tile.height
        }
        guard nextRow == height else { throw ResourceError.rejected("gradient_overlay_dpng_coverage") }

        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        var partial = 0, changed = 0
        for tile in layout.tiles {
            let rows = try straightPNGPixels(data.subdata(in: tile.payload))
            guard rows.count == tile.height, rows.allSatisfy({ $0.count == tile.width }) else {
                throw ResourceError.rejected("gradient_overlay_tile_shape")
            }
            for (row, pixels) in rows.enumerated() {
                for (column, pixel) in pixels.enumerated() {
                    let alpha = pixel.w
                    let red = ImageGradientOverlayCandidate.blackChannel(pixel.z, alpha: alpha)
                    let green = ImageGradientOverlayCandidate.blackChannel(pixel.y, alpha: alpha)
                    let blue = ImageGradientOverlayCandidate.blackChannel(pixel.x, alpha: alpha)
                    if alpha > 0 && alpha < 255 { partial += 1 }
                    if alpha > 0 && (red != pixel.z || green != pixel.y || blue != pixel.x) { changed += 1 }
                    let index = ((tile.y + row) * width + tile.x + column) * 4
                    rgba[index] = red
                    rgba[index + 1] = green
                    rgba[index + 2] = blue
                    rgba[index + 3] = alpha
                }
            }
        }
        let rgbaData = Data(rgba)
        let png = try encodeStraightRGBA(rgba, width: width, height: height)
        return .init(png: png, rgbaSHA256: rgbaData.sha256Hex, partialAlphaPixels: partial,
                     changedVisiblePixels: changed, width: width, height: height)
    }

    /// Lossless, bounded RGBA PNG for the existing texture compositor.
    package static func encodeStraightRGBA(_ rgba: [UInt8], width: Int, height: Int) throws -> Data {
        guard width > 0, height > 0, width <= 4_194_304 / height, rgba.count == width * height * 4 else {
            throw ResourceError.rejected("gradient_overlay_png_shape")
        }
        let rowBytes = width * 4
        var scanlines = [UInt8]()
        scanlines.reserveCapacity((rowBytes + 1) * height)
        for row in 0..<height {
            scanlines.append(0)
            scanlines.append(contentsOf: rgba[(row * rowBytes)..<((row + 1) * rowBytes)])
        }
        var compressed = [UInt8](repeating: 0, count: Int(compressBound(uLong(scanlines.count))))
        var compressedSize = uLongf(compressed.count)
        let status = compressed.withUnsafeMutableBufferPointer { output in
            scanlines.withUnsafeBufferPointer { input in
                compress2(output.baseAddress, &compressedSize, input.baseAddress, uLong(input.count), Z_BEST_SPEED)
            }
        }
        guard status == Z_OK else { throw ResourceError.rejected("gradient_overlay_png_compression") }
        compressed.removeLast(compressed.count - Int(compressedSize))
        func bigEndian(_ value: UInt32) -> Data {
            var word = value.bigEndian
            return withUnsafeBytes(of: &word) { Data($0) }
        }
        var result = Data([137, 80, 78, 71, 13, 10, 26, 10])
        func chunk(_ name: String, _ contents: Data) {
            let type = Data(name.utf8)
            let body = type + contents
            let checksum = body.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                crc32(0, bytes.bindMemory(to: UInt8.self).baseAddress, uInt(bytes.count))
            }
            result.append(bigEndian(UInt32(contents.count)))
            result.append(body)
            result.append(bigEndian(UInt32(truncatingIfNeeded: checksum)))
        }
        var header = bigEndian(UInt32(width)) + bigEndian(UInt32(height))
        header.append(contentsOf: [8, 6, 0, 0, 0])
        chunk("IHDR", header)
        chunk("IDAT", Data(compressed))
        chunk("IEND", Data())
        guard result.count <= 16 * 1024 * 1024 else { throw ResourceError.rejected("gradient_overlay_png_limit") }
        return result
    }
}
