import Foundation

extension ScriptMachine {
    mutating func clearImagePool(_ step: inout ScriptStep) throws {
        let record = step.record
        guard record.fields.count <= 1 else { throw ResourceError.rejected("image_pool_clear_arity") }
        if !record.fields.isEmpty {
            let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_image_pool_operand")
            guard value.integer != nil else { throw ResourceError.rejected("image_pool_clear_requires_integer") }
        }
        // Both 0x55360c clear modes leave the empty resident pool unchanged.
        step.action = "empty_image_pool_clear_candidate"
    }

    mutating func clearLog(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(0)
        let scope = try step.storage.requireTableScope()
        if scope == [ScriptStorage.fileLogHandle] {
            // 0x6be58b → 0x5b1918 → 0x5b15cc clears the log backend.
            step.storage.fileLogValues.removeAll()
            step.action = "file_log_clear_candidate"
            return
        }
        if scope == [ScriptStorage.lineLogHandle] {
            // 0x6be7c5 → 0x5b1698 clears the separate label-log backend.
            if researchLabelLogLineageEnabled {
                step.researchLineLogLineageEvents.append(.init(step: executedSteps + 1,
                    kind: "clear_line_log", outcome: "cleared", location: step.record.location,
                    callDepth: step.storage.frames.count,
                    frames: researchLineLogFrames(from: labelHistoryProbe.frames),
                    previousValue: Int32(exactly: step.storage.lineLogValues.count),
                    valueAfterWrite: 0,
                    valueSourceBefore: step.storage.importedLabelHistory ? "system_data_import" : "runtime_state",
                    applied: true))
            }
            step.storage.lineLogValues.removeAll()
            step.action = "line_log_clear_candidate"
            return
        }
        guard scope.count == 1, let handle = scope.first, var message = step.storage.messages[handle] ?? step.storage.buttonText[handle] else {
            throw ResourceError.rejected("message_clear_requires_message_scope")
        }
        // 0x6c8f64 calls 0x6787b0, which drains output and clears
        // the message surface and transient text. The CLI only queues
        // output without rendering glyphs.
        message.clearOutput()
        step.storage.unknownSavedButtonText.remove(handle)
        step.storage.savedButtonTextOpaque.removeValue(forKey: handle)
        step.storage.dirtySavedButtonText.remove(handle)
        if step.storage.buttonText[handle] != nil { step.storage.buttonText[handle] = message }
        else { step.storage.messages[handle] = message }
        step.action = "message_clear_directive_buffer_candidate"
    }

    mutating func deleteBinding(_ step: inout ScriptStep) throws {
        let record = step.record
        guard (1...32).contains(record.fields.count) else {
            throw ResourceError.rejected("delete_operand_count_outside_profile")
        }
        for slot in record.fields.indices {
            guard case .name(let name) = try ScriptExpression.parse(record.field(slot)) else {
                throw ResourceError.rejected("delete_requires_named_binding")
            }
            // The first configuration reset reads its defaults into a local
            // list before releasing it. It is never a user save or a global.
            let defaults = record.location.sourceSHA256 == Self.firstConfigurationPage &&
                (record.location.lineNumber == 239 || record.location.lineNumber == 245) &&
                asciiLower(name) == "sl" && usesFirstTitleWindow
            try step.storage.deleteGlobalBinding(name, allowLocalList: defaults)
        }
        step.action = "global_binding_delete_candidate"
    }

    mutating func removeObject(_ step: inout ScriptStep) throws {
        let scope = try step.storage.requireTableScope()
        let record = step.record
        if scope == [ScriptStorage.pathHandle] {
            try record.arity(1)
            guard var activeRepository = step.repository else { throw ResourceError.rejected("module_catalog_required") }
            defer { step.repository = activeRepository }
            try activeRepository.removeSearchPath(step.callLabel())
            step.action = "search_path_remove_candidate"
            return
        }
        if scope == [ScriptStorage.saveDataHandle] {
            try record.arity(1)
            step.pendingSaveDeletion = try step.callLabel()
            step.storage.clearResultBindings()
            try step.storage.resultInteger(1)
            step.action = "save_slot_delete_request_candidate"
            return
        }
        if scope == [ScriptStorage.fileLogHandle] {
            try record.arity(1)
            // 0x5b1878 removes the first matching normalized path.
            let path = try step.callLabel()
            step.storage.removeFileLogPath(path)
            step.action = "file_log_path_remove_candidate"
            return
        }
        if inspectUnrenderedBars, scope.count == 1,
           let handle = scope.first, step.storage.bars[handle] != nil {
            try record.arity(0)
            step.storage.bars[handle]?.enabled = false
            step.action = "bar_disable_unrendered_candidate"
            return
        }
        if scope.count == 1,
           let handle = scope.first, step.storage.timers[handle] != nil {
            try record.arity(0)
            // 0x6ac849 clears the enable byte; the next update clears elapsed time.
            step.storage.timers[handle]?.enabled = false
            step.action = "timer_disable_candidate"
            return
        }
        if scope == [ScriptStorage.memoryDataHandle] {
            try record.arity(1)
            let name = try step.callLabel()
            if memoryCheckpoints.removeValue(forKey: Data(asciiLower(name).utf8)) == nil,
               let index = step.storage.serializedMemoryCheckpointIndex(named: name) {
                step.storage.serializedMemoryCheckpoints.remove(at: index)
            }
            step.action = "memory_checkpoint_delete_candidate"
            return
        }
        if scope == [ScriptStorage.replacementHandle] {
            try record.arity(1)
            let key = Data(asciiLower(try step.callLabel()).utf8)
            step.storage.replacementRules.removeValue(forKey: key)
            step.storage.replacementOrder.removeAll { $0 == key }
            step.action = "replacement_delete_candidate"
            return
        }
        if !record.fields.isEmpty {
            try record.arity(1)
            guard !scope.isEmpty,
                  scope.allSatisfy({ step.storage.images[$0] != nil || step.storage.messages[$0] != nil || step.storage.buttons.contains($0) }),
                  try record.field(0) == "1" else {
                throw ResourceError.rejected("visual_disable_operand_outside_profile")
            }
            // The observed choice teardown uses literal mode 1 after its wait.
            // Model the disabled endpoint in the headless host.
        }
        guard !scope.isEmpty else {
            throw ResourceError.rejected("drawable_disable_requires_scope")
        }
        for handle in scope {
            if step.storage.messages[handle] != nil {
                // 0x67e67c forwards disable to the message components.
                step.storage.messages[handle]?.enabled = false
                step.action = "message_disable_candidate"
            } else if step.storage.buttons.contains(handle) {
                step.storage.enabledButtons.remove(handle)
                step.action = "button_disable_candidate"
            } else if var image = step.storage.images[handle] {
                // 0x5ac9e3–0x5ac9f4 selects *Disable without forcing a restart.
                if image.enabled, let resource = image.resource, let names = imageMotionNames?(resource) {
                    let index = motionIndex("*Disable", in: names)
                    if index >= 0, image.selectedMember != index {
                        image.selectNativeMotion(index, at: step.storage.visualTicks,
                            rowFlags: imageLayerFlags?(resource, index))
                    }
                }
                image.enabled = false
                image.savedDrawGate = nil
                step.storage.images[handle] = image
                step.action = "image_disable_candidate"
            } else if var movie = step.storage.movies[handle] {
                movie.enabled = false
                step.storage.movies[handle] = movie
                step.action = "theora_disable_candidate"
            } else {
                throw ResourceError.rejected("drawable_disable_requires_scope")
            }
        }
        if scope.count > 1 { step.action = "drawable_group_disable_candidate" }
    }

    mutating func appendList(_ step: inout ScriptStep) throws {
        let record = step.record
        guard record.fields.count == 2 || record.fields.count == 5 else {
            throw ResourceError.rejected("unsupported_command_arity")
        }
        let scope = try step.storage.requireTableScope()
        guard scope.count == 1, let handle = scope.first, var list = step.storage.lists[handle] else {
            throw ResourceError.rejected("list_split_requires_list_scope")
        }
        let strings: [String] = try (0..<2).map { slot in
            let value = try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_list_split_operand")
            guard case .string(let text) = value, text.utf8.count <= ScriptTextLimits.maximumValueBytes else {
                throw ResourceError.rejected("list_split_requires_bounded_string")
            }
            return text
        }
        // 0x6cd58c reads the separator and source and calls the
        // split helper at 0x4e281c before appending its entries.
        guard [",", ";"].contains(strings[0]), let separator = strings[0].first,
              !strings[1].contains("\r"), !strings[1].contains("\n") else {
            throw ResourceError.rejected("list_split_separator_outside_profile")
        }
        // The fifth-title dispatch at 0x6fecfd enables quote tracking.
        let honorQuotes = saveWriteHeaderVersion == 11
        var minimumParts = 0
        if record.fields.count == 5 {
            let options = try (2..<5).map { slot -> Int32 in
                let value = try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_list_split_operand")
                guard let integer = value.integer else { throw ResourceError.rejected("list_split_option_requires_integer") }
                return integer
            }
            // 0x6cd66a–0x6cd682 maps these operands to the
            // split helper; the last operand pads the temporary
            // result to a minimum count at 0x4e2aa4–0x4e2ac2.
            guard options[0] == 0, options[1] == 0,
                  (0...10_000).contains(options[2]), honorQuotes || !strings[1].contains("\"") else {
                throw ResourceError.rejected("list_split_options_outside_profile")
            }
            minimumParts = Int(options[2])
        }
        var parts = ScriptStringList.splitUnquoted(strings[1], separator: separator, honorQuotes: honorQuotes)
        guard max(parts.count, minimumParts) <= 10_000 - list.lineCount else {
            throw ResourceError.rejected("list_append_line_outside_profile")
        }
        if parts.count < minimumParts {
            parts.append(contentsOf: repeatElement("", count: minimumParts - parts.count))
        }
        for part in parts {
            try list.append(part, at: record.location)
        }
        step.storage.lists[handle] = list
        try step.storage.validate()
        step.action = "list_split_append_candidate"
    }

    mutating func initializeObject(_ step: inout ScriptStep, command: String) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        if command == "i", isLinkedLogTask, usesFirstTitleWindow,
           record.location.sourceSHA256 == Self.firstLogLayout, record.location.lineNumber == 79,
           entryScope.count == 1, let id = entryScope.first, step.storage.bars[id] != nil {
            try record.arity(0)
            step.storage.bars[id] = .init()
            step.action = "first_log_scrollbar_initialize"
            return
        }
        if entryScope == [ScriptStorage.pathHandle] {
            guard var activeRepository = step.repository else { throw ResourceError.rejected("module_catalog_required") }
            defer { step.repository = activeRepository }
            if command == "i" {
                try record.arity(0)
                try activeRepository.restoreSavedSearchPaths([], flag: 0)
                step.action = "search_path_clear_candidate"
            } else {
                try record.arity(1)
                try activeRepository.appendSearchPath(step.callLabel())
                step.action = "search_path_append_candidate"
            }
            return
        }
        if command == "i", entryScope.count == 1,
           let handle = entryScope.first, step.storage.messages[handle] != nil {
            try record.arity(0)
            // Fifth title 0x69d118 calls the message and visual reset at 0x6a12e0.
            step.storage.messages[handle] = .init()
            step.storage.placementTransitions.removeValue(forKey: handle)
            step.storage.visualAnchorNames.removeValue(forKey: handle)
            step.storage.drawableRectangles.removeValue(forKey: handle)
            step.action = "message_initialize_candidate"
            return
        }
        if command == "i", entryScope.count == 1,
           let handle = entryScope.first, step.storage.timers[handle] != nil {
            try record.arity(0)
            // 0x6ac88f resets the underlying timer.
            step.storage.timers[handle] = .init()
            step.action = "timer_initialize_candidate"
            return
        }
        if command == "i", entryScope == [ScriptStorage.memoryDataHandle] {
            try record.arity(0)
            memoryCheckpoints.removeAll()
            step.storage.serializedMemoryCheckpoints.removeAll()
            step.action = "memory_checkpoint_clear_candidate"
            return
        }
        if command == "i", entryScope == [ScriptStorage.lineLogHandle] {
            try record.arity(0)
            // TLabelLog.Init resets local fields and its lock; LogInit clears the backend separately.
            step.storage.lineLogLockTag = 0
            step.action = "line_log_initialize_candidate"
            return
        }
        if command == "i", entryScope == [ScriptStorage.temporaryDataHandle] {
            try record.arity(0)
            logJumpCheckpoints.removeAll()
            step.action = "temporary_checkpoint_clear_candidate"
            return
        }
        if entryScope == [ScriptStorage.dialogueLogHandle] {
            if command == "i" {
                try record.arity(0)
                step.storage.dialogueLogEntries.removeAll()
                step.storage.dialogueLogBytes = 0
                step.action = "dialogue_log_clear_candidate"
            } else {
                guard (3...4).contains(record.fields.count) else {
                    throw ResourceError.rejected("dialogue_log_append_arity")
                }
                let baseValues = try (0..<3).map { try step.callLabel($0) }
                var extra = ""
                var integers = Array(repeating: Int32(0), count: 4)
                if record.fields.count == 4 {
                    switch try record.readOperand(3, in: step.storage, rejectingMutation: "mutating_dialogue_log_operand") {
                    case .string(let text):
                        guard text.utf8.count <= 4096 else {
                            throw ResourceError.rejected("dynamic_label_requires_bounded_string")
                        }
                        extra = text
                    case .integer(let flag):
                        integers[0] = flag
                    case .object:
                        throw ResourceError.rejected("dialogue_log_operand_outside_profile")
                    }
                }
                let bytes = baseValues.reduce(0) { $0 + $1.utf8.count } + extra.utf8.count
                guard step.storage.dialogueLogEntries.count < 20_000,
                      step.storage.dialogueLogBytes + bytes <= 16 * 1024 * 1024 else {
                    throw ResourceError.rejected("dialogue_log_budget")
                }
                step.storage.dialogueLogEntries.append(.init(location: record.location,
                    speaker: baseValues[0], text: baseValues[1], voice: baseValues[2], extra: extra,
                    integerFields: integers))
                step.storage.dialogueLogBytes += bytes
                step.action = "dialogue_log_append_candidate"
            }
            return
        }
        if entryScope == [ScriptStorage.fileLogHandle] {
            if command == "i" {
                try record.arity(0)
                // 0x6be46c → 0x5b18d0 resets fields and the path list,
                // without calling the separate log-backend clear.
                step.storage.fileLogPaths.removeAll()
                step.storage.fileLogLocked = false
                step.action = "file_log_initialize_candidate"
            } else {
                try record.arity(1)
                let path = try step.callLabel()
                // Inferred for the earlier AVG loader: the first registration
                // precedes the first explicit reset (in Avg_Free). Start with
                // that same empty, unlocked path list, preserving any imported
                // log values or a lock already set by a script.
                if step.storage.isTitle02, step.storage.fileLogLocked == nil,
                   step.storage.fileLogPaths.isEmpty, record.location.sourceFile == "data7.pack/avg/avgsystem.s",
                   record.location.sourceSHA256 == "de91054ea831fda5ec9607c1e4af1d367478c23c24bd80b38781aaae709c2499",
                   record.location.lineNumber == 77 {
                    step.storage.fileLogLocked = false
                }
                // 0x5b17dc normalizes and adds only absent paths.
                try step.storage.addFileLogPath(path)
                step.action = "file_log_path_candidate"
            }
            return
        }
        if command == "i", entryScope == [ScriptStorage.cameraHandle] {
            try record.arity(0)
            // 0x6b9443 resets the camera component via two helpers.
            step.storage.cameraGeneratorFilterRequests.removeAll()
            step.storage.v11Camera.reset(at: step.storage.visualTicks)
            step.storage.cameraBlendMode = nil
            step.storage.cameraMotion = nil
            step.storage.cameraTextureFilter = 0
            step.storage.cameraPriorities = nil
            step.storage.cameraInitialized = true
            step.action = "camera_initialize_candidate"
            return
        }
        if command == "i", entryScope.count == 1,
           let handle = entryScope.first, step.storage.tables[handle] != nil {
            try record.arity(0)
            step.storage.tables[handle]?.clear()
            step.action = "table_clear_candidate"
            return
        }
        if command == "a", entryScope.count == 1,
           let handle = entryScope.first, var list = step.storage.lists[handle] {
            try record.arity(1)
            let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_list_append_operand")
            guard case .string(let text) = value else {
                throw ResourceError.rejected("list_append_requires_string")
            }
            try list.append(text,at: record.location)
            step.storage.lists[handle] = list
            try step.storage.validate()
            step.action = "list_append_candidate"
            return
        }
        if command == "a", entryScope == [ScriptStorage.replacementHandle] {
            try record.arity(2)
            func replacementOperand(_ slot: Int) throws -> String {
                let value = try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_replacement_operand")
                guard case .string(let string) = value else {
                    throw ResourceError.rejected("replacement_operand_requires_string")
                }
                return string
            }
            // Omitted mode resolves to zero in the 0x6ba3fa path.
            try step.storage.registerReplacement(key: replacementOperand(0),value: replacementOperand(1))
            step.action = "replacement_register_mode_zero_candidate"
            return
        }
        if command == "i", entryScope.count == 1,
           let handle = entryScope.first, step.storage.lists[handle] != nil {
            try record.arity(0)
            step.storage.lists[handle] = ScriptStringList()
            step.action = "list_clear_candidate"
            return
        }
        if command == "i", entryScope == [ScriptStorage.effectHandle] {
            try record.arity(0)
            // 0x6b5add invokes the effect reset at 0x69365c.
            step.storage.effectFillColor = nil
            replayEffectSurface = nil
            step.storage.effectCapturePriority = nil
            step.storage.fadeInMode = nil
            step.storage.fadeInDuration = nil
            step.storage.fadeInPriority = nil
            step.storage.fadeInRule = nil
            step.storage.fadeInAnimation = nil
            step.storage.fadeTiming = nil
            step.storage.fadeTransform = nil
            step.action = "effect_reset_candidate"
            return
        }
        if command == "i", entryScope.count == 1,
           let handle = entryScope.first, ScriptStorage.isDirectSoundHandle(handle) {
            try record.arity(0)
            step.storage.directSoundChannels[handle] = .init()
            step.storage.soundChannels.removeValue(forKey: handle)
            step.action = "direct_sound_reset_candidate"
            return
        }
        if command == "i", entryScope.count == 1,
           let stream = entryScope.first, ScriptStorage.isStreamHandle(stream) {
            try record.arity(0)
            step.storage.soundChannels[stream] = ScriptStorage.SoundChannel()
            step.action = "sound_channel_reset_candidate"
            return
        }
        if command == "i", let handle = entryScope.first,
           entryScope.count == 1, let existing = step.storage.movies[handle] {
            try record.arity(0)
            var reset = ScriptStorage.MovieObject(initialized: true)
            reset.placement = existing.placement
            reset.volumeTarget = existing.volumeTarget
            reset.textureFilter = existing.textureFilter
            step.storage.movies[handle] = reset
            step.action = "theora_reset_candidate"
            return
        }
        if command == "i", let handle = entryScope.first,
           entryScope.count == 1, step.storage.images[handle] != nil {
            try record.arity(0)
            step.storage.placementTransitions.removeValue(forKey: handle)
            step.storage.images[handle] = ScriptStorage.ImageObject()
            step.storage.visualAnchorNames.removeValue(forKey: handle)
            step.action = "image_reset_candidate"
            return
        }
        guard entryScope == [ScriptStorage.systemKeyHandle] else {
            throw ResourceError.rejected("unsupported_command")
        }
        if command == "i" {
            try record.arity(0)
            step.storage.systemKeyBindings.removeAll()
            step.action = "system_key_reset_candidate"
        } else {
            guard (2...5).contains(record.fields.count) else {
                throw ResourceError.rejected("unsupported_command_arity")
            }
            func operand(_ slot: Int) throws -> ScriptValue {
                try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_key_operand_outside_profile")
            }
            guard let code = try operand(0).integer, case .string(let name) = try operand(1),
                  !name.isEmpty, name.utf8.count <= 256 else {
                throw ResourceError.rejected("system_key_binding_shape")
            }
            guard step.storage.systemKeyBindings.count < 512 || step.storage.systemKeyBindings[code] != nil else {
                throw ResourceError.rejected("system_key_binding_limit")
            }
            // 0x6ba3a7 reads three slots before calling the key binder.
            let label = record.fields.count > 2 && !record.fields[2].raw.isEmpty
                ? try step.callLabel(2) : nil
            if step.storage.systemKeyBindings[code] == nil {
                step.storage.systemKeyBindings[code] = (name, label)
            }
            step.action = "system_key_bind_candidate"
        }
    }

    mutating func matchText(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(2)
        let first = try step.callLabel(0)
        let second = try step.callLabel(1)
        guard first.utf8.count <= 8192, second.utf8.count <= 8192 else {
            throw ResourceError.rejected("regex_match_input_size_limit")
        }
        if first == "m/＋$/k" {
            let matched = second.hasSuffix("＋")
            step.storage.clearResultBindings()
            try step.storage.resultInteger(matched ? 1 : 0)
            let results: [ScriptValue] = [ScriptValue.string(matched ? "＋" : "")] + Array(repeating: .string(""), count: 15)
            try step.storage.setConfigResultArray(results, string: true)
            step.action = "continue_suffix_regex_match_candidate"
            return
        }
        let supportedDigitPatterns: Set<String> = ["[0-9]+", "/[0-9]+/"]
        let firstIsPattern = supportedDigitPatterns.contains(first)
        let secondIsPattern = supportedDigitPatterns.contains(second)
        guard firstIsPattern != secondIsPattern else {
            if firstIsPattern && secondIsPattern {
                throw ResourceError.rejected("regex_match_argument_order_ambiguous")
            }
            let pattern = second
            var escaped = false
            var unescapedMeta = Set<Character>()
            for character in pattern {
                if escaped { escaped = false; continue }
                if character == "\\" { escaped = true; continue }
                if "+*?{}()|^$".contains(character) { unescapedMeta.insert(character) }
            }
            regexMatchPatternDiagnostic = .init(location: record.location,
                patternSHA256: Data(pattern.utf8).sha256Hex, utf8Length: pattern.utf8.count,
                asciiOnly: pattern.utf8.allSatisfy { $0 < 0x80 },
                slashDelimited: pattern.hasPrefix("/") && pattern.hasSuffix("/"),
                hasAsciiDigitClass: pattern.contains("[0-9]"),
                hasNegatedAsciiDigitClass: pattern.contains("[^0-9]"),
                hasDigitEscape: pattern.contains("\\d"),
                hasGroup: unescapedMeta.contains("("), hasAlternation: unescapedMeta.contains("|"),
                hasStartAnchor: pattern.hasPrefix("^") || pattern.hasPrefix("/^"),
                hasEndAnchor: pattern.hasSuffix("$") || pattern.hasSuffix("$/"),
                hasPlusQuantifier: unescapedMeta.contains("+"), hasStarQuantifier: unescapedMeta.contains("*"),
                hasQuestionQuantifier: unescapedMeta.contains("?"),
                hasBoundedQuantifier: pattern.contains("{") && pattern.contains("}"))
            throw ResourceError.rejected("regex_match_pattern_outside_profile")
        }
        let input = firstIsPattern ? second : first
        // Fifth-title save/load scripts pass the input name then `[0-9]+`; the legacy
        // exact pattern-first form is retained. Other patterns and ambiguous ordering stop.
        let runs = input.utf8.split { !(48...57).contains($0) }
        let matches = runs.prefix(16).map { ScriptValue.string(String(decoding: $0, as: UTF8.self)) }
        step.storage.clearResultBindings()
        try step.storage.resultInteger(Int32(runs.count))
        try step.storage.setConfigResultArray(
            matches + Array(repeating: .string(""), count: 16 - matches.count), string: true)
        step.action = "decimal_regex_match_candidate"
    }
}
