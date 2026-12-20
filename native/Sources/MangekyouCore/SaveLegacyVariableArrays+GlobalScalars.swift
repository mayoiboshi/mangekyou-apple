import Foundation

extension SaveLegacyVariableArrays {
    /// Replace existing global Int32 and CP932 string records and append new
    /// scalar declarations using a donor record with the same kind and shape.
    /// Existing object records and every later v5 state section stay intact.
    func replacingExistingGlobalScalars(in state: Data, storage: ScriptStorage) throws -> Data {
        guard state.count <= SaveEnvelope.maxFileBytes, matchesParsedState(state) else {
            throw ResourceError.rejected("legacy_calval_template_changed")
        }
        let globalEnd = indexedSectionOffset ?? nextDecodedOffset
        guard (0...state.count).contains(globalSectionOffset),
              globalSectionOffset <= globals.offset, globals.offset <= globalEnd,
              globalEnd <= state.count else {
            throw ResourceError.rejected("legacy_calval_write_bounds")
        }
        let savedGlobalKeys = try Set(globals.records.map {
            Data(asciiLower(try $0.name.cp932Text(in: state)).utf8)
        })
        guard storage.deletedGlobalBindings.isDisjoint(with: Set(storage.global.keys)) else {
            throw ResourceError.rejected("legacy_calval_deleted_binding_still_live")
        }
        // These registers are serialized in each TImoRoutine result block,
        // not as ordinary CalVal declarations.
        let newGlobalKeys = storage.global.keys.filter {
            !savedGlobalKeys.contains($0) && !SaveVariableArrays.routineResultBindingKeys.contains($0)
        }.sorted { $0.lexicographicallyPrecedes($1) }

        struct NewScalar {
            let key: Data
            let exemplar: Record
            let dimensions: [Int32]
            let integers: [Int32]?
            let strings: [String]?
        }
        var newScalars: [NewScalar] = []
        var unsupportedNewBindings: [Data: String] = [:]
        for key in newGlobalKeys {
            guard let binding = storage.global[key], !binding.elements.isEmpty,
                  binding.elements.count <= 1_000_000 else {
                unsupportedNewBindings[key] = "empty_or_oversized"
                continue
            }
            let integers = binding.elements.compactMap { value -> Int32? in
                guard case .integer(let integer) = value else { return nil }
                return integer
            }
            let strings = binding.elements.compactMap { value -> String? in
                guard case .string(let string) = value else { return nil }
                return string
            }
            let kind: UInt8
            let descriptor: String
            if integers.count == binding.elements.count {
                kind = 0
                descriptor = "int"
            } else if strings.count == binding.elements.count {
                kind = 1
                descriptor = "str"
            } else {
                if binding.elements.allSatisfy({ if case .object = $0 { return true }; return false }) {
                    // Owned object payloads are added by the V5 object writer.
                    continue
                }
                let elementKinds = Set(binding.elements.map { value -> String in
                    guard case .object(let handle) = value else { return value.typeName }
                    if storage.globalObjectAliases.contains(key) { return "alias" }
                    if let declared = storage.visualObjectTypes[handle] { return asciiLower(declared) }
                    if storage.images[handle] != nil { return "image" }
                    if storage.messages[handle] != nil { return "msg" }
                    if storage.buttons.contains(handle) { return "button" }
                    if storage.lists[handle] != nil { return "list" }
                    if storage.tables[handle] != nil { return "table" }
                    if storage.timers[handle] != nil { return "timer" }
                    if storage.movies[handle] != nil { return "movie" }
                    if storage.bars[handle] != nil { return "bar" }
                    if handle == ScriptStorage.systemHandle { return "system" }
                    if handle == ScriptStorage.nullHandle { return "null" }
                    return "unknown_object"
                }).sorted()
                let valueKind = binding.elements.allSatisfy { if case .object = $0 { return true }; return false }
                    ? "object_array_\(binding.elements.count)_\(elementKinds.joined(separator: "+"))"
                    : "mixed_\(elementKinds.joined(separator: "+"))"
                unsupportedNewBindings[key] = valueKind
                continue
            }
            guard let name = String(data: key, encoding: .utf8),
                  Data(asciiLower(name).utf8) == key,
                  (try? encodeScriptCP932(name)) != nil,
                  let elementCount = Int32(exactly: binding.elements.count) else {
                unsupportedNewBindings[key] = "name_or_dimensions"
                continue
            }
            let dimensions = [elementCount, 1, 1, 1]
            let templates = try globals.records.filter { candidate in
                guard candidate.kind == kind, candidate.rawObjectFlag == 0 else { return false }
                let candidateDescriptor = try candidate.descriptor.cp932Text(in: state)
                switch candidate.values {
                case .integers: return descriptor == "int" && asciiLower(candidateDescriptor) == "int"
                case .strings: return descriptor == "str" && asciiLower(candidateDescriptor) == "str"
                case .objects, .absent: return false
                }
            }
            let exactShape = templates.first(where: { $0.dimensions == dimensions })
            let genericHeaderTemplates = try templates.filter { candidate in
                let fixed = try candidate.fixedRecord.verifiedBytes(in: state)
                return fixed.count == 14 && fixed.prefix(8).allSatisfy({ $0 == 0 }) &&
                    fixed.dropFirst(10).allSatisfy({ $0 == 0 })
            }
            // The native CalVal writer stores dimensions and values in the array
            // callback. For a new shape, use only same-kind donor headers whose
            // opaque fields are zero throughout the observed donor class; this
            // remains a candidate until native readback confirms the shape.
            let exemplar = exactShape ?? (genericHeaderTemplates.count == templates.count
                ? genericHeaderTemplates.first : nil)
            guard let exemplar else {
                unsupportedNewBindings[key] = "scalar_record_template_missing_\(descriptor)_\(binding.elements.count)"
                continue
            }
            newScalars.append(.init(key: key, exemplar: exemplar, dimensions: dimensions,
                                    integers: kind == 0 ? integers : nil,
                                    strings: kind == 1 ? strings : nil))
        }
        guard unsupportedNewBindings.isEmpty else {
            let kinds = Dictionary(grouping: unsupportedNewBindings.values, by: { $0 })
                .map { "\($0.key)=\($0.value.count)" }.sorted().joined(separator: ",")
            let hashes = unsupportedNewBindings.keys.sorted { $0.lexicographicallyPrecedes($1) }
                .map(\.sha256Hex).joined(separator: ",")
            throw ResourceError.rejected(
                "legacy_calval_new_global_bindings_outside_profile:count=\(unsupportedNewBindings.count):kinds=\(kinds):sha256=\(hashes)")
        }
        let deletedRecordCount = try globals.records.reduce(into: 0) { count, record in
            let key = Data(asciiLower(try record.name.cp932Text(in: state)).utf8)
            if storage.deletedGlobalBindings.contains(key) { count += 1 }
        }

        var output = Data(state.prefix(globals.offset))
        func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        func appendBounded(_ bytes: Data, to data: inout Data) throws {
            guard data.count <= SaveEnvelope.maxFileBytes,
                  bytes.count <= SaveEnvelope.maxFileBytes - data.count else {
                throw ResourceError.rejected("legacy_calval_write_size_limit")
            }
            data.append(bytes)
        }
        func appendANSI(_ bytes: Data, to data: inout Data) throws {
            guard data.count <= SaveEnvelope.maxFileBytes - 2,
                  let length = UInt16(exactly: bytes.count),
                  bytes.count <= SaveEnvelope.maxFileBytes - data.count - 2 else {
                throw ResourceError.rejected("legacy_calval_write_string_bounds")
            }
            append(length, to: &data)
            data.append(bytes)
        }
        func appendReference(_ reference: SaveReaderCursor.Reference, to data: inout Data) throws {
            _ = try reference.cp932Text(in: state)
            try appendANSI(reference.verifiedBytes(in: state), to: &data)
        }
        guard output.count <= SaveEnvelope.maxFileBytes - 4 else {
            throw ResourceError.rejected("legacy_calval_write_size_limit")
        }
        guard let retainedGlobalCount = Int32(exactly: globals.records.count - deletedRecordCount + newScalars.count) else {
            throw ResourceError.rejected("legacy_calval_write_record_count")
        }
        append(retainedGlobalCount, to: &output)

        var seenNames: Set<Data> = []
        for index in globals.records.indices {
            let record = globals.records[index]
            let start = record.fixedRecord.decodedOffset
            let end = index + 1 < globals.records.count
                ? globals.records[index + 1].fixedRecord.decodedOffset : globalEnd
            guard start >= globals.offset + 4, start <= end, end <= globalEnd else {
                throw ResourceError.rejected("legacy_calval_record_boundary")
            }
            let variableName = try record.name.cp932Text(in: state)
            let key = Data(asciiLower(variableName).utf8)
            guard seenNames.insert(key).inserted else {
                throw ResourceError.rejected("legacy_calval_duplicate_binding")
            }
            if storage.deletedGlobalBindings.contains(key) { continue }

            let oldIntegers: [Int32]?
            let oldStrings: [SaveReaderCursor.Reference]?
            switch record.values {
            case .integers(let values): oldIntegers = values; oldStrings = nil
            case .strings(let values): oldIntegers = nil; oldStrings = values
            case .objects:
                try appendBounded(Data(state[start..<end]), to: &output)
                continue
            case .absent:
                guard storage.global[key] == nil else {
                    throw ResourceError.rejected("legacy_calval_absent_binding_live")
                }
                try appendBounded(Data(state[start..<end]), to: &output)
                continue
            }

            guard let binding = storage.global[key] else {
                throw ResourceError.rejected("legacy_calval_live_binding_missing")
            }
            let dimensions = record.dimensions
            guard dimensions.count == 4, dimensions.first == Int32(oldIntegers?.count ?? oldStrings?.count ?? -1),
                  dimensions.dropFirst().allSatisfy({ $0 == 1 }),
                  record.dimensions.first == Int32(binding.elements.count) else {
                throw ResourceError.rejected("legacy_calval_live_shape_mismatch")
            }

            var replacementValues = Data()
            var changed = false
            if let oldIntegers {
                guard binding.elements.count == oldIntegers.count else {
                    throw ResourceError.rejected("legacy_calval_live_shape_mismatch")
                }
                for (old, value) in zip(oldIntegers, binding.elements) {
                    guard case .integer(let integer) = value else {
                        throw ResourceError.rejected("legacy_calval_live_type_mismatch")
                    }
                    if old != integer { changed = true }
                    append(integer, to: &replacementValues)
                }
            } else if let oldStrings {
                guard binding.elements.count == oldStrings.count else {
                    throw ResourceError.rejected("legacy_calval_live_shape_mismatch")
                }
                for (reference, value) in zip(oldStrings, binding.elements) {
                    guard case .string(let string) = value else {
                        throw ResourceError.rejected("legacy_calval_live_type_mismatch")
                    }
                    let oldBytes = try reference.verifiedBytes(in: state)
                    let oldText = try reference.cp932Text(in: state)
                    if oldText == string {
                        try appendANSI(oldBytes, to: &replacementValues)
                    } else {
                        changed = true
                        try appendANSI(encodeScriptCP932(string), to: &replacementValues)
                    }
                }
            }

            guard changed else {
                try appendBounded(Data(state[start..<end]), to: &output)
                continue
            }
            try appendBounded(record.fixedRecord.verifiedBytes(in: state), to: &output)
            try appendReference(record.name, to: &output)
            try appendReference(record.descriptor, to: &output)
            guard output.count <= SaveEnvelope.maxFileBytes - 20 else {
                throw ResourceError.rejected("legacy_calval_write_size_limit")
            }
            for dimension in dimensions { append(dimension, to: &output) }
            append(Int32(binding.elements.count), to: &output)
            try appendBounded(replacementValues, to: &output)
        }
        for scalar in newScalars {
            guard let binding = storage.global[scalar.key],
                  let name = String(data: scalar.key, encoding: .utf8) else {
                throw ResourceError.rejected("legacy_calval_new_global_binding_disappeared")
            }
            try appendBounded(scalar.exemplar.fixedRecord.verifiedBytes(in: state), to: &output)
            try appendANSI(encodeScriptCP932(name), to: &output)
            try appendReference(scalar.exemplar.descriptor, to: &output)
            for dimension in scalar.dimensions { append(dimension, to: &output) }
            append(Int32(binding.elements.count), to: &output)
            if let integers = scalar.integers {
                for integer in integers { append(integer, to: &output) }
            } else if let strings = scalar.strings {
                for string in strings { try appendANSI(encodeScriptCP932(string), to: &output) }
            } else {
                throw ResourceError.rejected("legacy_calval_new_global_scalar_value_missing")
            }
        }
        guard output.count <= SaveEnvelope.maxFileBytes,
              state.count - globalEnd <= SaveEnvelope.maxFileBytes - output.count else {
            throw ResourceError.rejected("legacy_calval_write_size_limit")
        }
        output.append(state[globalEnd...])

        let checked: SaveLegacyVariableArrays
        do {
            checked = try SaveLegacyVariableArrays(state: output, at: globalSectionOffset)
        } catch {
            throw ResourceError.rejected("legacy_calval_write_roundtrip_parse:\(error)")
        }
        let expectedNames = savedGlobalKeys.subtracting(storage.deletedGlobalBindings)
            .union(newScalars.map(\.key))
        let checkedNames = try Set(checked.globals.records.map {
            Data(asciiLower(try $0.name.cp932Text(in: output)).utf8)
        })
        guard checked.globals.records.count == globals.records.count - deletedRecordCount + newScalars.count,
              checkedNames == expectedNames,
              checked.globals.records.allSatisfy({ record in
                  guard case .integers(let values) = record.values else { return true }
                  let key = Data(asciiLower((try? record.name.cp932Text(in: output)) ?? "").utf8)
                  guard let binding = storage.global[key] else { return false }
                  return values == binding.elements.compactMap(\.integer) && values.count == binding.elements.count
              }),
              checked.globals.records.allSatisfy({ record in
                  guard case .strings(let references) = record.values else { return true }
                  let key = Data(asciiLower((try? record.name.cp932Text(in: output)) ?? "").utf8)
                  guard let binding = storage.global[key] else { return false }
                  let strings = binding.elements.compactMap { value -> String? in
                      guard case .string(let string) = value else { return nil }
                      return string
                  }
                  return (try? references.map { try $0.cp932Text(in: output) }) == strings &&
                      strings.count == binding.elements.count
              }) else {
            throw ResourceError.rejected("legacy_calval_write_roundtrip_mismatch")
        }
        for scalar in newScalars {
            guard let record = checked.globals.records.first(where: { candidate in
                      (try? candidate.name.cp932Text(in: output)).map { Data(asciiLower($0).utf8) } == scalar.key
                  }), record.dimensions == scalar.dimensions else {
                throw ResourceError.rejected("legacy_calval_new_global_scalar_dimensions_roundtrip_mismatch")
            }
        }
        return output
    }
}
