import Foundation
import CoreGraphics
import MangekyouCore

/// The two early ABMP title scenes use the same logo and different cameras.
/// The recipe contains only verified member ranges and numeric motion inputs.
struct SecondTitleScene: Decodable, Sendable {
    typealias Reference = ImageMemberRecipe.FrameReference
    typealias Pixel = SIMD4<UInt8>
    typealias Raster = [[Pixel]]

    struct Sprite: Decodable, Sendable {
        let start: [Float]
        let end: [Float]
    }
    struct Emitter: Decodable, Sendable {
        let first: [Float]
        let second: [Float]
        let pose: [Float]
        let colors: [UInt32]
        let period: Int
        let offset: Int
        let alpha: UInt8
        let seed: UInt32
        let blend: Int
    }

    let model: Reference?
    let surface: Reference
    let logo: Reference
    let mask: Reference
    let sprite: Reference
    let emitters: [Emitter]
    let variants: [Sprite]
    let camera: [[Double]]?
    let scroll: [Int]?
    let logoX, logoY, logoStart, logoEnd, logoDuration, maskDuration: Int
    let maskMode: UInt32

    static let curved = "52a631c4618056017689cf987f913eb6285996195b8fd753a978d85e16121a73"
    static let flat = "9ccf304595fdbb8f481f9f9de8e0e77e20e5be8af81dd427cebdf8296ba7a1a4"

    private func payload(_ member: Reference, in data: Data) throws -> Data {
        guard member.offset > 0, member.length > 0, member.offset <= data.count,
            member.length <= data.count - member.offset
        else {
            throw ResourceError.rejected("title02_member_bounds")
        }
        let value = data.subdata(in: member.offset..<member.offset + member.length)
        guard value.sha256Hex == member.sha256 else { throw ResourceError.rejected("title02_member_identity") }
        return value
    }

    func render(
        data: Data, time: Int, pointer: Int32?, table: Data?,
        cache: ScriptImageRecipe.TexturePixelsCache, localizedLogo: Data?
    ) throws -> Raster {
        let background = try cache.pixels(key: "jpeg:" + surface.sha256) {
            try ResourceImage.decode(payload(surface, in: data)).opaqueCanvas(over: CGColor(gray: 0, alpha: 1))
        }
        guard background.first?.count == 1280, time >= 0 else {
            throw ResourceError.rejected("title02_background_size")
        }
        var canvas: Raster
        if let model, let camera, background.count == 1440 {
            canvas = try projectModel(
                payload(model, in: data), texture: background,
                camera: camera, tick: pointer ?? 500)
        } else if let scroll, scroll.count == 3, scroll[2] == 4000,
            scroll[0] == 0, scroll[1] == -275, background.count == 1004
        {
            let fraction = min(1, Double(time) / Double(scroll[2]))
            let top = Int((-Double(scroll[1]) * (1 - pow(1 - fraction, 1.7))).rounded())
            canvas = Array(background[top..<top + 720])
        } else {
            throw ResourceError.rejected("title02_background_profile")
        }

        let petal = try cache.pixels(key: "png:" + sprite.sha256) {
            try ResourceImage.straightPNGPixels(payload(sprite, in: data))
        }
        try particles(time: time, texture: petal, table: table, canvas: &canvas)
        if time >= logoStart {
            let marks = try cache.pixels(key: (localizedLogo == nil ? "png:" : "zh:") + logo.sha256) {
                if let localizedLogo { return try ResourceImage.straightPNGPixels(localizedLogo) }
                return try ResourceImage.straightPNGPixels(payload(logo, in: data))
            }
            let matte = try cache.pixels(key: "mask:" + mask.sha256) {
                let bytes = try payload(mask, in: data)
                do { return try ResourceImage.straightPNGPixels(bytes) } catch ResourceError.rejected(
                    "unsupported_straight_texture_layout")
                {
                    let image = try ResourceImage.decode(bytes)
                    guard [.none, .noneSkipFirst, .noneSkipLast].contains(image.image.alphaInfo) else {
                        throw ResourceError.rejected("title02_matte_alpha")
                    }
                    return try image.opaqueCanvas(over: CGColor(gray: 0, alpha: 1))
                }
            }
            try drawLogo(time: time, source: marks, mask: matte, canvas: &canvas)
        }
        return canvas
    }

    private func drawLogo(time: Int, source: Raster, mask: Raster, canvas: inout Raster) throws {
        guard (0...1280).contains(logoX), (0...720).contains(logoY),
            (0...6000).contains(logoStart), logoEnd > logoStart, logoEnd <= 8000,
            maskDuration == 1000, logoDuration == 1500, maskMode == 3,
            source.first?.count == 672, source.count == 270, mask.first?.count == 256, mask.count == 256
        else {
            throw ResourceError.rejected("title02_logo_profile")
        }
        let tick = min(logoDuration, (time - logoStart) * logoDuration / (logoEnd - logoStart))
        let ramp = Int32((255 * min(1, Double(tick) / Double(maskDuration))).rounded(.toNearestOrEven))
        guard let mode = TwoTexturePixel.command3Threshold(value: ramp, rawMode: maskMode) else {
            throw ResourceError.rejected("title02_logo_transfer")
        }
        for y in 0..<270 {
            let dy = logoY - 135 + y
            guard canvas.indices.contains(dy) else { continue }
            let row = source[y], fade = mask[y * 256 / 270]
            for x in 0..<672 {
                let dx = logoX - 336 + x
                let color = row[x]
                guard color.w > 0, (0..<1280).contains(dx) else { continue }
                let sample = TwoTexturePixel.command3Mask(
                    sample: fade[x * 256 / 672].x, threshold: mode.threshold,
                    gain: mode.gain, inverted: mode.inverted)
                let alpha = Int(color.w) * ((Int(sample) >> 1) + (Int(sample) >> 7)) >> 7
                canvas[dy][dx] = TwoTexturePixel.blendOntoTarget(
                    source: SIMD4(Int16(color.x), Int16(color.y), Int16(color.z), Int16(alpha)),
                    target: canvas[dy][dx])
            }
        }
    }

    private func particles(time: Int, texture: Raster, table: Data?, canvas: inout Raster) throws {
        guard texture.count == 56, texture.first?.count == 64, variants.count == 3, emitters.count == 2,
            variants.allSatisfy({ $0.start.count == 10 && $0.end.count == 10 })
        else {
            throw ResourceError.rejected("title02_particle_shape")
        }
        let random = try Type20Motion.RandomTable(table)
        for emitter in emitters {
            let p = emitter.pose
            guard p.count == 10, (1...10000).contains(emitter.period), emitter.colors.count == 2,
                p.allSatisfy({ abs($0) <= 8192 }), emitter.blend == 0 || emitter.blend == 1
            else {
                throw ResourceError.rejected("title02_emitter_shape")
            }
            let shift = Float(time % emitter.period) * 1000 / Float(emitter.period)
            let volume = Array(p[3...5])
            let input = Type20Motion.Input(
                first_area: emitter.first, second_area: emitter.second,
                first_area_interpolates: false, second_area_interpolates: false, volume: volume,
                seed: emitter.seed, clock_interpolates: false, clock_range: [shift, shift + 1000])
            let instances = try Type20Motion.instances(
                input, table: random, actionCount: variants.count,
                childSize: .zero, opacity: emitter.alpha)
            let host = Type20Motion.Pose(
                translation: SIMD2(p[0], p[1]), scale: SIMD2(1, 1),
                anchor: SIMD2(0.5, 0.5), angle: p[8], depth: 0, tilt: nil)
            let colors = TwoTexturePixel.scannerColors(
                additiveRGB: emitter.colors[0],
                multiplierRGB: emitter.colors[1], multiplierAlpha: 255)
            let pixels: Raster
            if emitter.colors == [0, 0xffffff] {
                pixels = texture
            } else {
                pixels = texture.map { row in
                    row.map { color in
                        var adjusted = color
                        for i in 0..<3 {
                            let value = Int(color[i]) * Int(colors.multiplier[i]) >> 7
                            adjusted[i] = UInt8(clamping: value + Int(colors.additive[i]))
                        }
                        return adjusted
                    }
                }
            }
            for instance in instances where instance.opacity > 0 {
                let variant = variants[Int(instance.action)]
                let t = Float(instance.clock % 1000) / 1000
                func sample(_ i: Int) -> Float {
                    variant.start[i] + (variant.end[i] - variant.start[i]) * t
                }
                let pose = Type20Motion.Pose(
                    translation: SIMD2(sample(0), sample(1)),
                    scale: SIMD2(sample(3), sample(4)) / 100, anchor: SIMD2(0.5, 0.6),
                    angle: sample(8), depth: 0, tilt: SIMD2(sample(6), sample(7)))
                let offset = SIMD2(instance.offset[0] - p[3] * 0.5, instance.offset[1] - p[4] * 0.5)
                let z = p[2] + instance.offset[2] - p[5] * 0.5
                let perspective = 1000 / max(10, 1000 + z)
                let center = SIMD2<Float>(640, 360)
                let vertices = [SIMD2<Float>(0, 0), SIMD2(64, 0), SIMD2(64, 56), SIMD2(0, 56)].map { point in
                    let local = (point - SIMD2(64, 56) * pose.anchor) * pose.scale
                    let rotated = pose.project(local, centeredZ: 0) + pose.translation
                    let placed = host.rotate(rotated * instance.scale + offset) + host.translation
                    return (placed - center) * perspective + center
                }
                guard vertices.allSatisfy({ abs($0.x) < 32768 && abs($0.y) < 32768 }) else {
                    throw ResourceError.rejected("title02_particle_coordinates")
                }
                let quad = TextureQuadRaster(
                    pixels: pixels, vertices: vertices, opacity: instance.opacity,
                    blend: .normal, multiplierRGB: 0xffffff)
                _ = quad.draw(canvas: &canvas)
            }
        }
    }
}

extension SecondTitleScene {
    /// The installed MQO is a vertical strip mesh. Each quad has matching
    /// projected X coordinates at its upper and lower edges, so a column
    /// samples one face without a triangle seam. Interpolate U/depth and
    /// reciprocal depth in screen space before sampling the source JPEG.
    private func projectModel(_ model: Data, texture: Raster, camera: [[Double]], tick: Int32) throws -> Raster {
        guard model.count == 2386,
            model.sha256Hex == "0da50931a265ed49a632f84b8b30dd2f7d7268b15517c24871f2f58b2b51c0f7",
            model.starts(with: Data("ARGBModel1.0".utf8)), camera.count == 2,
            camera.allSatisfy({ $0.count == 10 && $0.allSatisfy { abs($0) <= 8192 } }),
            (0...1000).contains(tick)
        else { throw ResourceError.rejected("title02_model_profile") }
        struct Column {
            let u, x, top, bottom, reciprocal: Double
        }
        let cols = try model.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) -> [Column] in
            func int(_ offset: Int) -> Int {
                Int(Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: Int32.self)))
            }
            func scalar(_ offset: Int) -> Double {
                Double(Float(bitPattern: UInt32(truncatingIfNeeded: int(offset))))
            }
            guard int(290) == 26, int(294) == 12 else { throw ResourceError.rejected("title02_mesh_count") }
            let fraction = Double(tick) / 1000
            let pose = zip(camera[0], camera[1]).map { a, b in a + (b - a) * fraction }
            let angle = pose[7] * .pi / 180
            let c = cos(angle), s = sin(angle)
            var result = [Column]()
            for i in 0...12 {
                let face = 610 + min(i, 11) * 148
                let edge = i == 12 ? 3 : 0
                let first = int(face + 8 + edge * 4)
                let second = int(face + 8 + (i == 12 ? 2 : 1) * 4)
                guard int(face) == 4, int(face + 4) == 0, first == i, second == i + 13 else {
                    throw ResourceError.rejected("title02_mesh_indices")
                }
                let a = 298 + first * 12, b = 298 + second * 12
                guard scalar(a) == scalar(b), scalar(a + 4) == scalar(b + 4), scalar(a + 8) < scalar(b + 8) else {
                    throw ResourceError.rejected("title02_mesh_strip")
                }
                let u = scalar(face + 24 + edge * 4)
                // The embedded model rotates its vertical Z axis by -90 degrees.
                let x = scalar(a) * pose[3] / 100
                let z = scalar(a + 4) * pose[5] / 100
                let depth = 1000 + pose[2] + z * c - x * s
                guard depth > 10 else { throw ResourceError.rejected("title02_mesh_near_plane") }
                let magnification = 1000 / depth
                let screenX = 640 + (pose[0] - 640 + x * c + z * s) * magnification
                func screenY(_ y: Double) -> Double {
                    360 + (pose[1] - 360 + y * pose[4] / 100) * magnification
                }
                let top = screenY(scalar(a + 8)), bottom = screenY(scalar(b + 8))
                guard screenX.isFinite, screenX > (result.last?.x ?? -.infinity), top <= 0, bottom >= 720,
                    u >= 0, u <= 1, u > (result.last?.u ?? -1)
                else {
                    throw ResourceError.rejected("title02_mesh_coverage")
                }
                result.append(Column(u: u, x: screenX, top: top, bottom: bottom, reciprocal: 1 / depth))
            }
            return result
        }
        guard cols[0].x <= 0, cols[12].x >= 1280 else { throw ResourceError.rejected("title02_mesh_width") }
        var face = 0
        let samples: [(Double, Double, Double)] = (0..<1280).map { x in
            let center = Double(x) + 0.5
            while face < 11 && cols[face + 1].x < center { face += 1 }
            let l = cols[face], r = cols[face + 1]
            let t = (center - l.x) / (r.x - l.x)
            let left = l.reciprocal * (1 - t), right = r.reciprocal * t
            let u = (l.u * left + r.u * right) / (left + right)
            let top = l.top + (r.top - l.top) * t
            let bottom = l.bottom + (r.bottom - l.bottom) * t
            return (max(0, min(1279, u * 1280 - 0.5)), top, 1440 / (bottom - top))
        }
        var result = Raster()
        result.reserveCapacity(720)
        for y in 0..<720 {
            var line = [Pixel]()
            line.reserveCapacity(1280)
            for (u, top, ratio) in samples {
                let v = max(0, min(1439, (Double(y) + 0.5 - top) * ratio - 0.5))
                let i = Int(u), j = Int(v), m = min(i + 1, 1279), n = min(j + 1, 1439)
                let p = texture[j][i], q = texture[j][m], r = texture[n][i], s = texture[n][m]
                let dx = Int((u - Double(i)) * 256), dy = Int((v - Double(j)) * 256)
                var color = Pixel(repeating: 255)
                for k in 0..<3 {
                    let up = Int(p[k]) * (256 - dx) + Int(q[k]) * dx
                    let down = Int(r[k]) * (256 - dx) + Int(s[k]) * dx
                    color[k] = UInt8((up * (256 - dy) + down * dy + 32768) >> 16)
                }
                line.append(color)
            }
            result.append(line)
        }
        return result
    }
}

extension ScriptImageRecipe {
    package func secondTitleBackdrop(
        _ layer: ScriptMachine.StaticImageLayer, data: Data,
        table: Data?, cache: TexturePixelsCache, localization: SecondLocalization? = nil
    ) throws -> [[SIMD4<UInt8>]] {
        let source = layer.resource
        guard Self.isSecondTitleBackdrop(source), source.byteLength == data.count,
            source.sourceSHA256 == data.sha256Hex, layer.selectedMember == 0, let ticks = layer.motionElapsedTicks,
            layer.x == 0, layer.y == 0, layer.opacity == 255, !layer.unappliedTransform,
            layer.scaleXPercent == 100, layer.scaleYPercent == 100, layer.fractionalScalePercent == nil,
            layer.filterOverrides.isEmpty, layer.boundTextureLocations.isEmpty, layer.generatorPositionOffset == nil,
            let scene = entriesByContainer[source.sourceSHA256]?.first(where: { $0.second_title_scene != nil })?
                .second_title_scene
        else { throw ResourceError.rejected("title02_scene_binding") }
        return try scene.render(
            data: data, time: Int(ticks), pointer: layer.extendedMotionValues[0], table: table, cache: cache,
            localizedLogo: localization?.picture(file:source.sourceFile,offset:scene.logo.offset,hash:scene.logo.sha256))
    }

    package static func isSecondTitleBackdrop(_ source: ScriptLocation) -> Bool {
        source.byteOffset == 0 && source.sourceSHA256 == source.rangeSHA256
            && (source.sourceSHA256 == SecondTitleScene.curved || source.sourceSHA256 == SecondTitleScene.flat)
    }
}
