import Foundation

extension ScriptMachine {
    mutating func resumeLinkedLog(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(1)
        let label = try record.field(0)
        guard isLinkedLogTask, pendingMemoryCheckpointRestore == .temporary,
              let staged = savedExecutionCandidate,
              label.hasPrefix("@@"), !label.hasPrefix("@@@"), label.count > 2 else {
            throw ResourceError.rejected("linked_log_load_callback_outside_profile")
        }
        step.storage.clearResultBindings()
        let matches = staged.program.labels[Data(asciiLower(String(label.dropFirst(2))).utf8)] ?? []
        if matches.isEmpty {
            try step.storage.resultInteger(0)
            step.action = "linked_log_load_callback_absent"
        } else {
            let destination = try staged.program.label(label)
            let updated = try runRestoredSubroutine(at: destination, label: label, staged: staged,
                                                    failurePrefix: "linked_log_load_callback")
            try step.storage.resultInteger(1)
            savedExecutionCandidate = updated
            step.target = staged.program.document.records[destination].location
            step.action = "linked_log_load_callback_returned"
        }
    }

    mutating func selectScriptSource(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(1)
        let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_script_source_selector")
        guard let selector = value.integer, selector == 0 || selector == 1 else {
            throw ResourceError.rejected("script_source_selector_outside_profile")
        }
        // 0x6b076a writes the per-instance source selector.
        step.storage.selectsPrimaryScriptSource = selector == 1
        step.action = "script_source_selector_candidate"
    }

    mutating func runDynamicOperation(_ step: inout ScriptStep) throws {
        let record = step.record
        var candidate = step.storage
        defer { step.storage = candidate }
        try record.arity(1)
        let text = try step.callLabel()
        let document = try ScriptDocument(data: Data([0xff, 0xfe]) + Data(text.utf16.flatMap {
            [UInt8(truncatingIfNeeded: $0), UInt8($0 >> 8)]
        }), relativePath: record.location.sourceFile)
        let commands = document.records.filter { $0.kind != .bom && $0.kind != .layout }
        guard commands.count == 1, let operation = commands.first, operation.kind == .command,
              let opcode = operation.command.map(asciiLower), ["sub", "subp", "cal"].contains(opcode),
              (1...18).contains(operation.fields.count) else {
            throw ResourceError.rejected("dynamic_operation_outside_profile")
        }
        if opcode == "cal" {
            guard operation.fields.count == 1, operation.fields[0].key == nil else {
                throw ResourceError.rejected("dynamic_calculate_operand_outside_profile")
            }
            let expression = try ScriptExpression.parse(operation.fields[0].raw)
            step.result = try expression.evaluate(read: { try candidate.read($0) },
                write: { try candidate.write($0,$1) },
                readIndexed: { try candidate.readIndexed($0,$1) },
                writeIndexed: { try candidate.writeIndexed($0,$1,$2) })
            step.action = "dynamic_calculate_candidate"
            return
        }
        if operation.fields.count >= 2 {
            let module = operation.fields[1].raw
            guard module.isEmpty || asciiLower(module) == "self" else {
                throw ResourceError.rejected("dynamic_operation_module_outside_profile")
            }
        }
        let label = operation.fields[0].raw
        let destination = try program.label(label)
        guard program.ancestors[destination].isEmpty, candidate.frames.count < maximumFrames else {
            throw ResourceError.rejected("dynamic_operation_call_boundary")
        }
        // 0x6b1142 feeds the evaluated string to the command executor.
        // Preserve the include-template argument spelling in the local call.
        var strings = Array(repeating: "", count: 16)
        var integers = Array(repeating: Int32(0), count: 16)
        var arguments = operation.fields.dropFirst(2).map(\.raw)
        if opcode == "subp" {
            // The original subp handler packs the tail into the first argument.
            while arguments.last == "" { arguments.removeLast() }
            if !arguments.isEmpty { arguments = [arguments.joined(separator: ",")] }
        }
        for (slot, argument) in arguments.enumerated() {
            strings[slot] = argument
            integers[slot] = ScriptExpression.integerTextCache(argument) ?? 0
        }
        candidate.frames.append(ScriptFrame(returnIndex: pc+1, returnProgram: program, entryLabel: label,
            parameterCount: Int32(arguments.count),
            integerParameters: integers, stringParameters: strings))
        step.next = destination
        step.action = "dynamic_local_call_candidate"
    }

    mutating func selectScope(_ step: inout ScriptStep) throws {
        let record = step.record
        guard record.fields.count <= 16 else { throw ResourceError.rejected("object_scope_slot_limit") }
        if !record.fields.isEmpty, record.fields.allSatisfy({ $0.key == nil && $0.raw.isEmpty }) {
            step.storage.frames[step.storage.frames.count-1].tableScope = []
            step.action = "clear_empty_scope_candidate"; return
        }
        var handles: [UInt64] = [], sawEmpty = false
        for i in record.fields.indices {
            let raw = try record.field(i)
            if raw.isEmpty { sawEmpty = true; continue }
            guard !sawEmpty else { throw ResourceError.rejected("scope_gap_before_nonempty_selector_unverified") }
            let value = try ScriptExpression.parse(raw).readOnly(in: step.storage, rejectingMutation: "mutating_object_selector_outside_profile")
            guard case .object(let handle) = value, handle == ScriptStorage.configHandle || handle == ScriptStorage.saveDataHandle || handle == ScriptStorage.systemDataHandle || handle == ScriptStorage.pathHandle || handle == ScriptStorage.imagePoolHandle || handle == ScriptStorage.temporaryDataHandle || handle == ScriptStorage.memoryDataHandle || handle == ScriptStorage.systemKeyHandle || handle == ScriptStorage.fileLogHandle || handle == ScriptStorage.dialogHandle || handle == ScriptStorage.lineLogHandle || handle == ScriptStorage.dialogueLogHandle || handle == ScriptStorage.mathHandle || handle == ScriptStorage.miscHandle || handle == ScriptStorage.systemHandle || handle == ScriptStorage.effectHandle || ScriptStorage.isStreamHandle(handle) || ScriptStorage.isDirectSoundHandle(handle) || handle == ScriptStorage.inputHandle || handle == ScriptStorage.replacementHandle || handle == ScriptStorage.cameraHandle || step.storage.tables[handle] != nil || step.storage.lists[handle] != nil || step.storage.images[handle] != nil || step.storage.movies[handle] != nil || step.storage.timers[handle] != nil || step.storage.buttons.contains(handle) || step.storage.messages[handle] != nil || step.storage.bars[handle] != nil
            else { throw ResourceError.rejected("non_table_or_string_scope_selector_unverified") }
            handles.append(handle)
        }
        step.storage.frames[step.storage.frames.count-1].tableScope = handles
        step.action = sawEmpty ? "select_scope_empty_suffix_candidate" : "select_table_scope_candidate"
    }

    mutating func registerFrameEvent(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        let records = program.document.records
        try record.arity(2)
        guard entryScope == [ScriptStorage.systemHandle],
              asciiLower(try step.callLabel(0)) == "onframe" else {
            throw ResourceError.rejected("system_event_outside_profile")
        }
        let label = try step.callLabel(1)
        if label.isEmpty {
            step.storage.systemFrameEvent = nil
            step.action = "system_frame_event_clear_candidate"
            return
        }
        let destination = try program.label(label)
        guard program.ancestors[destination].isEmpty else {
            throw ResourceError.rejected("system_event_target_inside_control_block")
        }
        // 0x6b34d1 compares the event name and resolves the label
        // through 0x6c06f0 before replacing the stored target.
        let location = records[destination].location
        step.storage.systemFrameEvent = location
        step.target = location
        step.action = "system_frame_event_registration_candidate"
    }

    mutating func enterModule(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(2)
        let file = try record.readOperand(1, in: step.storage, rejectingMutation: "mutating_go_operand_outside_profile")
        guard case .string(let path) = file, !path.isEmpty, var activeRepository = step.repository else {
            throw ResourceError.rejected("go_requires_module_path")
        }
        defer { step.repository = activeRepository }
        let logical = try activeRepository.catalog.resourcePath(path, currentSourceFile: record.location.sourceFile)
        pendingModuleCandidates = try activeRepository.catalog.variants(for: logical)
        step.nextProgram = try activeRepository.load(logical)
        step.next = try step.nextProgram.label(step.callLabel())
        guard step.nextProgram.ancestors[step.next].isEmpty else {
            throw ResourceError.rejected("go_target_inside_control_block")
        }
        step.storage.releaseLocalMessages(fromFrame: 1)
        step.storage.frames.removeSubrange(1...)
        step.storage.frames[0].controls.removeAll()
        step.storage.frames[0].ifConditions.removeAll()
        step.storage.frames[0].forPlans.removeAll()
        step.action = "module_go_candidate"
    }

    mutating func callOrJump(_ step: inout ScriptStep, command: String) throws {
        let record = step.record
        guard command != "jmp" ? (1...18).contains(record.fields.count) : (1...2).contains(record.fields.count)
        else { throw ResourceError.rejected("unsupported_call_argument_slots") }
        var activeCallerLabelSearchEligible = command == "sub" && record.fields.count == 1
        if record.fields.count >= 2 {
            let raw = try record.field(1)
            guard !raw.isEmpty || record.fields.count > 2 else { throw ResourceError.rejected("empty_module_field_mapping_not_verified") }
            let file: String
            if raw.isEmpty || asciiLower(raw) == "self" {
                file = "self"
                activeCallerLabelSearchEligible = command == "sub"
            }
            else {
                activeCallerLabelSearchEligible = false
                let value = try ScriptExpression.parse(raw).readOnly(in: step.storage, rejectingMutation: "mutating_module_selector_outside_profile")
                guard case .string(let string) = value else { throw ResourceError.rejected("non_string_module_selector") }
                file = string
            }
            if asciiLower(file) != "self" {
                guard var activeRepository = step.repository else { throw ResourceError.rejected("module_catalog_required") }
                defer { step.repository = activeRepository }
                let logical = try activeRepository.catalog.resourcePath(file, currentSourceFile: record.location.sourceFile)
                pendingModuleCandidates = try activeRepository.catalog.variants(for: logical)
                step.nextProgram = try activeRepository.load(logical)
            }
        }
        let label = try step.callLabel()
        var destination: Int
        var activeCallerLabelResolved = false
        do {
            destination = try step.nextProgram.label(label)
        } catch ResourceError.rejected(let issue)
            where issue == "unresolved_same_file_target" && activeCallerLabelSearchEligible {
            // Helper callbacks may target the active caller with a
            // one-operand call or a self selector plus parameters.
            // Never search the full catalog; only one active caller
            // with an exact label match is eligible.
            var matches: [(program: ScriptProgram, index: Int)] = []
            var seen = Set<String>()
            for frame in step.storage.frames.reversed() {
                guard let caller = frame.returnProgram else { continue }
                let identity = caller.document.source.relativePath + "\0" + caller.document.source.sha256
                guard seen.insert(identity).inserted else { continue }
                do {
                    let index = try caller.label(label)
                    matches.append((caller, index))
                } catch ResourceError.rejected(let callerIssue)
                    where callerIssue == "unresolved_same_file_target" {
                    continue
                } catch ResourceError.rejected(let callerIssue)
                    where callerIssue == "ambiguous_same_file_target" {
                    throw ResourceError.rejected("active_caller_label_ambiguous")
                }
            }
            guard matches.count == 1 else {
                throw ResourceError.rejected(matches.isEmpty
                    ? "unresolved_same_file_target" : "active_caller_label_ambiguous")
            }
            step.nextProgram = matches[0].program
            destination = matches[0].index
            activeCallerLabelResolved = true
        }
        if command != "jmp" {
            guard step.nextProgram.ancestors[destination].isEmpty else { throw ResourceError.rejected("call_target_inside_control_block") }
            guard step.storage.frames.count < maximumFrames else { throw ResourceError.rejected("call_frame_limit") }
            var parameters = Array(repeating: Int32(0),count: 16)
            var objectNames: [Data: UInt64] = [:]
            var strings = Array(repeating: "",count: 16)
            var arguments = try record.fields.indices.dropFirst(2).map { try record.field($0) }
            if command == "subp" {
                // The native subp path merges the tail before shared evaluation.
                while arguments.last == "" { arguments.removeLast() }
                if arguments.count > 1 { arguments = [arguments.joined(separator: ",")] }
            }
            var unboundCallNameStringFallbacks = 0
            for (slot, raw) in arguments.enumerated() {
                if raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t")).isEmpty { continue }
                let expression = try ScriptExpression.parseCallArgument(raw)
                let value: ScriptValue
                do {
                    value = try expression.evaluate(read: { name in
                        if asciiLower(name) == "selffilename",
                           let source = step.repository?.catalog.reference(forPhysical: program.document.source.relativePath) {
                            return .string(source.logicalPath)
                        }
                        return try step.storage.read(name)
                    },
                        write: { _,_ in throw ResourceError.rejected("mutating_call_parameter_outside_profile") },
                        readIndexed: { [storage = step.storage] in try storage.readIndexed($0,$1) })
                } catch ResourceError.unboundScalarNameSHA256(let digest) {
                    // Static fifth-title call evidence routes type-4 parameters to ParamStr.
                    // Preserve only a bare unresolved identifier as a string candidate;
                    // compound expressions and other unknown names still stop.
                    guard case .name = expression,
                          raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
                             .range(of: #"^[\p{L}_][\p{L}\p{N}_]*$"#,
                                    options: .regularExpression) != nil else {
                        throw ResourceError.unboundScalarNameSHA256(digest)
                    }
                    value = .string(raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t")))
                    unboundCallNameStringFallbacks += 1
                }
                switch value {
                case .integer(let integer):
                    parameters[slot] = integer
                    // Script calls also use decimal literals as textual label components.
                    let paddedDecimal = raw.utf8.count > 1 && raw.hasPrefix("0")
                        && raw.utf8.allSatisfy { (48...57).contains($0) }
                    strings[slot] = raw.hasPrefix("$") || paddedDecimal ? raw : String(integer)
                case .string(let string):
                    guard string.utf8.count <= ScriptTextLimits.maximumValueBytes else { throw ResourceError.rejected("call_string_parameter_limit") }
                    strings[slot] = string
                    parameters[slot] = ScriptExpression.integerTextCache(string) ?? 0
                case .object(let handle):
                    guard step.storage.isAliasTarget(handle) else {
                        throw ResourceError.rejected("object_call_parameter_outside_profile")
                    }
                    let name: String
                    switch try ScriptExpression.parse(raw) {
                    case .name(let identifier):
                        name = identifier
                    case .indexed where step.storage.messages[handle] != nil || step.storage.tables[handle] != nil:
                        // The message setup routine resolves ParamStr[0] to
                        // an object alias. Capture the evaluated element here.
                        name = raw
                    default:
                        throw ResourceError.rejected("object_call_parameter_outside_profile")
                    }
                    strings[slot] = name
                    objectNames[Data(asciiLower(name).utf8)] = handle
                }
            }
            if let localized = step.repository?.catalog.firstChinese?.dialog(record.location, original: strings[0]),
               ["@@!dialogshowanswer", "@@!dialogshowmessage", "@@!dialogkeepmessageenable"].contains(asciiLower(label)) {
                strings[0] = localized
            }
            step.storage.frames.append(ScriptFrame(returnIndex: pc+1,returnProgram: program,entryLabel: label,parameterCount: Int32(arguments.count),integerParameters: parameters,objectParameterNames: objectNames,stringParameters: strings))
            let callAction = activeCallerLabelResolved ? "ancestor_module_call_candidate" :
                (Data(step.nextProgram.document.source.relativePath.utf8) == Data(program.document.source.relativePath.utf8)
                    ? "local_call" : "module_call")
            step.action = unboundCallNameStringFallbacks > 0
                ? "\(callAction)_unbound_name_string_candidate" : callAction
        } else {
            let sameProgram = step.nextProgram.document.source.relativePath == program.document.source.relativePath
            if sameProgram {
                let frame = step.storage.frames.count - 1
                let destinationScopes = program.ancestors[destination]
                guard step.storage.frames[frame].controls.starts(with: destinationScopes) else {
                    throw ResourceError.rejected("jump_crosses_control_scope")
                }
                for exited in step.storage.frames[frame].controls.dropFirst(destinationScopes.count) {
                    step.storage.frames[frame].forPlans.removeValue(forKey: exited)
                    step.storage.frames[frame].ifConditions.removeValue(forKey: exited)
                }
                step.storage.frames[frame].controls = destinationScopes
                step.action = "local_jump"
            } else {
                // SelectReturn and BranchReturn each leave a single case
                // in the dispatcher. Do not carry that source-local block
                // into the top-level label of another program.
                let active = step.storage.frames.count - 1
                if step.storage.isTitle02, step.storage.frames[active].controls.count == 1,
                   let control = step.storage.frames[active].controls.last, program.blocks[control]?.family == "case",
                   SecondTitleProfile.leavesRouteCase(record.location,
                       from: program.document.records[control].location,
                       to: step.nextProgram.document.records[destination].location) {
                    step.storage.frames[active].controls.removeLast()
                }
                guard (!step.storage.isTitle02 || step.storage.frames.last?.controls.isEmpty == true),
                      step.nextProgram.ancestors[destination].isEmpty else {
                    throw ResourceError.rejected("jump_crosses_control_scope")
                }
                let frame = step.storage.frames.count - 1
                for exited in step.storage.frames[frame].controls {
                    step.storage.frames[frame].forPlans.removeValue(forKey: exited)
                    step.storage.frames[frame].ifConditions.removeValue(forKey: exited)
                }
                step.storage.frames[frame].controls = []
                step.storage.frames[frame].entryLabel = label
                step.action = "module_jump_candidate"
            }
        }
        step.next = destination
    }

    mutating func returnFromCall(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(0)
        guard step.storage.frames.count > 1, let frame = step.storage.frames.last,
              let destination = frame.returnIndex else {
            throw ResourceError.rejected("root_return_outside_profile")
        }
        guard let returnProgram = frame.returnProgram else { throw ResourceError.rejected("missing_return_source_snapshot") }
        step.nextProgram = returnProgram
        step.action = Data(step.nextProgram.document.source.relativePath.utf8) == Data(program.document.source.relativePath.utf8) ? "local_return" : "module_return"
        if let suspended = timerReturn, suspended.depth == step.storage.frames.count {
            phase = suspended.phase
            clickWaitRemaining = suspended.clickWait
            clickWaitInitial = suspended.clickInitial
            timerReturn = nil
        }
        if stopCallbackFrameDepth == step.storage.frames.count {
            stopCallbackFrameDepth = nil
            pendingButton = nil
            pendingClick = false
            pendingLoadEscape = false
            pendingAlbumViewerKey = nil
            pendingDialogueLogNavigation = nil
            pendingDialogueLogWheel = nil
            barInputCallbackActive = false
            callbackElapsedTicks = nil
            pointerPosition = nil
            if stopCallback != nil { phase = .waitingForEvent }
        }
        if let saved = step.storage.frames.last?.savedReturnScalars {
            try step.storage.applySavedResultScalars(saved)
        }
        if allowLabelProgressCandidate, step.storage.frames.last?.completedLineReturnCandidate == true, destination > 0 {
            step.labelProgressReturnedLine = (returnProgram, destination - 1)
        }
        step.storage.releaseLocalMessages(fromFrame: step.storage.frames.count - 1)
        step.storage.frames.removeLast(); step.next = destination
    }
}
