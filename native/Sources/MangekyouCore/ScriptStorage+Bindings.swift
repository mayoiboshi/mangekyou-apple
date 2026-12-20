import Foundation

extension ScriptStorage {
    func isAliasTarget(_ handle: UInt64) -> Bool {
        Self.isStreamHandle(handle) || handle == Self.cameraHandle || tables[handle] != nil || lists[handle] != nil
            || images[handle] != nil || messages[handle] != nil || buttons.contains(handle)
    }

    func readIndexed(_ raw: String, _ index: ScriptArrayIndex) throws -> ScriptValue {
        switch index {
        case .single(let scalar): return try readIndexed(raw, scalar)
        case .coordinates(let coordinates): return try readIndexed(raw, flatArrayIndex(raw, coordinates))
        }
    }

    private func flatArrayIndex(_ raw: String, _ coordinates: [Int32]) throws -> Int32 {
        let key = Data(asciiLower(raw).utf8)
        guard let binding = frames.last?.locals[key] ?? global[key] ?? system[key] else {
            throw ResourceError.unboundScalarNameSHA256(key.sha256Hex)
        }
        if case .object = binding.first {
            throw ResourceError.rejected("ranked_object_array_outside_profile")
        }
        guard (2...ScriptArrayIndex.maximumRank).contains(coordinates.count) else {
            throw ResourceError.rejected("array_dimension_count_limit")
        }
        // Snow raw 0x3400ac–0x3400e7 stores the rightmost coordinate first.
        // 0x33e47c–0x33e4e9 uses unit stride there and checks the signed flat index.
        let dimensions = binding.savedArrayDimensions
        var index: Int32 = 0
        var stride: Int32 = 1
        for (coordinate, extent) in zip(coordinates.reversed(), dimensions) {
            index = index &+ (coordinate &* stride)
            stride *= extent
        }
        return index
    }

    mutating func writeIndexed(_ raw: String, _ index: ScriptArrayIndex, _ value: ScriptValue) throws {
        switch index {
        case .single(let scalar): try writeIndexed(raw, scalar, value)
        case .coordinates(let coordinates):
            let offset = try flatArrayIndex(raw, coordinates)
            try writeIndexed(raw, offset, value)
        }
    }

    mutating func writeIndexed(_ raw: String, _ index: Int32, _ value: ScriptValue) throws {
        let key = Data(asciiLower(raw).utf8)
        if key == Data("resultint".utf8), global[key] == nil, frames.last?.locals[key] == nil, system[key] == nil,
           (0..<16).contains(index), value.integer != nil || {
               if case .string = value { return true }
               return false
           }() {
            try resultInteger(0)
        }
        if key == Data("resultstr".utf8), global[key] == nil, frames.last?.locals[key] == nil,
           system[key] == nil, (0..<16).contains(index), case .string = value {
            // A new command clears the result bindings. An explicit write
            // can establish the string slots again, like ResultInt.
            try setConfigResultArray(Array(repeating: .string(""), count: 16), string: true)
        }
        if (0..<16).contains(index), frames.last?.locals[key] == nil,
           let binding = global[key], binding.elements.count <= Int(index) {
            let defaultValue: ScriptValue?
            switch asciiLower(raw) {
            case "resultstr": defaultValue = .string("")
            case "resultint": defaultValue = .integer(0)
            default: defaultValue = nil
            }
            if let defaultValue {
                var candidate = self
                candidate.global[key]?.elements.append(contentsOf:
                    repeatElement(defaultValue, count: Int(index) + 1 - binding.elements.count))
                try candidate.validate()
                _ = try candidate.readIndexed(raw, index)
                try candidate.writeElement(raw, index: Int(index), value: value)
                self = candidate
                return
            }
        }
        _ = try readIndexed(raw,index)
        try writeElement(raw,index: Int(index),value: value)
    }

    private func aliasReferenceBytes() -> Int {
        let dictionaries = [globalAliasReferences] + frames.map(\.objectAliasReferences)
        return dictionaries.reduce(0) { total, dictionary in
            total + dictionary.values.reduce(0) { sum, entries in
                sum + entries.reduce(0) { $0 + ($1?.utf8.count ?? 0) }
            }
        }
    }

    private func aliasReference(source: String, index: Int32, handle: UInt64) -> String? {
        let key = Data(asciiLower(source).utf8)
        guard index >= 0, let frame = frames.last else { return nil }
        let binding: ScriptBinding?
        let references: [String?]?
        if frame.locals[key] != nil {
            guard frame.objectAliases.contains(key) else { return nil }
            binding = frame.locals[key]; references = frame.objectAliasReferences[key]
        } else {
            guard globalObjectAliases.contains(key) else { return nil }
            binding = global[key]; references = globalAliasReferences[key]
        }
        guard let binding, binding.elements.indices.contains(Int(index)),
              binding.elements[Int(index)] == .object(handle),
              let references, references.indices.contains(Int(index)) else { return nil }
        return references[Int(index)]
    }

    func savedSoundAliasTexts(_ key: Data) -> [String]? {
        guard globalObjectAliases.contains(key), let binding = global[key],
              let refs = globalAliasReferences[key], refs.count == binding.elements.count else { return nil }
        var result: [String] = []
        for (value, saved) in zip(binding.elements, refs) {
            guard case .object(let handle) = value, let text = saved else { return nil }
            if text.isEmpty {
                guard handle == Self.nullHandle else { return nil }
            } else {
                guard text.hasPrefix("snd["), text.hasSuffix("]"),
                      let index = Int32(text.dropFirst(4).dropLast()), text == "snd[\(index)]",
                      (try? readIndexed("snd", index)) == .object(handle) else { return nil }
            }
            result.append(text)
        }
        return result
    }

    func savedObjectAliasTexts(_ key: Data) -> [String]? {
        guard globalObjectAliases.contains(key), let binding = global[key],
              let references = globalAliasReferences[key], references.count == binding.elements.count else { return nil }
        var result: [String] = []
        for (value, saved) in zip(binding.elements, references) {
            guard case .object(let expected) = value, let text = saved else { return nil }
            if text.isEmpty {
                guard expected == Self.nullHandle else { return nil }
                result.append(text)
                continue
            }
            guard let expression = try? ScriptExpression.parse(text),
                  let resolved = try? expression.evaluate(read: { try self.read($0) },
                    write: { _, _ in throw ResourceError.rejected("saved_object_alias_write_forbidden") },
                    readArray: { try self.readIndexed($0, $1) }),
                  case .object(let handle) = resolved, handle == expected, isAliasTarget(handle) else { return nil }
            result.append(text)
        }
        return result
    }

    func recordedSoundAliasIndex(source: String, index: Int32, handle: UInt64) -> Int32? {
        guard let reference = aliasReference(source: source, index: index, handle: handle),
              reference.hasPrefix("snd["), reference.hasSuffix("]"),
              let value = Int32(reference.dropFirst(4).dropLast()),
              (try? readIndexed("snd", value)) == .object(handle) else { return nil }
        return value
    }

    // The caller supplies an index observed during the same direct expression
    // evaluation; do not re-evaluate the original index expression.
    mutating func recordSoundAliasReference(target: String, index: Int32, soundIndex: Int32, handle: UInt64) throws {
        guard try readIndexed("snd", soundIndex) == .object(handle) else { return }
        try recordAliasReference(target: target, index: index, text: "snd[\(soundIndex)]", handle: handle)
    }

    mutating func recordAliasReference(target: String, index: Int32, text: String, handle: UInt64) throws {
        let key = Data(asciiLower(target).utf8), frameIndex = frames.count - 1
        guard index >= 0 else { return }
        let local = frames[frameIndex].locals[key] != nil
        let binding = local ? frames[frameIndex].locals[key] : global[key]
        let references = local ? frames[frameIndex].objectAliasReferences[key] : globalAliasReferences[key]
        guard local ? frames[frameIndex].objectAliases.contains(key) : globalObjectAliases.contains(key),
              let binding, binding.elements.indices.contains(Int(index)), binding.elements[Int(index)] == .object(handle),
              let references, references.indices.contains(Int(index)) else { return }
        guard aliasReferenceBytes() - (references[Int(index)]?.utf8.count ?? 0) + text.utf8.count <= 8 * 1024 * 1024 else {
            throw ResourceError.rejected("object_alias_reference_storage_limit")
        }
        if local { frames[frameIndex].objectAliasReferences[key]?[Int(index)] = text }
        else { globalAliasReferences[key]?[Int(index)] = text }
    }

    mutating func resetBinding(_ raw: String) throws {
        let key = Data(asciiLower(raw).utf8)
        let frame = frames.count - 1
        guard let binding = frames[frame].locals[key] ?? global[key] ?? system[key] else { return }
        let value: ScriptValue
        switch binding.first {
        case .integer: value = .integer(0)
        case .string: value = .string("")
        default: throw ResourceError.rejected("init_binding_type_outside_profile")
        }
        var reset = binding
        reset.elements = Array(repeating: value, count: binding.elements.count)
        if frames[frame].locals[key] != nil { frames[frame].locals[key] = reset }
        else if global[key] != nil { global[key] = reset }
        else { system[key] = reset }
    }

    mutating func updateInteger(_ name: String, delta: Int32) throws {
        guard let value = try read(name).integer else { throw ResourceError.rejected("for_update_requires_integer") }
        let next = value.addingReportingOverflow(delta)
        guard !next.overflow else { throw ResourceError.rejected("for_update_overflow_outside_profile") }
        try write(name,.integer(next.partialValue))
    }

    mutating func write(_ raw: String, _ value: ScriptValue) throws {
        try writeElement(raw,index: 0,value: value)
    }

    mutating func swapScalarBindings(_ first: ScriptExpression, _ second: ScriptExpression,
                                     firstValue: ScriptValue, secondValue: ScriptValue) throws {
        func coordinate(_ expression: ScriptExpression) throws -> Int32 {
            try ScriptExpression.indexInteger(expression.evaluate(read: read, write: { _,_ in
                throw ResourceError.rejected("mutating_swap_operand")
            }, readArray: readIndexed))
        }
        func target(_ expression: ScriptExpression) throws -> (name: String, index: ScriptArrayIndex?) {
            switch expression {
            case .name(let name):
                return (name, nil)
            case .indexed(let name, let index):
                return (name, try .single(coordinate(index)))
            case .rankedIndex(let name, let coordinates):
                return (name, try .coordinates(ScriptExpression.evaluateCoordinates(coordinates, evaluate: coordinate)))
            default:
                throw ResourceError.rejected("swap_requires_scalar_bindings")
            }
        }

        let destinations = try [target(first), target(second)]
        var staged = self
        for (destination, value) in zip(destinations, [secondValue, firstValue]) {
            if let index = destination.index {
                try staged.writeIndexed(destination.name, index, value)
            } else {
                try staged.write(destination.name, value)
            }
        }
        self = staged
    }

    mutating func writeTransferredVariableCandidate(_ value: ScriptValue, to raw: String) throws {
        let target = try read(raw)
        guard target.typeName == value.typeName else {
            throw ResourceError.rejected("variable_transfer_type_mismatch")
        }
        if case .object(let targetHandle) = target, case .object(let sourceHandle) = value {
            if let source = lists[sourceHandle], lists[targetHandle] != nil {
                lists[targetHandle] = source
                return
            }
            if let source = tables[sourceHandle], tables[targetHandle] != nil {
                tables[targetHandle] = source
                return
            }
            throw ResourceError.rejected("variable_transfer_object_type_outside_profile")
        }
        try write(raw, value)
    }

    private mutating func writeElement(_ raw: String, index: Int, value source: ScriptValue) throws {
        var value = source
        let name = Data(asciiLower(raw).utf8), i = frames.count-1
        guard let previous = frames[i].locals[name] ?? global[name] ?? system[name]
        else { throw ResourceError.rejected("assignment_target_not_declared") }
        let localAlias = frames[i].objectAliases.contains(name)
        if localAlias || (frames[i].locals[name] == nil && globalObjectAliases.contains(name)) {
            let reference: ScriptValue?
            if case .string(let target) = value {
                let key = Data(asciiLower(target).utf8)
                if let handle = frames[i].objectParameterNames[key] {
                    reference = .object(handle)
                } else {
                    reference = try read(target)
                }
            } else {
                reference = value
            }
            guard case .object(let handle)? = reference,
                  isAliasTarget(handle) else {
                throw ResourceError.rejected("object_alias_target_outside_profile")
            }
            let references = localAlias ? frames[i].objectAliasReferences[name] : globalAliasReferences[name]
            guard let references, references.indices.contains(index) else {
                throw ResourceError.rejected("object_alias_reference_shape")
            }
            let savedText: String?
            if case .string(let text) = source, text.utf8.count <= 8192 { savedText = text }
            else { savedText = nil }
            guard aliasReferenceBytes() - (references[index]?.utf8.count ?? 0) + (savedText?.utf8.count ?? 0) <= 8 * 1024 * 1024 else {
                throw ResourceError.rejected("object_alias_reference_storage_limit")
            }
            if localAlias {
                frames[i].locals[name]!.elements[index] = .object(handle)
                frames[i].objectAliasReferences[name]?[index] = savedText
            } else {
                global[name]!.elements[index] = .object(handle)
                globalAliasReferences[name]?[index] = savedText
            }
            return
        }
        // The original write path uses the target tag with the evaluated
        // descriptor. String evaluation fills its numeric field through
        // 0x415a90, with zero as the conversion fallback.
        if previous.first.typeName == "integer", case .string(let text) = value {
            value = .integer(ScriptExpression.integerTextCache(text) ?? 0)
        } else if previous.first.typeName == "string", case .integer(let integer) = value {
            value = .string(String(integer))
        }
        guard previous.first.typeName == value.typeName, value.typeName != "object"
        else { throw ResourceError.rejected("scalar_assignment_type_outside_profile") }
        var growsStringStorage = false
        if case .string(let text) = value {
            let bytes = text.utf8.count
            guard bytes <= ScriptTextLimits.maximumValueBytes else { throw ResourceError.rejected("string_value_limit") }
            if case .string(let old) = previous.elements[index] {
                growsStringStorage = bytes > old.utf8.count
            } else {
                growsStringStorage = bytes > 0
            }
        }
        if frames[i].locals[name] != nil { frames[i].locals[name]!.elements[index] = value }
        else if global[name] != nil { global[name]!.elements[index] = value }
        else { system[name]!.elements[index] = value }
        // Replacing an existing slot cannot grow bindings, arrays, tables or lists.
        if growsStringStorage { try validate() }
    }

    /// Stage only empty and canonical snd[index] reference-only object arrays.
    /// Their relation to native runtime references remains inferred.
    mutating func stageSavedSoundAliases(_ arrays: SaveVariableArrays, slotHeaderVersion: Int32 = 10) throws -> Int {
        var staged = self
        var serializedStreamReferences: [String: String] = [:]
        if slotHeaderVersion == 11 {
            let streamRecords = arrays.records.filter {
                asciiLower($0.textFields[0]) == "snd" && asciiLower($0.textFields[1]) == "snd" &&
                    $0.header[$0.header.startIndex + 13] == 0
            }
            if streamRecords.count == 1, case .objectText(let streams) = streamRecords[0].values,
               streams.count == Int(Self.streamChannelCount) {
                for (index, element) in streams.enumerated() where element.reference == "0_snd,\(index)" {
                    serializedStreamReferences[element.reference] = "snd[\(index)]"
                }
            }
        }
        var count = 0
        for record in arrays.records {
            guard asciiLower(record.textFields[1]) == "obj", record.header[record.header.startIndex + 13] == 1,
                  case .objectText(let elements) = record.values, !elements.isEmpty else { continue }
            let name = record.textFields[0], key = Data(asciiLower(name).utf8)
            let references = elements.map { serializedStreamReferences[$0.reference] ?? $0.reference }
            let isSoundAlias = references.allSatisfy { reference in
                reference.isEmpty || (reference.hasPrefix("snd[") && reference.hasSuffix("]"))
            }
            guard isSoundAlias else { continue }
            guard try staged.declare(name, category: "gvar", type: "obj", count: elements.count),
                  staged.global[key] != nil else { throw ResourceError.rejected("saved_sound_alias_binding_identity") }
            for (index, text) in references.enumerated() {
                let handle: UInt64
                if text.isEmpty { handle = Self.nullHandle }
                else {
                    guard text.hasPrefix("snd["), text.hasSuffix("]"),
                          let channel = Int32(text.dropFirst(4).dropLast()), text == "snd[\(channel)]",
                          case .object(let resolved) = try staged.readIndexed("snd", channel) else {
                        throw ResourceError.rejected("saved_sound_alias_reference_outside_profile")
                    }
                    handle = resolved
                }
                staged.global[key]!.elements[index] = .object(handle)
                staged.globalAliasReferences[key]?[index] = text
            }
            guard staged.savedSoundAliasTexts(key) != nil else { throw ResourceError.rejected("saved_sound_alias_binding_identity") }
            count += 1
        }
        guard staged.aliasReferenceBytes() <= 8 * 1024 * 1024 else { throw ResourceError.rejected("object_alias_reference_storage_limit") }
        try staged.validate()
        self = staged
        return count
    }

    mutating func stageSavedObjectAliasReferences(_ arrays: SaveVariableArrays) throws -> Int {
        var staged = self
        var count = 0
        for record in arrays.records {
            guard asciiLower(record.textFields[1]) == "obj", record.header[record.header.startIndex + 13] == 1,
                  case .objectText(let elements) = record.values, !elements.isEmpty else { continue }
            let name = record.textFields[0], key = Data(asciiLower(name).utf8)
            if staged.globalObjectAliases.contains(key), staged.global[key] != nil { continue }
            guard try staged.declare(name, category: "gvar", type: "obj", count: elements.count),
                  var binding = staged.global[key], binding.elements.count == elements.count else {
                throw ResourceError.rejected("saved_object_alias_binding_shape")
            }
            let references = elements.map { Optional($0.reference) }
            binding.elements = Array(repeating: .object(Self.nullHandle), count: elements.count)
            staged.global[key] = binding
            staged.globalAliasReferences[key] = references
            count += 1
        }
        guard staged.aliasReferenceBytes() <= 8 * 1024 * 1024 else {
            throw ResourceError.rejected("object_alias_reference_storage_limit")
        }
        try staged.validate()
        self = staged
        return count
    }

    private func savedObjectAliasTarget(_ text: String, frameIndex: Int? = nil) throws -> UInt64 {
        guard !text.isEmpty else { return Self.nullHandle }
        var context = self
        if let frameIndex {
            guard frames.indices.contains(frameIndex) else {
                throw ResourceError.rejected("saved_object_alias_frame_outside_profile")
            }
            context.frames = [frames[frameIndex]]
        }
        let expression = try ScriptExpression.parse(text)
        let value = try expression.evaluate(read: { try context.read($0) },
            write: { _, _ in throw ResourceError.rejected("saved_object_alias_write_forbidden") },
            readArray: { try context.readIndexed($0, $1) })
        guard case .object(let handle) = value, context.isAliasTarget(handle) else {
            throw ResourceError.rejected("saved_object_alias_target_unresolved")
        }
        return handle
    }

    mutating func resolveSavedGlobalObjectAliases() throws {
        var staged = self
        for key in staged.globalObjectAliases.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            guard var binding = staged.global[key],
                  let references = staged.globalAliasReferences[key], references.count == binding.elements.count else {
                throw ResourceError.rejected("saved_global_object_alias_shape")
            }
            for index in binding.elements.indices {
                guard case .object = binding.elements[index], let reference = references[index] else {
                    throw ResourceError.rejected("saved_global_object_alias_shape")
                }
                binding.elements[index] = .object(try staged.savedObjectAliasTarget(reference))
            }
            staged.global[key] = binding
        }
        try staged.validate()
        self = staged
    }

    mutating func resolveSavedFrameObjectAliases(_ frameIndex: Int) throws {
        guard frames.indices.contains(frameIndex) else {
            throw ResourceError.rejected("saved_object_alias_frame_outside_profile")
        }
        var staged = self
        let aliases = staged.frames[frameIndex].objectAliases.sorted { $0.lexicographicallyPrecedes($1) }
        for key in aliases {
            guard var binding = staged.frames[frameIndex].locals[key],
                  let references = staged.frames[frameIndex].objectAliasReferences[key],
                  references.count == binding.elements.count else {
                throw ResourceError.rejected("saved_frame_object_alias_shape")
            }
            for index in binding.elements.indices {
                guard case .object = binding.elements[index], let reference = references[index] else {
                    throw ResourceError.rejected("saved_frame_object_alias_shape")
                }
                binding.elements[index] = .object(try staged.savedObjectAliasTarget(reference, frameIndex: frameIndex))
            }
            staged.frames[frameIndex].locals[key] = binding
        }
        try staged.validate()
        self = staged
    }

    func validate() throws {
        let dictionaries = [system,global] + frames.map(\.locals)
        guard dictionaries.reduce(0, { $0+$1.count }) <= 4096 else { throw ResourceError.rejected("scalar_storage_limit") }
        var elements = 0
        var strings = 0
        for dictionary in dictionaries {
            for binding in dictionary.values {
                elements += binding.elements.count
                guard elements <= Self.maximumArrayElements else { throw ResourceError.rejected("array_total_element_limit") }
                for value in binding.elements {
                    if case .string(let text) = value { strings += text.utf8.count }
                }
            }
        }
        guard strings <= 8*1024*1024 else { throw ResourceError.rejected("string_storage_limit") }
        guard aliasReferenceBytes() <= 8*1024*1024 else {
            throw ResourceError.rejected("object_alias_reference_storage_limit")
        }
        var tableSourceBytes = 0
        var tableSourceLines = 0
        var tableBytes = 0
        var tableEntries = 0
        for table in tables.values {
            if let summary = table.summary {
                tableSourceBytes += summary.source.byteLength
                tableSourceLines += summary.lines.count
            }
            tableBytes += table.storedBytes
            tableEntries += table.count
        }
        guard tableSourceBytes <= 8*1024*1024, tableSourceLines <= 50_000,
              tableBytes <= 16*1024*1024, tableEntries <= 100_000
        else { throw ResourceError.rejected("table_storage_budget") }

        var listSourceBytes = 0
        var listLines = 0
        var listGeneratedBytes = 0
        for list in lists.values {
            listSourceBytes += list.summary?.source.byteLength ?? 0
            listLines += list.lineCount
            listGeneratedBytes += list.generatedBytes
        }
        guard listSourceBytes <= 8*1024*1024, listLines <= 50_000,
              listGeneratedBytes <= 8*1024*1024
        else { throw ResourceError.rejected("list_storage_budget") }
    }
}
