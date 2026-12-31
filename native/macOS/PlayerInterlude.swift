import CoreGraphics
import Foundation
import MangekyouCore
import MangekyouMedia

/// A resolved draw in game coordinates. The window applies its camera and
/// viewport after local motion. A non-drawing key has no corresponding draw.
struct FifthDraw: Sendable {
    var image: CGImage
    var rect: CGRect
    var alpha: UInt8 = 255
    var blend: Int32 = 1
    var rotation: Double = 0
    var sampling: Int32 = 2
}

/// Chapter interlude. The script selects the still in slot zero. Slots
/// one and two are motions with their own key times, not static pictures.
final class FifthInterlude {
    private struct Plane {
        let pixels: Data
        let width: Int
        let height: Int
        let space: CGColorSpace
        static let bitmap = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        init(_ image: CGImage) throws {
            width = image.width
            height = image.height
            guard width > 0, height > 0, width <= 672, height <= 300,
                  let space = CGColorSpace(name:CGColorSpace.sRGB),
                  let surface = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,
                                          space:space,bitmapInfo:Self.bitmap),
                  let data = surface.data else { throw ResourceError.rejected("fifth_logo_surface") }
            self.space = space
            surface.setBlendMode(.copy)
            surface.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
            pixels = Data(bytes:data,count:width*height*4)
        }

        /// Command 3 uses a grayscale mask. Each key selects its own gain and inversion.
        func reveal(_ value: Int32, mask: Plane, mode: UInt32) throws -> CGImage {
            guard let weights = TwoTexturePixel.command3Threshold(value:value,rawMode:mode) else {
                throw ResourceError.rejected("fifth_logo_mask_value")
            }
            var lut = [UInt16](repeating:0,count:256)
            for i in 0..<lut.count {
                let alpha = TwoTexturePixel.command3Mask(sample:UInt8(i),threshold:weights.threshold,
                    gain:weights.gain,inverted:weights.inverted)
                lut[i] = UInt16((Int(alpha) >> 1) + (Int(alpha) >> 7))
            }
            var result = pixels
            mask.pixels.withUnsafeBytes { raw in
                let control = raw.bindMemory(to:UInt8.self)
                result.withUnsafeMutableBytes { storage in
                    let target = storage.bindMemory(to:UInt8.self)
                    for y in 0..<height {
                        let row = (y * mask.height / height) * mask.width
                        for x in 0..<width {
                            let gain = lut[Int(control[(row + x * mask.width / width)*4])]
                            let offset = (y*width+x)*4
                            for c in 0..<4 {
                                target[offset+c] = UInt8((UInt16(target[offset+c])*gain)>>7)
                            }
                        }
                    }
                }
            }
            guard let provider = CGDataProvider(data:result as CFData),
                  let image = CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,
                       bytesPerRow:width*4,space:space,bitmapInfo:CGBitmapInfo(rawValue:Self.bitmap),
                       provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent)
            else { throw ResourceError.rejected("fifth_logo_reveal") }
            return image
        }
    }

    private var inputs: [String:Plane] = [:]
    private var maskCache: [String:(Int32,CGImage)] = [:]

    func title(_ name: String, mask: String, value: Int32, mode: UInt32 = 2,
                       texture: (String) throws -> CGImage) throws -> CGImage {
        if value == 255 { return try texture(name) }
        let key = Int32(truncatingIfNeeded:mode << 8) | value
        if let cached = maskCache[name], cached.0 == key { return cached.1 }
        func source(_ key: String) throws -> Plane {
            if let ready = inputs[key] { return ready }
            let plane = try Plane(texture(key))
            inputs[key] = plane
            return plane
        }
        let image = try source(name).reveal(value,mask:source(mask),mode:mode)
        maskCache[name] = (key,image)
        return image
    }
}
