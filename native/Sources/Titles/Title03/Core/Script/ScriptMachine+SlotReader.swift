import Foundation

extension ScriptMachine {
    mutating func loadSlot(_ step: inout ScriptStep, memoryStream: Data?,
                           loadScope: [UInt64], linkedLogLoad: Bool) throws {
        let record = step.record
        let retainCandidate = retainExperimentalSaveCandidate || memoryStream != nil
        savedDisplayPreview = nil
        saveResumeBoundary = nil
        savedExecutionCandidate = nil
        var bytes: Data?
        var template: Data?
        var selectedSlotSource: SaveSlotSource?
        if let memoryStream {
            pendingMemoryCheckpointRestore = loadScope == [ScriptStorage.temporaryDataHandle] ? .temporary : .memory
            // The named container holds the same checked stream as the disk loader.
            guard let saveHeaderTemplate else {
                throw ResourceError.rejected("memory_checkpoint_header_template_unavailable")
            }
            template = saveHeaderTemplate
            bytes = memoryStream
        } else {
            try record.arity(1)
            let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_save_operand_outside_profile")
            guard case .string(let name) = value, try step.storage.containsSessionSave(name) else {
                throw ResourceError.rejected("save_restore_slot_unavailable")
            }
            let localKey = Data(asciiLower(name).utf8)
            if let localSlot = step.storage.localResearchCheckpointMenuSlots[localKey] {
                guard loadScope == [ScriptStorage.saveDataHandle], !linkedLogLoad,
                      systemLoadTaskID != nil,
                      step.storage.selectedLocalResearchCheckpointMenuSlot == localKey,
                      step.storage.confirmedLocalResearchCheckpointMenuSlot == localKey,
                      step.storage.localResearchCheckpointMenuAnswer == true,
                      let directory = saveDirectory else {
                    throw ResourceError.rejected("local_checkpoint_menu_load_requires_confirmed_slot")
                }
                let localBytes = try directory.read(localSlot.fileName,
                    limit: Title03LocalResearchCheckpoint.maximumBytes)
                guard localBytes.sha256Hex == localSlot.sha256 else {
                    throw ResourceError.rejected("local_checkpoint_menu_file_identity_mismatch")
                }
                let payload = try Title03LocalResearchCheckpoint.decode(localBytes)
                guard try acceptsLocalMenuIdentity(payload, file: localSlot.fileName, digest: localBytes.sha256Hex),
                      payload.resumeLocation.scriptLocation == localSlot.resumeLocation else {
                    throw ResourceError.rejected("local_checkpoint_menu_payload_identity_mismatch")
                }
                title03LocalCheckpointMenuLoadRequest = localSlot
                systemTaskExitRequested = true
                phase = .finished
                step.action = "local_checkpoint_menu_load_requested"
                return
            }
            // Keep V5 disk task provenance separate from its eventual stop reason.
            failedSaveRestore = true
            if let directory = saveDirectory,
               let source = saveSources[Data(asciiLower(name).utf8)] {
                let diskBytes = try directory.read(source.name, limit: SaveEnvelope.maxFileBytes)
                guard diskBytes.sha256Hex == source.sha256 else {
                    throw ResourceError.rejected("save_restore_slot_changed")
                }
                bytes = diskBytes
                template = source.verifyHeader ? saveHeaderTemplate : nil
                selectedSlotSource = source
            }
        }
        if let bytes {
                    if let selectedSlotSource, selectedSlotSource.legacyV5 {
                        try inspectLegacySlot(step, bytes: bytes, template: template, selectedSlotSource: selectedSlotSource,
                                              retainCandidate: retainCandidate)
                    }
            try inspectSlot(&step, bytes: bytes, template: template, retainCandidate: retainCandidate)
        }
        let stopReason = savedExecutionCandidate == nil
            ? "save_restore_execution_state_unsupported" : "save_restore_candidate_ready"
        if linkedLogLoad, savedExecutionCandidate != nil {
            // The log task still owns the post-load transition. Commit only after thrd,0.
            step.storage.clearResultBindings()
            try step.storage.resultInteger(1)
            step.action = "linked_log_jump_staged"
            return
        }
        throw ResourceError.rejected(stopReason)
    }

    struct ResumeInput {
        let cursor: SaveReaderCursor
        let state: Data
        let retainCandidate: Bool
    }

    struct ResumePositions {
        typealias Position = (program: ScriptProgram, index: Int, anchor: ScriptLocation)
        let active: Position?
        let callers: [Position]
    }

    struct ResumeFrames {
        let arrays: SaveVariableArrays
        let summary: SaveVariableArrays.Summary
        let shadowed: Set<Data>
        let frameLocals: [Int: [Data: ScriptBinding]]
        let frameAliases: [Int: Set<Data>]
        let frameAliasReferences: [Int: [Data: [String?]]]
        let indexedFrameScalarsAvailable: Bool
    }

    struct ResumeMedia {
        let textures: [ScriptLocation: Data]
        let buttonSounds: [Int: [Int32: ScriptLocation]]
        let visualResources: [Int: ScriptStorage.SavedImageResource]
    }

    private mutating func inspectSlot(_ step: inout ScriptStep, bytes: Data, template: Data?,
                                      retainCandidate: Bool) throws {
        let inferred = inferSaveStateSeed ? try SaveEnvelope(bytes).slot?.transformed == true : false
        let seed = try template.map { try SaveEnvelope.validatedSlotSeed(bytes, clearTemplate: $0) }
        let state = try SaveEnvelope.decodeSlotState(bytes, seed: seed, inferSeed: inferred)
        let cursor = try SaveReaderCursor(playbackState: state)
        guard inspectSaveRestoreBoundary else {
            guard cursor.routines.count <= maximumFrames else {
                throw ResourceError.rejected("saved_return_frame_limit")
            }
            _ = try cursor.validateRoutinePayloads(in: state)
            let emptyLineText = try cursor.emptyLineText.utf16Text(in: state)
            if var pinned = step.repository {
                _ = try cursor.resolveResumeInstruction(in: state, repository: &pinned)
                for routine in cursor.routines.dropFirst() {
                    guard let block = routine.controlBlocks.first, block.rawState == 1 else {
                        throw ResourceError.rejected("saved_return_block_unavailable")
                    }
                    let (_, instruction, _, _, _, _) = try SaveReaderCursor.routineReturnPosition(
                        block, in: state, repository: &pinned,
                        emptyLineText: emptyLineText)
                    guard instruction != nil else {
                        throw ResourceError.rejected("saved_return_not_command_boundary")
                    }
                }
            }
            throw ResourceError.rejected("save_restore_execution_state_unsupported")
        }
        let snapshotCount = try cursor.validateRoutinePayloads(in: state)
        saveResumeBoundary = SaveResumeBoundary(routineCount: cursor.routines.count,
            resultSnapshotCount: snapshotCount,
            controlBlockCount: cursor.routines.reduce(0) { $0 + $1.controlBlocks.count },
            unresolvedResultObjectReferenceCount: cursor.routines.reduce(0) {
                $0 + $1.nonEmptyResultObjectReferenceCount
            }, variableArrays: nil)
        saveResumeBoundary?.unresolvedResultButtonReferenceCount = cursor.routines.count {
            ($0.resultButtonReference?.length ?? 0) > 0
        }
        if inferred { saveResumeBoundary?.stateSeedInference = .inferred }
        if template != nil { saveResumeBoundary?.slotHeaderVerification = .verified }

        let input = ResumeInput(cursor: cursor, state: state, retainCandidate: retainCandidate)
        let positions = try resolveResumePositions(input, step: step)
        guard cursor.nextDecodedOffset < state.count else { return }
        let (display, offset) = try inspectSavedDisplay(input, step: &step)
        let frames = try decodeFrameBindings(input, offset: offset)
        let media = try resolveSavedMedia(input, positions: positions, summary: frames.summary, step: step)
        var staged = try stageSavedObjects(input, positions: positions, frames: frames,
                                           media: media, display: display, step: step)
        let readiness = try validateStagedObjects(input, positions: positions, frames: frames,
                                                  staged: &staged, step: step)
        let point = try savedResumePoint(input, positions: positions, readiness: readiness, step: step)
        try resumeNestedCalls(input, positions: positions, frames: frames, readiness: readiness,
                              point: point, staged: staged, step: &step)
        try resumeRootCall(input, positions: positions, frames: frames, readiness: readiness,
                           point: point, staged: staged, step: &step)
    }

    private mutating func resolveResumePositions(_ input: ResumeInput, step: ScriptStep) throws -> ResumePositions {
        let cursor = input.cursor
        let state = input.state
        var resumeInstruction: (program: ScriptProgram, index: Int, anchor: ScriptLocation)?
        var savedReturns: [(program: ScriptProgram, index: Int, anchor: ScriptLocation)] = []
        if var pinned = step.repository {
            if cursor.routines.count > 1 {
                var returnRepository = pinned
                // The native return path uses block zero of the first removed routine.
                let returns: [SaveResumeBoundary.RoutineReturnCandidate] = cursor.routines.dropFirst().enumerated().map { index, routine in
                    let block = routine.controlBlocks.first
                    guard index < maximumFrames else {
                        return .init(routineOffset: routine.decodedOffset, blockOffset: block?.decodedOffset,
                            location: nil, instructionIndex: nil, status: .notTested,
                            resolution: "not_tested_frame_limit",
                            scope: "pinned local source boundary; original-engine execution equivalence not_tested",
                            issue: "saved_return_frame_limit")
                    }
                    guard let block, block.rawState == 1 else {
                        return .init(routineOffset: routine.decodedOffset, blockOffset: block?.decodedOffset,
                            location: nil, instructionIndex: nil, status: .unsupported,
                            resolution: "unsupported_control_block_state",
                            scope: "pinned local source boundary; original-engine execution equivalence not_tested",
                            issue: "saved_return_block_unavailable")
                    }
                    do {
                        let (position, instruction, returnProgram, returnAnchor, returnStatus, resolution) = try SaveReaderCursor.routineReturnPosition(
                            block, in: state, repository: &returnRepository,
                            emptyLineText: try cursor.emptyLineText.utf16Text(in: state))
                        if let instruction {
                            savedReturns.append((returnProgram, instruction, returnAnchor))
                        }
                        return .init(routineOffset: routine.decodedOffset, blockOffset: block.decodedOffset,
                            location: position, instructionIndex: instruction, status: returnStatus,
                            resolution: resolution,
                            scope: "pinned local source-record mapping only; original-engine execution equivalence not_tested",
                            issue: instruction == nil ? "saved_return_not_command_boundary" : nil)
                    } catch {
                        return .init(routineOffset: routine.decodedOffset, blockOffset: block.decodedOffset,
                            location: nil, instructionIndex: nil, status: .unsupported,
                            resolution: "resolution_failed",
                            scope: "pinned local source-record mapping only; original-engine execution equivalence not_tested",
                            issue: String(describing: error))
                    }
                }
                saveResumeBoundary?.routineReturnCandidates = returns
            }
            do {
                let resolved = try cursor.resolveResumeInstruction(in: state, repository: &pinned)
                let index = resolved.index
                resumeInstruction = (resolved.program, index, resolved.location)
                saveResumeBoundary?.instructionIndex = index
                saveResumeBoundary?.location = resolved.program.document.records[index].location
                let ancestors = resolved.program.ancestors[index]
                saveResumeBoundary?.controlDepth = ancestors.count
                if cursor.routines.count == 1, let routine = cursor.routines.first,
                   !routine.controlBlocks.isEmpty || !ancestors.isEmpty {
                    let staticFamilies = ancestors.map { resolved.program.blocks[$0]?.family }
                    let savedFamilies = routine.controlBlocks.map(\.declaredControlFamily)
                    let familiesMatch = staticFamilies == savedFamilies && !savedFamilies.contains(nil)
                    let issue: String?
                    if !familiesMatch {
                        issue = "save_control_families_do_not_align"
                    } else if !zip(ancestors, routine.controlBlocks).allSatisfy({ start, block in
                        guard block.rawState == 3 || block.rawState == 9 else { return true }
                        return block.matchesThreeFieldLoop(resolved.program.document.records[start].fields)
                    }) {
                        issue = "saved_loop_options_do_not_match_supported_source"
                    } else {
                        issue = nil
                    }
                    saveResumeBoundary?.controlAlignment = .init(
                        savedBlockOffsets: routine.controlBlocks.map(\.decodedOffset),
                        staticBlockLocations: ancestors.map { resolved.program.document.records[$0].location },
                        status: issue == nil ? .inferred : .unsupported, issue: issue)
                }
                if let root = cursor.routines.count == 1 ? cursor.routines.first : nil {
                    let loops = root.controlBlocks.filter { $0.rawState == 3 || $0.rawState == 9 }
                    if !loops.isEmpty {
                        saveResumeBoundary?.loopReturnCandidateOmittedCount = max(0, loops.count - 64)
                        saveResumeBoundary?.loopReturnCandidates = loops.prefix(64).map { block in
                            do {
                                let candidate = try SaveReaderCursor.controlPosition(block, in: state,
                                    reader: cursor, anchor: resolved.location, program: resolved.program)
                                return .init(blockOffset: block.decodedOffset, location: candidate,
                                             status: .inferred, issue: nil)
                            } catch {
                                return .init(blockOffset: block.decodedOffset, location: nil,
                                             status: .unsupported, issue: String(describing: error))
                            }
                        }
                    }
                }
                saveResumeBoundary?.status = .verified
            } catch {
                saveResumeBoundary?.cursorIssue = String(describing: error)
            }
        } else {
            saveResumeBoundary?.cursorIssue = "save_reader_repository_unavailable"
        }
        // Native mode 3 polls routine +0x50 for zero without rerunning wait.
        let timedWaits = cursor.routines.filter { $0.rawState == 3 }.map { routine in
            SaveResumeBoundary.SavedTimedWait(routineOffset: routine.decodedOffset,
                remaining: routine.waitTime, skipTime: routine.skipTime,
                status: routine.waitTime >= 0 ? .verified : .unsupported)
        }
        if !timedWaits.isEmpty { saveResumeBoundary?.savedTimedWaits = timedWaits }
        return ResumePositions(active: resumeInstruction, callers: savedReturns)
    }

    private mutating func decodeFrameBindings(_ input: ResumeInput, offset: Int) throws -> ResumeFrames {
        let cursor = input.cursor
        let state = input.state
        let arrays = try SaveVariableArrays.readCalVal(state: state, at: offset)
        let root = cursor.routines.count == 1 ? cursor.routines.first : nil
        let rootReferences = try Set((root?.resultObjectReferences ?? []).filter { $0.length != 0 }
            .map { Data(asciiLower(try $0.utf16Text(in: state)).utf8) })
        var shadowed = Set<Data>()
        var indexedGroups: [SaveResumeBoundary.IndexedScalarGroup] = []
        let frameLocalLimit = min(cursor.routines.count, maximumFrames)
        var frameLocals: [Int: [Data: ScriptBinding]] = [:]
        var frameAliases: [Int: Set<Data>] = [:]
        var frameAliasReferences: [Int: [Data: [String?]]] = [:]
        let summary = try arrays.summary(in: state, at: offset) { slot, decodedOffset, group in
            if !rootReferences.isEmpty {
                for record in group.records {
                    let key = Data(asciiLower(record.textFields[0]).utf8)
                    if rootReferences.contains(key) { shadowed.insert(key) }
                }
            }
            do {
                var storage = try ScriptStorage.stageSavedGlobalScalars(group)
                _ = try storage.stageSavedGlobalTextObjects(group)
                _ = try storage.stageSavedSoundAliases(group)
                _ = try storage.stageSavedObjectAliasReferences(group)
                let complete = storage.global.count == group.records.count
                if slot < frameLocalLimit, complete {
                    frameLocals[slot] = storage.global
                    frameAliases[slot] = storage.globalObjectAliases
                    frameAliasReferences[slot] = storage.globalAliasReferences
                }
                indexedGroups.append(.init(slot: slot, decodedOffset: decodedOffset,
                                           scalarCount: storage.global.count - storage.globalObjectAliases.count,
                                           status: complete ? (storage.globalObjectAliases.isEmpty ? .verified : .inferred) : .unsupported,
                                           issue: complete ? nil : "save_indexed_nonscalar_bindings_unrestored"))
            } catch {
                indexedGroups.append(.init(slot: slot, decodedOffset: decodedOffset,
                                           scalarCount: nil, status: .unsupported,
                                           issue: String(describing: error)))
            }
        }
        let indexedFrameScalarsAvailable = summary.indexed.status != .unsupported &&
            ((summary.indexed.groupCount ?? 0) == 0 ||
             (summary.indexed.groupCount == cursor.routines.count &&
              frameLocals.count == cursor.routines.count))
        if summary.indexed.groupSpans != nil {
            saveResumeBoundary?.indexedScalarGroups = indexedGroups
        }
        saveResumeBoundary?.variableArrays = summary
        return ResumeFrames(arrays: arrays, summary: summary, shadowed: shadowed,
                            frameLocals: frameLocals, frameAliases: frameAliases, frameAliasReferences: frameAliasReferences,
                            indexedFrameScalarsAvailable: indexedFrameScalarsAvailable)
    }
}
