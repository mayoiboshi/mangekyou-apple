import Foundation

extension ScriptMachine {
    func skipped(_ range: Range<Int>) throws -> ScriptSkippedSpan? {
        let records = program.document.records
        guard !range.isEmpty else { return nil }
        guard range.lowerBound >= 0, range.upperBound <= records.count else {
            throw ResourceError.rejected("invalid_script_skip_bounds")
        }
        let slice = records[range]
        guard let first = slice.first?.location, let last = slice.last?.location else { return nil }
        let start = first.byteOffset, end = last.byteOffset + last.byteLength
        var kinds: [String: Int] = [:]
        for r in slice { kinds[r.kind.rawValue,default: 0] += 1 }
        let file = Data(first.sourceFile.utf8)
        guard let source = program.sources[file], slice.allSatisfy({ Data($0.location.sourceFile.utf8) == file })
        else { throw ResourceError.rejected("cross_source_skip_outside_profile") }
        var previous = start
        for record in slice {
            guard record.location.byteOffset >= previous else { throw ResourceError.rejected("repeated_source_skip_outside_profile") }
            previous = record.location.byteOffset+record.location.byteLength
        }
        return ScriptSkippedSpan(location: source.location(start..<end,line: first.lineNumber),
            recordCount: slice.count,recordTypes: kinds)
    }

    mutating func queryVariable(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(1)
        let name: String
        switch try ScriptExpression.parse(record.field(0)) {
        case .name(let base):
            name = base
        case .indexed(let base, .literal("0")) where step.storage.isTitle02:
            // include_route.s:144 probes the first element before declaring
            // both route arrays. Every live binding has at least one element.
            name = base
        default:
            throw ResourceError.rejected("variable_exists_requires_bare_name")
        }
        if step.storage.selectsPrimaryScriptSource, let restored = savedExecutionCandidate, isLinkedLogTask {
            // 0x6b157f queries the selected instance; 0x6b15a9 sets the caller's result.
            step.storage.clearResultBindings()
            try step.storage.resultInteger(restored.storage.lookupCategory(name))
            step.action = "linked_log_restored_variable_category"
        } else {
            try step.storage.resultInteger(step.storage.lookupCategory(name))
            step.action = "variable_exists_category_candidate"
        }
    }

    mutating func calculateMedian(_ step: inout ScriptStep) throws {
        let record = step.record
        guard record.fields.count == 3 else {
            throw ResourceError.rejected("sat_operand_count_outside_profile")
        }
        var operands: [Int32] = []
        operands.reserveCapacity(3)
        for slot in record.fields.indices {
            let expression = try calculationExpression(record.field(slot))
            let value = try expression.readOnly(in: step.storage, rejectingMutation: "mutating_sat_operand_outside_profile")
            guard case .integer(let integer) = value else {
                throw ResourceError.rejected("sat_integer_operand_required")
            }
            operands.append(integer)
        }
        // Static FUN_006e773c/type-0x16 computes the median of three
        // integer operands, clears result bindings, then writes ResultInt.
        // Binding this type-specific handler to every script context remains inferred.
        step.storage.clearResultBindings()
        try step.storage.resultInteger(operands.sorted()[1])
        step.action = "sat_median_candidate"
    }

    mutating func evaluateCondition(_ step: inout ScriptStep, command: String) throws {
        let record = step.record
        var candidate = step.storage
        defer { step.storage = candidate }
        if command == "if" { try record.arity(1) }
        else if !(1...32).contains(record.fields.count) {
            throw ResourceError.rejected("calculate_operand_count_outside_profile")
        }
        var evaluated = ScriptValue.integer(0)
        for slot in record.fields.indices {
            let raw = try record.field(slot)
            // The original cal dispatch advances past a null field (0x6b02b7).
            if command == "cal", raw.isEmpty { continue }
            if command == "cal", raw.hasSuffix("++") || raw.hasSuffix("--") {
                guard case .name(let name) = try calculationExpression(String(raw.dropLast(2))) else {
                    throw ResourceError.rejected("calculate_update_requires_named_target")
                }
                try candidate.updateInteger(name,delta: raw.hasSuffix("++") ? 1 : -1)
                evaluated = .integer(1)
                continue
            }
            // Inferred for the two ?skp checks in this edition's custom
            // callback. A bare bang remains invalid in the general parser.
            let skipFlagCheck = candidate.isTitle02 && command == "if" && raw == "ResultInt[0]==!"
                && record.location.sourceFile.hasSuffix("/avg/imoscripter_custom.s")
            let expression = try calculationExpression(skipFlagCheck ? "ResultInt[0]==1" : raw)
            if command == "if", case .binary("=",_,_) = expression { throw ResourceError.rejected("assignment_condition_outside_profile") }
            // Carry an already verified sound reference through a
            // direct alias copy; never evaluate an index twice.
            let directName: String?
            let directIndexed: String?
            if case .binary("=", _, .indexed(let name, _)) = expression {
                directName = nil; directIndexed = asciiLower(name)
            } else if case .binary("=", _, .name(let name)) = expression {
                directName = asciiLower(name); directIndexed = nil
            } else { directName = nil; directIndexed = nil }
            var observedImage: (text: String, handle: UInt64)?
            var observedSound: (index: Int32, handle: UInt64)?
            // Capturing a copy permits a single atomic command commit; not original-engine error behavior.
            evaluated = try expression.evaluate(secondTitleComparisons: candidate.isTitle02, read: { name in
                let value = try candidate.read(name)
                if asciiLower(name) == directName, case .object(let handle) = value,
                   let index = candidate.recordedSoundAliasIndex(source: name, index: 0, handle: handle) {
                    observedSound = (index, handle)
                }
                return value
            }, write: { name, value in
                try candidate.write(name, value)
                if let observedImage, value == .object(observedImage.handle) {
                    try candidate.recordAliasReference(target: name, index: 0, text: observedImage.text,
                                                       handle: observedImage.handle)
                }
                if let observedSound, value == .object(observedSound.handle) {
                    try candidate.recordSoundAliasReference(target: name, index: 0,
                        soundIndex: observedSound.index, handle: observedSound.handle)
                }
            }, readIndexed: { name, index in
                let value = try candidate.readIndexed(name, index)
                if asciiLower(name) == directIndexed, case .object(let handle) = value {
                    if directIndexed == "imo_image", candidate.images[handle] != nil,
                       candidate.frames.last?.locals[Data("imo_image".utf8)] == nil,
                       candidate.global[Data("imo_image".utf8)] != nil,
                       !candidate.globalObjectAliases.contains(Data("imo_image".utf8)) {
                        observedImage = ("imo_image[\(index)]", handle)
                    }
                    if directIndexed == "snd" { observedSound = (index, handle) }
                    else if let soundIndex = candidate.recordedSoundAliasIndex(source: name, index: index, handle: handle) {
                        observedSound = (soundIndex, handle)
                    }
                }
                return value
            }, writeIndexed: { name, index, value in
                try candidate.writeIndexed(name, index, value)
                if let observedSound, value == .object(observedSound.handle) {
                    try candidate.recordSoundAliasReference(target: name, index: index,
                        soundIndex: observedSound.index, handle: observedSound.handle)
                }
            })
        }
        step.result = evaluated; step.action = "calculate"
        if command == "if" {
            guard let value = evaluated.integer, let block = program.blocks[pc], block.family == "if" else { throw ResourceError.rejected("if_type_or_structure_outside_profile") }
            guard block.conditionalShapeSupported else {
                throw ResourceError.rejected("if_marker_shape_outside_profile")
            }
            if value == 1 {
                candidate.frames[candidate.frames.count-1].controls.append(pc)
                candidate.frames[candidate.frames.count-1].ifConditions[pc] = value
                step.action = "if_exact_one_true"
            }
            else {
                let destination = block.conditionalElse ?? block.end
                step.next = destination+1; step.skip = try skipped((pc+1)..<step.next); step.action = "if_not_exact_one"
                if block.conditionalElse != nil {
                    candidate.frames[candidate.frames.count-1].controls.append(pc)
                    candidate.frames[candidate.frames.count-1].ifConditions[pc] = value
                }
            }
        }
    }

    mutating func selectCase(_ step: inout ScriptStep) throws {
        let record = step.record
        let records = program.document.records
        try record.arity(1)
        guard let block = program.blocks[pc], block.family == "case",
              block.markers.allSatisfy({ ["of","ans","else"].contains(asciiLower(records[$0].command ?? "")) }) else {
            throw ResourceError.rejected("case_marker_shape_outside_profile")
        }
        func readCaseOperand(_ raw: String) throws -> ScriptValue {
            try ScriptExpression.parse(raw).readOnly(in: step.storage, rejectingMutation: "mutating_case_operand")
        }
        let selector = try readCaseOperand(record.field(0))
        var selected: Int?, fallback: Int?
        for marker in block.markers {
            let branch = records[marker]
            if asciiLower(branch.command ?? "") == "else" {
                guard fallback == nil, branch.fields.isEmpty, marker == block.markers.last else {
                    throw ResourceError.rejected("case_default_shape_outside_profile")
                }
                fallback = marker
                continue
            }
            guard !branch.fields.isEmpty, branch.fields.allSatisfy({ $0.key == nil }) else {
                throw ResourceError.rejected("case_branch_shape_outside_profile")
            }
            if selected != nil { continue }
            for operand in branch.fields {
                // FUN_006bb02c's native `of` loop checks each
                // fetched field pointer before parsing it. An
                // empty trailing alternative is therefore absent,
                // not an expression with value zero.
                if operand.raw.isEmpty { continue }
                let match = try readCaseOperand(operand.raw)
                switch (selector,match) {
                case (.integer(let lhs),.integer(let rhs)):
                    if lhs == rhs { selected = marker }
                case (.string(let lhs),.string(let rhs)):
                    if asciiLower(lhs).utf8.elementsEqual(asciiLower(rhs).utf8) { selected = marker }
                default: throw ResourceError.rejected("case_operand_type_outside_profile")
                }
                if selected != nil { break }
            }
        }
        if let destination = selected ?? fallback {
            step.storage.frames[step.storage.frames.count-1].controls.append(pc)
            step.next = destination+1
        } else {
            step.next = block.end+1
        }
        step.skip = try skipped((pc+1)..<step.next)
        step.action = "case_dispatch_candidate"
    }

    mutating func beginLoop(_ step: inout ScriptStep) throws {
        let record = step.record
        let records = program.document.records
        guard let block = program.blocks[pc], block.family == "for",
              block.markers.allSatisfy({ ["brk", "cnt"].contains(asciiLower(records[$0].command ?? "")) && records[$0].fields.isEmpty }) else {
            throw ResourceError.rejected("for_control_markers_outside_profile")
        }
        let plan = try ScriptForPlan(record.fields)
        if try plan.enter(&step.storage) {
            step.storage.frames[step.storage.frames.count-1].controls.append(pc)
            step.storage.frames[step.storage.frames.count-1].forPlans[pc] = plan
            step.action = "for_enter_candidate"
        } else {
            step.next = block.end+1; step.skip = try skipped((pc+1)..<step.next); step.action = "for_initial_condition_false"
        }
    }

    mutating func controlLoop(_ step: inout ScriptStep, command: String) throws {
        let record = step.record
        try record.arity(0)
        let frame = step.storage.frames.count-1
        guard let start = program.startsByMarker[pc], let block = program.blocks[start],
              block.family == "for", step.storage.frames[frame].forPlans[start] != nil,
              let index = step.storage.frames[frame].controls.lastIndex(of: start),
              step.storage.frames[frame].controls.dropFirst(index+1).allSatisfy({ program.blocks[$0]?.family == "if" })
        else { throw ResourceError.rejected("loop_transfer_without_supported_loop") }
        let removedIfs = step.storage.frames[frame].controls.dropFirst(index + 1)
        for item in removedIfs { step.storage.frames[frame].ifConditions.removeValue(forKey: item) }
        step.storage.frames[frame].controls.removeSubrange((index+1)...)
        if command == "brk" {
            // 0x6b7139 selects the break path. Remove the loop
            // without running its update at the end marker.
            step.storage.frames[frame].controls.removeLast()
            step.storage.frames[frame].forPlans.removeValue(forKey: start)
            step.next = block.end + 1
            step.action = "for_break_candidate"
        } else {
            step.next = block.end
            step.action = "for_continue_to_update_candidate"
        }
        step.skip = try skipped((pc+1)..<step.next)
    }

    mutating func enterThen(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(0)
        guard step.storage.frames.last?.controls.last == program.startsByMarker[pc] else { throw ResourceError.rejected("then_without_active_if") }
        step.action = "then_marker"
    }

    mutating func skipRemainingBranch(_ step: inout ScriptStep, command: String) throws {
        let record = step.record
        if command == "else" { try record.arity(0) }
        guard let start = program.startsByMarker[pc], step.storage.frames.last?.controls.last == start,
              let block = program.blocks[start], block.family == "case" || (command == "else" && block.family == "if") else { throw ResourceError.rejected("branch_marker_without_active_block") }
        step.storage.frames[step.storage.frames.count-1].controls.removeLast()
        step.storage.frames[step.storage.frames.count-1].ifConditions.removeValue(forKey: start)
        step.next = block.end+1
        step.skip = try skipped((pc+1)..<step.next); step.action = block.family == "case" ? "case_skip_remaining_candidate" : "skip_else_after_true"
    }

    mutating func endBlock(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(0)
        guard let start = program.startsByEnd[pc], step.storage.frames.last?.controls.last == start else { throw ResourceError.rejected("end_without_active_if") }
        if program.blocks[start]?.family == "for" {
            guard let plan = step.storage.frames.last?.forPlans[start] else { throw ResourceError.rejected("for_plan_missing") }
            if try plan.advance(&step.storage) { step.next = start+1; step.action = "for_update_then_repeat" }
            else {
                step.storage.frames[step.storage.frames.count-1].controls.removeLast()
                step.storage.frames[step.storage.frames.count-1].forPlans.removeValue(forKey: start); step.action = "for_update_then_exit"
            }
        } else {
            step.storage.frames[step.storage.frames.count-1].controls.removeLast()
            step.storage.frames[step.storage.frames.count-1].ifConditions.removeValue(forKey: start)
            step.action = program.blocks[start]?.family == "case" ? "end_case_candidate" : "end_if"
        }
    }

    mutating func readVariable(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(2)
        let target = try record.field(0)
        let source = try step.storage.read(record.field(1))
        // The fixed EXE's vget branch resolves both operand
        // types before copying into the current variable scope.
        try step.storage.writeTransferredVariableCandidate(source, to: target)
        step.action = "variable_get_candidate"
    }

    mutating func writeVariable(_ step: inout ScriptStep) throws {
        let record = step.record
        try record.arity(2)
        let target = try record.field(0)
        let value = try ScriptExpression.parse(record.field(1)).readOnly(in: step.storage, rejectingMutation: "mutating_vset_operand")
        // Preserve the declared destination type; only scalar,
        // list and table transfers have a bounded host mapping.
        try step.storage.writeTransferredVariableCandidate(value, to: target)
        step.action = "variable_set_candidate"
    }
}
