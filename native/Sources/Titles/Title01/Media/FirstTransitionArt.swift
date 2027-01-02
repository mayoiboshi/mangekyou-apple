import Accelerate
import CoreGraphics
import Foundation
import MangekyouCore

/// The 01 rule images are opaque 1280 × 720 DPNG grayscale rasters. Decode
/// one plane once per transition. The lookup table is only 256 bytes per
/// frame and the other color planes never cross the CPU for a dissolve.
package struct FirstTransitionMask: Sendable {
    private let values: Data
    private let width, height: Int

    package init(image: CGImage) throws {
        width = image.width
        height = image.height
        guard width == 1280, height == 720,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ResourceError.rejected("first_transition_mask_dimensions")
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let pixels = context.data else { throw ResourceError.rejected("first_transition_mask_data") }
        var plane = Data(count: width * height)
        let result = plane.withUnsafeMutableBytes { output -> vImage_Error in
            var source = vImage_Buffer(data: pixels, height: 720, width: 1280, rowBytes: 1280 * 4)
            var destination = vImage_Buffer(data: output.baseAddress, height: 720, width: 1280, rowBytes: 1280)
            return vImageExtractChannel_ARGB8888(&source, &destination, 0, vImage_Flags(kvImageNoFlags))
        }
        guard result == kvImageNoError else { throw ResourceError.rejected("first_transition_mask_extract") }
        values = plane
    }

    /// The parameter controls the width of the soft edge. Its exact
    /// Windows rounding is unverified. Device masks use 0 to keep the
    /// outgoing pixel and 255 to reveal the incoming one.
    static func table(progress: Double, power: Int32) -> [UInt8] {
        let width = Double(1 << min(8, max(0, Int(power))))
        let front = min(1, max(0, progress)) * (255 + width)
        return (0...255).map { value in
            UInt8(clamping: Int(((front - Double(value)) * 255 / width).rounded()))
        }
    }

    package func applying(to image: CGImage, progress: Double, power: Int32) throws -> CGImage {
        guard image.width == width, image.height == height, progress.isFinite else {
            throw ResourceError.rejected("first_transition_mask_target")
        }
        let lookup = Self.table(progress: progress, power: power)
        var alpha = Data(count: values.count)
        let result = values.withUnsafeBytes { input -> vImage_Error in
            alpha.withUnsafeMutableBytes { output -> vImage_Error in
                var source = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: input.baseAddress),
                    height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
                var destination = vImage_Buffer(data: output.baseAddress, height: source.height,
                                             width: source.width, rowBytes: width)
                return vImageTableLookUp_Planar8(&source, &destination, lookup, vImage_Flags(kvImageNoFlags))
            }
        }
        guard result == kvImageNoError, let data = CGDataProvider(data: alpha as CFData),
              let mask = CGImage(maskWidth: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                                 bytesPerRow: width, provider: data, decode: nil, shouldInterpolate: false),
              let layer = image.masking(mask) else {
            throw ResourceError.rejected("first_transition_mask_composition")
        }
        return layer
    }
}

/// A transition motion's editor texture is a placeholder for the live
/// captured scene. Sample only its authored keys; never show that texture.
package struct FirstTransitionMotion: Sendable {
    package struct Plane: Sendable {
        package let opacity: UInt8
        package let scaleX, scaleY: Double
    }
    private enum Motion: String, Sendable {
        case title = "ecc05ed6693f6c188533c71df58120b0f60dfca9d35bb3e735f985b14f504cfa"
        case zoom = "34a084e9725e4a2f7b7a992261b406ca2f9daef1a61ad2ce4f7d910c2e6e18a2"
        case echoes = "1c140fb838b7799c30a11dd7ec2540281ab9cd83d54884b898cc803bd107f9c1"
    }

    private let motion: Motion
    private let tracks: [[ScriptImageRecipe.MotionKey]]
    package let duration: Int32
    package var isTitle: Bool { motion == .title }

    package init(source: ScriptLocation, recipe: ScriptImageRecipe) throws {
        guard let motion = Motion(rawValue: source.sourceSHA256),
              source.byteOffset == 0, source.rangeSHA256 == source.sourceSHA256 else {
            throw ResourceError.rejected("first_transition_animation_source")
        }
        recipe.ensureParsed(container: source)
        guard let layers = recipe.validTimelines[source.sourceSHA256]?[0],
              let flags = recipe.motionLayerFlags(source, selectedMember: 0), layers.count == flags.count else {
            throw ResourceError.rejected("first_transition_animation_tracks")
        }
        let tracks = layers.enumerated().compactMap { index, layer -> [ScriptImageRecipe.MotionKey]? in
            guard flags[index] == 1, layer.count >= 2 else { return nil }
            let key = layer[0]
            guard key.type == (motion == .title ? 1 : 4) else { return nil }
            return layer
        }
        guard !tracks.isEmpty, tracks.count <= 8,
              tracks.allSatisfy({ $0[0].time >= 0 && $0[1].time > $0[0].time }) else {
            throw ResourceError.rejected("first_transition_animation_layout")
        }
        self.motion = motion
        self.tracks = tracks
        // Title has no declared member duration, but the white track has
        // its own clock. The scenario animations are timed by eff.fdi.
        let member = recipe.motionDurationInputs(source)?.duration ?? 0
        self.duration = member > 0 ? member : tracks[0][1].time
    }

    package func sample(at elapsed: Int32) throws -> [Plane] {
        var result: [Plane] = []
        for track in tracks {
            let key = track[0], next = track[1]
            guard elapsed >= key.time, elapsed < next.time || isTitle else { continue }
            let fraction = min(1, Float(elapsed - key.time) / Float(next.time - key.time))
            guard let start = key.literal_opacity_input else {
                throw ResourceError.rejected("first_transition_alpha")
            }
            var opacity = start
            if let mode = key.opacity_mode_input, mode != 0 {
                guard let end = next.literal_opacity_input,
                      let t = ScriptImageRecipe.interpolationProgress(mode, fraction: fraction,
                                                                     strength: key.position_strength_input) else {
                    throw ResourceError.rejected("first_transition_alpha_interpolation")
                }
                opacity = UInt8(clamping: Int((Float(start) + (Float(end) - Float(start)) * t).rounded()))
            }
            if isTitle {
                result.append(Plane(opacity: opacity, scaleX: 1, scaleY: 1))
                continue
            }
            guard key.texture_numbers?.first == 0, key.literalAnchorRatio?.x == 0.5,
                  key.literalAnchorRatio?.y == 0.5, key.transform_fields?["0x84"] == 640,
                  key.transform_fields?["0x88"] == 360 else {
                throw ResourceError.rejected("first_transition_capture_anchor")
            }
            let t: Float
            if let mode = key.position_mode_input, mode != 0 {
                guard let value = ScriptImageRecipe.interpolationProgress(mode, fraction: fraction,
                                                                         strength: key.position_strength_input) else {
                    throw ResourceError.rejected("first_transition_zoom_interpolation")
                }
                t = value
            } else { t = 0 }
            func scale(_ name: String) throws -> Double {
                guard let a = key.transform_fields?[name], let b = next.transform_fields?[name],
                      (1...400).contains(a), (1...400).contains(b) else {
                    throw ResourceError.rejected("first_transition_zoom_scale")
                }
                return (Double(a) + Double(b - a) * Double(t)) / 100
            }
            result.append(Plane(opacity: opacity, scaleX: try scale("0x90"), scaleY: try scale("0x94")))
        }
        return result
    }
}
