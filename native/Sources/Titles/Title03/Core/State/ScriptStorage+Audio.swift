import Foundation

extension ScriptStorage {
    struct DirectSoundChannel: Sendable {
        var resource: ScriptLocation?
        var resourceName: String?
        var volume: Int32 = 256
        var volumeType: Int32 = 0
        var lastStartTick: UInt32 = 0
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
        // FUN_0050b010 serializes these audio-object bytes at V5 record +0x4b9/+0x4ba.
        var v5PlayerFlag500: UInt8 = 1
        var v5PlayerFlag501: UInt8 = 1
        var v5PlayerFlagsKnown = true
        // FUN_0050b454 stores stack args +0x10 and +0x08 in V5 +0x491/+0x495.
        // Ordinary `l` passes 0/0; restore and system-play paths differ.
        var v5PlayOption491: UInt8 = 0
        var v5PlayOption495: UInt8 = 0
        // FUN_0050aab8 clears both per-channel option arrays before dispatch.
        var v5PlayOptionsKnown = true
        var volumeType: Int32?
        // vtn only changes the selected type; the manager applies it on play or refresh.
        var appliedVolumeType: Int32?
        var volumeDuration: Int32?
        // V5 audio object +0x508/+0x50c/+0x510. Delay and duration are the
        // latest nonzero-delay setter fields; the zero-delay branch only clears
        // target gain. A clean object's zero base is inferred from construction.
        var v5VolumeDelaySecondsBits: UInt32 = 0
        var v5VolumeDurationSecondsBits: UInt32 = 0
        var v5VolumeTargetGain: Int32 = 0
        var v5VolumeControlTailKnown = true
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
        // V5 audio object +0x514/+0x518/+0x51c; title 03's pan wrapper forces
        // the third value to zero.
        var v5PanTargetBits: UInt32 = 0
        var v5PanDurationSecondsBits: UInt32 = 0
        var v5PanThirdValue: Int32 = 0
        var v5PanControlTailKnown = true
        // FUN_0050c48c's one-operand volume-type path supplies these native
        // four-control defaults through FUN_0050c2d0.
        var v5Control499: Int32 = 0
        var v5Control4a1: Int32 = 0
        var v5Control4a5: Int32 = 0
        var v5Control4a9: Int32 = 0
        var v5FourControlFieldsKnown = true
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
        // FUN004ebcc4 initializes the 256 V5 player samples to unity. Until a
        // mapped curve command changes them, this is the serialized first
        // component used by FUN0050b010.
        var streamSampleValues = [Float](repeating: 1.0, count: 256)
        var streamSampleValuesKnown = true
    }

    mutating func ensureStreamChannel(_ handle: UInt64) {
        guard soundChannels[handle] == nil else { return }
        soundChannels[handle] = unknownStreamFieldsOnRestore
            ? .init(filterRequestKnown: false, v5PlayerFlagsKnown: false, v5PlayOptionsKnown: false,
                    v5VolumeControlTailKnown: false, v5PanControlTailKnown: false,
                    v5FourControlFieldsKnown: false,
                    requestedSourceNameKnown: false) : .init()
    }

    mutating func setStreamPlayerFlags(_ handle: UInt64, firstOperand: Int32, secondOperand: Int32) throws {
        guard Self.streamChannelIndex(handle) != nil else {
            throw ResourceError.rejected("stream_player_flags_handle_outside_profile")
        }
        ensureStreamChannel(handle)
        soundChannels[handle]?.v5PlayerFlag500 = firstOperand == 1 ? 1 : 0
        soundChannels[handle]?.v5PlayerFlag501 = secondOperand == 1 ? 1 : 0
        soundChannels[handle]?.v5PlayerFlagsKnown = true
    }

    mutating func setStreamVolumeType(_ handle: UInt64, type: Int32) throws {
        guard Self.streamChannelIndex(handle) != nil else {
            throw ResourceError.rejected("stream_volume_type_handle_outside_profile")
        }
        ensureStreamChannel(handle)
        soundChannels[handle]?.volumeType = type
        // FUN_0050c48c forwards the selected type separately and calls
        // FUN_0050c2d0 with fixed operands 256, 7, 50, 7 for the record fields.
        soundChannels[handle]?.v5Control499 = 7
        soundChannels[handle]?.v5Control4a1 = 50
        soundChannels[handle]?.v5Control4a5 = 256
        soundChannels[handle]?.v5Control4a9 = 7
        soundChannels[handle]?.v5FourControlFieldsKnown = true
    }

    mutating func setStreamPlayOptions(_ handle: UInt64, option491: Int32, option495: Int32) throws {
        guard Self.streamChannelIndex(handle) != nil,
              (0...255).contains(option491), (0...255).contains(option495) else {
            throw ResourceError.rejected("stream_play_options_outside_profile")
        }
        ensureStreamChannel(handle)
        soundChannels[handle]?.v5PlayOption491 = UInt8(option491)
        soundChannels[handle]?.v5PlayOption495 = UInt8(option495)
        soundChannels[handle]?.v5PlayOptionsKnown = true
    }

    mutating func recordStreamV5VolumeTransition(_ handle: UInt64, target: Int32,
                                                 durationMilliseconds: Int32,
                                                 delayMilliseconds: Int32) {
        guard Self.streamChannelIndex(handle) != nil else { return }
        ensureStreamChannel(handle)
        guard var sound = soundChannels[handle] else { return }
        guard durationMilliseconds >= 0, delayMilliseconds >= 0,
              let targetGain = Int32(exactly: Int64(target) * 44_100 / 256) else {
            sound.v5VolumeControlTailKnown = false
            soundChannels[handle] = sound
            return
        }
        if delayMilliseconds > 0 {
            sound.v5VolumeDelaySecondsBits = Float(Double(delayMilliseconds) / 1_000).bitPattern
            sound.v5VolumeDurationSecondsBits = Float(Double(durationMilliseconds) / 1_000).bitPattern
            sound.v5VolumeTargetGain = targetGain
            sound.v5VolumeControlTailKnown = true
        } else if sound.v5VolumeControlTailKnown {
            // FUN_004ed118's zero-delay branch writes +0x510=0 but preserves
            // the preceding +0x508/+0x50c object values.
            sound.v5VolumeTargetGain = 0
        }
        soundChannels[handle] = sound
    }

    mutating func recordStreamV5PanTransition(_ handle: UInt64, target: Int32,
                                               durationMilliseconds: Int32,
                                               delayMilliseconds: Int32) throws {
        guard Self.streamChannelIndex(handle) != nil, (-256...256).contains(target),
              durationMilliseconds >= 0, delayMilliseconds >= 0 else {
            throw ResourceError.rejected("stream_v5_pan_transition_outside_profile")
        }
        ensureStreamChannel(handle)
        guard var sound = soundChannels[handle] else {
            throw ResourceError.rejected("stream_v5_pan_transition_channel_missing")
        }
        guard delayMilliseconds == 0 else {
            sound.v5PanControlTailKnown = false
            soundChannels[handle] = sound
            return
        }
        sound.v5PanTargetBits = (Float(target) / 256).bitPattern
        sound.v5PanDurationSecondsBits = Float(Double(durationMilliseconds) / 1_000).bitPattern
        sound.v5PanThirdValue = 0
        sound.v5PanControlTailKnown = true
        soundChannels[handle] = sound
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
            (-256...256).contains(position) && duration > 0 && delay == 0
        sound.panInvariantPlaybackStep = sound.panControlIsInvariant ? sound.playbackStartStep : nil
        sound.panInvariantDiagnostic = sound.panControlIsInvariant ? nil : diagnostic
        sound.panRequest = (position, duration, delay)
        if let stoppedDelayFrames, let stoppedBaseline, (-256...256).contains(position) {
            sound.savedPanBaseline = stoppedBaseline
            sound.savedPanDelayOperands = (Int32(bitPattern: (Float(position) / 256).bitPattern), 0)
            sound.stoppedStreamPanDelayFrames = stoppedDelayFrames
        } else {
            sound.savedPanBaseline = nil
            sound.savedPanDelayOperands = nil
            sound.stoppedStreamPanDelayFrames = nil
        }
        sound.panLastDuration = duration
        sound.panChangePending = true
        sound.panControlToken = nil
        soundChannels[handle] = sound
        try? recordStreamV5PanTransition(handle, target: max(-256, min(256, position)),
            durationMilliseconds: duration, delayMilliseconds: delay)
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
        try recordStreamV5PanTransition(handle, target: max(-256, min(256, stream.resumePan)),
            durationMilliseconds: 0, delayMilliseconds: 0)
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
    mutating func stageSavedStreamFilters(_ filters: [Int32: String]) -> Int {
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
            soundChannels[handle]?.filterChainCandidateText = nil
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
