import Foundation

struct TextureQuadRaster {
    enum Blend {
        case normal
        case additive
        case subtractive
        case screen
    }

    let pixels: [[SIMD4<UInt8>]]
    let vertices: [SIMD2<Float>]
    let opacity: UInt8
    let blend: Blend
    let multiplierRGB: UInt32
    var sampling: UInt8 = 0
    var crossfade: (pixels: [[SIMD4<UInt8>]], value: UInt8)?

    private struct Intersection {
        var x: Float
        var uv: SIMD2<Float>
    }

    func draw(canvas: inout [[SIMD4<UInt8>]]) -> Bool {
        guard let targetWidth = canvas.first?.count, let sourceWidth = pixels.first?.count else { return false }
        let sourceHeight = pixels.count
        if let crossfade {
            guard crossfade.pixels.count == sourceHeight,
                  crossfade.pixels.allSatisfy({ $0.count == sourceWidth }) else { return false }
        }
        // 0x532648 rounds vertices to 1/1024 before building the edge table.
        let points = vertices.map { point in
            SIMD2(Float(floor(Double(point.x) * 1024 + 0.5) / 1024),
                  Float(floor(Double(point.y) * 1024 + 0.5) / 1024))
        }
        guard let minimumY = points.map(\.y).min(), let maximumY = points.map(\.y).max(), maximumY >= 0 else {
            return false
        }
        let top = max(0, Int(minimumY + Float(bitPattern: 0x3f7fff80)))
        let bottom = min(canvas.count - 1, Int(maximumY))
        guard top <= bottom else { return false }
        let texels: [SIMD2<Float>] = [.zero, SIMD2(Float(sourceWidth), 0),
            SIMD2(Float(sourceWidth), Float(sourceHeight)), SIMD2(0, Float(sourceHeight))]
        var edges = Array(repeating: [Intersection](), count: bottom - top + 1)
        for edge in points.indices {
            var a = edge, b = (edge + 1) % points.count
            if points[a].y > points[b].y { swap(&a, &b) }
            guard points[b].y >= 0 else { continue }
            let height = points[b].y - points[a].y
            if height == 0 {
                let y = Int(points[a].y)
                if Float(y) == points[a].y, (top...bottom).contains(y) {
                    edges[y - top].append(.init(x: points[a].x, uv: texels[a]))
                    edges[y - top].append(.init(x: points[b].x, uv: texels[b]))
                }
                continue
            }
            let first = max(top, Int(points[a].y + Float(bitPattern: 0x3f7fff80)))
            let last = min(bottom, Int(points[b].y))
            guard first <= last else { continue }
            let stepX = (points[b].x - points[a].x) / height
            let stepUV = (texels[b] - texels[a]) / height
            let delta = max(0, Float(first) - points[a].y)
            var x = Float(Double(points[a].x) + Double(stepX) * Double(delta))
            var uv = texels[a] + stepUV * delta
            for y in first...last {
                edges[y - top].append(.init(x: x, uv: uv))
                x += stepX
                uv += stepUV
            }
        }
        let multipliers = SIMD4<Int>(truncatingIfNeeded: TwoTexturePixel.scannerColors(additiveRGB: 0,
            multiplierRGB: multiplierRGB, multiplierAlpha: opacity).multiplier)
        var covered = false
        for (row, intersections) in edges.enumerated() {
            guard let left = intersections.min(by: { $0.x < $1.x }),
                  let right = intersections.max(by: { $0.x < $1.x }), right.x >= 0 else { continue }
            let first = max(0, Int(left.x + Float(bitPattern: 0x3f7fff80)))
            let last = min(targetWidth - 1, Int(right.x))
            guard first <= last else { continue }
            // At 0x533fba the scanner starts at the first clipped
            // destination pixel and advances the source in signed 16.16.
            let step = (right.uv - left.uv) / max(1, right.x - left.x)
            let start = left.uv + step * max(0, Float(first) - left.x)
            func fixed(_ v: Float) -> Int { Int(floor(Double(v) * 65536 + 0.5)) }
            var u = fixed(start.x), v = fixed(start.y)
            let du = fixed(step.x), dv = fixed(step.y)
            func sample(_ pixels: [[SIMD4<UInt8>]], _ u: Int, _ v: Int) -> SIMD4<Int16> {
                if sampling == 2 {
                    // The filtered scanner subtracts half a texel, then uses
                    // seven fractional bits for each axis and replicated borders.
                    let sx = u - 32768, sy = v - 32768
                    let x0 = min(max(sx >> 16, 0), sourceWidth - 1)
                    let x1 = min(max((sx >> 16) + 1, 0), sourceWidth - 1)
                    let y0 = min(max(sy >> 16, 0), sourceHeight - 1)
                    let y1 = min(max((sy >> 16) + 1, 0), sourceHeight - 1)
                    let wx = Int16((sx & 65535) >> 9), wy = Int16((sy & 65535) >> 9)
                    func mix(_ a: SIMD4<Int16>, _ b: SIMD4<Int16>, _ w: Int16) -> SIMD4<Int16> {
                        a &+ (((b &- a) &* w) &>> 7)
                    }
                    let north = mix(SIMD4<Int16>(truncatingIfNeeded: pixels[y0][x0]),
                                    SIMD4<Int16>(truncatingIfNeeded: pixels[y0][x1]), wx)
                    let south = mix(SIMD4<Int16>(truncatingIfNeeded: pixels[y1][x0]),
                                    SIMD4<Int16>(truncatingIfNeeded: pixels[y1][x1]), wx)
                    return mix(north, south, wy)
                }
                return SIMD4<Int16>(truncatingIfNeeded:
                    pixels[min(max(v >> 16, 0), sourceHeight - 1)][min(max(u >> 16, 0), sourceWidth - 1)])
            }
            for x in first...last {
                var pixel = sample(pixels, u, v)
                if let crossfade {
                    pixel = TwoTexturePixel.crossfade(pixel, sample(crossfade.pixels, u, v), value: crossfade.value)
                }
                u += du
                v += dv
                let alpha = (Int(pixel.w) * multipliers.w) >> 7
                guard alpha != 0 else { continue }
                let y = top + row
                switch blend {
                case .normal:
                    canvas[y][x] = TwoTexturePixel.blendOntoTarget(
                        source: SIMD4(Int16(pixel.x), Int16(pixel.y), Int16(pixel.z), Int16(alpha)),
                        target: canvas[y][x])
                case .screen:
                    let source = SIMD4(
                        UInt8(clamping: (Int(pixel.x) * multipliers.x) >> 7),
                        UInt8(clamping: (Int(pixel.y) * multipliers.y) >> 7),
                        UInt8(clamping: (Int(pixel.z) * multipliers.z) >> 7),
                        UInt8(alpha))
                    canvas[y][x] = TwoTexturePixel.screenOntoTarget(source: source, target: canvas[y][x])
                case .additive, .subtractive:
                    // Title 02 maps raw 8 through backend 10 to callback
                    // 0x4c938c. It uses the same alpha weight as the add
                    // path, but saturates destination minus weighted source.
                    let weight = alpha + (alpha >> 7)
                    let source = SIMD4((Int(pixel.x) * multipliers.x) >> 7,
                        (Int(pixel.y) * multipliers.y) >> 7, (Int(pixel.z) * multipliers.z) >> 7, alpha)
                    let destination = canvas[y][x]
                    for lane in 0..<4 {
                        let delta = (source[lane] * weight) >> 8
                        canvas[y][x][lane] = UInt8(clamping: Int(destination[lane]) + (blend == .subtractive ? -delta : delta))
                    }
                }
                covered = true
            }
        }
        return covered
    }
}
