import Foundation

/// The third-title engine records following script variables in a standard version-5 slot.
package struct SaveLegacyEngineState: Encodable {
    struct FileLogRegistration: Equatable {
        static let slotCount = 64
        static let slotSize = 64

        let locked: Bool
        let slots: [String]

        func encoded() throws -> Data {
            guard slots.count == Self.slotCount else {
                throw ResourceError.rejected("legacy_file_log_slot_count")
            }
            var data = Data(repeating: 0, count: 1 + Self.slotCount * Self.slotSize)
            data[0] = locked ? 1 : 0
            for (index, path) in slots.enumerated() {
                let bytes = try encodeScriptCP932(path)
                guard bytes.count < Self.slotSize else {
                    throw ResourceError.rejected("legacy_file_log_path_size")
                }
                let offset = 1 + index * Self.slotSize
                data[offset] = UInt8(bytes.count)
                data.replaceSubrange((offset + 1)..<(offset + 1 + bytes.count), with: bytes)
            }
            return data
        }

        static func decoded(from table: Data) throws -> Self {
            guard table.count == 1 + slotCount * slotSize else {
                throw ResourceError.rejected("legacy_file_log_table_size")
            }
            let locked = table[0] != 0
            let slots = try (0..<slotCount).map { index -> String in
                let offset = 1 + index * slotSize
                let length = Int(table[offset])
                guard length < slotSize,
                      let path = String(data: table.subdata(in: (offset + 1)..<(offset + 1 + length)),
                                        encoding: scriptCP932Encoding) else {
                    throw ResourceError.rejected("legacy_file_log_path_record")
                }
                return path
            }
            return .init(locked: locked, slots: slots)
        }
    }

    struct Checkpoint: Encodable {
        let name: SaveReaderCursor.Reference
        let stream: SaveReaderCursor.Reference
    }

    struct Camera: Encodable {
        let fixedRecord: SaveReaderCursor.Reference
        let easingRecord: SaveReaderCursor.Reference
        let matrixRecord: SaveReaderCursor.Reference
        let transitions: [SaveReaderCursor.Reference]
        let transitionList: SaveReaderCursor.Reference
        let listedTransitions: [SaveReaderCursor.Reference]
        let rawMode: Int32
        let colorTransitionRecord: SaveReaderCursor.Reference

        func restoredGenerators(in state: Data) throws -> [Int32: ScriptStorage.GeneratorRequest] {
            try LegacyV5GeneratorStateCandidate.restoredTGeneratorRequests(
                from: transitions.map { try $0.verifiedBytes(in: state) })
        }

        func restoredGeneratorFilters(in state: Data) throws
            -> (descriptors: [String], generators: [ScriptStorage.GeneratorRequest]) {
            let descriptor = try transitionList.cp932Text(in: state)
            let descriptors = descriptor.isEmpty ? [] :
                descriptor.split(separator: "\\", omittingEmptySubsequences: false).map(String.init)
            guard descriptors.count == listedTransitions.count, descriptors.count <= 64 else {
                throw ResourceError.rejected("legacy_camera_generator_filter_list_unrestored")
            }
            var generators: [ScriptStorage.GeneratorRequest] = []
            for (index, pair) in zip(descriptors, listedTransitions).enumerated() {
                let (name, record) = pair
                let bytes = try record.verifiedBytes(in: state)
                guard var parsed = LegacyV5GeneratorStateCandidate.cameraFilterGeneratorRequest(
                    name, index: Int32(index)),
                    let saved = try LegacyV5GeneratorStateCandidate.restoredTGeneratorRequest(
                        from: bytes, index: Int32(index)),
                    parsed.active == saved.active, parsed.startOffset == saved.startOffset else {
                    throw ResourceError.rejected("legacy_camera_generator_filter_state_unrestored")
                }
                if LegacyV5GeneratorStateCandidate.isParameterizedCameraFilter(name) {
                    guard parsed.arguments == saved.arguments else {
                        throw ResourceError.rejected("legacy_camera_generator_filter_state_unrestored")
                    }
                } else {
                    guard bytes == LegacyV5GeneratorStateCandidate.defaultFilterRecord,
                          parsed.active == saved.active, saved.startOffset == parsed.startOffset else {
                        throw ResourceError.rejected("legacy_camera_generator_filter_state_unrestored")
                    }
                }
                parsed.currentTime = saved.currentTime
                parsed.nativeOutputValues = saved.nativeOutputValues
                guard LegacyV5GeneratorStateCandidate.supportsTGeneratorRequest(parsed) else {
                    throw ResourceError.rejected("legacy_camera_generator_filter_state_unrestored")
                }
                generators.append(parsed)
            }
            return (descriptors, generators)
        }
    }

    let fixedRecord: SaveReaderCursor.Reference
    let tailVersion: UInt8
    let optionalName: SaveReaderCursor.Reference?
    // Native GameThread +0x5ef controls label-log recording.
    let rawFlag: UInt8
    let nameTable: SaveReaderCursor.Reference
    let flash: SaveReaderCursor.Reference
    let checkpoints: [Checkpoint]
    let camera: Camera
    private let cameraRawModeReference: SaveReaderCursor.Reference
    let systemNames: [SaveReaderCursor.Reference]
    package let nextDecodedOffset: Int
    private let parsedStateSHA256: String

    private enum CodingKeys: String, CodingKey {
        case fixedRecord, tailVersion, optionalName, rawFlag, nameTable, flash
        case checkpoints, camera, systemNames, nextDecodedOffset
    }

    package init(state: Data, after variables: SaveLegacyVariableArrays) throws {
        try self.init(state: state, at: variables.nextDecodedOffset)
    }

    init(state: Data, at start: Int) throws {
        guard (0...state.count).contains(start), state.count <= SaveEnvelope.maxFileBytes else {
            throw ResourceError.rejected("legacy_engine_state_bounds")
        }
        parsedStateSHA256 = state.sha256Hex
        (fixedRecord, tailVersion, optionalName, rawFlag, nameTable, flash,
         checkpoints, camera, cameraRawModeReference, systemNames, nextDecodedOffset) = try state.withUnsafeBytes { bytes in
            var input = LegacyStateCursor(bytes: bytes, offset: start)
            let fixed = try input.reference(length: 0x4af)
            let hasName = bytes[fixed.decodedOffset + 0x3af] != 0
            let version = bytes[fixed.decodedOffset + 0x3b0]
            // 0x53ec75 and 0x53ec7c set the form of the main writer.
            guard version == 5 else { throw ResourceError.rejected("unsupported_legacy_engine_tail_version") }
            let name = hasName ? try input.ansiString() : nil
            let flag = bytes[try input.take(1)]
            let table = try input.reference(length: 0x1001)
            let flash = try input.reference(length: 0x896)
            let checkpointCount = Int(try input.integer())
            guard (0...min(65_536, input.remaining / 6)).contains(checkpointCount) else {
                throw ResourceError.rejected("legacy_engine_checkpoint_count")
            }
            let checkpoints = try (0..<checkpointCount).map { _ in
                let name = try input.ansiString()
                let length = Int(try input.integer())
                let stream = try input.reference(length: length)
                return Checkpoint(name: name, stream: stream)
            }
            let (camera, cameraRawModeReference) = try Self.readCamera(in: &input)
            let names = try (0..<8).map { _ in try input.ansiString() }
            guard input.remaining == 0 else { throw ResourceError.rejected("unsupported_legacy_engine_trailing_state") }
            return (fixed, version, name, flag, table, flash, checkpoints, camera, cameraRawModeReference,
                    names, input.offset)
        }
    }

    func fileLogRegistration(in state: Data) throws -> FileLogRegistration {
        // 0x53eddd writes the lock and all 64 ShortString[63] registrations.
        // Empty slots can carry stale bytes after the length byte is cleared.
        let table = try nameTable.verifiedBytes(in: state)
        return try FileLogRegistration.decoded(from: table)
    }

    /// Replace the frame-event registration, the eight trailing save names,
    /// and the mapped camera records. The live-state checks before publication
    /// still gate unmapped camera state.
    func replacingSystemNamesAndMappedCameraFields(
        in state: Data, with names: [String], fileLog: FileLogRegistration? = nil,
        lineLogLockTag: UInt8? = nil, frameEventName: Data? = nil,
        cameraMotion: (mode: Int32, strength: Int32)? = nil,
        cameraBlendMode: Int32? = nil,
        cameraTextureFilter: UInt8? = nil,
        cameraPriorities: (lower: Int32, upper: Int32)? = nil,
        cameraEasingState: ScriptStorage.CameraEasingState? = nil,
        cameraGeneratorRequests: [Int32: ScriptStorage.GeneratorRequest]? = nil,
        cameraColorState: ScriptStorage.CameraColorState? = nil,
        cameraGeneratorFilters: [(descriptor: String, request: ScriptStorage.GeneratorRequest)]? = nil,
        cameraFilterListKnownEmpty: Bool = false
    ) throws -> Data {
        guard state.count <= SaveEnvelope.maxFileBytes, state.sha256Hex == parsedStateSHA256,
              names.count == 8, systemNames.count == 8, nextDecodedOffset == state.count,
              let first = systemNames.first, first.decodedOffset >= 2,
              systemNames.last.map({ $0.decodedOffset + $0.length }) == nextDecodedOffset else {
            throw ResourceError.rejected("legacy_engine_name_write_template_mismatch")
        }
        guard cameraMotion.map({ (0...200).contains($0.strength) }) ?? true,
              cameraBlendMode.map({ (0...14).contains($0) }) ?? true,
              cameraTextureFilter.map({ $0 <= 2 }) ?? true,
              cameraPriorities.map({ $0.lower <= $0.upper }) ?? true,
              cameraGeneratorFilters == nil || !cameraFilterListKnownEmpty else {
            throw ResourceError.rejected("legacy_camera_mapped_field_outside_profile")
        }
        let start = first.decodedOffset - 2
        guard fixedRecord.decodedOffset <= start else {
            throw ResourceError.rejected("legacy_engine_name_write_offset")
        }
        var result = Data(state.prefix(start))
        if let lineLogLockTag {
            // 0x53edcb writes the label-log byte immediately before the
            // file-log registration table, including when an optional name precedes it.
            let offset = nameTable.decodedOffset - 1
            guard result.indices.contains(offset) else {
                throw ResourceError.rejected("legacy_line_log_write_bounds")
            }
            result[offset] = lineLogLockTag
        }
        let fileLogBytes = try fileLog?.encoded()
        if let fileLogBytes {
            let range = nameTable.decodedOffset ..< (nameTable.decodedOffset + nameTable.length)
            guard range.upperBound <= result.count, range.count == fileLogBytes.count else {
                throw ResourceError.rejected("legacy_file_log_write_bounds")
            }
            result.replaceSubrange(range, with: fileLogBytes)
        }
        var cameraFixed = try camera.fixedRecord.verifiedBytes(in: state)
        func replaceWord(_ value: Int32, at offset: Int, in data: inout Data) {
            withUnsafeBytes(of: value.littleEndian) {
                data.replaceSubrange(offset..<(offset + $0.count), with: $0)
            }
        }
        if let cameraPriorities {
            replaceWord(cameraPriorities.lower, at: 4, in: &cameraFixed)
            replaceWord(cameraPriorities.upper, at: 8, in: &cameraFixed)
        }
        if let cameraMotion {
            replaceWord(cameraMotion.mode, at: 12, in: &cameraFixed)
            replaceWord(cameraMotion.strength, at: 16, in: &cameraFixed)
        }
        if let cameraTextureFilter { cameraFixed[20] = cameraTextureFilter }
        let cameraFixedRange = camera.fixedRecord.decodedOffset ..< (camera.fixedRecord.decodedOffset + camera.fixedRecord.length)
        result.replaceSubrange(cameraFixedRange, with: cameraFixed)
        if let cameraEasingState {
            let easingBytes = try cameraEasingState.serializedRecord()
            let matrixBufferBytes = try cameraEasingState.serializedMatrixBufferCandidate()
            let easingRange = camera.easingRecord.decodedOffset ..<
                (camera.easingRecord.decodedOffset + camera.easingRecord.length)
            guard easingBytes.count == camera.easingRecord.length,
                  easingRange.upperBound <= result.count else {
                throw ResourceError.rejected("legacy_camera_easing_write_bounds")
            }
            result.replaceSubrange(easingRange, with: easingBytes)

            var matrixBytes = try camera.matrixRecord.verifiedBytes(in: state)
            guard matrixBytes.count == 168,
                  Int32(littleEndian: matrixBytes.withUnsafeBytes {
                      $0.loadUnaligned(fromByteOffset: 0, as: Int32.self)
                  }) == 1 else {
                throw ResourceError.rejected("legacy_camera_matrix_write_template_mismatch")
            }
            for (index, value) in cameraEasingState.current.enumerated() {
                let offset = 4 + index * MemoryLayout<Float>.size
                var little = value.bitPattern.littleEndian
                withUnsafeBytes(of: &little) { matrixBytes.replaceSubrange(offset..<(offset + $0.count), with: $0) }
            }
            guard matrixBufferBytes.count == 128 else {
                throw ResourceError.rejected("legacy_camera_matrix_buffer_length")
            }
            matrixBytes.replaceSubrange(40..<168, with: matrixBufferBytes)
            let matrixRange = camera.matrixRecord.decodedOffset ..<
                (camera.matrixRecord.decodedOffset + camera.matrixRecord.length)
            guard matrixRange.upperBound <= result.count else {
                throw ResourceError.rejected("legacy_camera_matrix_write_bounds")
            }
            result.replaceSubrange(matrixRange, with: matrixBytes)
        }
        if let cameraColorState {
            let colorBytes = cameraColorState.serializedRecord()
            let colorRange = camera.colorTransitionRecord.decodedOffset ..<
                (camera.colorTransitionRecord.decodedOffset + camera.colorTransitionRecord.length)
            guard colorBytes.count == 28, colorRange.count == 28, colorRange.upperBound <= result.count,
                  Int32(littleEndian: colorBytes.withUnsafeBytes {
                      $0.loadUnaligned(fromByteOffset: 0, as: Int32.self)
                  }) == 1 else {
                throw ResourceError.rejected("legacy_camera_color_write_template_mismatch")
            }
            result.replaceSubrange(colorRange, with: colorBytes)
        }
        var cameraGeneratorRecords: [Data]?
        if let cameraGeneratorRequests {
            guard camera.transitions.count == 4,
                  let firstOffset = camera.transitions.first?.decodedOffset,
                  camera.transitions.enumerated().allSatisfy({
                      $0.element.decodedOffset == firstOffset + $0.offset * 48 && $0.element.length == 48
                  }) else {
                throw ResourceError.rejected("legacy_camera_generator_slot_layout_unmapped")
            }
            guard LegacyV5GeneratorStateCandidate.supportsTGeneratorRequests(cameraGeneratorRequests) else {
                let slots = cameraGeneratorRequests.sorted { $0.key < $1.key }.prefix(4).map { slot, request in
                    let values = request.arguments.prefix(8).map(String.init).joined(separator: ",")
                    return "\(slot)=\(request.index),\(request.currentTime),\(request.active ? 1 : 0),\(values)"
                }.joined(separator: "|")
                throw ResourceError.rejected("legacy_camera_generator_request_unmapped:slot_index_clock_active_operands=\(slots)")
            }
            var slots = Array(repeating: LegacyV5GeneratorStateCandidate.defaultCameraTGeneratorRecord, count: 4)
            for (index, request) in cameraGeneratorRequests {
                slots[Int(index)] = try LegacyV5GeneratorStateCandidate.tGeneratorRecord(request)
            }
            for (reference, bytes) in zip(camera.transitions, slots) {
                let range = reference.decodedOffset ..< (reference.decodedOffset + reference.length)
                guard range.upperBound <= result.count else {
                    throw ResourceError.rejected("legacy_camera_generator_write_bounds")
                }
                result.replaceSubrange(range, with: bytes)
            }
            cameraGeneratorRecords = slots
        }
        if let cameraBlendMode {
            guard cameraRawModeReference.decodedOffset + 4 <= start else {
                throw ResourceError.rejected("legacy_camera_mode_write_offset")
            }
            replaceWord(cameraBlendMode, at: cameraRawModeReference.decodedOffset, in: &result)
        }
        let serializedCameraFilterList: Data?
        if let cameraGeneratorFilters {
            guard LegacyV5GeneratorStateCandidate.supportsCameraGeneratorFilters(cameraGeneratorFilters) else {
                throw ResourceError.rejected("legacy_camera_generator_filter_state_unmapped")
            }
            let descriptor = cameraGeneratorFilters.map(\.descriptor).joined(separator: "\\")
            let bytes = try encodeScriptCP932(descriptor)
            guard !bytes.contains(0), let length = Int16(exactly: bytes.count),
                  bytes.count <= 16 * 1024 else {
                throw ResourceError.rejected("legacy_camera_generator_filter_descriptor_bounds")
            }
            var encoded = withUnsafeBytes(of: length.littleEndian) { Data($0) }
            encoded.append(bytes)
            for filter in cameraGeneratorFilters {
                encoded.append(try LegacyV5GeneratorStateCandidate.tGeneratorRecord(filter.request))
            }
            serializedCameraFilterList = encoded
        } else if cameraFilterListKnownEmpty {
            serializedCameraFilterList = Data([0, 0])
        } else {
            serializedCameraFilterList = nil
        }
        if let serializedCameraFilterList {
            let listStart = camera.transitionList.decodedOffset - 2
            let listEnd = cameraRawModeReference.decodedOffset
            guard listStart >= 0, listStart <= listEnd, listEnd <= result.count,
                  serializedCameraFilterList.count <= SaveEnvelope.maxFileBytes - (result.count - (listEnd - listStart)) else {
                throw ResourceError.rejected("legacy_camera_generator_filter_list_bounds")
            }
            result.replaceSubrange(listStart..<listEnd, with: serializedCameraFilterList)
        }
        if let frameEventName {
            let start = fixedRecord.decodedOffset + fixedRecord.length
            let end = nameTable.decodedOffset - 1
            guard let length = UInt16(exactly: frameEventName.count),
                  result.count - (end - start) <= SaveEnvelope.maxFileBytes - 2 - frameEventName.count else {
                throw ResourceError.rejected("legacy_frame_event_name_write_bounds")
            }
            // 0x53ec75 sets the presence byte even when +0xc4 is empty.
            result[fixedRecord.decodedOffset + 0x3af] = 1
            var record = withUnsafeBytes(of: length.littleEndian) { Data($0) }
            record.append(frameEventName)
            result.replaceSubrange(start..<end, with: record)
        }
        for name in names {
            let bytes = try encodeScriptCP932(name)
            guard let length = UInt16(exactly: bytes.count),
                  result.count <= SaveEnvelope.maxFileBytes - 2 - bytes.count else {
                throw ResourceError.rejected("legacy_engine_name_write_bounds")
            }
            withUnsafeBytes(of: length.littleEndian) { result.append(contentsOf: $0) }
            result.append(bytes)
        }
        let checked = try SaveLegacyEngineState(state: result, at: fixedRecord.decodedOffset)
        if let fileLogBytes, try checked.nameTable.verifiedBytes(in: result) != fileLogBytes {
            throw ResourceError.rejected("legacy_file_log_write_roundtrip_mismatch")
        }
        if let lineLogLockTag, checked.rawFlag != lineLogLockTag {
            throw ResourceError.rejected("legacy_line_log_write_roundtrip_mismatch")
        }
        if let frameEventName,
           try checked.optionalName?.verifiedBytes(in: result) != frameEventName {
            throw ResourceError.rejected("legacy_frame_event_name_write_roundtrip_mismatch")
        }
        if cameraFilterListKnownEmpty,
           checked.camera.transitionList.length != 0 || !checked.camera.listedTransitions.isEmpty {
            throw ResourceError.rejected("legacy_camera_filter_list_write_roundtrip_mismatch")
        }
        if let cameraGeneratorFilters {
            let restored = try checked.camera.restoredGeneratorFilters(in: result)
            guard restored.descriptors == cameraGeneratorFilters.map(\.descriptor),
                  restored.generators.count == cameraGeneratorFilters.count,
                  zip(restored.generators, cameraGeneratorFilters).allSatisfy({ saved, expected in
                      saved.arguments == expected.request.arguments && saved.active == expected.request.active &&
                          saved.currentTime == expected.request.currentTime &&
                          saved.startOffset == expected.request.startOffset
                  }) else {
                throw ResourceError.rejected("legacy_camera_generator_filter_list_write_roundtrip_mismatch")
            }
        }
        let checkedCameraFixed = try checked.camera.fixedRecord.verifiedBytes(in: result)
        func readWord(_ data: Data, at offset: Int) -> Int32 {
            data.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: Int32.self)) }
        }
        guard cameraMotion.map({ readWord(checkedCameraFixed, at: 12) == $0.mode &&
                                  readWord(checkedCameraFixed, at: 16) == $0.strength }) ?? true,
              cameraPriorities.map({ readWord(checkedCameraFixed, at: 4) == $0.lower &&
                                      readWord(checkedCameraFixed, at: 8) == $0.upper }) ?? true,
              cameraTextureFilter.map({ checkedCameraFixed[20] == $0 }) ?? true,
              cameraBlendMode.map({ checked.camera.rawMode == $0 }) ?? true,
              cameraEasingState.map({ state in
                  guard let easing = try? checked.camera.easingRecord.verifiedBytes(in: result),
                        let matrix = try? checked.camera.matrixRecord.verifiedBytes(in: result),
                        let expected = try? state.serializedRecord(), easing == expected,
                        matrix.count == 168, state.current.count == 9 else { return false }
                  for (index, value) in state.current.enumerated() {
                      let offset = 4 + index * MemoryLayout<Float>.size
                      let observed = UInt32(littleEndian: matrix.withUnsafeBytes {
                          $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
                      })
                      if observed != value.bitPattern { return false }
                  }
                  return true
              }) ?? true,
              cameraColorState.map({ state in
                  (try? checked.camera.colorTransitionRecord.verifiedBytes(in: result)) == state.serializedRecord()
              }) ?? true,
              try checked.systemNames.map({ try $0.cp932Text(in: result) }) == names,
              checked.nextDecodedOffset == result.count else {
            throw ResourceError.rejected("legacy_engine_name_write_roundtrip_mismatch")
        }
        if let cameraGeneratorRecords {
            let roundTrip = try checked.camera.transitions.map { try $0.verifiedBytes(in: result) }
            guard roundTrip == cameraGeneratorRecords else {
                throw ResourceError.rejected("legacy_camera_generator_roundtrip_mismatch")
            }
        }
        return result
    }

    private static func readCamera(in input: inout LegacyStateCursor)
        throws -> (Camera, SaveReaderCursor.Reference) {
        // 0x51e888 writes the version-2 object and calls the camera easing and matrix writers.
        let fixed = try fixedRecord(in: &input, length: 21, version: 2)
        let easing = try fixedRecord(in: &input, length: 125, version: 2)
        let matrix = try fixedRecord(in: &input, length: 168, version: 1)
        let transitions = try (0..<4).map { _ in try SaveLegacyScenePair.transitionRecord(in: &input) }
        let list = try input.ansiString()
        let count = SaveLegacyScenePair.transitionCount(
            in: input.bytes[list.decodedOffset..<(list.decodedOffset + list.length)])
        guard count <= input.remaining / 48 else { throw ResourceError.rejected("legacy_camera_list_bounds") }
        let listed = try (0..<count).map { _ in try SaveLegacyScenePair.transitionRecord(in: &input) }
        let modeReference = try input.reference(length: 4)
        let mode = Int32(littleEndian: input.bytes.loadUnaligned(
            fromByteOffset: modeReference.decodedOffset, as: Int32.self))
        let auxiliary = try fixedRecord(in: &input, length: 28, version: 1)
        return (.init(fixedRecord: fixed, easingRecord: easing, matrixRecord: matrix, transitions: transitions,
                      transitionList: list, listedTransitions: listed, rawMode: mode,
                      colorTransitionRecord: auxiliary), modeReference)
    }

    private static func fixedRecord(in input: inout LegacyStateCursor, length: Int,
                                    version: Int32) throws -> SaveReaderCursor.Reference {
        let record = try input.reference(length: length)
        let observed = Int32(littleEndian: input.bytes.loadUnaligned(
            fromByteOffset: record.decodedOffset, as: Int32.self))
        guard observed == version else { throw ResourceError.rejected("unsupported_legacy_engine_camera_version") }
        return record
    }
}
