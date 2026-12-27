import XCTest
@testable import MangekyouCore
import MangekyouMedia

final class K07SepiaClockTests: XCTestCase {
    func testK14SepiaRequiresAllFourTerminatedSlots() {
        let hash = "688d4a9e390f4838401dd39179f542053d67641ba98a570f7ef0cd456f21eaf0"
        let bg = ScriptLocation(sourceFile: "data3.pack/画像/bg/bg_彼岸花畑幻.jpg", sourceSHA256: hash,
            byteOffset: 0, byteLength: 553715, rangeSHA256: hash, lineNumber: 1)
        let filter = K07SepiaFilterProfile.descriptor + "\\"
        var slots: [Int32: String] = [0: filter, 1: filter, 2: filter, 3: filter]
        XCTAssertTrue(K07SepiaFilterProfile.matchesBackground(source: bg, member: 0, bindings: [:], filters: slots))
        XCTAssertFalse(K07SepiaFilterProfile.matchesBackground(source: bg, member: 1, bindings: [:], filters: slots))
        slots[3] = K07SepiaFilterProfile.descriptor
        XCTAssertFalse(K07SepiaFilterProfile.matchesBackground(source: bg, member: 0, bindings: [:], filters: slots))
        slots[3] = nil
        XCTAssertFalse(K07SepiaFilterProfile.matchesBackground(source: bg, member: 0, bindings: [:], filters: slots))
        XCTAssertNil(K07SepiaFilterProfile.portraitPriority(for: bg))
        let portraitSHA = "9c820bd614d740a3cf66ff418694610f869d6a94f553404741c47555e7985845"
        let portrait = ScriptLocation(sourceFile: "data4.pack/立ち絵/蓮華_中_着物2_069悲しみ4.png",
            sourceSHA256: portraitSHA, byteOffset: 0, byteLength: 352363, rangeSHA256: portraitSHA, lineNumber: 1)
        XCTAssertEqual(K07SepiaFilterProfile.portraitPriority(for: portrait), 100)
    }

    func testK14SepiaPreservesOnlyTheObservedModeZeroGenerator() {
        var image = ScriptStorage.ImageObject()
        let idle = ScriptStorage.GeneratorRequest(index: 0, arguments: Array(repeating: 0, count: 8), persistent: false)
        image.generatorRequests[0] = idle
        XCTAssertTrue(K07SepiaFilterProfile.supportsGenerators(image))
        image.generatorRequests[0] = .init(index: 0, arguments: [1,0,0,0,0,0,0,0], persistent: false)
        XCTAssertFalse(K07SepiaFilterProfile.supportsGenerators(image))
        image.generatorRequests = [1: idle]
        XCTAssertFalse(K07SepiaFilterProfile.supportsGenerators(image))
        image.generatorRequests = [0: idle]
        image.generatorFilterRequests = ["unknown"]
        XCTAssertFalse(K07SepiaFilterProfile.supportsGenerators(image))
    }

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
