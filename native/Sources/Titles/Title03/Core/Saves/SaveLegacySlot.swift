import Foundation

/// Third-title slot envelope from the pinned PE reader at 0x529de0.
/// The decoded machine state is an opaque payload at this layer.
package struct SaveLegacySlot {
    private static let headerSize = 1024
    private static let tag = Data("IMOSAVE110".utf8) + Data(repeating: 0, count: 6)
    private static let metadataOffsets = [0x1a, 0x9a, 0x11a, 0x19a, 0x21a, 0x2be, 0x33e]
    private static let verificationOffset = 0x29a
    private static let verificationLength = 32
    private static let versionOffset = 0x2ba
    private static let codecOffset = 0x3be

    package struct Summary: Encodable {
        let version: Int32
        let transformed: Bool
        let packed: Bool
        let codec: UInt32
        let metadata: [SaveEnvelope.SlotSections.Section]
        /// Delphi TDateTime rendered as UTC wall-clock components, with no zone conversion.
        let savedLocalTime: DateComponents?
        let savedMillisecond: Int?
        let thumbnail: SaveEnvelope.SlotSections.Section
        let state: SaveEnvelope.SlotSections.Section
    }

    package let summary: Summary
    package let metadata: [String]
    /// Delphi TDateTime wall-clock days as stored by 0x52a59d.
    package let savedLocalDays: Double
    private let source: Data
    private let seed: UInt32

    package init(data: Data, headerTemplate: Data) throws {
        let data = Data(data)
        let payloadStart = 12
        (summary, savedLocalDays) = try data.withUnsafeBytes { bytes in
            let payload = try SaveEnvelope.validatedPayload(bytes, usesLegacyChecksum: true)
            guard payload.count >= Self.headerSize, payload.starts(with: Self.tag) else {
                throw ResourceError.rejected("legacy_slot_header")
            }
            func word(_ offset: Int) -> UInt32 {
                UInt32(littleEndian: payload.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
            let version = Int32(bitPattern: word(Self.versionOffset))
            guard (0...5).contains(version) else {
                throw ResourceError.rejected("unsupported_legacy_slot_header_version")
            }
            let fields = try Self.metadataOffsets.map { offset -> SaveEnvelope.SlotSections.Section in
                let length = Int(payload[offset])
                guard length <= 127 else { throw ResourceError.rejected("legacy_slot_metadata_bounds") }
                return .init(offset: payloadStart + offset + 1, length: length)
            }
            var cursor = Self.headerSize
            func section() throws -> SaveEnvelope.SlotSections.Section {
                guard payload.count - cursor >= 4 else { throw ResourceError.rejected("legacy_slot_section_bounds") }
                let length = Int(word(cursor))
                cursor += 4
                guard length <= payload.count - cursor else { throw ResourceError.rejected("legacy_slot_section_bounds") }
                defer { cursor += length }
                return .init(offset: payloadStart + cursor, length: length)
            }
            let thumbnail = try section()
            let state = try section()
            guard cursor == payload.count else { throw ResourceError.rejected("legacy_slot_trailing_bytes") }
            let time = UInt64(littleEndian: payload.loadUnaligned(fromByteOffset: 18, as: UInt64.self))
            let savedLocalDays = Double(bitPattern: time)
            let (savedLocalTime, savedMillisecond) = Self.localDateComponents(savedLocalDays)
            return (Summary(version: version, transformed: payload[16] != 0, packed: payload[17] != 0,
                            codec: word(Self.codecOffset), metadata: fields, savedLocalTime: savedLocalTime,
                            savedMillisecond: savedMillisecond, thumbnail: thumbnail, state: state),
                    savedLocalDays)
        }
        let start = payloadStart + Self.verificationOffset
        guard headerTemplate.count == Self.verificationLength else {
            throw ResourceError.rejected("save_header_verification_bounds")
        }
        let stored = data.subdata(in: start..<(start + Self.verificationLength))
        func firstWord(_ bytes: Data) -> UInt32 {
            bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
        }
        seed = SaveEnvelope.seedFromFirstWord(stored: firstWord(stored), clear: firstWord(headerTemplate),
                                              length: Self.verificationLength)
        guard SaveSystemData.transform(stored, seed: seed, decode: true) == headerTemplate else {
            throw ResourceError.rejected("save_header_verification_mismatch")
        }
        metadata = try summary.metadata.map { field in
            let fieldData = data.subdata(in: field.offset..<(field.offset + field.length))
            guard let text = String(data: fieldData, encoding: scriptCP932Encoding) else {
                throw ResourceError.rejected("invalid_save_metadata_encoding")
            }
            return text
        }
        source = data
    }

    package func decodeState() throws -> Data {
        let field = summary.state
        var payload = source.subdata(in: field.offset..<(field.offset + field.length))
        if summary.transformed { payload = SaveSystemData.transform(payload, seed: seed, decode: true) }
        guard summary.packed else { return payload }
        switch summary.codec {
        case 0: return try SaveBPE.decode(payload)
        case 1: return try SaveRunLength.decode(payload)
        default: throw ResourceError.rejected("unknown_legacy_slot_state_codec")
        }
    }

    /// 0x52a1ec writes version 5, with the same seed for the template and the state.
    package static func encode(state: Data, thumbnail: Data, metadata: [String], savedLocalDays: Double,
                               headerTemplate: Data, seed: UInt32) throws -> Data {
        guard metadata.count == metadataOffsets.count, headerTemplate.count == verificationLength,
              savedLocalDays.isFinite, state.count <= SaveEnvelope.maxFileBytes else {
            throw ResourceError.rejected("legacy_slot_write_input")
        }
        let storedState = try SaveRunLength.encodeLiterals(state)
        guard thumbnail.count <= SaveEnvelope.maxFileBytes - (12 + headerSize + 8 + storedState.count) else {
            throw ResourceError.rejected("legacy_slot_write_bounds")
        }
        var payload = Data(repeating: 0, count: headerSize)
        func replaceWord<T: FixedWidthInteger>(_ offset: Int, _ value: T) {
            withUnsafeBytes(of: value.littleEndian) { payload.replaceSubrange(offset..<(offset + $0.count), with: $0) }
        }
        payload.replaceSubrange(0..<tag.count, with: tag)
        payload[16] = 1
        payload[17] = 1
        replaceWord(18, savedLocalDays.bitPattern)
        replaceWord(versionOffset, UInt32(5))
        replaceWord(codecOffset, UInt32(1))
        for (offset, text) in zip(metadataOffsets, metadata) {
            let bytes = try encodeScriptCP932(text)
            guard bytes.count <= 127 else { throw ResourceError.rejected("legacy_slot_metadata_bounds") }
            payload[offset] = UInt8(bytes.count)
            payload.replaceSubrange((offset + 1)..<(offset + 1 + bytes.count), with: bytes)
        }
        let verification = SaveSystemData.transform(headerTemplate, seed: seed, decode: false)
        payload.replaceSubrange(verificationOffset..<(verificationOffset + verificationLength), with: verification)
        for section in [thumbnail, SaveSystemData.transform(storedState, seed: seed, decode: false)] {
            withUnsafeBytes(of: UInt32(section.count).littleEndian) { payload.append(contentsOf: $0) }
            payload.append(section)
        }
        return SaveEnvelope.wrapPayload(payload, usesLegacyChecksum: true)
    }

    private static func localDateComponents(_ days: Double) -> (DateComponents?, Int?) {
        guard days.isFinite, days > 0, days < 2_958_466 else { return (nil, nil) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let milliseconds = Int64((days * 86_400_000).rounded())
        let date = Date(timeIntervalSince1970: Double(milliseconds / 1000 - 2_209_161_600))
        return (calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date),
                Int(milliseconds % 1000))
    }

    package static func headerTemplate(from directory: SafeDirectory, executable: String) throws -> Data {
        let binary = try directory.read(executable, limit: 64 * 1024 * 1024)
        return try headerTemplate(from: binary)
    }

    package static func headerTemplate(from binary: Data) throws -> Data {
        guard binary.sha256Hex == "b79bc6069d2021c1fcfbcf649bd0b4cc9bbbfafae6ba13af9b7e057f0f6d1f37" else {
            throw ResourceError.rejected("save_header_template_exe_identity")
        }
        // PE VA 0x529dbc. The writer at 0x52a199 uses an identical copy.
        let offset = 1_216_956
        return binary.subdata(in: offset..<(offset + verificationLength))
    }
}
