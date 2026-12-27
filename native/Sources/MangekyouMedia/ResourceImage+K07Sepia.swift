import Foundation
import CoreGraphics
import MangekyouCore

package struct K07SepiaPixelEvidence: Encodable, Sendable {
    package let width: Int
    package let height: Int
    package let inputBGRA256: String
    package let chromaBGRA256: String
    package let outputBGRA256: String
    package let reversedBGRA256: String?
    package let transparentPixels: Int
    package let partialAlphaPixels: Int
    package let alphaChangedPixels: Int
    package let orderDifferences: Int
}

extension ResourceImage {
    /// The pinned portraits use disjoint horizontal DPNG bands. A flag-one
    /// band clears the entire row before its optional, narrower PNG is drawn.
    private static func k07SepiaDPNGPixels(_ data: Data) throws -> (width: Int, height: Int, pixels: Data) {
        let d = try DPNGDescriptor.parse(data)
        let layout: [(Int, Int, Int, Int, Int)]
        switch d.width {
        case 386:
            layout = [(0,0,0,88,1), (88,88,216,88,1), (56,176,280,88,1), (48,264,296,96,1),
                      (24,360,344,88,1), (32,448,328,88,1), (24,536,344,88,1), (0,624,386,96,0)]
        case 586:
            layout = [(0,0,0,88,1), (192,88,192,88,1), (160,176,272,88,1), (144,264,288,96,1),
                      (120,360,312,88,1), (80,448,344,88,1), (40,536,416,88,1), (0,624,504,96,1)]
        default:
            throw ResourceError.rejected("k07_sepia_dpng_shape")
        }
        guard d.headerField == 1, d.height == 720, d.tiles.count == layout.count else {
            throw ResourceError.rejected("k07_sepia_dpng_shape")
        }
        var pixels = [UInt8](repeating: 0, count: d.width * d.height * 4)
        for (tile, expected) in zip(d.tiles, layout) {
            guard tile.x == expected.0, tile.y == expected.1, tile.width == expected.2,
                  tile.height == expected.3, tile.flags == [UInt32(expected.4), 0] else {
                throw ResourceError.rejected("k07_sepia_dpng_band")
            }
            if expected.4 == 1 {
                for y in tile.y..<(tile.y + tile.height) {
                    for x in 0..<d.width {
                        let i = (y * d.width + x) * 4
                        pixels[i] = 136; pixels[i+1] = 136; pixels[i+2] = 136; pixels[i+3] = 0
                    }
                }
            }
            if tile.payload.isEmpty {
                guard tile.width == 0 else { throw ResourceError.rejected("k07_sepia_dpng_empty") }
                continue
            }
            let rows = try straightPNGPixels(data.subdata(in: tile.payload))
            guard rows.count == tile.height, rows.allSatisfy({ $0.count == tile.width }) else {
                throw ResourceError.rejected("k07_sepia_dpng_tile_shape")
            }
            for (dy, row) in rows.enumerated() {
                var i = ((tile.y + dy) * d.width + tile.x) * 4
                for p in row {
                    pixels[i] = p.x; pixels[i+1] = p.y; pixels[i+2] = p.z; pixels[i+3] = p.w
                    i += 4
                }
            }
        }
        return (d.width, d.height, Data(pixels))
    }

    package static func savedK07SepiaRaster(_ data: Data, source: ScriptLocation, descriptor: String,
                                              audit: Bool = false) throws -> (png: Data, evidence: K07SepiaPixelEvidence?) {
        guard K07SepiaFilterProfile.matchesRaster(source), descriptor == K07SepiaFilterProfile.descriptor,
              data.count == source.byteLength, data.sha256Hex == source.sourceSHA256 else {
            throw ResourceError.rejected("k07_sepia_raster_identity")
        }
        let width: Int, height: Int, input: Data
        if InventoryScanner.signature(data) == "DPNG" {
            (width, height, input) = try k07SepiaDPNGPixels(data)
        } else {
            guard InventoryScanner.signature(data) == "JPEG" else { throw ResourceError.rejected("k07_sepia_format") }
            width = 1280; height = 720
            let image = try decodeStandard(data, identifier: "public.jpeg", maximumDimension: 4096, maximumPixels: 4_194_304)
            let layout = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            guard image.width == width, image.height == height,
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: layout.rawValue),
                  let bytes = context.data else { throw ResourceError.rejected("k07_sepia_jpeg_shape") }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            input = Data(bytes: bytes, count: width * height * 4)
            guard stride(from: 3, to: input.count, by: 4).allSatisfy({ input[$0] == 255 }) else {
                throw ResourceError.rejected("k07_sepia_jpeg_alpha")
            }
        }
        let gray = try ChromaFilterCandidate.desaturate(input, width: width, height: height)
        let output = try ChromaFilterCandidate.screenFill(gray, width: width, height: height, color: 0xff44_2211)
        var rgba = [UInt8](output)
        for i in stride(from: 0, to: rgba.count, by: 4) { rgba.swapAt(i, i+2) }
        let png = try encodeStraightRGBA(rgba, width: width, height: height)
        let evidence: K07SepiaPixelEvidence?
        if audit {
            let reverse = try ChromaFilterCandidate.desaturate(
                ChromaFilterCandidate.screenFill(input, width: width, height: height, color: 0xff44_2211),
                width: width, height: height)
            var transparent = 0, partial = 0, alphaChanged = 0, order = 0
            for i in stride(from: 0, to: input.count, by: 4) {
                if input[i+3] == 0 { transparent += 1 }
                else if input[i+3] != 255 { partial += 1 }
                if input[i+3] != output[i+3] { alphaChanged += 1 }
                if output[i] != reverse[i] || output[i+1] != reverse[i+1] || output[i+2] != reverse[i+2] { order += 1 }
            }
            evidence = .init(width: width, height: height, inputBGRA256: input.sha256Hex,
                chromaBGRA256: gray.sha256Hex, outputBGRA256: output.sha256Hex,
                reversedBGRA256: reverse.sha256Hex, transparentPixels: transparent, partialAlphaPixels: partial,
                alphaChangedPixels: alphaChanged, orderDifferences: order)
        } else { evidence = nil }
        return (png, evidence)
    }
}
