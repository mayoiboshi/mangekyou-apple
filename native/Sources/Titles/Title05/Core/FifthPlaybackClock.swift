import Foundation

extension ScriptMachine {
    /// A V11 clock reset applies to the next wait frame, even if Skip has
    /// not been pressed yet. Sample before advancing the wait out of its phase.
    package mutating func fifthWaitTicks(_ ticks: Int32) throws -> Int32 {
        if ticks > 0, (storage.engineField98 ?? 0) > 0 {
            // Bind just this host frame. Never enable draw breaks for script execution.
            let previous = researchStopAtDrawBoundary
            defer { researchStopAtDrawBoundary = previous }
            researchStopAtDrawBoundary = true
            return try consumeResearchWaitZeroClock(hostTicks: ticks, allowObservedStreams: true,
                allowObservedDirectSounds: true, allowObservedTimers: researchHasOnlyDispatchableActiveTimers,
                allowUntimedEventFrame: true)
        }
        if phase == .waiting {
            return try consumeResearchSkipTime(hostTicks: ticks,
                allowHeadlessStreams: true, allowObservedDirectSounds: true)
        }
        return try sampleLiveDialogueSkipClock(ticks: ticks)
    }
}
