import Foundation

extension ScriptStorage {
    mutating func results(string: String, integer: Int32) throws {
        guard string.utf8.count <= ScriptTextLimits.maximumValueBytes else { throw ResourceError.rejected("string_value_limit") }
        let sk = Data(asciiLower("ResultStr").utf8), ik = Data(asciiLower("ResultInt").utf8)
        guard global[sk] == nil || global[sk]?.first.typeName == "string",
              global[ik] == nil || global[ik]?.first.typeName == "integer"
        else { throw ResourceError.rejected("table_result_register_type_conflict") }
        if global[sk] == nil { global[sk] = ScriptBinding(elements: [.string(string)]) }
        else { global[sk]!.elements[0] = .string(string) }
        try resultInteger(integer)
    }

    mutating func setClickResult(_ result: Int32) throws {
        let key = Data("resultclkint".utf8)
        if let binding = global[key], binding.first.integer == nil {
            throw ResourceError.rejected("click_result_type_conflict")
        }
        if global[key] == nil { global[key] = ScriptBinding(elements: [.integer(result)]) }
        else { global[key]!.elements[0] = .integer(result) }
        try validate()
    }

    mutating func setButtonResults(handle: UInt64, label: String, resultIndex: Int32 = 0) throws {
        clearResultBindings()
        global[Data("resultobj".utf8)] = ScriptBinding(elements: [.object(handle)])
        let strings = buttonUserStrings[handle] ?? [:]
        try setConfigResultArray((0..<4).map { .string(strings[$0] ?? ($0 == 0 ? label : "")) }, string: true)
        try resultInteger(resultIndex)
    }

    /// Script-created bars use monotonic handles; their original manager appends
    /// new objects and gsc scans that list from index zero.
    mutating func setButtonEventResultRegisters(handle: UInt64) throws {
        let integerKey = Data("resultbtnint".utf8)
        let stringKey = Data("resultbtnstr".utf8)
        var integers = system[integerKey]?.elements ?? Array(repeating: .integer(0), count: 4)
        var strings = system[stringKey]?.elements ?? Array(repeating: .string(""), count: 4)
        guard integers.count == 4, strings.count == 4 else {
            throw ResourceError.rejected("button_event_result_register_shape")
        }
        for index in 0..<4 {
            guard integers[index].integer != nil, case .string = strings[index] else {
                throw ResourceError.rejected("button_event_result_register_type")
            }
            integers[index] = .integer(buttonUserIntegers[handle]?[index] ?? 0)
            strings[index] = .string(buttonUserStrings[handle]?[index] ?? "")
        }
        system[integerKey] = ScriptBinding(elements: integers)
        system[stringKey] = ScriptBinding(elements: strings)
        try validate()
    }

    mutating func setBarChangeResults() throws {
        let match = bars.filter { $0.value.changeCyclesRemaining > 0 }.min { $0.key < $1.key }
        guard let (handle, bar) = match else {
            try setButtonResults(handle: Self.nullHandle, label: "")
            return
        }
        clearResultBindings()
        global[Data("resultobj".utf8)] = ScriptBinding(elements: [.object(handle)])
        try setConfigResultArray((0..<4).map { .integer(bar.userIntegers[$0] ?? 0) }, string: false)
        try setConfigResultArray((0..<4).map { .string(bar.userStrings[$0] ?? "") }, string: true)
        bars[handle]?.changeCyclesRemaining = 0
    }

    mutating func initializeButtonRegisters() throws {
        for (name,value) in [("resultbtnstr",ScriptValue.string("")),("resultbtnint",.integer(0))] {
            let key = Data(name.utf8)
            if system[key] == nil {
                system[key] = ScriptBinding(elements: Array(repeating: value,count: 4))
                transientButtonResultNames.insert(key)
            }
        }
        try validate()
    }

    /// The native reset walks the existing result arrays in place: strings
    /// become empty, integers zero and object slots null (TValueArrayString
    /// `0x69e310`, TValueArrayInteger `0x69e134`, reached through `0x6c1be4`
    /// → `0x6caee8` → virtual slot 0). The binding and its element count stay,
    /// so reading an existing slot after a clear yields the default value
    /// rather than an unbound-name error.
    mutating func clearResultBindings() {
        guard isTitle02 else {
            for name in ["resultstr", "resultint", "resultobj"] {
                global.removeValue(forKey: Data(name.utf8))
            }
            return
        }
        for (name, replacement) in [
            ("resultstr", ScriptValue.string("")),
            ("resultint", .integer(0)),
            ("resultobj", .object(Self.nullHandle)),
        ] {
            let key = Data(name.utf8)
            guard let binding = global[key] else { continue }
            global[key] = ScriptBinding(elements: binding.elements.map { _ in replacement })
        }
    }

    mutating func setConfigResultArray(_ values: [ScriptValue], string: Bool) throws {
        let key = Data((string ? "resultstr" : "resultint").utf8)
        global[key] = ScriptBinding(elements: values)
        try validate()
    }

    /// Stage the scalar components of one saved routine result together.
    mutating func stageRoutineResultScalars(from routine: SaveReaderCursor.Routine, in state: Data) throws {
        guard let values = try routine.savedResultScalars(in: state) else { return }
        try applySavedResultScalars(values)
    }

    /// Encode the currently populated result banks. Object names must already
    /// be resolved in the save namespace by the caller.
    func encodeRoutineResultSnapshot(objectNames: [String]? = nil, buttonName: String) throws -> Data {
        func integers(_ binding: ScriptBinding?) throws -> [Int32] {
            try (binding?.elements ?? []).map {
                guard let value = $0.integer else {
                    throw ResourceError.rejected("saved_result_snapshot_requires_integer")
                }
                return value
            }
        }
        func strings(_ binding: ScriptBinding?) throws -> [String] {
            try (binding?.elements ?? []).map {
                guard case .string(let value) = $0 else {
                    throw ResourceError.rejected("saved_result_snapshot_requires_string")
                }
                return value
            }
        }
        guard let click = global[Data("resultclkint".utf8)]?.first.integer,
              let stop = resultStopInt else {
            throw ResourceError.rejected("saved_result_snapshot_click_or_stop_unavailable")
        }
        return try SaveReaderCursor.Routine.encodeResultSnapshot(
            integers: integers(global[Data("resultint".utf8)]),
            strings: strings(global[Data("resultstr".utf8)]),
            objects: objectNames ?? savedRoutineResultObjectNames(), button: buttonName,
            buttonInts: integers(system[Data("resultbtnint".utf8)]),
            buttonStrings: strings(system[Data("resultbtnstr".utf8)]), click: click, stop: stop,
            subInts: integers(global[Data("resultsubint".utf8)]),
            subStrings: strings(global[Data("resultsubstr".utf8)]))
    }

    private func savedRoutineResultObjectNames() throws -> [String] {
        let resultKey = Data("resultobj".utf8)
        let results = global[resultKey]?.elements ?? []
        guard results.count <= 16 else {
            throw ResourceError.rejected("saved_result_object_count")
        }
        let names = try results.map { value -> String in
            guard case .object(let handle) = value else {
                throw ResourceError.rejected("saved_result_object_kind_unsupported")
            }
            if isTitle02 && handle == Self.nullHandle { return "" }
            guard lists[handle] != nil || tables[handle] != nil else {
                throw ResourceError.rejected("saved_result_object_kind_unsupported")
            }
            let candidates = global.keys.filter { key in
                guard key != resultKey, !globalObjectAliases.contains(key),
                      frames.last?.locals[key] == nil, frames.last?.objectParameterNames[key] == nil,
                      key.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }),
                      let binding = global[key], binding.elements.count == 1 else { return false }
                return binding.first == .object(handle)
            }
            guard candidates.count == 1, let key = candidates.first else {
                throw ResourceError.rejected("saved_result_object_name_unresolved")
            }
            return String(decoding: key, as: UTF8.self)
        }
        return names + Array(repeating: "", count: 16 - names.count)
    }

    mutating func applySavedResultScalars(_ values: ScriptFrame.SavedResultScalars) throws {
        var candidate = self
        try candidate.setConfigResultArray(values.integers.map(ScriptValue.integer), string: false)
        try candidate.setConfigResultArray(values.strings.map(ScriptValue.string), string: true)
        if let click = values.click { try candidate.setClickResult(click) }
        if let stop = values.stop { candidate.resultStopInt = stop }
        for (name, elements) in [("resultbtnint", values.buttonInts.map(ScriptValue.integer)),
                                 ("resultbtnstr", values.buttonStrings.map(ScriptValue.string))] where !elements.isEmpty {
            candidate.system[Data(name.utf8)] = ScriptBinding(elements: elements)
        }
        for (name, elements) in [("resultsubint", values.subInts.map(ScriptValue.integer)),
                                 ("resultsubstr", values.subStrings.map(ScriptValue.string))] where !elements.isEmpty {
            candidate.global[Data(name.utf8)] = ScriptBinding(elements: elements)
        }
        try candidate.validate()
        self = candidate
    }

    struct SavedResultObjectCheck: Encodable, Sendable {
        let slot: Int
        let reference: SaveReaderCursor.Reference
        let status: EvidenceStatus
        let issue: String?
    }

    /// Candidate lookup for plain names in the staged global container.
    /// Keep text private and preserve each slot's original byte reference.
    func savedResultObjectChecks(from routine: SaveReaderCursor.Routine, in state: Data,
                                 indexedStatus: EvidenceStatus, shadowed: Set<Data>) throws -> [SavedResultObjectCheck] {
        let fields = try routine.resultObjectReferences.enumerated().compactMap { slot, field -> (Int, SaveReaderCursor.Reference, String)? in
            guard field.length != 0 else { return nil }
            return (slot, field, try field.utf16Text(in: state))
        }
        return fields.map { slot, field, name in
            let key = Data(asciiLower(name).utf8)
            let issue: String?
            if name.hasSuffix("]") {
                issue = "saved_object_index_resolution_unsupported"
            } else if !name.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
                || (48...57).contains($0) || $0 == 95 }) {
                issue = "saved_object_name_outside_profile"
            } else if indexedStatus == .unsupported || shadowed.contains(key) {
                issue = "saved_object_indexed_container_precedence_unresolved"
            } else if let binding = global[key], binding.elements.count == 1,
                      case .object(let handle) = binding.first, lists[handle] != nil || tables[handle] != nil {
                issue = nil
            } else {
                issue = "saved_object_global_candidate_unavailable"
            }
            return .init(slot: slot, reference: field, status: issue == nil ? .inferred : .unsupported, issue: issue)
        }
    }

    mutating func resultInteger(_ value: Int32) throws {
        let key = Data(asciiLower("ResultInt").utf8)
        guard global[key] == nil || global[key]?.first.typeName == "integer"
        else { throw ResourceError.rejected("table_result_register_type_conflict") }
        if global[key] == nil {
            // The native result record reserves 0x40 bytes before ResultObj.
            global[key] = ScriptBinding(elements: Array(repeating: .integer(0),count: 16))
        }
        global[key]!.elements[0] = .integer(value)
        try validate()
    }

    mutating func resultString(_ value: String) throws {
        guard value.utf8.count <= ScriptTextLimits.maximumValueBytes else { throw ResourceError.rejected("string_value_limit") }
        let key = Data(asciiLower("ResultStr").utf8)
        guard global[key] == nil || global[key]?.first.typeName == "string"
        else { throw ResourceError.rejected("table_result_register_type_conflict") }
        if global[key] == nil { global[key] = ScriptBinding(elements: [.string(value)]) }
        else { global[key]!.elements[0] = .string(value) }
        try validate()
    }
}
