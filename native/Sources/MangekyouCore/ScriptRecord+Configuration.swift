import Foundation

extension ScriptRecord {
    func requestDisplayRefresh(to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(0)
        guard entryScope == [ScriptStorage.configHandle] else {
            throw ResourceError.rejected("config_object_scope_required")
        }
        // 0x6c22f4 invokes the host callback and marks the
        // associated object at 0x6934ec. The host effect is pending.
        candidate.configDisplayRefreshRequested = true
        candidate.configDisplayNeedsHostUpdate = true
        candidate.configDisplayRevision &+= 1
        candidate.configDisplayHostApplied = false
        return "config_display_refresh_host_unapplied_candidate"
    }

    func setDisplayOption(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(1)
        guard entryScope == [ScriptStorage.configHandle] else {
            throw ResourceError.rejected("config_object_scope_required")
        }
        let operand = try readOperand(0, in: candidate, rejectingMutation: "mutating_config_operand_outside_profile")
        guard let integer = operand.integer else { throw ResourceError.rejected("config_operand_requires_integer") }
        let key = command == "fs" ? "FullScreen" : "Interlace"
        let text = try candidate.configuration?.value(for: key)
        let previous = candidate.configDisplayOverrides[key] ?? text.flatMap(ScriptExpression.integerTextCache) ?? 0
        let value: Int32 = integer == 0 ? 0 : 1
        if previous != value {
            candidate.configDisplayOverrides[key] = value
            candidate.configDisplayNeedsHostUpdate = true
            candidate.configDisplayRevision &+= 1
            candidate.configDisplayHostApplied = false
            candidate.configDisplayHostAppliedKeys.remove(key)
        }
        return "config_display_write_host_unapplied_candidate"
    }

    func queryDisplayOption(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(0)
        guard entryScope == [ScriptStorage.configHandle] else {
            throw ResourceError.rejected("config_object_scope_required")
        }
        // The original configuration loader reads each named
        // integer with a zero fallback; the query returns that field.
        let key = command == "?fs" ? "FullScreen" : "Interlace"
        let text = try candidate.configuration?.value(for: key)
        let value = candidate.configDisplayOverrides[key] ?? text.flatMap(ScriptExpression.integerTextCache) ?? 0
        candidate.clearResultBindings()
        try candidate.resultInteger(value)
        return command == "?fs" ? "config_fullscreen_query_candidate" : "config_interlace_query_candidate"
    }

    func queryCloseSave(to candidate: inout ScriptStorage) throws -> String {
        let action: String
        try arity(0)
        let scope = try candidate.requireTableScope()
        candidate.clearResultBindings()
        switch scope {
        case [ScriptStorage.configHandle]:
            // 0x4ffbe8 loads FormCloseSave with fallback 1; 0x6c410b returns it.
            let value = try candidate.configuration?.value(for: "FormCloseSave")
            try candidate.resultInteger(value.flatMap(ScriptExpression.integerTextCache) ?? 1)
            action = "config_form_close_save_query_candidate"
        case [ScriptStorage.systemHandle]:
            // 0x6b3ddc selects the thread's stored filename.
            let name = candidate.selectsPrimaryScriptSource
                ? candidate.linkedPrimaryFormCloseSaveFilename ?? candidate.formCloseSaveFilename
                : candidate.formCloseSaveFilename
            try candidate.setConfigResultArray([.string(name)], string: true)
            action = "system_form_close_filename_query_candidate"
        default:
            throw ResourceError.rejected("form_close_save_query_scope_unsupported")
        }
        return action
    }

    func setCloseSave(to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(1)
        guard entryScope == [ScriptStorage.systemHandle] else {
            throw ResourceError.rejected("form_close_filename_requires_system_scope")
        }
        candidate.formCloseSaveFilename = try callLabel(0, in: candidate)
        return "system_form_close_filename_candidate"
    }

    func configureMessageAlpha(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        guard entryScope == [ScriptStorage.configHandle] else {
            throw ResourceError.rejected("config_object_scope_required")
        }
        func alphaOperand(_ slot: Int) throws -> Int32 {
            let value = try readOperand(slot, in: candidate, rejectingMutation: "mutating_config_operand_outside_profile")
            guard let integer = value.integer else { throw ResourceError.rejected("config_operand_requires_integer") }
            return integer
        }
        let keys = ["MessageAlpha", "MessageAlpha1", "MessageAlpha2", "MessageAlpha3"]
        var updates: [(Int, Int32)] = []
        if command == "ma2" {
            try arity(2)
            let index = min(3, max(0, try alphaOperand(0)))
            updates.append((Int(index), try alphaOperand(1)))
        } else {
            guard (1...4).contains(self.fields.count) else { throw ResourceError.rejected("unsupported_command_arity") }
            for slot in self.fields.indices where try !field(slot).isEmpty {
                updates.append((slot, min(255, max(0, try alphaOperand(slot)))))
            }
        }
        for (slot, value) in updates {
            let key = keys[slot]
            let text = try candidate.configuration?.value(for: key)
            let previous = candidate.configMessageOverrides[key] ?? text.flatMap(ScriptExpression.integerTextCache) ?? 255
            if previous != value {
                candidate.configMessageOverrides[key] = value
                // Native 0x6c1d7c invokes a host callback whose visual
                // consequences have not yet been reconstructed.
                candidate.configMessageAlphaNeedsRendering = true
            }
        }
        return "config_message_alpha_write_candidate"
    }

    func configureMessageTiming(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(1)
        guard entryScope == [ScriptStorage.configHandle] else {
            throw ResourceError.rejected("config_object_scope_required")
        }
        let value = try readOperand(0, in: candidate, rejectingMutation: "mutating_config_operand_outside_profile")
        guard let integer = value.integer else { throw ResourceError.rejected("config_operand_requires_integer") }
        let key = command == "ms" ? "MessageSpeed" : (command == "mtw" ? "AutoPlayWaitTime" : "AutoPlayClickTime")
        candidate.configMessageOverrides[key] = integer
        return "config_message_timing_write_candidate"
    }

    func queryMessageSetting(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(0)
        guard entryScope == [ScriptStorage.configHandle] else {
            throw ResourceError.rejected("config_object_scope_required")
        }
        let keys: [String]
        let fallback: Int32
        switch command {
        case "?ma": keys = ["MessageAlpha", "MessageAlpha1", "MessageAlpha2", "MessageAlpha3"]; fallback = 255
        case "?ms": keys = ["MessageSpeed"]; fallback = 10
        default: keys = ["AutoPlayWaitTime"]; fallback = 30
        }
        let values = try keys.map { key -> ScriptValue in
            let text = try candidate.configuration?.value(for: key)
            return .integer(candidate.configMessageOverrides[key] ?? text.flatMap(ScriptExpression.integerTextCache) ?? fallback)
        }
        candidate.clearResultBindings()
        try candidate.setConfigResultArray(values, string: false)
        return "config_message_query_candidate"
    }

    func setFontOption(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(2)
        guard entryScope == [ScriptStorage.configHandle] else {
            throw ResourceError.rejected("config_object_scope_required")
        }
        func operand(_ slot: Int) throws -> ScriptValue {
            try readOperand(slot, in: candidate, rejectingMutation: "mutating_font_operand_outside_profile")
        }
        guard let index = try operand(0).integer else {
            throw ResourceError.rejected("font_index_requires_integer")
        }
        let rawValue = try operand(1)
        guard let property = ["fn2":"Name", "faa":"AA", "faa2":"AA",
            "fst":"Style", "fst2":"Style", "fsc":"StyleColor", "fsc2":"StyleColor"][command] else {
            throw ResourceError.rejected("unsupported_command")
        }
        let value: ScriptValue
        if command == "fn2" {
            guard case .string(let name) = rawValue, name.utf8.count <= 8192 else {
                throw ResourceError.rejected("font_name_requires_bounded_string")
            }
            value = rawValue
        } else {
            guard let integer = rawValue.integer else {
                throw ResourceError.rejected("font_property_requires_integer")
            }
            value = .integer(command == "fsc" || command == "fsc2" ? integer & 0x00ff_ffff : integer)
        }
        if (0..<16).contains(index) {
            candidate.fontOverrides["Font[\(index)].\(property)"] = value
        }
        return "config_font_write_candidate"
    }

    func queryFontOption(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        // Snow emits a zero selector for these font queries.
        var acceptsSnowZeroSelector = false
        if self.fields.count == 1, command != "?fn" {
            let selector = try readOperand(0, in: candidate, rejectingMutation: "mutating_font_query_selector")
            acceptsSnowZeroSelector = selector.integer == 0
        }
        if !acceptsSnowZeroSelector { try arity(0) }
        guard entryScope == [ScriptStorage.configHandle] else {
            throw ResourceError.rejected("font_configuration_required")
        }
        guard let property = ["?fn":"Name", "?faa":"AA", "?fst":"Style", "?fsc":"StyleColor", "?fil":"IL"][command] else {
            throw ResourceError.rejected("unsupported_command")
        }
        let extended = try (8..<16).contains { slot in
            let key = "Font[\(slot)].\(property)"
            if candidate.fontOverrides[key] != nil { return true }
            return try candidate.configuration?.value(for: key) != nil
        }
        let slotCount = acceptsSnowZeroSelector || extended ? 16 : 8
        let values: [ScriptValue] = try (0..<slotCount).map { slot in
            let key = "Font[\(slot)].\(property)"
            if let override = candidate.fontOverrides[key] { return override }
            guard let value = try candidate.configuration?.value(for: key) else {
                throw ResourceError.rejected("font_configuration_slot_missing")
            }
            if command == "?fn" { return .string(value) }
            guard let integer = ScriptExpression.integerTextCache(value) else {
                throw ResourceError.rejected("font_configuration_integer_invalid")
            }
            return .integer(integer)
        }
        candidate.clearResultBindings()
        try candidate.setConfigResultArray(values, string: command == "?fn")
        return "config_font_query_candidate"
    }

    func queryVoiceOption(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(1)
        guard entryScope == [ScriptStorage.configHandle] else {
            throw ResourceError.rejected("config_object_scope_required")
        }
        let operand = try readOperand(0, in: candidate, rejectingMutation: "mutating_config_operand_outside_profile")
        guard let index = operand.integer else {
            throw ResourceError.rejected("config_operand_requires_integer")
        }
        let volume = command == "?vtv"
        var value: Int32 = 0
        if index >= (volume ? 0 : 1), index < 32 {
            value = try candidate.configAudioSlot(index, volume: volume)
        }
        candidate.clearResultBindings()
        try candidate.resultInteger(value)
        return volume ? "config_vtv_query_candidate" : "config_vtm_query_candidate"
    }

    func setVoiceOption(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(2)
        guard entryScope == [ScriptStorage.configHandle] else {
            throw ResourceError.rejected("config_object_scope_required")
        }
        func integerOperand(_ slot: Int) throws -> Int32 {
            let value = try readOperand(slot, in: candidate, rejectingMutation: "mutating_config_operand_outside_profile")
            guard let integer = value.integer else { throw ResourceError.rejected("config_operand_requires_integer") }
            return integer
        }
        let index = try integerOperand(0), value = try integerOperand(1)
        // 0x6d3110 refreshes active channels only when the
        // effective category table differs from the previous one.
        if (0..<32).contains(index) {
            let hasActive = candidate.soundChannels.values.contains { $0.playing }
            var probe = ScriptStorage.SoundChannel()
            probe.volumeType = index
            let oldGain = hasActive ? try candidate.soundCategoryGain(probe) : nil
            if command == "vtv" { candidate.configVoiceValues[index] = max(0,value) }
            else { candidate.configVoiceModes[index] = value }
            if let oldGain, oldGain != (try candidate.soundCategoryGain(probe)) {
                for handle in candidate.soundChannels.keys where candidate.soundChannels[handle]?.playing == true {
                    let appliedType = candidate.soundChannels[handle]?.volumeType ?? 0
                    candidate.soundChannels[handle]?.appliedVolumeType = appliedType
                }
            }
        }
        return "config_\(command)_candidate"
    }
}
