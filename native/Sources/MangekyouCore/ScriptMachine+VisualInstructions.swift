import Foundation

extension ScriptMachine {
    mutating func configureFade(_ step: inout ScriptStep, command: String) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        if command != "fdi" || !(3...5).contains(record.fields.count) { try record.arity(command == "fdp" ? 5 : 2) }
        guard entryScope == [ScriptStorage.effectHandle] else {
            throw ResourceError.rejected("effect_scope_required")
        }
        func integerOperand(_ slot: Int) throws -> Int32 {
            let value = try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_effect_operand_outside_profile")
            guard let integer = value.integer else { throw ResourceError.rejected("fade_operand_requires_integer") }
            return integer
        }
        if command == "fdp" {
            // 0x6b5f81 reads five transform operands.
            step.storage.fadeTransform = try record.fields.indices.map(integerOperand)
            step.action = "effect_fade_transform_candidate"
            return
        }
        let mode = try integerOperand(0), duration = try integerOperand(1)
        if command == "fdm" {
            // 0x6b5b39 passes the low mode byte and full power word.
            step.storage.fadeTiming = (UInt8(truncatingIfNeeded: mode), duration)
            step.action = "effect_fade_timing_candidate"
            return
        }
        guard (mode == 0 || mode == 4), (0...60_000).contains(duration) else {
            throw ResourceError.rejected("fade_in_mode_or_duration_outside_profile")
        }
        step.storage.fadeInRule = nil
        step.storage.fadeInAnimation = nil
        if record.fields.count >= 3 {
            let path = try record.field(2).isEmpty ? "" : step.callLabel(2)
            if !path.isEmpty {
                guard mode == 0, var activeRepository = step.repository, let imageLoader else {
                    throw ResourceError.rejected("fade_in_resource_outside_profile")
                }
                defer { step.repository = activeRepository }
                let logical = try activeRepository.catalog.resourcePath(path,currentSourceFile: record.location.sourceFile)
                let (reference, data) = try activeRepository.readResource(logical)
                let location = ScriptLocation(sourceFile: reference.sourceFile,sourceSHA256: reference.sourceSHA256,
                    byteOffset: 0,byteLength: data.count,rangeSHA256: data.sha256Hex,lineNumber: 1)
                step.resourceLocation = location
                _ = try imageLoader(data)
                if record.fields.count == 5 {
                    step.storage.fadeInRule = (location,try integerOperand(4))
                } else {
                    // The third field names the animation when no rule power is supplied.
                    step.storage.fadeInAnimation = location
                }
            }
            // The mode-0 dispatcher calls 0x6be204 with 60000
            // for the fourth field when its text pointer is null.
            step.storage.fadeInPriority = try record.fields.count == 3 || record.field(3).isEmpty ? 60_000 : integerOperand(3)
        } else {
            step.storage.fadeInPriority = nil
        }
        // The shipped sentence script selects mode 4 for mosaic.
        step.storage.fadeInMode = mode
        step.storage.fadeInDuration = duration
        step.storage.fadeInStartTick = step.storage.visualTicks
        step.action = "effect_fade_in_request_candidate"
    }

    mutating func captureEffect(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        guard record.fields.count <= 1,
              entryScope == [ScriptStorage.effectHandle] else {
            throw ResourceError.rejected("effect_capture_scope_or_arity")
        }
        // 0x6b60b5 defaults the priority to 60000, then 0x693704
        // uses it for capture and records it in the effect object.
        var priority: Int32 = 60_000
        if !record.fields.isEmpty, try !record.field(0).isEmpty {
            let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_effect_operand_outside_profile")
            guard let integer = value.integer else {
                throw ResourceError.rejected("effect_capture_requires_integer_priority")
            }
            priority = integer
        }
        // The native capture helper preserves an existing capture.
        if step.storage.effectCapturePriority == nil || step.storage.fadeInDuration != nil {
            replayEffectSurface = nil
            step.storage.effectCapturePriority = priority
            step.storage.fadeInMode = nil
            step.storage.fadeInDuration = nil
            step.storage.fadeInPriority = nil
            step.storage.fadeInRule = nil
            step.storage.fadeInAnimation = nil
            step.storage.effectFillColor = 0xff00_0000
            step.action = record.fields.isEmpty ? "effect_black_fill_candidate" : "effect_capture_request_candidate"
        } else {
            step.action = "effect_capture_preserved_candidate"
        }
    }

    mutating func queryDimensions(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(0)
        guard entryScope.count == 1,
              let handle = entryScope.first,
              let image = step.storage.images[handle], image.resource != nil,
              !image.hasExtendedContainerMetadata,
              let width = image.width, let height = image.height,
              (1...8192).contains(width), (1...8192).contains(height) else {
            throw ResourceError.rejected("image_dimensions_query_outside_profile")
        }
        // 0x6c87e3/0x6c87fa query the loaded image's two dimensions.
        // Standalone Theora uses 0x5803d0/0x580490 and the
        // 0x562bf0/0x562b04 callbacks for the header picture size.
        step.storage.clearResultBindings()
        try step.storage.setConfigResultArray([.integer(Int32(width)), .integer(Int32(height))], string: false)
        step.action = image.isTheoraResource
            ? (allowResearchVideoImageDimensions ? "video_image_header_dimensions_research_candidate" : "video_image_header_dimensions_candidate")
            : "image_dimensions_query_candidate"
    }

    mutating func writeUserString(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        let records = program.document.records
        guard (1...4).contains(record.fields.count) else {
            throw ResourceError.rejected("unsupported_command_arity")
        }
        if entryScope.count == 1,
           let handle = entryScope.first, var bar = step.storage.bars[handle] {
            for slot in record.fields.indices where try !record.field(slot).isEmpty {
                let text = try step.callLabel(slot)
                guard text.utf8.count <= 8192 else { throw ResourceError.rejected("bar_user_string_limit") }
                bar.userStrings[slot] = text
            }
            step.storage.bars[handle] = bar
            step.action = "bar_user_string_candidate"
            return
        }
        if entryScope.count == 1,
           let handle = entryScope.first, step.storage.images[handle] != nil {
            for slot in record.fields.indices where try !record.field(slot).isEmpty {
                let value = try step.callLabel(slot)
                guard value.utf8.count <= 8192 else { throw ResourceError.rejected("image_user_string_limit") }
                step.storage.buttonUserStrings[handle, default: [:]][slot] = value
            }
            step.action = "image_user_string_candidate"
            return
        }
        guard let handle = entryScope.first,
              entryScope.count == 1,
              step.storage.buttons.contains(handle) else {
            throw ResourceError.rejected("button_target_requires_button_scope")
        }
        // 0x6c7e7c visits up to four optional string slots.
        for slot in record.fields.indices {
            if try record.field(slot).isEmpty { continue }
            // Snow log/main.s:390 writes the row index into the fourth
            // payload field. The us loop reads the expression's text lane
            // (0x6f6a57..64). Never coerce a callback label or object.
            if slot == 3, record.location.rangeSHA256 == "0aff5658b99a8f91520d02d416dfcce6152302e89231f43d9143d42116c3cedf",
               record.location.sourceSHA256 == "1b8c98797253a71f73d7b6e2a8c476ce17145dae03edb1485f6ac965709a26d8",
               case .integer(let index) = try record.readOperand(slot, in: step.storage,
                    rejectingMutation: "mutating_button_user_string_operand") {
                step.storage.buttonUserStrings[handle, default: [:]][slot] = String(index)
            } else {
                step.storage.buttonUserStrings[handle,default: [:]][slot] = try step.callLabel(slot)
            }
        }
        step.action = "button_user_string_candidate"
        // Preserve the title replay's existing single-label dispatch adapter.
        if !record.fields.isEmpty, try !record.field(0).isEmpty {
            step.storage.buttonScriptTargets.removeValue(forKey: handle)
        }
        guard record.fields.count == 1,
              let label = step.storage.buttonUserStrings[handle]?[0],
              label.hasPrefix("@@") else { return }
        step.storage.buttonScriptTargets[handle] = label
        if let destination = try? program.label(label) {
            guard program.ancestors[destination].isEmpty else {
                throw ResourceError.rejected("button_target_inside_control_block")
            }
            step.target = records[destination].location
        }
        step.action = "button_script_target_candidate"
    }

    mutating func queryMemberName(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(0)
        let scope = try step.storage.requireTableScope()
        guard scope.count == 1, let handle = scope.first, let image = step.storage.images[handle] else {
            throw ResourceError.rejected("image_member_query_requires_image_scope")
        }
        var name = ""
        if let index = image.selectedMember, let resource = image.resource {
            guard let names = imageMotionNames?(resource), names.indices.contains(Int(index)) else {
                throw ResourceError.rejected("named_image_member_metadata_required")
            }
            name = names[Int(index)]
        }
        step.storage.clearResultBindings()
        try step.storage.resultString(name)
        step.action = "image_selected_member_name_candidate"
    }

    mutating func selectMember(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(1)
        guard entryScope.count == 1,
              let handle = entryScope.first,
              let image = step.storage.images[handle] else {
            throw ResourceError.rejected("image_member_query_requires_image_scope")
        }
        let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_image_member_operand")
        guard case .string(let name) = value else {
            throw ResourceError.rejected("image_member_query_requires_name")
        }
        let names: [String]
        if let resource = image.resource {
            guard let indexed = imageMotionNames?(resource) else {
                throw ResourceError.rejected("named_image_member_metadata_required")
            }
            names = indexed
        } else {
            names = []
        }
        // 0x5800ae initializes the lookup to -1 before scanning members.
        step.storage.clearResultBindings()
        try step.storage.resultInteger(motionIndex(name, in: names))
        step.action = names.isEmpty ? "image_empty_member_index_candidate" : "image_named_member_index_candidate"
    }

    mutating func writeExtendedValue(_ step: inout ScriptStep, command: String) throws {
        let record = step.record
        let query = command == "?exv"
        guard query ? record.fields.count == 1 : (1...2).contains(record.fields.count) else {
            throw ResourceError.rejected("unsupported_command_arity")
        }
        let scope = try step.storage.requireTableScope()
        guard scope.count == 1, let handle = scope.first,
              step.storage.images[handle] != nil || step.storage.buttons.contains(handle) else {
            throw ResourceError.rejected("image_extended_value_requires_image_scope")
        }
        let operands = try record.fields.indices.map { slot in
            try record.readOperand(slot, in: step.storage, rejectingMutation: "mutating_image_operand_outside_profile")
        }
        guard let index = operands[0].integer, (0..<32).contains(index) else {
            throw ResourceError.rejected("image_extended_value_outside_profile")
        }
        if query {
            let image = step.storage.images[handle]
            var stored = image?.extendedScalarValues[Int(index)] ??
                step.storage.buttonExtendedScalarValues[handle]?[Int(index)]
            // The restored AVG2 window has its original button bindings, but
            // V11 does not supply the runtime dictionary of exv assignments.
            // Recover only the two literal coordinates at this pinned query.
            if stored == nil, image == nil, index < 2,
               record.location.sourceSHA256 == "97d4867f128a3d4545e736ee85ab82e1ac9e9a297e3508e847367bfb21da7237",
               record.location.lineNumber == 235 + 2 * Int(index),
               let binding = step.storage.buttonUserStrings[handle]?[1],
               let layout = try step.repository?.load("avg2/window/layout_window.s"),
               layout.document.source.sha256 == "c80d3d96d266faa09affc9f76e378872a43b65340953ac06afb9a9748c5f72da" {
                for i in 2...9 where (try? step.storage.readIndexed("SysButton", Int32(i))) == .object(handle) {
                    var selected = false
                    var matched = false
                    for item in layout.document.records where item.kind == .command {
                        switch item.command.map(asciiLower) {
                        case "scp":
                            selected = item.fields.count == 1 && asciiLower(item.fields[0].raw) == "sysbutton[\(i)]"
                            matched = false
                        case "us" where selected && item.fields.count >= 2:
                            matched = asciiLower(item.fields[1].raw) == "\"" + asciiLower(binding) + "\""
                        case "exv" where matched && item.fields.count == 2:
                            if item.fields[0].raw == String(index), let literal = Int32(item.fields[1].raw),
                               (0...1920).contains(literal) {
                                stored = literal
                                step.storage.buttonExtendedScalarValues[handle, default: [:]][Int(index)] = literal
                            }
                        default: break
                        }
                    }
                }
            }
            let hasResource = image?.resource != nil || step.storage.buttonResources[handle] != nil
            // Snow clears the first two extended slots on an unbound object.
            // Its query reads the slot as a Float before returning an integer.
            guard let value = stored ?? (!hasResource && index < 2 ? 0 : nil),
                  let result = Int32(exactly: Float(value)) else {
                throw ResourceError.rejected("image_extended_value_unavailable")
            }
            step.storage.clearResultBindings()
            try step.storage.resultInteger(result)
            step.action = image == nil ? "button_extended_value_query_candidate" : "image_extended_value_query_candidate"
            return
        }
        let operand = operands.count == 1 ? .integer(0) : operands[1]
        let value: Int32
        if let integer = operand.integer {
            value = integer
        } else if case .string(let digit) = operand, digit.utf8.count == 1,
                  let byte = digit.utf8.first, (48...57).contains(byte),
                  let resource = step.storage.images[handle]?.resource ?? step.storage.buttonResources[handle],
                  imageExtendedValues?(resource) != nil {
            // Snow raw 0x36fbb1 resolves resource replacements then
            // parses the string as a number. The admitted metadata
            // contains no replacement entries for these digits.
            value = Int32(byte - 48)
        } else {
            throw ResourceError.rejected("image_extended_value_outside_profile")
        }
        // 0x6c7d46 writes the numeric operand into the indexed extended slot.
        if step.storage.images[handle] != nil {
            step.storage.images[handle]?.extendedScalarValues[Int(index)] = value
            step.action = "image_extended_value_write_candidate"
        } else {
            step.storage.buttonExtendedScalarValues[handle, default: [:]][Int(index)] = value
            step.action = "button_extended_value_write_candidate"
        }
    }

    mutating func resetExtendedValues(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(0)
        guard entryScope.count == 1,
              let handle = entryScope.first else {
            throw ResourceError.rejected("image_extended_resource_metadata_outside_profile")
        }
        if var message = step.storage.messages[handle] {
            if let background = message.background, imageExtendedValues?(background)?.isEmpty != true {
                throw ResourceError.rejected("image_extended_resource_metadata_outside_profile")
            }
            // Message image forwarding at 0x6b7d63 reaches the
            // same extended-state initializer via 0x6c7dea.
            message.backgroundExtendedDefaultsPrepared = true
            step.storage.messages[handle] = message
            step.action = "message_extended_defaults_candidate"
            return
        }
        guard var image = step.storage.images[handle] else {
            throw ResourceError.rejected("image_extended_resource_metadata_outside_profile")
        }
        // 0x581e5c initializes the extended state before looking up resource metadata.
        if let resource = image.resource, image.hasExtendedContainerMetadata {
            guard let values = imageExtendedValues?(resource) else {
                throw ResourceError.rejected("image_extended_resource_metadata_outside_profile")
            }
            image.extendedScalarValues = values
        }
        image.extendedDefaultsPrepared = true
        step.storage.images[handle] = image
        step.action = "image_extended_defaults_candidate"
    }

    mutating func requestText(_ step: inout ScriptStep) throws {
        let scope = try step.storage.requireTableScope()
        let record = step.record
        if scope == [ScriptStorage.dialogHandle] {
            guard (4...5).contains(record.fields.count) else {
                throw ResourceError.rejected("text_input_dialog_arity")
            }
            let fields = try record.fields.indices.map { try step.callLabel($0) }
            // Fifth title 0x701b6f–0x701f4e opens the text editor
            // before publishing ResultInt[0] and ResultStr[0].
            textInputRequest = TextInputRequest(initialText: fields[0],
                title: fields[1].isEmpty ? nil : fields[1], prompt: fields[2],
                confirmLabel: fields[3],
                cancelLabel: fields.count == 5 && !fields[4].isEmpty ? fields[4] : nil)
            phase = .waitingForTextInput
            step.action = "text_input_requested"
            return
        }
        if scope.count == 1, let stream = scope.first, ScriptStorage.isStreamHandle(stream) {
            try record.arity(1)
            // Fifth-title 0x6dc849 calls 0x5c4a1c to write the
            // stream record's +0x11 type field; ?vtn reads it.
            let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_sound_operand_outside_profile")
            guard let volumeType = value.integer else {
                throw ResourceError.rejected("sound_volume_type_requires_integer")
            }
            step.storage.ensureStreamChannel(stream)
            step.storage.soundChannels[stream]?.volumeType = volumeType
            step.action = "sound_volume_type_write_candidate"
            return
        }
        try record.arity(1)
        guard scope.count == 1,
              let handle = scope.first, step.storage.timers[handle] != nil else {
            throw ResourceError.rejected("timer_interval_requires_timer_scope")
        }
        let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_timer_interval_operand")
        guard let interval = value.integer else { throw ResourceError.rejected("timer_interval_requires_integer") }
        // 0x6ac954 writes the interval field without enabling the timer.
        guard interval > 0 else { throw ResourceError.rejected("timer_interval_outside_profile") }
        step.storage.timers[handle]?.interval = interval
        step.storage.timers[handle]?.elapsed = 0
        step.action = "timer_interval_candidate"
    }
}
