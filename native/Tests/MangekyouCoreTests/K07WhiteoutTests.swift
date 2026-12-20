import XCTest
@testable import MangekyouCore
import MangekyouMedia

final class K07WhiteoutTests: XCTestCase {
    func testAuditedFadeAndReferenceRejection() throws {
        let hash = "19c2c0c204442a0dc9abd2fc98741ed7a9394f6b171b6a703c5338328c569a99"
        let location = ScriptLocation(sourceFile: "synthetic.b", sourceSHA256: hash, byteOffset: 0,
                                      byteLength: 624, rangeSHA256: hash, lineNumber: 1)
        func recipe(width: Int = 0x10000107, overrides: [String: Int] = [:]) throws -> ScriptImageRecipe {
            func key(_ time: Int, _ offset: Int, _ alpha: Int, _ mode: Int) -> [String: Any] {
                ["time": time, "type": 1, "offset": offset, "blend": 1, "sampling": 0,
                 "type1_color_inputs": [0xffffff, 0xffffff], "anchor_ratio_inputs": [0, 0],
                 "literal_opacity_input": alpha, "opacity_mode_input": mode, "position_mode_input": 0,
                 "time_control_inputs": [0, 0, 0, 0],
                 "transform_fields": ["0x84": 0, "0x88": 0, "0x8c": 0, "0x90": width,
                                      "0x94": 0x10000108, "0x98": 100, "0x9c": 0, "0xa0": 0,
                                      "0xa4": 0, "0xa8": 0]]
            }
            let member: [String: Any] = ["container_sha256": hash, "offset": 36, "length": 564, "sha256": hash,
                "extended_scalar_values": overrides, "motion_canvas_inputs": ["width": 1280, "height": 720],
                "motion_timelines": ["0": [[key(0, 87, 0, 1), key(1170, 249, 255, 0)]]]]
            return try JSONDecoder().decode(ScriptImageRecipe.self,
                from: JSONSerialization.data(withJSONObject: [member]))
        }
        let valid = try recipe()
        for (tick, alpha) in [(Int32(0), UInt8(0)), (585, 128), (1170, 255)] {
            let key = try XCTUnwrap(valid.motionKeys(location, selectedMember: 0, time: tick)?.first)
            let value = try XCTUnwrap(valid.k07WhiteoutPreview(key, container: location))
            XCTAssertEqual(value.size, SIMD2(1281, 721))
            XCTAssertEqual(value.alpha, alpha)
        }
        for invalid in [try recipe(width: 0x10000109), try recipe(overrides: ["7": 2])] {
            let key = try XCTUnwrap(invalid.motionKeys(location, selectedMember: 0, time: 0)?.first)
            XCTAssertNil(invalid.k07WhiteoutPreview(key, container: location))
        }
    }
}
