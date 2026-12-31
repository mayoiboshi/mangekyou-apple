import Foundation

extension ScriptMachine {
    mutating func advanceImage(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(1)
        if nativeCommandProfile == .title03, entryScope.count == 1, let handle = entryScope.first,
           step.storage.messages[handle] != nil {
            try advanceThirdMessageBackground(handle, step: &step)
            return
        }
        guard entryScope.count == 1,
              let handle = entryScope.first,
              var image = step.storage.images[handle] else {
            throw ResourceError.rejected("image_skip_requires_image_scope")
        }
        let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_image_operand_outside_profile")
        guard let ticks = value.integer else {
            throw ResourceError.rejected("image_skip_requires_integer")
        }
        // 0x6c6ab6 dispatches skp to 0x5ab3b4, which ignores nonpositive increments.
        // The real window hide routine calls the skip helper after d
        // (imoscripter_custom.s:1332,1341). Its exit clock is still live.
        let canSkipExit = image.isDialogueWindowAnimation && image.selectedMember == 1
        if ticks > 0, (image.enabled || canSkipExit),
           !image.standaloneVideoIsPaused(in: researchVideoSaveProfiles),
           let elapsed = image.motionElapsedHundredths(at: step.storage.visualTicks) {
            let speed = Int64(image.playbackSpeed ?? 100)
            image.motionElapsedBeforeSpeedChange = min(Int64(Int32.max) * 100, elapsed + Int64(ticks) * speed)
            image.motionStartTick = step.storage.visualTicks
            step.storage.images[handle] = image
        }
        step.action = "image_skip_clock_candidate"
    }

    mutating func setImageSpeed(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        guard nativeCommandProfile == .title03 else {
            throw ResourceError.rejected("wim_outside_title03_profile")
        }
        try record.arity(1)
        guard entryScope.count == 1,
              let handle = entryScope.first,
              var image = step.storage.images[handle] else {
            throw ResourceError.rejected("wim_requires_single_image_scope")
        }
        let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_image_speed_operand")
        guard let integer = value.integer else {
            throw ResourceError.rejected("wim_speed_requires_integer")
        }
        // FUN_00515358 clamps negative inputs to zero and applies
        // nonzero inputs as percent/100. The runtime profile keeps
        // its existing bounded speed range; the native upper bound
        // itself has not been verified.
        let operand = max(0, integer)
        guard operand <= 3_000 else {
            throw ResourceError.rejected("wim_speed_outside_candidate_range")
        }
        let effectiveSpeed = operand == 0 ? 100 : operand
        if effectiveSpeed != (image.animationSpeed ?? 100),
           let elapsed = image.motionElapsedHundredths(at: step.storage.visualTicks) {
            image.motionElapsedBeforeSpeedChange = elapsed
            image.motionStartTick = step.storage.visualTicks
        }
        image.nativeRuntimeActionSpeed = operand
        image.animationSpeed = effectiveSpeed
        image.hasIndependentActionClock = true
        step.storage.images[handle] = image
        step.action = "image_wim_speed_candidate"
    }

    mutating func placeExtended(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        guard (11...12).contains(record.fields.count) else {
            throw ResourceError.rejected("unsupported_command_arity")
        }
        guard entryScope.count == 1,
              let handle = entryScope.first,
              step.storage.images[handle] != nil || step.storage.messages[handle] != nil else {
            throw ResourceError.rejected("extended_placement_requires_image_scope")
        }
        let values = try record.fields.indices.map { slot in
            let value = try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_image_operand_outside_profile")
            guard let integer = value.integer else { throw ResourceError.rejected("image_operand_requires_integer") }
            return integer
        }
        let duration = values[10]
        // 0x6c6251 evaluates an omitted final operand through the nil-value path.
        let loop: Int32 = values.count == 12 ? values[11] : 0
        guard duration >= 0, loop == 0 else {
            throw ResourceError.rejected("extended_placement_timing_outside_profile")
        }
        // 0x6c6284 shares the standard image placement helper.
        let placement = [values[0],values[1],values[9]]
        let transform = ScriptStorage.ImageTransform(depth: values[2],scale: Array(values[3..<6]),rotation: Array(values[6..<9]),loop: loop)
        if var message = step.storage.messages[handle] {
            // Message image forwarding at 0x6b7d63 reaches the
            // shared placement handler. Only immediate placement is modeled.
            guard duration == 0 else {
                throw ResourceError.rejected("timed_message_placement_outside_profile")
            }
            message.placement = placement
            message.transform = transform
            step.storage.messages[handle] = message
            step.action = "message_extended_placement_candidate"
            return
        }
        guard var image = step.storage.images[handle] else {
            throw ResourceError.rejected("extended_placement_requires_image_scope")
        }
        if duration == 0 {
            image.transform = transform
            image.placement = placement
            step.storage.placementTransitions.removeValue(forKey: handle)
        } else {
            guard image.placement != nil else {
                throw ResourceError.rejected("timed_placement_origin_unavailable")
            }
            if let previous = step.storage.placementTransitions[handle], previous.elapsed > 0 {
                // 0x5ac7e4...0x5ac856 returns without restarting when
                // the zero-loop request matches the existing target and duration.
                if previous.matchesUnchangedRequest(destination: placement, duration: duration, transform: transform) {
                    step.action = "image_extended_placement_unchanged_candidate"
                    return
                }
                let thirdTitle = step.storage.configuration?.summary?.source.sourceSHA256
                    == ScriptTable.thirdTitleConfigurationSHA256
                guard thirdTitle, let origin = image.placement,
                      let destination = previous.destinationTransform,
                      let settings = sampledImageTransitionSettings(handle, previous, retargetThirdTitle: true) else {
                    if allowResearchSkipFrameCandidate, let origin = image.placement {
                        let oldTransform = previous.destinationTransform.map { [$0.depth] + $0.scale + $0.rotation + [$0.loop] }
                        researchPlacementConflict = .init(location: record.location, elapsed: previous.elapsed,
                            duration: previous.duration, requestedDuration: duration, origin: origin,
                            previousTarget: previous.destination, requestedTarget: placement,
                            previousTransform: oldTransform,
                            requestedTransform: [transform.depth] + transform.scale + transform.rotation + [transform.loop],
                            motionMode: image.motion?.mode, motionStrength: image.motion?.strength,
                            savedMode: previous.savedMode)
                    }
                    throw ResourceError.rejected("timed_placement_active_transition_unsupported")
                }
                // Title 3's 0x512ec5 copies the sampled values into the new
                // origin, then resets both timing fields. 0x4a399c rounds ties away from zero.
                func sample(_ from: Int32, _ to: Int32) -> Int32 {
                    Int32(previous.sampleAxis(from: from, to: to, mode: settings.mode,
                        strength: settings.strength).rounded(.toNearestOrAwayFromZero))
                }
                let source = image.transform ?? .identity
                image.placement = zip(origin, previous.destination).map { sample($0, $1) }
                let scale = zip(source.scale, destination.scale).map { sample($0, $1) }
                let rotation = zip(source.rotation, destination.rotation).map { sample($0, $1) }
                image.transform = .init(depth: sample(source.depth, destination.depth), scale: scale,
                                        rotation: rotation, loop: source.loop)
            }
            step.storage.placementTransitions[handle] = .init(destination: placement, duration: duration, destinationTransform: transform)
        }
        step.storage.images[handle] = image
        step.action = "image_extended_placement_candidate"
    }

    mutating func placeScaled(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        if entryScope.count == 1,
           let handle = entryScope.first,
           var image = step.storage.images[handle] {
            guard (6...7).contains(record.fields.count) else {
                throw ResourceError.rejected("unsupported_command_arity")
            }
            let values = try record.fields.indices.map { slot -> Int32 in
                let value = try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_image_operand_outside_profile")
                guard let integer = value.integer else { throw ResourceError.rejected("image_operand_requires_integer") }
                return integer
            }
            let duration = values[5], loop: Int32 = values.count == 7 ? values[6] : 0
            guard duration >= 0, loop == 0 else {
                throw ResourceError.rejected("extended_placement_timing_outside_profile")
            }
            // 0x6c5c13 -> 0x5ae718 forwards x/y, priority,
            // x/y scale, duration and loop to 0x5ac7b0.
            let placement = [values[0], values[1], values[2]]
            let transform = ScriptStorage.ImageTransform(depth: 0,
                scale: [values[3], values[4], 100], rotation: [0, 0, 0], loop: loop)
            if duration == 0 {
                image.transform = transform
                image.placement = placement
                step.storage.placementTransitions.removeValue(forKey: handle)
            } else {
                guard image.placement != nil, (step.storage.placementTransitions[handle]?.elapsed ?? 0) == 0 else {
                    throw ResourceError.rejected("timed_placement_origin_unavailable")
                }
                step.storage.placementTransitions[handle] = .init(destination: placement, duration: duration, destinationTransform: transform)
            }
            step.storage.images[handle] = image
            step.action = "image_scaled_placement_candidate"
            return
        }
        try record.arity(1)
        guard entryScope.count == 1,
              let stream = entryScope.first,
              ScriptStorage.isStreamHandle(stream) else {
            throw ResourceError.rejected("sound_playback_requires_stream_scope")
        }
        let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_sound_operand_outside_profile")
        guard let loop = value.integer else {
            throw ResourceError.rejected("sound_playback_loop_requires_integer")
        }
        // 0x59d01e returns without playing when the stream has no payload.
        guard let resource = step.storage.soundChannels[stream]?.resource else {
            step.action = "sound_empty_playback_ignored_candidate"
            return
        }
        // 0x6b5201 clamps negative p2 operands to -1; the
        // 0x5745d0 path sets the play flag without resetting the cursor.
        let alreadyPlaying = step.storage.soundChannels[stream]?.playing == true
        soundPlaybackPreservesPosition = alreadyPlaying
        step.storage.soundChannels[stream]?.loopRequest = max(-1, loop)
        let appliedType = step.storage.soundChannels[stream]?.volumeType ?? 0
        step.storage.soundChannels[stream]?.appliedVolumeType = appliedType
        step.storage.soundChannels[stream]?.playing = true
        if !alreadyPlaying {
            step.storage.soundChannels[stream]?.playbackStartStep = executedSteps + 1
            step.storage.soundChannels[stream]?.naturalCompletionStep = nil
            step.storage.soundChannels[stream]?.volumeControlToken = nil
            step.storage.soundChannels[stream]?.panControlToken = nil
        }
        soundPlaybackChannel = stream
        soundPlaybackRequest = resource
        phase = .waitingForMedia
        step.action = "sound_playback_request_candidate"
    }

    mutating func placeOrPlay(_ step: inout ScriptStep, command: String) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        if command == "p", entryScope.count == 1,
           let handle = entryScope.first, ScriptStorage.isDirectSoundHandle(handle) {
            let direct: ScriptStorage.DirectSoundChannel?
            let resource: ScriptLocation?
            let now: UInt32
            if researchDirectSoundLockRangeCandidateEnabled {
                guard record.fields.isEmpty else {
                    throw ResourceError.rejected("direct_sound_playback_mode_unsupported")
                }
                let channelIndex = ScriptStorage.directSoundIndex(handle)
                guard let donorName = activeLegacyV5DonorSourceName,
                      let donor = saveSources[Data(asciiLower(donorName).utf8)],
                      donor.legacyV5, donor.legacyStateValidated,
                      donor.legacyDirectChannelCount == Int(step.storage.directSoundChannelCount),
                      let channelIndex, channelIndex >= 0,
                      channelIndex < step.storage.directSoundChannelCount else {
                    throw ResourceError.rejected("direct_sound_lock_range_requires_validated_v5_donor")
                }
                direct = step.storage.directSoundChannels[handle]
                resource = direct?.resource
                now = UInt32(truncatingIfNeeded: DispatchTime.now().uptimeNanoseconds / 1_000_000)
                let previous = direct?.lastStartTick ?? 0
                let elapsed = Int32(bitPattern: now &- previous)
                let permitsMinimum = DirectSoundTiming.permitsPlayback(
                    now: now, previous: previous, lockMilliseconds: 0)
                let permitsMaximum = DirectSoundTiming.permitsPlayback(
                    now: now, previous: previous, lockMilliseconds: 60_000)
                let decision = permitsMinimum == permitsMaximum
                    ? (permitsMinimum ? "range_invariant_play" : "range_invariant_cooldown")
                    : "lock_dependent"
                directSoundLockRangeObservations.append(.init(location: record.location,
                    channelIndex: channelIndex, resourcePresent: resource != nil,
                    previousStartTick: previous, currentTick: now, signedElapsedMilliseconds: elapsed,
                    permitsMinimumLock: permitsMinimum, permitsMaximumLock: permitsMaximum,
                    repeatRequest: 0, decision: decision))
                FileHandle.standardError.write(Data(
                    "direct_sound_lock_range_observation source=\(record.location.sourceFile):\(record.location.lineNumber) channel=\(channelIndex) resource_present=\(resource == nil ? 0 : 1) repeat=0 previous_tick=\(previous) now_tick=\(now) signed_elapsed_ms=\(elapsed) permits_min=\(permitsMinimum ? 1 : 0) permits_max=\(permitsMaximum ? 1 : 0) decision=\(decision)\n".utf8))
                guard permitsMinimum == permitsMaximum else {
                    throw ResourceError.rejected("direct_sound_lock_result_depends_on_unknown_value")
                }
                guard permitsMinimum else {
                    step.action = "direct_sound_cooldown_candidate"
                    return
                }
            } else {
                guard let lock = directSoundLockMilliseconds else {
                    throw ResourceError.rejected("direct_sound_playback_unsupported")
                }
                guard record.fields.isEmpty else {
                    throw ResourceError.rejected("direct_sound_playback_mode_unsupported")
                }
                guard let current = step.storage.directSoundChannels[handle], let currentResource = current.resource else {
                    step.action = "direct_sound_empty_playback_ignored_candidate"
                    return
                }
                direct = current
                resource = currentResource
                now = UInt32(truncatingIfNeeded: DispatchTime.now().uptimeNanoseconds / 1_000_000)
                guard DirectSoundTiming.permitsPlayback(
                    now: now, previous: current.lastStartTick, lockMilliseconds: lock) else {
                    step.action = "direct_sound_cooldown_candidate"
                    return
                }
            }
            guard let direct, let resource else {
                step.action = "direct_sound_empty_playback_ignored_candidate"
                return
            }
            let gain = try step.storage.configAudioSlot(direct.volumeType, volume: true)
            let mute = try step.storage.configAudioSlot(direct.volumeType, volume: false)
            guard (0...256).contains(direct.volume), (0...256).contains(gain), (0...1).contains(mute) else {
                throw ResourceError.rejected("direct_sound_gain_outside_profile")
            }
            step.storage.directSoundChannels[handle]?.lastStartTick = now
            step.storage.soundChannels[handle] = .init(playing: true, playbackStartStep: executedSteps + 1,
                volumeType: direct.volumeType, appliedVolumeType: direct.volumeType,
                volume: direct.volume, resource: resource)
            soundPlaybackPreservesPosition = false
            soundPlaybackChannel = handle
            soundPlaybackRequest = resource
            phase = .waitingForMedia
            step.action = "direct_sound_playback_request_candidate"
            return
        }
        if command == "p", entryScope.count == 1,
           let handle = entryScope.first, var bar = step.storage.bars[handle] {
            // The native bar handler reads arguments 1 through 4
            // from the complete split list. If one is missing,
            // TStringList.Get raises; the handler's SEH path marks
            // the command handled and returns without placement.
            // Keep that outcome as a candidate because runtime
            // exception presentation has not been exercised.
            let logLayoutPlacement = isLinkedLogTask && record.fields.count == 3 &&
                record.location.sourceFile == "data8.pack/script/log/layout.s" && record.location.lineNumber == 53 &&
                record.location.sourceSHA256 == "5a8d61c0ac918fb2e2dc6c09c3e0f70f7eac3c03a4d29385192de86036b9e844"
            let omittedModePlacement = record.fields.count == 3 && !logLayoutPlacement
            guard record.fields.count >= 4 || logLayoutPlacement || omittedModePlacement else {
                step.action = "bar_placement_missing_argument_handled_candidate"
                return
            }
            let values = try record.fields.prefix(4).indices.map { slot -> Int32 in
                let value = try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_bar_operand")
                guard let integer = value.integer else { throw ResourceError.rejected("bar_placement_requires_integer") }
                return integer
            }
            guard values.count == 3 || values[3] == 0 else { throw ResourceError.rejected("bar_animated_placement_unsupported") }
            if logLayoutPlacement {
                // Use the declared point for the Apple host's log track. The native handler above reads a fourth field.
                bar.dialogueLogPlacement = values
            } else {
                // The fixed handler's fourth field is FUN_0067eddc's
                // placement mode; mode zero writes these first three
                // operands as the absolute x/y/z position. The shipped
                // soundmode layout omits that mode, so default it to
                // zero for the Mac candidate and retain the divergence.
                bar.setImmediatePlacement(Array(values.prefix(3)))
            }
            step.storage.bars[handle] = bar
            step.action = logLayoutPlacement ? "dialogue_log_scrollbar_host_placement" :
                (omittedModePlacement ? "bar_placement_default_mode_zero_candidate" : "bar_placement_candidate")
            return
        }
        if command == "p", entryScope == [ScriptStorage.systemHandle] {
            try record.arity(1)
            let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_system_play_mode")
            guard let mode = value.integer, (0...5).contains(mode) else {
                throw ResourceError.rejected("system_play_mode_outside_profile")
            }
            // 0x6b2369 dispatches 0 through 5 to the mode setters.
            if step.storage.selectsPrimaryScriptSource, step.storage.linkedPrimaryPlayMode != nil {
                step.storage.linkedPrimaryPlayMode = mode
            } else {
                step.storage.systemPlayMode = mode
            }
            if allowResearchSkipFrameCandidate {
                // Mode zero invokes the native reset helper. Other
                // setters write only the mode byte, so the last
                // sampled engine flag remains until a later frame.
                if mode == 0 { step.storage.researchSystemSkip = false }
            }
            step.action = "system_play_mode_write_candidate"
            return
        }
        if command == "p", entryScope == [ScriptStorage.cameraHandle] {
            guard (10...11).contains(record.fields.count) else {
                throw ResourceError.rejected("unsupported_command_arity")
            }
            // Third EXE FUN_0054933c reads native p operands 1...10. Operand 10 feeds
            // the nested easing duration (+0x08); the dispatcher does not read slot 11.
            // FUN_0051e92c converts operands 1...9 into ordered float targets; semantic
            // axis names and per-tick matrix interpolation remain unassigned.
            let values = try (0..<10).map { slot in
                let value = try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_camera_operand")
                guard let integer = value.integer else {
                    throw ResourceError.rejected("camera_placement_requires_integer")
                }
                return integer
            }
            let motion = step.storage.cameraMotion ?? (mode: 1, strength: 100)
            let nativeOperands = Array(values[0..<9])
            let targetComponents = try ScriptStorage.title03CameraTargetComponents(operands: nativeOperands)
            let easingMode = ScriptStorage.title03CameraEasingMode(rawMode: motion.mode)
            let easingStrength = ScriptStorage.title03CameraEasingStrength(rawStrength: motion.strength)
            step.storage.cameraPlacementRequest = .init(location: record.location,
                nativeOperands: nativeOperands,
                duration: values[9],
                easingMode: easingMode,
                easingStrengthPercent: motion.strength,
                easingStrength: easingStrength,
                targetComponents: targetComponents)
            try step.storage.cameraEasingState.setRequest(duration: values[9],
                selector: easingMode, strength: easingStrength, target: targetComponents)
            step.action = "camera_placement_request_candidate"
            return
        }
        if command == "p", entryScope.count == 1,
           let stream = entryScope.first, ScriptStorage.isStreamHandle(stream) {
            guard record.fields.count <= 1 else { throw ResourceError.rejected("unsupported_command_arity") }
            let loop: Int32
            if record.fields.isEmpty {
                // 0x69bb17–0x69bb28 gives the missing expression a zero integer result.
                loop = 0
            } else {
                let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_sound_operand_outside_profile")
                guard let integer = value.integer else {
                    throw ResourceError.rejected("sound_playback_loop_requires_integer")
                }
                loop = integer
            }
            guard let resource = step.storage.soundChannels[stream]?.resource else {
                step.action = "sound_empty_playback_ignored_candidate"
                return
            }
            // 0x6b51aa tests for exactly one, and 0x573648
            // translates that flag to the indefinite loop count.
            step.storage.soundChannels[stream]?.loopRequest = loop == 1 ? -1 : 0
            soundPlaybackPreservesPosition = false
            let appliedType = step.storage.soundChannels[stream]?.volumeType ?? 0
            step.storage.soundChannels[stream]?.appliedVolumeType = appliedType
            step.storage.soundChannels[stream]?.playing = true
            step.storage.soundChannels[stream]?.playbackStartStep = executedSteps + 1
            step.storage.soundChannels[stream]?.naturalCompletionStep = nil
            step.storage.soundChannels[stream]?.volumeControlToken = nil
            step.storage.soundChannels[stream]?.panControlToken = nil
            soundPlaybackChannel = stream
            soundPlaybackRequest = resource
            phase = .waitingForMedia
            step.action = "sound_playback_request_candidate"
            return
        }
        if command == "p", let handle = entryScope.first,
           entryScope.count == 1, let movie = step.storage.movies[handle] {
            try record.arity(0)
            guard movie.enabled, let resource = movie.resource, let placement = movie.placement, let size = movie.size else {
                throw ResourceError.rejected("movie_playback_requires_prepared_movie")
            }
            // The movie audio callback multiplies by the selected
            // configuration volume, unless that slot is muted.
            let effectiveVolume = try step.storage.effectiveMovieVolume(movie)
            moviePlaybackRequest = MoviePlaybackRequest(resource: resource, placement: placement, size: size, volume: effectiveVolume, handle: handle)
            phase = .waitingForMedia
            step.action = "theora_playback_request_candidate"
            return
        }
        guard let handle = entryScope.first,
              entryScope.count == 1,
              step.storage.images[handle] != nil || step.storage.messages[handle] != nil ||
                (command == "p" && step.storage.buttons.contains(handle)) else {
            throw ResourceError.rejected("placement_or_member_requires_loaded_scope")
        }
        if command == "m", var message = step.storage.messages[handle] {
            try record.arity(1)
            let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_image_operand_outside_profile")
            let motionNames = message.background.flatMap { imageMotionNames?($0) }
            let index: Int32
            if case .string(let name) = value, let motionNames {
                index = motionIndex(name, in: motionNames)
            } else if let integer = value.integer {
                index = integer
            } else {
                throw ResourceError.rejected("message_member_outside_profile")
            }
            // 0x6b7d63 forwards to the image member dispatcher.
            if index == -1 || (index == 0 && message.backgroundMemberCount == 0) {
                step.action = "message_empty_member_ignored_candidate"
            } else {
                guard index >= 0, Int(index) < (motionNames?.count ?? message.backgroundMemberCount) else {
                    throw ResourceError.rejected("message_member_outside_profile")
                }
                let rowFlags = message.background.flatMap { imageLayerFlags?($0, index) }
                message.selectNativeBackgroundMotion(index, at: step.storage.visualTicks, rowFlags: rowFlags)
                step.storage.messages[handle] = message
                step.action = "message_background_member_selection_candidate"
            }
            return
        }
        let hasDuration = command == "p" && record.fields.count == 4
        if !hasDuration && !(command == "m" && record.fields.count == 2) {
            try record.arity(command == "p" ? 3 : 1)
        }
        let motionNames = step.storage.images[handle]?.resource.flatMap { imageMotionNames?($0) }
        let operands: [Int32] = try record.fields.indices.map { slot in
            let value = try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_image_operand_outside_profile")
            if command == "m", slot == 0, case .string(let name) = value {
                // The named selector resolves through the member table before selecting.
                if let motionNames {
                    return motionIndex(name, in: motionNames)
                }
                guard let resource = step.storage.images[handle]?.resource else { return 0 }
                if step.storage.configuration?.summary?.source.sourceSHA256 == ScriptTable.thirdTitleConfigurationSHA256,
                   resource.sourceFile.lowercased().hasSuffix(".png"),
                   resource.byteOffset == 0, resource.rangeSHA256 == resource.sourceSHA256,
                   let directory = step.repository?.directory {
                    let data = try directory.read(resource.sourceFile, limit: 16 * 1024 * 1024)
                    // 0x4d8f59 treats both PNG and DPNG as raster input. The name
                    // lookup (0x4f2670) returns -1 without a matching motion, and
                    // the selector (0x4f1684) leaves the image unchanged.
                    if data.count == resource.byteLength, data.sha256Hex == resource.sourceSHA256,
                       ["PNG", "DPNG"].contains(InventoryScanner.signature(data)) {
                        return -1
                    }
                }
                step.resourceLocation = resource
                step.resourceRequestPath = step.storage.images[handle]?.resourceName
                throw ResourceError.rejected("named_image_member_metadata_required")
            }
            guard let integer = value.integer else { throw ResourceError.rejected("image_operand_requires_integer") }
            return integer
        }
        if command == "p" {
            let duration = hasDuration ? operands[3] : 0
            guard duration >= 0 else {
                throw ResourceError.rejected("negative_placement_duration_outside_profile")
            }
            if step.storage.messages[handle] != nil {
                // 0x6b7d63 forwards to the image position handler at 0x6c5942.
                guard duration == 0 else {
                    throw ResourceError.rejected("timed_message_placement_outside_profile")
                }
                step.storage.messages[handle]?.placement = Array(operands.prefix(3))
                step.storage.messages[handle]?.transform = .init(depth: 0, scale: [100, 100, 100],
                                                              rotation: [0, 0, 0], loop: 0)
                step.action = "message_placement_candidate"
                return
            }
            if duration > 0 {
                guard (step.storage.images[handle]?.placement ?? step.storage.messages[handle]?.placement ?? step.storage.buttonPlacement[handle]) != nil,
                      (step.storage.placementTransitions[handle]?.elapsed ?? 0) == 0 else {
                    throw ResourceError.rejected("timed_placement_origin_unavailable")
                }
                // 0x5ac85f stores the target separately from the current position.
                let transform = step.storage.images[handle] == nil ? nil : ScriptStorage.ImageTransform(
                    depth: 0, scale: [100, 100, 100], rotation: [0, 0, 0], loop: 0)
                step.storage.placementTransitions[handle] = .init(destination: Array(operands.prefix(3)),
                    duration: duration, destinationTransform: transform)
                step.action = "timed_placement_request_candidate"
                return
            }
            step.storage.placementTransitions.removeValue(forKey: handle)
        }
        if step.storage.buttons.contains(handle) {
            step.storage.buttonPlacement[handle] = Array(operands.prefix(3))
            step.action = "button_placement_candidate"
            return
        }
        guard var image = step.storage.images[handle] else {
            throw ResourceError.rejected("placement_requires_image_scope")
        }
        if command == "p" {
            image.placement = Array(operands.prefix(3))
            image.transform = .init(depth: 0, scale: [100, 100, 100], rotation: [0, 0, 0], loop: 0)
            step.action = "image_placement_candidate"
        } else {
            guard operands[0] == -1 || (image.resource == nil && operands[0] == 0) ||
                (operands[0] >= 0 && Int(operands[0]) < (motionNames?.count ?? image.memberCount)) else {
                throw ResourceError.rejected("image_member_not_loaded")
            }
            if operands[0] == -1 {
                step.action = "image_member_missing_ignored_candidate"
            } else if image.resource == nil {
                // 0x57e860 bypasses selection when the member count is zero.
                step.action = "image_empty_member_ignored_candidate"
            } else {
                // 0x6c7b30 forces a restart when the second operand is zero.
                // The original evaluator returns zero for a missing operand (0x69bb17).
                let restart = operands.count == 1 || operands[1] == 0
                if restart || image.selectedMember != operands[0] {
                    if let resource = image.resource {
                        image.selectNativeMotion(operands[0], at: step.storage.visualTicks,
                            rowFlags: imageLayerFlags?(resource, operands[0]))
                    } else {
                        image.selectedMember = operands[0]
                        image.motionStartTick = step.storage.visualTicks
                        image.motionElapsedBeforeSpeedChange = 0
                        image.restoredMotionRemainder = 0
                        image.layerClockRemainder = 0
                    }
                }
                image.selectedMember = operands[0]
                step.action = "image_member_selection_candidate"
            }
        }
        step.storage.images[handle] = image
    }

    mutating func updateGenerator(_ step: inout ScriptStep, command: String) throws {
        let scope = try step.storage.requireTableScope()
        let record = step.record
        // The save dispatcher routes g and ?g to the same branch at 0x6b419c.
        if command == "g", scope.count == 1, let handle = scope.first,
           handle == ScriptStorage.cameraHandle || step.storage.images[handle] != nil {
            try record.arity(10)
            let camera = handle == ScriptStorage.cameraHandle
            // The image dispatcher reads fields 1...9 and reuses field 9
            // for active. FUN_0054933c's camera g branch reads fields 1...10
            // and takes the exact-equals-one active flag from field 10.
            let fieldCount = camera ? 10 : 9
            let values = try (0..<fieldCount).map { slot in
                let value = try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_camera_operand")
                guard let integer = value.integer else {
                    throw ResourceError.rejected("camera_generator_requires_integer")
                }
                return integer
            }
            let arguments = Array(values[1..<9])
            var request = try ScriptStorage.GeneratorRequest.title03Candidate(
                index: values[0], arguments: arguments,
                activeOperand: camera ? values[9] : nil)
            if request.arguments.first == 0 {
                request.nativeOutputValues = [0, 0, 0]
            } else if request.arguments.first == 1 {
                let table = step.storage.tGeneratorRandomTable()
                if let updated = LegacyV5GeneratorStateCandidate.updatingTGeneratorOutputValues(
                    request, randomTable: table) {
                    request = updated
                }
            }
            let index = request.index
            if camera {
                step.storage.cameraGeneratorRequests[index] = request
                step.action = "camera_generator_request_candidate"
            } else {
                step.storage.images[handle]?.generatorRequests[index] = request
                step.action = "image_generator_request_candidate"
            }
            return
        }
        try record.arity(1)
        guard scope == [ScriptStorage.saveDataHandle] else {
            throw ResourceError.rejected("save_data_scope_required")
        }
        let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_save_operand_outside_profile")
        guard case .string(let name) = value else {
            throw ResourceError.rejected("save_name_requires_string")
        }
        let present = try step.storage.containsSessionSave(name)
        step.storage.clearResultBindings()
        try step.storage.resultInteger(present ? 1 : 0)
        step.action = "session_save_presence_candidate"
    }
}
