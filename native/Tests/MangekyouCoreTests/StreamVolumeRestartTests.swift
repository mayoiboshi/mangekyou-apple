import Foundation
import XCTest
@testable import MangekyouCore

final class StreamVolumeRestartTests: XCTestCase {
    func testNativeZeroDelayRestartRequiresMatchingMeasuredRamp() throws {
        let change = ScriptMachine.SoundControlChange(target: 307, duration: 2_000, delay: 0, token: UUID())
        let sample = try XCTUnwrap(ScriptMachine.SavedDelayedVolumeSample(
            playbackStep: 7, change: change, elapsedMilliseconds: 1_000,
            initialGain: 0, currentGain: Float(307) / 512))
        XCTAssertEqual(sample.zeroDelayRestart?.target, 307)
        XCTAssertEqual(sample.controlToken, change.token)
        XCTAssertEqual(sample.remainingFrames, 0)
        XCTAssertNil(ScriptMachine.SavedDelayedVolumeSample(playbackStep: 7, change: change,
            elapsedMilliseconds: 1_000, initialGain: 0.25, currentGain: Float(307) / 512))
        XCTAssertNil(ScriptMachine.SavedDelayedVolumeSample(playbackStep: 7, change: change,
            elapsedMilliseconds: 1_000, initialGain: 0, currentGain: 0))
        XCTAssertNil(ScriptMachine.SavedDelayedVolumeSample(playbackStep: 7, change: change,
            elapsedMilliseconds: 2_000, initialGain: 0, currentGain: Float(307) / 256))
        let otherDuration = ScriptMachine.SoundControlChange(target: 307, duration: 1_000, delay: 0, token: UUID())
        XCTAssertNil(ScriptMachine.SavedDelayedVolumeSample(playbackStep: 7, change: otherDuration,
            elapsedMilliseconds: 500, initialGain: 0, currentGain: Float(307) / 512))
    }
}
