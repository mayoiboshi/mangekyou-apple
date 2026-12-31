import Foundation

extension ScriptMachine {
    public mutating func dispatchDueTimer() throws -> Bool {
        guard timerReturn == nil, phase == .ready || phase == .waiting || phase == .waitingForEvent,
              let handle = storage.timers.keys.sorted().first(where: {
                  guard let timer = storage.timers[$0], timer.enabled, timer.callback != nil else { return false }
                  // inferred: a zero interval timer becomes due after one tick
                  // has been charged by advanceTimerClock (second title
                  // Script\Title\main.s:172-173); it is not due at enable time.
                  if timer.interval == 0 { return timer.elapsed > 0 }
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
                if let savedMode = transition.savedMode { return savedMode == 1 || savedMode == 3 }
                return canStartFromTitle || image.motion?.mode == 3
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
                                                   allowLinkedTask: Bool = false,
                                                   allowHeadlessMovies: Bool = false) throws {
        guard phase == .waitingForFrame, let count = storage.drawRequestCount, count > 0, ticks > 0,
              allowLinkedTask || storage.linkedPrimaryPlayMode == nil else {
            throw ResourceError.rejected("draw_frame_invalid_state")
        }
        let pendingSkip = storage.researchSkipTime
        guard pendingSkip == 0 || (consumePendingSkipTime && allowResearchSkipTimeCandidate) else {
            throw ResourceError.rejected("draw_frame_pending_skip_time_unsupported")
        }
        let baseTicks: Int32 = (storage.engineField98 ?? 0) > 0 ? 0 : ticks
        let (effectiveTicks, overflow) = baseTicks.addingReportingOverflow(pendingSkip)
        guard !overflow, effectiveTicks <= 60_000 else { throw ResourceError.rejected("draw_frame_skip_time_limit") }
        guard !storage.researchZeroClockHistoryUncertain else {
            throw ResourceError.rejected("draw_frame_zero_history_unmodelled")
        }
        guard (storage.engineField98 ?? 0) >= 0 else { throw ResourceError.rejected("draw_frame_zero_clock_unsupported") }
        guard !storage.timers.values.contains(where: { $0.enabled }) else { throw ResourceError.rejected("draw_frame_active_timer_unsupported") }
        let activeAudio = storage.soundChannels.filter { $0.value.playing }
        guard activeAudio.keys.allSatisfy({ handle in
            (allowObservedStreams && ScriptStorage.isStreamHandle(handle)) ||
            (allowObservedDirectSounds && ScriptStorage.isDirectSoundHandle(handle))
        }) else { throw ResourceError.rejected("draw_frame_active_audio_unsupported") }
        guard allowHeadlessMovies || !storage.movies.values.contains(where: { ($0.remainingTicks ?? 0) > 0 }) else {
            throw ResourceError.rejected("draw_frame_active_movie_unsupported")
        }
        if (storage.engineField98 ?? 0) > 0 {
            // Research candidate only: current Rizin analysis cannot bind
            // 0x006ac25d to a function, and direct decoding there is unanchored.
            storage.engineField98 = 0
            researchDrawZeroClockFrames += 1
            // The research model samples this separate skip-mode candidate
            // before applying the zero-clock candidate below.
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
    }

    package var researchVisualTicks: Int64 { storage.visualTicks }

    /// Advance the headless visual clock to known endpoints.
    package mutating func consumeResearchWaitZeroClock(hostTicks: Int32, allowObservedStreams: Bool = false,
                                                       allowObservedDirectSounds: Bool = false,
                                                       allowObservedTimers: Bool = false,
                                                       allowFreshTimedWait: Bool = false,
                                                       allowUntimedEventFrame: Bool = false,
                                                       allowHeadlessMovies: Bool = false,
                                                       allowLinkedTask: Bool = false) throws -> Int32 {
        guard hostTicks >= 0 else { throw ResourceError.rejected("zero_clock_negative_host_ticks") }
        // The caller of the fresh-timed-wait path must establish that the last
        // zero was executed in the same uninterrupted script continuation.
        let freshTimedZero = allowFreshTimedWait && isResearchMessageClickTimedWait && (storage.engineField98 ?? 0) > 0
        guard (researchZeroWaitClockPending || freshTimedZero), hostTicks > 0 else { return hostTicks }
        guard phase == .waiting || (phase == .waitingForEvent && (timedStopRequest != nil || allowUntimedEventFrame)),
              allowLinkedTask || storage.linkedPrimaryPlayMode == nil else {
            throw ResourceError.rejected("zero_clock_wait_state_unsupported")
        }
        guard !storage.researchZeroClockHistoryUncertain else { throw ResourceError.rejected("zero_clock_history_unmodelled") }
        let pendingSkip = storage.researchSkipTime
        if pendingSkip != 0 {
            // The selected native update zeroes the base delta first and adds
            // +0x90 afterwards. Restrict this combined candidate to a finite
            // wait with no live timers or movies. Active streams require the
            // host's explicit identity-checked observation for this frame.
            let active = storage.soundChannels.filter { $0.value.playing }
            guard allowResearchSkipTimeCandidate,
                  (phase == .waiting || (phase == .waitingForEvent && timedStopRequest == nil && allowUntimedEventFrame)),
                  !storage.timers.values.contains(where: { $0.enabled }),
                  (active.isEmpty || active.keys.allSatisfy {
                      (allowObservedStreams && ScriptStorage.isStreamHandle($0)) ||
                      (allowObservedDirectSounds && ScriptStorage.isDirectSoundHandle($0))
                  }),
                  allowHeadlessMovies || !storage.movies.values.contains(where: { ($0.remainingTicks ?? 0) > 0 }) else {
                throw ResourceError.rejected("zero_clock_pending_skip_time_unsupported")
            }
        }
        guard allowObservedTimers || !storage.timers.values.contains(where: { $0.enabled }) else {
            throw ResourceError.rejected("zero_clock_active_timer_unsupported")
        }
        let activeAudio = storage.soundChannels.filter { $0.value.playing }
        guard activeAudio.isEmpty || activeAudio.keys.allSatisfy({
            (allowObservedStreams && ScriptStorage.isStreamHandle($0)) ||
            (allowObservedDirectSounds && ScriptStorage.isDirectSoundHandle($0))
        }) else {
            throw ResourceError.rejected("zero_clock_active_audio_unsupported")
        }
        guard allowHeadlessMovies || !storage.movies.values.contains(where: { ($0.remainingTicks ?? 0) > 0 }) else { throw ResourceError.rejected("zero_clock_active_movie_unsupported") }
        // 0x6ac25d...0x6ac270 clears +0x98 and zeroes the base elapsed
        // amount; the separate mode flag is sampled earlier in this update.
        storage.engineField98 = 0
        researchWaitZeroClockFrames += 1
        if allowResearchSkipFrameCandidate {
            storage.researchSystemSkip = (3...5).contains(storage.systemPlayMode)
            researchSkipFrameSamples += 1
        }
        researchSkipTimeConsumed += Int64(pendingSkip)
        storage.researchSkipTime = 0
        return pendingSkip
    }

    package mutating func consumeResearchSkipTime(hostTicks: Int32, allowHeadlessStreams: Bool = false,
                                                  allowObservedDirectSounds: Bool = false,
                                                  allowHeadlessMovies: Bool = false,
                                                  allowLinkedTask: Bool = false) throws -> Int32 {
        guard hostTicks >= 0 else { throw ResourceError.rejected("negative_placement_ticks") }
        guard allowResearchSkipTimeCandidate, hostTicks > 0, storage.researchSkipTime > 0 else { return hostTicks }
        guard phase == .waiting, allowLinkedTask || storage.linkedPrimaryPlayMode == nil else {
            throw ResourceError.rejected("skip_time_scheduler_unsupported")
        }
        guard !storage.timers.values.contains(where: { $0.enabled }) else {
            throw ResourceError.rejected("skip_time_active_timer_unsupported")
        }
        let activeAudio = storage.soundChannels.filter { $0.value.playing }
        guard activeAudio.isEmpty || activeAudio.keys.allSatisfy({
            (allowHeadlessStreams && ScriptStorage.isStreamHandle($0)) ||
            (allowObservedDirectSounds && ScriptStorage.isDirectSoundHandle($0))
        }) else {
            throw ResourceError.rejected("skip_time_active_audio_unsupported")
        }
        guard allowHeadlessMovies || !storage.movies.values.contains(where: { ($0.remainingTicks ?? 0) > 0 }) else {
            throw ResourceError.rejected("skip_time_active_movie_unsupported")
        }
        let (total, overflow) = hostTicks.addingReportingOverflow(storage.researchSkipTime)
        guard !overflow else { throw ResourceError.rejected("skip_time_overflow") }
        researchSkipTimeConsumed += Int64(storage.researchSkipTime)
        storage.researchSkipTime = 0
        return total
    }

    package mutating func consumePendingEventWaitSkipTime(allowHeadlessMovies: Bool = false,
                                                          allowLinkedTask: Bool = false) throws {
        guard allowResearchSkipTimeCandidate, phase == .waitingForEvent,
              storage.researchSkipTime > 0,
              allowLinkedTask || storage.linkedPrimaryPlayMode == nil else { return }
        guard !storage.timers.values.contains(where: { $0.enabled }) else {
            throw ResourceError.rejected("skip_time_active_timer_unsupported")
        }
        guard allowHeadlessMovies || !storage.movies.values.contains(where: { ($0.remainingTicks ?? 0) > 0 }) else {
            throw ResourceError.rejected("skip_time_active_movie_unsupported")
        }
        if (storage.engineField98 ?? 0) > 0 {
            storage.engineField98 = 0
            researchWaitZeroClockFrames += 1
        }
        let pending = storage.researchSkipTime
        try advancePlacementClock(ticks: pending)
        researchSkipTimeConsumed += Int64(pending)
        storage.researchSkipTime = 0
    }

    public mutating func advancePlacementClock(ticks: Int32, clockOwner: String = #function,
                                               clockFile: String = #fileID, clockLine: Int = #line) throws {
        guard ticks >= 0 else { throw ResourceError.rejected("negative_placement_ticks") }
        if ticks > 0, allowResearchSkipFrameCandidate, (storage.engineField98 ?? 0) > 0 {
            // This generic host path has not modelled the native zero branch.
            if !storage.researchZeroClockHistoryUncertain {
                recordDrawSchedulerAudit("placement_unmodeled_zero", location: playbackStatus.currentLocation,
                    owner: clockOwner, details: ["file": clockFile, "line": clockLine, "hostTicks": ticks])
                researchZeroClockUncertainLocation = playbackStatus.currentLocation
                researchZeroClockUncertainStep = executedSteps
                researchZeroClockUncertainEngineField98 = storage.engineField98
                researchZeroClockUncertainPlayMode = storage.systemPlayMode
                researchZeroClockUncertainHostTicks = ticks
            }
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
        advanceVisualClock(ticks: ticks)
        for (handle, var movie) in storage.movies {
            if let remaining = movie.remainingTicks, remaining > 0 {
                let updated = max(0, remaining - ticks)
                movie.remainingTicks = updated
                if updated == 0, !movie.loop {
                    movie.playing = false
                }
                storage.movies[handle] = movie
            }
        }
    }

    package mutating func advanceTimerClock(ticks: Int32) {
        guard ticks > 0 else { return }
        for (handle, var timer) in storage.timers {
            // inferred: interval 0 behaves as a one-tick period (second title
            // Script\Title\main.s:172-173); the bound only changes for that case.
            let capacity = timer.interval == 0 ? 1 : timer.interval
            let elapsed = timer.enabled ? timer.elapsed + min(ticks, capacity - timer.elapsed) : 0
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
            let nativeVideoDuration = image.canUseStandaloneVideoClock &&
                image.researchVideoProfile(in: researchVideoSaveProfiles) == nil ? image.standaloneVideoDuration : nil
            // The fifth-title layer update reads +0x440, populated from the
            // image's animation speed. Its ps setter writes the wave input
            // multiplier at +0x464 instead.
            guard (0...3_000).contains(image.animationSpeed ?? 100),
                  image.hasIndependentActionClock || (image.playbackSpeed ?? 100) == 100,
                  let resource = image.resource, let action = image.selectedMember,
                  nativeVideoDuration != nil || imageLayerClockAdvance != nil else { continue }
            let cycle = nativeVideoDuration != nil ? 1 : max(1, savedMotionUpdateThreshold?(resource) ?? 1)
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
                if let duration = nativeVideoDuration, action == 0, let step = Int32(exactly: delta) {
                    advanced = StandaloneVideoClockCandidate.advance(times: times, auxiliary: auxiliary,
                                                                     delta: step, duration: duration)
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
        for (handle, var movie) in storage.movies where movie.playing {
            guard ticks > 0, let duration = movie.durationTicks, duration > 0 else { continue }
            let next = Int64(max(0, movie.currentTimeTicks)) + Int64(ticks)
            if movie.loop {
                movie.currentTimeTicks = Int32(next % Int64(duration))
            } else if next >= Int64(duration) {
                movie.currentTimeTicks = duration - 1
                movie.playing = false
            } else {
                movie.currentTimeTicks = Int32(next)
            }
            storage.movies[handle] = movie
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

    private func matchesMessageWait(_ standard: String, firstTitle: String) -> Bool {
        guard hasScopedStop, let callback = stopCallback, timedStopRequest == nil,
              !isWaitingForStoryChoice else { return false }
        if callback == (try? program.label(standard)) { return true }
        // The original AVG library uses separate text-completion and
        // advance callbacks. Bind aliases only in that exact source.
        guard let location = researchStopCallbackLocation,
              location.sourceFile == "data7.pack/library/avg/avgsystem.s",
              location.sourceSHA256 == "62dfdf4404edc7e250163e43fb8d0e51ab8cbf5c7ae1da756e9f5bd041e61249"
        else { return false }
        return callback == (try? program.label(firstTitle))
    }

    package var isResearchMessageTextWait: Bool {
        matchesMessageWait("@@!Imo_MesWaitTextOnStop", firstTitle: "@@!Avg_MessageWaitTextOnStop")
    }

    package var isResearchMessageAutoWait: Bool {
        matchesMessageWait("@@!Imo_MesWaitAutoOnStop", firstTitle: "@@!Avg_MessageWaitAutoOnStop")
    }

    package var dialogueVoiceWaitChannel: Int32? {
        guard phase == .waitingForEvent, stopCallbackFrameDepth == nil,
              let callback = researchStopCallbackLocation else { return nil }
        switch (callback.sourceFile, callback.sourceSHA256, callback.lineNumber) {
        case ("data7.pack/avg/imoscripter_custom.s", "39791f66bf8989dce3216271a249a588fb2037215d6d1df626625097353c985a", 409),
             ("data7.pack/avg2/imoscripter_custom.s", "dcc0eeafe437bde8b7973b2ae3230b268fc3ce02b34d3efdbe5464fd79440e25", 414):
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
