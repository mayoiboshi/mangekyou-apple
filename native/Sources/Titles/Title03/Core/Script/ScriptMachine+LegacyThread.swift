import Foundation

extension ScriptMachine {
    /// The root has no caller. Each subsequent routine starts with its own
    /// return block, captured from that frame's suspended caller program.
    package func encodeLegacyCallReturns() throws -> [Data] {
        guard let catalog = repositoryForPreparation?.catalog else { throw ResourceError.rejected("module_catalog_required") }
        var blocks: [Data] = []
        for (frameOffset, frame) in storage.frames.dropFirst().enumerated() {
            guard let caller = frame.returnProgram, let next = frame.returnIndex, next > 0,
                  next <= caller.document.records.count else {
                let callerSource = frame.returnProgram?.document.source.relativePath ?? "none"
                let callerSHA256 = frame.returnProgram?.document.source.sha256 ?? "none"
                throw ResourceError.rejected("legacy_return_block_context_unavailable:frame=\(frameOffset + 1)" +
                    ":caller=\(callerSource):caller_sha256=\(callerSHA256):return_index=\(frame.returnIndex ?? -1)")
            }
            blocks.append(try caller.encodeLegacyCallReturn(at: next - 1, catalog: catalog,
                blankLineTarget: frame.completedLineReturnCandidate ? frame.entryLabel : nil))
        }
        return blocks
    }

    /// Encode the live v5 call stack at a wait and its following TImoReader.
    /// Opaque reader bytes must come from an already parsed v5 state template.
    package func encodeLegacyTimedWaitThreadAndReader(
        scriptPath requestedPath: String? = nil,
        readerOpaqueFields: Data
    ) throws -> (thread: Data, reader: Data) {
        guard let wait = liveSaveWait, [2, 3, 4].contains(wait.mode),
              !storage.frames.isEmpty, storage.frames.count <= 1024,
              let activeFrame = storage.frames.last,
              readerOpaqueFields.count == 257,
              program.document.records.indices.contains(wait.commandIndex) else {
            throw ResourceError.rejected("legacy_live_wait_thread_outside_profile")
        }
        for (index, frame) in storage.frames.enumerated() {
            let scalarLocalsOnly = frame.locals.values.allSatisfy { binding in
                !binding.elements.isEmpty &&
                    (binding.elements.allSatisfy { if case .integer = $0 { return true }; return false } ||
                     binding.elements.allSatisfy { if case .string = $0 { return true }; return false })
            }
            let controlProgram = index == storage.frames.count - 1
                ? program : storage.frames[index + 1].returnProgram
            let controlFamilies = frame.controls.map { start in
                controlProgram?.blocks[start]?.family ?? "unknown"
            }.sorted().joined(separator: ",")
            let legacyIfControlsSupported = frame.controls.count <= 1024 &&
                frame.controls.allSatisfy { controlProgram?.blocks[$0]?.family == "if" } &&
                Set(frame.ifConditions.keys) == Set(frame.controls) && frame.forPlans.isEmpty
            guard legacyIfControlsSupported, scalarLocalsOnly, frame.objectAliases.isEmpty,
                  frame.objectParameterNames.isEmpty, frame.savedReturnScalars == nil,
                  frame.parameterCount == nil || frame.parameterCount == 0,
                  frame.integerParameters == nil || frame.integerParameters == Array(repeating: 0, count: 16),
                  frame.stringParameters == nil || frame.stringParameters == Array(repeating: "", count: 16) else {
                let unsupportedLocals = frame.locals.filter { _, binding in
                    binding.elements.isEmpty ||
                        !(binding.elements.allSatisfy { if case .integer = $0 { return true }; return false } ||
                          binding.elements.allSatisfy { if case .string = $0 { return true }; return false })
                }.sorted { $0.key.lexicographicallyPrecedes($1.key) }.prefix(8).map { key, binding in
                    let types = Set(binding.elements.map(\.typeName)).sorted().joined(separator: "+")
                    return "\(key.sha256Hex):\(types):count=\(binding.elements.count)"
                }.joined(separator: ",")
                throw ResourceError.rejected(
                    "legacy_live_wait_frame_outside_profile:index_\(index):controls=\(frame.controls.count):" +
                    "scalar_locals=\(scalarLocalsOnly ? 1 : 0):unsupported_locals=\(unsupportedLocals):" +
                    "object_aliases=\(frame.objectAliases.count):object_parameters=\(frame.objectParameterNames.count):" +
                    "saved_return=\(frame.savedReturnScalars == nil ? 0 : 1):parameter_count=\(frame.parameterCount.map(String.init) ?? "nil"):" +
                    "control_families=\(controlFamilies):if_conditions=\(frame.ifConditions.count):for_plans=\(frame.forPlans.count):" +
                    "integer_parameters=\(frame.integerParameters?.count ?? 0):" +
                    "integer_parameters_nonzero=\(frame.integerParameters?.filter { $0 != 0 }.count ?? 0):" +
                    "string_parameters=\(frame.stringParameters?.count ?? 0):" +
                    "string_parameters_nonempty=\(frame.stringParameters?.filter { !$0.isEmpty }.count ?? 0)")
            }
        }

        let record = program.document.records[wait.commandIndex]
        let command = record.command.map(asciiLower)
        let integerFields: [Int32]
        let textFields: [String]
        switch wait.mode {
        case 2:
            guard command == "stop", let stopLabel = wait.stopLabel else {
                throw ResourceError.rejected("legacy_live_stop_wait_outside_profile")
            }
            integerFields = [-1, -1, 0, 0]
            textFields = ["", stopLabel, ""]
        case 3:
            guard command == "wait", wait.remaining > 0 else {
                throw ResourceError.rejected("legacy_live_timed_wait_outside_profile")
            }
            integerFields = [wait.remaining, wait.remaining, 0, 0]
            textFields = ["", "", ""]
        case 4:
            guard command == "clk", wait.remaining == -1, wait.initial == -1 else {
                throw ResourceError.rejected("legacy_live_click_wait_outside_profile")
            }
            integerFields = [-1, -1, 0, 0]
            textFields = ["", "", ""]
        default:
            throw ResourceError.rejected("legacy_live_wait_state_unsupported")
        }

        let label: String
        if let entryLabel = activeFrame.entryLabel {
            label = entryLabel
        } else {
            guard storage.frames.count == 1,
                  let anchorIndex = program.document.records.indices.prefix(wait.commandIndex).last(where: {
                let candidate = program.document.records[$0]
                return candidate.kind == .label &&
                    candidate.location.sourceFile == record.location.sourceFile &&
                    candidate.location.sourceSHA256 == record.location.sourceSHA256
            }), let identifier = program.document.records[anchorIndex].identifier,
                  try program.label("@@" + identifier) == anchorIndex else {
                throw ResourceError.rejected("legacy_live_wait_entry_label_unavailable")
            }
            label = "@@" + identifier
        }
        let anchor = program.document.records[try program.label(label)].location
        let path: String
        if let catalog = repositoryForPreparation?.catalog {
            guard let logicalPath = requestedPath ?? catalog.reference(forPhysical: anchor.sourceFile)?.logicalPath else {
                throw ResourceError.rejected("legacy_live_reader_source_mismatch")
            }
            let resolved = try catalog.resolve(logicalPath)
            guard resolved.sourceFile == anchor.sourceFile, resolved.sourceSHA256 == anchor.sourceSHA256 else {
                throw ResourceError.rejected("legacy_live_reader_source_mismatch")
            }
            path = logicalPath
        } else {
            path = requestedPath ?? anchor.sourceFile
            guard try ScriptModuleCatalog.key(path) == ScriptModuleCatalog.key(anchor.sourceFile) else {
                throw ResourceError.rejected("legacy_live_reader_source_mismatch")
            }
        }
        guard let source = program.sources[Data(record.location.sourceFile.utf8)],
              source.sha256 == record.location.sourceSHA256 else {
            throw ResourceError.rejected("legacy_live_reader_source_mismatch")
        }
        let fields = try program.savedReaderFields(commandIndex: wait.commandIndex, anchor: anchor,
                                                   afterWaitCommand: command)
        let lineRange = try SaveReaderCursor.lineRange(record.location.lineNumber, in: source)
        let scalars = source.scalars
        let lineEndByte: Int
        if lineRange.isEmpty {
            lineEndByte = lineRange.lowerBound < scalars.count
                ? scalars[lineRange.lowerBound].bytes.lowerBound : source.data.count
        } else {
            lineEndByte = scalars[lineRange.upperBound - 1].bytes.upperBound
        }
        let lineEnd = source.location(lineEndByte..<lineEndByte, line: record.location.lineNumber)
        let commandEndByte = record.location.byteOffset + record.location.byteLength
        let commandEnd = source.location(commandEndByte..<commandEndByte, line: record.location.lineNumber)
        let lineBuffer = try SaveLegacyReader.consumedLineBytes(at: lineEnd, in: source)
        let consumed = try SaveLegacyReader.consumedLineBytes(at: commandEnd, in: source)
        guard lineBuffer.starts(with: consumed),
              let bytePosition = Int(exactly: consumed.count) else {
            throw ResourceError.rejected("legacy_live_reader_byte_position_mismatch")
        }
        let replacements = try storage.replacementOrder.map { key -> (String, String, Int32) in
            guard let rule = storage.replacementRules[key], rule.key.hasPrefix("^") else {
                throw ResourceError.rejected("legacy_live_reader_replacement_outside_profile")
            }
            return (rule.key, rule.value, 0)
        }
        let readerConfiguration = nativeCommandProfile == .title03
            ? try SaveLegacyReader.encodeRuntimeConfiguration(textPrefix: storage.exceptTextPrefix,
                emptyLinePrefix: storage.noWordLineText, replacementsEnabled: !replacements.isEmpty)
            : readerOpaqueFields
        let reader = try SaveLegacyReader.encodeRecord(scriptPath: path,
            label: String(label.dropFirst(2)), relativeLine: fields.line,
            lineBuffer: lineBuffer, bytePosition: bytePosition,
            opaqueFields: readerConfiguration, replacements: replacements)
        let returnBlocks = storage.frames.count == 1 ? [] : try encodeLegacyCallReturns()
        guard returnBlocks.count == storage.frames.count - 1 else {
            throw ResourceError.rejected("legacy_live_wait_return_block_count_mismatch")
        }
        // FUN_00550e30 and FUN_00550ea4 transfer the eight ANSI options.
        // Bind this supported if shape to the pinned command boundary.
        struct ActiveIfControl {
            let data: Data
            let sourcePath: String
            let label: String
            let relativeLine: Int32
            let bytePosition: Int32
            let condition: Int32
        }
        func sourceAnchor(_ script: ScriptProgram, frame: ScriptFrame,
                          position: Int) throws -> (label: String, index: Int) {
            let records = script.document.records
            guard records.indices.contains(position) else {
                throw ResourceError.rejected("legacy_live_control_anchor_unavailable")
            }
            let location = records[position].location
            let limit = min(position, frame.controls.first ?? position)
            func matches(_ index: Int) -> Bool {
                let candidate = records[index].location
                return index <= limit && candidate.sourceFile == location.sourceFile &&
                    candidate.sourceSHA256 == location.sourceSHA256
            }
            if let entryLabel = frame.entryLabel, let index = try? script.label(entryLabel), matches(index) {
                return (entryLabel, index)
            }
            for index in (0...limit).reversed() where records[index].kind == .label && matches(index) {
                guard let identifier = records[index].identifier else { continue }
                let label = "@@" + identifier
                if (try? script.label(label)) == index { return (label, index) }
            }
            throw ResourceError.rejected("legacy_live_control_source_anchor_unavailable")
        }
        func encodeActiveIfControls(frameIndex: Int, frame: ScriptFrame) throws -> [ActiveIfControl] {
            guard !frame.controls.isEmpty else { return [] }
            let frameProgram: ScriptProgram
            let framePosition: Int
            if frameIndex == storage.frames.count - 1 {
                frameProgram = program
                framePosition = pc
            } else {
                let child = storage.frames[frameIndex + 1]
                guard let caller = child.returnProgram, let destination = child.returnIndex else {
                    throw ResourceError.rejected("legacy_live_control_caller_position_unavailable")
                }
                frameProgram = caller
                framePosition = destination
            }
            guard frameProgram.document.records.indices.contains(framePosition),
                  frameProgram.ancestors[framePosition] == frame.controls else {
                throw ResourceError.rejected("legacy_live_control_ancestor_mismatch")
            }
            let (frameLabel, frameAnchorIndex) = try sourceAnchor(frameProgram, frame: frame,
                                                                  position: framePosition)
            let frameAnchor = frameProgram.document.records[frameAnchorIndex].location
            return try frame.controls.map { start in
                guard let block = frameProgram.blocks[start], block.family == "if",
                      block.conditionalShapeSupported,
                      let condition = frame.ifConditions[start], (0...1).contains(condition),
                      framePosition != block.conditionalElse,
                      condition == (block.conditionalElse.map { framePosition > $0 } == true ? 0 : 1),
                      start > frameAnchorIndex else {
                    throw ResourceError.rejected("legacy_live_control_if_state_unavailable")
                }
                let opening = frameProgram.document.records[start].location
                guard opening.sourceFile == frameAnchor.sourceFile,
                      opening.sourceSHA256 == frameAnchor.sourceSHA256,
                      !frameProgram.document.records[(frameAnchorIndex + 1)..<start].contains(where: {
                          $0.kind == .label && $0.location.sourceFile == frameAnchor.sourceFile
                      }), let controlSource = frameProgram.sources[Data(opening.sourceFile.utf8)],
                      controlSource.sha256 == opening.sourceSHA256 else {
                    throw ResourceError.rejected("legacy_live_control_if_anchor_ambiguous")
                }
                let sourcePath: String
                if let catalog = repositoryForPreparation?.catalog,
                   let entry = catalog.reference(forPhysical: opening.sourceFile) {
                    let resolved = try catalog.resolve(entry.logicalPath)
                    guard resolved.sourceFile == opening.sourceFile,
                          resolved.sourceSHA256 == opening.sourceSHA256 else {
                        throw ResourceError.rejected("legacy_live_control_if_source_mismatch")
                    }
                    sourcePath = entry.logicalPath.replacingOccurrences(of: "/", with: "\\")
                } else if opening.sourceFile == anchor.sourceFile &&
                            opening.sourceSHA256 == anchor.sourceSHA256 {
                    sourcePath = path.replacingOccurrences(of: "/", with: "\\")
                } else {
                    throw ResourceError.rejected("legacy_live_control_if_source_mismatch")
                }
                let end = opening.byteOffset + opening.byteLength
                let position = controlSource.location(end..<end, line: opening.lineNumber)
                let consumed = try SaveLegacyReader.consumedLineBytes(at: position, in: controlSource)
                let (difference, overflow) = opening.lineNumber.subtractingReportingOverflow(frameAnchor.lineNumber)
                guard !overflow, let relativeLine = Int32(exactly: difference),
                      let bytePosition = Int32(exactly: consumed.count) else {
                    throw ResourceError.rejected("legacy_live_control_if_cursor_bounds")
                }
                let encoded = try SaveLegacyThread.ControlBlock.encode(firstText: sourcePath,
                    runtimeState: 2, secondText: String(frameLabel.dropFirst(2)),
                    firstValue: relativeLine, secondValue: bytePosition,
                    strings: [String(condition)] + Array(repeating: "", count: 7))
                return ActiveIfControl(data: encoded, sourcePath: sourcePath,
                    label: String(frameLabel.dropFirst(2)), relativeLine: relativeLine,
                    bytePosition: bytePosition, condition: condition)
            }
        }
        let activeIfControls = try storage.frames.enumerated().map { index, frame in
            try encodeActiveIfControls(frameIndex: index, frame: frame)
        }
        let routines = try storage.frames.enumerated().map { index, frame in
            let active = index == storage.frames.count - 1
            let scope = try storage.legacyScopeFields(for: frame)
            var controlBlocks = index == 0 ? [] : [returnBlocks[index - 1]]
            controlBlocks.append(contentsOf: activeIfControls[index].map(\.data))
            return try SaveLegacyThread.Routine.encode(controlBlocks: controlBlocks, scope: scope,
                rawState: active ? wait.mode : 0,
                integerFields: active ? integerFields : [0, 0, 0, 0],
                textFields: active ? textFields : ["", "", ""], resultSnapshot: nil)
        }
        let thread = try SaveLegacyThread.encode(routineRecords: routines)
        let decodedThread = try SaveLegacyThread(state: thread)
        let decodedReader = try SaveLegacyReader(state: thread + reader,
                                                 decodedOffset: decodedThread.nextDecodedOffset)
        let expectedControlBlockCount = returnBlocks.count + activeIfControls.reduce(0) { $0 + $1.count }
        guard decodedThread.rootRoutines == storage.frames.count,
              decodedThread.totalRoutines == storage.frames.count,
              decodedThread.controlBlockCount == expectedControlBlockCount,
              decodedThread.routines.enumerated().allSatisfy({ index, routine in
                  routine.rawState == (index == storage.frames.count - 1 ? wait.mode : 0) &&
                      routine.controlBlocks.count == (index == 0 ? 0 : 1) + activeIfControls[index].count
              }),
              decodedThread.routines.enumerated().allSatisfy({ index, routine in
                  let blocks = Array(routine.controlBlocks.dropFirst(index == 0 ? 0 : 1))
                  return zip(blocks, activeIfControls[index]).allSatisfy { block, expected in
                      block.runtimeState == 2 &&
                          (try? block.firstText.cp932Text(in: thread)) == expected.sourcePath &&
                          (try? block.secondText.cp932Text(in: thread)) == expected.label &&
                          block.firstValue == expected.relativeLine &&
                          block.secondValue == expected.bytePosition &&
                          (try? block.strings[0].cp932Text(in: thread)) == String(expected.condition) &&
                          block.strings.dropFirst().allSatisfy({ $0.length == 0 })
                  }
              }),
              decodedReader.nextDecodedOffset == thread.count + reader.count,
              decodedReader.relativeLine == fields.line,
              decodedReader.bufferBytePosition == Int32(bytePosition),
              try decodedReader.lineBuffer.verifiedBytes(in: thread + reader) == lineBuffer else {
            throw ResourceError.rejected("legacy_live_thread_reader_roundtrip_mismatch")
        }
        return (thread, reader)
    }

    /// Build a structurally parsed candidate from a v5 donor. The thread,
    /// reader, dialogue ring, existing global scalars, text objects, aliases
    /// and the eight system name slots are refreshed from live state; remaining
    /// engine records stay donor data.
    /// The result is not a publishable live save until those sections are proven equal.
    package func assembleLegacyTimedWaitTemplateCandidate(
        from template: SaveLegacyDecodedState,
        readerOpaqueFields: Data,
        updateDirectAudio: Bool = false,
        streamPositions: [Int32: Int32] = [:],
        streamPans: [Int32: SavedStreamPanSample] = [:],
        streamCurrentVolumes: [Int32: Int32] = [:],
        streamRepeats: [Int32: SavedFiniteRepeatSample] = [:],
        targetStreamChannelCount: Int? = nil
    ) throws -> SaveLegacyDecodedState {
        // The donor supplies the suffix and opaque reader bytes. Encode the
        // complete call stack and control blocks from the current live frames.
        let encoded = try encodeLegacyTimedWaitThreadAndReader(readerOpaqueFields: readerOpaqueFields)
        var rebased = try template.replacingThreadAndReader(thread: encoded.thread, reader: encoded.reader)
        let donorDirectCount = rebased.audioBanks.directChannels.count
        let directCount = updateDirectAudio ? Int(storage.directSoundChannelCount) : donorDirectCount
        let donorStreamCount = rebased.audioBanks.streamChannels.count
        let streamCount = targetStreamChannelCount ?? donorStreamCount
        guard directCount >= donorDirectCount, directCount <= 16 else {
            throw ResourceError.rejected("legacy_direct_bank_output_count_outside_profile")
        }
        if directCount > donorDirectCount {
            let expanded = try rebased.audioBanks.appendingInitializedDirectChannels(
                to: directCount, in: rebased.state, streamChannelCount: donorStreamCount)
            rebased = try SaveLegacyDecodedState(state: expanded,
                directChannelCount: directCount, streamChannelCount: donorStreamCount)
        }
        guard streamCount >= donorStreamCount,
              streamCount <= Int(ScriptStorage.streamChannelCount) else {
            throw ResourceError.rejected("legacy_stream_bank_output_count_outside_profile")
        }
        if streamCount > donorStreamCount {
            let expanded = try rebased.audioBanks.appendingInitializedStreamChannels(
                to: streamCount, in: rebased.state, directChannelCount: directCount)
            rebased = try SaveLegacyDecodedState(state: expanded,
                directChannelCount: directCount, streamChannelCount: streamCount)
        }
        let paths = try rebased.statePrefix.decodedPathReferences(in: rebased.state)
        let dialogue = storage.dialogueLogEntries.map {
            SaveStatePrefix.DialogueLogEntry(speaker: $0.speaker, text: $0.text, voice: $0.voice,
                extra: $0.extra, integerFields: $0.integerFields)
        }
        let prefixState = try rebased.statePrefix.replacingPathsAndDialogueLog(
            in: rebased.state, paths: paths, rawPathFlag: rebased.statePrefix.rawPathFlag,
            entries: dialogue)
        let prefixDecoded = try SaveLegacyDecodedState(state: prefixState,
            directChannelCount: directCount, streamChannelCount: streamCount)
        let scalarState = try prefixDecoded.variables.replacingExistingGlobalScalars(
            in: prefixState, storage: storage)
        let scalarDecoded = try SaveLegacyDecodedState(state: scalarState,
            directChannelCount: directCount, streamChannelCount: streamCount)
        let objectState = try scalarDecoded.variables.replacingExistingGlobalTextObjects(
            in: scalarState, storage: storage, catalog: repositoryForPreparation?.catalog,
            repository: repositoryForPreparation, jpegEncoder: saveTextureJPEGEncoder,
            activePlacementTransitionHandles: Set(storage.placementTransitions.keys),
            imageTemplateState: template.state, imageTemplateVariables: template.variables,
            currentVisualTick: storage.visualTicks)
        let objectDecoded = try SaveLegacyDecodedState(state: objectState,
            directChannelCount: directCount, streamChannelCount: streamCount)
        let localState = try objectDecoded.variables.replacingIndexedLocalScalars(
            in: objectState, frames: storage.frames)
        let localDecoded = try SaveLegacyDecodedState(state: localState,
            directChannelCount: directCount, streamChannelCount: streamCount)
        guard storage.systemNameSlots.count <= 7 else {
            throw ResourceError.rejected("legacy_system_name_slot_count_outside_profile")
        }
        var systemNames = Array(storage.systemNameSlots.prefix(7))
        if systemNames.count < 7 {
            systemNames.append(contentsOf: repeatElement("", count: 7 - systemNames.count))
        }
        systemNames.append("")
        let cameraGeneratorFilters: [(descriptor: String, request: ScriptStorage.GeneratorRequest)]?
        if !storage.cameraGeneratorFilterRequests.isEmpty {
            let filters = zip(storage.cameraGeneratorFilterRequests, storage.cameraGeneratorFilterStates)
                .compactMap { descriptor, state in
                    state.map { (descriptor: descriptor, request: $0) }
                }
            guard filters.count == storage.cameraGeneratorFilterRequests.count,
                  filters.count == storage.cameraGeneratorFilterStates.count,
                  LegacyV5GeneratorStateCandidate.supportsCameraGeneratorFilters(filters) else {
                let details = storage.cameraGeneratorFilterRequests.enumerated().map { index, descriptor in
                    let state = storage.cameraGeneratorFilterStates.indices.contains(index)
                        ? storage.cameraGeneratorFilterStates[index] : nil
                    let parsed = LegacyV5GeneratorStateCandidate.cameraFilterGeneratorRequest(
                        descriptor, index: Int32(index))
                    let shape = LegacyV5GeneratorStateCandidate.unsupportedFilterShapeReasons([descriptor])
                        .joined(separator: "+")
                    let parameters = descriptor.split(separator: ",", omittingEmptySubsequences: false).map { field in
                        let pair = field.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
                        guard pair.count == 2 else {
                            return "field_sha256=\(Data(field.utf8).sha256Hex)"
                        }
                        let rawKey = String(pair[0])
                        let key = rawKey.utf8.allSatisfy {
                            (65...90).contains($0) || (97...122).contains($0) ||
                                (48...57).contains($0) || $0 == 95
                        } ? asciiLower(rawKey) : "key_sha256=\(Data(rawKey.utf8).sha256Hex)"
                        let rawValue = String(pair[1])
                        let value: String
                        if let integer = Int32(rawValue) {
                            value = "int=\(integer)"
                        } else if ["sin", "random", "position", "out", "true", "false"].contains(asciiLower(rawValue)) {
                            value = "enum=\(asciiLower(rawValue))"
                        } else {
                            value = "sha256=\(Data(rawValue.utf8).sha256Hex):bytes=\(rawValue.utf8.count)"
                        }
                        return "\(key)=\(value)"
                    }.joined(separator: ";")
                    return "\(index)=sha256:\(Data(descriptor.utf8).sha256Hex):bytes:\(descriptor.utf8.count)" +
                        ":state:\(state == nil ? 0 : 1):parsed:\(parsed == nil ? 0 : 1)" +
                        ":arguments_match:\(parsed?.arguments == state?.arguments ? 1 : 0)" +
                        ":active_match:\(parsed?.active == state?.active ? 1 : 0)" +
                        ":start_match:\(parsed?.startOffset == state?.startOffset ? 1 : 0)" +
                        ":clock:\(state.map { String($0.currentTime) } ?? "nil")" +
                        ":duration:\(state.map { String($0.nativeDuration) } ?? "nil")" +
                        ":start_offset:\(state.map { String($0.startOffset) } ?? "nil")" +
                        ":request_supported:\(state.map(LegacyV5GeneratorStateCandidate.supportsTGeneratorRequest) == true ? 1 : 0)" +
                        ":shape=\(shape):parameters=\(parameters)"
                }.joined(separator: "|")
                throw ResourceError.rejected("legacy_camera_generator_filter_state_unmapped:" + details)
            }
            cameraGeneratorFilters = filters
        } else if nativeCommandProfile == .title03 && storage.cameraInitialized {
            cameraGeneratorFilters = []
        } else {
            cameraGeneratorFilters = nil
        }
        let engineState = try localDecoded.engine.replacingSystemNamesAndMappedCameraFields(
            in: localState, with: systemNames, fileLog: storage.legacyFileLogRegistration,
            lineLogLockTag: storage.lineLogLockTag, frameEventName: storage.systemFrameEventName,
            cameraMotion: storage.cameraMotion, cameraBlendMode: storage.cameraBlendMode,
            cameraTextureFilter: storage.cameraTextureFilterKnown ? storage.cameraTextureFilter : nil,
            cameraPriorities: storage.cameraPriorities,
            cameraEasingState: (storage.cameraInitialized || storage.cameraPlacementRequest != nil) &&
                storage.cameraEasingState.currentIsKnown ? storage.cameraEasingState : nil,
            cameraGeneratorRequests: storage.cameraGeneratorRequests,
            cameraColorState: storage.cameraColorState,
            cameraGeneratorFilters: cameraGeneratorFilters)
        let named = try SaveLegacyDecodedState(state: engineState,
            directChannelCount: directCount, streamChannelCount: streamCount)
        let sampled = try named.audioBanks.replacingLiveStreamSampleValues(
            in: named.state, storage: storage)
        let sampledDecoded = try SaveLegacyDecodedState(state: sampled,
            directChannelCount: directCount, streamChannelCount: streamCount)
        let directUpdated: Data
        if updateDirectAudio {
            directUpdated = try sampledDecoded.audioBanks.replacingLiveDirectChannels(in: sampledDecoded.state,
                storage: storage, catalog: repositoryForPreparation?.catalog)
        } else {
            directUpdated = sampledDecoded.state
        }
        let directDecoded = try SaveLegacyDecodedState(state: directUpdated,
            directChannelCount: directCount, streamChannelCount: streamCount)
        let setterArguments = try directDecoded.audioBanks.replacingLiveStreamSetterArguments(
            in: directDecoded.state, storage: storage)
        let setterDecoded = try SaveLegacyDecodedState(state: setterArguments,
            directChannelCount: directCount, streamChannelCount: streamCount)
        let fourControls = try setterDecoded.audioBanks.replacingLiveStreamFourControls(
            in: setterDecoded.state, storage: storage)
        let fourControlsDecoded = try SaveLegacyDecodedState(state: fourControls,
            directChannelCount: directCount, streamChannelCount: streamCount)
        let playerFlags = try fourControlsDecoded.audioBanks.replacingLiveStreamPlayerFlags(
            in: fourControlsDecoded.state, storage: storage)
        let playerFlagsDecoded = try SaveLegacyDecodedState(state: playerFlags,
            directChannelCount: directCount, streamChannelCount: streamCount)
        let playOptions = try playerFlagsDecoded.audioBanks.replacingLiveStreamPlayOptions(
            in: playerFlagsDecoded.state, storage: storage)
        let playOptionsDecoded = try SaveLegacyDecodedState(state: playOptions,
            directChannelCount: directCount, streamChannelCount: streamCount)
        let controls = try playOptionsDecoded.audioBanks.replacingLiveStreamControlFields(
            in: playOptionsDecoded.state, storage: storage,
            panSamples: streamPans, currentVolumeSamples: streamCurrentVolumes)
        let controlsDecoded = try SaveLegacyDecodedState(state: controls,
            directChannelCount: directCount, streamChannelCount: streamCount)
        let positioned = try controlsDecoded.audioBanks.replacingLiveStreamTimeTell(
            in: controlsDecoded.state, storage: storage, positions: streamPositions)
        let positionedDecoded = try SaveLegacyDecodedState(state: positioned,
            directChannelCount: directCount, streamChannelCount: streamCount)
        let rebuiltStreamBank = try positionedDecoded.audioBanks.replacingLiveStreamBank(
            in: positionedDecoded.state, storage: storage, positions: streamPositions,
            panSamples: streamPans, currentVolumeSamples: streamCurrentVolumes,
            repeatSamples: streamRepeats)
        let audioDecoded = try SaveLegacyDecodedState(state: rebuiltStreamBank,
            directChannelCount: directCount, streamChannelCount: streamCount)
        var rebuilt = audioDecoded
        var graphics: Data?
        if let cursor = storage.title03InitialCursor {
            let cursorState = try audioDecoded.scenes.replacingInitialCursors(in: audioDecoded.state, with: cursor)
            rebuilt = try SaveLegacyDecodedState(state: cursorState,
                directChannelCount: directCount, streamChannelCount: streamCount)
            if storage.title03GraphicsKnown {
                graphics = try SaveLegacyGraphicAndKeyState.title03GraphicsRecord(
                    storage: storage, cursor: cursor, streamCount: streamCount
                ) {
                    guard let replayEffectSurface, let saveTextureJPEGEncoder else {
                        throw ResourceError.rejected("legacy_graphics_effect_capture_unavailable")
                    }
                    return try saveTextureJPEGEncoder(replayEffectSurface)
                }
            }
        }
        let keys = try SaveLegacyGraphicAndKeyState.title03SystemKeyRecord(storage: storage)
        if graphics != nil || keys != nil {
            let state = try rebuilt.graphicsKeys.replacingRecords(in: rebuilt.state, graphics: graphics, keys: keys)
            rebuilt = try SaveLegacyDecodedState(state: state,
                directChannelCount: directCount, streamChannelCount: streamCount)
            if let graphics, try rebuilt.graphicsKeys.graphicsBytes(in: state) != graphics {
                throw ResourceError.rejected("legacy_graphics_write_roundtrip_mismatch")
            }
            if let keys, try rebuilt.graphicsKeys.systemKeyBytes(in: state) != keys {
                throw ResourceError.rejected("legacy_system_key_write_roundtrip_mismatch")
            }
        }
        guard storage.title03PresentationAtRest else { return rebuilt }
        let presentation = try SaveLegacyPresentationState.title03AtRestRecord()
        let state = try rebuilt.presentation.replacing(in: rebuilt.state, with: presentation)
        let checked = try SaveLegacyDecodedState(state: state,
            directChannelCount: directCount, streamChannelCount: streamCount)
        guard try checked.presentation.bytes(in: state) == presentation else {
            throw ResourceError.rejected("legacy_presentation_write_roundtrip_mismatch")
        }
        return checked
    }
}
