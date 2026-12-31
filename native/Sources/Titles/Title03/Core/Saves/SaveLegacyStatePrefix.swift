import Foundation

struct SaveLegacyDialogueLogRingCandidate {
    let dialogueLogOffset: Int
    let dialogueLogCount: Int
    let dialogueLogCursor: Int
    let dialogueLogRecords: [SaveStatePrefix.DialogueLogRecord]
    let nextDecodedOffset: Int

    func decodedNewestEntries(in state: Data) throws -> [SaveStatePrefix.DialogueLogEntry] {
        try (0..<dialogueLogCount).map { slot in
            let index = (dialogueLogCursor - slot - 1 + 256) % 256
            let entry = dialogueLogRecords[index]
            let strings = try entry.strings.map { try $0.cp932Text(in: state) }
            return .init(speaker: strings[0], text: strings[1], voice: strings[2], extra: "",
                         integerFields: entry.integerFields)
        }
    }
}

/// The title-3 path list and dialogue history following TImoReader.
package struct SaveLegacyStatePrefix: Encodable {
    let pathOffset: Int
    let pathReferences: [SaveReaderCursor.Reference]
    let rawPathFlag: UInt8
    let dialogueLogOffset: Int
    let dialogueLogCount: Int
    let dialogueLogCursor: Int
    let dialogueLogRecords: [SaveStatePrefix.DialogueLogRecord]
    package let nextDecodedOffset: Int

    package init(state: Data, after reader: SaveLegacyReader) throws {
        let start = reader.nextDecodedOffset
        guard (0...state.count).contains(start), state.count <= SaveEnvelope.maxFileBytes else {
            throw ResourceError.rejected("legacy_state_prefix_bounds")
        }
        pathOffset = start
        (pathReferences, rawPathFlag, dialogueLogOffset, dialogueLogCount, dialogueLogCursor,
         dialogueLogRecords, nextDecodedOffset) = try state.withUnsafeBytes { bytes in
            var input = LegacyStateCursor(bytes: bytes, offset: start)

            // TImoPath at 0x53a970 reads the list, then the byte at instance +0x20.
            let pathCount = Int(try input.integer())
            guard (0...65_535).contains(pathCount), pathCount <= input.remaining / 2 else {
                throw ResourceError.rejected("invalid_legacy_save_path_count")
            }
            let paths = try (0..<pathCount).map { _ in try input.ansiString() }
            let flag = bytes[try input.take(1)]

            let ring = try Self.readDialogueLogRing(in: &input)
            return (paths, flag, ring.dialogueLogOffset, ring.dialogueLogCount,
                    ring.dialogueLogCursor, ring.dialogueLogRecords, ring.nextDecodedOffset)
        }
    }

    private static func readDialogueLogRing(in input: inout LegacyStateCursor) throws ->
        SaveLegacyDialogueLogRingCandidate {
        // TImoLogData at 0x516548 reads count and cursor before all 256 physical entries.
        let logOffset = input.offset
        let count = Int(try input.integer())
        let cursor = Int(try input.integer())
        guard (0...256).contains(count), (0...255).contains(cursor) else {
            throw ResourceError.rejected("invalid_legacy_save_dialogue_log_header")
        }
        let records = try (0..<256).map { _ in
            SaveStatePrefix.DialogueLogRecord(strings: try (0..<3).map { _ in try input.ansiString() },
                                              integerFields: try (0..<4).map { _ in try input.integer() })
        }
        return .init(dialogueLogOffset: logOffset, dialogueLogCount: count, dialogueLogCursor: cursor,
                     dialogueLogRecords: records, nextDecodedOffset: input.offset)
    }

    static func readDialogueLogRingCandidate(state: Data, at offset: Int = 0) throws ->
        SaveLegacyDialogueLogRingCandidate {
        guard state.count <= SaveEnvelope.maxFileBytes, (0...state.count).contains(offset) else {
            throw ResourceError.rejected("legacy_dialogue_ring_candidate_bounds")
        }
        return try state.withUnsafeBytes { bytes in
            var input = LegacyStateCursor(bytes: bytes, offset: offset)
            return try readDialogueLogRing(in: &input)
        }
    }

    static func encodePathListCandidate(paths: [String], rawPathFlag: UInt8) throws -> Data {
        guard paths.count <= 65_535, rawPathFlag <= 1,
              let pathCount = Int32(exactly: paths.count) else {
            throw ResourceError.rejected("legacy_save_prefix_write_bounds")
        }
        var data = Data()
        func appendANSI(_ value: String) throws {
            let bytes = try encodeScriptCP932(value)
            guard let length = UInt16(exactly: bytes.count),
                  data.count <= SaveEnvelope.maxFileBytes - 2 - bytes.count else {
                throw ResourceError.rejected("legacy_save_prefix_write_string_bounds")
            }
            withUnsafeBytes(of: length.littleEndian) { data.append(contentsOf: $0) }
            data.append(bytes)
        }
        withUnsafeBytes(of: pathCount.littleEndian) { data.append(contentsOf: $0) }
        for path in paths { try appendANSI(path) }
        data.append(rawPathFlag)
        return data
    }

    static func encodeDialogueLogRingCandidate(entries: [SaveStatePrefix.DialogueLogEntry]) throws -> Data {
        guard entries.count <= 20_000 else {
            throw ResourceError.rejected("legacy_save_prefix_write_bounds")
        }
        let liveEntries = Array(entries.suffix(256))
        var data = Data()
        func appendInt32(_ value: Int32) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        func appendANSI(_ value: String) throws {
            let bytes = try encodeScriptCP932(value)
            guard let length = UInt16(exactly: bytes.count),
                  data.count <= SaveEnvelope.maxFileBytes - 2 - bytes.count else {
                throw ResourceError.rejected("legacy_save_dialogue_log_write_string_bounds")
            }
            withUnsafeBytes(of: length.littleEndian) { data.append(contentsOf: $0) }
            data.append(bytes)
        }
        appendInt32(Int32(liveEntries.count))
        appendInt32(Int32(liveEntries.count % 256))
        for slot in 0..<256 {
            guard data.count <= SaveEnvelope.maxFileBytes - 32 else {
                throw ResourceError.rejected("legacy_save_dialogue_log_write_size_limit")
            }
            if slot < liveEntries.count {
                let entry = liveEntries[slot]
                guard entry.extra.isEmpty, entry.integerFields.count == 4 else {
                    throw ResourceError.rejected("legacy_save_dialogue_log_write_shape")
                }
                for value in [entry.speaker, entry.text, entry.voice] { try appendANSI(value) }
                for value in entry.integerFields { appendInt32(value) }
            } else {
                for _ in 0..<3 { try appendANSI("") }
                for _ in 0..<4 { appendInt32(0) }
            }
        }
        return data
    }

    package var newestDialogueSlots: [Int] {
        // 0x516854 resolves query index zero as (cursor - 1) modulo 256.
        (0..<dialogueLogCount).map { (dialogueLogCursor - $0 - 1 + 256) % 256 }
    }

    package func decodedPathReferences(in state: Data) throws -> [String] {
        try pathReferences.map { try $0.cp932Text(in: state) }
    }

    package func decodedDialogueLog(in state: Data) throws -> [SaveStatePrefix.DialogueLogEntry] {
        try newestDialogueSlots.map { index in
            let entry = dialogueLogRecords[index]
            let strings = try entry.strings.map { try $0.cp932Text(in: state) }
            return .init(speaker: strings[0], text: strings[1], voice: strings[2], extra: "",
                         integerFields: entry.integerFields)
        }
    }

    /// Rebuild the third-title CP932 path list and 256-entry dialogue ring,
    /// retaining every state section after the ring.
    package func replacingPathsAndDialogueLog(
        in state: Data, paths: [String], rawPathFlag: UInt8,
        entries: [SaveStatePrefix.DialogueLogEntry]
    ) throws -> Data {
        guard pathOffset >= 0, dialogueLogOffset >= pathOffset, nextDecodedOffset >= dialogueLogOffset,
              nextDecodedOffset <= state.count, paths.count <= 65_535, entries.count <= 20_000,
              rawPathFlag <= 1 else {
            throw ResourceError.rejected("legacy_save_prefix_write_bounds")
        }
        let pathsAndFlag = try Self.encodePathListCandidate(paths: paths, rawPathFlag: rawPathFlag)
        let log = try Self.encodeDialogueLogRingCandidate(entries: entries)
        guard state.count - (nextDecodedOffset - pathOffset) <= SaveEnvelope.maxFileBytes - pathsAndFlag.count - log.count else {
            throw ResourceError.rejected("legacy_save_prefix_write_state_size")
        }
        var result = Data(state.prefix(pathOffset))
        result.append(pathsAndFlag)
        result.append(log)
        result.append(state.suffix(from: nextDecodedOffset))
        return result
    }
}

struct LegacyStateCursor {
    let bytes: UnsafeRawBufferPointer
    var offset: Int
    var remaining: Int { bytes.count - offset }

    mutating func take(_ length: Int) throws -> Int {
        guard length >= 0, length <= remaining else { throw ResourceError.rejected("truncated_legacy_state_prefix") }
        defer { offset += length }
        return offset
    }

    mutating func integer() throws -> Int32 {
        Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: try take(4), as: Int32.self))
    }

    mutating func reference(length: Int) throws -> SaveReaderCursor.Reference {
        let start = try take(length)
        return .init(decodedOffset: start, length: length,
                     sha256: Data(bytes[start..<(start + length)]).sha256Hex)
    }

    mutating func ansiString() throws -> SaveReaderCursor.Reference {
        let length = Int(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: try take(2), as: UInt16.self)))
        return try reference(length: length)
    }
}
