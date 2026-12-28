import Foundation

/// Structural walk from the verified script reader through paths, table and sound banks.
package struct SaveStatePrefix: Encodable, Sendable {
    let status: EvidenceStatus = .verified
    let pathCount: Int
    let pathReferences: [SaveReaderCursor.Reference]
    // TImoPath reader 0x6a5af0 and writer 0x6a5b1c serialize one byte at instance +0x20.
    // Its effect on path resolution is unverified.
    let rawPathFlag: UInt8
    let stateTableOffset: Int
    // TImoLog (0x5b02d8 / 0x5b01a8): 0x4c-byte header followed by 256
    // fixed entries, each containing four length-prefixed strings and four Int32s.
    let dialogueLogVersion: Int32
    let dialogueLogCount: Int32
    let dialogueLogCursor: Int32
    let dialogueLogRecords: [DialogueLogRecord]
    let soundOffset: Int
    let dsndCount: Int
    let ssndCount: Int
    struct SoundRecord: Encodable, Sendable {
        let record: SaveReaderCursor.Reference
        let strings: [SaveReaderCursor.Reference]
        // dsnd reader 0x59fd5c bypasses 0x59f7e4 when record byte +0x11 is nonzero.
        // Otherwise it calls that routine with the saved string if nonempty.
        let directReloadRequested: Bool?
        let directChannel: DirectChannel?
        let streamChannel: StreamChannel?
    }

    struct DialogueLogRecord: Encodable, Sendable {
        let strings: [SaveReaderCursor.Reference]
        let integerFields: [Int32]
    }

    struct DialogueLogEntry: Encodable, Sendable {
        let speaker: String
        let text: String
        let voice: String
        let extra: String
        let integerFields: [Int32]
    }

    struct StreamChannel: Encodable, Sendable {
        let rawMode: UInt8
        let rawLoadOption: UInt8
        let rawVolumeType: Int32
        let rawSeekBits: UInt32
        /// The slot stores the seek as IEEE-754 binary32 seconds. Keeping this
        /// exact value avoids an unnecessary milliseconds round-trip when the
        /// host audio API accepts fractional seconds.
        var resumeSeekSeconds: Double? {
            let seconds = Float(bitPattern: rawSeekBits)
            guard seconds.isFinite, seconds >= 0 else { return nil }
            return Double(seconds)
        }
        // Copied from player +0x508/+0x509 at 0x5c3bb6..0x5c3bd0
        // and restored at 0x5c3970..0x5c397a.
        let rawPlayerFlag508: UInt8
        let rawPlayerFlag509: UInt8
        // The native writer copies the delayed volume and pan triplets from
        // player +0x510…+0x524 into record +0x2b…+0x3f.
        let rawPlayerStateWords510To524: [Int32]
        // The native load path replays the channel setters from this record;
        // keep these auxiliary words raw until their full semantics are mapped.
        let rawVolumeControlArgumentAt08: Int32
        let rawPanControlArgumentAt21: Int32
        let playerFlagsMatchLiveState: EvidenceStatus = .notTested
        let resumeRepeatCount: Int32?
        let resumeVolume: Int32
        let resumePan: Int32

        func savedVolumeDelay() throws -> (target: Int32, duration: Int32, delay: Int32)? {
            let frames = rawPlayerStateWords510To524[2]
            guard frames > 0 else { return nil }
            let target = Float(bitPattern: UInt32(bitPattern: rawPlayerStateWords510To524[0])) * 256
            let seconds = Float(bitPattern: UInt32(bitPattern: rawPlayerStateWords510To524[1]))
            let duration = (Double(seconds) * 1_000).rounded(.toNearestOrEven)
            guard rawMode == 1 || resumeRepeatCount != nil, (0...256).contains(resumeVolume),
                  (0...256).contains(target), let volume = Int32(exactly: target),
                  seconds >= 0, let milliseconds = Int32(exactly: duration) else {
                throw ResourceError.rejected("saved_stream_delayed_volume_outside_profile")
            }
            let remaining = (Double(frames) * 1_000 / 44_100).rounded(.toNearestOrEven)
            return (volume, milliseconds, max(1, Int32(remaining)))
        }

        var savedPanDelay: (targetBits: Int32, durationBits: Int32, delay: Int32)? {
            // 0x5c3a20 exits both delay branches when the volume gate is closed.
            let frames = rawPlayerStateWords510To524[5]
            guard rawPlayerStateWords510To524[2] > 0, frames > 0 else { return nil }
            let remaining = (Double(frames) * 1_000 / 44_100).rounded(.toNearestOrEven)
            // 0x574790 stores these words verbatim while waiting. At expiry,
            // 0x572b0b and 0x572b14 pass the volume pair to the pan setter.
            return (rawPlayerStateWords510To524[3], rawPlayerStateWords510To524[4], max(1, Int32(remaining)))
        }

        func matchesEncodedMilliseconds(_ milliseconds: Int32) -> Bool {
            milliseconds >= 0 && rawSeekBits == Float(Double(milliseconds) / 1000).bitPattern
        }

        /// The stream reader restores these two player flags directly. The
        /// candidate host currently supports only the constructor defaults.
        var nativePlayerFlagsMatchFreshLoadDefaults: Bool {
            rawPlayerFlag508 == 1 && rawPlayerFlag509 == 1
        }

        /// Update playback fields of an existing streaming record. The caller
        /// verifies the resource identity and supplies the measured host cursor.
        static func replacingPlayback(in template: Data, milliseconds: Int32, seekSeconds: Float? = nil,
                                      repeats: Int32?, volume: Int32, pan: Int32,
                                      clearDelayedControls: Bool = false) throws -> Data {
            guard template.count == 131, milliseconds >= 0 else {
                throw ResourceError.rejected("saved_stream_write_outside_profile")
            }
            let mode = template[template.startIndex + 0x10]
            guard template[template.startIndex + 0x25] <= 1,
                  template[template.startIndex + 0x26] <= 1,
                  repeats.map({ mode >= 2 && $0 >= -1 }) ?? (mode == 1) else {
                throw ResourceError.rejected("saved_stream_write_outside_profile")
            }
            let seconds = seekSeconds ?? Float(Double(milliseconds) / 1000)
            guard seconds.isFinite, seconds >= 0,
                  (Double(seconds) * 1000).rounded(.toNearestOrEven) == Double(milliseconds) else {
                throw ResourceError.rejected("saved_stream_write_seek_precision")
            }
            var record = Data(template)
            func replace(_ offset: Int, with bits: UInt32) {
                withUnsafeBytes(of: bits.littleEndian) { record.replaceSubrange(offset..<(offset + 4), with: $0) }
            }
            replace(4, with: UInt32(bitPattern: volume))
            replace(0x15, with: seconds.bitPattern)
            replace(0x1d, with: UInt32(bitPattern: pan))
            if let repeats { replace(0x27, with: UInt32(bitPattern: repeats)) }
            if clearDelayedControls {
                // 0x5c3a20..0x5c3a7f restore delayed controls from these
                // counters. The live writer uses this only after checking that
                // neither local control has a timed or delayed request.
                replace(0x33, with: 0)
                replace(0x3f, with: 0)
            }
            return record
        }

        init(bytes: UnsafeRawBufferPointer, start: Int) {
            // 0x5c3980 gates reload on +0x10, then passes +0x11 to
            // the loader and scales the float at +0x15 before seeking.
            rawMode = bytes[start + 0x10]
            rawLoadOption = bytes[start + 0x11]
            rawVolumeType = Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: start + 0x11, as: Int32.self))
            rawSeekBits = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: start + 0x15, as: UInt32.self))
            rawPlayerFlag508 = bytes[start + 0x25]
            rawPlayerFlag509 = bytes[start + 0x26]
            rawPlayerStateWords510To524 = (0..<6).map { index in
                Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: start + 0x2b + index * 4,
                                                        as: Int32.self))
            }
            rawVolumeControlArgumentAt08 = Int32(littleEndian: bytes.loadUnaligned(
                fromByteOffset: start + 0x08, as: Int32.self))
            rawPanControlArgumentAt21 = Int32(littleEndian: bytes.loadUnaligned(
                fromByteOffset: start + 0x21, as: Int32.self))
            // 0x5c39c4..0x5c3a06 pass values to the volume and pan setters.
            resumeVolume = Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: start + 4, as: Int32.self))
            resumePan = Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: start + 0x1d, as: Int32.self))
            // 0x5c3a0b..0x5c3a1b passes record +0x27 for modes >= 2.
            resumeRepeatCount = rawMode >= 2
                ? Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: start + 0x27, as: Int32.self)) : nil
        }
    }

    struct DirectChannel: Encodable, Sendable {
        enum ResumeDispatch: String, Encodable, Sendable {
            case bypassed, none, conditionalMode2, mode3
        }

        let rawValueAt04: UInt32
        // 0x59fb00 scales this signed input by the channel factor, then
        // normalizes by 256 before converting to DirectSound attenuation.
        let volumeInput: Int32
        // Both read-side calls to 0x59fa94 pass zero as the start argument.
        let requestedStartOffset: Int?
        let loopingRequested: Bool?
        // 0x59fc60 requires a non-null buffer and an unsigned byte count
        // greater than 0xd7550. 0x59f7a1 supplies the decoded stream size.
        let minimumDecodedBufferBytes: Int?
        let rawValueAt09: UInt32
        let rawMode: UInt8
        let resumeDispatch: ResumeDispatch

        init(bytes: UnsafeRawBufferPointer, start: Int) {
            rawValueAt04 = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: start + 4, as: UInt32.self))
            volumeInput = Int32(bitPattern: rawValueAt04)
            rawValueAt09 = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: start + 9, as: UInt32.self))
            rawMode = bytes[start + 8]
            // 0x59fd5c bypasses post-load dispatch. Mode 2 additionally tests
            // the restored channel (0x59fdb2), while mode 3 calls directly.
            switch (bytes[start + 0x11], rawMode) {
            case (0, 2): resumeDispatch = .conditionalMode2
            case (0, 3): resumeDispatch = .mode3
            case (0, _): resumeDispatch = .none
            default: resumeDispatch = .bypassed
            }
            switch resumeDispatch {
            case .conditionalMode2:
                requestedStartOffset = 0
                loopingRequested = false
                minimumDecodedBufferBytes = 0xd7551
            case .mode3:
                requestedStartOffset = 0
                loopingRequested = true
                minimumDecodedBufferBytes = nil
            case .bypassed, .none:
                requestedStartOffset = nil
                loopingRequested = nil
                minimumDecodedBufferBytes = nil
            }
        }
    }
    let dsndReferences: [SoundRecord]
    let ssndReferences: [SoundRecord]
    let ssndBankOffset: Int
    let nextDecodedOffset: Int

    var streamPlayerFlagsMatchFreshLoadDefaults: Bool {
        ssndReferences.count == 32 && ssndReferences.allSatisfy {
            $0.streamChannel?.nativePlayerFlagsMatchFreshLoadDefaults == true
        }
    }

    package init(state: Data, after reader: SaveReaderCursor) throws {
        (pathCount, pathReferences, rawPathFlag, stateTableOffset, dialogueLogVersion, dialogueLogCount,
         dialogueLogCursor, dialogueLogRecords, soundOffset, dsndCount, ssndCount, dsndReferences,
         ssndReferences, ssndBankOffset, nextDecodedOffset) =
            try state.withUnsafeBytes { bytes in
                var offset = reader.nextDecodedOffset
                var streamBankOffset: Int?
                func take(_ length: Int) throws -> Int {
                    guard offset >= 0, offset <= bytes.count, length >= 0, length <= bytes.count - offset else {
                        throw ResourceError.rejected("invalid_save_state_prefix_bounds")
                    }
                    let start = offset
                    offset += length
                    return start
                }
                func count() throws -> Int {
                    Int(Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: try take(4), as: Int32.self)))
                }
                func int32(at offset: Int) -> Int32 {
                    Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: Int32.self))
                }
                func stringRange() throws -> Range<Int> {
                    let units = Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: try take(2), as: Int16.self))
                    let length = Int(units) * 2
                    let start = try take(length)
                    return start..<(start + length)
                }
                func reference(_ range: Range<Int>) -> SaveReaderCursor.Reference {
                    SaveReaderCursor.Reference(decodedOffset: range.lowerBound, length: range.count,
                                               sha256: Data(bytes[range]).sha256Hex)
                }
                // Original load dispatch 0x5a100c calls readers 0x59fc74 and 0x5a0390.
                func soundBank(_ tag: String, recordSize: Int, strings: Int) throws -> [SoundRecord] {
                    let start = try take(8)
                    guard bytes[start..<(start + 8)].prefix(while: { $0 != 0 }).elementsEqual(tag.utf8) else {
                        throw ResourceError.rejected("save_sound_bank_tag_mismatch")
                    }
                    if tag == "ssnd" { streamBankOffset = start }
                    let entries = try count()
                    guard (0...min(65_535, (bytes.count - offset) / (recordSize + 2 * strings))).contains(entries) else {
                        throw ResourceError.rejected("invalid_save_sound_bank_count")
                    }
                    return try (0..<entries).map { _ in
                        let recordStart = try take(recordSize)
                        let fields = try (0..<strings).map { _ in reference(try stringRange()) }
                        let directReload = tag == "dsnd" ? bytes[recordStart + 0x11] == 0 && fields[0].length > 0 : nil
                        return SoundRecord(record: reference(recordStart..<offset), strings: fields,
                                           directReloadRequested: directReload,
                                           directChannel: tag == "dsnd" ? DirectChannel(bytes: bytes, start: recordStart) : nil,
                                           streamChannel: tag == "ssnd" ? StreamChannel(bytes: bytes, start: recordStart) : nil)
                    }
                }
                let paths = try count()
                guard (0...min(65_535, (bytes.count - offset) / 2)).contains(paths) else {
                    throw ResourceError.rejected("invalid_save_path_count")
                }
                let references = try (0..<paths).map { _ in
                    reference(try stringRange())
                }
                let flag = bytes[try take(1)]
                let tableStart = offset
                let headerStart = try take(76)
                let logVersion = int32(at: headerStart)
                let logCount = int32(at: headerStart + 4)
                let logCursor = int32(at: headerStart + 8)
                guard (0...256).contains(logCount), (0...255).contains(logCursor) else {
                    throw ResourceError.rejected("invalid_save_dialogue_log_header")
                }
                var logRecords: [DialogueLogRecord] = []
                logRecords.reserveCapacity(256)
                for _ in 0..<256 {
                    let fields = try (0..<4).map { _ in reference(try stringRange()) }
                    let integers = try (0..<4).map { _ -> Int32 in
                        int32(at: try take(4))
                    }
                    logRecords.append(.init(strings: fields, integerFields: integers))
                }
                let soundStart = offset
                let dsnd = try soundBank("dsnd", recordSize: 86, strings: 1)
                let ssnd = try soundBank("ssnd", recordSize: 131, strings: 2)
                guard let streamBankOffset else { throw ResourceError.rejected("save_stream_bank_missing") }
                return (paths, references, flag, tableStart, logVersion, logCount, logCursor, logRecords,
                        soundStart, dsnd.count, ssnd.count, dsnd, ssnd, streamBankOffset, offset)
            }
    }
}

extension SaveStatePrefix {
    /// Reject physical records the local active-entry model cannot preserve.
    func requireEmptyInactiveDialogueLogRecords() throws {
        guard dialogueLogRecords.count == 256, (0...256).contains(dialogueLogCount),
              (0...255).contains(dialogueLogCursor) else {
            throw ResourceError.rejected("saved_dialogue_log_rebuild_bounds")
        }
        let active = Set((0..<Int(dialogueLogCount)).map {
            (Int(dialogueLogCursor) - $0 - 1 + 256) % 256
        })
        for (index, record) in dialogueLogRecords.enumerated() where !active.contains(index) {
            guard record.strings.count == 4, record.integerFields.count == 4,
                  record.strings.allSatisfy({ $0.length == 0 }),
                  record.integerFields.allSatisfy({ $0 == 0 }) else {
                throw ResourceError.rejected("saved_dialogue_log_inactive_records_unmapped")
            }
        }
    }

    /// TImoLog's query indexes from the newest record at (cursor - 1) modulo 256.
    /// The native reader ignores the first header word but bounds the live count
    /// and ring cursor through its indexed query path.
    func decodedDialogueLog(in state: Data) throws -> [DialogueLogEntry] {
        guard stateTableOffset >= 0, soundOffset >= stateTableOffset,
              soundOffset <= state.count, dialogueLogRecords.count == 256 else {
            throw ResourceError.rejected("saved_dialogue_log_bounds")
        }
        func decode(_ reference: SaveReaderCursor.Reference) throws -> String {
            try reference.utf16Text(in: state)
        }
        return try (0..<Int(dialogueLogCount)).map { reverseIndex in
            let index = (Int(dialogueLogCursor) - reverseIndex - 1 + 256) % 256
            let entry = dialogueLogRecords[index]
            guard entry.strings.count == 4, entry.integerFields.count == 4 else {
                throw ResourceError.rejected("saved_dialogue_log_record_shape")
            }
            return .init(speaker: try decode(entry.strings[0]), text: try decode(entry.strings[1]),
                         voice: try decode(entry.strings[2]), extra: try decode(entry.strings[3]),
                         integerFields: entry.integerFields)
        }
    }

    /// Rewrite the native ring from the live host log. String lengths are signed
    /// UTF-16 code-unit counts, matching the original stream helper.
    func replacingDialogueLog(in state: Data, entries: [DialogueLogEntry]) throws -> Data {
        guard stateTableOffset >= 0, soundOffset >= stateTableOffset,
              soundOffset <= state.count, entries.count <= 20_000,
              dialogueLogRecords.count == 256 else {
            throw ResourceError.rejected("saved_dialogue_log_rebuild_bounds")
        }
        try requireEmptyInactiveDialogueLogRecords()
        func appendInt16(_ value: Int16, to data: inout Data) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        func appendInt32(_ value: Int32, to data: inout Data) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        func appendText(_ value: String, to data: inout Data) throws {
            guard let units = Int16(exactly: value.utf16.count),
                  let encoded = value.data(using: .utf16LittleEndian) else {
                throw ResourceError.rejected("saved_dialogue_log_string_limit")
            }
            appendInt16(units, to: &data)
            data.append(encoded)
        }
        let liveEntries = Array(entries.suffix(256))
        let cursor = Int32(liveEntries.count % 256)
        var log = Data(repeating: 0, count: 76)
        func replaceInt32(_ value: Int32, at offset: Int, in data: inout Data) {
            withUnsafeBytes(of: value.littleEndian) { data.replaceSubrange(offset..<(offset + 4), with: $0) }
        }
        replaceInt32(10, at: 0, in: &log)
        replaceInt32(Int32(liveEntries.count), at: 4, in: &log)
        replaceInt32(cursor, at: 8, in: &log)
        for slot in 0..<256 {
            let entry = slot < liveEntries.count ? liveEntries[slot] : nil
            let strings = entry.map { [$0.speaker, $0.text, $0.voice, $0.extra] } ?? ["", "", "", ""]
            for string in strings { try appendText(string, to: &log) }
            let integers = entry?.integerFields ?? [0, 0, 0, 0]
            guard integers.count == 4 else {
                throw ResourceError.rejected("saved_dialogue_log_integer_count")
            }
            for value in integers { appendInt32(value, to: &log) }
        }
        var result = Data(state.prefix(stateTableOffset))
        result.append(log)
        result.append(state.suffix(from: soundOffset))
        guard result.count <= SaveEnvelope.maxFileBytes else {
            throw ResourceError.rejected("saved_dialogue_log_state_size_limit")
        }
        return result
    }

    struct SoundResourceMatch: Encodable, Sendable {
        let recordOffset: Int
        let status: EvidenceStatus
        let sourceSHA256: String?
        let issue: String?
        var vorbisHeader: EvidenceStatus? = nil
        var waveHeader: EvidenceStatus? = nil
        var mediaIssue: String? = nil
        var stagedLocation: ScriptLocation? = nil
        var requestedSeekMilliseconds: Int32? = nil
        var requestedSeekSeconds: Double? = nil
        var seekStatus: EvidenceStatus? = nil
        var seekIssue: String? = nil
    }

    /// Match direct-load names against the available catalog. Native fallback paths
    /// and channel state are separate from this lookup.
    func soundResources(in state: Data, repository: ScriptRepository,
                        streamed: Bool = false) -> [SoundResourceMatch] {
        var repository = repository
        var remainingBytes = 64 * 1024 * 1024
        var attempts = 0
        let records = streamed ? ssndReferences : dsndReferences
        return records.compactMap { entry -> SoundResourceMatch? in
            let reload = streamed ? entry.streamChannel.map { $0.rawMode != 0 } : entry.directReloadRequested
            guard reload == true else { return nil }
            let field = entry.strings[0]
            let offset = entry.record.decodedOffset
            guard (1...8192).contains(field.length), let path = try? field.utf16Text(in: state),
                  !path.contains("\0") else {
                return .init(recordOffset: offset, status: .unsupported, sourceSHA256: nil,
                             issue: "invalid_saved_sound_name")
            }
            let knownSource = try? repository.catalog.resolve(path)
            var match = SoundResourceMatch(recordOffset: offset, status: .inferred,
                                           sourceSHA256: knownSource?.sourceSHA256, issue: nil)
            guard remainingBytes > 0, attempts < 64 else {
                match.vorbisHeader = .notTested
                match.mediaIssue = "saved_sound_validation_budget"
                return match
            }
            attempts += 1
            do {
                let (source, data) = try repository.readResource(path,
                    byteLimit: min(remainingBytes, 16 * 1024 * 1024))
                remainingBytes -= data.count
                match = SoundResourceMatch(recordOffset: offset, status: .inferred,
                                           sourceSHA256: source.sourceSHA256, issue: nil)
                if !streamed, data.count >= 12, data.prefix(4) == Data("RIFF".utf8),
                   data[8..<12] == Data("WAVE".utf8) {
                    match.stagedLocation = source.wholeFileLocation(byteLength: data.count)
                    match.waveHeader = .verified
                } else {
                    match.stagedLocation = try ScriptRepository.vorbisLocation(source, data: data)
                    match.vorbisHeader = .verified
                }
                if let stream = entry.streamChannel {
                    if let seconds = stream.resumeSeekSeconds {
                        match.requestedSeekSeconds = seconds
                        match.seekStatus = .verified
                        let scaled = seconds * 1000
                        if scaled <= Double(Int32.max) {
                            let milliseconds = Int32(scaled.rounded(.toNearestOrEven))
                        match.requestedSeekMilliseconds = milliseconds
                        } else {
                            match.seekStatus = .unsupported
                            match.seekIssue = "saved_stream_seek_out_of_range"
                        }
                    } else {
                        match.seekStatus = .unsupported
                        match.seekIssue = "saved_stream_seek_nonfinite_or_negative"
                    }
                }
            } catch {
                if match.sourceSHA256 == nil {
                    return .init(recordOffset: offset, status: .unsupported, sourceSHA256: nil,
                                 issue: String(describing: error))
                }
                match.vorbisHeader = .unsupported
                match.mediaIssue = String(describing: error)
            }
            return match
        }
    }
}
