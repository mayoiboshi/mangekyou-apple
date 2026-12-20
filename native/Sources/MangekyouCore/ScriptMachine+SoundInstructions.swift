import Foundation

extension ScriptMachine {
    mutating func swapChannels(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(2)
        let operands = try record.fields.indices.map { try ScriptExpression.parse(record.field($0)) }
        let values = try operands.map {
            try $0.readOnly(in: step.storage, rejectingMutation: "mutating_swap_operand")
        }
        if values[0].typeName == values[1].typeName, values[0].typeName != "object" {
            try step.storage.swapScalarBindings(operands[0], operands[1], firstValue: values[0], secondValue: values[1])
            step.action = "scalar_swap_candidate"
            return
        }
        let channels = try values.map { value in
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
        if let sound = step.storage.soundChannels[stream], !sound.playing, sound.pausedSeekSeconds != nil {
            guard let duration = sound.probedDurationMilliseconds, (0..<duration).contains(position) else {
                throw ResourceError.rejected("paused_sound_seek_outside_track")
            }
            step.storage.soundChannels[stream]?.pausedSeekSeconds = Double(position) / 1_000
            step.action = "sound_paused_seek_candidate"
            return
        }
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
        guard entryScope.count == 1,
              let channel = entryScope.first, ScriptStorage.isStreamHandle(channel) else {
            throw ResourceError.rejected("sound_position_observation_unavailable")
        }
        let channelState = step.storage.soundChannels[channel]
        if channelState?.resource == nil {
            // Snow raw 0x2395a0–0x2395c1 returns zero for an empty channel.
            step.storage.clearResultBindings()
            try step.storage.resultInteger(0)
            step.action = "sound_position_empty_channel_candidate"
            return
        }
        guard allowLiveSoundPositionQuery, let sound = channelState,
              let source = sound.resource, let playbackStep = sound.playbackStartStep else {
            throw ResourceError.rejected("sound_position_observation_unavailable")
        }
        if !sound.playing, let seconds = sound.pausedSeekSeconds,
           let position = Int32(exactly: (Double(Float(seconds)) * 1_000).rounded(.toNearestOrEven)) {
            step.storage.clearResultBindings()
            try step.storage.resultInteger(position)
            step.action = "sound_position_paused_candidate"
            return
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
        let record = step.record
        try record.arity(2)
        let scope = try step.storage.requireTableScope()
        guard scope.count == 1, let stream = scope.first, ScriptStorage.isStreamHandle(stream) else {
            throw ResourceError.rejected("sound_pm_requires_single_stream_scope")
        }
        let modes = try record.fields.indices.map { slot -> Bool in
            let value = try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_sound_pm_operand")
            guard let integer = value.integer else {
                throw ResourceError.rejected("sound_pm_requires_integer_operands")
            }
            return integer == 1
        }
        // Snow raw 0x3567da writes two independent flags. The first
        // selects a separate buffer scheduler at 0x1fc9c6.
        guard !modes[0] else { throw ResourceError.rejected("sound_pm_buffer_scheduler_unsupported") }
        step.storage.ensureStreamChannel(stream)
        step.storage.soundChannels[stream]?.pauseWhenSilent = modes[1]
        step.action = "sound_playback_mode_candidate"
    }

    mutating func updateGainRamp(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(3)
        let scope = try step.storage.requireTableScope()
        guard scope.count == 1, let stream = scope.first,
              ScriptStorage.isStreamHandle(stream) else {
            throw ResourceError.rejected("sound_v2_requires_single_stream_scope")
        }
        let values = try (0..<3).map { slot -> Int32 in
            let value = try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_sound_v2_operand")
            guard let integer = value.integer else {
                throw ResourceError.rejected("sound_v2_requires_integer_operands")
            }
            return integer
        }
        // Snow's v2 call uses selector 1, a target scaled to 0...256,
        // and a duration in milliseconds. The native v2 path passes
        // selector 1 to the audio ramp and converts target / 256 and
        // duration / 1000 before calling the player backend.
        guard values[0] == 1 else {
            throw ResourceError.rejected("sound_v2_selector_outside_profile")
        }
        guard (0...256).contains(values[1]), values[2] >= 0 else {
            throw ResourceError.rejected("sound_v2_ramp_outside_profile")
        }
        step.storage.ensureStreamChannel(stream)
        step.storage.soundChannels[stream]?.volume = values[1]
        step.storage.soundChannels[stream]?.volumeDuration = values[2]
        step.storage.soundChannels[stream]?.volumeLastDuration = values[2]
        step.storage.soundChannels[stream]?.volumeDelay = 0
        step.storage.soundChannels[stream]?.savedVolumeRampTarget = nil
        step.storage.soundChannels[stream]?.stoppedStreamVolumeBaseline = nil
        step.storage.soundChannels[stream]?.stoppedStreamVolumeDelayFrames = nil
        step.storage.soundChannels[stream]?.volumeChangePending = true
        step.storage.soundChannels[stream]?.volumeControlToken = nil
        step.action = "sound_v2_lane1_gain_ramp_candidate"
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
              step.storage.images[handle] != nil || step.storage.buttonResources[handle] != nil else {
            throw ResourceError.rejected("image_filter_requires_image_scope")
        }
        func filterOperand(_ slot: Int) throws -> ScriptValue {
            try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_image_filter_operand")
        }
        guard let index = try filterOperand(0).integer, (0..<32).contains(index),
              case .string(let filter) = try filterOperand(1), filter.utf8.count <= 8192 else {
            throw ResourceError.rejected("image_filter_operand_outside_profile")
        }
        func descriptorShape(_ descriptor: String) -> ImageFileLogFilterDescriptorShape {
            let components = descriptor.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            let typeIdentifier = components.first ?? ""
            func numericShape(_ value: String) -> String {
                let bytes = Array(value.utf8)
                if bytes.isEmpty { return "empty" }
                if bytes.allSatisfy({ (48...57).contains($0) }) { return "unsigned_integer" }
                if (bytes.first == 43 || bytes.first == 45),
                   bytes.dropFirst().contains(where: { (48...57).contains($0) }),
                   bytes.dropFirst().allSatisfy({ (48...57).contains($0) }) { return "signed_integer" }
                let unsignedDecimal = value.split(separator: ".", omittingEmptySubsequences: false)
                let signedDecimal = value.first == "+" || value.first == "-"
                    ? String(value.dropFirst()).split(separator: ".", omittingEmptySubsequences: false)
                    : unsignedDecimal
                if signedDecimal.count == 2,
                   signedDecimal.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) {
                    return "decimal"
                }
                return "non_numeric"
            }
            let parameters = Array(components.dropFirst())
            return .init(utf8ByteLength: descriptor.utf8.count,
                parameterCount: parameters.count,
                typeIdentifierSHA256: Data(typeIdentifier.utf8).sha256Hex,
                knownLocalBlurCandidateNameMatch: typeIdentifier == "blur",
                nativeRegistrationNameMatchStatus: "not_tested_no_verified_image_filter_registry_map",
                numericArgumentShapes: parameters.prefix(32).map(numericShape),
                omittedNumericArgumentShapeCount: max(0, parameters.count - 32))
        }
        // Bounded Snow CLI model for indexed image-filter overrides. In the
        // matching PE, 0x5aeb58 is inside FUN_005aeb34's record-release loop;
        // it does not establish the native setter bounds or slot-consumption order.
        if var image = step.storage.images[handle] {
            let previousDescriptor = image.filterOverrides[index]
            image.filterOverrides[index] = filter.isEmpty ? nil : filter
            let activeIndices = image.filterOverrides.keys.sorted()
            let descriptorSHA256 = image.filterOverrides[index].map { Data($0.utf8).sha256Hex }
            let comparedDescriptor = filter.isEmpty ? previousDescriptor : filter
            let matchingDescriptorIndices = comparedDescriptor.map { descriptor in
                image.filterOverrides.compactMap { $0.value == descriptor ? $0.key : nil }.sorted()
            } ?? []
            let clearedAllOverrides = filter.isEmpty && previousDescriptor != nil && image.filterOverrides.isEmpty
            step.storage.images[handle] = image
            if allowImageFileLogCandidate, imageFileLogDiagnosticTrackedHandles.contains(handle) {
                step.imageFileLogFilterTransition = .init(
                    step: executedSteps + 1, sourceLocation: record.location,
                    callerLocations: boundedScriptCallSiteStack(step.storage.frames),
                    callDepth: step.storage.frames.count, objectHandle: handle,
                    bindingGeneration: imageFileLogDiagnosticBindingGenerations[handle] ?? 0,
                    resourceSHA256: image.resource?.rangeSHA256,
                    resourceSourceSHA256: image.resource?.sourceSHA256,
                    index: index,
                    operation: filter.isEmpty ? "clear" : "set",
                    previousDescriptorSHA256: previousDescriptor.map { Data($0.utf8).sha256Hex },
                    descriptorSHA256: descriptorSHA256, activeOverrideIndices: activeIndices,
                    matchingDescriptorIndices: matchingDescriptorIndices,
                    descriptorShape: filter.isEmpty ? nil : descriptorShape(filter),
                    clearedAllOverrides: clearedAllOverrides)
            }
            step.action = "image_filter_override_candidate"
        } else {
            // The loaded buttons in this profile have no filter overrides.
            guard filter.isEmpty else {
                throw ResourceError.rejected("button_filter_override_unsupported")
            }
            step.action = "button_empty_filter_reset_candidate"
        }
    }

    mutating func queryVolumeType(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(0)
        let scope = try step.storage.requireTableScope()
        if scope.count == 1, let stream = scope.first, ScriptStorage.isStreamHandle(stream) {
            step.storage.clearResultBindings()
            try step.storage.resultInteger(step.storage.soundChannels[stream]?.volumeType ?? 0)
            step.action = "sound_volume_type_query_candidate"
            return
        }
        guard scope.count == 1, let handle = scope.first,
              ScriptStorage.isDirectSoundHandle(handle) else {
            throw ResourceError.rejected("direct_sound_type_query_requires_scope")
        }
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
