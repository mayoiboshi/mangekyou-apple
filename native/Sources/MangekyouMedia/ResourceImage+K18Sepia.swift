import Foundation
import CoreGraphics
import MangekyouCore

package struct K18SepiaPixelEvidence: Encodable, Sendable {
    package let width: Int
    package let height: Int
    package let inputBGRA256: String
    package let chromaBGRA256: String
    package let outputBGRA256: String
    package let chromaChangedPixels: Int
    package let fillChangedPixels: Int
    package let nongrayChromaPixels: Int
    package let nonopaquePixels: Int
    package let alphaChangedPixels: Int
}

extension ResourceImage {
    // The continuation has six disjoint PNG tiles and two transparent
    // row markers. Match the observed layout before using the row fill
    // already modeled by decodeDPNG.
    private static func k18ContinuationDPNGPixels(_ data: Data) throws -> Data {
        let descriptor = try DPNGDescriptor.parse(data)
        let layout: [(Int, Int, Int, Int, UInt32)] = [
            (0,0,1280,88,0), (0,88,1280,88,0), (0,176,1280,88,0), (0,264,1280,96,0),
            (0,360,1280,88,0), (0,448,1280,88,0), (0,536,0,88,1), (0,624,0,96,1)
        ]
        guard descriptor.headerField == 1, descriptor.width == 1280, descriptor.height == 720,
              descriptor.tiles.count == layout.count else { throw ResourceError.rejected("k18_sepia_dpng_layout") }
        var result = Data(count: 1280 * 720 * 4)
        for (tile, expected) in zip(descriptor.tiles, layout) {
            guard tile.x == expected.0, tile.y == expected.1, tile.width == expected.2,
                  tile.height == expected.3, tile.flags == [expected.4, 0] else {
                throw ResourceError.rejected("k18_sepia_dpng_tile")
            }
            if expected.4 == 1 {
                guard tile.payload.isEmpty else { throw ResourceError.rejected("k18_sepia_dpng_marker") }
                result.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                    for y in tile.y..<(tile.y + tile.height) {
                        for x in 0..<1280 {
                            let i = (y * 1280 + x) * 4
                            bytes[i] = 136; bytes[i+1] = 136; bytes[i+2] = 136; bytes[i+3] = 0
                        }
                    }
                }
            } else {
                let rows = try straightPNGPixels(data.subdata(in: tile.payload))
                guard rows.count == tile.height, rows.allSatisfy({ $0.count == tile.width }) else {
                    throw ResourceError.rejected("k18_sepia_dpng_pixels")
                }
                result.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
                    for (dy, row) in rows.enumerated() {
                        var i = ((tile.y + dy) * 1280 + tile.x) * 4
                        for pixel in row {
                            bytes[i] = pixel.x; bytes[i+1] = pixel.y; bytes[i+2] = pixel.z; bytes[i+3] = pixel.w
                            i += 4
                        }
                    }
                }
            }
        }
        return result
    }

    /// Decode a pinned JPEG or the tiled continuation, then run both
    /// descriptor stages in order. Native pixel parity remains inferred.
    package static func savedK18SepiaRaster(_ data: Data, source: ScriptLocation, descriptor: String,
                                            audit: Bool = false) throws -> (raster: Self, evidence: K18SepiaPixelEvidence?) {
        guard let height = K18SepiaFilterProfile.height(for: source), descriptor == K18SepiaFilterProfile.descriptor,
              data.count == source.byteLength, data.sha256Hex == source.sourceSHA256 else {
            throw ResourceError.rejected("k18_sepia_resource_outside_profile")
        }
        let width = 1280
        let tiled = K18SepiaFilterProfile.isContinuationDPNG(source)
        let layout = CGBitmapInfo(rawValue: (tiled ? CGImageAlphaInfo.first : .premultipliedFirst).rawValue |
                                           CGBitmapInfo.byteOrder32Little.rawValue)
        let input: Data
        if tiled {
            guard InventoryScanner.signature(data) == "DPNG" else { throw ResourceError.rejected("k18_sepia_dpng_signature") }
            input = try k18ContinuationDPNGPixels(data)
        } else {
            guard InventoryScanner.signature(data) == "JPEG" else { throw ResourceError.rejected("k18_sepia_jpeg_signature") }
            let image = try decodeStandard(data, identifier: "public.jpeg", maximumDimension: 4096,
                                           maximumPixels: 4_194_304)
            guard image.width == width, image.height == height else { throw ResourceError.rejected("k18_sepia_dimensions") }
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: layout.rawValue),
                let bytes = context.data else { throw ResourceError.rejected("k18_sepia_bitmap_allocation") }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            input = Data(bytes: bytes, count: width * height * 4)
            guard stride(from: 3, to: input.count, by: 4).allSatisfy({ input[$0] == 255 }) else {
                throw ResourceError.rejected("k18_sepia_nonopaque_jpeg")
            }
        }
        let chroma = try ChromaFilterCandidate.desaturate(input, width: width, height: height)
        let output = try ChromaFilterCandidate.screenFill(chroma, width: width, height: height, color: 0xff44_2211)
        guard let provider = CGDataProvider(data: output as CFData),
              let result = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: layout,
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw ResourceError.rejected("k18_sepia_image_creation")
        }
        let evidence: K18SepiaPixelEvidence?
        if audit {
            var changedChroma = 0, changedFill = 0, nongray = 0, nonopaque = 0, alphaChanged = 0
            input.withUnsafeBytes { (a: UnsafeRawBufferPointer) in
                chroma.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                    output.withUnsafeBytes { (c: UnsafeRawBufferPointer) in
                        for i in stride(from: 0, to: a.count, by: 4) {
                            if a[i] != b[i] || a[i+1] != b[i+1] || a[i+2] != b[i+2] { changedChroma += 1 }
                            if b[i] != c[i] || b[i+1] != c[i+1] || b[i+2] != c[i+2] { changedFill += 1 }
                            if b[i] != b[i+1] || b[i+1] != b[i+2] { nongray += 1 }
                            if a[i+3] != 255 { nonopaque += 1 }
                            if a[i+3] != b[i+3] || a[i+3] != c[i+3] { alphaChanged += 1 }
                        }
                    }
                }
            }
            evidence = .init(width: width, height: height, inputBGRA256: input.sha256Hex,
                chromaBGRA256: chroma.sha256Hex, outputBGRA256: output.sha256Hex,
                chromaChangedPixels: changedChroma, fillChangedPixels: changedFill, nongrayChromaPixels: nongray,
                nonopaquePixels: nonopaque, alphaChangedPixels: alphaChanged)
        } else { evidence = nil }
        return (Self(image: result, format: tiled ? "DPNGSepiaCandidate" : "JPEGSepiaCandidate",
                     notes: ["chroma_then_colorfill_native_equivalence_inferred"]), evidence)
    }
}
