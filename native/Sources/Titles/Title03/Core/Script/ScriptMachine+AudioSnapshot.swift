import Foundation

extension ScriptMachine {
    public var activeSoundChannels: Set<UInt64> {
        Set(storage.soundChannels.compactMap { $0.value.playing ? $0.key : nil })
    }
    package var researchLiveStreamFilterIssue: String? {
        researchLiveStreamFilterIssue(accepting: [:])
    }
    package var researchActiveStreamVolumeFilters: [UInt64: StreamVolumeFilterCandidate] {
        storage.soundChannels.reduce(into: [:]) { result, item in
            guard ScriptStorage.isStreamHandle(item.key), item.value.playing,
                  item.value.filterRequestKnown, !(item.value.filterRequest ?? "").isEmpty,
                  let volume = item.value.volumeFilterCandidate else { return }
            result[item.key] = volume
        }
    }
    package var researchActiveStreamFilterChains: [UInt64: String] {
        storage.soundChannels.reduce(into: [:]) { result, item in
            guard ScriptStorage.isStreamHandle(item.key), item.value.playing,
                  item.value.filterRequestKnown, let text = item.value.filterChainCandidateText,
                  item.value.filterRequest == text else { return }
            result[item.key] = text
        }
    }
    package func researchLiveStreamFilterIssue(accepting accepted: [UInt64: StreamVolumeFilterCandidate],
                                               chains: [UInt64: String] = [:]) -> String? {
        if storage.activeStreamFilterApplicationUnverified {
            return "live_audio_stream_filter_application_unverified"
        }
        for (handle, channel) in storage.soundChannels where ScriptStorage.isStreamHandle(handle) && channel.playing {
            if !channel.filterRequestKnown {
                return "live_audio_stream_filter_application_unverified"
            }
            if !(channel.filterRequest ?? "").isEmpty &&
                (channel.volumeFilterCandidate == nil || accepted[handle] != channel.volumeFilterCandidate) &&
                (channel.filterChainCandidateText == nil || chains[handle] != channel.filterChainCandidateText) {
                return "live_audio_stream_filter_application_unverified"
            }
        }
        return nil
    }
    package struct ResearchActiveAudioSnapshot: Encodable, Sendable, Equatable {
        let kind: String
        let index: Int32?
        let source: ScriptLocation?
        let playbackStartStep: Int?
        let probedDurationMilliseconds: Int32?
        let loopRequest: Int32?
        let filterRequest: String?
        let volumeFilterCandidate: StreamVolumeFilterCandidate?
        let filterChainCandidateText: String?
        let volumeType: Int32?
        let appliedVolumeType: Int32?
        let volumeTarget: Int32?
        let volumeDuration: Int32?
        let volumeDelay: Int32?
        let volumeChangePending: Bool
        let volumeAcknowledgementPending: Bool
        let panDuration: Int32?
        let panDelay: Int32?
        let panTarget: Int32?
        let panInvariantDiagnostic: String?
        let panChangePending: Bool
        let panAcknowledgementPending: Bool
        let seekPending: Bool
        let seekTarget: Int32?

        package static func == (lhs: Self, rhs: Self) -> Bool {
            func sameBytes(_ a: String?, _ b: String?) -> Bool {
                switch (a, b) {
                case (nil, nil): return true
                case let (a?, b?): return a.utf8.elementsEqual(b.utf8)
                default: return false
                }
            }
            func sameSource(_ a: ScriptLocation?, _ b: ScriptLocation?) -> Bool {
                switch (a, b) {
                case (nil, nil): return true
                case let (a?, b?):
                    return sameBytes(a.sourceFile, b.sourceFile) && sameBytes(a.sourceSHA256, b.sourceSHA256) &&
                        sameBytes(a.rangeSHA256, b.rangeSHA256) && a.byteOffset == b.byteOffset &&
                        a.byteLength == b.byteLength && a.lineNumber == b.lineNumber
                default: return false
                }
            }
            return sameBytes(lhs.kind, rhs.kind) && lhs.index == rhs.index && sameSource(lhs.source, rhs.source) &&
                lhs.playbackStartStep == rhs.playbackStartStep && lhs.probedDurationMilliseconds == rhs.probedDurationMilliseconds &&
                lhs.loopRequest == rhs.loopRequest && sameBytes(lhs.filterRequest, rhs.filterRequest) &&
                lhs.volumeFilterCandidate == rhs.volumeFilterCandidate &&
                sameBytes(lhs.filterChainCandidateText, rhs.filterChainCandidateText) &&
                lhs.volumeType == rhs.volumeType && lhs.appliedVolumeType == rhs.appliedVolumeType &&
                lhs.volumeTarget == rhs.volumeTarget && lhs.volumeDuration == rhs.volumeDuration && lhs.volumeDelay == rhs.volumeDelay &&
                lhs.volumeChangePending == rhs.volumeChangePending && lhs.volumeAcknowledgementPending == rhs.volumeAcknowledgementPending &&
                lhs.panDuration == rhs.panDuration && lhs.panDelay == rhs.panDelay && lhs.panTarget == rhs.panTarget &&
                lhs.panChangePending == rhs.panChangePending && lhs.panAcknowledgementPending == rhs.panAcknowledgementPending &&
                lhs.seekPending == rhs.seekPending && lhs.seekTarget == rhs.seekTarget
        }
    }
    package struct ResearchRestoredStreamPlaybackSeed: Sendable {
        package let channel: UInt64
        package let source: ScriptLocation
        package let playbackStep: Int?
        package let seekSeconds: Double
        package let repeats: Int32
        package let volume: Int32
        package let pan: Int32
    }

    /// Reconstruct observer inputs only from explicitly restored V5 stream
    /// records. Missing playhead or control values remain a hard refusal.
    package func researchRestoredStreamPlaybackSeeds() throws -> [ResearchRestoredStreamPlaybackSeed] {
        guard !storage.unknownStreamFieldsOnRestore,
              !storage.activeStreamFilterApplicationUnverified else {
            throw ResourceError.rejected("local_checkpoint_stream_observer_state_unknown")
        }
        var result: [ResearchRestoredStreamPlaybackSeed] = []
        for channel in storage.soundChannels.keys.sorted() where ScriptStorage.isStreamHandle(channel) {
            guard let sound = storage.soundChannels[channel], sound.playing else { continue }
            guard let source = sound.resource, let seekSeconds = sound.seekSecondsRequest,
                  seekSeconds.isFinite, seekSeconds >= 0,
                  let volume = sound.volume, (0...256).contains(volume),
                  let loop = sound.loopRequest, (-1...1024).contains(loop),
                  let pan = sound.panRequest?.position, (-256...256).contains(pan),
                  sound.filterRequestKnown, (sound.filterRequest ?? "").isEmpty,
                  sound.volumeFilterCandidate == nil, sound.filterChainCandidateText == nil else {
                let index = Self.streamSaveChannelIndex(channel).map(String.init) ?? "unknown"
                throw ResourceError.rejected("local_checkpoint_stream_observer_seed_incomplete:channel=\(index)")
            }
            result.append(.init(channel: channel, source: source, playbackStep: sound.playbackStartStep,
                                seekSeconds: seekSeconds,
                                repeats: loop, volume: volume, pan: pan))
        }
        guard result.count <= 8 else {
            throw ResourceError.rejected("local_checkpoint_stream_observer_channel_limit")
        }
        return result
    }

    package var researchActiveAudioSnapshots: [ResearchActiveAudioSnapshot] {
        researchActiveAudioSnapshots(excluding: [])
    }
    package struct ResearchPendingSoundControl {
        package let target: Int32
        package let duration: Int32
        package let delay: Int32
    }
    package func researchHasPendingSoundChanges(channel: UInt64) -> Bool {
        guard let sound = storage.soundChannels[channel], sound.playing else { return true }
        return sound.volumeChangePending || sound.panChangePending
    }
    package func researchPendingSoundControl(channel: UInt64, pan: Bool) -> ResearchPendingSoundControl? {
        guard ScriptStorage.isStreamHandle(channel), let sound = storage.soundChannels[channel], sound.playing else { return nil }
        if pan {
            guard sound.panChangePending, let change = sound.panRequest, (-256...256).contains(change.position),
                  change.duration >= 0, change.delay >= 0 else { return nil }
            return .init(target: change.position, duration: change.duration, delay: change.delay)
        }
        guard sound.volumeChangePending, let target = sound.volume, (0...256).contains(target),
              let duration = sound.volumeDuration, let delay = sound.volumeDelay, duration >= 0, delay >= 0 else { return nil }
        return .init(target: target, duration: duration, delay: delay)
    }
    package func researchActiveAudioSnapshots(excluding excluded: Set<UInt64>) -> [ResearchActiveAudioSnapshot] {
        storage.soundChannels.keys.sorted().compactMap { handle in
            guard !excluded.contains(handle), let audio = storage.soundChannels[handle], audio.playing else { return nil }
            let stream = ScriptStorage.isStreamHandle(handle)
            let direct = ScriptStorage.isDirectSoundHandle(handle)
            return ResearchActiveAudioSnapshot(kind: stream ? "stream" : (direct ? "direct" : "unknown"),
                index: stream ? Self.streamSaveChannelIndex(handle) : ScriptStorage.directSoundIndex(handle),
                source: audio.resource, playbackStartStep: audio.playbackStartStep,
                probedDurationMilliseconds: audio.probedDurationMilliseconds,
                loopRequest: audio.loopRequest, filterRequest: audio.filterRequest,
                volumeFilterCandidate: audio.volumeFilterCandidate,
                filterChainCandidateText: audio.filterChainCandidateText,
                volumeType: audio.volumeType, appliedVolumeType: audio.appliedVolumeType, volumeTarget: audio.volume,
                volumeDuration: audio.volumeDuration, volumeDelay: audio.volumeDelay,
                volumeChangePending: audio.volumeChangePending, volumeAcknowledgementPending: audio.volumeControlToken != nil,
                panDuration: audio.panRequest?.duration, panDelay: audio.panRequest?.delay, panTarget: audio.panRequest?.position,
                panInvariantDiagnostic: audio.panInvariantDiagnostic,
                panChangePending: audio.panChangePending, panAcknowledgementPending: audio.panControlToken != nil,
                seekPending: audio.seekRequest != nil, seekTarget: audio.seekRequest)
        }
    }
    package var activeStreamPlaybackSnapshots: [UInt64: (source: ScriptLocation?, step: Int?)] {
        storage.soundChannels.compactMapValues { channel in
            channel.playing ? (channel.resource, channel.playbackStartStep) : nil
        }.filter { ScriptStorage.isStreamHandle($0.key) }
    }
    package var activeDirectPlaybackSnapshots: [UInt64: (source: ScriptLocation?, step: Int?)] {
        storage.soundChannels.compactMapValues { channel in
            channel.playing ? (channel.resource, channel.playbackStartStep) : nil
        }.filter { ScriptStorage.isDirectSoundHandle($0.key) }
    }

    package static func directSoundChannelIndex(_ handle: UInt64) -> Int32? {
        ScriptStorage.directSoundIndex(handle)
    }

    /// Independent configured gain; the host must combine it with the channel
    /// volume envelope, without replacing an in-progress volume change.
    public func soundCategoryGains(only channels: Set<UInt64>? = nil) throws -> [UInt64: Int32] {
        var result: [UInt64: Int32] = [:]
        for (handle, sound) in storage.soundChannels where sound.playing && (channels?.contains(handle) ?? true) {
            let gain = try storage.soundCategoryGain(sound)
            guard (0...256).contains(gain) else {
                throw ResourceError.rejected("sound_category_gain_outside_host_profile")
            }
            result[handle] = gain
        }
        return result
    }

    public var immediateSoundVolumes: [UInt64: Int32] {
        storage.soundChannels.compactMapValues { channel in
            guard channel.playing, (channel.volumeDuration ?? 0) == 0,
                  (channel.volumeDelay ?? 0) == 0 else { return nil }
            return channel.volume ?? 256
        }
    }
    public struct SoundControlChange: Sendable {
        public let target: Int32
        public let duration: Int32
        public let delay: Int32
        public let token: UUID
        public package(set) var savedVolumeRampTarget: Int32? = nil

        public func sample(initial: Float, target: Float, elapsedMilliseconds: Double) -> (value: Float, completed: Bool) {
            let remainingDelay = Double(delay)
            let delayedStart: Float
            if let savedVolumeRampTarget {
                let restoredVolume = Float(savedVolumeRampTarget) / 256
                let elapsedRamp = min(elapsedMilliseconds, remainingDelay, 2_000)
                delayedStart = initial + (restoredVolume - initial) * Float(elapsedRamp / 2_000)
            } else {
                delayedStart = initial
            }
            guard elapsedMilliseconds >= remainingDelay else { return (delayedStart, false) }
            let elapsedControl = elapsedMilliseconds - remainingDelay
            guard elapsedControl < Double(duration) else { return (target, true) }
            return (delayedStart + (target - delayedStart) * Float(elapsedControl / Double(duration)), false)
        }
    }

    public struct SavedStreamPanSample: Sendable {
        package let playbackStep: Int
        package let controlToken: UUID
        package let position: Int32
        package let remainingFrames: Int32?

        package init?(playbackStep: Int, controlToken: UUID, normalizedPan: Float,
                      delay: Int32 = 0, elapsedMilliseconds: Double = 0, started: Bool = false) {
            guard (-1...1).contains(normalizedPan), delay >= 0,
                  elapsedMilliseconds.isFinite, elapsedMilliseconds >= 0 else { return nil }
            self.playbackStep = playbackStep
            self.controlToken = controlToken
            position = Int32((normalizedPan * 256).rounded(.toNearestOrEven))
            if delay == 0 {
                remainingFrames = nil
            } else if started {
                remainingFrames = 0
            } else {
                guard elapsedMilliseconds < Double(delay),
                      let frames = Int32(exactly: ((Double(delay) - elapsedMilliseconds) * 44.1).rounded(.toNearestOrEven)) else { return nil }
                remainingFrames = max(1, frames)
            }
        }
    }

    public struct SavedFiniteRepeatSample: Sendable {
        package let playbackStep: Int
        package let requested: Int32
        package let remaining: Int32
        package let positionMilliseconds: Int32

        package init?(playbackStep: Int, requested: Int32, remaining: Int32, positionSeconds: Double) {
            guard requested > 0, (0...requested).contains(remaining), positionSeconds >= 0,
                  let milliseconds = Int32(exactly: (positionSeconds * 1_000).rounded(.down)) else { return nil }
            self.playbackStep = playbackStep
            self.requested = requested
            self.remaining = remaining
            positionMilliseconds = milliseconds
        }
    }

    public struct SavedDelayedVolumeSample: Sendable {
        package let playbackStep: Int
        package let controlToken: UUID
        package let remainingFrames: Int32
        package let baselineVolume: Int32?

        package init?(playbackStep: Int, change: SoundControlChange, elapsedMilliseconds: Double,
                      baselineGain: Float?, started: Bool) {
            guard change.delay > 0, elapsedMilliseconds.isFinite, elapsedMilliseconds >= 0 else { return nil }
            self.playbackStep = playbackStep
            controlToken = change.token
            if started {
                remainingFrames = 0
                baselineVolume = nil
                return
            }
            guard let baselineGain, (0...1).contains(baselineGain),
                  let baseline = Int32(exactly: baselineGain * 256), elapsedMilliseconds < Double(change.delay),
                  let frames = Int32(exactly: ((Double(change.delay) - elapsedMilliseconds) * 44.1).rounded(.toNearestOrEven)) else { return nil }
            remainingFrames = max(1, frames)
            baselineVolume = baseline
        }
    }
}
