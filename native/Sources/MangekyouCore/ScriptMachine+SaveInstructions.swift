import Foundation

extension ScriptMachine {
    mutating func setCheckpointLimit(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(1)
        guard entryScope == [ScriptStorage.temporaryDataHandle] else {
            throw ResourceError.rejected("temporary_data_limit_requires_scope")
        }
        let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_temporary_data_limit")
        guard let limit = value.integer, (0...64).contains(limit) else {
            throw ResourceError.rejected("temporary_data_limit_outside_profile")
        }
        logJumpLimit = Int(limit)
        logJumpCheckpoints = Array(logJumpCheckpoints.suffix(logJumpLimit))
        step.action = "temporary_checkpoint_limit_candidate"
    }

    mutating func requestSlotWrite(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(1)
        let name = try step.callLabel(0)
        guard name.hasSuffix(".svd"), try SafeDirectory.components(name).count == 1 else {
            throw ResourceError.rejected("save_slot_name_outside_profile")
        }
        step.pendingSaveWrite = (name, step.storage.systemNameSlots + [""])
        step.action = "save_slot_write_request_candidate"
    }

    mutating func readLineLog(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(1)
        let name = try step.callLabel(allowsLineLogKeyTerminator: true)
        let key = Data(asciiLower(name).utf8)
        // Inferred from Snow's title script and the native llog/slog type registration.
        step.storage.clearResultBindings()
        try step.storage.resultInteger(step.storage.lineLogValues[key] ?? -1)
        step.action = "line_log_integer_query_inferred"
    }

    mutating func storeScopedValue(_ step: inout ScriptStep, command: String) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        if command == "s", entryScope.count == 1,
           let handle = entryScope.first, var list = step.storage.lists[handle] {
            try record.arity(2)
            let indexValue = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_list_line_index")
            let textValue = try record.readOperand(1, in: step.storage, rejectingMutation: "mutating_list_line_value")
            guard let index = indexValue.integer, case .string(let text) = textValue else {
                throw ResourceError.rejected("list_line_write_requires_index_and_string")
            }
            // 0x6cd334–0x6cd352 bounds-checks before the list setter.
            try list.setLine(text, at: index, location: record.location)
            step.storage.lists[handle] = list
            try step.storage.validate()
            step.action = "list_line_write_candidate"
            return
        }
        if command == "s", entryScope.count == 1,
           let stream = entryScope.first, ScriptStorage.isStreamHandle(stream) {
            try record.arity(0)
            // 0x6b5168 takes the zero/default stop path for this channel.
            step.storage.soundChannels[stream]?.playing = false
            step.action = "sound_channel_stop_candidate"
            return
        }
        if entryScope == [ScriptStorage.memoryDataHandle] {
            if command == "?g" {
                try record.arity(1)
                let name = try step.callLabel()
                let exists = memoryCheckpoints[Data(asciiLower(name).utf8)] != nil ||
                    step.storage.serializedMemoryCheckpointIndex(named: name) != nil
                // 0x6cc8c2 queries the named checkpoint and returns its presence.
                step.storage.clearResultBindings()
                try step.storage.resultInteger(exists ? 1 : 0)
                step.action = "memory_checkpoint_query_candidate"
            } else {
                guard (1...3).contains(record.fields.count) else {
                    throw ResourceError.rejected("memory_checkpoint_capture_arity")
                }
                let name = try step.callLabel()
                func captureOperand(_ slot: Int, defaultValue: Int32) throws -> Int32 {
                    guard slot < record.fields.count else { return defaultValue }
                    let raw = try record.field(slot)
                    guard !raw.isEmpty else { return defaultValue }
                    let value = try ScriptExpression.parse(raw).readOnly(in: step.storage, rejectingMutation: "mutating_memory_checkpoint_operand")
                    guard let integer = value.integer else {
                        throw ResourceError.rejected("memory_checkpoint_operands_or_budget")
                    }
                    return integer
                }
                // Snow raw 0x37770c and 0x37775f default absent options and mode.
                let options = try captureOperand(1, defaultValue: 0)
                let mode = try captureOperand(2, defaultValue: 2)
                let key = Data(asciiLower(name).utf8)
                let serializedIndex = step.storage.serializedMemoryCheckpointIndex(named: name)
                guard !key.isEmpty, key.count <= 1024,
                      memoryCheckpoints.count + step.storage.serializedMemoryCheckpoints.count < 64 ||
                        memoryCheckpoints[key] != nil || serializedIndex != nil else {
                    throw ResourceError.rejected("memory_checkpoint_operands_or_budget")
                }
                if let request = makePrimaryMemorySaveRequest(record: record, next: step.next, name: name,
                                                              options: options, mode: mode, candidate: step.storage) {
                    primarySaveRequest = request
                    phase = .waitingForPrimarySave
                    step.action = "memory_checkpoint_capture_requested"
                    return
                }
                if let serializedIndex { step.storage.serializedMemoryCheckpoints.remove(at: serializedIndex) }
                memoryCheckpoints[key] = .init(name: name, options: options, mode: mode,
                    storage: step.storage, program: program, resumeIndex: pc+1)
                step.storage.clearResultBindings()
                try step.storage.resultInteger(1)
                step.action = "memory_checkpoint_capture_candidate"
            }
            return
        }
        if entryScope == [ScriptStorage.temporaryDataHandle] {
            if command == "?g" {
                try record.arity(1)
                let key = Data(asciiLower(try step.callLabel()).utf8)
                let exists = (linkedLogJumpCheckpoints ?? logJumpCheckpoints).contains { $0.key == key }
                step.storage.clearResultBindings()
                try step.storage.resultInteger(exists ? 1 : 0)
                step.action = "temporary_checkpoint_query_candidate"
                return
            }
            try record.arity(3)
            let name = try step.callLabel()
            let values = try (1...2).map { slot in
                try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_temporary_data_operand")
            }
            guard !name.isEmpty, name.utf8.count <= 1024,
                  let options = values[0].integer, let mode = values[1].integer else {
                throw ResourceError.rejected("temporary_checkpoint_operands_outside_profile")
            }
            if let request = makePrimaryTemporarySaveRequest(record: record, next: step.next, name: name,
                                                             options: options, mode: mode, candidate: step.storage) {
                primarySaveRequest = request
                phase = .waitingForPrimarySave
                step.action = "temporary_checkpoint_capture_requested"
                return
            }
            storeTemporaryCheckpoint(.init(key: Data(asciiLower(name).utf8), stream: nil))
            step.action = "temporary_checkpoint_capture_candidate"
            return
        }
        if command == "s", entryScope == [ScriptStorage.dialogueLogHandle] {
            try record.arity(5)
            let index = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_dialogue_log_index")
            guard let offset = index.integer else {
                throw ResourceError.rejected("dialogue_log_update_requires_integer")
            }
            let values = try (1...4).map { try step.callLabel($0) }
            // 0x6b81fc calls 0x5b03b0, which replaces an existing newest-first entry.
            if offset >= 0, Int(offset) < min(256, step.storage.dialogueLogEntries.count) {
                let slot = step.storage.dialogueLogEntries.count - 1 - Int(offset)
                let old = step.storage.dialogueLogEntries[slot]
                let oldBytes = old.speaker.utf8.count + old.text.utf8.count + old.voice.utf8.count + old.extra.utf8.count
                let bytes = step.storage.dialogueLogBytes - oldBytes + values.reduce(0) { $0 + $1.utf8.count }
                guard bytes <= 16 * 1024 * 1024 else {
                    throw ResourceError.rejected("dialogue_log_budget")
                }
                step.storage.dialogueLogEntries[slot] = .init(location: record.location,
                    speaker: values[0], text: values[1], voice: values[2], extra: values[3],
                    integerFields: old.integerFields)
                step.storage.dialogueLogBytes = bytes
            }
            step.action = "dialogue_log_update_candidate"
            return
        }
        if entryScope == [ScriptStorage.fileLogHandle] {
            try record.arity(command == "s" ? 2 : 1)
            // 0x4e7700 normalizes UTF-16 ASCII capitals through 0x41493c.
            let key = Data(asciiLower(try step.callLabel()).utf8)
            if command == "?g" {
                // 0x6be566 reads a stored Int32, with -1 for a missing key.
                step.storage.clearResultBindings()
                try step.storage.resultInteger(step.storage.fileLogValues[key] ?? -1)
                step.action = "file_log_integer_query_candidate"
            } else {
                let value = try record.readOperand(1, in: step.storage, rejectingMutation: "mutating_file_log_operand")
                guard let integer = value.integer, key.count <= 8192,
                      step.storage.fileLogValues.count < 20_000 || step.storage.fileLogValues[key] != nil else {
                    throw ResourceError.rejected("file_log_write_outside_profile")
                }
                // 0x6be5ef passes the overwrite flag to the file-log setter.
                let previousValue = step.storage.fileLogValues[key]
                if !key.isEmpty { step.storage.fileLogValues[key] = integer }
                let keySHA256 = key.sha256Hex
                if allowImageFileLogCandidate, imageFileLogDiagnosticTargetKeySHA256s.contains(keySHA256) {
                    step.imageFileLogDiagnostic = ImageFileLogDiagnosticEvent(
                        kind: "explicit_script_flog_write", step: executedSteps + 1,
                        sourceLocation: record.location,
                        callerLocations: boundedScriptCallSiteStack(step.storage.frames),
                        callDepth: step.storage.frames.count,
                        instruction: record.command ?? "unknown", keySHA256: keySHA256, resourceSHA256: nil,
                        outcome: "written", valueBefore: previousValue, valueAfter: integer,
                        valueDelta: Int64(integer) - Int64(previousValue ?? 0), resourceDecoded: nil,
                        displayEvidence: "not_applicable_to_explicit_storage_write")
                }
                step.action = "file_log_integer_write_candidate"
            }
            return
        }
        try record.arity(command == "s" ? 2 : 1)
        if command == "?g", entryScope == [ScriptStorage.dialogueLogHandle] {
            let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_dialogue_log_index")
            guard let index = value.integer else {
                throw ResourceError.rejected("dialogue_log_query_requires_integer")
            }
            // 0x5b08f0 indexes backward from the newest record.
            let entries = step.storage.dialogueLogEntries
            let entry = index >= 0 && Int(index) < min(256, entries.count)
                ? entries[entries.count - 1 - Int(index)] : nil
            step.storage.clearResultBindings()
            try step.storage.setConfigResultArray(
                [entry?.speaker, entry?.text, entry?.voice, entry?.extra].map { .string($0 ?? "") }, string: true)
            try step.storage.setConfigResultArray(
                (entry?.integerFields ?? Array(repeating: 0, count: 4)).map(ScriptValue.integer), string: false)
            step.action = "dialogue_log_reverse_query_candidate"
            return
        }
        guard entryScope == [ScriptStorage.lineLogHandle] else {
            throw ResourceError.rejected("line_log_command_requires_line_log_scope")
        }
        let name = try step.callLabel()
        let key = Data(asciiLower(name).utf8)
        if command == "s" {
            let value = try record.readOperand(1, in: step.storage, rejectingMutation: "mutating_line_log_operand")
            guard let integer = value.integer,
                  key.isEmpty || step.storage.lineLogValues.count < 4096 || step.storage.lineLogValues[key] != nil else {
                throw ResourceError.rejected("line_log_write_outside_profile")
            }
            // 0x6be824 forwards the overwrite flag to TLabelLog.Add;
            // 0x5b13ac ignores an empty string key.
            if !key.isEmpty { step.storage.lineLogValues[key] = integer }
            step.action = "line_log_integer_write_candidate"
        } else {
            // 0x6be79d calls TLabelLog.Get, whose backend returns -1 for an absent key.
            step.storage.clearResultBindings()
            try step.storage.resultInteger(step.storage.lineLogValues[key] ?? -1)
            step.action = "line_log_integer_query_candidate"
        }
    }
}
