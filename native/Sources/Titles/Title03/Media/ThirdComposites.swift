import Foundation
import CoreGraphics
import MangekyouCore

/// These draws retain the script's host priority as a unit. A capture
/// and a visible frame go through the same compositor.
package struct ThirdDraw: Sendable {
    package enum Blend: Sendable { case normal, add, invert, multiply }
    package let image: CGImage
    package let rect: CGRect
    package let alpha: UInt8
    package var blend: Blend = .normal
    package var mirrored = false
}

package final class ThirdComposites {
    private let trace: Bool
    package init(trace: Bool) { self.trace = trace }

    package static let interlude = "1d3177c821779f885768697252a30904d3b366ea69607aa640a242a6d0e2377a"
    private static let characterFade = "8ce147d6ef32c02494e42338acde54015c16cdd672c25572e3484672bd9af6d0"
    private static let rotatingCut = "bef37b56b11bc7752f8954c4b9e72d8a60aeb58c1e04bf94ba5cff5e550bff5f"
    private static let cuts: Set<String> = [
        characterFade,
        "01cdc591edd0d39c7598c1b0cac7c48e7dfe76baac1f10f835fe3072b5a4c968",
        "24ac09bd286e1e14b351e018071f1d0ba9e26af4ebe147cafa7d06f0b6637a7d",
        "621cf05680995ce9a84f940984d007d3ff4819a794a9f02d37b533337c25d3c4",
        "38787d284974d8a02f126a3b0d99f3bc00bc107e936a0c509cf7acf5a277c583",
        "2972166a30e0f3499ddd1b5f005c2ec1e5e31f28717659ce141b6925e76a9c21",
        "2ab7382c4438c3d43bda66db1e1f67e2c4dd08b12038b92e4f3c16262ad15e72",
        rotatingCut,
        "85cc78ab567e3ef2d856e717f83694ed2388a8ba424a4bdf2c01e55dfe4d9bb4"
    ]
    private static let crossfades: Set<String> = [
        "d1a6d14983b67adda173010aea9f7c4c3138767fbf768dd5695ce6cd8baf1685",
        "bec439059b878c98dba37969b30e1cd87e689a385ada55d908d9aa5ed74ca786"
    ]
    private static let flashes: Set<String> = [
        "fec9d49e9c5fe248bb6ec76d6c60b87f93c87ed70533a9c829c6e8621d811370",
        "dea47b18a5dac17a733523ca0a8c00167bf24217b168bf5330e8f11097f0d354",
        "1ac81465631f953bcd762639ea41a940a5c9ae1bc42ce438fdf776a88f4ab497",
        "7f71b227e46a73da8b74bb720dafc1875ff971eaf85e1dc10a12a5a9a51e69c1"
    ]
    private static let basic = "1e24b54a80240c3a8727c9ea7185fb0ceb6f04fd1ef38aab8c9b0788d59a8c86"
    private static let pulseSmall = "5cdd8ed623f8b3f0183897a08428984c9be1fb2c49a6f1fe3c4ef4ccdab3c808"
    private static let pulseLarge = "e98042742167ae3c016759a7070dca1ef991afd5a8a22904a9b3328a19b7ed1e"
    private static let pulse = "dc5e2eabcc43b02d418d77a9ec72cbeba59ce966a926269fddb05396a9a87221"
    private static let emptyTail = "38787d284974d8a02f126a3b0d99f3bc00bc107e936a0c509cf7acf5a277c583"

    private var lastSource: String?
    private var linePair: (a: [[SIMD4<UInt8>]], b: [[SIMD4<UInt8>]])?
    private var sampledLines: (UInt8, CGImage)?

    package static func supports(_ layer: ScriptMachine.StaticImageLayer) -> Bool {
        let id = layer.resource.sourceSHA256
        return id == interlude || cuts.contains(id) || flashes.contains(id) || crossfades.contains(id) ||
            [pulse, pulseSmall, pulseLarge].contains(id) || (id == basic && layer.selectedMember == 8)
    }

    package static func active(_ layer: ScriptMachine.StaticImageLayer) -> Bool {
        guard supports(layer), let elapsed = layer.motionElapsedTicks, layer.motionIsAdvancing else { return false }
        let digest = layer.resource.sourceSHA256
        if crossfades.contains(digest) { return true }
        if digest == interlude { return elapsed < 4750 }
        if digest == pulse { return elapsed < 353 }
        if digest == pulseSmall || digest == pulseLarge { return elapsed < 1000 }
        if digest == characterFade || digest.hasPrefix("85cc78ab") { return elapsed < 21_000 }
        return elapsed < 3500
    }

    package func resolve(_ layer: ScriptMachine.StaticImageLayer, recipe: ScriptImageRecipe, white: CGImage,
                 raster: (ScriptLocation) throws -> CGImage,
                 bytes: (ScriptLocation) throws -> Data) throws -> [ThirdDraw] {
        let source = layer.resource
        let id = source.sourceSHA256
        guard source.byteOffset == 0, id == source.rangeSHA256, let tick = layer.motionElapsedTicks,
              let member = layer.selectedMember, tick >= 0, layer.filterOverrides.isEmpty,
              !layer.requiresThirdTransform else { throw ResourceError.rejected("third_composite_state") }
        let sx = CGFloat(layer.fractionalScalePercent?.x ?? Float(layer.scaleXPercent)) / 100
        let sy = CGFloat(layer.fractionalScalePercent?.y ?? Float(layer.scaleYPercent)) / 100
        let origin = CGAffineTransform(translationX: CGFloat(layer.x), y: CGFloat(layer.y)).scaledBy(x: sx, y: sy)
        let canvas = origin.translatedBy(x: -12.8 * CGFloat(layer.alignmentXPercent),
                                         y: -7.2 * CGFloat(layer.alignmentYPercent))
        if [Self.pulse, Self.pulseSmall, Self.pulseLarge].contains(id) {
            guard let texture = layer.boundTextureLocations[0] else {
                throw ResourceError.rejected("third_pulse_capture")
            }
            let image = try raster(texture)
            let big = id == Self.pulseLarge
            // These three timeline families reuse the previous frame.
            // Two actions also draw an unscaled background at full opacity.
            let w = CGFloat(image.width), h = CGFloat(image.height)
            let spans: [(Int32,Int32)] = big ? [(0,463),(80,463),(140,463),(210,463)] :
                [(0,233),(60,id == Self.pulseSmall ? 213 : 233),(120,233)]
            var parts: [ThirdDraw] = []
            if id != Self.pulse {
                let rect = CGRect(x: -w/2, y: -h/2, width: w, height: h).applying(origin)
                parts.append(ThirdDraw(image: image, rect: rect, alpha: 255))
            }
            for (start, duration) in spans where tick >= start && tick < start + duration {
                let progress = CGFloat(tick - start) / CGFloat(duration)
                let k = 1 + progress * (big ? 1 : 0.1)
                let rect = CGRect(x: -w*k/2, y: -h*k/2, width: w*k, height: h*k)
                let opacity = UInt8(clamping: Int((102 * (1 - progress)).rounded(.toNearestOrEven)))
                parts.append(ThirdDraw(image: image, rect: rect.applying(origin), alpha: opacity, blend: .add))
            }
            return parts
        }
        let fade = Self.crossfades.contains(id)
        let t = fade && tick >= 150 ? 6 + (tick - 150) % 144 : tick
        guard let keys = recipe.motionKeys(source, selectedMember: member, time: t) else {
            throw ResourceError.rejected("third_composite_clock")
        }
        let visible = keys.filter { $0.type != 0 && !recipe.isEmptyFlashTexture($0, layer: layer) }
        guard !visible.isEmpty else { return [] }
        if id == Self.interlude {
            return try chapter(visible, at: tick, layer: layer, recipe: recipe, host: canvas, raster: raster)
        }
        if fade {
            guard visible.count == 1, let key = visible.first,
                  key.type == 9 && key.texture_numbers == [0, 1],
                  let transfer = key.sampledDualTransferValue.flatMap(UInt8.init(exactly:)),
                  let alpha = recipe.composedOpacity(texture: key, states: []) else {
                throw ResourceError.rejected("third_line_transition")
            }
            if lastSource != id { lastSource = id; linePair = nil; sampledLines = nil }
            let image = try rays(transfer, source: source, recipe: recipe, bytes: bytes)
            let rect = CGRect(x: -640, y: -360, width: 1280, height: 720).applying(origin)
            return [.init(image: image, rect: rect, alpha: alpha, blend: layer.imageBlendMode == 7 ? .add : .normal)]
        }
        var layers = [ThirdDraw]()
        for key in visible {
            guard let alpha = recipe.composedOpacity(texture: key, states: []) else {
                throw ResourceError.rejected("third_composite_opacity")
            }
            if key.type == 1 {
                if Self.flashes.contains(id), let fill = recipe.whiteFlashPreview(key, container: source) {
                    let box = CGRect(x: 0, y: 0, width: Int(fill.size.x), height: Int(fill.size.y))
                    layers.append(.init(image: white, rect: box.applying(canvas), alpha: fill.alpha,
                                        blend: fill.additive ? .add : .normal))
                } else if id == Self.basic && member == 8 && [51750, 52190].contains(key.offset) {
                    // Host-side approximation for the Shock negative flash.
                    // The sample JPEG track is disabled in the script flags.
                    let box = CGRect(x: 0, y: 0, width: 1280, height: 720)
                    layers.append(.init(image: white, rect: box.applying(canvas), alpha: alpha, blend: .invert))
                } else { throw ResourceError.rejected("third_composite_color") }
                continue
            }
            guard key.type == 4, let slot = key.texture_numbers?.first,
                  let mode = recipe.composedRasterModes(texture: key, states: []), mode.blend == 1 else {
                throw ResourceError.rejected("third_composite_texture")
            }
            if id == Self.basic, member == 8, key.offset == 49963,
               recipe.motionLayerFlags(source,selectedMember:member) == [1,0,1] { continue }
            let ref = layer.boundTextureLocations[slot] ?? recipe.embeddedTexture(source, slot: slot)?.location
            // This verified motion-only container declares slot zero with
            // type 0 and length 0 at byte 814. In the two epilogues the
            // script clears file0 before releasing the motion object. There
            // is no fallback image to draw in that state. A bound resource
            // still goes through the ordinary byte and digest checks below.
            if id == Self.characterFade, source.byteLength == 860, ref == nil, slot == 0,
               layer.boundTextureLocations.isEmpty, layer.boundRasterPreview == nil,
               (member == 0 && key.offset == 2014) || (member == 1 && key.offset == 5617) {
                if trace {
                    let line = "third_empty_motion=\(id) handle=\(layer.id) action=\(member) key=\(key.offset) slot=\(slot) tick=\(tick)\n"
                    FileHandle.standardError.write(Data(line.utf8))
                }
                continue
            }
            // The series' first two-image clip has an empty slot-2
            // descriptor. The texture is only present if the VM binds it.
            if ref == nil && slot == 2 && id == Self.emptyTail { continue }
            guard let ref else { throw ResourceError.rejected("third_composite_slot_\(slot)") }
            let image = try raster(ref)
            // This track switches its Y-axis rotation between 0 and
            // 180 degrees every 250 ms. Only a horizontal flip is needed.
            if id == Self.rotatingCut, slot == 2, [2016, 2896, 3776, 4656].contains(key.offset),
               key.transform_fields?["0xa0"] == 180, image.width == 1280, image.height == 720 {
                let box = CGRect(x: 0, y: 0, width: 1280, height: 720).applying(canvas)
                layers.append(.init(image: image, rect: box, alpha: alpha, mirrored: true))
                continue
            }
            let host = id == Self.characterFade ? origin : canvas
            guard let rect = recipe.fullTextureRectangle(key, size: CGSize(width: image.width, height: image.height),
                                                         host: host) else {
                throw ResourceError.rejected("third_composite_geometry_\(key.offset)")
            }
            layers.append(.init(image: image, rect: rect, alpha: alpha))
        }
        return layers
    }

    /// The parent uses action 0. Unlike the series' other interlude the
    /// logo here is a single literal texture. The film is a nested pair
    /// of 640 × 1000 tiles moving vertically along a 1000 ms loop.
    private func chapter(_ keys: [ScriptImageRecipe.MotionKey], at tick: Int32,
                         layer: ScriptMachine.StaticImageLayer, recipe: ScriptImageRecipe,
                         host: CGAffineTransform, raster: (ScriptLocation) throws -> CGImage) throws -> [ThirdDraw] {
        guard layer.selectedMember == 0, layer.resource.byteLength == 2_355_196 else {
            throw ResourceError.rejected("third_chapter_profile")
        }
        var result: [ThirdDraw] = []
        for key in keys.sorted(by: { ($0.transform_fields?["0xa8"] ?? 0) < ($1.transform_fields?["0xa8"] ?? 0) }) {
            guard key.type == 4, let slot = key.texture_numbers?.first,
                  let alpha = recipe.composedOpacity(texture: key, states: []),
                  let modes = recipe.composedRasterModes(texture: key, states: []) else {
                throw ResourceError.rejected("third_chapter_key_\(key.offset)")
            }
            if alpha == 0 { continue }
            switch slot {
            case 0, 1:
                guard modes.blend == 1, let source = layer.boundTextureLocations[slot]
                    ?? recipe.embeddedTexture(layer.resource, slot: slot)?.location else {
                    throw ResourceError.rejected("third_chapter_texture")
                }
                let image = try raster(source)
                let rect: CGRect
                if slot == 0 && tick < 500 {
                    let remaining = pow(1 - Double(tick) / 500, 2.4)
                    let scale = 1 + 0.1 * remaining
                    let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
                    rect = CGRect(x: 640-w/2, y: 360-50*remaining-h/2, width: w, height: h).applying(host)
                } else {
                    guard let r = recipe.fullTextureRectangle(key, size: CGSize(width: image.width, height: image.height),
                                                               host: host) else {
                        throw ResourceError.rejected("third_chapter_geometry")
                    }
                    rect = r
                }
                result.append(ThirdDraw(image: image, rect: rect, alpha: alpha))
            case 2:
                guard key.offset == 6026, modes.blend == 5,
                      let film = try recipe.memberLocation(layer.resource, named: "film.png") else {
                    throw ResourceError.rejected("third_chapter_film")
                }
                let strip = try raster(film)
                guard strip.width == 640, strip.height == 1000 else { throw ResourceError.rejected("third_chapter_film_size") }
                // Parent keys 6026 and 6466 map 0...3750 to 0...3000 ms.
                // Child keys 231 and 393 translate 0...-2200 per cycle.
                let phase = (CGFloat(tick) * 3000 / 3750).truncatingRemainder(dividingBy: 1000)
                let parent = host.translatedBy(x: 640, y: 360).scaledBy(x: 2.1, y: 2)
                for y in [CGFloat(0), 2200] {
                    let local = CGRect(x: -672, y: y-360-2.2*phase, width: 1344, height: 2200)
                    let rect = local.applying(parent)
                    if rect.intersects(CGRect(x: 0, y: 0, width: 1280, height: 720)) {
                        result.append(ThirdDraw(image: strip, rect: rect, alpha: alpha, blend: .multiply))
                    }
                }
            default: throw ResourceError.rejected("third_chapter_unknown_slot")
            }
        }
        return result
    }

    // Same straight-BGRA transfer as the fifth-title compositor.
    private func rays(_ transform: UInt8, source: ScriptLocation, recipe: ScriptImageRecipe,
                      bytes: (ScriptLocation) throws -> Data) throws -> CGImage {
        if let sampledLines, sampledLines.0 == transform { return sampledLines.1 }
        let width = 1280, height = 720
        if linePair == nil {
            func load(_ slot: Int32) throws -> [[SIMD4<UInt8>]] {
                guard let member = recipe.embeddedTexture(source, slot: slot) else {
                    throw ResourceError.rejected("third_lines_texture")
                }
                let pixels = try ResourceImage.straightPNGPixels(bytes(member.location))
                guard pixels.count == height, pixels.allSatisfy({ $0.count == width }) else {
                    throw ResourceError.rejected("third_lines_dimensions")
                }
                return pixels
            }
            linePair = try (load(0), load(1))
        }
        guard let pair = linePair else { throw ResourceError.rejected("third_lines_pair") }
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
            throw ResourceError.rejected("third_lines_frame")
        }
        sampledLines = (transform, image)
        return image
    }
}
