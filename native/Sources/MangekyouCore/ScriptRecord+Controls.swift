import Foundation

extension ScriptRecord {
    func buttonCheck(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let action: String
        let scope = try candidate.requireTableScope()
        // The first settings page clears both sides of a radio group before
        // marking the selected side. Queries still need exactly one object.
        let pairedReset = command == "ck" && scope.count == 2 &&
            location.sourceSHA256 == "915835db552e4eb515a12a26a799ebc72737511cb129657191d7efca0a211872" &&
            [259, 263, 271, 283].contains(location.lineNumber)
        guard scope.count == 1 || pairedReset, let handle = scope.first,
              scope.allSatisfy({ candidate.buttons.contains($0) }) else {
            throw ResourceError.rejected("button_ck_requires_button_scope")
        }
        if command == "?ck" {
            try arity(0)
            // 0x6c56d4 tests the byte written by the ck setter.
            guard !candidate.unknownSavedButtonChecks.contains(handle) else {
                throw ResourceError.rejected("saved_button_check_unverified")
            }
            candidate.clearResultBindings()
            try candidate.resultInteger(candidate.buttonCheckVisual[handle, default: 0] == 0 ? 0 : 1)
            action = "button_ck_query_candidate"
            return action
        }
        try arity(1)
        let value = try readOperand(0, in: candidate, rejectingMutation: "mutating_button_ck")
        guard let integer = value.integer, !pairedReset || integer == 0 else {
            throw ResourceError.rejected("button_ck_requires_integer")
        }
        // 0x67c774 stores the low byte and selects a button motion.
        let checkByte = UInt8(truncatingIfNeeded: integer)
        for target in scope {
            candidate.buttonCheckVisual[target] = checkByte
            candidate.unknownSavedButtonChecks.remove(target)
            if checkByte == 0 { candidate.buttonActionSelectionUnknown.remove(target) }
            else { candidate.buttonActionSelectionUnknown.insert(target) }
        }
        action = "button_ck_state_candidate"
        return action
    }

    func updateMIFlag(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let scope = try candidate.requireTableScope()
        guard scope.count == 1, let handle = scope.first,
              candidate.buttons.contains(handle) || candidate.images[handle] != nil else {
            throw ResourceError.rejected("mi_requires_image_or_button_scope")
        }
        if command == "?mi" {
            try arity(0)
            candidate.clearResultBindings()
            let enabled = candidate.images[handle].map { $0.miFlag != 0 } ?? candidate.buttonMI.contains(handle)
            try candidate.resultInteger(enabled ? 1 : 0)
        } else {
            guard fields.count <= 1 else { throw ResourceError.rejected("unsupported_command_arity") }
            let integer: Int32
            if fields.isEmpty {
                integer = 0
            } else {
                let value = try readOperand(0, in: candidate, rejectingMutation: "mutating_mi_operand")
                guard let parsed = value.integer else {
                    throw ResourceError.rejected("mi_requires_integer")
                }
                integer = parsed
            }
            // Both command handlers store the result of an exact comparison with 1.
            if candidate.images[handle] != nil {
                candidate.images[handle]?.miFlag = integer == 1 ? 1 : 0
            } else if integer == 1 { candidate.buttonMI.insert(handle) }
            else { candidate.buttonMI.remove(handle) }
        }
        return candidate.images[handle] != nil ? "image_mi_state_candidate" : "button_mi_state_candidate"
    }

    func configureBar(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(1)
        guard entryScope.count == 1,
              let handle = entryScope.first, var bar = candidate.bars[handle] else {
            throw ResourceError.rejected("bar_setting_requires_single_scope")
        }
        let value = try readOperand(0, in: candidate, rejectingMutation: "mutating_bar_operand")
        guard let integer = value.integer else { throw ResourceError.rejected("bar_setting_requires_integer") }
        if command == "mv" {
            // 0x67ed4c clamps the current value directly and
            // updates geometry without the value-change callback.
            if integer >= 0 {
                bar.maximum = integer
                bar.value = min(bar.value, integer)
                bar.transitionRemaining = min(bar.transitionRemaining, bar.transition)
            }
        } else { bar.transition = integer }
        candidate.bars[handle] = bar
        return command == "mv" ? "bar_maximum_candidate" : "bar_transition_candidate"
    }

    func setVolumeOrValue(_ command: String, to candidate: inout ScriptStorage, listNameLocale: Locale?) throws -> String {
        let scope = try candidate.requireTableScope()
        let action: String
        if command == "vi" {
            guard scope.count == 1, let handle = scope.first, candidate.bars[handle] != nil else {
                throw ResourceError.rejected("bar_inverse_value_requires_single_scope")
            }
        }
        if command == "vtn", scope.count == 1,
           let handle = scope.first, candidate.bars[handle] != nil {
            try arity(1)
            let value = try readOperand(0, in: candidate, rejectingMutation: "mutating_bar_operand")
            guard let integer = value.integer else { throw ResourceError.rejected("bar_volume_type_requires_integer") }
            // 0x6cc25d and 0x6cc26e set the first two children to the same volume group.
            candidate.bars[handle]?.childVolumeType = integer
            action = "bar_child_volume_type_candidate"
            return action
        }
        if command != "pan", scope.count == 1,
           let handle = scope.first, ScriptStorage.isDirectSoundHandle(handle) {
            try arity(1)
            let value = try readOperand(0, in: candidate, rejectingMutation: "mutating_direct_sound_operand")
            guard let integer = value.integer else { throw ResourceError.rejected("direct_sound_requires_integer") }
            if command == "vtn" { candidate.directSoundChannels[handle, default: .init()].volumeType = integer }
            else { candidate.directSoundChannels[handle, default: .init()].volume = integer }
            action = "direct_sound_\(command)_candidate"
            return action
        }
        if command == "v" || command == "vi", scope.count == 1,
           let handle = scope.first, var bar = candidate.bars[handle] {
            guard (1...2).contains(self.fields.count) else { throw ResourceError.rejected("unsupported_command_arity") }
            let value = try readOperand(0, in: candidate, rejectingMutation: "mutating_bar_operand")
            guard let integer = value.integer else { throw ResourceError.rejected("bar_value_requires_integer") }
            var immediate = false
            if self.fields.count == 2 {
                let flag = try readOperand(1, in: candidate, rejectingMutation: "mutating_bar_operand")
                guard let mode = flag.integer else { throw ResourceError.rejected("bar_value_mode_outside_profile") }
                // 0x6cc06f passes (mode == 0) as the animated flag.
                immediate = mode != 0
            }
            // 0x6cc0e2 subtracts the inverse input from +0xb0 before the ordinary setter.
            let requested = command == "vi" ? bar.maximum &- integer : integer
            let next = min(max(requested, 0), bar.maximum)
            // Script-created bars have a null native callback (0x67db99).
            // User strings at +0x74 are separate event data, not that callback.
            if next != bar.value {
                bar.transitionStart = bar.value
                bar.value = next
                if immediate {
                    bar.transitionRemaining = 0
                    bar.transitionStart = next
                } else {
                    bar.transitionRemaining = bar.transition
                }
            }
            // 0x67eb51 clamps remaining time when geometry is refreshed.
            bar.transitionRemaining = min(bar.transitionRemaining, bar.transition)
            candidate.bars[handle] = bar
            action = command == "vi" ? "bar_inverse_value_candidate" : "bar_value_candidate"
            return action
        }
        if command != "pan", scope.count == 1, let handle = scope.first,
           var movie = candidate.movies[handle] {
            try arity(1)
            let value = try readOperand(0, in: candidate, rejectingMutation: "mutating_movie_operand_outside_profile")
            guard let integer = value.integer else { throw ResourceError.rejected("movie_volume_requires_integer") }
            // 0x6b89b2 and 0x6b86a6 store independent Int32 fields.
            if command == "vtn" { movie.volumeTarget = integer }
            else { movie.volume = integer }
            candidate.movies[handle] = movie
            action = "theora_volume_setting_candidate"
            return action
        }
        if command == "v", scope.count == 1, let handle = scope.first,
           candidate.tables[handle] != nil || candidate.lists[handle] != nil {
            guard (1...2).contains(self.fields.count) else {
                throw ResourceError.rejected("unsupported_command_arity")
            }
            func tableOperand(_ slot: Int) throws -> ScriptValue {
                try readOperand(slot, in: candidate, rejectingMutation: "mutating_table_write_operand")
            }
            guard case .string(let name) = try tableOperand(0) else {
                throw ResourceError.rejected("table_write_requires_string_key")
            }
            let value: String
            // The missing operand produces a zero-tagged integer and
            // the table writer converts that integer to decimal text.
            switch self.fields.count == 1 ? ScriptValue.integer(0) : try tableOperand(1) {
            case .string(let string): value = string
            case .integer(let integer): value = String(integer)
            case .object: throw ResourceError.rejected("table_write_object_value_outside_profile")
            }
            if name.isEmpty {
                // The insertion helper at 0x563563 bypasses a nil name.
                action = "table_empty_key_ignored_candidate"
                return action
            }
            if candidate.tables[handle] != nil {
                try candidate.tables[handle]?.setValue(value, for: name)
            } else {
                try candidate.lists[handle]?.setValue(value, for: name, at: self.location, locale: listNameLocale)
            }
            try candidate.validate()
            action = "table_value_write_candidate"
            return action
        }
        if scope == [ScriptStorage.effectHandle], command == "vtn" || command == "v" {
            try arity(1)
            let value = try readOperand(0, in: candidate, rejectingMutation: "mutating_sound_operand_outside_profile")
            guard let integer = value.integer else {
                throw ResourceError.rejected("sound_setting_requires_integer")
            }
            if command == "vtn" {
                candidate.effectVolumeType = integer
                return "effect_volume_type_candidate"
            } else {
                candidate.effectVolume = integer
                return "effect_volume_candidate"
            }
        }
        let timed = command != "vtn" && (2...3).contains(self.fields.count)
        if !timed { try arity(1) }
        let button = scope.count == 1 && command == "vtn"
            ? scope.first.flatMap { candidate.buttonResources[$0] == nil ? nil : $0 } : nil
        let image = scope.count == 1 && command != "pan"
            ? scope.first.flatMap { candidate.images[$0] == nil ? nil : $0 } : nil
        let message = scope.count == 1 && command == "vtn"
            ? scope.first.flatMap { candidate.messages[$0] == nil ? nil : $0 } : nil
        let stream = scope.count == 1 ? scope.first.flatMap { ScriptStorage.isStreamHandle($0) ? $0 : nil } : nil
        guard message != nil || image != nil || button != nil || stream != nil else {
            throw ResourceError.rejected("sound_setting_requires_loaded_channel")
        }
        let value = try readOperand(0, in: candidate, rejectingMutation: "mutating_sound_operand_outside_profile")
        guard let integer = value.integer else {
            throw ResourceError.rejected("sound_setting_requires_integer")
        }
        if let message {
            // 0x6cc228 calls the volume-type setter on the first two components.
            candidate.messages[message]?.volumeType = integer
            action = "message_volume_type_candidate"
            return action
        }
        if let image {
            // 0x6c82ff calls the image volume-type setter at 0x5ae6bc.
            if command == "vtn" {
                candidate.images[image]?.volumeType = integer
                action = "image_volume_type_candidate"
            } else {
                try arity(1)
                // 0x5ad0ac stores volume on the image and its component.
                candidate.images[image]?.volume = integer
                action = "image_volume_candidate"
            }
            return action
        }
        if let button {
            candidate.buttonVolumeType[button] = integer
            action = "button_volume_type_candidate"
            return action
        }
        guard let stream else { throw ResourceError.rejected("sound_setting_requires_loaded_channel") }
        candidate.ensureStreamChannel(stream)
        if command == "vtn" { candidate.soundChannels[stream]?.volumeType = integer }
        else {
            var timing: [Int32] = [0,0]
            for slot in self.fields.indices.dropFirst() {
                let value = try readOperand(slot, in: candidate, rejectingMutation: "mutating_sound_operand_outside_profile")
                guard let ticks = value.integer, ticks >= 0 else {
                    throw ResourceError.rejected("sound_timing_requires_nonnegative_integer")
                }
                timing[slot-1] = ticks
            }
            if command == "pan" {
                // 0x6b5643 forwards position and two timing operands.
                candidate.requestStreamPan(stream, position: integer, duration: timing[0], delay: timing[1])
            } else {
                // 0x5a0848 reapplies the selected type before setting the envelope.
                let appliedType = candidate.soundChannels[stream]?.volumeType ?? 0
                let previous = candidate.soundChannels[stream]
                candidate.soundChannels[stream]?.appliedVolumeType = appliedType
                candidate.soundChannels[stream]?.volume = integer
                candidate.soundChannels[stream]?.volumeDuration = timing[0]
                candidate.soundChannels[stream]?.volumeLastDuration = timing[0]
                candidate.soundChannels[stream]?.volumeDelay = timing[1]
                candidate.soundChannels[stream]?.savedVolumeRampTarget = nil
                // Title 01 can stage a fade on an empty side of the music
                // swap. The prior player step may still be recorded, but a
                // newer immediate setter or a completed control can supply
                // a known level even after the channel resource is cleared.
                let stagedOnEmpty = previous.map { channel in
                    !candidate.unknownStreamFieldsOnRestore && channel.requestedSourceNameKnown &&
                        channel.requestedSourceName == "" && (channel.playbackStartStep == nil ||
                            channel.stoppedStreamVolumeBaseline != nil ||
                            (channel.volume != nil && channel.volumeControlToken == nil &&
                             channel.volumeDuration == 0 && channel.volumeDelay == 0))
                } ?? false
                // The earlier sound script issues a timed setter and play
                // twice before the host takes the first envelope. Music can
                // set the very same level immediately, then request a timed
                // transition. Both starts have an explicit, unclaimed origin.
                let repeated = candidate.isTitle02 && previous?.volumeChangePending == true &&
                    previous?.volumeControlToken == nil && previous?.volume == integer &&
                    previous?.volumeDelay == 0 && timing[1] == 0 &&
                    (previous?.volumeDuration == 0 ||
                     (previous?.stoppedStreamVolumeBaseline != nil && previous?.volumeDuration == timing[0]))
                if let previous, (!previous.playing || repeated), (previous.resource != nil || stagedOnEmpty),
                   timing[0] > 0, (0...ScriptMachine.maximumNativeStreamVolume).contains(integer) {
                    // A stopped stream has no advancing host envelope. Preserve
                    // only a known stable baseline for the first timed setter.
                    let stable = previous.volumeControlToken == nil &&
                        (previous.volumeDuration ?? 0) == 0 && (previous.volumeDelay ?? 0) == 0
                    // Title 01 applies the new file's volume before play.
                    // Its zero setting explicitly leaves that stream stopped.
                    // Keep that muted starting level for the subsequent fade;
                    // never transfer the outgoing player's in-flight ramp.
                    let stagedMute = integer == 0 && timing[1] == 0 && previous.resource != nil &&
                        previous.requestedSourceNameKnown && !candidate.unknownStreamFieldsOnRestore &&
                        location.lineNumber == 109 &&
                        location.sourceSHA256 == "9f2e7bb0a1fe8306773973ba7e38ae3554d3dc4f0832af1191eef3be013a41bc"
                    let baseline = stagedMute ? 0 : previous.stoppedStreamVolumeBaseline ??
                        (stable ? previous.volume ?? 256 : nil)
                    candidate.soundChannels[stream]?.stoppedStreamVolumeBaseline = baseline.flatMap {
                        (0...ScriptMachine.maximumNativeStreamVolume).contains($0) ? $0 : nil
                    }
                    candidate.soundChannels[stream]?.stoppedStreamVolumeDelayFrames = nil
                } else if let previous, !previous.playing, previous.resource != nil,
                   timing[0] == 0, timing[1] > 0, (0...256).contains(integer),
                   let frames = Int32(exactly: Double(timing[1]) * 44.1) {
                    let stable = previous.volumeControlToken == nil &&
                        (previous.volumeDuration ?? 0) == 0 && (previous.volumeDelay ?? 0) == 0
                    candidate.soundChannels[stream]?.stoppedStreamVolumeBaseline =
                        previous.stoppedStreamVolumeBaseline ?? (stable ? previous.volume ?? 256 : nil)
                    candidate.soundChannels[stream]?.stoppedStreamVolumeDelayFrames = frames
                } else {
                    candidate.soundChannels[stream]?.stoppedStreamVolumeBaseline = nil
                    candidate.soundChannels[stream]?.stoppedStreamVolumeDelayFrames = nil
                }
                candidate.soundChannels[stream]?.volumeChangePending = true
                candidate.soundChannels[stream]?.volumeControlToken = nil
            }
        }
        action = "sound_\(command)_candidate"
        return action
    }

    func setMovieSize(to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(2)
        guard entryScope.count == 1,
              let handle = entryScope.first, candidate.movies[handle] != nil else {
            throw ResourceError.rejected("movie_size_requires_movie_scope")
        }
        let sizes = try self.fields.indices.map { slot in
            let value = try readOperand(slot, in: candidate, rejectingMutation: "mutating_movie_operand_outside_profile")
            guard let integer = value.integer else { throw ResourceError.rejected("movie_size_requires_integer") }
            return integer
        }
        // 0x683f94 stores the two size operands.
        candidate.movies[handle]?.size = (sizes[0], sizes[1])
        return "theora_size_candidate"
    }

    func applyPlaybackParameters(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        let action: String
        guard let handle = entryScope.first,
              entryScope.count == 1 else {
            throw ResourceError.rejected("placement_requires_single_scope")
        }
        let imageSpeed = command == "sp" && candidate.images[handle] != nil
        if imageSpeed {
            guard (1...2).contains(self.fields.count) else {
                throw ResourceError.rejected("unsupported_command_arity")
            }
        } else {
            try arity(command == "sp" ? 2 : 3)
        }
        let slots = imageSpeed ? self.fields.indices.prefix(1) : self.fields.indices.prefix(self.fields.count)
        let operands: [Int32] = try slots.map { slot in
            let value = try readOperand(slot, in: candidate, rejectingMutation: "mutating_movie_operand_outside_profile")
            guard let integer = value.integer else { throw ResourceError.rejected("placement_requires_integer") }
            return integer
        }
        if imageSpeed, var image = candidate.images[handle] {
            // 0x6c58df reads only the first slot and calls the
            // animation speed setter at 0x5ae608.
            let speed = min(3000, max(0, operands[0]))
            let independentClock = image.hasIndependentActionClock ||
                (image.hasExtendedContainerMetadata && !image.isTheoraResource && speed != 100)
            if independentClock, image.restoredMotionThreshold == nil,
               let elapsed = image.motionElapsedHundredths(at: candidate.visualTicks) {
                image.motionElapsedBeforeSpeedChange = elapsed
                image.motionStartTick = candidate.visualTicks
            }
            image.hasIndependentActionClock = independentClock
            image.animationSpeed = speed
            candidate.images[handle] = image
            action = "image_animation_speed_candidate"
        } else if command == "sp" {
            guard candidate.buttonResources[handle] != nil else {
                throw ResourceError.rejected("button_scale_requires_loaded_scope")
            }
            candidate.buttonSP[handle] = operands
            action = "button_sp_candidate"
        } else {
            guard var movie = candidate.movies[handle], movie.resource != nil else {
                throw ResourceError.rejected("movie_placement_requires_loaded_scope")
            }
            movie.placement = operands
            candidate.movies[handle] = movie
            action = "theora_placement_candidate"
        }
        return action
    }

    func queryTimerInterval(to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(0)
        guard let handle = entryScope.first,
              entryScope.count == 1,
              let timer = candidate.timers[handle] else {
            throw ResourceError.rejected("timer_interval_query_requires_timer_scope")
        }
        // 0x6ac969 reads the interval set by 0x6ac954.
        candidate.clearResultBindings()
        try candidate.resultInteger(timer.interval)
        return "timer_interval_query_candidate"
    }

    func queryDuration(to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        let action: String
        try arity(0)
        if entryScope.count == 1,
           let stream = entryScope.first, ScriptStorage.isStreamHandle(stream) {
            guard let duration = candidate.soundChannels[stream]?.probedDurationMilliseconds else {
                throw ResourceError.rejected("sound_duration_unavailable")
            }
            candidate.clearResultBindings()
            try candidate.resultInteger(duration)
            action = "sound_probed_duration_query_candidate"
            return action
        }
        guard let handle = entryScope.first,
              entryScope.count == 1,
              let duration = candidate.movies[handle]?.durationTicks else {
            throw ResourceError.rejected("movie_duration_unavailable")
        }
        candidate.clearResultBindings()
        try candidate.resultInteger(duration)
        action = "theora_duration_query_candidate"
        return action
    }

    func queryButtonSP(to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(0)
        guard entryScope.count == 1,
              let handle = entryScope.first,
              candidate.buttons.contains(handle) else {
            throw ResourceError.rejected("button_sp_query_requires_single_button")
        }
        let values = candidate.buttonSP[handle] ?? [0, 0]
        guard values.count == 2 else { throw ResourceError.rejected("button_sp_query_shape") }
        candidate.clearResultBindings()
        try candidate.setConfigResultArray(values.map(ScriptValue.integer), string: false)
        return "button_sp_query_candidate"
    }
}
