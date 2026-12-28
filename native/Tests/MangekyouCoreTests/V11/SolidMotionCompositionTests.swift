import CoreGraphics
import XCTest
@testable import MangekyouCore
import MangekyouMedia

final class SolidMotionCompositionTests: XCTestCase {
    private let digest = "7f71b227e46a73da8b74bb720dafc1875ff971eaf85e1dc10a12a5a9a51e69c1"

    func testHostOverrideOpacityAndClipping() throws {
        func fixture(blend: Int, digest: String) throws -> (ScriptImageRecipe, ScriptLocation, [ScriptImageRecipe.MotionKey]) {
            let key: [String: Any] = [
                "time": 0, "type": 1, "offset": 87, "blend": blend, "sampling": 0,
                "type1_color_inputs": [0xffffff, 0xffffff], "anchor_ratio_inputs": [0, 0],
                "literal_opacity_input": 107, "opacity_mode_input": 0, "position_mode_input": 0,
                "source_areas": [[0, 0, 0, 0], [0, 0, 0, 0]],
                "transform_fields": ["0x84": 0, "0x88": 0, "0x8c": 0, "0x90": 4, "0x94": 4,
                                     "0x98": 100, "0x9c": 0, "0xa0": 0, "0xa4": 0, "0xa8": 0]
            ]
            let row: [String: Any] = ["container_sha256": digest, "offset": 0, "length": 684, "sha256": digest,
                "extended_scalar_values": [:], "motion_canvas_inputs": ["width": 4, "height": 4],
                "motion_timelines": ["0": [[key]]]]
            let recipe = try JSONDecoder().decode(ScriptImageRecipe.self, from: JSONSerialization.data(withJSONObject: [row]))
            let location = ScriptLocation(sourceFile: "synthetic.b", sourceSHA256: digest, byteOffset: 0,
                                          byteLength: 684, rangeSHA256: digest, lineNumber: 1)
            return (recipe, location, try XCTUnwrap(recipe.motionKeys(location, selectedMember: 0, time: 0)))
        }
        let (recipe, location, keys) = try fixture(blend: 1, digest: digest)
        func plan(_ host: Int32?, camera: CGAffineTransform = .identity, sampling: UInt8? = 2) -> ScriptImageRecipe.SolidMotionPlan? {
            recipe.solidMotionPlan(keys, container: location, member: 0, target: CGSize(width: 4, height: 4),
                origin: .zero, alignment: .zero, hostOpacity: 128, hostBlend: host, camera: camera, sampling: sampling)
        }
        let normal = try XCTUnwrap(plan(0))
        XCTAssertEqual(normal.draws[0].opacity, 53)
        XCTAssertEqual(normal.draws[0].blend, .normal)
        let additive = try XCTUnwrap(plan(7, camera: .init(translationX: -1, y: 1)))
        XCTAssertEqual(additive.draws[0].blend, .additive)
        var canvas = Array(repeating: Array(repeating: SIMD4<UInt8>(33, 60, 77, 255), count: 4), count: 4)
        let result = try additive.composite(into: &canvas)
        XCTAssertEqual(result.clips[0], CGRect(x: 0, y: 1, width: 3, height: 3))
        XCTAssertEqual(canvas[0][0], SIMD4<UInt8>(33, 60, 77, 255))
        XCTAssertEqual(canvas[1][0], SIMD4<UInt8>(85, 112, 129, 255))
        XCTAssertNil(plan(9))
        XCTAssertNil(plan(0, camera: .init(a: 1, b: 1, c: 0, d: 1, tx: 0, ty: 0)))
        XCTAssertNil(plan(0, sampling: 1))
        let (other, otherLocation, otherKeys) = try fixture(blend: 7, digest: String(repeating: "0", count: 64))
        XCTAssertNil(other.solidMotionPlan(otherKeys, container: otherLocation, member: 0, target: CGSize(width: 4, height: 4),
            origin: .zero, alignment: .zero, hostOpacity: 255, hostBlend: 0, camera: .identity, sampling: nil))
    }
}
