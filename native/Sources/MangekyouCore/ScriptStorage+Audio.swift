import Foundation

extension ScriptStorage {
    struct DirectSoundChannel: Sendable {
        var resource: ScriptLocation?
        var resourceName: String?
        var volume: Int32 = 256
        var volumeType: Int32 = 0
        var lastStartTick: UInt32? = nil
    }

    // The observed K05 list entry specifies wet, dry, delay, decay and
    // room frequency in one stage. Its PCM is processed from the beginning
    // before the restored player seeks; no filter history is synthesized.
    static func isObservedLogReverb(_ text: String) -> Bool {
        text.utf8.count == 51 &&
            Data(text.utf8).sha256Hex == "1c386afb3789a0a28753713f1d1aa6c9b667b9a9c76b5a01280d64689567866e" &&
            (try? StreamFilterChainCandidate(researchFilterText: text))?.stageCount == 1
    }

    /// K05's non-looping effect has a complete single-stage preset. A disk
    /// replay must match both the requested spelling and the resolved asset.
    static func matchesMenuReverb(index: Int, name: String?, source: ScriptLocation?, filter: String) -> Bool {
        guard index == 4, let name, let source, source.byteOffset == 0,
              source.rangeSHA256 == source.sourceSHA256, isObservedLogReverb(filter) else { return false }
        return source.sourceSHA256 == "7a7dbeb58b37c578cae1344f8d5dfb663d62bfbd165e9af6844f286ffc97bb0c" &&
            Data(name.utf8).sha256Hex == "d9d4cc0736d6d4a4f97ad92b8df92b09f3c29345180632d07515b3d0f5a231c3"
    }

    // K05's looped voice uses the same single-stage preset as the earlier
    // effect. Its request spelling and full resource identify a separate slot.
    static func matchesMenuLoopReverb(index: Int, name: String?, source: ScriptLocation?, filter: String) -> Bool {
        guard index == 4, let name, let source, source.byteOffset == 0,
              source.rangeSHA256 == source.sourceSHA256, isObservedLogReverb(filter) else { return false }
        return source.sourceSHA256 == "6c9c848ae2cc365ef80ed76b779028a661e4ff8b24f991996cb8211e1a84ad21" &&
            Data(name.utf8).sha256Hex == "87e38a802ecae55e632fbc855c2f28ac6fad1934679efffbd09a977698b24185"
    }

    struct SoundChannel: Sendable {
        var playing = false
        var playbackStartStep: Int?
        var naturalCompletionStep: Int?
        var filterRequest: String?
        var filterRequestKnown = true
        var volumeFilterCandidate: StreamVolumeFilterCandidate?
        var filterChainCandidateText: String?
        var loopRequest: Int32?
        var seekRequest: Int32?
        var seekSecondsRequest: Double?
        var volumeType: Int32?
        // vtn only changes the selected type; the manager applies it on play or refresh.
        var appliedVolumeType: Int32?
        var volumeDuration: Int32?
        // The serialized channel record retains the last setter argument after
        // the host has acknowledged completion of the transient control.
        var volumeLastDuration: Int32 = 0
        var volumeDelay: Int32?
        var savedVolumeRampTarget: Int32?
        var stoppedStreamVolumeBaseline: Int32?
        var stoppedStreamVolumeDelayFrames: Int32?
        var volumeChangePending = false
        var panChangePending = false
        var volumeControlToken: UUID?
        var panControlToken: UUID?
        var volumeControlPlaybackStep: Int?
        var panControlPlaybackStep: Int?
        var panRequest: (position: Int32, duration: Int32, delay: Int32)?
        var savedPanBaseline: Int32?
        var savedPanDelayOperands: (targetBits: Int32, durationBits: Int32)?
        var stoppedStreamPanDelayFrames: Int32?
        var panLastDuration: Int32 = 0
        var panControlIsInvariant = false
        var panInvariantPlaybackStep: Int?
        var panInvariantDiagnostic: String?
        var volume: Int32?
        var resource: ScriptLocation?
        // Original evaluated load operand; a resolved catalog path alone does
        // not preserve the spelling returned by the native ?l command.
        var requestedSourceName: String?
        var requestedSourceNameKnown = true
        // Supplied by a bounded host probe for this loaded resource.
        var probedDurationMilliseconds: Int32?
    }

    mutating func ensureStreamChannel(_ handle: UInt64) {
        guard soundChannels[handle] == nil else { return }
        soundChannels[handle] = unknownStreamFieldsOnRestore
            ? .init(filterRequestKnown: false, requestedSourceNameKnown: false) : .init()
    }

    mutating func requestStreamPan(_ handle: UInt64, position: Int32, duration: Int32, delay: Int32) {
        guard var sound = soundChannels[handle] else { return }
        let oldPan = sound.panRequest
        // A fresh player starts at zero. A completed prior request has an
        // exact integer target; never infer a start during an earlier control.
        let previousIsStable = !sound.panChangePending && sound.panControlToken == nil &&
            (oldPan?.duration ?? 0) == 0 && (oldPan?.delay ?? 0) == 0
        let previousIsInvariant = sound.panControlIsInvariant && oldPan != nil &&
            sound.panInvariantPlaybackStep == sound.playbackStartStep && sound.playbackStartStep != nil
        let stationaryImmediate = duration == 0 && delay == 0 && (oldPan?.position ?? 0) == position
        let stoppedDelayFrames = (!sound.playing && sound.resource != nil && duration == 0 && delay > 0)
            ? Int32(exactly: Double(delay) * 44.1) : nil
        // An immediate setter on a loaded, stopped stream does not need a
        // playing host to establish the baseline for the next delayed setter.
        let stoppedBaseline = sound.savedPanBaseline ??
            (sound.panControlToken == nil && (oldPan?.duration ?? 0) == 0 &&
             (oldPan?.delay ?? 0) == 0 ? oldPan?.position ?? 0 : nil)
        let diagnostic = "previous_position=\(oldPan?.position ?? 0):previous_duration=\(oldPan?.duration ?? 0):previous_delay=\(oldPan?.delay ?? 0):previous_pending=\(sound.panChangePending):previous_token=\(sound.panControlToken != nil):previous_invariant=\(sound.panControlIsInvariant):previous_step_matches=\(previousIsInvariant):playing=\(sound.playing):has_playback_step=\(sound.playbackStartStep != nil):has_resource=\(sound.resource != nil)"
        sound.panControlIsInvariant = sound.playing && sound.playbackStartStep != nil &&
            (previousIsStable || previousIsInvariant) && (oldPan?.position ?? 0) == position &&
            (-256...256).contains(position) && ((duration > 0 && delay == 0) || stationaryImmediate)
        sound.panInvariantPlaybackStep = sound.panControlIsInvariant ? sound.playbackStartStep : nil
        sound.panInvariantDiagnostic = sound.panControlIsInvariant ? nil : diagnostic
        // A repeated start may restate a pan ramp before an audio host
        // has taken it. Never reuse the start after issuing a control token.
        let repeated = isTitle02 && sound.panChangePending && sound.panControlToken == nil &&
            oldPan?.position == position && oldPan?.delay == 0 && delay == 0 &&
            (oldPan?.duration == 0 || (sound.savedPanBaseline != nil && oldPan?.duration == duration))
        sound.panRequest = (position, duration, delay)
        if let stoppedDelayFrames, let stoppedBaseline, (-256...256).contains(position) {
            sound.savedPanBaseline = stoppedBaseline
            sound.savedPanDelayOperands = (Int32(bitPattern: (Float(position) / 256).bitPattern), 0)
            sound.stoppedStreamPanDelayFrames = stoppedDelayFrames
        } else if !sound.playing || repeated, sound.resource != nil, duration > 0,
                  let stoppedBaseline, (-256...256).contains(stoppedBaseline), (-256...256).contains(position) {
            // The first player starts at the last stationary pan, then owns
            // the pending ramp. Saved delayed-control fields stay separate.
            sound.savedPanBaseline = stoppedBaseline
            sound.savedPanDelayOperands = nil
            sound.stoppedStreamPanDelayFrames = nil
        } else {
            sound.savedPanBaseline = nil
            sound.savedPanDelayOperands = nil
            sound.stoppedStreamPanDelayFrames = nil
        }
        sound.panLastDuration = duration
        sound.panChangePending = true
        sound.panControlToken = nil
        soundChannels[handle] = sound
    }

    mutating func stageSavedStreamVolumeTypes(_ types: [Int32: Int32]) throws {
        guard types.allSatisfy({ (0..<32).contains($0.key) && (0..<32).contains($0.value) }) else {
            throw ResourceError.rejected("saved_stream_volume_type_outside_profile")
        }
        for (index, type) in types {
            guard case .object(let handle) = try readIndexed("snd", index),
                  Self.isStreamHandle(handle) else {
                throw ResourceError.rejected("saved_stream_channel_handle_unavailable")
            }
            ensureStreamChannel(handle)
            soundChannels[handle]?.volumeType = type
            soundChannels[handle]?.appliedVolumeType = type
        }
    }

    mutating func stageSavedIdleStreamControls(_ stream: SaveStatePrefix.StreamChannel, index: Int32) throws {
        guard stream.rawMode == 0, (0..<32).contains(index),
              case .object(let handle) = try readIndexed("snd", index), Self.isStreamHandle(handle) else {
            throw ResourceError.rejected("saved_idle_stream_controls_outside_profile")
        }
        ensureStreamChannel(handle)
        soundChannels[handle]?.volume = stream.resumeVolume
        soundChannels[handle]?.panRequest = (max(-256, min(256, stream.resumePan)), 0, 0)
        soundChannels[handle]?.volumeLastDuration = 0
        soundChannels[handle]?.panLastDuration = 0
    }

    @discardableResult
    mutating func stageSavedStreamNames(_ names: [Int32: String]) -> Int {
        var restored = 0
        for (index, name) in names {
            guard case .object(let handle) = try? readIndexed("snd", index),
                  Self.isStreamHandle(handle) else { continue }
            if soundChannels[handle] == nil {
                soundChannels[handle] = .init(filterRequestKnown: false, requestedSourceNameKnown: false)
            }
            soundChannels[handle]?.requestedSourceName = name
            soundChannels[handle]?.requestedSourceNameKnown = true
            restored += 1
        }
        return restored
    }

    @discardableResult
    mutating func stageSavedStreamFilters(_ filters: [Int32: String],
                                          observedLogChains: [Int32: String] = [:]) -> Int {
        var restored = 0
        for (index, filter) in filters {
            guard case .object(let handle) = try? readIndexed("snd", index),
                  Self.isStreamHandle(handle) else { continue }
            if soundChannels[handle] == nil {
                soundChannels[handle] = .init(filterRequestKnown: false, requestedSourceNameKnown: false)
            }
            soundChannels[handle]?.filterRequest = filter
            soundChannels[handle]?.filterRequestKnown = true
            // The saved text alone does not reveal parameters retained by
            // earlier same-type updates.
            soundChannels[handle]?.volumeFilterCandidate = nil
            // Only a local log entry or a digest-bound, validated V11 menu
            // publication supplies a chain. Filter text alone is insufficient.
            let chain = observedLogChains[index]
            soundChannels[handle]?.filterChainCandidateText = chain?.utf8.elementsEqual(filter.utf8) == true ? chain : nil
            restored += 1
        }
        return restored
    }

    mutating func acknowledgeSoundControl(channel: UInt64, token: UUID, volume: Bool) -> Bool {
        guard var sound = soundChannels[channel], sound.playing else { return false }
        if volume {
            guard !sound.volumeChangePending, sound.volumeControlToken == token,
                  sound.volumeControlPlaybackStep == sound.playbackStartStep else { return false }
            sound.volumeDuration = 0
            sound.volumeDelay = 0
            sound.volumeControlToken = nil
            sound.volumeControlPlaybackStep = nil
        } else {
            guard !sound.panChangePending, sound.panControlToken == token,
                  sound.panControlPlaybackStep == sound.playbackStartStep,
                  let pan = sound.panRequest else { return false }
            sound.panRequest = (pan.position, 0, 0)
            sound.savedPanDelayOperands = nil
            sound.panControlIsInvariant = false
            sound.panInvariantPlaybackStep = nil
            sound.panInvariantDiagnostic = nil
            sound.panControlToken = nil
            sound.panControlPlaybackStep = nil
        }
        soundChannels[channel] = sound
        return true
    }

    func configAudioSlot(_ index: Int32, volume: Bool) throws -> Int32 {
        guard (0..<32).contains(index) else { throw ResourceError.rejected("audio_volume_type_outside_profile") }
        let override = volume ? configVoiceValues[index] : configVoiceModes[index]
        if let override { return override }
        let key = volume ? "Volume" : "Mute"
        if let configured = try configuration?.value(for: "\(key)[\(index)]") {
            guard let parsed = ScriptExpression.integerTextCache(configured) else {
                throw ResourceError.rejected("config_volume_value_invalid")
            }
            return parsed
        }
        return volume ? 256 : 0
    }

    func soundCategoryGain(_ sound: SoundChannel) throws -> Int32 {
        let index = sound.appliedVolumeType ?? sound.volumeType ?? 0
        // 0x6d313c tests equality with one; movie audio tests nonzero.
        if try configAudioSlot(index, volume: false) == 1 { return 0 }
        return try configAudioSlot(index, volume: true)
    }

    func effectiveMovieVolume(_ movie: MovieObject) throws -> Int32 {
        let index = movie.volumeTarget ?? 0
        let mute = try configAudioSlot(index, volume: false)
        guard mute == 0 else { return 0 }
        let scale = try configAudioSlot(index, volume: true)
        // 0x68429d uses the low 32 bits, then signed division rounds toward zero.
        return (scale &* (movie.volume ?? 256)) / 256
    }
}
