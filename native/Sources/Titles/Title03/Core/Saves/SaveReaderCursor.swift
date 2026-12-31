import Foundation

public struct SaveReaderCursor: Encodable {
    public let decodedOffset: Int
    public let relativeLine: Int32
    public let utf16Position: Int32
    public let replaceEnableByte: UInt8

    public struct Reference: Encodable, Sendable {
        public let decodedOffset: Int
        public let length: Int
        public let sha256: String
    }

    public let lineBuffer: Reference
    public let scriptPath: Reference
    public let label: Reference
    public let textPrefix: Reference
    public let emptyLineText: Reference
    public let replacementCount: Int
    public let replacements: [Replacement]

    public struct Replacement: Encodable {
        public let firstText: Reference
        public let secondText: Reference
        public let rawField: Int32
    }

    public let nextDecodedOffset: Int
    public let routines: [Routine]

    public struct Routine: Encodable {
        public let decodedOffset: Int
        public let parentDecodedOffset: Int?
        public let depth: Int
        public let rawState: UInt8
        public let waitTime: Int32
        public let skipTime: Int32
        public let channel: Int32
        public let jumpLabel: Reference
        public let eventLabel: Reference
        public let eventName: Reference
        public let scope: [Reference]
        public let resultSnapshot: Reference?
        public let resultStringReferences: [Reference]
        public let resultObjectReferences: [Reference]
        public let resultButtonReference: Reference?
        public let resultButtonInts: [Int32]
        public let resultButtonStrings: [Reference]
        public let resultSubInts: [Int32]
        public let resultSubStrings: [Reference]
        public let resultClickInt: Int32?
        public let resultStopInt: Int32?
        public var nonEmptyResultObjectReferenceCount: Int {
            resultObjectReferences.count { $0.length != 0 }
        }
        public let hasResultSnapshot: Bool
        public let childCount: Int32
        public let controlBlocks: [ControlBlock]

        package static func encodeResultSnapshot(integers: [Int32], strings: [String], objects: [String],
                                                 button: String, buttonInts: [Int32], buttonStrings: [String],
                                                 click: Int32, stop: Int32,
                                                 subInts: [Int32], subStrings: [String]) throws -> Data {
            guard integers.count == 16, strings.count == 16, objects.count == 16,
                  buttonInts.count == 4, buttonStrings.count == 4,
                  subInts.count == 4, subStrings.count == 4 else {
                throw ResourceError.rejected("saved_result_snapshot_encode_count")
            }
            var record = Data()
            for value in integers { appendInteger(value, to: &record) }
            for value in strings + objects + [button] { try appendRecordText(value, to: &record) }
            for value in buttonInts { appendInteger(value, to: &record) }
            for value in buttonStrings { try appendRecordText(value, to: &record) }
            appendInteger(click, to: &record)
            appendInteger(stop, to: &record)
            for value in subInts { appendInteger(value, to: &record) }
            for value in subStrings { try appendRecordText(value, to: &record) }
            return record
        }

        /// Assemble a v10 routine from resolved fields and already encoded sections.
        package static func encode(scope: [String], rawState: UInt8, waitTime: Int32,
                                   skipTime: Int32, channel: Int32, jumpLabel: String,
                                   eventLabel: String, eventName: String, resultSnapshot: Data?,
                                   controlBlocks: [Data]) throws -> Data {
            guard scope.count == 16, rawState <= 10, controlBlocks.count <= 1024 else {
                throw ResourceError.rejected("saved_routine_encode_bounds")
            }
            var record = Data("routine\0".utf8)
            appendInteger(Int32(10), to: &record)
            for value in scope { try appendRecordText(value, to: &record) }
            record.append(rawState)
            appendInteger(waitTime, to: &record)
            appendInteger(skipTime, to: &record)
            appendInteger(channel, to: &record)
            for value in [jumpLabel, eventLabel, eventName] { try appendRecordText(value, to: &record) }
            record.append(resultSnapshot == nil ? 0 : 1)
            if let resultSnapshot { try appendSection(resultSnapshot, to: &record) }
            appendInteger(Int32(controlBlocks.count), to: &record)
            for block in controlBlocks { try appendSection(block, to: &record) }
            return record
        }
    }

    public struct ControlBlock: Encodable {
        public let decodedOffset: Int
        public let rawState: UInt8
        // TScriptBlock RTTI names these Line and Pos. Their units and
        // relationship to the active script cursor are not established.
        public let rawValueAt38: Int32
        public let rawValueAt3C: Int32
        // Reader 0x6c0df0 calls setters for FSrcFile and FLabelName,
        // then reads the eight Option slots.
        public let stringReferences: [Reference]

        package static func encode(rawState: UInt8, rawValueAt38: Int32, rawValueAt3C: Int32,
                                   strings: [String]) throws -> Data {
            guard strings.count == 10 else {
                throw ResourceError.rejected("saved_control_block_encode_string_count")
            }
            var record = Data()
            appendInteger(Int32(10), to: &record)
            for value in strings.prefix(2) { try appendRecordText(value, to: &record) }
            record.append(rawState)
            appendInteger(rawValueAt38, to: &record)
            appendInteger(rawValueAt3C, to: &record)
            for value in strings.dropFirst(2) { try appendRecordText(value, to: &record) }
            return record
        }

        func matchesThreeFieldLoop(_ fields: [ScriptField]) -> Bool {
            guard fields.count == 3, stringReferences.count == 10, (try? ScriptForPlan(fields)) != nil else { return false }
            // The three-field path stores its condition and update in Option[0...1].
            return zip(fields.dropFirst(), stringReferences.dropFirst(2)).allSatisfy { field, reference in
                guard let encoded = field.raw.data(using: .utf16LittleEndian) else { return false }
                return encoded.count == reference.length && encoded.sha256Hex == reference.sha256
            }
        }

        var declaredControlFamily: String? {
            switch rawState {
            case 2, 5, 6: return "if"
            case 3, 7, 8, 9: return "for"
            case 4, 10, 11: return "case"
            default: return nil
            }
        }
    }

    package init(playbackState state: Data) throws {
        try self.init(threadState: state)
        guard !routines.isEmpty else {
            throw ResourceError.rejected("save_restore_execution_state_unsupported:missing_routines")
        }
        guard utf16Position >= 0 else {
            throw ResourceError.rejected("save_reader_cursor_bounds")
        }
    }

    package init(threadState state: Data, inspectLegacyThread: Bool = false) throws {
        guard state.count >= 12, state.starts(with: "thread\0\0".utf8) else {
            throw ResourceError.rejected("thread_prefix_missing")
        }
        let version = state.withUnsafeBytes {
            Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: Int32.self))
        }
        if inspectLegacyThread, (0..<10).contains(version) {
            // At 0x6c11bb the native reader skips the routine list and
            // leaves the stream at the reader record. There is no saved stack.
            try self.init(state: state, routineCount: 0, routinesOffset: 12)
            return
        }
        guard state.count >= 16 else { throw ResourceError.rejected("thread_prefix_missing") }
        guard version == 10 else { throw ResourceError.rejected("unsupported_thread_header") }
        let count = state.withUnsafeBytes {
            Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 12, as: Int32.self))
        }
        try self.init(state: state, routineCount: count)
    }

    public init(state: Data, routineCount: Int32) throws {
        try self.init(state: state, routineCount: routineCount, routinesOffset: 16)
    }

    private init(state: Data, routineCount: Int32, routinesOffset: Int) throws {
        (decodedOffset, relativeLine, utf16Position, replaceEnableByte, lineBuffer, scriptPath, label,
         textPrefix, emptyLineText, replacementCount, replacements, routines, nextDecodedOffset) = try state.withUnsafeBytes { bytes in
            var offset = routinesOffset
            var remainingBlocks = 4096
            var routines: [Routine] = []

            func take(_ size: Int) throws -> Int {
                guard size >= 0, size <= bytes.count - offset else {
                    throw ResourceError.rejected("truncated_thread_record")
                }
                let start = offset
                offset += size
                return start
            }

            func integer() throws -> Int32 {
                Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: try take(4), as: Int32.self))
            }

            func reference() throws -> Reference {
                let units = Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: try take(2), as: Int16.self))
                let length = Int(units) * 2
                let start = try take(length)
                return reference(start: start, length: length)
            }

            func reference(start: Int, length: Int) -> Reference {
                Reference(decodedOffset: start, length: length,
                          sha256: Data(bytes[start..<(start + length)]).sha256Hex)
            }

            func readRoutines(_ count: Int) throws {
                guard (0...1024).contains(count) else {
                    throw ResourceError.rejected("routine_tree_limit")
                }
                for _ in 0..<count {
                    let tag = try take(8)
                    guard bytes[tag..<(tag + 8)].elementsEqual("routine\0".utf8), try integer() == 10 else {
                        throw ResourceError.rejected("unsupported_routine_header")
                    }
                    let scope = try (0..<16).map { _ in try reference() }
                    let rawState = bytes[try take(1)]
                    // TScriptRoutine.State is bounded by the native dispatch at 0x6ac4c2.
                    guard rawState <= 10 else {
                        throw ResourceError.rejected("unsupported_saved_routine_state")
                    }
                    let waitTime = try integer()
                    let skipTime = try integer()
                    let channel = try integer()
                    let jumpLabel = try reference()
                    let eventLabel = try reference()
                    let eventName = try reference()
                    let hasSnapshot = bytes[try take(1)] != 0
                    let snapshotStart = offset
                    var resultStrings: [Reference] = []
                    var resultObjects: [Reference] = []
                    var resultButtonReference: Reference?
                    var resultButtonInts: [Int32] = []
                    var resultButtonStrings: [Reference] = []
                    var resultSubInts: [Int32] = []
                    var resultSubStrings: [Reference] = []
                    var resultClickInt: Int32?
                    var resultStopInt: Int32?
                    if hasSnapshot {
                        _ = try take(64)
                        // 0x6c1676–0x6c1694 restores the first sixteen strings.
                        resultStrings = try (0..<16).map { _ in try reference() }
                        // 0x6c1698–0x6c16ba fills sixteen object reference strings.
                        resultObjects = try (0..<16).map { _ in try reference() }
                        resultButtonReference = try reference()
                        resultButtonInts = try (0..<4).map { _ in try integer() }
                        resultButtonStrings = try (0..<4).map { _ in try reference() }
                        // 0x6c171f–0x6c1743 restores ResultClkInt and ResultStopInt.
                        resultClickInt = try integer()
                        resultStopInt = try integer()
                        resultSubInts = try (0..<4).map { _ in try integer() }
                        resultSubStrings = try (0..<4).map { _ in try reference() }
                    }
                    let snapshot = hasSnapshot ? reference(start: snapshotStart, length: offset - snapshotStart) : nil
                    let children = try integer()
                    guard (0...min(1024, remainingBlocks)).contains(Int(children)) else {
                        throw ResourceError.rejected("saved_control_block_limit")
                    }
                    remainingBlocks -= Int(children)
                    // Routine.Add (0x6c1074) allocates TScriptBlock. Its
                    // reader 0x6c0df0 has a version DWORD and no tag.
                    let blocks = try (0..<Int(children)).map { _ in
                        let start = offset
                        guard try integer() == 10 else {
                            throw ResourceError.rejected("unsupported_saved_control_block_version")
                        }
                        var strings = try (0..<2).map { _ in try reference() }
                        let mode = bytes[try take(1)]
                        let value38 = try integer()
                        let value3C = try integer()
                        strings += try (0..<8).map { _ in try reference() }
                        return ControlBlock(decodedOffset: start, rawState: mode, rawValueAt38: value38,
                                            rawValueAt3C: value3C, stringReferences: strings)
                    }
                    routines.append(Routine(decodedOffset: tag, parentDecodedOffset: nil,
                                            depth: 0, rawState: rawState,
                                            waitTime: waitTime, skipTime: skipTime, channel: channel,
                                            jumpLabel: jumpLabel, eventLabel: eventLabel, eventName: eventName,
                                            scope: scope, resultSnapshot: snapshot,
                                            resultStringReferences: resultStrings,
                                            resultObjectReferences: resultObjects,
                                            resultButtonReference: resultButtonReference, resultButtonInts: resultButtonInts,
                                            resultButtonStrings: resultButtonStrings, resultSubInts: resultSubInts,
                                            resultSubStrings: resultSubStrings, resultClickInt: resultClickInt, resultStopInt: resultStopInt,
                                            hasResultSnapshot: hasSnapshot, childCount: children, controlBlocks: blocks))
                }
            }

            try readRoutines(Int(routineCount))
            let start = offset
            guard bytes.count - start >= 77, try integer() == 10 else {
                throw ResourceError.rejected("invalid_reader_record")
            }
            let line = try integer()
            let position = try integer()
            let replaceEnable = bytes[try take(1)]
            _ = try take(64)

            let lineBuffer = try reference()
            let scriptPath = try reference()
            let label = try reference()
            let prefix = try reference()
            let emptyLine = try reference()
            let replacements = Int(try integer())
            guard (0...65536).contains(replacements), replacements <= (bytes.count - offset) / 8 else {
                throw ResourceError.rejected("reader_replacement_count_limit")
            }
            let entries = try (0..<replacements).map { _ in
                try Replacement(firstText: reference(), secondText: reference(), rawField: integer())
            }
            return (start, line, position, replaceEnable, lineBuffer, scriptPath, label,
                    prefix, emptyLine, replacements, entries, routines, offset)
        }
    }
}

extension SaveReaderCursor.Reference {
    func cp932Text(in state: Data) throws -> String {
        let raw = try verifiedBytes(in: state)
        guard let value = String(data: raw, encoding: scriptCP932Encoding) else {
            throw ResourceError.rejected("legacy_reader_reference_encoding")
        }
        return value
    }

    /// Decode a saved UTF-16 field without including its contents in encoded reports.
    public func utf16Text(in state: Data) throws -> String {
        let raw = try verifiedBytes(in: state)
        guard length.isMultiple(of: 2), let value = String(data: raw, encoding: .utf16LittleEndian) else {
            throw ResourceError.rejected("invalid_save_reader_reference")
        }
        return value
    }

    func verifiedBytes(in state: Data) throws -> Data {
        guard decodedOffset >= 0, decodedOffset <= state.count,
              length >= 0, length <= state.count - decodedOffset else {
            throw ResourceError.rejected("save_reader_reference_bounds")
        }
        let start = state.startIndex + decodedOffset
        let raw = Data(state[start..<(start + length)])
        guard raw.sha256Hex == sha256 else {
            throw ResourceError.rejected("invalid_save_reader_reference")
        }
        return raw
    }
}

extension SaveReaderCursor.Routine {
    func savedResultScalars(in state: Data) throws -> ScriptFrame.SavedResultScalars? {
        guard let integers = try resultIntegers(in: state), let strings = try resultStrings(in: state) else { return nil }
        return .init(integers: integers, strings: strings, click: resultClickInt, stop: resultStopInt,
                     buttonInts: resultButtonInts, buttonStrings: try resultButtonStrings.map { try $0.utf16Text(in: state) },
                     subInts: resultSubInts, subStrings: try resultSubStrings.map { try $0.utf16Text(in: state) })
    }

    public func resultStrings(in state: Data) throws -> [String]? {
        guard hasResultSnapshot else { return nil }
        return try resultStringReferences.map { try $0.utf16Text(in: state) }
    }

    /// Read the sixteen signed ResultInt registers into memory after checking the snapshot identity.
    public func resultIntegers(in state: Data) throws -> [Int32]? {
        guard let snapshot = resultSnapshot else { return nil }
        guard snapshot.length >= 64, snapshot.decodedOffset >= 0, snapshot.decodedOffset <= state.count,
              snapshot.length <= state.count - snapshot.decodedOffset else {
            throw ResourceError.rejected("save_result_snapshot_bounds")
        }
        let start = state.startIndex + snapshot.decodedOffset
        let raw = state[start..<(start + snapshot.length)]
        guard raw.sha256Hex == snapshot.sha256 else {
            throw ResourceError.rejected("save_result_snapshot_identity")
        }
        return raw.withUnsafeBytes { bytes in
            (0..<16).map {
                Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 4, as: Int32.self))
            }
        }
    }
}

extension SaveReaderCursor {
    package static func encodeThread(routines: [Data], reader: Data) throws -> Data {
        guard routines.count <= 1024 else {
            throw ResourceError.rejected("routine_tree_limit")
        }
        var thread = Data("thread\0\0".utf8)
        appendInteger(Int32(10), to: &thread)
        appendInteger(Int32(routines.count), to: &thread)
        var routineOffsets: [Int] = []
        for routine in routines {
            routineOffsets.append(thread.count)
            try appendSection(routine, to: &thread)
        }
        let readerOffset = thread.count
        try appendSection(reader, to: &thread)
        let decoded = try Self(threadState: thread)
        guard decoded.routines.map(\.decodedOffset) == routineOffsets,
              decoded.decodedOffset == readerOffset, decoded.nextDecodedOffset == thread.count else {
            throw ResourceError.rejected("thread_encode_section_boundary")
        }
        return thread
    }

    private static func appendSection(_ section: Data, to record: inout Data) throws {
        guard !section.isEmpty, section.count <= SaveEnvelope.maxFileBytes - record.count else {
            throw ResourceError.rejected("saved_routine_encode_section_bounds")
        }
        record.append(section)
    }

    private static func appendInteger<T: FixedWidthInteger>(_ value: T, to record: inout Data) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { record.append(contentsOf: $0) }
    }

    private static func appendRecordText(_ value: String, to record: inout Data) throws {
        guard let units = Int16(exactly: value.utf16.count),
              let bytes = value.data(using: .utf16LittleEndian),
              bytes.count <= SaveEnvelope.maxFileBytes - record.count - 2 else {
            throw ResourceError.rejected("reader_record_encode_text_bounds")
        }
        appendInteger(units, to: &record)
        record.append(bytes)
    }

    /// Encode the reader record after the thread routines, with caller-supplied
    /// opaque bytes. The caller still owns routine and engine-state serialization.
    package static func encodeRecord(relativeLine: Int32, utf16Position: Int32,
                                     replaceEnableByte: UInt8, opaqueFields: Data,
                                     lineBuffer: String, scriptPath: String, label: String,
                                     textPrefix: String, emptyLineText: String,
                                     replacements: [(first: String, second: String, raw: Int32)] = []) throws -> Data {
        guard opaqueFields.count == 64, replacements.count <= 65_536 else {
            throw ResourceError.rejected("reader_record_encode_bounds")
        }
        var record = Data()
        appendInteger(Int32(10), to: &record)
        appendInteger(relativeLine, to: &record)
        appendInteger(utf16Position, to: &record)
        record.append(replaceEnableByte)
        record.append(opaqueFields)
        for value in [lineBuffer, scriptPath, label, textPrefix, emptyLineText] {
            try appendRecordText(value, to: &record)
        }
        appendInteger(Int32(replacements.count), to: &record)
        for replacement in replacements {
            try appendRecordText(replacement.first, to: &record)
            try appendRecordText(replacement.second, to: &record)
            appendInteger(replacement.raw, to: &record)
        }
        guard record.count <= SaveEnvelope.maxFileBytes else {
            throw ResourceError.rejected("reader_record_encode_bounds")
        }
        return record
    }

    /// Validate the reader text and routine data before building frames.
    package func validateRoutinePayloads(in state: Data) throws -> Int {
        for field in [lineBuffer, textPrefix, emptyLineText] {
            _ = try field.utf16Text(in: state)
        }
        for replacement in replacements {
            _ = try replacement.firstText.utf16Text(in: state)
            _ = try replacement.secondText.utf16Text(in: state)
        }
        var snapshots = 0
        for routine in routines {
            for field in routine.scope + [routine.jumpLabel, routine.eventLabel, routine.eventName]
                + routine.resultObjectReferences {
                _ = try field.utf16Text(in: state)
            }
            for block in routine.controlBlocks {
                for field in block.stringReferences { _ = try field.utf16Text(in: state) }
            }
            if let button = routine.resultButtonReference { _ = try button.utf16Text(in: state) }
            if routine.hasResultSnapshot {
                var staged = ScriptStorage()
                try staged.stageRoutineResultScalars(from: routine, in: state)
                snapshots += 1
            }
        }
        return snapshots
    }

    /// Maps a cursor only when its saved buffer matches the original line exactly.
}
