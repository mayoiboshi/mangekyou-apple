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
        package let kind: String
        package let index: Int32?
        package let source: ScriptLocation?
        package let requestedSourceNameSHA256: String?
        package let playbackStartStep: Int?
        package let probedDurationMilliseconds: Int32?
        package let loopRequest: Int32?
        let filterRequest: String?
        let volumeFilterCandidate: StreamVolumeFilterCandidate?
        let filterChainCandidateText: String?
        package let volumeType: Int32?
        package let appliedVolumeType: Int32?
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
        package let seekPending: Bool
        package let seekTarget: Int32?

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
                sameBytes(lhs.requestedSourceNameSHA256, rhs.requestedSourceNameSHA256) &&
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
    // Fifth-title player 0x583b90 caps the stream envelope gain at 64.
    // The script and saved channel record use units of 1/256.
    package static let maximumNativeStreamVolume: Int32 = 64 * 256

    package func researchPendingSoundControl(channel: UInt64, pan: Bool,
                                             maximumVolume: Int32) -> ResearchPendingSoundControl? {
        guard ScriptStorage.isStreamHandle(channel), let sound = storage.soundChannels[channel], sound.playing else { return nil }
        if pan {
            guard sound.panChangePending, let change = sound.panRequest, (-256...256).contains(change.position),
                  change.duration >= 0, change.delay >= 0 else { return nil }
            return .init(target: change.position, duration: change.duration, delay: change.delay)
        }
        guard sound.volumeChangePending, let target = sound.volume, target >= 0, target <= maximumVolume,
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
                source: audio.resource,
                requestedSourceNameSHA256: audio.requestedSourceNameKnown
                    ? audio.requestedSourceName.map { Data($0.utf8).sha256Hex } : nil,
                playbackStartStep: audio.playbackStartStep,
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
        try soundCategoryGains(only:channels, applying:self)
    }

    /// The settings task edits its own volume table while the suspended game
    /// still owns the playing streams. Do not copy handles or alter either VM.
    package func soundCategoryGains(only channels: Set<UInt64>? = nil,
                                   applying settings: ScriptMachine) throws -> [UInt64: Int32] {
        var result: [UInt64: Int32] = [:]
        for (handle, sound) in storage.soundChannels where sound.playing && (channels?.contains(handle) ?? true) {
            let gain = try settings.storage.soundCategoryGain(sound)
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

        public init?(playbackStep: Int, controlToken: UUID, normalizedPan: Float,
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

    /// A live player cursor bound to the complete source's Vorbis sample extent.
    /// The slot stores binary32 seconds, without a millisecond round trip.
    package struct SavedStreamSeekSample: Sendable {
        package let source: ScriptLocation
        package let playbackStep: Int
        package let seconds: Float
        package let extent: ScriptMovieHeader.VorbisFrameExtent
        package var milliseconds: Int32 { Int32((Double(seconds) * 1_000).rounded(.toNearestOrEven)) }

        package init?(source: ScriptLocation, playbackStep: Int, observedSeconds: Double,
                      extent: ScriptMovieHeader.VorbisFrameExtent) {
            guard source.byteOffset == 0, source.sourceSHA256 == source.rangeSHA256,
                  observedSeconds.isFinite, observedSeconds >= 0,
                  extent.frames > 0, extent.sampleRate > 0, observedSeconds < extent.seconds,
                  observedSeconds * Double(extent.sampleRate) < Double(extent.frames) else { return nil }
            let encoded = Float(observedSeconds)
            // The encoded value itself must precede the final sample boundary.
            // A value that rounds to EOF is rejected without altering the cursor.
            guard encoded.isFinite, Double(encoded) * Double(extent.sampleRate) < Double(extent.frames),
                  Double(encoded) * 1_000 <= Double(Int32.max - 1) else { return nil }
            self.source = source
            self.playbackStep = playbackStep
            seconds = encoded
            self.extent = extent
        }
    }

    public struct SavedFiniteRepeatSample: Sendable {
        package let playbackStep: Int
        package let requested: Int32
        package let remaining: Int32
        package let positionMilliseconds: Int32

        public init?(playbackStep: Int, requested: Int32, remaining: Int32, positionSeconds: Double) {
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
        // The live control and the V11 reader's 2000 ms restart can differ.
        // Only a measured zero-start gain curve can supply this sample.
        package struct ZeroDelayRestart: Sendable {
            package let target: Int32
            package let duration: Int32
            package let elapsedMilliseconds: Double
            package let initialGain: Float
            package let currentGain: Float

            static func supports(target: Int32, duration: Int32) -> Bool {
                switch duration {
                case 1_000: return target == 384  // Observed 0 -> 150% script fade.
                case 2_000: return (257...ScriptMachine.maximumNativeStreamVolume).contains(target)
                default: return false
                }
            }
        }
        package let zeroDelayRestart: ZeroDelayRestart?

        public init?(playbackStep: Int, change: SoundControlChange, elapsedMilliseconds: Double,
                      baselineGain: Float?, started: Bool) {
            guard change.delay > 0, elapsedMilliseconds.isFinite, elapsedMilliseconds >= 0 else { return nil }
            self.playbackStep = playbackStep
            controlToken = change.token
            zeroDelayRestart = nil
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

        package init?(playbackStep: Int, change: SoundControlChange, elapsedMilliseconds: Double,
                      initialGain: Float, currentGain: Float) {
            guard change.delay == 0, ZeroDelayRestart.supports(target: change.target, duration: change.duration),
                  initialGain == 0, currentGain.isFinite, elapsedMilliseconds.isFinite,
                  (0..<Double(change.duration)).contains(elapsedMilliseconds) else { return nil }
            let target = Float(change.target) / 256
            let expected = change.sample(initial: initialGain, target: target, elapsedMilliseconds: elapsedMilliseconds)
            guard !expected.completed, abs(expected.value - currentGain) <= 0.00001 else { return nil }
            self.playbackStep = playbackStep
            controlToken = change.token
            remainingFrames = 0
            baselineVolume = nil
            zeroDelayRestart = .init(target: change.target, duration: change.duration,
                elapsedMilliseconds: elapsedMilliseconds, initialGain: initialGain, currentGain: currentGain)
        }
    }
}

extension ScriptMachine {
    /// Include stopped channels as well as active ones. A filter can outlive play.
    package struct LogFilterObservation: Encodable {
        package let channel: Int32
        package let playing: Bool
        package let resource: String?
        package let name: String?
        package let filter: String
        package let knownChain: Bool
        package let milliseconds: Int32?
        package let loopRequest: Int32?
        package let playbackStartStep: Int?
    }

    package func logFilterObservations(positions: [Int32: Int32]) -> [LogFilterObservation] {
        storage.soundChannels.compactMap { handle, sound -> LogFilterObservation? in
            guard let index = Self.streamSaveChannelIndex(handle),
                  let filter = sound.filterRequest, !filter.isEmpty else { return nil }
            return .init(channel: index, playing: sound.playing, resource: sound.resource?.sourceSHA256,
                name: sound.requestedSourceNameKnown ? sound.requestedSourceName.map { Data($0.utf8).sha256Hex } : nil,
                filter: Data(filter.utf8).sha256Hex,
                knownChain: sound.filterRequestKnown && sound.filterChainCandidateText?.utf8.elementsEqual(filter.utf8) == true,
                milliseconds: positions[index], loopRequest: sound.loopRequest,
                playbackStartStep: sound.playbackStartStep)
        }.sorted { $0.channel < $1.channel }
    }
}
