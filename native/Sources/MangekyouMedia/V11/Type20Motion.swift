import Foundation
import MangekyouCore

struct Type20Motion {
    struct RasterMode: Decodable, Sendable {
        let mode: UInt8
        let flags: UInt8
        let rotation_order: UInt8?
    }

    struct Pose {
        let translation: SIMD2<Float>
        let scale: SIMD2<Float>
        let anchor: SIMD2<Float>
        let angle: Float
        let depth: Int64
        let tilt: SIMD2<Float>?

        func rotate(_ point: SIMD2<Float>) -> SIMD2<Float> {
            let (c, s) = Self.rotationComponents(angle)
            return SIMD2(Float(Double(point.x) * c - Double(point.y) * s),
                         Float(Double(point.x) * s + Double(point.y) * c))
        }

        func project(_ point: SIMD2<Float>, centeredZ: Float) -> SIMD2<Float> {
            guard let tilt else { return rotate(point) }
            // 0x50b655 selects X, Y, then Z for order zero. The matrix
            // branch of 0x581cdc copies the transformed X/Y to the quad.
            let (cx, sx) = Self.rotationComponents(tilt.x)
            let (cy, sy) = Self.rotationComponents(tilt.y)
            let y = Double(point.y) * cx - Double(centeredZ) * sx
            let z = Double(point.y) * sx + Double(centeredZ) * cx
            return rotate(SIMD2(Float(Double(point.x) * cy + z * sy), Float(y)))
        }

        private static func rotationComponents(_ angle: Float) -> (Double, Double) {
            // 0x58c662 converts degrees to Single turns. The axis routines
            // store their sine and cosine as Single before updating the matrix.
            let turns = Float(Double(angle) / 360)
            let radians = Double(turns) * 2 * 3.14159265
            return (Double(Float(cos(radians))), Double(Float(sin(radians))))
        }
    }

    struct Input: Decodable, Sendable {
        let first_area: [Float]
        let second_area: [Float]
        let first_area_interpolates: Bool
        let second_area_interpolates: Bool
        let volume: [Float]
        let seed: UInt32
        let clock_interpolates: Bool
        let clock_range: [Float]

        private var isBounded: Bool {
            first_area.count == 4 && second_area.count == 4 && volume.count == 3 && clock_range.count == 2 &&
                (0...512).contains(first_area[0]) && (0...100).contains(first_area[1]) &&
                (0...32).contains(first_area[2]) && first_area[3] == 0 &&
                second_area.allSatisfy { (-10000...10000).contains($0) } &&
                second_area[3] > -100 && (0...8192).contains(volume[0]) &&
                (0...8192).contains(volume[1]) && (-8192...8192).contains(volume[2]) &&
                clock_range.allSatisfy { (0...16_000_000).contains($0) } &&
                (1...65535).contains(seed)
        }

        func sampled(fraction: Float, next: Self?) -> Self? {
            guard isBounded, (0...1).contains(fraction) else { return nil }
            guard fraction > 0, first_area_interpolates || second_area_interpolates || clock_interpolates else {
                return self
            }
            guard let next, next.isBounded else { return nil }
            func blend(_ first: [Float], _ second: [Float], enabled: Bool) -> [Float] {
                guard enabled else { return first }
                return zip(first, second).map { a, b in
                    Float(Double(a) * Double(1 - fraction) + Double(b) * Double(fraction))
                }
            }
            let clocks = blend(clock_range, next.clock_range, enabled: clock_interpolates)
                .map { $0.rounded(.towardZero) }
            return Self(first_area: blend(first_area, next.first_area, enabled: first_area_interpolates),
                        second_area: blend(second_area, next.second_area, enabled: second_area_interpolates),
                        first_area_interpolates: false, second_area_interpolates: false,
                        volume: volume, seed: seed, clock_interpolates: false, clock_range: clocks)
        }
    }

    struct RandomTable {
        private let words: [UInt32]
        let sha256: String
        let usedStartupFallback: Bool

        init(_ data: Data?) throws {
            if let data {
                guard data.count == 4096 else { throw ResourceError.rejected("particle_table_size") }
                words = data.withUnsafeBytes { bytes in
                    (0..<1024).map { UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 4, as: UInt32.self)) }
                }
                sha256 = data.sha256Hex
                usedStartupFallback = false
            } else {
                // 0x6d5f71 selects the fixed seed when the startup stream is absent.
                // 0x50b748 requests each value through the unsigned multiply-high helper.
                var seed: UInt32 = 1058493671
                words = (0..<1024).map { _ in
                    seed = seed &* 134775813 &+ 1
                    return UInt32((UInt64(seed) * 2147483647) >> 32)
                }
                let bytes = words.map(\.littleEndian)
                sha256 = bytes.withUnsafeBytes { Data($0).sha256Hex }
                usedStartupFallback = true
            }
        }

        subscript(index: Int) -> Float {
            Float(Double(words[index & 1023] & 0xffffff) / 16_777_215)
        }
    }

    struct Instance: Encodable {
        let action: Int32
        let clock: Int32
        let opacity: UInt8
        let offset: [Float]
        let scale: Float
    }

    typealias Raster = TextureQuadRaster

    static func instances(_ input: Input, table: RandomTable, actionCount: Int, childSize: SIMD2<Int>,
                          opacity: UInt8) throws -> [Instance] {
        guard let input = input.sampled(fraction: 0, next: nil),
              (1...128).contains(actionCount), (0...8192).contains(childSize.x),
              (0...8192).contains(childSize.y) else { throw ResourceError.rejected("type20_instance_input") }
        let requested = input.first_area[0]
        let fraction = requested - requested.rounded(.towardZero)
        // 0x586bc4 drops the final iteration when the fraction is below 0.001.
        let count = Int(requested) + (Double(fraction) >= 0.001 ? 1 : 0)
        let lastOpacity = Double(fraction) < 0.001 ? 255 : Int((fraction * 255).rounded(.toNearestOrEven))
        let divisions = max(1, Int(input.first_area[2].rounded(.toNearestOrEven)))
        let fade = Float(Double(input.first_area[1]) * 0.005)
        let phaseBase = Float((100 - 100 % divisions) * 100)
        let seed = Int(input.seed) * 777
        let scale = Float(Double(input.second_area[3]) * 0.01 + 1)
        func edgeOpacity(_ value: Float) -> Int {
            let edge = min(Double(value), 1 - Double(value))
            guard edge < Double(fade) else { return 255 }
            let factor = Double(fade) > 0.001 ? Float(1 / Double(fade)) : 1
            return Int(Double(factor) * edge * 255)
        }
        // This is the rectangular variant selected at 0x588084. The
        // spherical variant changes positions and opacity after sampling.
        return (0..<count).map { index in
            let base = seed + index
            var x = Float(Double(phaseBase + input.second_area[0]) * 0.01) + table[base + 234]
            var y = Float(Double(phaseBase + input.second_area[1]) * 0.01) + table[base + 555]
            var z = Float(Double(phaseBase + input.second_area[2]) * 0.01) + table[base + 777]
            let ix = Int(x) % divisions, iy = Int(y) % divisions, iz = Int(z) % divisions
            if ix > 0 { y += table[ix + index + 123]; z += table[ix + index + 678] }
            if iy > 0 { x += table[iy + index + 789]; z += table[iy + index + 234] }
            if iz > 0 { x += table[iz + index + 345]; y += table[iz + index + 899] }
            x -= x.rounded(.towardZero); y -= y.rounded(.towardZero); z -= z.rounded(.towardZero)
            let cell = ix | (iy << 2) | (iz << 4)
            let t = Double(table[base ^ cell])
            let clock = Int32((1 - t) * Double(input.clock_range[0]) + t * Double(input.clock_range[1]))
            let action = min(actionCount - 1,
                Int((table[(base + 999) ^ cell] * Float(actionCount)).rounded(.toNearestOrEven)))
            let cap = index == count - 1 ? lastOpacity : 255
            let a = UInt8(clamping: min(cap, edgeOpacity(x), edgeOpacity(y), edgeOpacity(z)) * Int(opacity) / 255)
            let dx = Float(Double(x * input.volume[0]) - Double(childSize.x) * 0.5)
            let dy = Float(Double(y * input.volume[1]) - Double(childSize.y) * 0.5)
            return Instance(action: Int32(action), clock: clock, opacity: a,
                            offset: [dx, dy, z * input.volume[2]], scale: scale)
        }
    }
}
