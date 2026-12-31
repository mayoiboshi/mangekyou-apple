import XCTest
import CoreGraphics
@testable import MangekyouCore
import MangekyouMedia

final class K07BandGeometryTests: XCTestCase {
    private let digest = "214a30cc24ba75c16d1e1464467c42cbf4867739a3704ad985a6e3efbfddb983"

    func testTargetReferenceAndEndpointAnchorsRejectUnknownInputs() throws {
        func fixture(reference: Int = 0x10000109, overrides: [String: Int] = [:]) throws
            -> (ScriptImageRecipe, ScriptLocation, [ScriptImageRecipe.MotionKey]) {
            func endpoint(_ offset: Int, _ anchorY: Int) -> [String: Any] {
                ["time": 0, "type": 1, "offset": offset, "blend": 0, "sampling": 0,
                 "type1_color_inputs": [0, 0], "anchor_ratio_inputs": [0, anchorY],
                 "literal_opacity_input": 255, "opacity_mode_input": 0, "position_mode_input": 0,
                 "transform_fields": ["0x84": 0, "0x88": 0, "0x8c": 0, "0x90": reference,
                                      "0x94": 85, "0x98": 100, "0x9c": 0, "0xa0": 0, "0xa4": 0, "0xa8": 0]]
            }
            let member: [String: Any] = [
                "container_sha256": digest, "offset": 0, "length": 3771, "sha256": digest,
                "extended_scalar_values": overrides, "motion_canvas_inputs": ["width": 1280, "height": 720],
                "motion_timelines": ["0": [[endpoint(87, 0)], [["time": 0, "type": 0, "offset": 1410]],
                                            [endpoint(2085, 100)]]]
            ]
            let recipe = try JSONDecoder().decode(ScriptImageRecipe.self,
                from: JSONSerialization.data(withJSONObject: [member]))
            let location = ScriptLocation(sourceFile: "synthetic.b", sourceSHA256: digest, byteOffset: 0,
                                          byteLength: 3771, rangeSHA256: digest, lineNumber: 1)
            return (recipe, location, try XCTUnwrap(recipe.motionKeys(location, selectedMember: 0, time: 0)))
        }
        let (recipe, location, keys) = try fixture()
        func geometry(_ target: CGSize, camera: CGAffineTransform = .identity, sampling: UInt8 = 2)
            -> ScriptImageRecipe.K07BandGeometry? {
            recipe.k07BandGeometry(keys, container: location, member: 0, target: target,
                origin: CGPoint(x: 640, y: 360), alignment: SIMD2(50, 50), camera: camera, sampling: sampling)
        }
        let original = try XCTUnwrap(geometry(CGSize(width: 1280, height: 720)))
        XCTAssertEqual(original.local, [CGRect(x: 0, y: 0, width: 1281, height: 85),
                                        CGRect(x: 0, y: 635, width: 1281, height: 85)])
        let resized = try XCTUnwrap(geometry(CGSize(width: 1920, height: 1080)))
        XCTAssertEqual(resized.evaluatedWidth, 1921)
        XCTAssertEqual(resized.projected, resized.local)
        XCTAssertNil(geometry(CGSize(width: 1280, height: 720), camera: .init(translationX: 1, y: 0)))
        XCTAssertNil(geometry(CGSize(width: 1280, height: 720), sampling: 1))
        for (badReference, overrides) in [(0x1000010a, [:]), (0x10000109, ["9": 2])] {
            let (badRecipe, badLocation, badKeys) = try fixture(reference: badReference, overrides: overrides)
            XCTAssertNil(badRecipe.k07BandGeometry(badKeys, container: badLocation, member: 0,
                target: CGSize(width: 1280, height: 720), origin: CGPoint(x: 640, y: 360),
                alignment: SIMD2(50, 50), camera: .identity, sampling: 2))
        }
    }
}
