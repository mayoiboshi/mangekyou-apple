import Foundation

private struct ResearchTGeneratorSplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt32) { state = UInt64(seed) }

    mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var value = state
        value = (value ^ (value >> 30)) &* 0xbf58_476d_1ce4_e5b9
        value = (value ^ (value >> 27)) &* 0x94d0_49bb_1331_11eb
        return value ^ (value >> 31)
    }
}

extension ScriptMachine {
    /// Install the same bounded research-only TGenerator table across isolated
    /// processes. This deterministic candidate source is not the original
    /// process RNG and does not claim original output parity.
    package static func researchSeededTGeneratorRandomTable(seed: UInt32) -> [UInt32] {
        var generator = ResearchTGeneratorSplitMix64(seed: seed)
        return (0..<1024).map { _ in UInt32.random(in: 0..<UInt32(Int32.max), using: &generator) }
    }

    package mutating func installResearchTGeneratorRandomTable(seed: UInt32) throws -> String {
        let table = Self.researchSeededTGeneratorRandomTable(seed: seed)
        if let existing = storage.nativeTGeneratorRandomTable, existing != table {
            throw ResourceError.rejected("research_tgenerator_table_already_initialized")
        }
        storage.nativeTGeneratorRandomTable = table
        researchTGeneratorSeed = seed
        var bytes = Data(capacity: table.count * 4)
        for value in table {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { bytes.append(contentsOf: $0) }
        }
        return bytes.sha256Hex
    }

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
                                                   allowObservedDirectSounds: Bool = false) throws {
        guard phase == .waitingForFrame, let count = storage.drawRequestCount, count > 0, ticks > 0,
              storage.linkedPrimaryPlayMode == nil else {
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
    }

    package var researchVisualTicks: Int64 { storage.visualTicks }

    /// Advance the headless visual clock to known endpoints.
    package mutating func consumeResearchWaitZeroClock(hostTicks: Int32, allowObservedStreams: Bool = false,
                                                       allowObservedDirectSounds: Bool = false,
                                                       allowObservedTimers: Bool = false,
                                                       allowFreshTimedWait: Bool = false,
                                                       allowUntimedEventFrame: Bool = false) throws -> Int32 {
        guard hostTicks >= 0 else { throw ResourceError.rejected("zero_clock_negative_host_ticks") }
        // The caller of the fresh-timed-wait path must establish that the last
        // zero was executed in the same uninterrupted script continuation.
        let freshTimedZero = allowFreshTimedWait && isResearchMessageClickTimedWait && (storage.engineField98 ?? 0) > 0
        guard (researchZeroWaitClockPending || freshTimedZero), hostTicks > 0 else { return hostTicks }
        guard phase == .waiting || (phase == .waitingForEvent && (timedStopRequest != nil || allowUntimedEventFrame)),
              storage.linkedPrimaryPlayMode == nil else { throw ResourceError.rejected("zero_clock_wait_state_unsupported") }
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
                  active.keys.allSatisfy({ (allowObservedStreams && ScriptStorage.isStreamHandle($0)) ||
                      (allowObservedDirectSounds && ScriptStorage.isDirectSoundHandle($0)) }),
                  !storage.movies.values.contains(where: { ($0.remainingTicks ?? 0) > 0 }) else {
                throw ResourceError.rejected("zero_clock_pending_skip_time_unsupported")
            }
        }
        guard allowObservedTimers || !storage.timers.values.contains(where: { $0.enabled }) else {
            throw ResourceError.rejected("zero_clock_active_timer_unsupported")
        }
        let activeAudio = storage.soundChannels.filter { $0.value.playing }
        guard activeAudio.keys.allSatisfy({ (allowObservedStreams && ScriptStorage.isStreamHandle($0)) ||
            (allowObservedDirectSounds && ScriptStorage.isDirectSoundHandle($0)) }) else {
            throw ResourceError.rejected("zero_clock_active_audio_unsupported")
        }
        guard !storage.movies.values.contains(where: { ($0.remainingTicks ?? 0) > 0 }) else { throw ResourceError.rejected("zero_clock_active_movie_unsupported") }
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

    package mutating func consumeResearchSkipTime(hostTicks: Int32, observedAudio: Set<UInt64> = []) throws -> Int32 {
        guard hostTicks >= 0 else { throw ResourceError.rejected("negative_placement_ticks") }
        guard allowResearchSkipTimeCandidate, hostTicks > 0, storage.researchSkipTime > 0 else { return hostTicks }
        guard phase == .waiting, storage.linkedPrimaryPlayMode == nil else {
            throw ResourceError.rejected("skip_time_scheduler_unsupported")
        }
        guard !storage.timers.values.contains(where: { $0.enabled }) else {
            throw ResourceError.rejected("skip_time_active_timer_unsupported")
        }
        guard storage.soundChannels.allSatisfy({ handle, channel in
            !channel.playing || (observedAudio.contains(handle) &&
                (ScriptStorage.isStreamHandle(handle) || ScriptStorage.isDirectSoundHandle(handle)))
        }) else {
            throw ResourceError.rejected("skip_time_active_audio_unsupported")
        }
        guard !storage.movies.values.contains(where: { ($0.remainingTicks ?? 0) > 0 }) else {
            throw ResourceError.rejected("skip_time_active_movie_unsupported")
        }
        let (total, overflow) = hostTicks.addingReportingOverflow(storage.researchSkipTime)
        guard !overflow else { throw ResourceError.rejected("skip_time_overflow") }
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
        if nativeCommandProfile == .title03, phase != .waitingForSystemTask {
            storage.advanceTitle03ButtonClickCountdowns()
        }
        let previousVisualTicks = storage.visualTicks
        let advancedTicks = min(Int64(ticks), Int64.max - storage.visualTicks)
        storage.visualTicks += advancedTicks
        storage.cameraEasingState.advance(ticks: ticks)
        storage.cameraColorState.advance(ticks: ticks)
        let hasRandomGenerator = storage.cameraGeneratorRequests.values.contains { $0.arguments.first == 1 } ||
            storage.cameraGeneratorFilterStates.compactMap { $0 }.contains { $0.arguments.first == 1 } ||
            storage.images.values.contains { image in
                image.generatorRequests.values.contains { $0.arguments.first == 1 }
            }
        let randomTable = hasRandomGenerator ? storage.tGeneratorRandomTable() : nil
        let cameraGeneratorDelta = UInt32(truncatingIfNeeded: ticks)
        for (index, var request) in storage.cameraGeneratorRequests {
            request.currentTime = (request.currentTime &+ cameraGeneratorDelta) & 0x0fff_ffff
            if request.arguments.first == 0 {
                request.nativeOutputValues = [0, 0, 0]
            } else if let randomTable,
                      let updated = LegacyV5GeneratorStateCandidate.updatingTGeneratorOutputValues(
                        request, randomTable: randomTable) {
                request = updated
            } else {
                request.nativeOutputValues = nil
            }
            storage.cameraGeneratorRequests[index] = request
        }
        for index in storage.cameraGeneratorFilterStates.indices {
            guard var request = storage.cameraGeneratorFilterStates[index] else { continue }
            request.currentTime = (request.currentTime &+ cameraGeneratorDelta) & 0x0fff_ffff
            if request.arguments.first == 0 {
                request.nativeOutputValues = [0, 0, 0]
            } else if let randomTable,
                      let updated = LegacyV5GeneratorStateCandidate.updatingTGeneratorOutputValues(
                        request, randomTable: randomTable) {
                request = updated
            } else {
                request.nativeOutputValues = nil
            }
            storage.cameraGeneratorFilterStates[index] = request
        }
        let generatorDelta = UInt32(truncatingIfNeeded: ticks)
        for (handle, var image) in storage.images where image.enabled &&
            (!image.generatorRequests.isEmpty || image.generatorFilterModeClock != nil) {
            for (index, var request) in image.generatorRequests {
                request.currentTime = (request.currentTime &+ generatorDelta) & 0x0fff_ffff
                if request.arguments.first == 0 {
                    request.nativeOutputValues = [0, 0, 0]
                } else if let randomTable,
                          let updated = LegacyV5GeneratorStateCandidate.updatingTGeneratorOutputValues(
                            request, randomTable: randomTable) {
                    request = updated
                } else {
                    request.nativeOutputValues = nil
                }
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
            // ps writes manager +0x440. The normal layer update reads +0x43c,
            // which receives the animation speed independently of ps.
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

    public var dialoguePlaybackClockActive: Bool {
        isResearchMessageAutoWait && (2...5).contains(researchMessageWaitPlayMode)
    }
}
