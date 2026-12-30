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

enum FifthEffect: String {
    case symbol = "a8f03fddcebe325fa03389283aea608c17736f71786671c20476dd43bec9fe9d"
    case interlude = "16b13a23f6d665e298627e87e10569b293fd561fa69c4cd265a9bf1d04109a34"
    case whiteFlash = "dea47b18a5dac17a733523ca0a8c00167bf24217b168bf5330e8f11097f0d354"
    case layeredFlash = "1ac81465631f953bcd762639ea41a940a5c9ae1bc42ce438fdf776a88f4ab497"
    case additiveFlash = "7f71b227e46a73da8b74bb720dafc1875ff971eaf85e1dc10a12a5a9a51e69c1"
    case firstCutin = "38787d284974d8a02f126a3b0d99f3bc00bc107e936a0c509cf7acf5a277c583"
    case layeredCutin = "2972166a30e0f3499ddd1b5f005c2ec1e5e31f28717659ce141b6925e76a9c21"
    case photos = "5233b6e2dd0143b5ca25c9a8007689830679176adb7f6d34d84895be3442d98b"
    case regularFlash = "fec9d49e9c5fe248bb6ec76d6c60b87f93c87ed70533a9c829c6e8621d811370"
    case whiteout = "19c2c0c204442a0dc9abd2fc98741ed7a9394f6b171b6a703c5338328c569a99"
    case circularBorder = "4255013428b54ba1f46a02ea20b15132fa7c3aab9ffea09b8ee7785cee18b693"
    case bars = "214a30cc24ba75c16d1e1464467c42cbf4867739a3704ad985a6e3efbfddb983"
    case horizontalRight = "fb9c2885423311a5ac358add00fa88e3156554416b8404c7e3ff24438c3f7ba2"
    case horizontal = "3e33390a1bfaf1ca5573c9a30105c359be78c2c1b4af8349d7be74216faf7298"
    case vertical = "88e81e47401c1c4ad6affa5e3b2cb43eb4166c6392a0b5b72f057938296022d0"
    case rays = "488462b39df28fe5047727fb8c2733eb2efc3cd88ec85028d2cc7e8d91a03d34"
    case crossfade = "bec439059b878c98dba37969b30e1cd87e689a385ada55d908d9aa5ed74ca786"
    case sparkles = "bb297c92506e370c3863b5b4b29f3648cfc396c6edfc860ff8a392cbe02cc879"
    case hearts = "32b2975574e41d3438cb984d75c0538c2a544569d4219732f005f23163ccd6e2"
    case lights = "459451f2941056c8f1bbd09bc3bdb4f9fc503ee756074cbf150b9393a7babb24"
    case portrait = "52d65f9113d5c32e62800398ffcda3a3046a248e9c6098fa5cb583dfc86fdc11"

    init?(_ layer: ScriptMachine.StaticImageLayer) {
        guard let effect = Self(rawValue: layer.resource.sourceSHA256),
              effect != .portrait || layer.selectedMember == 35 else { return nil }
        self = effect
    }

    /// Literal jumps in the separately stored ablayer21 clocks. The
    /// ablayer18 motion sampler already consumes its inline jump table.
    func sampleTime(_ tick: Int32, member: Int32) -> Int32 {
        switch self {
        case .portrait: return min(tick, 300)
        case .symbol where (8...10).contains(member): return tick % 1000
        default: return tick
        }
    }
}

/// Holds only the two line textures, the 12-frame symbol clip and particle
/// layouts. All decoded assets are confined to the owning player session.
final class FifthEffectCache {
    private typealias Point = (x: CGFloat, y: CGFloat, phase: Int32, alpha: UInt8, action:Int32)
    private var layouts: [String: [Point]] = [:]
    private var clip: [CGImage] = []
    private let interval = FifthInterlude()
    private var linePair: (a: [[SIMD4<UInt8>]], b: [[SIMD4<UInt8>]])?
    private var sampledLines: (UInt8, CGImage)?
    private var validatedEntrance: ScriptLocation?

    private func rays(_ transform: UInt8, source: ScriptLocation, recipe: ScriptImageRecipe,
                      bytes: (ScriptLocation) throws -> Data) throws -> CGImage {
        if let sampledLines, sampledLines.0 == transform { return sampledLines.1 }
        let width = 1280, height = 720
        if linePair == nil {
            func load(_ slot: Int32) throws -> [[SIMD4<UInt8>]] {
                guard let member = recipe.embeddedTexture(source, slot: slot) else {
                    throw ResourceError.rejected("fifth_lines_texture")
                }
                let pixels = try ResourceImage.straightPNGPixels(bytes(member.location))
                guard pixels.count == height, pixels.allSatisfy({ $0.count == width }) else {
                    throw ResourceError.rejected("fifth_lines_dimensions")
                }
                return pixels
            }
            linePair = try (load(0), load(1))
        }
        guard let pair = linePair else { throw ResourceError.rejected("fifth_lines_pair") }
        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { buffer in
            let target = buffer.bindMemory(to: SIMD4<UInt8>.self)
            for y in 0..<height {
                let a = pair.a[y], b = pair.b[y]
                for x in 0..<width {
                    let pixel = TwoTexturePixel.crossfade(SIMD4<Int16>(clamping: a[x]), SIMD4<Int16>(clamping: b[x]), value: transform)
                    target[y * width + x] = SIMD4<UInt8>(clamping: SIMD4(pixel.z, pixel.y, pixel.x, pixel.w))
                }
            }
        }
        guard let provider = CGDataProvider(data: data as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw ResourceError.rejected("fifth_lines_frame")
        }
        sampledLines = (transform, image)
        return image
    }

    /// Each nested symbol is independently clocked. Its position is
    /// relative to the host, with a centered anchor on the child PNG.
    private func symbol(_ member: Int32, t: Int32, source: ScriptLocation, recipe: ScriptImageRecipe,
                        assets: SafeDirectory, ffmpeg: URL, texture: (String) throws -> CGImage,
                        host: CGAffineTransform) throws -> [FifthDraw] {
        let image: CGImage
        var x: CGFloat = 0, y: CGFloat = 0, sx: CGFloat = 1, sy: CGFloat = 1
        var rotation: Double = 0, alpha: UInt8 = 255
        switch member {
        case 1:
            image = try texture("怒り_1.png")
            rotation = (t / 500) % 2 == 0 ? 0 : 30
        case 2:
            image = try texture(t < 2000 && t / 250 % 2 != 0 ? "喜びアニメ_2.png" : "喜びアニメ_1.png")
            x = 173; y = 33; sx = 0.8; sy = 0.9
        case 3:
            guard t < 1250 else { return [] }
            image = try texture("驚き_3.png")
            x = 43; y = -48
        case 4, 7:
            guard t < 2000 else { return [] }
            image = try texture(member == 4 ? "汗_1.png" : "パク_1.png")
            x = 2; y = 1
        case 5, 6:
            let peak: Int32 = member == 5 ? 270 : 250
            guard t >= 150, t < peak + 2110 else { return [] }
            image = try texture(member == 5 ? "？__.png" : "びっくり_1.png")
            x = 8; y = -22
            // Position modes 3/4, strength 100. Alpha uses mode 1.
            if t < peak {
                let f = Double(t - 150) / Double(peak - 150)
                sx = 1 + 0.5 * (1 - pow(1 - f, 2.4))
                alpha = UInt8((136 * f).rounded(.toNearestOrEven))
            } else if t < peak + 200 {
                let f = Double(t - peak) / 200
                sx = 1.5 - 0.5 * pow(f, 2.4)
                alpha = UInt8((136 + 119 * f).rounded(.toNearestOrEven))
            } else if t >= peak + 860 {
                alpha = UInt8((255 * Double(peak + 2110 - t) / 1250).rounded(.toNearestOrEven))
            }
            sy = sx
        case 8...10:
            let base = ["花表情効果", "舞斗花エフェクト0", "蓮華花エフェクト0"][Int(member - 8)]
            image = try texture(base + (t < 500 ? "1.png" : "2.png"))
        case 11:
            guard t < 620 else { return [] }
            if clip.isEmpty {
                guard let range = try recipe.member(source, "キラリアニメ完成透過.ogv") else {
                    throw ResourceError.rejected("fifth_symbol_ogv")
                }
                clip = try PlayerMovie.fifthSymbol(source, assets: assets, ffmpeg: ffmpeg, range: range)
            }
            image = clip[Int(t) * 600 / 31_000]
        default: throw ResourceError.rejected("fifth_symbol_member")
        }
        let w = CGFloat(image.width) * sx, h = CGFloat(image.height) * sy
        let box = CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h)
        return [FifthDraw(image: image, rect: box.applying(host), alpha: alpha,
                          blend: member == 11 ? 4 : 1, rotation: rotation)]
    }

    /// The separately authored rightward entrance uses two additive
    /// tracks. The pinned profile contains the clocks but omits the draw
    /// keys. Their position and alpha modes are both linear. The second
    /// track returns from 4780 to the held key at 4500.
    private static func horizontalRight(_ image: CGImage, layer: ScriptMachine.StaticImageLayer,
                                        ticks: Int32) -> [FifthDraw] {
        typealias Key = (ms: Int32, x: CGFloat, alpha: CGFloat)
        func sample(_ track: [Key]) -> (CGFloat, UInt8) {
            let last = track[track.count-1]
            if ticks >= last.ms { return (last.x,UInt8(last.alpha)) }
            let i = track.lastIndex(where:{ $0.ms <= ticks }) ?? 0
            let a = track[i], b = track[i+1]
            let f = CGFloat(ticks - a.ms) / CGFloat(b.ms - a.ms)
            return (a.x + (b.x - a.x) * f, UInt8(clamping:Int((a.alpha + (b.alpha-a.alpha)*f).rounded(.toNearestOrEven))))
        }
        let sx = CGFloat(layer.fractionalScalePercent?.x ?? Float(layer.scaleXPercent))/100
        let sy = CGFloat(layer.fractionalScalePercent?.y ?? Float(layer.scaleYPercent))/100
        let host = CGAffineTransform(translationX:CGFloat(layer.x),y:CGFloat(layer.y)).scaledBy(x:sx,y:sy)
        let w = CGFloat(image.width), h = CGFloat(image.height)
        var result = [FifthDraw]()
        if ticks < 3000 {
            let (x,a) = sample([(0,331,0),(133,343,255),(2233,438,255),(3000,481,0)])
            let rect = CGRect(x:x-w*0.885,y:500-h*0.885,width:w*1.77,height:h*1.77)
            result.append(FifthDraw(image:image,rect:rect.applying(host),alpha:a,blend:3))
        }
        let (x,a) = sample([(0,-20,0),(500,0,38),(2233,0,102),(3000,0,255),(4500,0,255)])
        let rect = CGRect(x:x,y:0,width:w,height:h)
        result.append(FifthDraw(image:image,rect:rect.applying(host),alpha:a,blend:3,sampling:ticks<3000 ? 2:0))
        return result
    }

    /// The K19 container stores six literal type-4 tracks. Each has a
    /// linear scale from 120% to 100% and opacity from 255 to zero.
    private static func photoLayers(_ layer: ScriptMachine.StaticImageLayer, tick: Int32,
        recipe: ScriptImageRecipe, raster: (ScriptLocation) throws -> CGImage) throws -> [FifthDraw] {
        guard layer.selectedMember == 0 else { throw ResourceError.rejected("fifth_photos_member") }
        let schedule: [(Int32,Int32,Int32)] = [
            (1,0,1000),(0,400,1400),(2,1000,2000),(3,1500,2500),(4,2000,3000),(5,2500,4000)
        ]
        let host = layer.fifthCanvasTransform
        var draws = [FifthDraw]()
        for (slot,start,end) in schedule where tick >= start && tick < end {
            guard let member = recipe.embeddedTexture(layer.resource,slot:slot) else {
                throw ResourceError.rejected("fifth_photos_member_binding")
            }
            let image = try raster(layer.boundTextureLocations[slot] ?? member.location)
            let remaining = CGFloat(end - tick)/CGFloat(end - start)
            let scale = 1 + remaining * 0.2
            let w = CGFloat(image.width)*scale, h = CGFloat(image.height)*scale
            let rect = CGRect(x:640-w/2,y:360-h/2,width:w,height:h).applying(host)
            draws.append(FifthDraw(image:image,rect:rect,alpha:UInt8((255*remaining).rounded(.toNearestOrEven))))
        }
        return draws
    }

    private static func cutinLayers(_ keys: [ScriptImageRecipe.MotionKey],
        layer: ScriptMachine.StaticImageLayer,recipe: ScriptImageRecipe,
        raster: (ScriptLocation) throws -> CGImage) throws -> [FifthDraw] {
        let host = layer.fifthCanvasTransform
        var result = [FifthDraw]()
        for key in keys {
            guard key.type == 4, let slot = key.texture_numbers?.first, let mode = recipe.composedRasterModes(texture:key,states:[]),
                  mode.blend == 1, let opacity = recipe.composedOpacity(texture:key,states:[]) else {
                throw ResourceError.rejected("fifth_cutin_key")
            }
            let source = layer.boundTextureLocations[slot] ?? recipe.embeddedTexture(layer.resource,slot:slot)?.location
            // Slot 2 in the first clip has type and payload length zero.
            if source == nil, slot == 2, layer.resource.sourceSHA256 == FifthEffect.firstCutin.rawValue { continue }
            guard let source else { throw ResourceError.rejected("fifth_cutin_unbound_slot") }
            let image = try raster(source)
            guard let box = recipe.fullTextureRectangle(key,size:CGSize(width:image.width,height:image.height),host:host)
            else { throw ResourceError.rejected("fifth_cutin_geometry") }
            result.append(FifthDraw(image:image,rect:box,alpha:opacity,sampling:Int32(mode.sampling)))
        }
        return result
    }

    func resolve(_ effect: FifthEffect, layer: ScriptMachine.StaticImageLayer,
                 recipe: ScriptImageRecipe, assets: SafeDirectory, ffmpeg: URL,
                 pixel: (Bool) -> CGImage?, texture: (String) throws -> CGImage,
                 raster: (ScriptLocation) throws -> CGImage, bytes: (ScriptLocation) throws -> Data,
                 table: () throws -> Data?, portraitFilter: String?) throws -> [FifthDraw] {
        let source = layer.resource
        guard let tick = layer.motionElapsedTicks, tick >= 0,
              let member = layer.selectedMember,
              layer.filterOverrides.isEmpty || (effect == .portrait && portraitFilter != nil &&
                  layer.filterOverrides.count == 1 && layer.filterOverrides[0] != nil),
              !layer.unappliedTransform || (layer.fractionalScalePercent != nil &&
                      layer.unappliedTransformReasons == ["placement_scale_transition"]),
              source.rangeSHA256 == effect.rawValue, source.byteOffset == 0 else {
            throw ResourceError.rejected("fifth_effect_host_state")
        }
        if effect == .photos {
            return try Self.photoLayers(layer,tick:tick,recipe:recipe,raster:raster)
        }
        if effect == .horizontalRight {
            guard member == 0, source.byteLength == 1616,
                  let image = layer.boundTextureLocations[0] ?? layer.boundRasterPreview else {
                throw ResourceError.rejected("fifth_horizontal_right_binding")
            }
            if validatedEntrance != source {
                guard try bytes(source).sha256Hex == source.sourceSHA256 else {
                    throw ResourceError.rejected("fifth_horizontal_right_identity")
                }
                validatedEntrance = source
            }
            return try Self.horizontalRight(raster(image),layer:layer,ticks:tick)
        }
        let t = effect.sampleTime(tick, member: member)
        #if TITLE05_DESKTOP
        let sampled = recipe.fifthMotionKeys(source,member:member,ticks:tick)
        #else
        let sampled = recipe.motionKeys(source,selectedMember:member,time:t)
        #endif
        guard let keys = sampled else {
            throw ResourceError.rejected("fifth_effect_clock")
        }
        let visible = keys.filter { $0.type != 0 && !recipe.isEmptyFlashTexture($0,layer:layer) }
        if visible.isEmpty { return [] }
        let origin = CGPoint(x: Int(layer.x), y: Int(layer.y))
        let sx = CGFloat(layer.fractionalScalePercent?.x ?? Float(layer.scaleXPercent)) / 100
        let sy = CGFloat(layer.fractionalScalePercent?.y ?? Float(layer.scaleYPercent)) / 100
        let host = CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: sx, y: sy)
        func centered(_ image: CGImage, x: CGFloat, y: CGFloat, scale: CGFloat = 1) -> CGRect {
            let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
            return CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h).applying(host)
        }
        func bound() throws -> CGImage {
            guard let ref = layer.boundTextureLocations[0] ?? layer.boundRasterPreview else {
                throw ResourceError.rejected("fifth_effect_unbound")
            }
            return try raster(ref)
        }
        let key = visible[0]
        switch effect {
        case .interlude:
            return try interval.draws(visible,at:tick,layer:layer,recipe:recipe,texture:texture,raster:raster,host:host)
        case .symbol:
            guard key.type == 4, visible.count == 1, key.texture_numbers?.first == member else {
                throw ResourceError.rejected("fifth_effect_symbol_key")
            }
            return try symbol(member, t:t, source:source, recipe:recipe, assets:assets,
                              ffmpeg:ffmpeg, texture:texture, host:host)
        case .circularBorder:
            guard visible.count == 1, key.type == 4, key.texture_numbers?.first == 0,
                  let member = recipe.embeddedTexture(source,slot:0), member.name == "circle.png",
                  member.size == CGSize(width:1280,height:720),
                  let alpha = recipe.composedOpacity(texture:key,states:[]) else {
                throw ResourceError.rejected("fifth_circle_resource")
            }
            let image = try raster(layer.boundTextureLocations[0] ?? member.location)
            let anchor = host.translatedBy(x:-12.8 * CGFloat(layer.alignmentXPercent),
                                           y:-7.2 * CGFloat(layer.alignmentYPercent))
            guard let rect = recipe.fullTextureRectangle(key,size:CGSize(width:image.width,height:image.height),
                                                        host:anchor) else {
                throw ResourceError.rejected("fifth_circle_geometry")
            }
            return [FifthDraw(image:image,rect:rect,alpha:alpha,sampling:0)]
        case .bars, .regularFlash, .whiteout, .whiteFlash, .layeredFlash, .additiveFlash:
            guard let plan = recipe.solidMotionPlan(visible, container:source, member:member,
                    target:CGSize(width:1280,height:720), origin:origin,
                    alignment:SIMD2(layer.alignmentXPercent,layer.alignmentYPercent), hostOpacity:255,
                    hostBlend:layer.imageBlendMode, camera:.identity, sampling:nil) else {
                throw ResourceError.rejected("fifth_effect_solid_geometry")
            }
            return try plan.draws.map { draw in
                guard let image = pixel(draw.white) else { throw ResourceError.rejected("fifth_effect_solid") }
                return FifthDraw(image:image, rect:draw.projected, alpha:draw.opacity,
                                 blend:draw.blend == .additive ? 3 : 1, sampling:1)
            }
        case .firstCutin, .layeredCutin:
            return try Self.cutinLayers(visible,layer:layer,recipe:recipe,raster:raster)
        case .horizontalRight, .photos:
            throw ResourceError.rejected("fifth_literal_track_dispatch")
        case .horizontal, .vertical:
            let image = try bound()
            let size = CGSize(width:image.width, height:image.height)
            return try visible.sorted {
                ($0.transform_fields?["0xa8"] ?? 0) < ($1.transform_fields?["0xa8"] ?? 0)
            }.map { key in
                guard key.type == 4, key.texture_numbers?.first == 0,
                      let alpha = recipe.composedOpacity(texture:key, states:[]),
                      let modes = recipe.composedRasterModes(texture:key, states:[]),
                      [1,3,4].contains(modes.blend),
                      let rect = recipe.fullTextureRectangle(key, size:size, host:host) else {
                    throw ResourceError.rejected("fifth_effect_entrance_geometry")
                }
                return FifthDraw(image:image,rect:rect,alpha:alpha,blend:modes.blend,sampling:Int32(modes.sampling))
            }
        case .rays:
            guard visible.count == 1, key.type == 4, let slot = key.texture_numbers?.first,
                  let member = recipe.embeddedTexture(source, slot:slot),
                  let fields = key.transform_fields, let x = fields["0x84"], let y = fields["0x88"],
                  let scaleX = fields["0x90"], let scaleY = fields["0x94"], let rotation = fields["0xa4"],
                  let alpha = recipe.composedOpacity(texture:key, states:[]) else {
                throw ResourceError.rejected("fifth_effect_ray_key")
            }
            let image = try raster(member.location)
            let w = CGFloat(image.width) * CGFloat(scaleX) / 100
            let h = CGFloat(image.height) * CGFloat(scaleY) / 100
            let rect = CGRect(x:CGFloat(x) - w/2, y:CGFloat(y) - h/2, width:w, height:h)
            return [FifthDraw(image:image,rect:rect.applying(host),alpha:alpha,rotation:Double(rotation))]
        case .crossfade:
            guard visible.count == 1, key.type == 9, key.texture_numbers == [0,1],
                  let transfer = key.sampledDualTransferValue.flatMap(UInt8.init(exactly:)) else {
                throw ResourceError.rejected("fifth_effect_transfer")
            }
            let image = try rays(transfer,source:source,recipe:recipe,bytes:bytes)
            return [FifthDraw(image:image,rect:centered(image,x:0,y:0),
                              blend:layer.imageBlendMode == 7 ? 3 : 1)]
        case .hearts, .lights, .sparkles:
            #if TITLE05_DESKTOP
            guard visible.count == 1, key.type == 20 else {
                throw ResourceError.rejected("fifth_effect_emitter")
            }
            if layouts[effect.rawValue] == nil {
                layouts[effect.rawValue] = try recipe.fifthParticleLayout(source,table:table())
            }
            guard let points = layouts[effect.rawValue], points.count == (effect == .sparkles ? 80 : 25) else {
                throw ResourceError.rejected("fifth_effect_particles")
            }
            let image = try texture("particle.png")
            return points.compactMap { point in
                let age = (t % 1000 + point.phase) % 1000
                let rise = min(1,CGFloat(age) / 750)
                let fall = max(0,CGFloat(age - 750) / 250)
                let scale = 0.2 + 0.4 * rise + 0.05 * fall
                let alpha = UInt8(clamping:Int((CGFloat(point.alpha) * (rise - fall)).rounded()))
                if alpha == 0 { return nil }
                if effect == .sparkles {
                    let eased = 1 - pow(1 - rise,2.4)
                    let w = CGFloat(image.width) * 0.5 * eased
                    let h = CGFloat(image.height) * (0.1 + 0.4 * eased)
                    let rect = CGRect(x:point.x - w/2,y:point.y - h/2,width:w,height:h)
                    return FifthDraw(image:image,rect:rect.applying(host),alpha:alpha,blend:4,
                        rotation:point.action == 1 ? 45 : 0)
                }
                return FifthDraw(image:image,rect:centered(image,x:point.x,y:point.y,scale:scale),alpha:alpha,blend:4)
            }
            #else
            throw ResourceError.rejected("fifth_effect_requires_desktop_recipe")
            #endif
        case .portrait:
            guard visible.count == 1, key.type == 4, key.texture_numbers == [0] else {
                throw ResourceError.rejected("fifth_turning_portrait_key")
            }
            // Action 35 tips the bound portrait about its foot. The exact
            // perspective projection still needs a matching original frame.
            let image = try bound()
            let ramp = 1 - pow(1 - min(1, Double(t) / 200),2.4)
            let angle = t < 200 ? 90 - 100 * ramp : -10 + 10 * pow(Double(t - 200) / 100,2.4)
            let h = CGFloat(image.height) * ramp * cos(angle * .pi / 180)
            if h <= 0 { return [] }
            let box = CGRect(x:-CGFloat(image.width)/2,y:-h,width:CGFloat(image.width),height:h)
            return [FifthDraw(image:image,rect:box.applying(host))]
        }
    }
}

/// The selection animation carries a sample Frame.jpg texture. The live
/// buttons are separate script objects. The observed state keys provide a
/// 200 ms scale/opacity curve for the group, centered in the game viewport.
struct ChoiceGroupMotion: Sendable {
    static let source = "fb5447fa373ecc9aef1718d2cb2ff5f4b44f77c5e302bf88ac526cadb38208bb"
    let scale: CGFloat
    let alpha: UInt8

    init?(_ layer: ScriptMachine.StaticImageLayer, second: Bool) {
        // Both scripts use this exact group transition, at different priorities.
        guard layer.resource.sourceSHA256 == Self.source, layer.resource.rangeSHA256 == Self.source,
              layer.priority == (second ? 1500 : 2000), layer.boundTextureLocations.isEmpty, layer.boundRasterPreview == nil,
              let member = layer.selectedMember, (0...1).contains(member),
              let clock = layer.motionElapsedTicks, clock >= 0 else { return nil }
        let fraction = Double(min(200,clock)) / 200
        let remaining = member == 0 ? 1 - fraction : fraction
        scale = 1 - 0.2 * pow(remaining,3.1)
        alpha = UInt8(clamping:Int((255 * (1 - remaining)).rounded(.toNearestOrEven)) * Int(layer.opacity) / 255)
    }

    func transform(_ rect: CGRect) -> CGRect {
        CGRect(x:640 + (rect.minX - 640) * scale, y:360 + (rect.minY - 360) * scale,
            width:rect.width * scale, height:rect.height * scale)
    }
}

extension ScriptMachine.StaticImageLayer {
    var fifthCanvasTransform: CGAffineTransform {
        let sx = CGFloat(fractionalScalePercent?.x ?? Float(scaleXPercent))/100
        let sy = CGFloat(fractionalScalePercent?.y ?? Float(scaleYPercent))/100
        return CGAffineTransform(translationX:CGFloat(x),y:CGFloat(y)).scaledBy(x:sx,y:sy)
            .translatedBy(x:-12.8*CGFloat(alignmentXPercent), y:-7.2*CGFloat(alignmentYPercent))
    }
}
