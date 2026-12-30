import Foundation

extension ScriptMachine {
    mutating func queryLabelRead(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        defer { recordResearchLabelRead(record: record, outcome: step.labelHistoryReadOutcome) }
        try record.arity(0)
        guard entryScope == [ScriptStorage.lineLogHandle] else {
            throw ResourceError.rejected("read_status_query_requires_line_log_scope")
        }
        if currentStoryDialogueWasRead {
            if researchLabelLogLineageEnabled {
                step.researchLineLogLineageEvents.append(.init(step: executedSteps + 1,
                    kind: "observed_dialogue_history_query", location: record.location,
                    callDepth: step.storage.frames.count,
                    frames: researchLineLogFrames(from: labelHistoryProbe.frames),
                    returnedValue: 1, valueSource: "in_session_dialogue_history"))
            }
            step.storage.clearResultBindings()
            try step.storage.resultInteger(1)
            step.labelHistoryReadOutcome = 1
            step.action = "label_read_status_observed_macos_dialogue"
            return
        }
        // Returning unread for a missing local candidate key is an inferred
        // compatibility path; native key and reader-frame mapping remain unverified.
        let probe = labelHistoryProbe
        let selected = labelReadFrame(in: probe)
        var lineageEventIndex: Int?
        if researchLabelLogLineageEnabled {
            let keySHA256 = selected?.keyWithMarkerSHA256
            let origin = researchLineLogValueOrigin(keySHA256: keySHA256, value: selected?.candidateStoredLine)
            lineageEventIndex = step.researchLineLogLineageEvents.count
            step.researchLineLogLineageEvents.append(.init(step: executedSteps + 1,
                kind: "label_read_query", location: record.location,
                callDepth: step.storage.frames.count,
                frames: researchLineLogFrames(from: probe.frames),
                normalizedKeySHA256: keySHA256,
                withMarkerKeySHA256: selected?.keyWithMarkerSHA256,
                withoutMarkerKeySHA256: selected?.keyWithoutMarkerSHA256,
                previousValue: selected?.candidateStoredLine,
                withMarkerValue: selected?.candidateStoredLine,
                withoutMarkerValue: selected?.candidateStoredLineWithoutMarker,
                relativeLine: selected?.relativeLine,
                candidateReadStatus: selected?.candidateReadStatus,
                valueSource: origin.source, sourceWriteStep: origin.step, sourceWriteEpoch: origin.epoch))
        }
        if probe.frames.count == step.storage.frames.count,
           let selected, selected.uniqueLabel, selected.logicalPathAvailable,
           selected.relativeLine.map({ $0 >= 0 }) == true,
           selected.keyMatchWithMarker == false, selected.keyMatchWithoutMarker == false,
           selected.candidateReadStatus == 0 {
            step.storage.clearResultBindings()
            try step.storage.resultInteger(0)
            step.labelHistoryReadOutcome = 0
            if let lineageEventIndex { step.researchLineLogLineageEvents[lineageEventIndex].returnedValue = 0 }
            step.action = "label_read_status_missing_key_candidate"
            return
        }
        // Present-key comparison remains opt-in because the native mapping
        // and row comparison have not been resolved for this executable.
        guard allowLabelHistoryCandidate else {
            throw ResourceError.rejected("label_read_status_unsupported")
        }
        guard probe.frames.count == step.storage.frames.count,
              let selected, selected.uniqueLabel, selected.logicalPathAvailable,
              let observed = selected.candidateReadStatus else {
            throw ResourceError.rejected("label_read_status_context_unsupported")
        }
        step.storage.clearResultBindings()
        try step.storage.resultInteger(observed)
        step.labelHistoryReadOutcome = observed
        if let lineageEventIndex { step.researchLineLogLineageEvents[lineageEventIndex].returnedValue = observed }
        if observed == 0 && allowResearchSkipFrameCandidate { step.unreadLabelProbe = probe }
        step.action = "label_read_status_context_candidate"
    }

    mutating func queryMovieDecoder(_ step: inout ScriptStep) throws {
        // The second-title movie helper tests cfg.?md before the load call.
        // Use the installed configuration; missing data is not a skip request.
        try step.record.arity(0)
        guard try step.storage.requireTableScope() == [ScriptStorage.configHandle],
              let raw = try step.storage.configuration?.value(for: "MovieDecoder"),
              let decoder = ScriptExpression.integerTextCache(raw), (0...2).contains(decoder) else {
            throw ResourceError.rejected("movie_decoder_query_outside_profile")
        }
        step.storage.clearResultBindings()
        try step.storage.resultInteger(decoder)
        step.action = "config_movie_decoder_query_candidate"
    }

    mutating func queryAutoPlay(_ step: inout ScriptStep, command: String) throws {
        let record = step.record
        try record.arity(0)
        let scope = try step.storage.requireTableScope()
        let value: Int32
        if command == "?mcw", scope == [ScriptStorage.configHandle] {
            // 0x6c3234 reads the field populated by AutoPlayClickTime at 0x50025f.
            let configured = try step.storage.configuration?.value(for: "AutoPlayClickTime")
            let override = step.storage.configMessageOverrides["AutoPlayClickTime"]
            value = override ?? configured.flatMap(ScriptExpression.integerTextCache) ?? 1500
            step.action = override == nil ? "config_autoplay_click_time_candidate" : "config_autoplay_click_time_override_candidate"
        } else if command == "?ap", scope == [ScriptStorage.systemHandle] {
            // 0x6b2508 reads the integer written by sys ap.
            value = step.storage.systemAutoPlayValue
            step.action = "system_autoplay_value_query_candidate"
        } else {
            throw ResourceError.rejected("autoplay_query_scope_outside_profile")
        }
        step.storage.clearResultBindings()
        try step.storage.resultInteger(value)
    }

    mutating func configureVoice(_ step: inout ScriptStep, command: String) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        let writesActorSetting = command == "cvv" || command == "cvm"
        try record.arity(writesActorSetting ? 2 : 1)
        guard entryScope == [ScriptStorage.configHandle],
              var activeRepository = step.repository else {
            throw ResourceError.rejected("voice_actor_query_requires_config_catalog")
        }
        defer { step.repository = activeRepository }
        let name = asciiLower(try step.callLabel())
        if step.storage.voiceActorAliases == nil {
            let (reference, data): (ScriptModuleReference, Data)
            do {
                (reference, data) = try activeRepository.readResource("system/voice/voicedata.txt")
            } catch ResourceError.rejected(let reason) where step.storage.isTitle02 && reason == "module_not_in_catalog" {
                // title-02 ships the same CP932 act[] alias table as system/voice/voicedata.dat.
                (reference, data) = try activeRepository.readResource("system/voice/voicedata.dat")
            }
            let source = try ScriptSource(data: data, relativePath: reference.sourceFile)
            var aliases = Array(repeating: [String](), count: 64)
            for line in source.string(0..<source.scalars.count).components(separatedBy: .newlines) {
                guard line.hasPrefix("act[") else { continue }
                let fields = line.dropFirst(4).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard fields.count == 2, fields[0].last == "]",
                      let index = Int(fields[0].dropLast()), aliases.indices.contains(index) else {
                    throw ResourceError.rejected("voice_actor_alias_row_outside_profile")
                }
                aliases[index] = fields[1].split(separator: ",").map { asciiLower(String($0)) }
            }
            if let expected = step.storage.researchExpectedActorAliasSHA256,
               try JSONEncoder().encode(aliases).sha256Hex != expected {
                throw ResourceError.rejected("research_config_overlay_actor_identity_mismatch")
            }
            step.storage.voiceActorAliases = aliases
            step.resourceLocation = source.location(0..<data.count, line: 1)
        }
        // 0x6c1c8c scans 64 actor slots, returning the first
        // matching alias or wildcard and -1 if neither exists.
        let index = step.storage.voiceActorAliases?.firstIndex {
            $0.contains { $0 == "*" || Data($0.utf8) == Data(name.utf8) }
        }
        if command == "?cv" {
            step.storage.clearResultBindings()
            try step.storage.resultInteger(Int32(index ?? -1))
            step.action = "voice_actor_index_candidate"
        } else {
            guard let index else { throw ResourceError.rejected("voice_actor_setting_alias_missing") }
            // Original cfg dispatch 0x6c2486/0x6c25b1 writes the
            // same actor slots queried at 0x6c2525/0x6c2640.
            let volume = command == "cvv" || command == "?cvv"
            let slot = Int32(index)
            if writesActorSetting {
                let value = try record.readOperand(1, in: step.storage, rejectingMutation: "mutating_config_operand_outside_profile")
                guard let integer = value.integer else {
                    throw ResourceError.rejected("config_operand_requires_integer")
                }
                if volume { step.storage.actorVolumeOverrides[slot] = integer }
                else { step.storage.actorMuteOverrides[slot] = integer }
                step.action = "config_actor_setting_write_candidate"
            } else {
                let override = volume ? step.storage.actorVolumeOverrides[slot] : step.storage.actorMuteOverrides[slot]
                let key = volume ? "ActorVolume" : "ActorMute"
                let configured = try step.storage.configuration?.value(for: "\(key)[\(index)]")
                // Constructor 0x502de4 initializes volume to 256
                // and mute to zero for each actor slot.
                let value = override ?? configured.flatMap(ScriptExpression.integerTextCache) ?? (volume ? 256 : 0)
                step.storage.clearResultBindings()
                try step.storage.resultInteger(value)
                step.action = "config_actor_setting_query_candidate"
            }
        }
    }

    mutating func queryLaunchParameters(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(0)
        guard entryScope == [ScriptStorage.miscHandle] else {
            throw ResourceError.rejected("process_parameters_require_misc_scope")
        }
        // 0x6c4565 reports guest launch arguments. This session
        // supplies none. Host tool flags belong to the runner.
        step.storage.clearResultBindings()
        try step.storage.resultInteger(0)
        try step.storage.resultString("")

        step.action = "guest_launch_parameters_empty_candidate"
    }

    mutating func releaseArgument(_ step: inout ScriptStep, command: String) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        guard entryScope == [ScriptStorage.systemHandle] else {
            throw ResourceError.rejected("system_release_argument_requires_system_scope")
        }
        if command == "sr" {
            try record.arity(1)
            // 0x6b32a8 evaluates the string and writes receiver +0x18.
            step.storage.systemReleaseArgument = try step.callLabel()
            step.action = "system_release_argument_set_candidate"
        } else {
            try record.arity(0)
            // 0x6b2650 resets results and copies receiver +0x18 to ResultStr[0].
            step.storage.clearResultBindings()
            try step.storage.resultString(step.storage.systemReleaseArgument)
            step.action = "system_release_argument_query_candidate"
        }
    }

    mutating func queryReader(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        guard record.fields.count <= 1 else { throw ResourceError.rejected("unsupported_command_arity") }
        guard entryScope == [ScriptStorage.systemHandle] else {
            throw ResourceError.rejected("reader_query_requires_system_scope")
        }
        if record.fields.isEmpty {
            // 0x6b2821 reads the active reader rather than a caller frame.
            let source = program.document.source.relativePath
            let parts = source.split(separator: "/", maxSplits: 1)
            let logical = parts.count == 2 && parts[0].hasSuffix(".pack") ? String(parts[1]) : source
            step.storage.clearResultBindings()
            try step.storage.setConfigResultArray([.string(logical),
                .string(step.storage.frames.last?.entryLabel ?? "")], string: true)
            step.action = "active_reader_identity_candidate"
            return
        }
        let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_reader_depth_operand")
        guard let requestedDepth = value.integer, requestedDepth > 0 else {
            throw ResourceError.rejected("reader_query_depth_outside_profile")
        }
        let depth = Int(requestedDepth)
        let callerIndex = step.storage.frames.count - 1 - depth
        guard callerIndex >= 0,
              let caller = step.storage.frames[callerIndex+1].returnProgram,
              let index = step.storage.frames[callerIndex+1].returnIndex,
              index > 0, index <= caller.document.records.count else {
            throw ResourceError.rejected("reader_query_depth_outside_profile")
        }
        // 0x6b2798 selects the saved reader by subtracting the requested depth.
        let source = caller.document.records[index-1].location.sourceFile
        let parts = source.split(separator: "/", maxSplits: 1)
        let logical = parts.count == 2 && parts[0].hasSuffix(".pack") ? String(parts[1]) : source
        step.storage.clearResultBindings()
        let callerLabel = step.storage.frames[callerIndex].entryLabel ?? ""
        try step.storage.setConfigResultArray([.string(logical), .string(callerLabel)], string: true)
        step.action = "caller_reader_identity_candidate"
    }

    mutating func queryGameSize(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(0)
        guard entryScope == [ScriptStorage.systemHandle] else {
            throw ResourceError.rejected("game_size_requires_system_scope")
        }
        let dimensions = try [("AspectWidth", Int32(1280)), ("AspectHeight", Int32(720))].map { key, fallback in
            guard let raw = try step.storage.configuration?.value(for: key) else { return fallback }
            guard let value = ScriptExpression.integerTextCache(raw), (1...8192).contains(value) else {
                throw ResourceError.rejected("game_size_configuration_outside_profile")
            }
            return value
        }
        // 0x6b26a9 writes the two logical canvas dimensions to ResultInt.
        step.storage.clearResultBindings()
        try step.storage.setConfigResultArray(dimensions.map(ScriptValue.integer), string: false)
        step.action = "logical_game_size_query_candidate"
    }

    mutating func setNameSlot(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        guard entryScope == [ScriptStorage.systemHandle] else {
            throw ResourceError.rejected("system_name_slots_require_system_scope")
        }
        try record.arity(2)
        let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_system_name_slot_operand")
        guard let slot = value.integer else { throw ResourceError.rejected("system_name_slot_requires_integer") }
        let name = try step.callLabel(1)
        // 0x6b2e9a ignores out-of-range indexes after evaluating both operands.
        if step.storage.systemNameSlots.indices.contains(Int(slot)) {
            step.storage.systemNameSlots[Int(slot)] = name
        }
        step.action = "system_name_slot_set_candidate"
    }

    mutating func setThumbnailPriority(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        guard entryScope == [ScriptStorage.systemHandle],
              (1...2).contains(record.fields.count) else {
            throw ResourceError.rejected("thumbnail_priority_scope_or_arity")
        }
        let values: [Int32] = try record.fields.indices.map { slot in
            let value = try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_thumbnail_priority_operand")
            guard let integer = value.integer else {
                throw ResourceError.rejected("thumbnail_priority_requires_integer")
            }
            return integer
        }
        // 0x6b39d8 writes both slots, evaluating an omitted second slot as zero.
        step.storage.thumbnailPriorities = (values[0], values.count == 2 ? values[1] : 0)
        step.action = "system_thumbnail_priority_candidate"
    }

    mutating func clearThumbnailFilter(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        guard entryScope == [ScriptStorage.systemHandle] else {
            throw ResourceError.rejected("thumbnail_filter_requires_system_scope")
        }
        try record.arity(1)
        // Mode zero takes neither filtered-capture branch at 0x6ae5ad.
        guard try record.field(0) == "0" else {
            throw ResourceError.rejected("thumbnail_filter_mode_unsupported")
        }
        step.action = "system_thumbnail_filter_clear_candidate"
    }

    mutating func queryEngineVersion(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(0)
        guard entryScope == [ScriptStorage.systemHandle] else {
            throw ResourceError.rejected("engine_version_query_requires_system_scope")
        }
        // 0x6b3d84 passes the fixed UTF-16 "392" to the integer converter.
        step.storage.clearResultBindings()
        try step.storage.resultInteger(392)
        step.action = "engine_version_query_candidate"
    }

    mutating func queryFrameTime(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(0)
        guard entryScope == [ScriptStorage.systemHandle],
              let elapsed = callbackElapsedTicks else {
            throw ResourceError.rejected("frame_time_query_requires_event_clock")
        }
        // 0x6b29a2 reads the current engine frame delta.
        step.storage.clearResultBindings()
        try step.storage.resultInteger(elapsed)
        step.action = "system_frame_time_query_candidate"
    }

    mutating func querySkip(_ step: inout ScriptStep, command: String) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(0)
        guard entryScope == [ScriptStorage.systemHandle] else {
            throw ResourceError.rejected("skip_query_requires_system_scope")
        }
        // Modes 3...5 can set the engine skip flag during the native
        // frame update at 0x6abb2c. The host does not model that
        // update (or all other flag writers), so returning the fresh
        // session value here would silently select the wrong branch.
        if command == "?skp",
           (step.storage.systemPlayMode >= 3 || (step.storage.linkedPrimaryPlayMode ?? 0) >= 3),
           !(allowResearchSkipFrameCandidate && step.storage.researchSystemSkip != nil &&
             step.storage.linkedPrimaryPlayMode == nil) {
            throw ResourceError.rejected("system_skip_frame_state_unsupported")
        }
        step.storage.clearResultBindings()
        // 0x6b249c reads the engine flag; 0x6b3b73 reads the context flag.
        if command == "?skp", allowResearchSkipFrameCandidate, let skip = step.storage.researchSystemSkip {
            try step.storage.resultInteger(skip ? 1 : 0)
            step.action = "system_skip_frame_candidate"
        } else if command == "?skp", let skip = step.storage.restoredSystemSkip {
            try step.storage.resultInteger(skip ? 1 : 0)
            step.action = "system_skip_after_load_reset_candidate"
        } else {
            try step.storage.resultInteger(0)
            step.action = command == "dskp" ? "context_skip_fresh_session_candidate" : "system_skip_fresh_session_candidate"
        }
    }

    mutating func randomNumber(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        guard entryScope == [ScriptStorage.mathHandle],
              record.fields.count <= 1 else {
            throw ResourceError.rejected("random_scope_or_arity")
        }
        var bound: UInt32 = 0x00ff_ffff
        if !record.fields.isEmpty {
            let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_random_operand")
            guard let integer = value.integer else {
                throw ResourceError.rejected("random_requires_integer")
            }
            bound = UInt32(bitPattern: integer)
        }
        // 0x6a6e98 returns zero for a zero divisor and otherwise an unsigned remainder.
        // This host uses its own random sequence.
        let random = bound == 0 ? 0 : UInt32.random(in: .min ... .max) % bound
        step.storage.clearResultBindings()
        try step.storage.resultInteger(Int32(bitPattern: random))
        step.action = "math_random_candidate"
    }

    mutating func aggregateMath(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        guard entryScope == [ScriptStorage.mathHandle],
              (1...128).contains(record.fields.count) else {
            throw ResourceError.rejected("math_max_scope_or_arity")
        }
        func operand(_ text: String) throws -> Int32 {
            let value = try ScriptExpression.parse(text).readOnly(in: step.storage, rejectingMutation: "mutating_math_max_operand")
            guard let integer = value.integer else {
                throw ResourceError.rejected("math_max_requires_integer")
            }
            return integer
        }
        var maximum = try operand(record.field(0))
        for slot in record.fields.indices.dropFirst() {
            let text = try record.field(slot)
            if !text.isEmpty { maximum = max(maximum, try operand(text)) }
        }
        // 0x6c0134 compares signed values; 0x6c015b writes ResultInt[0].
        step.storage.clearResultBindings()
        try step.storage.resultInteger(maximum)
        step.action = "math_max_candidate"
    }

    mutating func writeClockField(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(0)
        let previousValue = step.storage.engineField98
        let wasUncertain = step.storage.researchZeroClockHistoryUncertain
        step.storage.engineField98 = 2
        step.storage.researchZeroClockHistoryUncertain = false
        researchEngineField98WriteCount += 1
        researchLastEngineField98Write = ResearchEngineField98WriteSnapshot(
            sequence: executedSteps + 1, location: record.location, previousValue: previousValue,
            zeroClockHistoryUncertainBefore: wasUncertain, value: 2,
            zeroClockHistoryUncertainAfter: step.storage.researchZeroClockHistoryUncertain)
        step.action = "engine_field_98_write_candidate"
    }

    mutating func accumulateSkipTime(_ step: inout ScriptStep) throws {
        let record = step.record
        guard allowResearchSkipTimeCandidate else { throw ResourceError.rejected("unsupported_command") }
        try record.arity(1)
        let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_skip_time")
        guard let ticks = value.integer, ticks >= 0 else { throw ResourceError.rejected("skip_time_negative_or_noninteger_unsupported") }
        let (sum, overflow) = step.storage.researchSkipTime.addingReportingOverflow(ticks)
        guard !overflow else { throw ResourceError.rejected("skip_time_overflow") }
        step.storage.researchSkipTime = sum
        if scheduleObservedWindowSkipDraws && liveDialogueSkipIsActive {
            let (total, totalOverflow) = windowSkipRequestedTicks.addingReportingOverflow(Int64(ticks))
            guard !totalOverflow else { throw ResourceError.rejected("window_skip_time_count_overflow") }
            windowSkipRequestedTicks = total
            if windowSkipFirstTimeRequest == nil { windowSkipFirstTimeRequest = record.location }
            windowSkipLastTimeRequest = record.location
        }
        step.action = "skip_time_accumulation_candidate"
    }
}
