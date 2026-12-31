import CoreGraphics
import Foundation
import MangekyouCore

/// V11 textures can be local movies. The owner and slot identities are
/// required together. A layer's action time is distinct from the movie PTS.
struct FifthMotionVideo: Sendable {
    typealias Layer = ScriptMachine.StaticImageLayer
    enum Track: String, Sendable { case side, pulse, gallery }
    let track: Track
    let movie: ScriptLocation
    let tick: Int32

    init?(_ layer: Layer) {
        guard !layer.isTheoraResource, layer.selectedMember == 0,
              let time = layer.motionElapsedTicks, time >= 0,
              layer.boundTextureLocations.count == 1, let bound = layer.boundTextureLocations[0],
              let name = layer.boundTextureNames[0],
              let binding = V11MotionVideoBinding.resolve(owner:layer.resource,name:name),
              binding.matches(bound) else { return nil }
        switch layer.resource.sourceSHA256 {
        case "a5a0bf7e434e0d1a063d9f73bed99cffca03ac9301d2910580503accc9eceb07": track = .side
        case "dc5e2eabcc43b02d418d77a9ec72cbeba59ce966a926269fddb05396a9a87221": track = .pulse
        case "8b07a4fd40ec2b7790a6a31b99f8c810caad39f9c4c5191944edaf049526c0a5": track = .gallery
        default: return nil
        }
        movie = bound
        tick = time
    }

    var childTime: Int32 {
        switch track {
        case .side: return min(750,tick) * 800 / 750
        case .gallery: return min(tick,44_966)
        case .pulse: return 0
        }
    }

    func display(_ image: CGImage, layer: Layer) throws -> [FifthDraw] {
        guard image.width == 1280, image.height == 720, layer.filterOverrides.isEmpty,
              !layer.unappliedTransform || (layer.fractionalScalePercent != nil &&
                 layer.unappliedTransformReasons == ["placement_scale_transition"]) else {
            throw ResourceError.rejected("fifth_motion_video_transform")
        }
        let sx = CGFloat(layer.fractionalScalePercent?.x ?? Float(layer.scaleXPercent)) / 100
        let sy = CGFloat(layer.fractionalScalePercent?.y ?? Float(layer.scaleYPercent)) / 100
        let host = CGAffineTransform(translationX:CGFloat(layer.x),y:CGFloat(layer.y)).scaledBy(x:sx,y:sy)
        if track == .pulse {
            // Three overlapping 233-ms spans, offset by 60 ms each, select
            // the same first frame. The type-5 marker has no raster.
            var output:[FifthDraw] = []
            for start: Int32 in [0,60,120] where tick >= start && tick < start + 233 {
                let progress = CGFloat(tick-start)/233
                let alpha = UInt8(clamping:Int((102*(1-progress)).rounded(.toNearestOrEven)))
                let scale = 1 + progress * 0.1
                let box = CGRect(x:-640*scale,y:-360*scale,width:1280*scale,height:720*scale)
                output.append(FifthDraw(image:image,rect:box.applying(host),alpha:alpha,blend:3))
            }
            return output
        }
        let fade: Int32 = track == .side ? 750 : 44_966
        guard tick < fade+500 else { return [] }
        let opacity = UInt8(clamping:Int((255*Double(min(500,fade+500-tick))/500).rounded(.toNearestOrEven)))
        let box = CGRect(x:-12.8*CGFloat(layer.alignmentXPercent),y:-7.2*CGFloat(layer.alignmentYPercent),
                         width:1280,height:720)
        return [FifthDraw(image:image,rect:box.applying(host),alpha:opacity,
                          blend:layer.imageBlendMode == 7 ? 3 : 1)]
    }
}

extension FifthMotionVideo {
    static let frameRate: Int64 = 30

    static func titleClip(_ container: Data, source: ScriptLocation,
                          part: (offset: Int, length: Int, sha256: String)) throws -> Data {
        guard source.sourceSHA256 == FifthTitleScene.background,
              part.offset == 5_612_531, part.length == 3_299_259, part.offset + part.length <= container.count,
              part.sha256 == "5a9a7153d6fb4b1de8052f83ac659e2ddfcef65e9deab04852773262d4351407" else {
            throw ResourceError.rejected("fifth_title_stream_member")
        }
        let bytes = container.subdata(in: part.offset..<(part.offset + part.length))
        guard bytes.sha256Hex == part.sha256 else { throw ResourceError.rejected("fifth_title_stream_digest") }
        return bytes
    }

    static func frameCount(_ source: ScriptLocation, bytes: Data, height: Int, embedded: Bool) throws -> Int64 {
        if embedded {
            guard height == 720 else { throw ResourceError.rejected("fifth_title_stream_dimensions") }
            return 300
        }
        if source.sourceSHA256 == "0e4e9364c1b179729a6d0357e3b1c57910e36022c6dacdbd83d12a97dbc429fa" {
            return 1349
        }
        let ticks = try ScriptMovieHeader.standaloneTheoraDuration(bytes, allowsVorbis: true)
        let count = Int64((Double(ticks) * Double(frameRate) / 1000).rounded())
        guard (30...540).contains(count) else { throw ResourceError.rejected("fifth_scene_movie_clock") }
        return count
    }
}
