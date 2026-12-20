import Foundation

/// Resolves V5 thread and reader sections without requiring the later engine
/// and Flash sections. The resulting frames are a continuation candidate only.
package struct SaveLegacyThreadReaderRestoreContext {
    package let state: Data
    package let thread: SaveLegacyThread
    package let reader: SaveLegacyReader

    private struct RoutinePosition {
        let program: ScriptProgram
        let index: Int
        let anchor: ScriptLocation
    }

    package init(state: Data, thread: SaveLegacyThread, reader: SaveLegacyReader) {
        self.state = state
        self.thread = thread
        self.reader = reader
    }

    /// Match saved call returns, active branches and the reader to pinned scripts.
    package func resolveResumePosition(repository: inout ScriptRepository) throws
        -> SaveLegacyDecodedState.ResumePosition {
        let routines = thread.routines
        guard (1...64).contains(routines.count), thread.rootRoutines == routines.count,
              thread.totalRoutines == routines.count, let active = routines.last,
              routines.dropLast().allSatisfy({ routine in
                  routine.rawState == 0 && routine.resultSnapshot == nil &&
                      routine.integerFields.allSatisfy { $0 == 0 } &&
                      routine.textFields.allSatisfy { $0.length == 0 }
              }) else {
            throw ResourceError.rejected("legacy_resume_routine_shape_unsupported")
        }
        if active.rawState == 0 {
            let resolved = try reader.resolveCommandContext(in: state, repository: &repository)
            let position = RoutinePosition(program: resolved.program, index: resolved.position.instructionIndex,
                                           anchor: resolved.position.source.anchor)
            let stack = try resolveFrames(at: position, repository: &repository)
            return .init(program: stack.active.program, index: stack.active.index, anchor: stack.active.anchor,
                         location: resolved.position.command, routineState: active.rawState, remainingWait: nil,
                         clickInitial: nil, stopLabel: nil, frames: stack.frames)
        }

        let command: String
        var remaining: Int32?
        var clickInitial: Int32?
        var stopLabel: String?
        switch active.rawState {
        case 2:
            // The plain stop writes -1 to both counters (0x54043a–0x540485)
            // and stores the callback in routine +0x60.
            guard active.integerFields[0] == -1, active.integerFields[1] == -1,
                  active.textFields[0].length == 0, active.textFields[2].length == 0,
                  active.textFields[1].length > 0 else {
                throw ResourceError.rejected("legacy_resume_stop_state_unsupported")
            }
            let callback = try active.textFields[1].cp932Text(in: state)
            stopLabel = callback.hasPrefix("@@") ? callback : "@@" + callback
            command = "stop"
        case 3:
            guard active.integerFields[0] > 0,
                  active.integerFields[0] == active.integerFields[1] else {
                throw ResourceError.rejected("legacy_resume_timed_wait_state_unsupported")
            }
            remaining = active.integerFields[0]
            command = "wait"
        case 4:
            // The indefinite wait avoids the positive alternate-clock
            // adjustment at 0x53e241 when input ends the wait.
            guard active.integerFields[0] == -1, active.integerFields[1] == -1 else {
                throw ResourceError.rejected("legacy_resume_click_wait_state_unsupported")
            }
            remaining = -1
            clickInitial = -1
            command = "clk"
        default:
            throw ResourceError.rejected("legacy_resume_routine_state_unsupported")
        }
        let resolved = try reader.resolveSuspendedContext(in: state, repository: &repository, command: command)
        if let stopLabel {
            try resolved.program.validateSavedStop(resolved.position.position, label: stopLabel)
        }
        let position = RoutinePosition(program: resolved.program, index: resolved.successorIndex,
                                       anchor: resolved.position.anchor)
        let stack = try resolveFrames(at: position, repository: &repository)
        return .init(program: stack.active.program, index: stack.active.index, anchor: stack.active.anchor,
                     location: stack.active.program.document.records[stack.active.index].location,
                     routineState: active.rawState, remainingWait: remaining,
                     clickInitial: clickInitial, stopLabel: stopLabel, frames: stack.frames)
    }

    private func resolveFrames(at active: RoutinePosition, repository: inout ScriptRepository)
        throws -> (active: RoutinePosition, frames: [ScriptFrame]) {
        var storage = ScriptStorage()
        try reader.restoreRuntimeConfiguration(in: state, storage: &storage)
        let routines = thread.routines
        var positions: [RoutinePosition] = []
        for routine in routines.dropFirst() {
            guard let block = routine.controlBlocks.first, block.runtimeState == 1 else {
                throw ResourceError.rejected("legacy_saved_call_return_missing")
            }
            positions.append(try resolveCallReturn(block, emptyLinePrefix: storage.noWordLineText,
                                                   repository: &repository))
        }
        positions.append(active)
        for (index, routine) in routines.enumerated() {
            let position = positions[index]
            let controls = routine.controlBlocks.dropFirst(index == 0 ? 0 : 1)
            try bindIfControls(controls, at: position, catalog: repository.catalog, storage: &storage)
            if index + 1 < positions.count {
                let next = positions[index + 1]
                try ScriptMachine.stageSavedCall(callee: next.program, anchor: next.anchor,
                    caller: position.program, returnIndex: position.index, catalog: repository.catalog, storage: &storage)
                if ScriptMachine.savedCallUsesLocalContext(position.program, returnIndex: position.index) {
                    let mapped = try ScriptMachine.mapSavedPosition((next.program, next.index, next.anchor),
                                                                   to: position.program)
                    positions[index + 1] = .init(program: mapped.program, index: mapped.index, anchor: mapped.anchor)
                }
            }
        }
        return (positions[routines.count - 1], storage.frames)
    }

    private func resolveCallReturn(_ block: SaveLegacyThread.ControlBlock, emptyLinePrefix: String?,
                                   repository: inout ScriptRepository) throws -> RoutinePosition {
        guard block.firstValue >= 0, block.secondValue >= 0, block.strings.allSatisfy({ $0.length == 0 }) else {
            throw ResourceError.rejected("legacy_saved_call_return_outside_profile")
        }
        let path = try block.firstText.cp932Text(in: state)
        let name = try block.secondText.cp932Text(in: state)
        let context = try SaveReaderCursor.resolveLabel(path: path, name: name, repository: &repository)
        let anchor = context.location
        let anchorIndex = try context.program.label(name.hasPrefix("@@") ? name : "@@" + name)
        guard let source = context.program.sources[Data(anchor.sourceFile.utf8)],
              source.sha256 == anchor.sourceSHA256 else {
            throw ResourceError.rejected("legacy_saved_call_return_source_unavailable")
        }
        let records = context.program.document.records
        let matches = try records.indices.filter { index in
            let record = records[index]
            guard record.location.sourceFile == anchor.sourceFile,
                  record.location.sourceSHA256 == anchor.sourceSHA256,
                  context.program.candidateLabelRelativeLine(anchor: anchorIndex, position: index) == Int(block.firstValue)
            else { return false }
            if record.kind == .empty, let emptyLinePrefix, emptyLinePrefix.hasPrefix("\\subp,@@") {
                return try encodeScriptCP932(emptyLinePrefix).count == Int(block.secondValue)
            }
            guard record.kind == .command, record.command.map(asciiLower) == "sub" else { return false }
            let offset = record.location.byteOffset + record.location.byteLength
            let end = source.location(offset..<offset, line: record.location.lineNumber)
            return try SaveLegacyReader.consumedLineBytes(at: end, in: source).count == Int(block.secondValue)
        }
        guard matches.count == 1, let call = matches.first, records.indices.contains(call + 1) else {
            throw ResourceError.rejected("legacy_saved_call_return_not_matched")
        }
        return .init(program: context.program, index: call + 1, anchor: anchor)
    }

    private func bindIfControls(_ controls: ArraySlice<SaveLegacyThread.ControlBlock>,
                                at position: RoutinePosition, catalog: ScriptModuleCatalog,
                                storage: inout ScriptStorage) throws {
        let program = position.program
        guard program.ancestors.indices.contains(position.index),
              let frame = storage.frames.indices.last else {
            throw ResourceError.rejected("legacy_saved_control_position_unavailable")
        }
        let starts = program.ancestors[position.index]
        guard controls.count == starts.count else {
            throw ResourceError.rejected("legacy_saved_control_stack_shape")
        }
        let records = program.document.records
        var conditions: [Int: Int32] = [:]
        for (control, start) in zip(controls, starts) {
            guard control.runtimeState == 2, control.strings.dropFirst().allSatisfy({ $0.length == 0 }),
                  let block = program.blocks[start], block.family == "if", block.conditionalShapeSupported,
                  position.index != block.conditionalElse else {
                throw ResourceError.rejected("legacy_saved_if_control_outside_profile")
            }
            let source = try catalog.resolve(control.firstText.cp932Text(in: state))
            let name = try control.secondText.cp932Text(in: state)
            let anchor = records[try program.label(name.hasPrefix("@@") ? name : "@@" + name)].location
            let opening = records[start].location
            guard opening.sourceFile == source.sourceFile, opening.sourceSHA256 == source.sourceSHA256,
                  opening.sourceFile == anchor.sourceFile, opening.sourceSHA256 == anchor.sourceSHA256,
                  opening.lineNumber - anchor.lineNumber == Int(control.firstValue),
                  let text = program.sources[Data(opening.sourceFile.utf8)], text.sha256 == opening.sourceSHA256 else {
                throw ResourceError.rejected("legacy_saved_if_control_source_unavailable")
            }
            let offset = opening.byteOffset + opening.byteLength
            let end = text.location(offset..<offset, line: opening.lineNumber)
            let expected: Int32 = block.conditionalElse.map { position.index > $0 } == true ? 0 : 1
            guard try control.strings[0].cp932Text(in: state) == String(expected),
                  try SaveLegacyReader.consumedLineBytes(at: end, in: text).count == Int(control.secondValue) else {
                throw ResourceError.rejected("legacy_saved_if_control_cursor_not_matched")
            }
            conditions[start] = expected
        }
        storage.frames[frame].controls = starts
        storage.frames[frame].ifConditions = conditions
    }
}
