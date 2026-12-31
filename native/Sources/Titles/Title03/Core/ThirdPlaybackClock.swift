import Foundation

extension ScriptMachine {
    /// Bind a reset to the next desktop frame before ending its wait. A
    /// pending Skip delta is applied after the reset and is consumed once.
    package mutating func thirdWaitTicks(_ ticks: Int32, observedAudio: Set<UInt64>) throws -> Int32 {
        guard nativeCommandProfile == .title03, ticks >= 0 else {
            throw ResourceError.rejected("third_wait_clock_profile")
        }
        if ticks > 0, (storage.engineField98 ?? 0) > 0 {
            let active = storage.soundChannels.filter { $0.value.playing }
            guard active.keys.allSatisfy(observedAudio.contains) else {
                throw ResourceError.rejected("third_wait_unobserved_audio")
            }
            let timers = storage.timers.values.filter(\.enabled)
            let dispatchable = timers.allSatisfy {
                $0.callback != nil && $0.argument.isEmpty && $0.interval > 0 &&
                    $0.elapsed >= 0 && $0.elapsed < $0.interval
            }
            let previous = researchStopAtDrawBoundary
            defer { researchStopAtDrawBoundary = previous }
            researchStopAtDrawBoundary = true
            return try consumeResearchWaitZeroClock(hostTicks: ticks, allowObservedStreams: true,
                allowObservedDirectSounds: true, allowObservedTimers: dispatchable, allowUntimedEventFrame: true)
        }
        if phase == .waiting {
            return try consumeResearchSkipTime(hostTicks: ticks, observedAudio: observedAudio)
        }
        return try sampleLiveDialogueSkipClock(ticks: ticks)
    }
}
