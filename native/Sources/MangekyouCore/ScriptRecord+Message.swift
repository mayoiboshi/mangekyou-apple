import Foundation

extension ScriptRecord {
    func configureMessageBounds(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let action: String
        let scope = try candidate.requireTableScope()
        guard scope.count == 1, let handle = scope.first else {
            throw ResourceError.rejected("message_geometry_requires_message_scope")
        }
        let button = command == "ts" && candidate.buttonResources[handle] != nil
        guard button || candidate.messages[handle] != nil else {
            throw ResourceError.rejected("message_geometry_requires_message_scope")
        }
        let shortBounds = command == "ts" && self.fields.count == 2
        if command == "ts" {
            guard [2, 4].contains(self.fields.count) else {
                throw ResourceError.rejected("unsupported_command_arity")
            }
        } else {
            try arity(2)
        }
        let values: [Int32] = try self.fields.indices.map { slot in
            let value = try readOperand(slot, in: candidate, rejectingMutation: "mutating_message_operand_outside_profile")
            guard let integer = value.integer else {
                throw ResourceError.rejected("message_geometry_requires_integer")
            }
            return integer
        }
        if button {
            if candidate.savedButtonTextOpaque[handle] != nil {
                candidate.dirtySavedButtonText.insert(handle)
            }
            if shortBounds {
                // The missing third slot at 0x6c9209 selects the
                // zero-origin form with two far endpoints.
                candidate.buttonTextBounds[handle] = [
                    min(0, values[0]), min(0, values[1]),
                    min(4096, max(0, values[0])), min(4096, max(0, values[1]))
                ]
            } else {
                guard values[2] >= values[0], values[3] >= values[1] else {
                    return "button_reversed_text_bounds_ignored_candidate"
                }
                candidate.buttonTextBounds[handle] = [
                    values[0], values[1],
                    Int32(min(Int64(values[2]), Int64(values[0]) + 4096)),
                    Int32(min(Int64(values[3]), Int64(values[1]) + 4096))
                ]
            }
            candidate.buttonText[handle] = .init()
            action = "button_text_bounds_candidate"
            return action
        }
        guard var message = candidate.messages[handle] else {
            throw ResourceError.rejected("message_geometry_requires_message_scope")
        }
        if command == "ts" {
            // 0x67bc00 rejects reversed bounds. 0x67bc12–0x67bc39
            // caps the span relative to the origin, not the endpoint.
            // 0x6c9209 uses zero origins when the third operand is absent.
            let endpoints = shortBounds ? [0, 0] + values : values
            guard endpoints[2] >= endpoints[0], endpoints[3] >= endpoints[1] else {
                action = "message_reversed_text_bounds_ignored_candidate"
                return action
            }
            let bounds = [endpoints[0], endpoints[1],
                          Int32(min(Int64(endpoints[2]), Int64(endpoints[0]) + 4096)),
                          Int32(min(Int64(endpoints[3]), Int64(endpoints[1]) + 4096))]
            if bounds != message.textBounds {
                message.clearOutput()
            }
            message.textBounds = bounds
            action = "message_text_bounds_candidate"
        } else {
            // 0x67bccc writes both margins and forces the surface refresh.
            message.textMargins = values
            message.clearOutput()
            action = "message_text_margins_candidate"
        }
        candidate.messages[handle] = message
        return action
    }

    func queryMessage(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(0)
        guard entryScope.count == 1,
              let stream = entryScope.first,
              ScriptStorage.isStreamHandle(stream) else {
            throw ResourceError.rejected("sound_string_query_requires_stream_scope")
        }
        let channel = candidate.soundChannels[stream]
        let unavailable = command == "?l" ? "sound_load_name_query_unavailable" : "sound_filter_query_unavailable"
        guard channel != nil || !candidate.unknownStreamFieldsOnRestore else {
            throw ResourceError.rejected(unavailable)
        }
        guard (command == "?l" ? channel?.requestedSourceNameKnown : channel?.filterRequestKnown) != false else {
            throw ResourceError.rejected(unavailable)
        }
        guard command != "?l" || channel?.resource == nil || channel?.requestedSourceName != nil else {
            throw ResourceError.rejected("sound_load_name_query_unavailable")
        }
        candidate.clearResultBindings()
        try candidate.resultString(command == "?l" ? (channel?.requestedSourceName ?? "") : (channel?.filterRequest ?? ""))
        return command == "?l" ? "sound_load_name_query_candidate" : "sound_filter_query_candidate"
    }

    func queryTextPosition(to candidate: inout ScriptStorage) throws -> String {
        try arity(0)
        let scope = try candidate.requireTableScope()
        guard scope.count == 1, let handle = scope.first, let message = candidate.messages[handle] else {
            throw ResourceError.rejected("message_text_position_requires_message_scope")
        }
        // 0x6c9478 and 0x6c9490 read the renderer's text pen.
        candidate.clearResultBindings()
        try candidate.setConfigResultArray(message.headlessTextPosition.map(ScriptValue.integer), string: false)
        return "message_text_position_estimate_candidate"
    }

    func queryDrawnTextArea(to candidate: inout ScriptStorage) throws -> String {
        try arity(0)
        let scope = try candidate.requireTableScope()
        guard scope.count == 1, let handle = scope.first, let message = candidate.messages[handle] else {
            throw ResourceError.rejected("message_draw_area_requires_message_scope")
        }
        // 0x6c94bd–0x6c950b returns the occupied rectangle, filled only by committed glyphs.
        let bounds = message.drawnTextArea { [candidate] in ScriptMachine.messageFontName($0, storage: candidate) }
        candidate.clearResultBindings()
        try candidate.setConfigResultArray(bounds.map(ScriptValue.integer), string: false)
        return "message_text_draw_area_candidate"
    }

    func queryTextMargins(to candidate: inout ScriptStorage) throws -> String {
        try arity(0)
        let scope = try candidate.requireTableScope()
        guard scope.count == 1, let handle = scope.first,
              let margins = candidate.messages[handle]?.textMargins else {
            throw ResourceError.rejected("message_margin_query_requires_configured_margins")
        }
        candidate.clearResultBindings()
        try candidate.setConfigResultArray(margins.map(ScriptValue.integer), string: false)
        return "message_text_margin_query_candidate"
    }

    func configureLineBreaking(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        try arity(command == "ns" && self.fields.count != 1 ? 2 : 1)
        let scope = try candidate.requireTableScope()
        guard scope.count == 1, let handle = scope.first, var message = candidate.messages[handle] ?? candidate.buttonText[handle] else {
            throw ResourceError.rejected("message_layout_requires_message_scope")
        }
        func layoutOperand(_ slot: Int) throws -> ScriptValue {
            try readOperand(slot, in: candidate, rejectingMutation: "mutating_message_operand_outside_profile")
        }
        let value = try layoutOperand(0)
        switch command {
        case "nsw", "kwb", "kwe":
            let string: String
            switch value {
            case .string(let text) where text.utf8.count <= 8192:
                string = text
            case .integer(0) where try command == "kwe" && field(0) == "0":
                // 0x69b058 retains the numeric literal spelling in +8;
                // 0x6c906a takes that string field for kwe.
                string = "0"
            default:
                throw ResourceError.rejected("message_layout_requires_bounded_string")
            }
            // 0x6c9620, 0x6c8fd5, and 0x6c903c write distinct strings.
            switch command {
            case "nsw": message.ignoredReturnWords = string
            case "kwb": message.prohibitedLineStart = string
            default: message.prohibitedLineEnd = string
            }
        case "kwl":
            // inferred title-02: misc/value.s:21 declares #KinsokuWordLength as
            // svar,str and :22 assigns 3, so the read value here is text "3"
            // (write converts integer to its decimal string). Accept the same
            // numeric-text cache the neighboring spacing path uses.
            let length: Int32?
            switch value {
            case .integer(let integer): length = integer
            case .string(let text): length = ScriptExpression.integerTextCache(text)
            default: length = nil
            }
            guard let length else {
                throw ResourceError.rejected("message_layout_requires_integer")
            }
            message.kinsokuWordLength = length // 0x6c90a3
        default:
            // 0x6c96ed copies the first value when slot two is absent.
            let spacing = self.fields.count == 1 ? value : try layoutOperand(1)
            let second: Int32?
            switch spacing {
            case .string(let text): second = ScriptExpression.integerTextCache(text)
            default: second = spacing.integer
            }
            // 0x6c96a5 and 0x6c96cb read the evaluated numeric slots.
            guard let first = value.integer, let second else {
                throw ResourceError.rejected("message_layout_requires_integer")
            }
            message.returnSpacing = (first, second) // 0x6791c4
        }
        if candidate.savedButtonTextOpaque[handle] != nil {
            candidate.dirtySavedButtonText.insert(handle)
        }
        if candidate.buttonText[handle] != nil { candidate.buttonText[handle] = message }
        else { candidate.messages[handle] = message }
        return "message_\(command)_layout_candidate"
    }

    func configureMessageAppearance(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let action: String
        try arity(1)
        let scope = try candidate.requireTableScope()
        let value = try readOperand(0, in: candidate, rejectingMutation: "mutating_message_operand_outside_profile")
        guard let integer = value.integer else {
            throw ResourceError.rejected("message_flag_requires_integer")
        }
        if command == "ap", scope == [ScriptStorage.systemHandle] {
            // 0x6b24f4 stores the complete integer in the system slot.
            candidate.systemAutoPlayValue = integer
            action = "system_ap_write_candidate"
            return action
        }
        guard scope.count == 1, let handle = scope.first, var message = candidate.messages[handle] else {
            throw ResourceError.rejected("message_flag_requires_message_scope")
        }
        // 0x6c8e19 and 0x6c8e8c compare the operand to exactly one.
        if command == "ap" { message.apEnabled = integer == 1 }
        else { message.asEnabled = integer == 1 }
        candidate.messages[handle] = message
        action = "message_\(command)_flag_candidate"
        return action
    }

    func queryMessageOutput(to candidate: inout ScriptStorage) throws -> String {
        try arity(0)
        let scope = try candidate.requireTableScope()
        guard scope.count == 1, let handle = scope.first, let message = candidate.messages[handle] else {
            throw ResourceError.rejected("message_completion_requires_message_scope")
        }
        // The original query masks the message status byte at 0x6c956a.
        // The headless model tracks idle versus queued output.
        candidate.clearResultBindings()
        try candidate.resultInteger(message.pendingOutput.isEmpty ? 0 : 1)
        return "message_output_status_candidate"
    }

    func flushMessageOutput(to candidate: inout ScriptStorage) throws -> String {
        try arity(0)
        let scope = try candidate.requireTableScope()
        guard scope.count == 1, let handle = scope.first, var message = candidate.messages[handle] ?? candidate.buttonText[handle] else {
            throw ResourceError.rejected("message_flush_requires_message_scope")
        }
        guard !candidate.unknownSavedButtonText.contains(handle) else {
            throw ResourceError.rejected("saved_button_text_unverified")
        }
        // 0x6c954b calls 0x678b00, which drains the pending queue.
        // Keep the committed operations available for the rendering host.
        try message.commitOutput()
        if candidate.buttonText[handle] != nil {
            if candidate.savedButtonTextOpaque[handle] != nil {
                candidate.dirtySavedButtonText.insert(handle)
            }
            candidate.buttonText[handle] = message
        }
        else { candidate.messages[handle] = message }
        return "message_flush_output_candidate"
    }

    func outputMessage(_ command: String, to candidate: inout ScriptStorage,
                       chinese: FirstChinesePatch? = nil) throws -> String {
        let action: String
        try arity(command == "n" ? 0 : 1)
        let scope = try candidate.requireTableScope()
        guard scope.count == 1, let handle = scope.first, candidate.messages[handle] != nil || candidate.buttonTextBounds[handle] != nil else {
            throw ResourceError.rejected("message_output_requires_message_scope")
        }
        guard !candidate.unknownSavedButtonText.contains(handle) else {
            throw ResourceError.rejected("saved_button_text_unverified")
        }
        let text: String
        if command == "n" {
            // Fifth title 0x6f84b6 formats the missing operand as [n,0].
            text = "[n,0]"
        } else {
            let value = try readOperand(0, in: candidate, rejectingMutation: "mutating_message_operand_outside_profile")
            guard case .string(let output) = value, output.utf8.count <= 8192 else {
                throw ResourceError.rejected("message_output_requires_bounded_directive_string")
            }
            text = chinese?.output(output, at: location) ?? output
        }
        // A blank save display field contributes no operations to the preview queue.
        if text.isEmpty {
            action = "message_empty_output_candidate"
            return action
        }
        // 0x6c9778 forwards the string to 0x6782a8. The renderer at
        // 0x6794ee distinguishes text from bracketed directives.
        // Queue the supported text and directives for the future host.
        let firstPreview = location.sourceSHA256 == "16e6ae4fc2330121cd86f3e15ca222fc4a9224747221b7e5ee9d81e5e9e4f487"
            && location.lineNumber == 203 && text.hasPrefix("[f,0][s,20,20][p,10,-10][c,$FFFFFFFF][n,10]") ||
            location.sourceSHA256 == "915835db552e4eb515a12a26a799ebc72737511cb129657191d7efca0a211872"
            && location.lineNumber == 303 && text.hasPrefix("[f,0][s,28,28][p,16,3]")
        let output = try ScriptStorage.MessageObject.parseOutput(text, firstFontPreview: firstPreview)
        // Preserve each output batch in script order for headless replay.
        // The original renderer drains output at 0x6789e8.
        guard var message = candidate.messages[handle] else {
            guard output.count <= 128 - (candidate.buttonText[handle]?.pendingOutput.count ?? 0) else {
                throw ResourceError.rejected("message_pending_output_limit")
            }
            if candidate.savedButtonTextOpaque[handle] != nil {
                candidate.dirtySavedButtonText.insert(handle)
            }
            candidate.buttonText[handle, default: .init()].enqueueOutput(text, parsed: output)
            action = "button_queue_output_candidate"
            return action
        }
        guard output.count <= 128 - message.pendingOutput.count else {
            throw ResourceError.rejected("message_pending_directive_limit")
        }
        message.enqueueOutput(text, parsed: output)
        candidate.messages[handle] = message
        action = "message_queue_output_candidate"
        return action
    }
}
