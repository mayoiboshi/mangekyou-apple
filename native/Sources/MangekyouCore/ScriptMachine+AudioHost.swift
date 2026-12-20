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

    public func soundControlAcknowledgementState(
        _ change: SoundControlChange, channel: UInt64, kind: SoundControlKind
    ) -> (channelExists: Bool, playbackActive: Bool, controlPending: Bool, tokenMatches: Bool,
          playbackStepMatches: Bool, panRequestPresent: Bool) {
        guard let sound = storage.soundChannels[channel] else {
            return (false, false, false, false, false, false)
        }
        if kind == .volume {
            return (true, sound.playing, sound.volumeChangePending,
                    sound.volumeControlToken == change.token,
                    sound.volumeControlPlaybackStep != nil && sound.volumeControlPlaybackStep == sound.playbackStartStep,
                    sound.panRequest != nil)
        }
        return (true, sound.playing, sound.panChangePending,
                sound.panControlToken == change.token,
                sound.panControlPlaybackStep != nil && sound.panControlPlaybackStep == sound.playbackStartStep,
                sound.panRequest != nil)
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
        guard let channel = soundPlaybackChannel, let sound = storage.soundChannels[channel] else { return nil }
        if let seek = sound.seekSecondsRequest {
            storage.soundChannels[channel]?.seekSecondsRequest = nil
            return seek
        }
        return sound.pausedSeekSeconds
    }

    public var soundPlaybackInitialVolume: Int32? {
        guard let channel = soundPlaybackChannel, let sound = storage.soundChannels[channel] else { return nil }
        if sound.pausedSeekSeconds != nil { return 0 }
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
        if let channel = soundPlaybackChannel {
            storage.soundChannels[channel]?.pausedSeekSeconds = nil
        }
        soundPlaybackRequest = nil
        soundPlaybackChannel = nil
        soundPlaybackPreservesPosition = false
        if phaseAfterSavedAudioStarts != nil {
            startNextSavedAudio()
        } else {
            phase = .ready
        }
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

    @discardableResult
    package mutating func acknowledgeSoundSilence(channel: UInt64, source: ScriptLocation, playbackStartStep: Int,
                                                volume: Float, positionSeconds: Double) -> Bool {
        guard var sound = storage.soundChannels[channel], sound.pauseWhenSilent == true, sound.playing,
              sound.resource == source, sound.playbackStartStep == playbackStartStep,
              sound.volume == 0, !sound.volumeChangePending, volume >= 0, volume < 0.001,
              positionSeconds.isFinite, positionSeconds >= 0,
              soundPositionRequest?.channel != channel, soundSeekRequest?.channel != channel,
              soundPlaybackChannel != channel else { return false }
        // Snow raw 0x1fc7be checks current and target channel gain. The stop
        // at 0x1fe37c clears the play flag and retains the decoder position.
        sound.playing = false
        sound.pausedSeekSeconds = positionSeconds
        sound.volumeDuration = 0
        sound.volumeDelay = 0
        sound.volumeControlToken = nil
        sound.volumeControlPlaybackStep = nil
        storage.soundChannels[channel] = sound
        return true
    }

    /// Resume after a host has started decoding and supplied the duration in engine ticks.
    public mutating func acknowledgeMoviePlayback(durationTicks: Int32) throws {
        guard phase == .waitingForMedia, let request = moviePlaybackRequest,
              var movie = storage.movies[request.handle], movie.resource != nil, durationTicks > 0 else {
            throw ResourceError.rejected("pending_movie_and_positive_duration_required")
        }
        movie.durationTicks = durationTicks
        movie.remainingTicks = durationTicks
        storage.movies[request.handle] = movie
        moviePlaybackRequest = nil
        phase = .ready
    }

    /// Complete a host-played movie and advance script clocks by its duration.
    public mutating func completeMoviePlayback(durationTicks: Int32) throws {
        try acknowledgeMoviePlayback(durationTicks: durationTicks)
        try advancePlacementClock(ticks: durationTicks)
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
