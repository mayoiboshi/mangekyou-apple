import Foundation
import CoreGraphics
import MangekyouCore

package struct K07ChromaPixelEvidence: Encodable, Sendable {
    package let width: Int
    package let height: Int
    package let inputBGRA256: String
    package let outputBGRA256: String
    package let changedPixels: Int
    package let nongrayInputPixels: Int
    package let nongrayOutputPixels: Int
}

extension ResourceImage {
    /// One standalone JPEG, one descriptor pipeline. Four image filter slots
    /// contain the same descriptor in the audited K07 profile.
    package static func savedK07ChromaRaster(_ data: Data, source: ScriptLocation,
                                              descriptor: String, audit: Bool = false)
        throws -> (raster: Self, evidence: K07ChromaPixelEvidence?) {
        guard K07ChromaFilterProfile.matchesSource(source), descriptor == K07ChromaFilterProfile.descriptor,
              data.count == source.byteLength, data.sha256Hex == source.sourceSHA256,
              InventoryScanner.signature(data) == "JPEG" else {
            throw ResourceError.rejected("k07_chroma_resource_outside_profile")
        }
        let image = try decodeStandard(data, identifier: "public.jpeg", maximumDimension: 4096,
                                       maximumPixels: 4_194_304)
        guard image.width == 1280, image.height == 720 else {
            throw ResourceError.rejected("k07_chroma_dimensions")
        }
        let width = image.width, height = image.height
        let layout = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue |
                                           CGBitmapInfo.byteOrder32Little.rawValue)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: layout.rawValue),
            let bytes = context.data else { throw ResourceError.rejected("k07_chroma_bitmap_allocation") }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bgra = Data(bytes: bytes, count: width * height * 4)
        guard stride(from: 3, to: bgra.count, by: 4).allSatisfy({ bgra[$0] == 255 }) else {
            throw ResourceError.rejected("k07_chroma_nonopaque_jpeg")
        }
        let pixels = try ChromaFilterCandidate.desaturate(bgra, width: width, height: height)
        guard let provider = CGDataProvider(data: pixels as CFData),
              let result = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: layout,
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw ResourceError.rejected("k07_chroma_image_creation")
        }
        let evidence: K07ChromaPixelEvidence?
        if audit {
            var changed = 0, inputColor = 0, outputColor = 0
            bgra.withUnsafeBytes { (a: UnsafeRawBufferPointer) in
                pixels.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                    for i in stride(from: 0, to: a.count, by: 4) {
                        if a[i] != a[i+1] || a[i+1] != a[i+2] { inputColor += 1 }
                        if b[i] != b[i+1] || b[i+1] != b[i+2] { outputColor += 1 }
                        if a[i] != b[i] || a[i+1] != b[i+1] || a[i+2] != b[i+2] { changed += 1 }
                    }
                }
            }
            evidence = .init(width: width, height: height, inputBGRA256: bgra.sha256Hex,
                outputBGRA256: pixels.sha256Hex, changedPixels: changed,
                nongrayInputPixels: inputColor, nongrayOutputPixels: outputColor)
        } else { evidence = nil }
        return (Self(image: result, format: "JPEGChromaCandidate",
                     notes: ["single_descriptor_native_renderer_equivalence_inferred"]), evidence)
    }
}
