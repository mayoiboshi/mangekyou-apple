import Foundation

extension ScriptMachine {
    public struct SoundPositionRequest: Sendable {
        public let channel: UInt64
        public let source: ScriptLocation
        public let playbackStep: Int
    }

    public struct SoundSeekRequest: Sendable {
        public let channel: UInt64
        public let source: ScriptLocation
        public let playbackStep: Int
        public let milliseconds: Int32
    }

    public struct SoundSwapRequest: Sendable, Equatable {
        public let first: UInt64
        public let second: UInt64
    }

    package struct SoundFilterRequest: Sendable {
        package let channel: UInt64
        package let source: ScriptLocation
        package let playbackStep: Int
        package let previous: StreamVolumeFilterCandidate?
        package let updated: StreamVolumeFilterCandidate?
        package let previousChain: String?
    }

    package mutating func acknowledgeSoundFilter(_ request: SoundFilterRequest) throws {
        guard phase == .waitingForSoundFilter, let pending = soundFilterRequest,
              pending.channel == request.channel, pending.source == request.source,
              pending.playbackStep == request.playbackStep, pending.previous == request.previous,
              pending.updated == request.updated, pending.previousChain == request.previousChain,
              let sound = storage.soundChannels[request.channel],
              sound.playing, sound.resource == request.source, sound.playbackStartStep == request.playbackStep,
              sound.filterRequestKnown, sound.volumeFilterCandidate == request.updated,
              sound.filterChainCandidateText == nil,
              request.updated != nil || (sound.filterRequest ?? "").isEmpty else {
            throw ResourceError.rejected("sound_filter_identity_or_state_mismatch")
        }
        soundFilterRequest = nil
        phase = .ready
    }

    public mutating func acknowledgeSoundSwap(_ request: SoundSwapRequest) throws {
        guard phase == .waitingForSoundSwap, soundSwapRequest == request else {
            throw ResourceError.rejected("sound_swap_request_mismatch")
        }
        soundSwapRequest = nil
        phase = .ready
    }

    public mutating func acknowledgeSoundSeek(_ request: SoundSeekRequest) throws {
        guard phase == .waitingForSoundSeek, let pending = soundSeekRequest,
              pending.channel == request.channel, pending.source == request.source,
              pending.playbackStep == request.playbackStep, pending.milliseconds == request.milliseconds,
              let sound = storage.soundChannels[request.channel], sound.playing,
              sound.resource == request.source, sound.playbackStartStep == request.playbackStep else {
            throw ResourceError.rejected("sound_seek_identity_or_state_mismatch")
        }
        storage.soundChannels[request.channel]?.seekRequest = nil
        soundSeekRequest = nil
        phase = .ready
    }

    public mutating func acknowledgeSoundPosition(_ position: Int32, for request: SoundPositionRequest) throws {
        guard phase == .waitingForSoundPosition, position >= 0,
              let pending = soundPositionRequest, pending.channel == request.channel,
              pending.source == request.source, pending.playbackStep == request.playbackStep,
              let sound = storage.soundChannels[request.channel], sound.playing,
              sound.resource == request.source, sound.playbackStartStep == request.playbackStep else {
            throw ResourceError.rejected("sound_position_identity_or_state_mismatch")
        }
        storage.clearResultBindings()
        try storage.resultInteger(position)
        soundPositionRequest = nil
        phase = .ready
    }

    public var pendingSoundPlaybackStartStep: Int? {
        guard let channel = soundPlaybackChannel, soundPlaybackRequest != nil else { return nil }
        return storage.soundChannels[channel]?.playbackStartStep
    }

    public enum SoundControlKind: Sendable { case volume, pan }

    /// The host may acknowledge only after the specified change has actually
    /// reached its target. Stale, replaced or stopped-playback tokens are ignored.
    @discardableResult
    public mutating func acknowledgeSoundControlChange(_ change: SoundControlChange, channel: UInt64,
                                                       kind: SoundControlKind) -> Bool {
        storage.acknowledgeSoundControl(channel: channel, token: change.token, volume: kind == .volume)
    }

    public mutating func takeSoundVolumeChanges(only channels: Set<UInt64>? = nil) -> [UInt64: SoundControlChange] {
        var changes: [UInt64: SoundControlChange] = [:]
        for channel in activeSoundChannels where channels?.contains(channel) ?? true {
            guard var sound = storage.soundChannels[channel], sound.volumeChangePending,
                  let target = sound.volume else { continue }
            let token = UUID()
            changes[channel] = SoundControlChange(target: target, duration: sound.volumeDuration ?? 0,
                                                delay: sound.volumeDelay ?? 0, token: token,
                                                savedVolumeRampTarget: sound.savedVolumeRampTarget)
            sound.volumeChangePending = false
            sound.savedVolumeRampTarget = nil
            sound.stoppedStreamVolumeBaseline = nil
            sound.stoppedStreamVolumeDelayFrames = nil
            sound.volumeControlToken = token
            sound.volumeControlPlaybackStep = sound.playbackStartStep
            storage.soundChannels[channel] = sound
        }
        return changes
    }

    public mutating func takeSoundPanChanges(only channels: Set<UInt64>? = nil) -> [UInt64: SoundControlChange] {
        var changes: [UInt64: SoundControlChange] = [:]
        for channel in activeSoundChannels where channels?.contains(channel) ?? true {
            guard var sound = storage.soundChannels[channel], sound.panChangePending,
                  let pan = sound.panRequest else { continue }
            let token = UUID()
            // The native delayed pan callback reads the volume operands
            // while the saved record retains the raw pan operands.
            let coupled = sound.stoppedStreamPanDelayFrames != nil && (sound.volumeDelay ?? 0) > 0
            changes[channel] = SoundControlChange(target: coupled ? sound.volume ?? pan.position : pan.position,
                duration: coupled ? sound.volumeDuration ?? pan.duration : pan.duration, delay: pan.delay, token: token)
            if coupled {
                sound.panRequest = (sound.volume ?? pan.position, sound.volumeDuration ?? pan.duration, pan.delay)
            }
            sound.panChangePending = false
            sound.savedPanBaseline = nil
            sound.stoppedStreamPanDelayFrames = nil
            sound.panControlToken = token
            sound.panControlPlaybackStep = sound.playbackStartStep
            storage.soundChannels[channel] = sound
        }
        return changes
    }

    public var immediateSoundPans: [UInt64: Int32] {
        storage.soundChannels.compactMapValues { channel in
            guard channel.playing else { return nil }
            if let baseline = channel.savedPanBaseline { return baseline }
            guard let (position, duration, delay) = channel.panRequest else { return 0 }
            guard duration == 0, delay == 0 else { return nil }
            return position
        }
    }

    public mutating func takeActiveSoundSeeks() -> [UInt64: Int32] {
        var seeks: [UInt64: Int32] = [:]
        for channel in activeSoundChannels {
            guard let position = storage.soundChannels[channel]?.seekRequest else { continue }
            seeks[channel] = position
            storage.soundChannels[channel]?.seekRequest = nil
        }
        return seeks
    }

    public mutating func takeActiveSoundSeekSeconds() -> [UInt64: Double] {
        var seeks: [UInt64: Double] = [:]
        for channel in activeSoundChannels {
            guard let position = storage.soundChannels[channel]?.seekSecondsRequest else { continue }
            seeks[channel] = position
            storage.soundChannels[channel]?.seekSecondsRequest = nil
        }
        return seeks
    }

    package mutating func takePendingPlaybackSeek() -> Int32? {
        guard let channel = soundPlaybackChannel,
              let seek = storage.soundChannels[channel]?.seekRequest else { return nil }
        storage.soundChannels[channel]?.seekRequest = nil
        return seek
    }

    public mutating func takePendingPlaybackSeekSeconds() -> Double? {
        guard let channel = soundPlaybackChannel,
              let seek = storage.soundChannels[channel]?.seekSecondsRequest else { return nil }
        storage.soundChannels[channel]?.seekSecondsRequest = nil
        return seek
    }

    public var soundPlaybackInitialVolume: Int32? {
        guard let channel = soundPlaybackChannel, let sound = storage.soundChannels[channel] else { return nil }
        if let baseline = sound.stoppedStreamVolumeBaseline { return baseline }
        guard phaseAfterSavedAudioStarts != nil,
              sound.volumeDuration == 2000 || sound.savedVolumeRampTarget != nil else { return nil }
        return 0
    }

    public var soundPlaybackRepeatCount: Int32 {
        // At EOF, 0x57594b stops at zero and 0x575966 decrements a positive count before restarting.
        soundPlaybackChannel.flatMap { storage.soundChannels[$0]?.loopRequest } ?? 0
    }

    package var soundPlaybackIsStream: Bool {
        soundPlaybackChannel.map(ScriptStorage.isStreamHandle) ?? false
    }

    package var researchSoundPlaybackHasPendingSeek: Bool {
        soundPlaybackChannel.flatMap { storage.soundChannels[$0]?.seekRequest } != nil
    }

    public mutating func acknowledgeSoundPlayback(durationMilliseconds: Int32? = nil) throws {
        guard phase == .waitingForMedia, soundPlaybackRequest != nil else {
            throw ResourceError.rejected("pending_sound_required")
        }
        if let durationMilliseconds {
            guard durationMilliseconds > 0, let channel = soundPlaybackChannel,
                  storage.soundChannels[channel]?.resource == soundPlaybackRequest else {
                throw ResourceError.rejected("sound_duration_requires_matching_pending_resource")
            }
            storage.soundChannels[channel]?.probedDurationMilliseconds = durationMilliseconds
        }
        if phaseAfterSavedAudioStarts != nil, let channel = soundPlaybackChannel,
           ScriptStorage.isDirectSoundHandle(channel) {
            // The native reload calls the regular play path, which refreshes its cooldown.
            storage.directSoundChannels[channel]?.lastStartTick =
                UInt32(truncatingIfNeeded: DispatchTime.now().uptimeNanoseconds / 1_000_000)
        }
        soundPlaybackRequest = nil
        soundPlaybackChannel = nil
        replacedStreamStartStep = nil
        soundPlaybackPreservesPosition = false
        if phaseAfterSavedAudioStarts != nil {
            startNextSavedAudio()
        } else {
            phase = .ready
        }
    }

    /// A script can explicitly unload a player before its fade completes.
    /// Preserve the measured level only for the same now-empty channel.
    @discardableResult
    package mutating func recordDetachedStreamVolume(channel: UInt64, playbackStartStep: Int,
                                                    level: Int32) -> Bool {
        guard ScriptStorage.isStreamHandle(channel), !storage.unknownStreamFieldsOnRestore,
              (0...Self.maximumNativeStreamVolume).contains(level),
              var stream = storage.soundChannels[channel], !stream.playing,
              stream.resource == nil, stream.requestedSourceNameKnown, stream.requestedSourceName == "",
              stream.playbackStartStep == playbackStartStep, stream.stoppedStreamVolumeBaseline == nil,
              stream.volumeControlToken == nil, (stream.volumeDuration ?? 0) > 0,
              stream.volumeDelay == 0 else { return false }
        stream.stoppedStreamVolumeBaseline = level
        storage.soundChannels[channel] = stream
        return true
    }

    /// A short clip can reach EOF before its fade completes. Retain the
    /// observed level, not the unreached target, on this playback only.
    @discardableResult
    package mutating func recordFinishingStreamVolume(channel: UInt64, playbackStartStep: Int,
                                                      control: SoundControlChange, level: Int32) -> Bool {
        guard ScriptStorage.isStreamHandle(channel),
              (0...Self.maximumNativeStreamVolume).contains(level),
              var stream = storage.soundChannels[channel], stream.playing,
              stream.playbackStartStep == playbackStartStep,
              stream.volumeControlPlaybackStep == playbackStartStep,
              stream.volumeControlToken == control.token, !stream.volumeChangePending,
              control.duration > 0, control.delay == 0 else { return false }
        stream.stoppedStreamVolumeBaseline = level
        storage.soundChannels[channel] = stream
        return true
    }

    public mutating func acknowledgeSoundCompletion(channel: UInt64, playbackStartStep: Int) {
        guard storage.soundChannels[channel]?.playing == true,
              storage.soundChannels[channel]?.playbackStartStep == playbackStartStep else { return }
        storage.soundChannels[channel]?.playing = false
        storage.soundChannels[channel]?.naturalCompletionStep = playbackStartStep
        if (storage.soundChannels[channel]?.loopRequest ?? 0) > 0 {
            storage.soundChannels[channel]?.loopRequest = 0
        }
    }

    /// Resume after a host has started decoding and supplied the duration in engine ticks.
    public mutating func acknowledgeMoviePlayback(durationTicks: Int32) throws {
        guard phase == .waitingForMedia, let request = moviePlaybackRequest,
              var movie = storage.movies[request.handle], movie.resource != nil, durationTicks > 0 else {
            throw ResourceError.rejected("pending_movie_and_positive_duration_required")
        }
        movie.durationTicks = durationTicks
        movie.currentTimeTicks = 0
        movie.playing = true
        movie.loop = movie.pendingLoop
        movie.remainingTicks = movie.loop ? 0 : durationTicks
        storage.movies[request.handle] = movie
        moviePlaybackRequest = nil
        phase = .ready
    }

    /// Research-only candidate for a headless decoder that has already decoded the full movie.
    package mutating func acknowledgeResearchMovieDecodedToEnd(durationTicks: Int32) throws {
        guard phase == .waitingForMedia, let request = moviePlaybackRequest,
              var movie = storage.movies[request.handle], movie.resource?.sourceSHA256 == request.resource.sourceSHA256,
              durationTicks > 0 else {
            throw ResourceError.rejected("research_movie_decode_to_end_identity_required")
        }
        movie.durationTicks = durationTicks
        movie.remainingTicks = 0
        storage.movies[request.handle] = movie
        moviePlaybackRequest = nil
        phase = .ready
    }

    /// Advance the finite countdown using host-supplied engine ticks.
    public mutating func advanceClickWait(ticks: Int32) throws {
        guard phase == .waiting, let remaining = clickWaitRemaining, remaining >= 0, ticks >= 0 else {
            throw ResourceError.rejected("finite_click_wait_required")
        }
        if ticks >= remaining {
            clickWaitRemaining = nil
            phase = .ready
        } else {
            clickWaitRemaining = remaining-ticks
        }
    }

    package var isMakerLogoPlaybackWait: Bool {
        let records = program.document.records
        guard phase == .waiting, pc > 0, pc <= records.count else { return false }
        if usesFirstTitleWindow {
            return clickWaitRemaining == FirstTitleProfile.logoTicks &&
                FirstTitleProfile.startupWait(at: playbackStatus.currentLocation) == .logo
        }
        let location = records[pc - 1].location
        return location.sourceFile == "data8.pack/script/makerlogo/main.s" &&
            location.sourceSHA256 == "3857a5781b82dabaf8e845959de233d1a113b801e32b49d9ac483d37e36d6818" &&
            location.lineNumber == 29
    }

    public mutating func completeIndefiniteClickWait() throws {
        guard phase == .waiting, clickWaitRemaining == -1 else {
            throw ResourceError.rejected("indefinite_click_wait_required")
        }
        try completeClickWait()
    }

    mutating func completeClickWait() throws {
        guard phase == .waiting, let remaining = clickWaitRemaining else {
            throw ResourceError.rejected("click_wait_required")
        }
        // 0x6ad9cf publishes the remaining countdown before clearing the wait.
        var candidate = storage
        try candidate.setClickResult(remaining)
        storage = candidate
        clickWaitRemaining = nil
        phase = .ready
    }

    public mutating func advanceTimedStop(ticks: Int32) throws {
        guard phase == .waitingForEvent, stopCallbackFrameDepth == nil,
              let request = timedStopRequest, ticks >= 0 else {
            throw ResourceError.rejected("timed_stop_wait_required")
        }
        // 0x6ac296 advances both fields only while the first is positive.
        // 0x6cad38 publishes the first field and 0x6cad4e resumes at zero.
        let remaining = request.duration > 0 ? max(0, request.duration - ticks) : request.duration
        let alternate = request.duration > 0 ? max(0, request.alternateDuration - ticks) : request.alternateDuration
        storage.resultStopInt = remaining
        if remaining == 0 {
            timedStopRequest = nil
            stopCallback = nil
            phase = .ready
        } else {
            timedStopRequest = (remaining, alternate)
        }
    }

    /// Stream callers must independently verify playback identities and controls;
    /// headless callers may only assert stream identities, not positions or audio timing.
    package func validateResearchTimedStopFrame(allowZeroClock: Bool = false, allowObservedStreams: Bool = false,
                                               allowRealtimeObservedStreams: Bool = false,
                                               allowHeadlessStreamIdentity: Bool = false,
                                               allowFreshTimedWait: Bool = false) throws {
        guard phase == .waitingForEvent, stopCallbackFrameDepth == nil, timedStopRequest != nil,
              storage.linkedPrimaryPlayMode == nil else {
            throw ResourceError.rejected("timed_stop_frame_state_unsupported")
        }
        guard !storage.researchZeroClockHistoryUncertain else {
            throw ResourceError.rejected("timed_stop_frame_clock_history_uncertain")
        }
        guard storage.researchSkipTime == 0 else {
            throw ResourceError.rejected("timed_stop_frame_clock_pending_skip")
        }
        guard (storage.engineField98 ?? 0) == 0 || (allowZeroClock &&
            (researchZeroWaitClockPending || (allowFreshTimedWait && isResearchMessageClickTimedWait))) else {
            throw ResourceError.rejected("timed_stop_frame_clock_reset_pending")
        }
        let activeAudio = storage.soundChannels.filter { $0.value.playing }
        guard !storage.timers.values.contains(where: { $0.enabled }),
              (activeAudio.isEmpty ||
                (((allowZeroClock || allowRealtimeObservedStreams) && allowObservedStreams) || allowHeadlessStreamIdentity) &&
                    activeAudio.keys.allSatisfy(ScriptStorage.isStreamHandle)),
              !storage.movies.values.contains(where: { ($0.remainingTicks ?? 0) > 0 }) else {
            throw ResourceError.rejected("timed_stop_frame_active_subsystem_unsupported")
        }
    }

    public struct MoviePlaybackRequest: Sendable {
        public let resource: ScriptLocation
        public let placement: [Int32]
        public let size: (Int32, Int32)
        public let volume: Int32?
        let handle: UInt64
    }
}
