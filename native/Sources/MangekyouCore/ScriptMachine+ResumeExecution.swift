import Foundation

extension ScriptMachine {
    struct ResumePoint {
        let drawPreview: (() throws -> SavedDisplayDraw)?
        let savedWait: Int32?
        let savedStopLabel: String?
        let activeRoutineCanResume: Bool
        let restoredScopeNames: [String?]?
    }

    private func canResumeNestedFrames(_ count: Int) -> Bool {
        // A frame budget of one still permits restoring the root routine.
        count >= 2 && count <= maximumFrames
    }

    mutating func savedResumePoint(_ input: ResumeInput, positions: ResumePositions,
                                   readiness: ResumeReadiness, step: ScriptStep) throws -> ResumePoint {
        let cursor = input.cursor
        let slot = input.slot
        let state = input.state
        let resumeInstruction = positions.active
        let savedReturns = positions.callers
        let readerPrefixesSupported = readiness.prefixes
        let readerRulesSupported = readiness.rules
        let storageReadyForCandidate = readiness.storageReady
        var drawPreview: (() throws -> SavedDisplayDraw)?
        if let preview = savedDisplayPreview, let handler = savedDisplayDrawHandler {
            drawPreview = { try handler(preview) }
        }
        let activeRoutine = cursor.routines.last
        let savedWait: Int32? = activeRoutine.flatMap { routine in
            if routine.rawState == 3, routine.waitTime >= 0 { return routine.waitTime }
            if routine.rawState == 4,
               (routine.waitTime == -1 && routine.skipTime == -1) ||
               (routine.waitTime >= 0 && routine.waitTime <= routine.skipTime) {
                return routine.waitTime
            }
            return nil
        }
        var savedStopLabelIssue: String?
        let savedStopLabel: String? = {
            guard let routine = activeRoutine, routine.rawState == 2,
                  routine.waitTime == -1, routine.skipTime == -1, routine.channel == 0,
                  routine.jumpLabel.length == 0, routine.eventName.length == 0,
                  let target = resumeInstruction else {
                savedStopLabelIssue = "saved_stop_label_fields_outside_profile"
                return nil
            }
            do {
                let label = try routine.eventLabel.utf16Text(in: state)
                let position = try target.program.sourcePosition(for: cursor, anchor: target.anchor,
                                                                 slotHeaderVersion: slot.headerVersion)
                try target.program.validateSavedStop(position, label: label)
                return label
            } catch {
                savedStopLabelIssue = String(describing: error)
                return nil
            }
        }()
        let activeRoutineCanResume = activeRoutine?.rawState == 0 || savedWait != nil || savedStopLabel != nil
        let restoredScopeNames = try? cursor.routines.map { routine -> String? in
            if routine.scope.allSatisfy({ $0.length == 0 }) { return nil }
            guard let first = routine.scope.first,
                  routine.scope.dropFirst().allSatisfy({ $0.length == 0 }) else {
                throw ResourceError.rejected("saved_routine_scope_outside_profile")
            }
            return try first.utf16Text(in: state)
        }
        if slot.headerVersion == 11, cursor.routines.count > 1 {
            let savedStopLabelFieldsMatch: Bool = {
                guard let routine = activeRoutine else { return false }
                return routine.rawState == 2 && routine.waitTime == -1 &&
                    routine.skipTime == -1 && routine.channel == 0 &&
                    routine.jumpLabel.length == 0 && routine.eventName.length == 0 &&
                    resumeInstruction != nil
            }()
            let checks: [(String, Bool)] = [
                ("routine_count_outside_profile", canResumeNestedFrames(cursor.routines.count)),
                ("resume_instruction_unresolved", resumeInstruction != nil),
                ("root_result_snapshot_present", !cursor.routines[0].hasResultSnapshot),
                ("active_routine_state_unsupported", activeRoutineCanResume),
                ("outer_routine_not_idle", cursor.routines.dropLast().allSatisfy { $0.rawState == 0 }),
                ("result_object_references_present", cursor.routines.allSatisfy {
                    $0.nonEmptyResultObjectReferenceCount == 0
                }),
                ("result_button_references_present", cursor.routines.allSatisfy {
                    ($0.resultButtonReference?.length ?? 0) == 0
                }),
                ("routine_scope_unresolved", restoredScopeNames != nil),
                ("nested_control_block_state_unsupported", cursor.routines.dropFirst().allSatisfy {
                    $0.controlBlocks.first?.rawState == 1
                }),
                ("storage_not_ready", storageReadyForCandidate),
                ("saved_reader_prefix_unsupported", readerPrefixesSupported),
                ("saved_reader_rules_unsupported", readerRulesSupported),
                ("global_text_objects_unstaged", saveResumeBoundary?.globalTextObjectIssue == nil),
            ]
            let blockers = checks.filter { !$0.1 }.map(\.0)
            saveResumeBoundary?.candidateReadiness = .init(
                eligible: blockers.isEmpty, blockers: blockers,
                activeRoutineState: activeRoutine?.rawState,
                activeRoutineWaitTime: activeRoutine?.waitTime,
                activeRoutineSkipTime: activeRoutine?.skipTime,
                activeRoutineChannel: activeRoutine?.channel,
                activeRoutineJumpLabelLength: activeRoutine?.jumpLabel.length,
                activeRoutineEventNameLength: activeRoutine?.eventName.length,
                activeRoutineEventLabelLength: activeRoutine?.eventLabel.length,
                activeRoutineEventLabelSHA256: activeRoutine?.eventLabel.sha256,
                savedWaitAvailable: savedWait != nil,
                savedStopLabelFieldsMatch: savedStopLabelFieldsMatch,
                savedStopLabelAvailable: savedStopLabel != nil,
                savedStopLabelIssue: savedStopLabelIssue,
                savedReturnCount: savedReturns.count,
                expectedReturnCount: max(0, cursor.routines.count - 1))
        }
        return ResumePoint(drawPreview: drawPreview, savedWait: savedWait, savedStopLabel: savedStopLabel,
                           activeRoutineCanResume: activeRoutineCanResume, restoredScopeNames: restoredScopeNames)
    }

    mutating func resumeNestedCalls(_ input: ResumeInput, positions: ResumePositions,
                                  frames: ResumeFrames, readiness: ResumeReadiness,
                                  point: ResumePoint, staged: ScriptStorage?, step: inout ScriptStep) throws {
        let cursor = input.cursor
        let slot = input.slot
        let state = input.state
        let retainCandidate = input.retainCandidate
        let record = step.record
        let resumeInstruction = positions.active
        let savedReturns = positions.callers
        let frameLocals = frames.frameLocals
        let frameAliases = frames.frameAliases
        let frameAliasReferences = frames.frameAliasReferences
        let readerPrefixesSupported = readiness.prefixes
        let readerRulesSupported = readiness.rules
        let storageReadyForCandidate = readiness.storageReady
        let activeRoutine = cursor.routines.last
        let activeRoutineCanResume = point.activeRoutineCanResume
        let drawPreview = point.drawPreview
        let savedStopLabel = point.savedStopLabel
        let savedWait = point.savedWait
        let restoredScopeNames = point.restoredScopeNames
        if var staged, let target = resumeInstruction,
           canResumeNestedFrames(cursor.routines.count), let lastRoutine = cursor.routines.last,
           savedReturns.count == cursor.routines.count - 1,
           !cursor.routines[0].hasResultSnapshot,
           activeRoutineCanResume, cursor.routines.dropLast().allSatisfy({ $0.rawState == 0 }),
           cursor.routines.allSatisfy({
               $0.nonEmptyResultObjectReferenceCount == 0 && ($0.resultButtonReference?.length ?? 0) == 0 }),
           let restoredScopeNames,
           cursor.routines.dropFirst().allSatisfy({ $0.controlBlocks.first?.rawState == 1 }),
           storageReadyForCandidate, readerPrefixesSupported, readerRulesSupported,
           saveResumeBoundary?.globalTextObjectIssue == nil {
            do {
                staged.frames[0].locals = frameLocals[0] ?? [:]
                staged.frames[0].objectAliases = frameAliases[0] ?? []
                staged.frames[0].objectAliasReferences = frameAliasReferences[0] ?? [:]
                try staged.resolveSavedFrameObjectAliases(0)
                var localContext: ScriptProgram?
                for (index, savedCaller) in savedReturns.enumerated() {
                    let caller = try localContext.map { try Self.mapSavedPosition(savedCaller, to: $0) } ?? savedCaller
                    let callee = index + 1 < savedReturns.count ? savedReturns[index + 1] : target
                    let blocks = cursor.routines[index].controlBlocks
                    try Self.stageSavedFrameControls(program: caller.program, index: caller.index,
                        anchor: caller.anchor, blocks: index == 0 ? blocks : Array(blocks.dropFirst()),
                        state: state, repository: &step.repository, storage: &staged, frameIndex: index,
                        slotHeaderVersion: slot.headerVersion)
                    try Self.stageSavedCall(callee: callee.program, anchor: callee.anchor,
                        caller: caller.program, returnIndex: caller.index,
                        catalog: step.repository?.catalog, locals: frameLocals[index + 1] ?? [:],
                        storage: &staged)
                    staged.frames[index + 1].objectAliases = frameAliases[index + 1] ?? []
                    staged.frames[index + 1].objectAliasReferences = frameAliasReferences[index + 1] ?? [:]
                    try staged.resolveSavedFrameObjectAliases(index + 1)
                    let routine = cursor.routines[index + 1]
                    staged.frames[index + 1].savedReturnScalars = try routine.savedResultScalars(in: state)
                    localContext = Self.savedCallUsesLocalContext(caller.program, returnIndex: caller.index)
                        ? caller.program : nil
                }
                let restoredTarget = try localContext.map { try Self.mapSavedPosition(target, to: $0) } ?? target
                try Self.stageSavedFrameControls(program: restoredTarget.program, index: restoredTarget.index,
                    anchor: restoredTarget.anchor, blocks: Array(lastRoutine.controlBlocks.dropFirst()),
                    state: state, repository: &step.repository, storage: &staged,
                    frameIndex: cursor.routines.count - 1, slotHeaderVersion: slot.headerVersion)
                for (index, name) in restoredScopeNames.enumerated() {
                    let isActive = index == cursor.routines.count - 1 && activeRoutine?.rawState == 0
                    let resume = restoredTarget.program.document.records[restoredTarget.index]
                    staged.frames[index].tableScope = try Self.restoredScope(name, storage: staged,
                        frame: staged.frames[index],
                        checkpointScope: isActive ? Self.checkpointScope(at: resume) : nil,
                        slotHeaderVersion: slot.headerVersion, firstTitle: usesFirstTitleWindow)
                }
                try Self.stageSavedDialogueLog(saveResumeBoundary?.statePrefix, state: state,
                                               location: record.location, storage: &staged)
                try staged.validate()
                saveResumeBoundary?.isolatedReturnScalarFrameCount = staged.frames.count {
                    $0.savedReturnScalars != nil
                }
                saveResumeBoundary?.isolatedCallFrameStatus = .inferred
                if retainCandidate {
                    savedExecutionCandidate = .init(program: restoredTarget.program, index: restoredTarget.index,
                        storage: staged, repository: step.repository, wait: savedWait,
                        clickInitial: activeRoutine?.rawState == 4 ? activeRoutine?.skipTime : nil,
                        stopLabel: savedStopLabel,
                        streamNames: saveResumeBoundary?.statePrefix?.savedStreamNameCandidates(in: state) ?? [:],
                        directNames: saveResumeBoundary?.statePrefix?.savedDirectNameCandidates(in: state) ?? [:],
                        streamFilters: saveResumeBoundary?.statePrefix?.savedStreamFilterCandidates(in: state) ?? [:])
                }
                var continuation = try Self.probeSavedCalculations(
                    program: restoredTarget.program, index: restoredTarget.index, storage: staged,
                    repository: step.repository, savedWait: savedWait, savedStopLabel: savedStopLabel, drawPreview: drawPreview, drawScene: savedSceneDrawHandler, frozenLayerPreview: savedFrozenLayerPreview, eventSampleTicks: savedEventSampleTicks,
                    decodeMovie: savedMovieDecodeHandler, decodeSound: savedSoundDecodeHandler, clickAfterMovie: clickAfterSavedMovie, dialogueClicks: savedDialogueClicks, autoWaitClicks: savedAutoWaitClicks, limit: savedReplayStepLimit, compact: compactSavedReplay,
                    imageLoader: imageLoader, imageMemberLookup: imageMemberLookup,
                    imageExtendedValues: imageExtendedValues,
                    imageMotionNames: imageMotionNames,
                    imageMemoLines: imageMemoLines)
                if compactSavedReplay { continuation?.retainRecentSteps() }
                saveResumeBoundary?.isolatedContinuation = continuation
            } catch {
                saveResumeBoundary?.isolatedCallFrameStatus = .unsupported
                saveResumeBoundary?.isolatedCallFrameIssue = String(describing: error)
            }
        }
    }

    mutating func resumeRootCall(_ input: ResumeInput, positions: ResumePositions,
                                  frames: ResumeFrames, readiness: ResumeReadiness,
                                  point: ResumePoint, staged: ScriptStorage?, step: inout ScriptStep) throws {
        let cursor = input.cursor
        let slot = input.slot
        let state = input.state
        let root = cursor.routines.count == 1 ? cursor.routines.first : nil
        let retainCandidate = input.retainCandidate
        let record = step.record
        let resumeInstruction = positions.active
        let frameLocals = frames.frameLocals
        let frameAliases = frames.frameAliases
        let frameAliasReferences = frames.frameAliasReferences
        let readerPrefixesSupported = readiness.prefixes
        let readerRulesSupported = readiness.rules
        let storageReadyForCandidate = readiness.storageReady
        let activeRoutine = cursor.routines.last
        let activeRoutineCanResume = point.activeRoutineCanResume
        let drawPreview = point.drawPreview
        let savedStopLabel = point.savedStopLabel
        let savedWait = point.savedWait
        let restoredScopeNames = point.restoredScopeNames
        if cursor.routines.count == 1, var staged, let target = resumeInstruction, let root,
           activeRoutineCanResume,
           let restoredScopeNames, restoredScopeNames.count == 1,
           root.nonEmptyResultObjectReferenceCount == 0,
           (root.resultButtonReference?.length ?? 0) == 0,
           storageReadyForCandidate, readerPrefixesSupported, readerRulesSupported,
           saveResumeBoundary?.globalTextObjectIssue == nil,
           saveResumeBoundary?.rootResultScalarIssue == nil {
            staged.frames[0].locals = frameLocals[0] ?? [:]
            staged.frames[0].objectAliases = frameAliases[0] ?? []
            staged.frames[0].objectAliasReferences = frameAliasReferences[0] ?? [:]
            try staged.resolveSavedFrameObjectAliases(0)
            staged.frames[0].tableScope = try Self.restoredScope(restoredScopeNames[0], storage: staged,
                frame: staged.frames[0], checkpointScope: root.rawState == 0
                    ? Self.checkpointScope(at: target.program.document.records[target.index]) : nil,
                slotHeaderVersion: slot.headerVersion, firstTitle: usesFirstTitleWindow)
            try Self.stageSavedDialogueLog(saveResumeBoundary?.statePrefix, state: state,
                                           location: record.location, storage: &staged)
            try staged.validate()
            var canProbe = root.controlBlocks.isEmpty
            if !canProbe {
                do {
                    let positions = Dictionary(uniqueKeysWithValues:
                        (saveResumeBoundary?.loopReturnCandidates ?? []).compactMap { item in
                            item.location.map { (item.blockOffset, $0) }
                        })
                    var controlPositions = positions
                    for block in root.controlBlocks where block.rawState == 2 {
                        controlPositions[block.decodedOffset] = try SaveReaderCursor.controlPosition(
                            block, in: state, reader: cursor, anchor: target.anchor, program: target.program)
                    }
                    try Self.stageSavedActiveControls(program: target.program, index: target.index,
                        blocks: root.controlBlocks, returnLocations: controlPositions, storage: &staged)
                    saveResumeBoundary?.isolatedActiveControlStatus = .inferred
                    if root.controlBlocks.allSatisfy({ $0.rawState == 3 }) {
                        saveResumeBoundary?.isolatedActiveLoopStatus = .inferred
                    }
                    canProbe = true
                } catch {
                    saveResumeBoundary?.isolatedActiveControlStatus = .unsupported
                    saveResumeBoundary?.isolatedActiveControlIssue = String(describing: error)
                    if root.controlBlocks.allSatisfy({ $0.rawState == 3 }) {
                        saveResumeBoundary?.isolatedActiveLoopStatus = .unsupported
                        saveResumeBoundary?.isolatedActiveLoopIssue = String(describing: error)
                    }
                }
            }
            if canProbe {
                if retainCandidate {
                    savedExecutionCandidate = .init(program: target.program, index: target.index,
                        storage: staged, repository: step.repository, wait: savedWait,
                        clickInitial: activeRoutine?.rawState == 4 ? activeRoutine?.skipTime : nil,
                        stopLabel: savedStopLabel,
                        streamNames: saveResumeBoundary?.statePrefix?.savedStreamNameCandidates(in: state) ?? [:],
                        directNames: saveResumeBoundary?.statePrefix?.savedDirectNameCandidates(in: state) ?? [:],
                        streamFilters: saveResumeBoundary?.statePrefix?.savedStreamFilterCandidates(in: state) ?? [:])
                }
                var continuation = try Self.probeSavedCalculations(
                    program: target.program, index: target.index, storage: staged,
                    repository: step.repository, savedWait: savedWait, savedStopLabel: savedStopLabel, drawPreview: drawPreview, drawScene: savedSceneDrawHandler, frozenLayerPreview: savedFrozenLayerPreview, eventSampleTicks: savedEventSampleTicks,
                    decodeMovie: savedMovieDecodeHandler, decodeSound: savedSoundDecodeHandler, clickAfterMovie: clickAfterSavedMovie, dialogueClicks: savedDialogueClicks, autoWaitClicks: savedAutoWaitClicks, limit: savedReplayStepLimit, compact: compactSavedReplay,
                    imageLoader: imageLoader, imageMemberLookup: imageMemberLookup,
                    imageExtendedValues: imageExtendedValues,
                    imageMotionNames: imageMotionNames,
                    imageMemoLines: imageMemoLines)
                saveResumeBoundary?.isolatedCalculation = continuation?.steps.first.flatMap {
                    $0.command.map(asciiLower) == "cal" ? $0 : nil
                }
                if compactSavedReplay { continuation?.retainRecentSteps() }
                saveResumeBoundary?.isolatedContinuation = continuation
            }
        }
    }
}
