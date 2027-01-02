import Foundation

extension ScriptMachine {
    private static func isSaveScopedTimer(_ timer: ScriptStorage.TimerObject) -> Bool {
        if !timer.enabled && timer.elapsed == 0 && timer.callback == nil && timer.argument.isEmpty { return true }
        return timer.hasSupportedActiveSaveState
    }

    static func liveObjectParametersAreRepresentable(_ frame: ScriptFrame, storage: ScriptStorage) -> Bool {
        guard !frame.objectParameterNames.isEmpty else { return true }
        guard let parameterCount = frame.parameterCount, (0...16).contains(parameterCount),
              let strings = frame.stringParameters, strings.count == 16 else { return false }
        let serializedNames = strings.prefix(Int(parameterCount)).map { Data(asciiLower($0).utf8) }
        return frame.objectParameterNames.allSatisfy { name, handle in
            serializedNames.contains(name) && storage.isAliasTarget(handle)
        }
    }

    private static func savedScopeName(_ handles: [UInt64], storage: ScriptStorage, frame: ScriptFrame,
                                       checkpointScope: CheckpointScope? = nil,
                                       firstTitle: Bool = false) throws -> String? {
        guard !handles.isEmpty else { return nil }
        guard handles.count == 1, let handle = handles.first else {
            throw ResourceError.rejected("save_scope_selector_count_outside_profile")
        }
        if handle == ScriptStorage.effectHandle { return "eff" }
        if handle == ScriptStorage.systemHandle { return "sys" }
        if handle == ScriptStorage.replacementHandle { return "rep" }
        if let checkpointScope, handle == checkpointScope.handle { return checkpointScope.rawValue }
        let isSaveableTimer = storage.timers[handle].map(Self.isSaveScopedTimer) ?? false
        guard storage.tables[handle] != nil || storage.lists[handle] != nil ||
                  storage.images[handle] != nil || storage.movies[handle] != nil || isSaveableTimer ||
                  (firstTitle && isFirstDialogueScope(handle, in: storage)) else {
            if storage.timers[handle] != nil {
                throw ResourceError.rejected("save_scope_active_timer_outside_profile")
            }
            let kinds = [
                storage.images[handle] != nil ? "image" : nil,
                storage.buttons.contains(handle) ? "button" : nil,
                storage.messages[handle] != nil ? "message" : nil,
                storage.soundChannels[handle] != nil ? "sound" : nil,
                storage.timers[handle] != nil ? "timer" : nil,
                storage.movies[handle] != nil ? "movie" : nil,
                storage.bars[handle] != nil ? "bar" : nil
            ].compactMap { $0 }.joined(separator: ",")
            let object = ScriptValue.object(handle)
            let globalKeys = storage.global.compactMap { key, binding in
                binding.elements.contains(object) ? key.sha256Hex : nil
            }.sorted().prefix(8).joined(separator: ",")
            let localKeys = frame.locals.compactMap { key, binding in
                binding.elements.contains(object) ? key.sha256Hex : nil
            }.sorted().prefix(8).joined(separator: ",")
            throw ResourceError.rejected(
                "save_scope_object_type_outside_profile:handle=\(String(handle, radix: 16)):object_kinds=\(kinds.isEmpty ? "none" : kinds):global_key_sha256=\(globalKeys):local_key_sha256=\(localKeys)")
        }
        let matches = storage.global.filter { _, binding in
            binding.elements.count == 1 && binding.first == .object(handle)
        }
        let identifierPattern = #"^(?:#[a-z_0-9]+|[a-z_][a-z_0-9]*)$"#
        if matches.count == 1, let key = matches.first?.key,
           !storage.globalObjectAliases.contains(key), frame.locals[key] == nil,
           let name = String(data: key, encoding: .utf8),
           name.range(of: identifierPattern, options: .regularExpression) != nil {
            return name
        }
        if matches.isEmpty {
            let indexedMatches: [(key: Data, index: Int)] = storage.global.flatMap { key, binding -> [(key: Data, index: Int)] in
                guard !storage.globalObjectAliases.contains(key), frame.locals[key] == nil,
                      binding.elements.count > 1 else { return [] }
                return binding.elements.indices.compactMap { idx in
                    binding.elements[idx] == .object(handle) ? (key, idx) : nil
                }
            }
            if indexedMatches.count == 1, let match = indexedMatches.first,
               let name = String(data: match.key, encoding: .utf8),
               name.range(of: identifierPattern, options: .regularExpression) != nil {
                return "\(name)[\(match.index)]"
            }
        }
        throw ResourceError.rejected("save_scope_table_identity_ambiguous")
    }

    static func restoredScope(_ name: String?, storage: ScriptStorage, frame: ScriptFrame,
                              checkpointScope: CheckpointScope? = nil,
                              slotHeaderVersion: Int32 = 10, firstTitle: Bool = false) throws -> [UInt64] {
        guard let name else { return [] }
        let loweredName = asciiLower(name)
        if let checkpointScope,
           loweredName == checkpointScope.rawValue ||
            (slotHeaderVersion == 11 && loweredName == "0_\(checkpointScope.rawValue),0") {
            return [checkpointScope.handle]
        }
        // V11 routine scopes use the observed self-reference spelling from
        // SaveVariableArrays. Resolve only an exact, unique object identity;
        // frame restoration remains an inferred candidate until method use is checked.
        if slotHeaderVersion == 11, loweredName.hasPrefix("0_") {
            let fields = loweredName.dropFirst(2).split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count == 2, let index = Int32(fields[1]), index >= 0,
                  String(fields[0]).range(of: #"^(?:#[a-z_0-9]+|[a-z_][a-z_0-9]*)$"#, options: .regularExpression) != nil else {
                throw ResourceError.rejected("saved_v11_scope_reference_outside_profile")
            }
            let objectName = String(fields[0])
            let handle: UInt64
            if ["sys", "eff", "rep"].contains(objectName) {
                guard index == 0 else { throw ResourceError.rejected("saved_v11_scope_reference_outside_profile") }
                guard case .object(let builtin) = try storage.read(objectName) else {
                    throw ResourceError.rejected("saved_v11_scope_reference_identity_unverified")
                }
                handle = builtin
            } else {
                let key = Data(objectName.utf8)
                // This field is an owned-object identity reference, not a script
                // indexed read. A singleton list handle can be valid here even
                // when the source variable was not declared as an explicit array.
                guard index == 0, frame.locals[key] == nil,
                      let binding = storage.global[key], binding.elements.count == 1,
                      case .object(let globalObject) = binding.elements[0] else {
                    throw ResourceError.rejected("saved_v11_scope_reference_identity_unverified")
                }
                handle = globalObject
            }
            guard try savedScopeName([handle], storage: storage, frame: frame,
                                     checkpointScope: checkpointScope) == objectName else {
                throw ResourceError.rejected("saved_v11_scope_reference_identity_unverified")
            }
            return [handle]
        }
        switch loweredName {
        case "eff": return [ScriptStorage.effectHandle]
        case "sys": return [ScriptStorage.systemHandle]
        case "rep": return [ScriptStorage.replacementHandle]
        default:
            if loweredName.hasSuffix("]") {
                let parts = loweredName.split(separator: "[", maxSplits: 1, omittingEmptySubsequences: false)
                if parts.count == 2, let index = Int(parts[1].dropLast()), index >= 0 {
                    let key = Data(String(parts[0]).utf8)
                    guard frame.locals[key] == nil, !storage.globalObjectAliases.contains(key),
                          let binding = storage.global[key], binding.elements.count > 1,
                          binding.elements.indices.contains(index),
                          case .object(let handle) = binding.elements[index],
                          storage.tables[handle] != nil || storage.lists[handle] != nil || storage.images[handle] != nil ||
                              storage.movies[handle] != nil ||
                              (storage.timers[handle].map(Self.isSaveScopedTimer) ?? false),
                          try savedScopeName([handle], storage: storage, frame: frame) == loweredName else {
                        throw ResourceError.rejected("saved_routine_scope_outside_profile")
                    }
                    return [handle]
                }
            }
            let key = Data(loweredName.utf8)
            let dialogue = firstTitle && slotHeaderVersion == 10 && loweredName == "messagetext"
            guard frame.locals[key] == nil, !storage.globalObjectAliases.contains(key),
                  let binding = storage.global[key], binding.elements.count == 1,
                  case .object(let handle) = binding.first,
                  storage.tables[handle] != nil || storage.lists[handle] != nil || storage.images[handle] != nil ||
                      storage.movies[handle] != nil ||
                      (dialogue && isFirstDialogueScope(handle, in: storage)) ||
                      (storage.timers[handle].map(Self.isSaveScopedTimer) ?? false),
                  try savedScopeName([handle], storage: storage, frame: frame, firstTitle: dialogue) == loweredName else {
                throw ResourceError.rejected("saved_routine_scope_outside_profile")
            }
            return [handle]
        }
    }

    static func stageSavedDialogueLog(_ prefix: SaveStatePrefix?, state: Data,
                                     location: ScriptLocation, storage: inout ScriptStorage) throws {
        guard let prefix else { return }
        try prefix.requireEmptyInactiveDialogueLogRecords()
        let entries = try prefix.decodedDialogueLog(in: state)
        let byteCount = entries.reduce(0) {
            $0 + $1.speaker.utf8.count + $1.text.utf8.count + $1.voice.utf8.count + $1.extra.utf8.count
        }
        guard byteCount <= 16 * 1024 * 1024 else {
            throw ResourceError.rejected("saved_dialogue_log_budget")
        }
        // The serialized ring is read newest-first, while the live log appends
        // oldest-to-newest and resolves ?g,0 from its end.
        storage.dialogueLogEntries = entries.reversed().map {
            .init(location: location, speaker: $0.speaker, text: $0.text, voice: $0.voice,
                 extra: $0.extra, integerFields: $0.integerFields)
        }
        storage.dialogueLogBytes = byteCount
    }

    /// Serialize the thread of a timed wait with resolved call sites. Other engine state
    /// belongs to subsequent sections of the save stream.
    package func encodeTimedWaitThread(scriptPath requestedPath: String? = nil, readerOpaqueFields: Data,
                                      allowsIndexedLocals: Bool = false, slotHeaderVersion: Int32 = 10) throws -> Data {
        guard let wait = liveSaveWait else {
            throw ResourceError.rejected("save_thread_live_wait_outside_profile")
        }
        let checkpointScope = wait.mode == 0 ? Self.checkpointScope(at: program.document.records[wait.commandIndex]) : nil
        let label: String
        if wait.command == "jmp", systemTaskEntryLabel == "@@!Quit" {
            label = "@@!Quit"
        } else if let entryLabel = storage.frames.last?.entryLabel {
            label = entryLabel
        } else {
            // A root launched without an explicit entry can still encode a
            // relative cursor against a unique preceding label in its source.
            let records = program.document.records
            let waitSource = records[pc - 1].location
            guard storage.frames.count == 1,
                  let index = records.indices.prefix(pc - 1).last(where: {
                      let record = records[$0]
                      return record.kind == .label && record.location.sourceFile == waitSource.sourceFile &&
                          record.location.sourceSHA256 == waitSource.sourceSHA256
                  }), let name = records[index].identifier,
                  try program.label("@@" + name) == index else {
                throw ResourceError.rejected("save_thread_live_entry_label_unavailable")
            }
            label = "@@" + name
        }
        let firstTitle = slotHeaderVersion == 10 && usesFirstTitleWindow
        for (index, frame) in storage.frames.enumerated() {
            let scopeIssue: String?
            do {
                _ = try Self.savedScopeName(frame.tableScope, storage: storage, frame: frame,
                    checkpointScope: index == storage.frames.count - 1 ? checkpointScope : nil, firstTitle: firstTitle)
                scopeIssue = nil
            }
            catch { scopeIssue = String(describing: error) }
            guard frame.savedReturnScalars == nil, scopeIssue == nil else {
                throw ResourceError.rejected(
                    "save_thread_live_frame_outside_profile: frame=\(index) controls=\(frame.controls.count) scope=\(frame.tableScope.count) scope_handles=\(frame.tableScope.map { String($0, radix: 16) }.joined(separator: ",")) scope_issue=\(scopeIssue ?? "none") return_scalars=\(frame.savedReturnScalars != nil)")
            }
        }
        for (index, frame) in storage.frames.enumerated() {
            guard (allowsIndexedLocals || (frame.locals.isEmpty && frame.objectAliases.isEmpty && (frame.parameterCount ?? 0) == 0)),
                  Self.liveObjectParametersAreRepresentable(frame, storage: storage) else {
                let keys = frame.objectParameterNames.keys.map(\.sha256Hex).sorted().joined(separator: ",")
                throw ResourceError.rejected(
                    "save_thread_live_bindings_outside_profile:frame=\(index):locals=\(frame.locals.count):object_aliases=\(frame.objectAliases.count):object_parameters=\(frame.objectParameterNames.count):object_parameter_key_sha256=\(keys)")
            }
        }
        let anchor = program.document.records[try program.label(label)].location
        let scriptPath: String
        if let catalog = repositoryForPreparation?.catalog {
            guard let path = requestedPath ?? catalog.reference(forPhysical: anchor.sourceFile)?.logicalPath else {
                throw ResourceError.rejected("save_thread_live_reader_source_mismatch")
            }
            scriptPath = path
            let reference = try catalog.resolve(scriptPath)
            guard reference.sourceFile.utf8.elementsEqual(anchor.sourceFile.utf8),
                  reference.sourceSHA256 == anchor.sourceSHA256 else {
                throw ResourceError.rejected("save_thread_live_reader_source_mismatch")
            }
        } else {
            scriptPath = requestedPath ?? anchor.sourceFile
            guard try ScriptModuleCatalog.key(scriptPath) == ScriptModuleCatalog.key(anchor.sourceFile) else {
                throw ResourceError.rejected("save_thread_live_reader_source_mismatch")
            }
        }
        let fields = try program.savedReaderFields(commandIndex: wait.commandIndex, anchor: anchor,
                                                   afterWaitCommand: wait.mode == 0 ? nil : wait.command)
        let replacements = try storage.replacementOrder.map { key -> (String, String, Int32) in
            guard let rule = storage.replacementRules[key], rule.key.hasPrefix("^") || slotHeaderVersion == 11 else {
                throw ResourceError.rejected("saved_reader_replacement_outside_profile")
            }
            return (rule.key, rule.value, 0)
        }
        let reader = try SaveReaderCursor.encodeRecord(relativeLine: fields.line, utf16Position: fields.position,
            replaceEnableByte: replacements.isEmpty ? 0 : 1, opaqueFields: readerOpaqueFields, lineBuffer: fields.text,
            scriptPath: scriptPath, label: String(label.dropFirst(2)), textPrefix: storage.exceptTextPrefix ?? "",
            emptyLineText: storage.noWordLineText ?? "", replacements: replacements)
        func sourceAnchor(_ script: ScriptProgram, _ frame: ScriptFrame, _ position: Int) throws -> (String, Int) {
            let records = script.document.records
            guard records.indices.contains(position) else { throw ResourceError.rejected("save_frame_anchor_unavailable") }
            let location = records[position].location
            let limit = min(position, frame.controls.first ?? position)
            func matches(_ index: Int) -> Bool {
                let candidate = records[index].location
                return index <= limit && candidate.sourceFile == location.sourceFile &&
                    candidate.sourceSHA256 == location.sourceSHA256
            }
            if let label = frame.entryLabel, let index = try? script.label(label), matches(index) {
                return (label, index)
            }
            for index in (0...limit).reversed() where records[index].kind == .label && matches(index) {
                guard let identifier = records[index].identifier else { continue }
                let label = "@@" + identifier
                if (try? script.label(label)) == index { return (label, index) }
            }
            throw ResourceError.rejected("save_frame_source_anchor_unavailable")
        }
        let routines = try storage.frames.enumerated().map { index, frame in
            let active = index == storage.frames.count - 1
            var blocks: [Data] = []
            if index > 0 {
                guard let caller = frame.returnProgram, let destination = frame.returnIndex,
                      destination > 0, caller.document.records.indices.contains(destination) else {
                    throw ResourceError.rejected("save_thread_live_return_outside_profile: frame=\(index) missing_caller_or_destination")
                }
                let (callerLabel, callerAnchorIndex) = try sourceAnchor(caller, storage.frames[index - 1], destination - 1)
                let callRecord = caller.document.records[destination - 1]
                let prefix: String?
                if callRecord.kind == .empty, let text = storage.noWordLineText,
                   SaveReaderCursor.blankLinePrefixLabel(text) == frame.entryLabel, frame.parameterCount == nil {
                    prefix = text
                } else if callRecord.command.map(asciiLower) == "sub" {
                    prefix = nil
                } else if callRecord.kind == .lineTag, frame.completedLineReturnCandidate {
                    prefix = nil
                } else {
                    throw ResourceError.rejected("save_thread_live_return_outside_profile: frame=\(index) call_record=\(callRecord.kind.rawValue)")
                }
                let call = callRecord.location
                let callerAnchor = caller.document.records[callerAnchorIndex].location
                guard let source = caller.sources[Data(call.sourceFile.utf8)] else {
                    throw ResourceError.rejected("save_thread_live_return_outside_profile")
                }
                let path: String
                if call.sourceFile == anchor.sourceFile, call.sourceSHA256 == anchor.sourceSHA256 {
                    path = scriptPath
                } else if let catalog = repositoryForPreparation?.catalog,
                          let entry = catalog.reference(forPhysical: call.sourceFile) {
                    path = entry.logicalPath
                    let reference = try catalog.resolve(path)
                    guard reference.sourceFile == call.sourceFile, reference.sourceSHA256 == call.sourceSHA256 else {
                        throw ResourceError.rejected("save_thread_live_return_source_mismatch")
                    }
                } else {
                    throw ResourceError.rejected("save_thread_live_return_outside_profile")
                }
                let end = prefix == nil ? call.byteOffset + call.byteLength : call.byteOffset
                let position = source.location(end..<end, line: call.lineNumber)
                let fields = try SaveReaderCursor.sourceRecordFields(position: position, anchor: callerAnchor, source: source)
                guard let cursorPosition = Int32(exactly: prefix?.utf16.count ?? Int(fields.position)) else {
                    throw ResourceError.rejected("save_thread_live_return_outside_profile")
                }
                blocks = [try SaveReaderCursor.ControlBlock.encode(rawState: 1,
                    rawValueAt38: fields.line, rawValueAt3C: cursorPosition,
                    strings: [path, String(callerLabel.dropFirst(2))] + Array(repeating: "", count: 8))]
            }
            if !frame.controls.isEmpty {
                let frameProgram: ScriptProgram
                let framePosition: Int
                if active {
                    frameProgram = program; framePosition = pc
                } else {
                    let child = storage.frames[index + 1]
                    guard let caller = child.returnProgram, let destination = child.returnIndex else {
                        throw ResourceError.rejected("save_active_if_frame_unavailable")
                    }
                    frameProgram = caller; framePosition = destination
                }
                guard frameProgram.document.records.indices.contains(framePosition),
                      frameProgram.ancestors[framePosition] == frame.controls else {
                    throw ResourceError.rejected("save_active_if_frame_unavailable")
                }
                let (frameLabel, frameAnchorIndex) = try sourceAnchor(frameProgram, frame, framePosition)
                let frameAnchor = frameProgram.document.records[frameAnchorIndex].location
                for start in frame.controls {
                    guard let block = frameProgram.blocks[start], block.family == "if", block.conditionalShapeSupported,
                          let condition = frame.ifConditions[start], (0...1).contains(condition),
                          framePosition != block.conditionalElse,
                          condition == (block.conditionalElse.map { framePosition > $0 } == true ? 0 : 1),
                          start > frameAnchorIndex else {
                        throw ResourceError.rejected("save_active_if_outside_profile")
                    }
                    let opening = frameProgram.document.records[start].location
                    guard opening.sourceFile == frameAnchor.sourceFile, opening.sourceSHA256 == frameAnchor.sourceSHA256,
                          !frameProgram.document.records[(frameAnchorIndex + 1)..<start].contains(where: {
                              $0.kind == .label && $0.location.sourceFile == frameAnchor.sourceFile
                          }), let source = frameProgram.sources[Data(opening.sourceFile.utf8)] else {
                        throw ResourceError.rejected("save_active_if_anchor_ambiguous")
                    }
                    let path: String
                    if let catalog = repositoryForPreparation?.catalog,
                       let entry = catalog.reference(forPhysical: opening.sourceFile) {
                        let resolved = try catalog.resolve(entry.logicalPath)
                        guard resolved.sourceFile == opening.sourceFile, resolved.sourceSHA256 == opening.sourceSHA256 else {
                            throw ResourceError.rejected("save_active_if_source_mismatch")
                        }
                        path = entry.logicalPath
                    } else if opening.sourceFile == anchor.sourceFile && opening.sourceSHA256 == anchor.sourceSHA256 {
                        path = scriptPath
                    } else {
                        throw ResourceError.rejected("save_active_if_source_mismatch")
                    }
                    let end = opening.byteOffset + opening.byteLength
                    let position = source.location(end..<end, line: opening.lineNumber)
                    let controlFields = try SaveReaderCursor.sourceRecordFields(position: position, anchor: frameAnchor, source: source)
                    blocks.append(try SaveReaderCursor.ControlBlock.encode(rawState: 2,
                        rawValueAt38: controlFields.line, rawValueAt3C: controlFields.position,
                        strings: [path, String(frameLabel.dropFirst(2)), String(condition)] + Array(repeating: "", count: 7)))
                }
            }
            var scope = Array(repeating: "", count: 16)
            if let name = try Self.savedScopeName(frame.tableScope, storage: storage, frame: frame,
                checkpointScope: active ? checkpointScope : nil, firstTitle: firstTitle) { scope[0] = name }
            return try SaveReaderCursor.Routine.encode(scope: scope,
                rawState: active ? wait.mode : 0, waitTime: active ? wait.remaining : 0,
                skipTime: active ? wait.initial : 0, channel: 0,
                jumpLabel: "", eventLabel: active ? (wait.stopLabel ?? "") : "", eventName: "", resultSnapshot: nil, controlBlocks: blocks)
        }
        return try SaveReaderCursor.encodeThread(routines: routines, reader: reader)
    }

    /// Verify return cursors and active controls against the live, pinned
    /// execution frames before combining with donor state. This is a local
    /// structural check, not a claim about original-engine save equivalence.
    package func validateTimedWaitReturnCursors(_ thread: Data, slotHeaderVersion: Int32 = 10) throws {
        guard var pinned = repositoryForPreparation else { throw ResourceError.rejected("save_thread_catalog_required") }
        let cursor = try SaveReaderCursor(threadState: thread)
        guard cursor.routines.count == storage.frames.count else {
            throw ResourceError.rejected("save_thread_roundtrip_frame_count")
        }
        let emptyPrefix = try cursor.emptyLineText.utf16Text(in: thread)
        var callers: [(program: ScriptProgram, index: Int, anchor: ScriptLocation)] = []
        for index in 1..<storage.frames.count {
            let frame = storage.frames[index]
            guard let block = cursor.routines[index].controlBlocks.first, block.rawState == 1,
                  let caller = frame.returnProgram, let expected = frame.returnIndex,
                  caller.document.records.indices.contains(expected) else {
                throw ResourceError.rejected("save_thread_roundtrip_return_missing: frame=\(index)")
            }
            let (_, resolved, source, anchor, _, _) = try SaveReaderCursor.routineReturnPosition(
                block, in: thread, repository: &pinned, emptyLineText: emptyPrefix,
                slotHeaderVersion: slotHeaderVersion)
            guard let resolved else {
                throw ResourceError.rejected("save_thread_roundtrip_return_unresolved: frame=\(index)")
            }
            let mapped = try Self.mapSavedPosition((source, resolved, anchor), to: caller)
            guard mapped.index == expected else {
                throw ResourceError.rejected("save_thread_roundtrip_return_mismatch: frame=\(index)")
            }
            if frame.completedLineReturnCandidate, expected > 0,
               [.empty, .lineTag].contains(caller.document.records[expected - 1].kind) {
                // Exercise the same frame reconstruction used by loading,
                // before any unrelated global-object template is required.
                let callee = index + 1 < storage.frames.count
                    ? storage.frames[index + 1].returnProgram : program
                guard let callee, let label = frame.entryLabel else {
                    throw ResourceError.rejected("save_thread_blank_call_context_unavailable")
                }
                let entry = callee.document.records[try callee.label(label)].location
                var prefixStorage = storage
                prefixStorage.frames = Array(storage.frames.prefix(index))
                var savedLocals = frame.locals
                if let parameterCount = frame.parameterCount, parameterCount != 0 {
                    let keys = ["paramcount", "paramint", "paramstr"].map { Data($0.utf8) }
                    guard frame.returnIndex != nil, (0...16).contains(parameterCount),
                          let integers = frame.integerParameters, integers.count == 16,
                          let strings = frame.stringParameters, strings.count == 16,
                          keys.allSatisfy({ savedLocals[$0] == nil }) else {
                        throw ResourceError.rejected("save_thread_roundtrip_call_parameter_shape: frame=\(index)")
                    }
                    savedLocals[keys[0]] = .init(elements: [.integer(parameterCount)])
                    savedLocals[keys[1]] = .init(elements: integers.map(ScriptValue.integer))
                    savedLocals[keys[2]] = .init(elements: strings.map(ScriptValue.string))
                }
                try Self.stageSavedCall(callee: callee, anchor: entry, caller: caller,
                    returnIndex: expected, catalog: pinned.catalog, locals: savedLocals, storage: &prefixStorage)
                guard prefixStorage.frames.count == index + 1,
                      prefixStorage.frames.last?.returnIndex == expected,
                      prefixStorage.frames.last?.entryLabel == label,
                      prefixStorage.frames.last?.completedLineReturnCandidate == frame.completedLineReturnCandidate else {
                    throw ResourceError.rejected("save_thread_blank_call_roundtrip_mismatch")
                }
            }
            callers.append(mapped)
        }
        var staged = storage
        var controlRepository: ScriptRepository? = pinned
        for (index, caller) in callers.enumerated() {
            let allBlocks = cursor.routines[index].controlBlocks
            let blocks = index == 0 ? allBlocks : Array(allBlocks.dropFirst())
            try Self.stageSavedFrameControls(program: caller.program, index: caller.index, anchor: caller.anchor,
                blocks: blocks, state: thread, repository: &controlRepository, storage: &staged, frameIndex: index,
                slotHeaderVersion: slotHeaderVersion)
            guard staged.frames[index].controls == storage.frames[index].controls,
                  staged.frames[index].ifConditions == storage.frames[index].ifConditions else {
                throw ResourceError.rejected("save_thread_roundtrip_controls_mismatch: frame=\(index)")
            }
        }
        let active = try cursor.resolveResumeInstruction(in: thread, repository: &pinned,
                                                         slotHeaderVersion: slotHeaderVersion)
        let activePosition = try Self.mapSavedPosition((active.program, active.index, active.location), to: program)
        if let request = primarySaveRequest, activePosition.index != request.resumeIndex {
            throw ResourceError.rejected("primary_save_resume_instruction_mismatch: request=\(request.resumeIndex) actual=\(activePosition.index) wait=\(macExceptionBackupLiveWaitOverride?.commandIndex ?? -1)")
        }
        let last = storage.frames.count - 1
        let blocks = last == 0 ? cursor.routines[last].controlBlocks : Array(cursor.routines[last].controlBlocks.dropFirst())
        try Self.stageSavedFrameControls(program: program, index: activePosition.index, anchor: active.location,
            blocks: blocks, state: thread, repository: &controlRepository, storage: &staged, frameIndex: last,
            slotHeaderVersion: slotHeaderVersion)
        guard staged.frames[last].controls == storage.frames[last].controls,
              staged.frames[last].ifConditions == storage.frames[last].ifConditions else {
            throw ResourceError.rejected("save_thread_roundtrip_controls_mismatch: frame=\(last)")
        }
    }
}
