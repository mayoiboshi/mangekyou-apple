import XCTest
@testable import MangekyouCore
import MangekyouMedia

final class FifthPlaybackTests: XCTestCase {
    func testResetBeforeSkipIsConsumedAtTheWaitAndOnlyOnce() throws {
        let script = #"""
        \zero
        \stop,@@!OnStop,10,2
        \skip,500
        \draw,1
        \wait,1
        @@!OnStop
        \ret
        """#
        let document = try ScriptDocument(data: Data([0xef,0xbb,0xbf]) + Data(script.utf8), relativePath: "owned/wait.s")
        var machine = try ScriptMachine(program: ScriptProgram(document), allowExperimental: true)
        machine.allowResearchSkipFrameCandidate = true
        try machine.run()
        var unobserved = machine
        try unobserved.advancePlacementClock(ticks: 1)
        XCTAssertThrowsError(try unobserved.fifthWaitTicks(1))
        XCTAssertFalse(unobserved.researchStopAtDrawBoundary)
        for expected: Int32 in [0, 10] {
            let elapsed = try machine.fifthWaitTicks(10)
            XCTAssertEqual(elapsed, expected)
            try machine.advanceTimedStop(ticks: elapsed)
            try machine.advancePlacementClock(ticks: elapsed)
        }
        XCTAssertFalse(machine.researchStopAtDrawBoundary)
        XCTAssertEqual(machine.researchWaitZeroClockFrames, 1)
        machine.usesLiveDialogueSkipClock = true
        try machine.run()
        XCTAssertEqual(machine.pendingResearchSkipTime, 500)
        try machine.advanceLiveDialogueSkipDrawFrame(ticks: 16)
        XCTAssertEqual(machine.researchSkipTimeConsumed, 500)
        XCTAssertEqual(machine.pendingResearchSkipTime, 0)
        XCTAssertEqual(machine.researchVisualTicks, 526)
    }

    func testMenuSlideConsumesResetBeforeReturningFromGallery() throws {
        let script = "\\zero\n\\stop,@@!OnStop\n\\wait,1\n@@!OnStop\n\\ret\n"
        let document = try ScriptDocument(data: Data([0xef,0xbb,0xbf]) + Data(script.utf8), relativePath: "owned/menu.s")
        var machine = try ScriptMachine(program: ScriptProgram(document), allowExperimental: true)
        machine.allowResearchSkipFrameCandidate = true
        try machine.run()
        for expected: Int32 in [0, 500] {
            let ticks = try machine.fifthWaitTicks(500)
            XCTAssertEqual(ticks, expected)
            try machine.advancePlacementClock(ticks: ticks)
        }
        XCTAssertEqual(machine.phase, .waitingForEvent)
        XCTAssertFalse(machine.researchDialogueSkipClockState.zeroClockHistoryUncertain)
        XCTAssertEqual(machine.researchVisualTicks, 500)
    }

    func testSettingsPreviewsLoopAllTracksAndRejectChangedClocks() throws {
        for hash in [ScriptImageRecipe.fifthOpacityPreview, ScriptImageRecipe.fifthFontPreview] {
            let ref = ScriptLocation(sourceFile: "owned/preview.b", sourceSHA256: hash,
                byteOffset: 0, byteLength: 512, rangeSHA256: hash, lineNumber: 1)
            func recipe(jump: Int) throws -> ScriptImageRecipe {
                let layer = [["time": 0, "type": 4, "offset": 24], ["time": 1000, "type": 0, "offset": 48]]
                let clock: [[String: Any]] = [["time": 0, "time_control_inputs": [0,0,0,0]],
                                              ["time": 1000, "time_control_inputs": [jump,0,0,0]]]
                let member: [String: Any] = ["container_sha256": hash, "offset": 0, "length": 512, "sha256": hash,
                    "motion_timelines": ["0": Array(repeating: layer, count: 4)],
                    "motion_clock_timelines": ["0": Array(repeating: clock, count: 4)]]
                return try JSONDecoder().decode(ScriptImageRecipe.self,
                    from: JSONSerialization.data(withJSONObject: [member]))
            }
            let valid = try recipe(jump: 1)
            for tick: Int32 in [999, 1000, 1250, 3250, .max] {
                let keys = try XCTUnwrap(valid.fifthMotionKeys(ref, member: 0, ticks: tick))
                XCTAssertEqual(keys.map(\.type), [4,4,4,4])
            }
            XCTAssertNil(try recipe(jump: 0).fifthMotionKeys(ref, member: 0, ticks: 1250))
        }
    }
}
