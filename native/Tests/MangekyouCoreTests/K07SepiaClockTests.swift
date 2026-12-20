import XCTest
@testable import MangekyouCore
import MangekyouMedia

final class K07SepiaClockTests: XCTestCase {
    func testPinnedCharacterClockLoopsAndRejectsChangedBinding() throws {
        let hash = "52d65f9113d5c32e62800398ffcda3a3046a248e9c6098fa5cb583dfc86fdc11"
        let location = ScriptLocation(sourceFile: "data4.pack/立ち絵/motion/motion_basicset.b",
            sourceSHA256: hash, byteOffset: 0, byteLength: 34183, rangeSHA256: hash, lineNumber: 1)
        func recipe(control: Int) throws -> ScriptImageRecipe {
            let drawing: [[String: Any]] = [
                ["time": 0, "type": 4, "offset": 2492],
                ["time": 1000, "type": 0, "offset": 2952],
                ["time": 2000, "type": 0, "offset": 3412],
                ["time": 3000, "type": 0, "offset": 3872]]
            let empty: [[String: Any]] = [0, 6000, 7000, 8000].enumerated().map {
                ["time": $0.element, "type": 0, "offset": 612 + $0.offset * 460]
            }
            func clocks(_ times: [Int], jump: Int) -> [[String: Any]] {
                times.enumerated().map { ["time": $0.element,
                    "time_control_inputs": $0.offset == 1 ? [jump, 0, 0, 0] : [0, 0, 0, 0]] }
            }
            let member: [String: Any] = ["container_sha256": hash, "offset": 36, "length": 34147, "sha256": hash,
                "motion_timelines": ["0": [empty, drawing]],
                "motion_clock_timelines": ["0": [clocks([0, 6000, 7000, 8000], jump: 1),
                                                    clocks([0, 1000, 2000, 3000], jump: control)]]]
            return try JSONDecoder().decode(ScriptImageRecipe.self,
                from: JSONSerialization.data(withJSONObject: [member]))
        }
        let valid = try recipe(control: 1)
        for tick: Int32 in [999, 1000, 1001, 2000, 3000] {
            let keys = try XCTUnwrap(valid.motionKeys(location, selectedMember: 0, time: tick))
            XCTAssertEqual(keys.first(where: { $0.type == 4 })?.offset, 2492)
        }
        let changed = try recipe(control: 0)
        XCTAssertNil(try XCTUnwrap(changed.motionKeys(location, selectedMember: 0, time: 1000)).first(where: { $0.type == 4 }))
        let bgSHA = "3b74b276e8698facb3202735d90cc9fe69da9e1c6fbbf4893e3faf96d7af4ba9"
        let bg = ScriptLocation(sourceFile: "data3.pack/画像/bg/bg_神社境内夜.jpg", sourceSHA256: bgSHA,
            byteOffset: 0, byteLength: 554805, rangeSHA256: bgSHA, lineNumber: 1)
        XCTAssertTrue(K07SepiaFilterProfile.matchesBackground(source: bg, member: 0, bindings: [:],
            filters: [0: K07SepiaFilterProfile.descriptor]))
        XCTAssertFalse(K07SepiaFilterProfile.matchesBackground(source: bg, member: 0, bindings: [:],
            filters: [0: "chroma,-100"]))
        XCTAssertNil(K07SepiaFilterProfile.binding(container: location, member: 0, bindings: [0: bg],
            names: [0: "unknown"], filters: [0: K07SepiaFilterProfile.descriptor]))
    }
}
