import Foundation

extension ScriptRecord {
    func resetBindings(to candidate: inout ScriptStorage) throws -> String {
        let action: String
        guard (1...128).contains(self.fields.count) else {
            throw ResourceError.rejected("init_field_count_limit")
        }
        // 0x6af7ea resolves each named binding through 0x69efdc.
        var absentBindings = 0
        for slot in self.fields.indices {
            guard case .name(let name) = try ScriptExpression.parse(field(slot)) else {
                throw ResourceError.rejected("init_requires_named_binding")
            }
            // Snow's native init dispatcher routes an absent binding
            // (lookup category 0) through its no-op return at 0x6c6216.
            guard candidate.lookupCategory(name) != 0 else {
                absentBindings += 1
                continue
            }
            try candidate.resetBinding(name)
        }
        action = absentBindings == 0 ? "binding_reset_candidate" :
            "binding_reset_missing_noop_inferred"
        return action
    }

    func declareBindings(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        guard (2...129).contains(self.fields.count) else { throw ResourceError.rejected("declaration_field_count_limit") }
        let type = asciiLower(try field(0))
        var created = 0
        for slot in 1..<self.fields.count {
            let spelling = try field(slot)
            // 0x6b1b91 passes declaration fields as names, before
            // the name/index parser at 0x69fb64.
            if ScriptStorage.isDecimalDeclarationName(spelling,category: command,type: type) {
                if try candidate.declare(spelling,category: command,type: type) { created += 1 }
                continue
            }
            let name: String
            let coordinates: [ScriptExpression]
            switch try ScriptExpression.parse(spelling) {
            case .name(let raw): name = raw; coordinates = []
            case .indexed(let raw, let coordinate): name = raw; coordinates = [coordinate]
            case .rankedIndex(let raw, let indices): name = raw; coordinates = indices
            default: throw ResourceError.rejected("non_scalar_declaration_name")
            }
            guard coordinates.isEmpty || ["int","str","btn","sbtn","table","list","img","simg","obj","msg","bar"].contains(type) else {
                throw ResourceError.rejected("object_array_outside_profile")
            }
            let extents = try coordinates.reversed().map { coordinate in
                let value = try coordinate.readOnly(in: candidate, rejectingMutation: "mutating_array_dimension_outside_profile")
                guard let integer = value.integer else { throw ResourceError.rejected("array_dimension_requires_integer") }
                return max(Int32(1), integer)
            }
            let dimensions = extents.count > 1
                ? extents + Array(repeating: 1, count: ScriptArrayIndex.maximumRank - extents.count)
                : nil
            if try candidate.declare(name, category: command, type: type,
                                     count: Int(extents.first ?? 1), explicitArray: !extents.isEmpty,
                                     arrayDimensions: dimensions) {
                created += 1
            }
        }
        return created == 0 ? "preserve_existing_declaration_candidate" : "declare_\(type)_candidate"
    }

    func queryArrayCount(to candidate: inout ScriptStorage) throws -> String {
        try arity(1)
        guard case .name(let name) = try ScriptExpression.parse(field(0)) else {
            throw ResourceError.rejected("garr_requires_named_binding")
        }
        // The CG viewer queries a linear string array before binding its digit textures.
        let count = try candidate.scriptArrayCount(name, includeScalarArrays: true)
        candidate.clearResultBindings()
        try candidate.resultInteger(count)
        return "object_array_count_candidate"
    }

    func resizeVisualArrays(to candidate: inout ScriptStorage) throws -> String {
        guard (1...128).contains(self.fields.count) else {
            throw ResourceError.rejected("array_resize_field_count_limit")
        }
        for slot in self.fields.indices {
            let spelling = try field(slot)
            guard !spelling.isEmpty else { continue }
            guard case .indexed(let name, let dimension) = try ScriptExpression.parse(spelling) else {
                throw ResourceError.rejected("sarr_requires_indexed_dimension")
            }
            let value = try dimension.readOnly(in: candidate, rejectingMutation: "mutating_array_dimension_outside_profile")
            guard let count = value.integer else {
                throw ResourceError.rejected("array_dimension_requires_integer")
            }
            // 0x69d815–0x69d824 clamps each size to a minimum of one.
            try candidate.resizeGlobalVisualArray(name, requestedCount: count)
        }
        return "visual_array_resize_candidate"
    }

    func queryCollection(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        let action: String
        if command == "?n", entryScope == [ScriptStorage.systemHandle] {
            try arity(0)
            // 0x6b2ec5 clears results and copies all seven receiver slots.
            candidate.clearResultBindings()
            try candidate.setConfigResultArray(candidate.systemNameSlots.map(ScriptValue.string), string: true)
            action = "system_name_slots_query_candidate"
            return action
        }
        try arity(command == "?c" ? 0 : 1)
        if command == "?c", entryScope == [ScriptStorage.effectHandle] {
            // 0x6b6127 only reports capture mode (1), not fade-in
            // mode (4). ResultInt[1] is the priority field at +0x61.
            let capturing = candidate.effectCapturePriority != nil && candidate.fadeInDuration == nil
            let priority = candidate.fadeInDuration != nil
                ? candidate.fadeInPriority ?? 60_000 : candidate.effectCapturePriority ?? 65_535
            candidate.clearResultBindings()
            try candidate.setConfigResultArray([.integer(capturing ? 1 : 0), .integer(priority)],string: false)
            action = "effect_capture_status_query_candidate"
            return action
        }
        if command == "?c", entryScope == [ScriptStorage.dialogueLogHandle] {
            // The native query reads the count of the 256-entry dialogue ring at +0x04.
            candidate.clearResultBindings()
            try candidate.resultInteger(Int32(min(256, candidate.dialogueLogEntries.count)))
            action = "dialogue_log_count_candidate"
            return action
        }
        guard entryScope.count == 1,
              let handle = entryScope.first,
              (command != "?n" && candidate.lists[handle] != nil) ||
                candidate.tables[handle] != nil else {
            throw ResourceError.rejected("list_query_requires_single_scope")
        }
        if command == "?c" {
            candidate.clearResultBindings()
            guard let count = candidate.lists[handle]?.lineCount ?? candidate.tables[handle]?.count else {
                throw ResourceError.rejected("list_query_requires_single_scope")
            }
            try candidate.resultInteger(Int32(count))
            action = "list_count_candidate"
        } else {
            let value = try readOperand(0, in: candidate, rejectingMutation: "mutating_list_index")
            guard let index = value.integer else { throw ResourceError.rejected("list_index_requires_integer") }
            candidate.clearResultBindings()
            if command == "?n" {
                guard let table = candidate.tables[handle] else {
                    throw ResourceError.rejected("list_query_requires_single_scope")
                }
                try candidate.resultString(table.name(at: index))
                action = "table_name_candidate"
                return action
            }
            let line: String
            if let list = candidate.lists[handle] {
                line = try list.line(at: index)
                action = "list_line_candidate"
            } else {
                // 0x6ce150 reads the value by sorted row index at 0x56396c.
                guard let table = candidate.tables[handle] else {
                    throw ResourceError.rejected("list_query_requires_single_scope")
                }
                let name = try table.name(at: index)
                line = try table.value(for: name) ?? ""
                action = "table_value_at_index_candidate"
            }
            try candidate.resultString(line)
            if candidate.lists[handle] != nil {
                try candidate.resultInteger(try ScriptStringList.integerCache(line))
            }
        }
        return action
    }

    func sortTable(to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(0)
        guard entryScope.count == 1,
              let handle = entryScope.first,
              var table = candidate.tables[handle] else {
            throw ResourceError.rejected("sort_requires_single_table")
        }
        table.sortKeys()
        candidate.tables[handle] = table
        return "table_sort_candidate"
    }

    func assignCollection(_ command: String, to candidate: inout ScriptStorage) throws -> String {
        let action: String
        try arity(1)
        let handles = try candidate.scopedTables()
        let operand = try ScriptExpression.parse(field(0))
        guard case .name(let name) = operand, case .object(let source) = try candidate.read(name)
        else { throw ResourceError.rejected("table_transfer_requires_named_tables") }
        if command == "asn", let sourceList = candidate.lists[source],
           handles.allSatisfy({ candidate.lists[$0] != nil }) {
            for handle in handles { candidate.lists[handle] = sourceList }
            try candidate.validate()
            action = "list_assign_candidate"
            return action
        }
        guard let sourceTable = candidate.tables[source], handles.allSatisfy({ candidate.tables[$0] != nil })
        else { throw ResourceError.rejected("table_transfer_requires_named_tables") }
        for handle in handles {
            if command == "asn" {
                candidate.tables[handle] = sourceTable
            } else {
                guard var table = candidate.tables[handle] else {
                    throw ResourceError.rejected("table_transfer_requires_named_tables")
                }
                try table.overlayNonemptyValues(from: sourceTable)
                candidate.tables[handle] = table
            }
        }
        try candidate.validate()
        action = command == "asn" ? "table_assign_candidate" : "table_overlay_nonempty_candidate"
        return action
    }

    func writeUserInteger(to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        let action: String
        guard (1...4).contains(self.fields.count),
              entryScope.count == 1,
              let handle = entryScope.first,
              candidate.buttons.contains(handle) || candidate.images[handle] != nil || candidate.bars[handle] != nil else {
            throw ResourceError.rejected("button_user_integer_shape")
        }
        // 0x6c7df4 processes four optional slots in order.
        for slot in self.fields.indices {
            let raw = try field(slot)
            if raw.isEmpty { continue }
            let value = try ScriptExpression.parse(raw).readOnly(in: candidate, rejectingMutation: "mutating_button_user_integer_operand")
            guard let integer = value.integer else {
                throw ResourceError.rejected("button_user_integer_requires_integer")
            }
            if candidate.bars[handle] != nil { candidate.bars[handle]?.userIntegers[slot] = integer }
            else { candidate.buttonUserIntegers[handle,default: [:]][slot] = integer }
        }
        action = candidate.bars[handle] != nil ? "bar_user_integer_candidate" :
            (candidate.images[handle] != nil ? "image_user_integer_candidate" : "button_user_integer_candidate")
        return action
    }

    func readUserInteger(to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        let action: String
        try arity(0)
        guard entryScope.count == 1,
              let handle = entryScope.first else {
            throw ResourceError.rejected("user_integer_query_requires_single_scope")
        }
        let values: [Int: Int32]
        if let bar = candidate.bars[handle] {
            values = bar.userIntegers
            action = "bar_user_integer_query_candidate"
        } else if candidate.buttons.contains(handle) {
            values = candidate.buttonUserIntegers[handle] ?? [:]
            action = "button_user_integer_query_candidate"
        } else if candidate.images[handle] != nil {
            values = candidate.buttonUserIntegers[handle] ?? [:]
            action = "image_user_integer_query_candidate"
        } else {
            throw ResourceError.rejected("user_integer_query_requires_button_or_bar")
        }
        candidate.clearResultBindings()
        try candidate.setConfigResultArray((0..<4).map { .integer(values[$0] ?? 0) }, string: false)
        return action
    }

    func readUserString(to candidate: inout ScriptStorage) throws -> String {
        let entryScope = try candidate.requireTableScope()
        try arity(0)
        guard entryScope.count == 1,
              let handle = entryScope.first,
              candidate.buttons.contains(handle) || candidate.images[handle] != nil else {
            throw ResourceError.rejected("user_string_query_requires_image_or_button")
        }
        let values = candidate.buttonUserStrings[handle] ?? [:]
        candidate.clearResultBindings()
        try candidate.setConfigResultArray((0..<4).map { .string(values[$0] ?? "") }, string: true)
        return "image_or_button_user_string_query_candidate"
    }
}
