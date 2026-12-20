import Foundation

/// The channel banks following TImoLogData. Channel counts come from the
/// original sound device and configuration because the slot stores neither count.
package struct SaveLegacyAudioBank: Encodable {
    struct Channel: Encodable {
        let fixedRecord: SaveReaderCursor.Reference
        let rawVersion: Int32
        let strings: [SaveReaderCursor.Reference]
    }

    package struct StreamControlTail: Sendable {
        let volumeDelaySecondsBits: UInt32
        let volumeDurationSecondsBits: UInt32
        let volumeTargetGain: Int32
        let panTargetBits: UInt32
        let panDurationSecondsBits: UInt32
        let panThirdValue: Int32
    }

    package struct StreamFourControlValues: Sendable {
        let value499: Int32
        let value4a1: Int32
        let value4a5: Int32
        let value4a9: Int32
    }

    let directOffset: Int
    let directChannels: [Channel]
    let streamOffset: Int
    let streamChannels: [Channel]
    package let nextDecodedOffset: Int

    package init(state: Data, after prefix: SaveLegacyStatePrefix, directCount: Int, streamCount: Int) throws {
        try self.init(state: state, offset: prefix.nextDecodedOffset,
                      directCount: directCount, streamCount: streamCount)
    }

    package init(state: Data, offset start: Int, directCount: Int, streamCount: Int) throws {
        guard (0...state.count).contains(start), state.count <= SaveEnvelope.maxFileBytes,
              (0...1024).contains(directCount), (0...1024).contains(streamCount),
              directCount * 0x112 + streamCount * 0x521 <= state.count - start else {
            throw ResourceError.rejected("legacy_audio_bank_bounds")
        }
        directOffset = start
        (directChannels, streamOffset, streamChannels, nextDecodedOffset) = try state.withUnsafeBytes { bytes in
            var input = LegacyStateCursor(bytes: bytes, offset: start)
            // The readers at 0x50a4ec and 0x50acc4 consume separate strings
            // only above their record version thresholds.
            let direct = try (0..<directCount).map { _ in
                try Self.channel(in: &input, length: 0x112, versionOffset: 0x96, versionThreshold: 1, stringCount: 1)
            }
            let streamStart = input.offset
            let stream = try (0..<streamCount).map { _ in
                try Self.channel(in: &input, length: 0x521, versionOffset: 0x4b5, versionThreshold: 2, stringCount: 2)
            }
            return (direct, streamStart, stream, input.offset)
        }
    }

    private static func channel(in input: inout LegacyStateCursor, length: Int, versionOffset: Int,
                                versionThreshold: Int32, stringCount: Int) throws -> Channel {
        let record = try input.reference(length: length)
        let version = Int32(littleEndian: input.bytes.loadUnaligned(
            fromByteOffset: record.decodedOffset + versionOffset, as: Int32.self))
        let strings = version > versionThreshold ? try (0..<stringCount).map { _ in try input.ansiString() } : []
        return .init(fixedRecord: record, rawVersion: version, strings: strings)
    }

    /// Build a version-3 inactive record skeleton from FUN0050aab8's cleared
    /// fixed record, mapped defaults, and FUN0050b010's version/string shape.
    /// The player-object projection and live controls are serialized separately.
    package static func initializedStreamRecord() -> Data {
        var record = Data(repeating: 0, count: 0x521)
        func store(_ value: UInt32, at offset: Int) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { bytes in
                record.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
            }
        }
        store(256, at: 0x80)
        store(0, at: 0x84)
        record[0x90] = 0
        store(0, at: 0x499)
        store(0, at: 0x4a1)
        store(0, at: 0x4a5)
        store(0, at: 0x4a9)
        store(0, at: 0x4ad)
        store(0, at: 0x4b1)
        store(3, at: 0x4b5)
        record[0x4b9] = 1
        record[0x4ba] = 1
        store(0, at: 0x4bb)
        // FUN0050aab8 clears these transition slots; its zero-delay setter path
        // does not write the corresponding fixed-record fields.
        store(0, at: 0x4bf)
        store(0, at: 0x4c3)
        store(0, at: 0x4c7)
        store(0, at: 0x4cb)
        store(0, at: 0x4cf)
        store(0, at: 0x4d3)
        for index in 0..<256 { store(Float(1).bitPattern, at: 0x91 + index * 4) }
        return record
    }

    /// Build an inactive direct record from FUN_00509e38's cleared record and
    /// default cursor, then apply FUN_0050a690's version-2 save shape.
    package static func initializedDirectRecord() -> Data {
        var record = Data(repeating: 0, count: 0x112)
        var cursor = UInt32(0x100).littleEndian
        withUnsafeBytes(of: &cursor) { record.replaceSubrange(0x80..<0x84, with: $0) }
        var version = UInt32(2).littleEndian
        withUnsafeBytes(of: &version) { record.replaceSubrange(0x96..<0x9a, with: $0) }
        return record
    }

    static func encodeInactiveDirectBankCandidate(count: Int, storage: ScriptStorage) throws -> Data {
        guard (0...16).contains(count), Int(storage.directSoundChannelCount) == count,
              storage.directSoundChannels.isEmpty,
              !storage.soundChannels.keys.contains(where: ScriptStorage.isDirectSoundHandle) else {
            throw ResourceError.rejected("legacy_direct_bank_live_state_requires_mapped_serializer")
        }
        var bank = Data()
        for _ in 0..<count {
            bank.append(initializedDirectRecord())
            bank.append(contentsOf: [0, 0])
        }
        return bank
    }

    /// Build a local checkpoint direct bank from verified live direct-channel fields.
    /// Fresh channel records use the audited native constructor shape; live fields
    /// are then encoded and independently parsed/re-encoded before acceptance.
    static func encodeLiveDirectBankCandidate(count: Int, storage: ScriptStorage,
                                              catalog: ScriptModuleCatalog?) throws -> Data {
        guard (0...16).contains(count), Int(storage.directSoundChannelCount) == count else {
            throw ResourceError.rejected("local_checkpoint_direct_bank_channel_profile")
        }
        var initialBank = Data()
        for _ in 0..<count {
            initialBank.append(initializedDirectRecord())
            initialBank.append(contentsOf: [0, 0])
        }
        let initialized = try SaveLegacyAudioBank(state: initialBank, offset: 0,
            directCount: count, streamCount: 0)
        guard initialized.nextDecodedOffset == initialBank.count else {
            throw ResourceError.rejected("local_checkpoint_direct_bank_initial_boundary")
        }
        let candidate = try initialized.replacingLiveDirectChannels(
            in: initialBank, storage: storage, catalog: catalog)
        let decoded = try SaveLegacyAudioBank(state: candidate, offset: 0,
            directCount: count, streamCount: 0)
        guard decoded.nextDecodedOffset == candidate.count else {
            throw ResourceError.rejected("local_checkpoint_direct_bank_decode_boundary")
        }
        let roundTrip = try decoded.replacingLiveDirectChannels(
            in: candidate, storage: storage, catalog: catalog)
        guard roundTrip == candidate else {
            throw ResourceError.rejected("local_checkpoint_direct_bank_roundtrip_mismatch")
        }
        return candidate
    }

    /// Extend the donor direct bank with native inactive-channel defaults while
    /// preserving its existing records, stream bank, and all later state bytes.
    func appendingInitializedDirectChannels(to targetCount: Int, in state: Data,
                                            streamChannelCount: Int) throws -> Data {
        let oldCount = directChannels.count
        guard targetCount >= oldCount, targetCount <= 16,
              (0...1024).contains(streamChannelCount), streamChannelCount == streamChannels.count,
              directOffset >= 0, streamOffset >= directOffset, nextDecodedOffset >= streamOffset,
              nextDecodedOffset <= state.count, state.count <= SaveEnvelope.maxFileBytes else {
            throw ResourceError.rejected("legacy_direct_bank_expansion_outside_profile")
        }
        guard targetCount > oldCount else { return state }

        var bank = Data()
        func appendLengthPrefixed(_ bytes: Data, to data: inout Data) throws {
            guard let length = UInt16(exactly: bytes.count),
                  data.count <= SaveEnvelope.maxFileBytes - 2 - bytes.count else {
                throw ResourceError.rejected("legacy_direct_bank_string_bounds")
            }
            var littleEndian = length.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
            data.append(bytes)
        }
        for channel in directChannels {
            let fixed = try channel.fixedRecord.verifiedBytes(in: state)
            guard fixed.count == 0x112 else {
                throw ResourceError.rejected("legacy_direct_bank_existing_record_shape")
            }
            bank.append(fixed)
            if channel.rawVersion > 1 {
                guard channel.strings.count == 1 else {
                    throw ResourceError.rejected("legacy_direct_bank_existing_string_shape")
                }
                try appendLengthPrefixed(channel.strings[0].verifiedBytes(in: state), to: &bank)
            } else if !channel.strings.isEmpty {
                throw ResourceError.rejected("legacy_direct_bank_unexpected_legacy_strings")
            }
        }
        let initialized = Self.initializedDirectRecord()
        for _ in oldCount..<targetCount {
            bank.append(initialized)
            try appendLengthPrefixed(Data(), to: &bank)
        }
        let oldBankLength = streamOffset - directOffset
        guard bank.count <= SaveEnvelope.maxFileBytes - (state.count - oldBankLength) else {
            throw ResourceError.rejected("legacy_direct_bank_expansion_size_limit")
        }
        var result = Data(state.prefix(directOffset))
        result.append(bank)
        result.append(state.suffix(from: streamOffset))

        let rebuilt = try SaveLegacyDecodedState(state: result, directChannelCount: targetCount,
            streamChannelCount: streamChannelCount)
        guard rebuilt.audioBanks.directChannels.count == targetCount,
              Data(state.suffix(from: nextDecodedOffset)) ==
                Data(result.suffix(from: rebuilt.audioBanks.nextDecodedOffset)) else {
            throw ResourceError.rejected("legacy_direct_bank_expansion_roundtrip_shape")
        }
        for index in 0..<oldCount {
            let before = directChannels[index]
            let after = rebuilt.audioBanks.directChannels[index]
            guard try before.fixedRecord.verifiedBytes(in: state) ==
                    after.fixedRecord.verifiedBytes(in: result),
                  before.rawVersion == after.rawVersion,
                  before.strings.count == after.strings.count else {
                throw ResourceError.rejected("legacy_direct_bank_expansion_donor_mismatch")
            }
            for (oldString, newString) in zip(before.strings, after.strings) {
                guard try oldString.verifiedBytes(in: state) == newString.verifiedBytes(in: result) else {
                    throw ResourceError.rejected("legacy_direct_bank_expansion_string_mismatch")
                }
            }
        }
        for index in oldCount..<targetCount {
            let channel = rebuilt.audioBanks.directChannels[index]
            guard channel.rawVersion == 2, channel.strings.count == 1,
                  try channel.fixedRecord.verifiedBytes(in: result) == initialized,
                  try channel.strings[0].cp932Text(in: result).isEmpty else {
                throw ResourceError.rejected("legacy_direct_bank_expansion_default_mismatch")
            }
        }
        return result
    }

    /// Append initialized inactive records while retaining donor records,
    /// strings and all later sections byte-for-byte. The caller must supply
    /// the verified runtime count; the slot itself does not store it.
    func appendingInitializedStreamChannels(to targetCount: Int, in state: Data,
                                            directChannelCount: Int) throws -> Data {
        let oldCount = streamChannels.count
        guard targetCount >= oldCount, targetCount <= Int(ScriptStorage.streamChannelCount),
              streamOffset >= 0, nextDecodedOffset >= streamOffset,
              nextDecodedOffset <= state.count, state.count <= SaveEnvelope.maxFileBytes,
              oldCount <= Int(ScriptStorage.streamChannelCount) else {
            throw ResourceError.rejected("legacy_stream_bank_expansion_outside_profile")
        }
        guard targetCount > oldCount else { return state }

        var bank = Data()
        func appendLengthPrefixed(_ bytes: Data, to data: inout Data) throws {
            guard let length = UInt16(exactly: bytes.count),
                  data.count <= SaveEnvelope.maxFileBytes - 2 - bytes.count else {
                throw ResourceError.rejected("legacy_stream_bank_string_bounds")
            }
            var littleEndian = length.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
            data.append(bytes)
        }
        for channel in streamChannels {
            let fixed = try channel.fixedRecord.verifiedBytes(in: state)
            guard fixed.count == 0x521 else {
                throw ResourceError.rejected("legacy_stream_bank_existing_record_shape")
            }
            bank.append(fixed)
            if channel.rawVersion > 2 {
                guard channel.strings.count == 2 else {
                    throw ResourceError.rejected("legacy_stream_bank_existing_string_shape")
                }
                for string in channel.strings {
                    try appendLengthPrefixed(string.verifiedBytes(in: state), to: &bank)
                }
            } else if !channel.strings.isEmpty {
                throw ResourceError.rejected("legacy_stream_bank_unexpected_legacy_strings")
            }
        }
        let initialized = Self.initializedStreamRecord()
        for _ in oldCount..<targetCount {
            bank.append(initialized)
            try appendLengthPrefixed(Data(), to: &bank)
            try appendLengthPrefixed(Data(), to: &bank)
        }

        let oldBankLength = nextDecodedOffset - streamOffset
        guard bank.count <= SaveEnvelope.maxFileBytes - (state.count - oldBankLength) else {
            throw ResourceError.rejected("legacy_stream_bank_expansion_size_limit")
        }
        var result = Data(state.prefix(streamOffset))
        result.append(bank)
        result.append(state.suffix(from: nextDecodedOffset))
        let rebuilt = try SaveLegacyDecodedState(state: result,
            directChannelCount: directChannelCount, streamChannelCount: targetCount)
        guard rebuilt.audioBanks.streamChannels.count == targetCount,
              Data(state.suffix(from: nextDecodedOffset)) ==
                Data(result.suffix(from: rebuilt.audioBanks.nextDecodedOffset)) else {
            throw ResourceError.rejected("legacy_stream_bank_expansion_roundtrip_shape")
        }
        for index in 0..<oldCount {
            let before = streamChannels[index]
            let after = rebuilt.audioBanks.streamChannels[index]
            guard try before.fixedRecord.verifiedBytes(in: state) ==
                    after.fixedRecord.verifiedBytes(in: result),
                  before.rawVersion == after.rawVersion,
                  before.strings.count == after.strings.count else {
                throw ResourceError.rejected("legacy_stream_bank_expansion_donor_mismatch")
            }
            for (oldString, newString) in zip(before.strings, after.strings) {
                guard try oldString.verifiedBytes(in: state) == newString.verifiedBytes(in: result) else {
                    throw ResourceError.rejected("legacy_stream_bank_expansion_string_mismatch")
                }
            }
        }
        return result
    }

    /// Rebuild the v5 DirectSound bank from fields mapped by the third-title reader/writer.
    /// Stream-bank fields and all later state sections remain donor data.
    func replacingLiveDirectChannels(in state: Data, storage: ScriptStorage,
                                     catalog: ScriptModuleCatalog?) throws -> Data {
        let count = directChannels.count
        guard count == Int(storage.directSoundChannelCount), (0...16).contains(count),
              directOffset >= 0, streamOffset >= directOffset, streamOffset <= state.count else {
            throw ResourceError.rejected("legacy_direct_audio_write_channel_profile")
        }
        let directHandles = storage.directSoundChannels.keys.compactMap(ScriptStorage.directSoundIndex)
        guard directHandles.allSatisfy({ $0 >= 0 && Int($0) < count }) else {
            throw ResourceError.rejected("legacy_direct_audio_write_handle_outside_bank")
        }
        let active = storage.soundChannels.filter { ScriptStorage.isDirectSoundHandle($0.key) && $0.value.playing }
        guard active.allSatisfy({ handle, sound in
            guard let direct = storage.directSoundChannels[handle], direct.resource == sound.resource,
                  sound.playbackStartStep != nil else { return false }
            return [-1, 0].contains(sound.loopRequest ?? 0)
        }) else {
            throw ResourceError.rejected("legacy_direct_audio_write_playback_identity")
        }

        func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        func appendName(_ name: String, to data: inout Data) throws {
            let bytes = try encodeScriptCP932(name)
            guard bytes.count <= 8192, let length = UInt16(exactly: bytes.count),
                  data.count <= SaveEnvelope.maxFileBytes - bytes.count - 2 else {
                throw ResourceError.rejected("legacy_direct_audio_write_name_bounds")
            }
            append(length, to: &data)
            data.append(bytes)
        }
        func requireCatalogIdentity(_ name: String, resource: ScriptLocation) throws {
            guard let catalog else {
                throw ResourceError.rejected("legacy_direct_audio_write_catalog_required")
            }
            if let reference = try? catalog.resolve(name) {
                guard reference.sourceFile == resource.sourceFile,
                      reference.sourceSHA256 == resource.sourceSHA256 else {
                    throw ResourceError.rejected("legacy_direct_audio_write_resource_mismatch")
                }
                return
            }
            guard let marker = resource.sourceFile.range(of: ".pack/"),
                  try ScriptModuleCatalog.key(String(resource.sourceFile[marker.upperBound...])) ==
                    ScriptModuleCatalog.key(name) else {
                throw ResourceError.rejected("legacy_direct_audio_write_name_unresolved")
            }
        }

        var bank = Data()
        for index in 0..<count {
            let saved = directChannels[index]
            let original = try saved.fixedRecord.verifiedBytes(in: state)
            guard original.count == 0x112, original[0x8d] == 0 else {
                throw ResourceError.rejected("legacy_direct_audio_write_load_branch_unrestored")
            }
            let handle = ScriptStorage.directSoundHandle(index)
            let channel = storage.directSoundChannels[handle] ?? .init()
            guard (0...256).contains(channel.volume), (0...31).contains(channel.volumeType) else {
                throw ResourceError.rejected("legacy_direct_audio_write_controls_outside_profile")
            }

            var mode: UInt8 = 0
            var name = ""
            if let resource = channel.resource {
                guard saved.rawVersion == 2, let resourceName = channel.resourceName,
                      !resourceName.isEmpty, !resourceName.contains("\0"),
                      resourceName.utf8.count <= 8192,
                      !resourceName.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }),
                      URL(fileURLWithPath: resourceName).pathExtension.lowercased() == "wav" else {
                    throw ResourceError.rejected("legacy_direct_audio_write_resource_outside_profile")
                }
                try requireCatalogIdentity(resourceName, resource: resource)
                name = resourceName
                if let sound = active[handle] {
                    mode = (sound.loopRequest ?? 0) == -1 ? 3 : 2
                } else {
                    mode = 1
                }
            } else {
                guard active[handle] == nil, channel.resourceName == nil else {
                    throw ResourceError.rejected("legacy_direct_audio_write_empty_buffer_state")
                }
                if saved.rawVersion == 0, saved.strings.isEmpty, original.allSatisfy({ $0 == 0 }),
                   channel.volume == 256, channel.volumeType == 0 {
                    bank.append(original)
                    continue
                }
                guard saved.rawVersion == 2, saved.strings.count == 1 else {
                    throw ResourceError.rejected("legacy_direct_audio_write_empty_buffer_version")
                }
                _ = try saved.strings[0].cp932Text(in: state)
                mode = 0
            }

            var record = original
            for (offset, value) in [(0x80, channel.volume), (0x85, channel.volumeType), (0x96, Int32(2))] {
                withUnsafeBytes(of: value.littleEndian) {
                    record.replaceSubrange(offset..<(offset + $0.count), with: $0)
                }
            }
            record[0x84] = mode
            bank.append(record)
            try appendName(name, to: &bank)
        }
        guard bank.count <= SaveEnvelope.maxFileBytes - (state.count - (streamOffset - directOffset)) else {
            throw ResourceError.rejected("legacy_direct_audio_write_size_limit")
        }
        var result = state
        result.replaceSubrange((result.startIndex + directOffset)..<(result.startIndex + streamOffset), with: bank)
        return result
    }
}
