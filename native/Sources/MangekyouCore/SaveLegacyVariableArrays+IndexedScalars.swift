import Foundation

extension SaveLegacyVariableArrays {
    /// Rebuild existing ValIdx scalar/string groups from live frames in serialized frame order.
    /// Each saved and live group must have the same local-name set.
    func replacingIndexedLocalScalars(in state: Data, frames: [ScriptFrame]) throws -> Data {
        guard state.count <= SaveEnvelope.maxFileBytes, matchesParsedState(state) else {
            throw ResourceError.rejected("legacy_validx_template_changed")
        }

        func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        func appendBounded(_ bytes: Data, to data: inout Data) throws {
            guard data.count <= SaveEnvelope.maxFileBytes,
                  bytes.count <= SaveEnvelope.maxFileBytes - data.count else {
                throw ResourceError.rejected("legacy_validx_write_size_limit")
            }
            data.append(bytes)
        }
        func appendANSI(_ bytes: Data, to data: inout Data) throws {
            guard data.count <= SaveEnvelope.maxFileBytes - 2,
                  let length = UInt16(exactly: bytes.count),
                  bytes.count <= SaveEnvelope.maxFileBytes - data.count - 2 else {
                throw ResourceError.rejected("legacy_validx_local_string_bounds")
            }
            append(length, to: &data)
            data.append(bytes)
        }
        func appendReference(_ reference: SaveReaderCursor.Reference, to data: inout Data) throws {
            _ = try reference.cp932Text(in: state)
            try appendANSI(reference.verifiedBytes(in: state), to: &data)
        }
        func bindingKey(_ reference: SaveReaderCursor.Reference) throws -> Data {
            Data(asciiLower(try reference.cp932Text(in: state)).utf8)
        }
        func localNameSet(_ frame: ScriptFrame) -> Set<Data> { Set(frame.locals.keys) }

        if indexedGroups.isEmpty {
            guard frames.count <= 1024 else {
                throw ResourceError.rejected("legacy_validx_live_group_count_limit")
            }
            guard frames.contains(where: { !$0.locals.isEmpty }) else { return state }
            for (frameIndex, frame) in frames.enumerated() {
                guard frame.objectAliases.isEmpty, frame.objectParameterNames.isEmpty,
                      frame.savedReturnScalars == nil,
                      frame.parameterCount == nil || frame.parameterCount == 0,
                      frame.integerParameters == nil || frame.integerParameters == Array(repeating: 0, count: 16),
                      frame.stringParameters == nil || frame.stringParameters == Array(repeating: "", count: 16) else {
                    throw ResourceError.rejected("legacy_validx_local_object_or_parameter_state_unwritten:index_\(frameIndex)")
                }
            }

            let insertionOffset = indexedSectionOffset ?? nextDecodedOffset
            guard insertionOffset <= nextDecodedOffset, nextDecodedOffset <= state.count else {
                throw ResourceError.rejected("legacy_validx_write_bounds")
            }
            var output = Data(state.prefix(insertionOffset))
            guard output.count <= SaveEnvelope.maxFileBytes - 16,
                  let groupCount = Int32(exactly: frames.count) else {
                throw ResourceError.rejected("legacy_validx_write_size_limit")
            }
            output.append(Data("ValIdx\0\0".utf8))
            append(Int32(0), to: &output)
            append(groupCount, to: &output)

            for frame in frames {
                guard let recordCount = Int32(exactly: frame.locals.count),
                      output.count <= SaveEnvelope.maxFileBytes - 4 else {
                    throw ResourceError.rejected("legacy_validx_write_size_limit")
                }
                append(recordCount, to: &output)
                let bindings = frame.locals.sorted { $0.key.lexicographicallyPrecedes($1.key) }
                for (key, binding) in bindings {
                    guard !binding.elements.isEmpty, binding.elements.count <= 1_000_000,
                          let name = String(data: key, encoding: .utf8),
                          Data(asciiLower(name).utf8) == key else {
                        throw ResourceError.rejected("legacy_validx_local_binding_name_outside_profile")
                    }
                    let kind: UInt8
                    let descriptor: String
                    let isInteger = binding.elements.allSatisfy { if case .integer = $0 { return true }; return false }
                    let isString = binding.elements.allSatisfy { if case .string = $0 { return true }; return false }
                    if isInteger { kind = 0; descriptor = "int" }
                    else if isString { kind = 1; descriptor = "str" }
                    else { throw ResourceError.rejected("legacy_validx_local_object_or_mixed_value_unwritten") }

                    let dimensions = [Int32(binding.elements.count), 1, 1, 1]
                    var exemplar: Record?
                    for candidate in globals.records where candidate.kind == kind && candidate.rawObjectFlag == 0 &&
                        candidate.dimensions == dimensions {
                        let candidateDescriptor = try candidate.descriptor.cp932Text(in: state)
                        let compatible: Bool
                        switch candidate.values {
                        case .integers: compatible = descriptor == "int" && asciiLower(candidateDescriptor) == "int"
                        case .strings: compatible = descriptor == "str" && asciiLower(candidateDescriptor) == "str"
                        case .objects, .absent: compatible = false
                        }
                        if compatible { exemplar = candidate; break }
                    }
                    guard let exemplar else {
                        throw ResourceError.rejected("legacy_validx_local_scalar_record_template_missing:type=\(descriptor):count=\(binding.elements.count)")
                    }
                    try appendBounded(exemplar.fixedRecord.verifiedBytes(in: state), to: &output)
                    try appendANSI(encodeScriptCP932(name), to: &output)
                    try appendReference(exemplar.descriptor, to: &output)
                    for dimension in exemplar.dimensions { append(dimension, to: &output) }
                    append(Int32(binding.elements.count), to: &output)
                    if descriptor == "int" {
                        for value in binding.elements {
                            guard case .integer(let integer) = value else {
                                throw ResourceError.rejected("legacy_validx_local_type_mismatch")
                            }
                            append(integer, to: &output)
                        }
                    } else {
                        for value in binding.elements {
                            guard case .string(let string) = value else {
                                throw ResourceError.rejected("legacy_validx_local_type_mismatch")
                            }
                            try appendANSI(encodeScriptCP932(string), to: &output)
                        }
                    }
                }
            }
            let tail = state[nextDecodedOffset...]
            guard output.count <= SaveEnvelope.maxFileBytes,
                  tail.count <= SaveEnvelope.maxFileBytes - output.count else {
                throw ResourceError.rejected("legacy_validx_write_size_limit")
            }
            output.append(tail)
            let checked = try SaveLegacyVariableArrays(state: output, at: globalSectionOffset)
            guard checked.indexedGroups.count == frames.count,
                  checked.indexedGroups.enumerated().allSatisfy({ groupIndex, checkedGroup in
                      let frame = frames[groupIndex]
                      guard checkedGroup.records.count == frame.locals.count else { return false }
                      return checkedGroup.records.allSatisfy { record in
                          guard let name = try? record.name.cp932Text(in: output),
                                let binding = frame.locals[Data(asciiLower(name).utf8)] else { return false }
                          switch record.values {
                          case .integers(let values):
                              let expected = binding.elements.compactMap { value -> Int32? in
                                  guard case .integer(let integer) = value else { return nil }
                                  return integer
                              }
                              return values == expected && expected.count == binding.elements.count
                          case .strings(let references):
                              guard let values = try? references.map({ try $0.cp932Text(in: output) }) else { return false }
                              let expected = binding.elements.compactMap { value -> String? in
                                  guard case .string(let string) = value else { return nil }
                                  return string
                              }
                              return values == expected && expected.count == binding.elements.count
                          case .objects, .absent:
                              return false
                          }
                      }
                  }) else {
                throw ResourceError.rejected("legacy_validx_local_group_write_roundtrip_mismatch")
            }
            return output
        }
        guard let indexedSectionOffset, indexedGroups.count == frames.count else {
            throw ResourceError.rejected("legacy_validx_live_group_count_mismatch")
        }

        var groupFrames: [Int] = []
        for (groupIndex, group) in indexedGroups.enumerated() {
            let savedNames = try Set(group.records.map { try bindingKey($0.name) })
            let frameIndex = groupIndex
            let frame = frames[frameIndex]
            guard localNameSet(frame) == savedNames else {
                throw ResourceError.rejected("legacy_validx_local_group_frame_binding_mismatch")
            }
            guard frame.objectAliases.isEmpty, frame.objectParameterNames.isEmpty,
                  frame.parameterCount == nil || frame.parameterCount == 0,
                  frame.savedReturnScalars == nil else {
                throw ResourceError.rejected("legacy_validx_local_object_state_unwritten")
            }
            groupFrames.append(frameIndex)
        }

        var output = Data(state.prefix(indexedSectionOffset))
        guard output.count <= SaveEnvelope.maxFileBytes - 16 else {
            throw ResourceError.rejected("legacy_validx_write_size_limit")
        }
        output.append(Data("ValIdx\0\0".utf8))
        append(Int32(0), to: &output)
        append(Int32(indexedGroups.count), to: &output)

        for (groupIndex, group) in indexedGroups.enumerated() {
            let frame = frames[groupFrames[groupIndex]]
            let groupEnd = groupIndex + 1 < indexedGroups.count
                ? indexedGroups[groupIndex + 1].offset : nextDecodedOffset
            guard group.offset >= indexedSectionOffset + 16, group.offset <= groupEnd,
                  groupEnd <= nextDecodedOffset else {
                throw ResourceError.rejected("legacy_validx_group_boundary")
            }
            append(Int32(group.records.count), to: &output)
            for recordIndex in group.records.indices {
                let record = group.records[recordIndex]
                let start = record.fixedRecord.decodedOffset
                let end = recordIndex + 1 < group.records.count
                    ? group.records[recordIndex + 1].fixedRecord.decodedOffset : groupEnd
                guard start >= group.offset + 4, start <= end, end <= groupEnd,
                      record.dimensions.count == 4,
                      record.dimensions.dropFirst().allSatisfy({ $0 == 1 }) else {
                    throw ResourceError.rejected("legacy_validx_local_record_shape")
                }
                let key = try bindingKey(record.name)
                guard let binding = frame.locals[key], record.dimensions.first == Int32(binding.elements.count),
                      !binding.elements.isEmpty else {
                    throw ResourceError.rejected("legacy_validx_live_local_binding_mismatch")
                }

                var replacementValues = Data()
                var changed = false
                switch record.values {
                case .integers(let oldValues):
                    guard asciiLower(try record.descriptor.cp932Text(in: state)) == "int",
                          oldValues.count == binding.elements.count else {
                        throw ResourceError.rejected("legacy_validx_live_local_shape_mismatch")
                    }
                    for (old, value) in zip(oldValues, binding.elements) {
                        guard case .integer(let integer) = value else {
                            throw ResourceError.rejected("legacy_validx_live_local_type_mismatch")
                        }
                        if integer != old { changed = true }
                        append(integer, to: &replacementValues)
                    }
                case .strings(let oldReferences):
                    guard asciiLower(try record.descriptor.cp932Text(in: state)) == "str",
                          oldReferences.count == binding.elements.count else {
                        throw ResourceError.rejected("legacy_validx_live_local_shape_mismatch")
                    }
                    for (reference, value) in zip(oldReferences, binding.elements) {
                        guard case .string(let string) = value else {
                            throw ResourceError.rejected("legacy_validx_live_local_type_mismatch")
                        }
                        let oldBytes = try reference.verifiedBytes(in: state)
                        if try reference.cp932Text(in: state) == string {
                            try appendANSI(oldBytes, to: &replacementValues)
                        } else {
                            changed = true
                            try appendANSI(encodeScriptCP932(string), to: &replacementValues)
                        }
                    }
                case .objects, .absent:
                    throw ResourceError.rejected("legacy_validx_local_object_or_absent_unwritten")
                }

                guard changed else {
                    output.append(state[start..<end])
                    continue
                }
                output.append(try record.fixedRecord.verifiedBytes(in: state))
                try appendReference(record.name, to: &output)
                try appendReference(record.descriptor, to: &output)
                for dimension in record.dimensions { append(dimension, to: &output) }
                append(Int32(binding.elements.count), to: &output)
                output.append(replacementValues)
            }
        }
        let tail = state[nextDecodedOffset...]
        guard output.count <= SaveEnvelope.maxFileBytes, tail.count <= SaveEnvelope.maxFileBytes - output.count else {
            throw ResourceError.rejected("legacy_validx_write_size_limit")
        }
        output.append(tail)
        let checked = try SaveLegacyVariableArrays(state: output, at: globalSectionOffset)
        guard checked.indexedGroups.count == indexedGroups.count,
              checked.indexedGroups.enumerated().allSatisfy({ groupIndex, checkedGroup in
                  let originalGroup = indexedGroups[groupIndex]
                  let frame = frames[groupFrames[groupIndex]]
                  return checkedGroup.records.count == originalGroup.records.count &&
                      checkedGroup.records.enumerated().allSatisfy({ recordIndex, checkedRecord in
                          let originalRecord = originalGroup.records[recordIndex]
                          guard let name = try? checkedRecord.name.cp932Text(in: output),
                                let originalKey = try? bindingKey(originalRecord.name),
                                Data(asciiLower(name).utf8) == originalKey,
                                checkedRecord.dimensions == originalRecord.dimensions,
                                let binding = frame.locals[Data(asciiLower(name).utf8)] else {
                              return false
                          }
                          switch checkedRecord.values {
                          case .integers(let values):
                              let expected = binding.elements.compactMap { value -> Int32? in
                                  guard case .integer(let integer) = value else { return nil }
                                  return integer
                              }
                              return values == expected && expected.count == binding.elements.count
                          case .strings(let references):
                              guard let actual = try? references.map({ try $0.cp932Text(in: output) }) else {
                                  return false
                              }
                              let expected = binding.elements.compactMap { value -> String? in
                                  guard case .string(let string) = value else { return nil }
                                  return string
                              }
                              return actual == expected && expected.count == binding.elements.count
                          case .objects, .absent:
                              return false
                          }
                      })
              }) else {
            throw ResourceError.rejected("legacy_validx_write_roundtrip_shape")
        }
        return output
    }
}
