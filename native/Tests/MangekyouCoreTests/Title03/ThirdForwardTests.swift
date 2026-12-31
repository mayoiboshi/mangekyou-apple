import Foundation
import XCTest
@testable import MangekyouCore

final class ThirdForwardTests: XCTestCase {
    private func fixture() throws -> (ScriptMachine, ScriptStep) {
        let program = try ScriptProgram(ScriptDocument(data: Data("\\wait,1\n".utf8), relativePath: "test.s"))
        var machine = try ScriptMachine(program: program, allowExperimental: true)
        machine.nativeCommandProfile = .title03
        let location = ScriptLocation(sourceFile: "data7.pack/avg/imoscripter_custom.s",
            sourceSHA256: "30cbe3a84c257fed0b80ee64f5bf3b7b33fb8a5060416b5f5cca3a2024bd3384",
            byteOffset: 0, byteLength: 3, rangeSHA256: "fixture", lineNumber: 1189)
        let field = ScriptField(raw: "500", key: nil, value: "500", location: location)
        let record = ScriptRecord(kind: .command, command: "skp", identifier: nil,
                                  fields: [field], location: location, lineCount: 1)
        var step = ScriptStep(record: record, storage: machine.storage, nextProgram: program, next: 1)
        step.storage.frames[0].parameterCount = 3
        step.storage.frames[0].integerParameters = [0, 0, 1]
        step.storage.frames[0].stringParameters = ["o", "message", "1"]
        step.storage.frames[0].objectParameterNames = [Data("o".utf8): 42]
        step.storage.frames[0].tableScope = [42]
        step.storage.visualTicks = 25
        var message = ScriptStorage.MessageObject()
        message.background = location
        message.backgroundSelectedMember = 0
        message.backgroundMotionStartTick = 5
        message.backgroundMemberCount = 1
        message.enabled = true
        step.storage.messages[42] = message
        step.storage.messages[43] = message
        return (machine, step)
    }

    func testAdvanceOnlyTheSelectedMessageMotion() throws {
        var (machine, step) = try fixture()
        try machine.advanceImage(&step)
        XCTAssertEqual(step.storage.visualTicks, 25)
        XCTAssertEqual(step.storage.messages[42]?.backgroundMotionElapsed(at: 25), 52_000)
        XCTAssertEqual(step.storage.messages[42]?.backgroundMotionElapsed(at: 32), 52_700)
        XCTAssertEqual(step.storage.messages[43]?.backgroundMotionElapsed(at: 25), 2_000)
    }

    func testRejectAnUnrelatedScopeOrCallWithoutChangingTheClock() throws {
        var (machine, step) = try fixture()
        step.storage.frames[0].tableScope = [43]
        XCTAssertThrowsError(try machine.advanceImage(&step))
        step.storage.frames[0].tableScope = [42]
        step.storage.frames[0].stringParameters = nil
        XCTAssertThrowsError(try machine.advanceImage(&step))
        XCTAssertEqual(step.storage.messages[42]?.backgroundMotionElapsed(at: 25), 2_000)
    }

    func testResetAppliesToOneFrameBeforeWaitExits() throws {
        let script = Data("\\zero\n\\wait,25\n\\zero\n\\skip,500\n\\wait,501\n".utf8)
        var machine = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: script, relativePath: "test.s")),
                                        allowExperimental: true)
        machine.nativeCommandProfile = .title03
        machine.allowResearchSkipTimeCandidate = true
        try machine.run()
        XCTAssertEqual(try machine.thirdWaitTicks(0, observedAudio: []), 0)
        XCTAssertEqual(machine.researchWaitZeroClockFrames, 0)
        let reset = try machine.thirdWaitTicks(25, observedAudio: [])
        XCTAssertEqual(reset, 0)
        try machine.advanceClickWait(ticks: reset)
        try machine.advancePlacementClock(ticks: reset)
        XCTAssertEqual(machine.clickWaitRemaining, 25)
        let forward = try machine.thirdWaitTicks(25, observedAudio: [])
        XCTAssertEqual(forward, 25)
        try machine.advanceClickWait(ticks: forward)
        try machine.advancePlacementClock(ticks: forward)
        machine.usesLiveDialogueSkipClock = true
        machine.allowResearchSkipFrameCandidate = true
        try machine.run()
        let combined = try machine.thirdWaitTicks(16, observedAudio: [])
        XCTAssertEqual(combined, 500)
        try machine.advanceClickWait(ticks: combined)
        try machine.advancePlacementClock(ticks: combined)
        XCTAssertEqual(machine.clickWaitRemaining, 1)
        XCTAssertEqual(try machine.thirdWaitTicks(1, observedAudio: []), 1)
        XCTAssertEqual(machine.researchWaitZeroClockFrames, 2)
        XCTAssertEqual(machine.researchSkipTimeConsumed, 500)
        XCTAssertFalse(machine.researchStopAtDrawBoundary)
        XCTAssertFalse(machine.storage.researchZeroClockHistoryUncertain)
    }
}
