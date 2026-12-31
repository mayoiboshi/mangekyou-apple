import CoreGraphics
import Foundation
import MangekyouCore

/// Previous-frame surface for the supplied V5 sentence script. Only the
/// active transition and its single rule plane are retained. The backdrop
/// and the text above the captured priority continue to advance separately.
package struct ThirdTransition {
    package let previous: CGImage
    package let priority: Int32
    private var plane: [UInt8]?
    private var ruleSource: ScriptLocation?
    private var lastLevel: Int?
    private var lastFrame: (CGImage, UInt8)?

    private let trace: Bool
    package init(image: CGImage, priority: Int32, trace: Bool) throws {
        self.trace = trace
        guard image.width == 1280, image.height == 720 else {
            throw ResourceError.rejected("third_scene_capture_size")
        }
        self.previous = image
        self.priority = priority
    }

    private func bluePlane(_ image: CGImage) throws -> [UInt8] {
        let w = image.width, h = image.height
        guard (1...1280).contains(w), (1...720).contains(h),
              let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                  bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
              let address = context.data?.assumingMemoryBound(to: UInt8.self) else {
            throw ResourceError.rejected("third_scene_mask_dimensions")
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        var gray = [UInt8](repeating: 0, count: w * h)
        withExtendedLifetime(context) {
            for i in gray.indices {
                let alpha = Int(address[4*i + 3])
                gray[i] = alpha == 0 ? 0 : UInt8(clamping: (255 * Int(address[4*i + 2]) + alpha/2) / alpha)
            }
        }
        return gray
    }

    package mutating func sample(_ phase: ScriptMachine.DesktopTransition,
                         raster: (ScriptLocation) throws -> CGImage) throws -> (CGImage, UInt8) {
        guard phase.priority == priority else { throw ResourceError.rejected("third_scene_capture_plane") }
        let level = Int(Int64(phase.elapsed) * 255 / Int64(phase.duration))
        if level == lastLevel, let lastFrame, phase.rule == ruleSource { return lastFrame }
        let result: (CGImage, UInt8)
        let kind: String
        if let rule = phase.rule {
            kind = "rule"
            let image = try raster(rule)
            if ruleSource != rule {
                plane = try bluePlane(image)
                ruleSource = rule
            }
            guard let plane, let threshold = TwoTexturePixel.command3Threshold(
                value: Int32(level), rawMode: phase.strength) else {
                throw ResourceError.rejected("third_scene_mask_threshold")
            }
            // The rule reveals the incoming image. The outgoing image
            // therefore uses the inverse weight as its DeviceGray alpha.
            let table = (0...255).map { sample -> UInt8 in
                255 - TwoTexturePixel.command3Mask(sample: UInt8(sample), threshold: threshold.threshold,
                                                  gain: threshold.gain, inverted: threshold.inverted)
            }
            let pixels = Data(plane.map { table[Int($0)] })
            guard let provider = CGDataProvider(data: pixels as CFData),
                  let mask = CGImage(width: image.width, height: image.height, bitsPerComponent: 8,
                      bitsPerPixel: 8, bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(),
                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider,
                      decode: nil, shouldInterpolate: true, intent: .defaultIntent),
                  let composite = previous.masking(mask) else {
                throw ResourceError.rejected("third_scene_mask_composite")
            }
            result = (composite, 255)
        } else if phase.mosaic {
            // The sentence script explicitly selects mode 4. Block size
            // is a presentation approximation pending reference footage.
            kind = "mosaic"
            let block = 1 + level / 8
            func canvas(_ w: Int, _ h: Int) throws -> CGContext {
                guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                        bytesPerRow: w*4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                    throw ResourceError.rejected("third_scene_mosaic_canvas")
                }
                return c
            }
            let reduced = try canvas(1280 / block, 720 / block)
            reduced.interpolationQuality = .high
            reduced.draw(previous, in: CGRect(x: 0, y: 0, width: reduced.width, height: reduced.height))
            guard let small = reduced.makeImage() else { throw ResourceError.rejected("third_scene_mosaic_reduce") }
            let full = try canvas(1280, 720)
            full.interpolationQuality = .none
            full.draw(small, in: CGRect(x: 0, y: 0, width: 1280, height: 720))
            guard let frame = full.makeImage() else { throw ResourceError.rejected("third_scene_mosaic_output") }
            result = (frame, UInt8(255-level))
        } else {
            kind = "overlap"
            result = (previous, UInt8(255-level))
        }
        if trace {
            let line = "third_transition=\(kind) elapsed=\(phase.elapsed) length=\(phase.duration) level=\(level) mask=\(phase.rule?.rangeSHA256 ?? "-") mode=\(phase.strength) priority=\(priority)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        lastLevel = level
        lastFrame = result
        return result
    }
}
