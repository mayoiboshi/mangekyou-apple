import Foundation

extension ScriptMachine {
    public mutating func dispatchDueTimer() throws -> Bool {
        guard timerReturn == nil, phase == .ready || phase == .waiting || phase == .waitingForEvent,
              let handle = storage.timers.keys.sorted().first(where: {
                  guard let timer = storage.timers[$0], timer.enabled, timer.callback != nil else { return false }
                  return timer.elapsed >= timer.interval
              }), let timer = storage.timers[handle], let callback = timer.callback else { return false }
        guard storage.frames.count < maximumFrames, timer.argument.isEmpty else {
            throw ResourceError.rejected("timer_callback_arguments_or_frame_limit")
        }
        storage.timers[handle]?.elapsed = 0
        storage.frames.append(ScriptFrame(returnIndex: pc, returnProgram: program, entryLabel: callback.label))
        timerReturn = (storage.frames.count, phase, clickWaitRemaining, clickWaitInitial)
        clickWaitRemaining = nil
        transferControl(to: callback.program, at: callback.index)
        phase = .ready
        return true
    }

    /// Remaining ticks to the next modeled placement endpoint.
    public var ticksUntilPlacementEndpoint: Int32? {
        storage.placementTransitions.values.map { $0.duration - $0.elapsed }.min()
    }

    /// Placement animations for which the native canvas can show intermediate positions.
    public var hasSampledPlacementTransition: Bool {
        storage.placementTransitions.contains { handle, transition in
            if let image = storage.images[handle] {
                guard image.isDrawable, image.resource != nil else { return false }
                if let savedMode = transition.savedMode {
                    return savedMode == 1 || savedMode == 3 || savedMode == 15
                }
                return canStartFromTitle || image.motion?.mode == 3 || image.motion?.mode == 15
            }
            return storage.enabledButtons.contains(handle)
                && (canStartFromTitle || storage.buttonMotion[handle]?.mode == 3)
        }
    }

    package func hasAdvancingImage(sourceSHA256: String) -> Bool {
        storage.images.values.contains {
            $0.isDrawable && $0.resource?.sourceSHA256 == sourceSHA256 &&
                $0.motionStartTick != nil && ($0.playbackSpeed ?? 100) > 0 &&
                !$0.standaloneVideoIsPaused(in: researchVideoSaveProfiles)
        }
    }

    public var pendingOpacityImages: Set<UInt64> {
        Set(storage.images.compactMap { handle, image in
            image.opacityEndpoint == nil ? nil : handle
        })
    }

    public var ticksUntilOpacityEndpoint: Int32? {
        storage.images.values.compactMap { $0.opacityEndpoint.map { max(1, $0.remaining) } }.min()
    }

    package var researchHasActiveTimers: Bool { storage.timers.values.contains { $0.enabled } }

    package var researchTimedStopFrameStateDiagnostic: String {
        let active = storage.soundChannels.filter { $0.value.playing }.keys
        let streams = active.filter { ScriptStorage.isStreamHandle($0) }.count
        let direct = active.filter { ScriptStorage.isDirectSoundHandle($0) }.count
        let timers = storage.timers.values.filter { $0.enabled }.count
        let movies = storage.movies.values.filter { ($0.remainingTicks ?? 0) > 0 }.count
        let stop = timedStopRequest.map { "\($0.duration)/\($0.alternateDuration)" } ?? "none"
        let linked = storage.linkedPrimaryPlayMode.map(String.init) ?? "nil"
        return "phase=\(phase.rawValue),systemPlayMode=\(storage.systemPlayMode),linkedPrimaryPlayMode=\(linked)," +
            "engineField98=\(storage.engineField98 ?? -1),pendingSkip=\(storage.researchSkipTime),timedStop=\(stop)," +
            "activeTimers=\(timers),ticksUntilTimer=\(ticksUntilTimer ?? -1),activeAudio=\(active.count)," +
            "streams=\(streams),directSounds=\(direct),activeMovies=\(movies)"
    }

    package func validateResearchChoiceWaitClock() throws {
        guard phase == .waiting, storage.researchSkipTime == 0,
              !researchZeroWaitClockPending, !storage.researchZeroClockHistoryUncertain,
              storage.linkedPrimaryPlayMode == nil,
              !storage.movies.values.contains(where: { ($0.remainingTicks ?? 0) > 0 }),
              storage.soundChannels.filter({ $0.value.playing }).keys.allSatisfy(ScriptStorage.isStreamHandle) else {
            throw ResourceError.rejected("research_choice_wait_clock_outside_profile")
        }
    }

    /// Explicit research frame: only the observed counter and existing headless clocks.
    package mutating func advanceResearchDrawFrame(ticks: Int32, allowObservedStreams: Bool = false,
                                                   consumePendingSkipTime: Bool = false,
                                                   allowObservedDirectSounds: Bool = false,
                                                   allowVerifiedStreamIdentity: Bool = false,
                                                   allowSingleCallbackTimer: Bool = false) throws {
        guard phase == .waitingForFrame, let count = storage.drawRequestCount, count > 0, ticks > 0,
              storage.linkedPrimaryPlayMode == nil else {
            throw ResourceError.rejected("draw_frame_invalid_state")
        }
        let pendingSkip = storage.researchSkipTime
        guard pendingSkip == 0 || (consumePendingSkipTime && allowResearchSkipTimeCandidate) else {
            throw ResourceError.rejected("draw_frame_pending_skip_time_unsupported")
        }
        let activeTimers = storage.timers.filter { $0.value.enabled }
        let singleCallbackTimerProfile = pendingSkip > 0 && count == 1 && activeTimers.count == 1 &&
            activeTimers.values.allSatisfy { $0.interval > 0 && $0.elapsed >= 0 && $0.elapsed < $0.interval &&
                $0.callback != nil && $0.argument.isEmpty }
        guard activeTimers.isEmpty || (allowSingleCallbackTimer && singleCallbackTimerProfile) else {
            throw ResourceError.rejected("draw_frame_active_timer_unsupported")
        }
        let baseTicks: Int32 = (storage.engineField98 ?? 0) > 0 ? 0 : ticks
        let (effectiveTicks, overflow) = baseTicks.addingReportingOverflow(pendingSkip)
        guard !overflow, effectiveTicks <= 60_000 else { throw ResourceError.rejected("draw_frame_skip_time_limit") }
        guard !storage.researchZeroClockHistoryUncertain else {
            throw ResourceError.rejected("draw_frame_zero_history_unmodelled")
        }
        guard (storage.engineField98 ?? 0) >= 0 else { throw ResourceError.rejected("draw_frame_zero_clock_unsupported") }
        let activeAudio = storage.soundChannels.filter { $0.value.playing }
        guard activeAudio.keys.allSatisfy({ handle in
            ((allowObservedStreams || allowVerifiedStreamIdentity) && ScriptStorage.isStreamHandle(handle)) ||
            (allowObservedDirectSounds && ScriptStorage.isDirectSoundHandle(handle))
        }) else { throw ResourceError.rejected("draw_frame_active_audio_unsupported") }
        guard !storage.movies.values.contains(where: { ($0.remainingTicks ?? 0) > 0 }) else { throw ResourceError.rejected("draw_frame_active_movie_unsupported") }
        if (storage.engineField98 ?? 0) > 0 {
            // 0x6ac25d...0x6ac270 clears +0x98 and zeroes the base
            // elapsed value before the pending-time field is applied.
            storage.engineField98 = 0
            researchDrawZeroClockFrames += 1
            // The skip-mode flag is sampled earlier in the same native update,
            // even when this later zero-clock branch suppresses elapsed time.
            if allowResearchSkipFrameCandidate {
                storage.researchSystemSkip = (3...5).contains(storage.systemPlayMode)
                researchSkipFrameSamples += 1
            }
            try advancePlacementClock(ticks: effectiveTicks)
        } else {
            try advancePlacementClock(ticks: effectiveTicks)
        }
        researchSkipTimeConsumed += Int64(pendingSkip)
        storage.researchSkipTime = 0
        storage.drawRequestCount = count > 1 ? count - 1 : nil
        if count == 1 { phase = .ready }
        if singleCallbackTimerProfile, let (handle, timer) = activeTimers.first {
            let accumulated = Int64(timer.elapsed) + Int64(effectiveTicks)
            if accumulated >= Int64(timer.interval) {
                guard try dispatchDueTimer() else {
                    throw ResourceError.rejected("draw_frame_timer_dispatch_failed")
                }
                // Snow EXE offset 3293920: retain the interval remainder,
                // then run one timer callback for this frame.
                storage.timers[handle]?.elapsed = Int32(accumulated % Int64(timer.interval))
            }
        }
    }

    package var researchVisualTicks: Int64 { storage.visualTicks }

    /// Advance the headless visual clock to known endpoints.
    package mutating func consumeResearchWaitZeroClock(hostTicks: Int32, allowObservedStreams: Bool = false,
                                                       allowVerifiedStreamIdentity: Bool = false,
                                                       allowObservedTimers: Bool = false,
                                                       allowFreshTimedWait: Bool = false,
                                                       allowUntimedEventFrame: Bool = false,
                                                       allowTimedStopSkip: Bool = false,
                                                       allowSingleFiniteWaitTimer: Bool = false,
                                                       allowSingleTimedStopTimer: Bool = false,
                                                       allowLinkedSystemTask: Bool = false) throws -> Int32 {
        guard hostTicks >= 0 else { throw ResourceError.rejected("zero_clock_negative_host_ticks") }
        // The caller of the fresh-timed-wait path must establish that the last
        // zero was executed in the same uninterrupted script continuation.
        let freshZero = allowFreshTimedWait && (researchFiniteWaitZeroClockPending ||
            (isResearchMessageClickTimedWait && (storage.engineField98 ?? 0) > 0))
        guard (researchZeroWaitClockPending || freshZero), hostTicks > 0 else { return hostTicks }
        let untimedEvent = phase == .waitingForEvent && timedStopRequest == nil && allowUntimedEventFrame
        let timedStop = allowTimedStopSkip && isResearchMessageClickTimedWait && (timedStopRequest?.duration ?? 0) > 0
        let finiteWait = phase == .waiting && (clickWaitRemaining ?? -1) >= 0
        guard phase == .waiting || (phase == .waitingForEvent && (timedStopRequest != nil || allowUntimedEventFrame)),
              storage.linkedPrimaryPlayMode == nil || (allowLinkedSystemTask && (finiteWait || untimedEvent)) else {
            throw ResourceError.rejected("zero_clock_wait_state_unsupported")
        }
        guard !storage.researchZeroClockHistoryUncertain else { throw ResourceError.rejected("zero_clock_history_unmodelled") }
        let pendingSkip = storage.researchSkipTime
        let activeAudio = storage.soundChannels.filter { $0.value.playing }
        let activeTimers = storage.timers.filter { $0.value.enabled }
        let finiteWaitTimerProfile = allowSingleFiniteWaitTimer && finiteWait &&
            storage.linkedPrimaryPlayMode == nil && timerReturn == nil &&
            researchZeroWaitClockPending && (storage.engineField98 ?? 0) > 0 && pendingSkip > 0 &&
            (activeAudio.isEmpty || ((allowObservedStreams || allowVerifiedStreamIdentity) &&
                activeAudio.keys.allSatisfy(ScriptStorage.isStreamHandle))) &&
            activeTimers.count <= 1 &&
            activeTimers.values.allSatisfy { $0.interval > 0 && $0.elapsed >= 0 && $0.elapsed < $0.interval &&
                $0.callback != nil && $0.argument.isEmpty } &&
            !storage.movies.values.contains(where: { ($0.remainingTicks ?? 0) > 0 })
        let timedStopTimerProfile: Bool
        if allowSingleTimedStopTimer, phase == .waitingForEvent,
           let request = timedStopRequest, request.duration > 0, request.alternateDuration > 0 {
            timedStopTimerProfile = stopCallback != nil && stopCallbackFrameDepth == nil &&
                storage.linkedPrimaryPlayMode == nil && timerReturn == nil && researchZeroWaitClockPending &&
                (storage.engineField98 ?? 0) > 0 && pendingSkip > 0 &&
                pendingSkip <= request.duration && pendingSkip <= request.alternateDuration &&
                (activeAudio.isEmpty || ((allowObservedStreams || allowVerifiedStreamIdentity) &&
                    activeAudio.keys.allSatisfy(ScriptStorage.isStreamHandle))) &&
                activeTimers.count <= 1 &&
                activeTimers.values.allSatisfy { $0.interval > 0 && $0.elapsed >= 0 && $0.elapsed < $0.interval &&
                    $0.callback != nil && $0.argument.isEmpty } &&
                !storage.movies.values.contains(where: { ($0.remainingTicks ?? 0) > 0 })
        } else {
            timedStopTimerProfile = false
        }
        if pendingSkip != 0 {
            // Snow raw 0x34d00e–0x34d0b7 resets the base delta, adds the pending
            // time and applies it to both positive stop countdowns.
            // The script \\skip writer is supported in normal mode; the host must
            // still observe active streams before applying the saved frame delta.
            let active = storage.soundChannels.filter { $0.value.playing }
            guard phase == .waiting || untimedEvent || timedStop || finiteWaitTimerProfile || timedStopTimerProfile,
                  !researchHasActiveTimers || (allowObservedTimers && untimedEvent && active.isEmpty) ||
                    finiteWaitTimerProfile || timedStopTimerProfile,
                  (active.isEmpty || ((allowObservedStreams || allowVerifiedStreamIdentity) &&
                    active.keys.allSatisfy(ScriptStorage.isStreamHandle))),
                  !storage.movies.values.contains(where: { ($0.remainingTicks ?? 0) > 0 }) else {
                throw ResourceError.rejected("zero_clock_pending_skip_time_unsupported")
            }
        }
        guard allowObservedTimers || !researchHasActiveTimers || finiteWaitTimerProfile || timedStopTimerProfile else {
            throw ResourceError.rejected("zero_clock_active_timer_unsupported")
        }
        guard activeAudio.isEmpty || ((allowObservedStreams || allowVerifiedStreamIdentity) &&
              activeAudio.keys.allSatisfy(ScriptStorage.isStreamHandle)) else {
            throw ResourceError.rejected("zero_clock_active_audio_unsupported")
        }
        guard !storage.movies.values.contains(where: { ($0.remainingTicks ?? 0) > 0 }) else { throw ResourceError.rejected("zero_clock_active_movie_unsupported") }
        // 0x6ac25d...0x6ac270 clears +0x98 and zeroes the base elapsed
        // amount; the separate mode flag is sampled earlier in this update.
        storage.engineField98 = 0
        researchWaitZeroClockFrames += 1
        if allowResearchSkipFrameCandidate, storage.linkedPrimaryPlayMode == nil {
            storage.researchSystemSkip = (3...5).contains(storage.systemPlayMode)
            researchSkipFrameSamples += 1
        }
        researchSkipTimeConsumed += Int64(pendingSkip)
        storage.researchSkipTime = 0
        return pendingSkip
    }

    package mutating func advanceResearchSilentEventZeroFrame(hostTicks: Int32) throws {
        let timers = storage.timers.filter { $0.value.enabled }
        guard phase == .waitingForEvent, timedStopRequest == nil, timerReturn == nil,
              activeSoundChannels.isEmpty, timers.count == 1, let (handle, timer) = timers.first,
              timer.interval > 0, timer.callback != nil, timer.argument.isEmpty else {
            throw ResourceError.rejected("silent_event_zero_clock_timer_outside_profile")
        }
        let ticks = try consumeResearchWaitZeroClock(hostTicks: hostTicks,
            allowObservedTimers: true, allowUntimedEventFrame: true)
        try advancePlacementClock(ticks: ticks)
        if try dispatchDueTimer() {
            // Snow's elapsed-time timer keeps the remainder before calling its label (raw 0x32432c).
            storage.timers[handle]?.elapsed = Int32((Int64(timer.elapsed) + Int64(ticks)) % Int64(timer.interval))
        }
    }

    package mutating func advanceResearchUntimedEventSkipFrame(hostTicks: Int32,
                                                               allowObservedStreams: Bool = false,
                                                               allowVerifiedStreamIdentity: Bool = false) throws -> Int32 {
        let timers = storage.timers.filter { $0.value.enabled }
        let activeAudio = storage.soundChannels.filter { $0.value.playing }
        let pendingSkip = storage.researchSkipTime
        let zeroBase = (storage.engineField98 ?? 0) > 0
        let baseTicks: Int32 = zeroBase ? 0 : hostTicks
        let (effectiveTicks, overflow) = baseTicks.addingReportingOverflow(pendingSkip)
        guard phase == .waitingForEvent, timedStopRequest == nil, hasScopedStop, timerReturn == nil,
              storage.linkedPrimaryPlayMode == nil, allowResearchSkipTimeCandidate,
              pendingSkip > 0, !storage.researchZeroClockHistoryUncertain,
              (storage.engineField98 ?? 0) >= 0,
              !overflow, effectiveTicks > 0, effectiveTicks <= 60_000,
              hostTicks > 0, hostTicks <= 1_000,
              timers.count <= 1,
              timers.values.allSatisfy({ $0.interval > 0 && $0.elapsed >= 0 && $0.elapsed < $0.interval &&
                  $0.callback != nil && $0.argument.isEmpty }),
              activeAudio.isEmpty || ((allowObservedStreams || allowVerifiedStreamIdentity) &&
                  activeAudio.keys.allSatisfy(ScriptStorage.isStreamHandle)),
              !storage.movies.values.contains(where: { ($0.remainingTicks ?? 0) > 0 }) else {
            throw ResourceError.rejected("untimed_event_skip_frame_outside_profile")
        }
        if zeroBase {
            storage.engineField98 = 0
            researchWaitZeroClockFrames += 1
        }
        researchSkipTimeConsumed += Int64(pendingSkip)
        storage.researchSkipTime = 0
        try advancePlacementClock(ticks: effectiveTicks)
        if ticksUntilTimer == 0, let (handle, timer) = timers.first {
            guard try dispatchDueTimer() else {
                throw ResourceError.rejected("untimed_event_skip_frame_timer_dispatch_failed")
            }
            // Snow EXE offset 3293920: retain the interval remainder, then
            // schedule one timer callback from the same frame update.
            storage.timers[handle]?.elapsed = Int32((Int64(timer.elapsed) + Int64(effectiveTicks)) % Int64(timer.interval))
        }
        return effectiveTicks
    }

    package mutating func advanceResearchFiniteWaitSkipFrame(hostTicks: Int32,
                                                             allowObservedStreams: Bool = false,
                                                             allowVerifiedStreamIdentity: Bool = false) throws -> Int32 {
        let timers = storage.timers.filter { $0.value.enabled }
        let timer = timers.first
        guard phase == .waiting, let remaining = clickWaitRemaining, remaining > 0,
              timerReturn == nil, storage.linkedPrimaryPlayMode == nil,
              storage.researchSkipTime > 0, storage.researchSkipTime <= remaining,
              timers.count <= 1,
              timer.map({ $0.value.interval > 0 && $0.value.elapsed >= 0 &&
                  $0.value.elapsed < $0.value.interval && $0.value.callback != nil && $0.value.argument.isEmpty }) ?? true,
              hostTicks > 0, hostTicks <= remaining, hostTicks <= 1_000 else {
            throw ResourceError.rejected("finite_wait_skip_frame_outside_profile")
        }
        let activeAudio = storage.soundChannels.filter { $0.value.playing }
        guard activeAudio.isEmpty || ((allowObservedStreams || allowVerifiedStreamIdentity) &&
              activeAudio.keys.allSatisfy(ScriptStorage.isStreamHandle)) else {
            throw ResourceError.rejected("finite_wait_skip_frame_active_audio_unsupported")
        }
        guard !storage.movies.values.contains(where: { ($0.remainingTicks ?? 0) > 0 }) else {
            throw ResourceError.rejected("finite_wait_skip_frame_active_movie_unsupported")
        }
        let zeroBase = researchZeroWaitClockPending && (storage.engineField98 ?? 0) > 0
        let baseTicks = zeroBase ? 0 : hostTicks
        let (expectedElapsed, overflow) = baseTicks.addingReportingOverflow(storage.researchSkipTime)
        guard !overflow, expectedElapsed > 0, expectedElapsed <= remaining else {
            throw ResourceError.rejected("finite_wait_skip_frame_delta_outside_profile")
        }
        let elapsed = zeroBase
            ? try consumeResearchWaitZeroClock(hostTicks: hostTicks,
                allowObservedStreams: allowObservedStreams, allowVerifiedStreamIdentity: allowVerifiedStreamIdentity,
                allowSingleFiniteWaitTimer: true)
            : try consumeResearchSkipTime(hostTicks: hostTicks, allowObservedStreams: allowObservedStreams,
                allowVerifiedStreamIdentity: allowVerifiedStreamIdentity, allowSingleFiniteWaitTimer: true)
        guard elapsed > 0, elapsed <= remaining else {
            throw ResourceError.rejected("finite_wait_skip_frame_delta_outside_profile")
        }
        try advanceClickWait(ticks: elapsed)
        try advancePlacementClock(ticks: elapsed)
        if ticksUntilTimer == 0, let timerEntry = timers.first {
            let (handle, timer) = timerEntry
            guard try dispatchDueTimer() else {
                throw ResourceError.rejected("finite_wait_skip_frame_timer_dispatch_failed")
            }
            // Snow EXE offset 3293920: TimeMove retains the interval remainder
            // before the single timer callback runs on the next host step.
            let remainder = Int32((Int64(timer.elapsed) + Int64(elapsed)) % Int64(timer.interval))
            storage.timers[handle]?.elapsed = remainder
        }
        return elapsed
    }

    package mutating func advanceScriptSkipTimeClockFrame(
        hostTicks: Int32,
        allowObservedStreams: Bool = false
    ) throws -> Int32 {
        // The fixed Snow frame updater consumes script-written +0x98 time on a
        // normal host frame. System Skip mode sampling remains separately gated.
        // The zero-clock frame applies the script delta once to placement.
        // A shorter finite click wait saturates independently (advanceClickWait).
        // Keep timers, movies, linked tasks and unobserved streams out of this case.
        if phase == .waiting, let remaining = clickWaitRemaining, remaining > 0,
           storage.researchSkipTime > remaining, storage.researchSkipTime <= 60_000,
           researchZeroWaitClockPending, !storage.researchZeroClockHistoryUncertain,
           !allowResearchSkipTimeCandidate, timerReturn == nil, !researchHasActiveTimers,
           storage.linkedPrimaryPlayMode == nil, hostTicks > 0, hostTicks <= min(remaining, 1_000) {
            var next = self
            let elapsed = try next.consumeResearchWaitZeroClock(
                hostTicks: hostTicks, allowObservedStreams: allowObservedStreams)
            guard elapsed == storage.researchSkipTime, next.pendingResearchSkipTime == 0 else {
                throw ResourceError.rejected("script_zero_frame_delta_unverified")
            }
            try next.advanceClickWait(ticks: elapsed)
            try next.advancePlacementClock(ticks: elapsed)
            self = next
            return elapsed
        }
        return try advanceResearchFiniteWaitSkipFrame(hostTicks: hostTicks, allowObservedStreams: allowObservedStreams)
    }

    package func finiteWaitSkipFrameFailureContext(
        hostTicks: Int32,
        allowObservedStreams: Bool,
        allowVerifiedStreamIdentity: Bool
    ) -> String {
        let timers = storage.timers.filter { $0.value.enabled }
        let timer = timers.sorted { $0.key < $1.key }.first?.value
        let activeAudio = storage.soundChannels.filter { $0.value.playing }
        let activeMovies = storage.movies.values.filter { ($0.remainingTicks ?? 0) > 0 }
        let remaining = clickWaitRemaining
        var failed: [String] = []
        if phase != .waiting { failed.append("phase") }
        if remaining == nil || (remaining ?? 0) <= 0 { failed.append("remaining_wait") }
        if timerReturn != nil { failed.append("timer_return") }
        if storage.linkedPrimaryPlayMode != nil { failed.append("linked_primary_play_mode") }
        if storage.researchSkipTime <= 0 || remaining.map({ storage.researchSkipTime > $0 }) == true {
            failed.append("pending_skip_range")
        }
        if timers.count > 1 { failed.append("timer_count") }
        if let timer,
           timer.interval <= 0 || timer.elapsed < 0 || timer.elapsed >= timer.interval ||
            timer.callback == nil || !timer.argument.isEmpty {
            failed.append("timer_profile")
        }
        if !activeAudio.isEmpty &&
            !((allowObservedStreams || allowVerifiedStreamIdentity) &&
              activeAudio.keys.allSatisfy(ScriptStorage.isStreamHandle)) {
            failed.append("active_audio_profile")
        }
        if !activeMovies.isEmpty { failed.append("active_movie") }
        if hostTicks <= 0 || remaining.map({ hostTicks > $0 }) != false || hostTicks > 1_000 {
            failed.append("host_tick_bounds")
        }
        if !allowResearchSkipTimeCandidate { failed.append("skip_candidate_disabled") }
        if storage.researchZeroClockHistoryUncertain { failed.append("zero_clock_history_uncertain") }
        if (storage.engineField98 ?? 0) < 0 { failed.append("engine_field_98_negative") }
        let linked = storage.linkedPrimaryPlayMode.map(String.init) ?? "nil"
        let interval = timer.map { String($0.interval) } ?? "nil"
        let elapsed = timer.map { String($0.elapsed) } ?? "nil"
        let callback = timer.map { $0.callback == nil ? "0" : "1" } ?? "nil"
        let emptyArgument = timer.map { $0.argument.isEmpty ? "1" : "0" } ?? "nil"
        let audioStreamOnly = activeAudio.isEmpty || activeAudio.keys.allSatisfy(ScriptStorage.isStreamHandle)
        let movieRemaining = activeMovies.map { $0.remainingTicks ?? 0 }.max() ?? 0
        return "phase=\(phase.rawValue) remaining=\(remaining ?? -1) host_ticks=\(hostTicks) " +
            "pending_skip=\(storage.researchSkipTime) linked_primary_play_mode=\(linked) " +
            "timer_return=\(timerReturn == nil ? 0 : 1) active_timers=\(timers.count) " +
            "timer_interval=\(interval) timer_elapsed=\(elapsed) timer_callback=\(callback) " +
            "timer_argument_empty=\(emptyArgument) active_audio=\(activeAudio.count) " +
            "active_audio_stream_only=\(audioStreamOnly ? 1 : 0) observed_streams=\(allowObservedStreams ? 1 : 0) " +
            "verified_stream_identity=\(allowVerifiedStreamIdentity ? 1 : 0) active_movies=\(activeMovies.count) " +
            "max_movie_remaining=\(movieRemaining) zero_clock_history_uncertain=\(storage.researchZeroClockHistoryUncertain ? 1 : 0) " +
            "engine_field_98=\(storage.engineField98 ?? -1) failed_guard_checks=\(failed.joined(separator: ","))"
    }

    package mutating func advanceResearchTimedStopSkipFrame(hostTicks: Int32,
                                                            allowObservedStreams: Bool = false,
                                                            allowVerifiedStreamIdentity: Bool = false) throws -> Int32 {
        let timers = storage.timers.filter { $0.value.enabled }
        let timer = timers.first
        guard phase == .waitingForEvent, let request = timedStopRequest,
              request.duration > 0, request.alternateDuration > 0,
              stopCallback != nil, stopCallbackFrameDepth == nil, timerReturn == nil,
              storage.linkedPrimaryPlayMode == nil, storage.researchSkipTime > 0,
              storage.researchSkipTime <= request.duration,
              storage.researchSkipTime <= request.alternateDuration,
              timers.count <= 1,
              timer.map({ $0.value.interval > 0 && $0.value.elapsed >= 0 &&
                  $0.value.elapsed < $0.value.interval && $0.value.callback != nil && $0.value.argument.isEmpty }) ?? true,
              hostTicks > 0, hostTicks <= request.duration, hostTicks <= request.alternateDuration,
              hostTicks <= 1_000 else {
            throw ResourceError.rejected("timed_stop_skip_frame_outside_profile")
        }
        let activeAudio = storage.soundChannels.filter { $0.value.playing }
        guard activeAudio.isEmpty || ((allowObservedStreams || allowVerifiedStreamIdentity) &&
              activeAudio.keys.allSatisfy(ScriptStorage.isStreamHandle)) else {
            throw ResourceError.rejected("timed_stop_skip_frame_active_audio_unsupported")
        }
        guard !storage.movies.values.contains(where: { ($0.remainingTicks ?? 0) > 0 }) else {
            throw ResourceError.rejected("timed_stop_skip_frame_active_movie_unsupported")
        }
        let zeroBase = researchZeroWaitClockPending && (storage.engineField98 ?? 0) > 0
        let baseTicks = zeroBase ? 0 : hostTicks
        let (expectedElapsed, overflow) = baseTicks.addingReportingOverflow(storage.researchSkipTime)
        guard !overflow, expectedElapsed > 0,
              expectedElapsed <= request.duration, expectedElapsed <= request.alternateDuration else {
            throw ResourceError.rejected("timed_stop_skip_frame_delta_outside_profile")
        }
        let elapsed = zeroBase
            ? try consumeResearchWaitZeroClock(hostTicks: hostTicks,
                allowObservedStreams: allowObservedStreams, allowVerifiedStreamIdentity: allowVerifiedStreamIdentity,
                allowSingleTimedStopTimer: true)
            : try consumeResearchSkipTime(hostTicks: hostTicks, allowObservedStreams: allowObservedStreams,
                allowVerifiedStreamIdentity: allowVerifiedStreamIdentity, allowSingleTimedStopTimer: true)
        guard elapsed > 0, elapsed <= request.duration, elapsed <= request.alternateDuration else {
            throw ResourceError.rejected("timed_stop_skip_frame_delta_outside_profile")
        }
        try advanceTimedStop(ticks: elapsed)
        try advancePlacementClock(ticks: elapsed)
        if ticksUntilTimer == 0, let timerEntry = timers.first {
            let (handle, timer) = timerEntry
            guard try dispatchDueTimer() else {
                throw ResourceError.rejected("timed_stop_skip_frame_timer_dispatch_failed")
            }
            // Snow EXE offset 3293920: TimeMove retains the interval remainder
            // before the single timer callback runs on the next host step.
            let remainder = Int32((Int64(timer.elapsed) + Int64(elapsed)) % Int64(timer.interval))
            storage.timers[handle]?.elapsed = remainder
        }
        return elapsed
    }

    package mutating func consumeResearchSkipTime(hostTicks: Int32,
                                                   allowLinkedSystemTask: Bool = false,
                                                   allowObservedStreams: Bool = false,
                                                   allowVerifiedStreamIdentity: Bool = false,
                                                   allowSingleFiniteWaitTimer: Bool = false,
                                                   allowSingleTimedStopTimer: Bool = false) throws -> Int32 {
        guard hostTicks >= 0 else { throw ResourceError.rejected("negative_placement_ticks") }
        // The +0x98 budget written by script `skip` advances with a normal host
        // wait. Research frame injection and system Skip mode remain gated.
        guard hostTicks > 0, storage.researchSkipTime > 0 else { return hostTicks }
        let activeTimers = storage.timers.filter { $0.value.enabled }
        let activeAudio = storage.soundChannels.filter { $0.value.playing }
        let finiteWaitTimerProfile = allowSingleFiniteWaitTimer && phase == .waiting &&
            (clickWaitRemaining ?? -1) >= 0 && storage.linkedPrimaryPlayMode == nil && timerReturn == nil &&
            !researchZeroWaitClockPending && (storage.engineField98 ?? 0) <= 0 &&
            storage.researchSkipTime <= (clickWaitRemaining ?? -1) &&
            (activeAudio.isEmpty || ((allowObservedStreams || allowVerifiedStreamIdentity) &&
                activeAudio.keys.allSatisfy(ScriptStorage.isStreamHandle))) &&
            activeTimers.count <= 1 &&
            activeTimers.values.allSatisfy { $0.interval > 0 && $0.elapsed >= 0 && $0.elapsed < $0.interval &&
                $0.callback != nil && $0.argument.isEmpty } &&
            !storage.movies.values.contains(where: { ($0.remainingTicks ?? 0) > 0 })
        let timedStopTimerProfile = allowSingleTimedStopTimer && phase == .waitingForEvent &&
            timedStopRequest.map { $0.duration > 0 && $0.alternateDuration > 0 } == true &&
            stopCallback != nil && stopCallbackFrameDepth == nil && timerReturn == nil &&
            storage.linkedPrimaryPlayMode == nil && !researchZeroWaitClockPending &&
            (storage.engineField98 ?? 0) <= 0 &&
            storage.researchSkipTime <= (timedStopRequest?.duration ?? 0) &&
            storage.researchSkipTime <= (timedStopRequest?.alternateDuration ?? 0) &&
            (activeAudio.isEmpty || ((allowObservedStreams || allowVerifiedStreamIdentity) &&
                activeAudio.keys.allSatisfy(ScriptStorage.isStreamHandle))) &&
            activeTimers.count <= 1 &&
            activeTimers.values.allSatisfy { $0.interval > 0 && $0.elapsed >= 0 && $0.elapsed < $0.interval &&
                $0.callback != nil && $0.argument.isEmpty } &&
            !storage.movies.values.contains(where: { ($0.remainingTicks ?? 0) > 0 })
        let linkedWait = allowLinkedSystemTask && storage.linkedPrimaryPlayMode != nil &&
            ((phase == .waiting && (clickWaitRemaining ?? -1) >= 0) ||
             (phase == .waitingForEvent && timedStopRequest == nil))
        guard linkedWait || (phase == .waiting && storage.linkedPrimaryPlayMode == nil) ||
              finiteWaitTimerProfile || timedStopTimerProfile else {
            throw ResourceError.rejected("skip_time_scheduler_unsupported")
        }
        guard activeTimers.isEmpty || finiteWaitTimerProfile || timedStopTimerProfile else {
            throw ResourceError.rejected("skip_time_active_timer_unsupported")
        }
        guard activeAudio.isEmpty || ((finiteWaitTimerProfile || timedStopTimerProfile) &&
              (allowObservedStreams || allowVerifiedStreamIdentity) &&
              activeAudio.keys.allSatisfy(ScriptStorage.isStreamHandle)) else {
            throw ResourceError.rejected("skip_time_active_audio_unsupported")
        }
        guard !storage.movies.values.contains(where: { ($0.remainingTicks ?? 0) > 0 }) else {
            throw ResourceError.rejected("skip_time_active_movie_unsupported")
        }
        let (total, overflow) = hostTicks.addingReportingOverflow(storage.researchSkipTime)
        guard !overflow else { throw ResourceError.rejected("skip_time_overflow") }
        if timedStopTimerProfile, let request = timedStopRequest {
            guard total <= request.duration, total <= request.alternateDuration else {
                throw ResourceError.rejected("skip_time_timed_stop_delta_outside_profile")
            }
        }
        researchSkipTimeConsumed += Int64(storage.researchSkipTime)
        storage.researchSkipTime = 0
        return total
    }

    public mutating func advancePlacementClock(ticks: Int32) throws {
        guard ticks >= 0 else { throw ResourceError.rejected("negative_placement_ticks") }
        if ticks > 0, allowResearchSkipFrameCandidate, (storage.engineField98 ?? 0) > 0 {
            // This generic host path has not modelled the native zero branch.
            storage.researchZeroClockHistoryUncertain = true
        }
        if allowResearchSkipFrameCandidate, ticks > 0, storage.linkedPrimaryPlayMode == nil {
            // 0x6abb12...0x6abb71 resets the flag and sets it for modes 3...5.
            // This candidate assumes the separate context flag is clear and
            // does not model the remaining native flag writers.
            storage.researchSystemSkip = (3...5).contains(storage.systemPlayMode)
            researchSkipFrameSamples += 1
        }
        advanceTimerClock(ticks: ticks)
        for (handle, var movie) in storage.movies {
            if let remaining = movie.remainingTicks, remaining > 0 {
                movie.remainingTicks = max(0, remaining - ticks)
                storage.movies[handle] = movie
            }
        }
        advanceVisualClock(ticks: ticks)
    }

    package mutating func advanceTimerClock(ticks: Int32) {
        guard ticks > 0 else { return }
        for (handle, var timer) in storage.timers {
            let elapsed = timer.enabled ? timer.elapsed + min(ticks, timer.interval - timer.elapsed) : 0
            if elapsed != timer.elapsed {
                timer.elapsed = elapsed
                storage.timers[handle] = timer
            }
        }
    }

    public mutating func advanceVisualClock(ticks: Int32) {
        guard ticks > 0 else { return }
        let previousVisualTicks = storage.visualTicks
        let advancedTicks = min(Int64(ticks), Int64.max - storage.visualTicks)
        storage.visualTicks += advancedTicks
        let generatorDelta = UInt32(truncatingIfNeeded: ticks)
        for (handle, var image) in storage.images where image.enabled &&
            (!image.generatorRequests.isEmpty || image.generatorFilterModeClock != nil) {
            for (index, var request) in image.generatorRequests {
                request.currentTime = (request.currentTime &+ generatorDelta) & 0x0fff_ffff
                image.generatorRequests[index] = request
            }
            image.advanceGeneratorFilterModeClock(generatorDelta)
            storage.images[handle] = image
        }
        for (handle, var image) in storage.images {
            guard let snapshot = image.savedLayerTimeSnapshot,
                  snapshot.visualTick == previousVisualTicks else { continue }
            if !image.enabled || image.selectedMember == nil ||
               (!image.isTheoraResource && !image.hasExtendedContainerMetadata && image.resource != nil && image.memberCount <= 1) {
                // 0x5ab268 skips motion updates while disabled. An object with
                // no selected action has no layer clock to advance either.
                image.savedLayerTimeSnapshot = .init(times: snapshot.times, auxiliary: snapshot.auxiliary,
                                                     visualTick: storage.visualTicks)
                storage.images[handle] = image
                continue
            }
            let nativeVideoLimit = image.canUseStandaloneVideoClock &&
                image.researchVideoProfile(in: researchVideoSaveProfiles) == nil ? image.standaloneClockLimit : nil
            // ps writes manager +0x440. The normal layer update reads +0x43c,
            // which receives the animation speed independently of ps.
            guard (0...3_000).contains(image.animationSpeed ?? 100),
                  image.hasIndependentActionClock || (image.playbackSpeed ?? 100) == 100,
                  let resource = image.resource, let action = image.selectedMember,
                  nativeVideoLimit != nil || imageLayerClockAdvance != nil else { continue }
            let cycle = nativeVideoLimit != nil ? 1 : max(1, savedMotionUpdateThreshold?(resource) ?? 1)
            let speed = Float(Double(image.animationSpeed ?? 100) * 0.01)
            let scaled = Float(Double(Float(ticks)) * Double(speed) + Double(image.layerClockRemainder))
            guard scaled.isFinite, (0...1_000_000_000).contains(scaled) else { continue }
            let effectiveDelta: Float
            if scaled < Float(cycle) {
                image.layerClockRemainder = scaled
                effectiveDelta = 0
            } else if cycle == 1 {
                image.layerClockRemainder = 0
                effectiveDelta = scaled
            } else {
                let rounded = Int64(scaled.rounded(.toNearestOrEven))
                let quantized = (rounded / Int64(cycle)) * Int64(cycle)
                effectiveDelta = Float(quantized)
                image.layerClockRemainder = Float(Double(scaled) - Double(effectiveDelta))
            }
            var remaining = effectiveDelta
            var times = snapshot.times
            var auxiliary = snapshot.auxiliary
            var canAdvance = true
            while remaining > 0 {
                // 0x57fcf0 calls the layer updater in 50-tick quanta, then
                // makes one final call for the residual delta.
                let delta = min(remaining, 50)
                let advanced: (times: [Int32], auxiliary: [Int32])?
                if let limit = nativeVideoLimit, action == 0, let step = Int32(exactly: delta) {
                    advanced = StandaloneVideoClockCandidate.advance(times: times, auxiliary: auxiliary,
                        delta: step, duration: limit, loops: image.standaloneVideoDuration != nil)
                } else {
                    advanced = imageLayerClockAdvance?(resource, action, times, auxiliary, delta)
                }
                guard let advanced else {
                    canAdvance = false
                    break
                }
                times = advanced.times
                auxiliary = advanced.auxiliary
                remaining -= delta
            }
            guard canAdvance else { continue }
            image.savedLayerTimeSnapshot = .init(times: times, auxiliary: auxiliary,
                                                 visualTick: storage.visualTicks)
            storage.images[handle] = image
        }
        for (handle, var message) in storage.messages {
            if let threshold = message.backgroundRestoredMotionThreshold,
               message.backgroundMotionStartTick != nil {
                message.backgroundRestoredMotionRemainder += Int64(ticks) * Int64(message.backgroundPlaybackSpeed)
                if message.backgroundRestoredMotionRemainder >= threshold {
                    message.backgroundMotionElapsedBeforeSpeedChange = min(
                        message.backgroundMotionElapsedBeforeSpeedChange + message.backgroundRestoredMotionRemainder,
                        Int64(Int32.max) * 100)
                    message.backgroundRestoredMotionRemainder = 0
                }
                storage.messages[handle] = message
            }
            guard let snapshot = message.backgroundSavedLayerTimeSnapshot,
                  snapshot.visualTick == previousVisualTicks else { continue }
            if !message.enabled || message.backgroundSelectedMember == nil ||
               (!message.backgroundHasExtendedContainerMetadata && message.background != nil &&
                message.backgroundMemberCount <= 1) {
                message.backgroundSavedLayerTimeSnapshot = .init(times: snapshot.times,
                    auxiliary: snapshot.auxiliary, visualTick: storage.visualTicks)
                storage.messages[handle] = message
                continue
            }
            guard let resource = message.background, let action = message.backgroundSelectedMember,
                  let imageLayerClockAdvance else { continue }
            var remaining = Int64(ticks)
            var times = snapshot.times
            var auxiliary = snapshot.auxiliary
            var canAdvance = true
            while remaining > 0 {
                let delta = Float(min(remaining, 50))
                guard let advanced = imageLayerClockAdvance(resource, action, times, auxiliary, delta) else {
                    canAdvance = false
                    break
                }
                times = advanced.times
                auxiliary = advanced.auxiliary
                remaining -= Int64(delta)
            }
            guard canAdvance else { continue }
            message.backgroundSavedLayerTimeSnapshot = .init(times: times, auxiliary: auxiliary,
                visualTick: storage.visualTicks)
            storage.messages[handle] = message
        }
        for handle in storage.buttons {
            guard var snapshot = storage.buttonSavedLayerTimeSnapshots[handle],
                  snapshot.visualTick == previousVisualTicks else { continue }
            if !storage.enabledButtons.contains(handle) || storage.buttonSelectedMembers[handle] == nil ||
               (!storage.buttonHasExtendedContainerMetadata.contains(handle) &&
                storage.buttonResources[handle] != nil && storage.buttonResourceMemberCounts[handle, default: 0] <= 1) {
                storage.buttonSavedLayerTimeSnapshots[handle] = .init(times: snapshot.times,
                    auxiliary: snapshot.auxiliary, visualTick: storage.visualTicks)
                continue
            }
            guard let resource = storage.buttonResources[handle],
                  let action = storage.buttonSelectedMembers[handle], let imageLayerClockAdvance else { continue }
            var remaining = Int64(ticks)
            var times = snapshot.times
            var auxiliary = snapshot.auxiliary
            var canAdvance = true
            while remaining > 0 {
                let delta = Float(min(remaining, 50))
                guard let advanced = imageLayerClockAdvance(resource, action, times, auxiliary, delta) else {
                    canAdvance = false
                    break
                }
                times = advanced.times
                auxiliary = advanced.auxiliary
                remaining -= Int64(delta)
            }
            guard canAdvance else { continue }
            snapshot = .init(times: times, auxiliary: auxiliary, visualTick: storage.visualTicks)
            storage.buttonSavedLayerTimeSnapshots[handle] = snapshot
        }
        // Disabled objects in these profiles skip the update. At zero animation speed, the
        // native manager scales ticks before advancing either clock.
        for (handle, var image) in storage.images
            where (image.isTheoraResource || image.hasIndependentActionClock) && image.restoredMotionThreshold == nil {
            guard !image.enabled || image.standaloneVideoIsPaused(in: researchVideoSaveProfiles) else { continue }
            if let start = image.motionStartTick {
                image.motionStartTick = start + advancedTicks
                storage.images[handle] = image
            }
        }
        advanceOpacityClock(ticks: ticks)
        for (handle, var bar) in storage.bars {
            // 0x67def4 reduces the transition countdown during an object update.
            if bar.transitionRemaining != 0 {
                bar.transitionRemaining = bar.transitionRemaining > 0
                    ? bar.transitionRemaining - min(ticks, bar.transitionRemaining) : 0
                storage.bars[handle] = bar
            }
        }
        for (handle, var image) in storage.images where image.restoredMotionThreshold != nil {
            image.advanceRestoredMotion(ticks: ticks)
            storage.images[handle] = image
        }
        for (handle,var transition) in storage.placementTransitions {
            // 0x5cee58..98: a negative repeat count never decrements.
            // The native updater adds the duration once, clamping negative
            // remaining time to zero. Only the audited Snow spin is admitted.
            if transition.destinationTransform?.loop == -1, transition.duration == 100_000,
               transition.destinationTransform?.rotation == [0, 0, -360],
               storage.images[handle]?.resource?.sourceSHA256 == "bcac4d54a7a932e13c802c1294601497c5fb59ae06399798cb6fa793f011b17c",
               ticks >= transition.duration - transition.elapsed {
                transition.elapsed = min(transition.duration, ticks - (transition.duration - transition.elapsed))
                storage.placementTransitions[handle] = transition
                continue
            }
            transition.elapsed += min(ticks,transition.duration-transition.elapsed)
            if transition.elapsed == transition.duration {
                if storage.buttons.contains(handle) {
                    storage.buttonPlacement[handle] = transition.destination
                } else {
                    storage.images[handle]?.placement = transition.destination
                    if let transform = transition.destinationTransform {
                        storage.images[handle]?.transform = transform
                    }
                }
                storage.placementTransitions.removeValue(forKey: handle)
            } else {
                storage.placementTransitions[handle] = transition
            }
        }
    }

    public mutating func advanceOpacityClock(ticks: Int32) {
        guard ticks > 0 else { return }
        for (handle, var image) in storage.images where image.opacityEndpoint != nil {
            image.advanceOpacity(ticks: ticks)
            storage.images[handle] = image
        }
    }

    public var movieStopRemaining: Int32? {
        guard phase == .waitingForEvent, stopCallbackFrameDepth == nil,
              stopCallback != nil, stopCallback == (try? program.label("@@!Avg_MovieOnStopEvent")),
              case .object(let handle) = try? storage.read("Avg_TheoraMovie") else { return nil }
        return storage.movies[handle]?.remainingTicks
    }

    package var researchStopCallbackLocation: ScriptLocation? {
        guard phase == .waitingForEvent, stopCallbackFrameDepth == nil, let callback = stopCallback,
              program.document.records.indices.contains(callback) else { return nil }
        return program.document.records[callback].location
    }

    public var hasScopedStop: Bool {
        phase == .waitingForEvent && stopCallback != nil && stopCallbackFrameDepth == nil &&
            storage.frames.last?.controls.isEmpty == false
    }

    package var researchMessageWaitPlayMode: Int32 {
        storage.selectsPrimaryScriptSource ? storage.linkedPrimaryPlayMode ?? storage.systemPlayMode : storage.systemPlayMode
    }

    package var researchMessageWaitPendingCount: Int {
        storage.messages.values.filter { !$0.pendingOutput.isEmpty }.count
    }

    package struct ResearchStreamScopeObservation: Encodable {
        package let channel: Int32
        package let status: Int32
        package let source: ScriptLocation?
        package let playbackStartStep: Int?
    }

    package var researchStreamScopeObservation: ResearchStreamScopeObservation? {
        guard storage.frames.last?.tableScope.count == 1,
              let handle = storage.frames.last?.tableScope.first,
              let index = Self.streamSaveChannelIndex(handle) else { return nil }
        let channel = storage.soundChannels[handle]
        let status: Int32 = channel?.playing == true ? (channel?.loopRequest == -1 ? 2 : 1) : 0
        return .init(channel: index, status: status, source: channel?.resource,
                     playbackStartStep: channel?.playbackStartStep)
    }

    package var isResearchMessageTextWait: Bool {
        hasScopedStop && stopCallback == (try? program.label("@@!Imo_MesWaitTextOnStop")) &&
            timedStopRequest == nil && !isWaitingForStoryChoice
    }

    package var isResearchMessageAutoWait: Bool {
        hasScopedStop && stopCallback == (try? program.label("@@!Imo_MesWaitAutoOnStop")) &&
            timedStopRequest == nil && !isWaitingForStoryChoice
    }

    package var dialogueVoiceWaitChannel: Int32? {
        guard phase == .waitingForEvent, stopCallbackFrameDepth == nil,
              let callback = researchStopCallbackLocation else { return nil }
        switch (callback.sourceFile, callback.sourceSHA256, callback.lineNumber) {
        case ("data7.pack/avg/imoscripter_custom.s", "39791f66bf8989dce3216271a249a588fb2037215d6d1df626625097353c985a", 409),
             ("data7.pack/avg2/imoscripter_custom.s", "dcc0eeafe437bde8b7973b2ae3230b268fc3ce02b34d3efdbe5464fd79440e25", 414),
             ("data7.pack/avg/imoscripter_custom.s", "b77f6cdb32c6f04f9e526207503c4458081c2ffa6c37928d769a856cf549eb21", 426):
            return (try? storage.read("#VoicePlaySoundChannel"))?.integer
        default: return nil
        }
    }

    var canResumeAutoVoiceWait: Bool {
        guard isDialogueAutoActive, let index = dialogueVoiceWaitChannel,
              (0..<32).contains(index) else { return false }
        return !activeSoundChannels.contains { Self.streamSaveChannelIndex($0) == index }
    }

    public var dialoguePlaybackClockActive: Bool {
        (isResearchMessageAutoWait && (2...5).contains(researchMessageWaitPlayMode)) || canResumeAutoVoiceWait
    }
}
