import Foundation

extension ScriptMachine {
    mutating func swapChannels(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(2)
        let channels = try record.fields.indices.map { slot in
            let value = try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_swap_operand")
            guard case .object(let handle) = value, ScriptStorage.isStreamHandle(handle) else {
                throw ResourceError.rejected("swap_requires_sound_channels")
            }
            return handle
        }
        let first = step.storage.soundChannels[channels[0]]
        let second = step.storage.soundChannels[channels[1]]
        step.swappedStreamHandles = channels
        step.storage.soundChannels[channels[0]] = second
        step.storage.soundChannels[channels[1]] = first
        if allowLiveSoundSwapHandoff {
            // 0x59d270 swaps the stream player pointers, including
            // the timed controls bound to each player.
            soundSwapRequest = .init(first: channels[0], second: channels[1])
            phase = .waitingForSoundSwap
        } else {
            for channel in channels {
                step.storage.soundChannels[channel]?.volumeControlToken = nil
                step.storage.soundChannels[channel]?.panControlToken = nil
            }
        }
        step.action = "sound_channel_swap_candidate"
    }

    mutating func seekSound(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(1)
        guard entryScope.count == 1,
              let stream = entryScope.first,
              ScriptStorage.isStreamHandle(stream) else {
            throw ResourceError.rejected("sound_seek_requires_stream_scope")
        }
        let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_sound_operand_outside_profile")
        guard let position = value.integer else {
            throw ResourceError.rejected("sound_seek_requires_integer")
        }
        // 0x6b5406 forwards the seek operand to the stream component.
        step.storage.ensureStreamChannel(stream)
        step.storage.soundChannels[stream]?.seekRequest = position
        if allowLiveSoundPositionQuery, let sound = step.storage.soundChannels[stream], sound.playing {
            guard let source = sound.resource, let playbackStep = sound.playbackStartStep else {
                throw ResourceError.rejected("sound_seek_identity_unavailable")
            }
            soundSeekRequest = .init(channel: stream, source: source,
                playbackStep: playbackStep, milliseconds: position)
            phase = .waitingForSoundSeek
            step.action = "sound_live_seek_request_candidate"
        } else {
            step.action = "sound_seek_request_candidate"
        }
    }

    mutating func querySoundPosition(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(0)
        guard allowLiveSoundPositionQuery, entryScope.count == 1,
              let channel = entryScope.first, ScriptStorage.isStreamHandle(channel),
              let sound = step.storage.soundChannels[channel],
              let source = sound.resource, let playbackStep = sound.playbackStartStep else {
            throw ResourceError.rejected("sound_position_observation_unavailable")
        }
        if !sound.playing, sound.naturalCompletionStep == playbackStep {
            step.storage.clearResultBindings()
            try step.storage.resultInteger(0)
            step.action = "sound_position_observed_eof"
            return
        }
        guard sound.playing else { throw ResourceError.rejected("sound_position_observation_unavailable") }
        soundPositionRequest = .init(channel: channel, source: source, playbackStep: playbackStep)
        phase = .waitingForSoundPosition
        step.action = "sound_position_observation_request_candidate"
    }

    mutating func configurePlaybackMode(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(2)
        guard nativeCommandProfile == .title03,
              entryScope.count == 1,
              let handle = entryScope.first,
              ScriptStorage.isStreamHandle(handle) else {
            throw ResourceError.rejected("stream_player_flags_requires_third_title_stream_scope")
        }
        func flagOperand(_ slot: Int) throws -> Int32 {
            let value = try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_stream_player_flag_operand")
            guard let integer = value.integer else {
                throw ResourceError.rejected("stream_player_flag_requires_integer")
            }
            return integer
        }
        try step.storage.setStreamPlayerFlags(handle,
            firstOperand: flagOperand(0), secondOperand: flagOperand(1))
        step.action = "stream_player_flags_candidate"
    }

    mutating func configureSoundFilter(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        if entryScope.count == 1,
           let stream = entryScope.first, ScriptStorage.isStreamHandle(stream) {
            try record.arity(1)
            let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_sound_filter_operand")
            guard case .string(let filter) = value, filter.utf8.count <= 8192 else {
                throw ResourceError.rejected("sound_filter_requires_bounded_string")
            }
            // 0x6b571b forwards the string to the stream filter helper.
            step.storage.ensureStreamChannel(stream)
            let previous = step.storage.soundChannels[stream]
            if let previous {
                let model: StreamVolumeFilterCandidate?
                if filter.isEmpty {
                    model = nil
                } else if let volume = previous.volumeFilterCandidate {
                    model = try? volume.updating(researchFilterText: filter)
                } else if previous.filterRequestKnown && (previous.filterRequest ?? "").isEmpty {
                    model = try? StreamVolumeFilterCandidate(researchFilterText: filter)
                } else {
                    // Restored or unsupported earlier filters do not supply reliable defaults.
                    model = nil
                }
                step.storage.soundChannels[stream]?.volumeFilterCandidate = model
                // A chain is reconstructible only when installed on a known empty channel.
                if !filter.isEmpty, model == nil, previous.filterRequestKnown,
                   (previous.filterRequest ?? "").isEmpty,
                   ((try? StreamFilterChainCandidate(researchFilterText: filter)) != nil ||
                    (try? StreamTimeScaleCandidate.pitch(researchFilterText: filter)) != nil) {
                    step.storage.soundChannels[stream]?.filterChainCandidateText = filter
                } else {
                    step.storage.soundChannels[stream]?.filterChainCandidateText = nil
                }
            }
            if let previous, previous.playing {
                let updated = step.storage.soundChannels[stream]?.volumeFilterCandidate
                let old = previous.volumeFilterCandidate
                let oldChain = previous.filterChainCandidateText
                let clearKnownChain = allowLiveSoundFilterChainHandoff && filter.isEmpty &&
                    previous.filterRequestKnown && oldChain != nil && previous.filterRequest == oldChain
                let oldSupported = previous.filterRequestKnown &&
                    ((previous.filterRequest ?? "").isEmpty || old != nil || clearKnownChain)
                let newSupported = filter.isEmpty || updated != nil
                if allowLiveSoundFilterHandoff, oldSupported, newSupported,
                   let source = previous.resource, let playbackStep = previous.playbackStartStep {
                    if old != updated || clearKnownChain {
                        soundFilterRequest = .init(channel: stream, source: source,
                            playbackStep: playbackStep, previous: old, updated: updated,
                            previousChain: clearKnownChain ? oldChain : nil)
                        phase = .waitingForSoundFilter
                    }
                } else if !filter.isEmpty || !previous.filterRequestKnown ||
                            !(previous.filterRequest ?? "").isEmpty {
                    step.storage.activeStreamFilterApplicationUnverified = true
                }
            }
            step.storage.soundChannels[stream]?.filterRequest = filter
            step.storage.soundChannels[stream]?.filterRequestKnown = true
            step.action = "sound_filter_request_candidate"
            return
        }
        try record.arity(2)
        guard entryScope.count == 1,
              let handle = entryScope.first,
              var image = step.storage.images[handle] else {
            throw ResourceError.rejected("image_filter_requires_image_scope")
        }
        func filterOperand(_ slot: Int) throws -> ScriptValue {
            try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_image_filter_operand")
        }
        guard let index = try filterOperand(0).integer, (0..<32).contains(index),
              case .string(let filter) = try filterOperand(1), filter.utf8.count <= 8192 else {
            throw ResourceError.rejected("image_filter_operand_outside_profile")
        }
        // 0x5aeb58 assigns a filter string to one of 32 slots.
        image.filterOverrides[index] = filter.isEmpty ? nil : filter
        step.storage.images[handle] = image
        step.action = "image_filter_override_candidate"
    }

    mutating func queryVolumeType(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        if nativeCommandProfile == .title03,
           entryScope.count == 1,
           let handle = entryScope.first,
           let image = step.storage.images[handle] {
            try record.arity(0)
            step.storage.clearResultBindings()
            try step.storage.resultInteger(image.nativeVtnValue ?? 2)
            step.action = "image_vtn_query_candidate"
            return
        }
        guard entryScope.count == 1,
              let handle = entryScope.first,
              ScriptStorage.isDirectSoundHandle(handle) else {
            throw ResourceError.rejected("direct_sound_type_query_requires_scope")
        }
        try record.arity(0)
        step.storage.clearResultBindings()
        try step.storage.resultInteger(step.storage.directSoundChannels[handle]?.volumeType ?? 0)
        step.action = "direct_sound_type_query_candidate"
    }

    mutating func queryBarValue(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(0)
        let scope = try step.storage.requireTableScope()
        guard scope.count == 1, let handle = scope.first, let bar = step.storage.bars[handle] else {
            throw ResourceError.rejected("bar_inverse_value_requires_single_scope")
        }
        // 0x6cc138–0x6cc141 subtracts the current target from the maximum.
        step.storage.clearResultBindings()
        try step.storage.resultInteger(bar.maximum &- bar.value)
        step.action = "bar_inverse_value_query_candidate"
    }
}
