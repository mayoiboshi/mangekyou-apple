import SwiftUI
import Foundation
import MangekyouCore

/// Linear light is clamp(destination + 2*source - 255). Each channel
/// contributes either a positive offset or a negative one. Full coverage
/// is evaluated first, then the host applies the layer opacity.
struct FifthLinearLight: Sendable {
    let positive: CGImage
    let negative: CGImage

    init(_ image: CGImage) throws {
        let w = image.width, h = image.height
        let info = CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard (1...1280).contains(w), (1...720).contains(h),
              let space = CGColorSpace(name:CGColorSpace.sRGB),
              let ctx = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:4*w,space:space,
                                  bitmapInfo:info), let bytes = ctx.data else {
            throw ResourceError.rejected("fifth_linear_light_surface")
        }
        ctx.setBlendMode(.copy)
        ctx.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        let input = bytes.assumingMemoryBound(to:UInt8.self)
        var plus = Data(count:w*h*4)
        var minus = Data(count:w*h*4)
        plus.withUnsafeMutableBytes { pos in
            minus.withUnsafeMutableBytes { neg in
                let high = pos.bindMemory(to:UInt8.self)
                let low = neg.bindMemory(to:UInt8.self)
                for offset in stride(from:0,to:w*h*4,by:4) {
                    for k in 0..<3 {
                        let value = 2*Int(input[offset+k])
                        high[offset+k] = UInt8(clamping:value-255)
                        low[offset+k] = UInt8(clamping:value)
                    }
                    high[offset+3] = 255
                    low[offset+3] = 255
                }
            }
        }
        func plane(_ data: Data) throws -> CGImage {
            guard let provider = CGDataProvider(data:data as CFData),
                  let result = CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:4*w,
                    space:space,bitmapInfo:CGBitmapInfo(rawValue:info),provider:provider,decode:nil,
                    shouldInterpolate:false,intent:.defaultIntent) else {
                throw ResourceError.rejected("fifth_linear_light_plane")
            }
            return result
        }
        positive = try plane(plus)
        negative = try plane(minus)
    }

    func draw(in context: GraphicsContext, rect: CGRect, smooth: Bool) {
        var local = context
        local.opacity = 1
        local.blendMode = .plusDarker
        local.draw(Image(decorative:negative,scale:1).interpolation(smooth ? .low : .none),in:rect)
        local.blendMode = .plusLighter
        local.draw(Image(decorative:positive,scale:1).interpolation(smooth ? .low : .none),in:rect)
    }
}
