import CoreGraphics
import Foundation
import MangekyouCore
import MangekyouMedia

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
            guard width > 0, height > 0, width <= 640, height <= 300,
                  let space = CGColorSpace(name:CGColorSpace.sRGB),
                  let surface = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,
                                          space:space,bitmapInfo:Self.bitmap),
                  let data = surface.data else { throw ResourceError.rejected("fifth_logo_surface") }
            self.space = space
            surface.setBlendMode(.copy)
            surface.draw(image,in:CGRect(x:0,y:0,width:width,height:height))
            pixels = Data(bytes:data,count:width*height*4)
        }

        /// The two grayscale masks use command 3, gain selector 2.
        func reveal(_ value: Int32, mask: Plane) throws -> CGImage {
            guard let weights = TwoTexturePixel.command3Threshold(value:value,rawMode:2) else {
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

    private func title(_ name: String, mask: String, value: Int32,
                       texture: (String) throws -> CGImage) throws -> CGImage {
        if value == 255 { return try texture(name) }
        if let cached = maskCache[name], cached.0 == value { return cached.1 }
        func source(_ key: String) throws -> Plane {
            if let ready = inputs[key] { return ready }
            let plane = try Plane(texture(key))
            inputs[key] = plane
            return plane
        }
        let image = try source(name).reveal(value,mask:source(mask))
        maskCache[name] = (value,image)
        return image
    }

    func draws(_ keys: [ScriptImageRecipe.MotionKey], at ticks: Int32,
               layer: ScriptMachine.StaticImageLayer, recipe: ScriptImageRecipe,
               texture: (String) throws -> CGImage, raster: (ScriptLocation) throws -> CGImage,
               host: CGAffineTransform) throws -> [FifthDraw] {
        guard layer.selectedMember == 0, layer.resource.byteLength == 2_518_401,
              keys.allSatisfy({ $0.type == 4 && $0.literalAnchorRatio?.x == 0.5 && $0.literalAnchorRatio?.y == 0.5 })
        else { throw ResourceError.rejected("fifth_interlude_binding") }
        let origin = host.translatedBy(x:-12.8 * CGFloat(layer.alignmentXPercent),
                                        y:-7.2 * CGFloat(layer.alignmentYPercent))
        var result: [FifthDraw] = []
        func add(_ image: CGImage, _ x: CGFloat, _ y: CGFloat, _ scale: CGFloat, _ alpha: UInt8) {
            let w = CGFloat(image.width)*scale, h = CGFloat(image.height)*scale
            let target = CGRect(x:x-w/2,y:y-h/2,width:w,height:h).applying(origin)
            result.append(FifthDraw(image:image,rect:target,alpha:alpha))
        }
        let t = Double(ticks)
        for key in keys {
            guard let alpha = recipe.composedOpacity(texture:key,states:[]) else {
                throw ResourceError.rejected("fifth_interlude_alpha")
            }
            switch key.texture_numbers?.first {
            case 0:
                let image: CGImage
                if let ref = layer.boundTextureLocations[0] ?? layer.boundRasterPreview {
                    image = try raster(ref)
                } else { image = try texture("eyecatch01_アリス.png") }
                let y = 360 - 50 * pow(max(0,1-t/500),2.4)
                add(image,640,y,1,alpha)
            case 1:
                let child = min(4000,max(0,(t-500)*4000/3000))
                func symbol(_ number: Int, _ mask: String, from start: Double, to end: Double,
                            x: CGFloat, y: CGFloat, scale: CGFloat = 1) throws {
                    guard child >= start else { return }
                    let f = min(1,(child-start)/(end-start))
                    let base: Double = number == 2 ? 1 : 0
                    let value = Int32((base+(255-base)*pow(f,2.4)).rounded(.toNearestOrEven))
                    let label = "理と迷宮の少女ロゴ work0\(number).png"
                    let image = try title(label,mask:mask,value:value,texture:texture)
                    add(image,1030 + x*0.7,580 + y*0.7,0.7*scale,alpha)
                }
                let f = min(1,child/1000)
                let scale = f < 0.5 ? 0.9 + 0.05 * pow(2*f,2.4) : 1 - 0.05 * pow(2-2*f,2.4)
                try symbol(3,"fade_fog.png",from:0,to:2000,x:-3,y:9)
                try symbol(1,"fade_dia.png",from:0,to:1000,x:0,y:0,scale:scale)
                try symbol(2,"fade_fog.png",from:1000,to:3000,x:0,y:67)
            case 2:
                let film = try texture("film.png")
                let filmTime = (t * 4000 / 4750).truncatingRemainder(dividingBy:1000)
                // The nested projection and mode 5 are a display candidate.
                // Do not equate the layer recipe with a Windows frame capture.
                let parent = origin.translatedBy(x:640,y:360).scaledBy(x:2.1,y:2)
                let local = CGRect(x:-672,y:-360-2.2*filmTime,width:1344,height:2200)
                result.append(FifthDraw(image:film,rect:local.applying(parent),alpha:alpha,blend:5))
            default: throw ResourceError.rejected("fifth_interlude_unknown_slot")
            }
        }
        return result
    }
}
