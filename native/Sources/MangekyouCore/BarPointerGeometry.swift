import Foundation

/// Numeric portion of the slider pointer path, without hit testing or callback dispatch.
public struct BarPointerGeometry: Sendable {
    public enum Rounding: String, Sendable {
        case nearestEven, towardZero, down, up

        fileprivate var rule: FloatingPointRoundingRule {
            switch self {
            case .nearestEven: return .toNearestOrEven
            case .towardZero: return .towardZero
            case .down: return .down
            case .up: return .up
            }
        }
    }

    public let start: Int32
    public let end: Int32
    public let maximum: Int32

    public init?(knobLength: Int32, trackLength: Int32, maximum: Int32) {
        guard (0...8192).contains(knobLength), (0...8192).contains(trackLength), maximum >= 0 else { return nil }
        let half = knobLength / 2
        self.start = half
        self.end = max(half + 1, trackLength - half)
        self.maximum = maximum
    }

    /// The caller supplies the x87 rounding mode; actual engine state is not inferred.
    public func value(pointer: Int32, origin: Int32, rounding: Rounding) -> Int32? {
        // 0x67e386–0x67e3a9 uses the low 32 bits of the signed product,
        // converts the quotient to Float32, then uses x87 FISTP.
        let relative = pointer &- origin &- start
        let product = relative &* maximum
        let quotient = Float(Double(product) / Double(end - start))
        guard quotient.isFinite, let integer = Int32(exactly: quotient.rounded(rounding.rule)) else { return nil }
        return min(max(integer, 0), maximum)
    }
}

/// Bounded music-page pointer mapping for verified horizontal bar resources.
/// This models a candidate rectangle and nearest-even conversion; original matrix
/// transforms and the native hit polygon remain unverified.
public enum SoundmodeBarPointerCandidate {
    public static func supports(callback: String, trackSHA256: String,
                                trackSize: SIMD2<Int32>) -> Bool {
        let name = asciiLower(callback)
        return name == "@@!seek" &&
            ((trackSHA256 == "dfa258edcb8c202d7f14a42cc68063a8e48e91d23a9acf831b9f65c59ee97103" &&
                trackSize == SIMD2(400, 32)) ||
             (trackSHA256 == "511be463b891a4d7dc18fb59f55b74ed948828f9734bf2b4aaa88d68d6cd7afa" &&
                trackSize == SIMD2(292, 17))) ||
            name == "@@!volume" &&
            trackSHA256 == "2a49af71474099d1ee9174d4f8f93f49d438f44f102b2f5c88ecc39675012357" &&
            trackSize == SIMD2(208, 32)
    }

    public static func value(callback: String, trackSHA256: String, trackSize: SIMD2<Int32>,
                              origin: SIMD2<Int32>, maximum: Int32,
                              pointer: SIMD2<Int32>) -> Int32? {
        guard supports(callback: callback, trackSHA256: trackSHA256, trackSize: trackSize), maximum > 0 else { return nil }
        let x0 = Float(origin.x), x1 = x0 + Float(trackSize.x)
        let y0 = Float(origin.y), y1 = y0 + Float(trackSize.y)
        guard BarHitGeometry.contains(x: Float(pointer.x), y: Float(pointer.y),
            vertexX: [x0, x1, x1, x0], vertexY: [y0, y0, y1, y1]) == true,
            let geometry = BarPointerGeometry(knobLength: 0, trackLength: trackSize.x, maximum: maximum) else {
            return nil
        }
        return geometry.value(pointer: pointer.x, origin: origin.x, rounding: .nearestEven)
    }
}
