import Foundation

enum SaveLayerClockWords {
    /// The native reader converts each serialized Int32 time word to a floating
    /// value before storing it in the live object arrays. Keep float bit patterns
    /// only inside renderer-facing snapshots.
    static func runtimeFloatBitPatterns(fromSavedWords words: [Int32]) -> [Int32] {
        words.map { Int32(bitPattern: Float($0).bitPattern) }
    }

    /// The native writer applies its x87 ROUND helper to each live float before
    /// writing fixed-record integer words. The default host rounding mode is
    /// nearest-even; other native rounding modes remain outside this profile.
    static func savedWords(fromRuntimeFloatBitPatterns words: [Int32]) throws -> [Int32] {
        try words.map { word in
            let value = Float(bitPattern: UInt32(bitPattern: word))
            guard value.isFinite, let rounded = Int32(exactly: Double(value).rounded(.toNearestOrEven)) else {
                throw ResourceError.rejected("save_layer_clock_word_out_of_range")
            }
            return rounded
        }
    }
}

/// Scalar array records at a caller-verified CalVal or ValIdx array offset.
/// Header bytes and the two serialized text fields retain their original order.
package struct SaveVariableArrays {
    // The fifth game's VMTs for these built-in objects share the objd v1
    // read/write callbacks at 0x6b20a8 and 0x6b2118.
    private static let version11BuiltinObjectTypes: Set<String> = [
        "sys", "dat", "sdat", "snd", "dsnd", "eff", "csr", "scsr", "log",
        "cam", "camex", "rep", "path", "mdat", "tdat", "slog", "flog", "math", "cfg",
        "misc", "inp", "skey", "clip", "dlgs", "reg", "ext", "twitter"
    ]
    package struct Summary: Encodable, Sendable {
        let status: EvidenceStatus = .verified
        let decodedOffset: Int
        let integerArrayCount: Int
        let stringArrayCount: Int
        let objectArrayCount: Int
        let absentValueCount: Int
        let buttonPayloads: [ButtonPayload]
        let imagePayloads: [ImagePayload]
        let messagePayloads: [MessagePayload]
        let timerPayloads: [TimerPayload]
        let theoraPayloads: [TheoraPayload]
        package let nextDecodedOffset: Int
        package let indexed: IndexedSummary
    }

    package struct IndexedSummary: Encodable, Sendable {
        struct GroupSpan: Encodable, Sendable {
            let decodedOffset: Int
            let byteLength: Int
        }
        package let status: EvidenceStatus
        let decodedOffset: Int
        var groupCount: Int?
        var recordCount: Int?
        var objectArrayCount: Int?
        var groupSpans: [GroupSpan]?
        package var nextDecodedOffset: Int?
        var issue: String?
    }

    static func inspectValIdx(state: Data, at offset: Int, inspectVersion11: Bool = false,
                                      visit: ((Int, Int, Self) -> Void)?) throws -> IndexedSummary {
        guard (0...state.count).contains(offset) else {
            throw ResourceError.rejected("invalid_validx_offset")
        }
        let start = state.startIndex + offset
        let tag = state[start..<min(start + 8, state.endIndex)]
        guard tag.prefix(while: { $0 != 0 }).elementsEqual("ValIdx".utf8) else {
            return IndexedSummary(status: .notTested, decodedOffset: offset, issue: "validx_tag_absent")
        }
        guard state.count - offset >= 16 else { throw ResourceError.rejected("truncated_validx_header") }
        let (version, count) = state.withUnsafeBytes { bytes in
            (Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + 8, as: Int32.self)),
             Int(Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + 12, as: Int32.self))))
        }
        guard version == 0 else {
            return IndexedSummary(status: .unsupported, decodedOffset: offset, issue: "unsupported_validx_version")
        }
        var cursor = offset + 16
        guard (0...min(4096, (state.count - cursor) / 4)).contains(count) else {
            throw ResourceError.rejected("invalid_validx_count")
        }
        var records = 0
        var objects = 0
        var spans: [IndexedSummary.GroupSpan] = []
        for slot in 0..<count {
            let group = try Self(state: state, decodedOffset: cursor, inspectVersion11: inspectVersion11)
            visit?(slot, cursor, group)
            spans.append(.init(decodedOffset: cursor, byteLength: group.nextDecodedOffset - cursor))
            cursor = group.nextDecodedOffset
            records += group.records.count
            objects += group.records.count { record in
                if case .objectText = record.values { return true }
                return false
            }
        }
        return IndexedSummary(status: .verified, decodedOffset: offset, groupCount: count,
                              recordCount: records, objectArrayCount: objects,
                              groupSpans: spans, nextDecodedOffset: cursor)
    }

    private static func readCalVal(state: Data, at offset: Int, inspectVersion11: Bool) throws -> Self {
        guard offset >= 0, offset <= state.count, state.count - offset >= 16 else {
            throw ResourceError.rejected("calval_prefix_missing")
        }
        let start = state.startIndex + offset
        guard state[start..<(start + 8)].prefix(while: { $0 != 0 }).elementsEqual("CalVal".utf8) else {
            throw ResourceError.rejected("calval_prefix_missing")
        }
        let version = state.withUnsafeBytes {
            Int32(littleEndian: $0.loadUnaligned(fromByteOffset: offset + 8, as: Int32.self))
        }
        guard version == 1 else { throw ResourceError.rejected("unsupported_calval_version") }
        return try Self(state: state, decodedOffset: offset + 16, inspectVersion11: inspectVersion11)
    }

    static func readCalVal(state: Data, at offset: Int, slotHeaderVersion: Int32 = 10) throws -> Self {
        try readCalVal(state: state, at: offset, inspectVersion11: slotHeaderVersion == 11)
    }

    package static func inspectCalVal(state: Data, at offset: Int, slotHeaderVersion: Int32 = 10) throws -> Summary {
        try readCalVal(state: state, at: offset, inspectVersion11: slotHeaderVersion == 11)
            .summary(in: state, at: offset)
    }

    func summary(in state: Data, at offset: Int, visitIndexedGroup: ((Int, Int, Self) -> Void)? = nil) throws -> Summary {
        var integerCount = 0
        var stringCount = 0
        var objectCount = 0
        var absentCount = 0
        var buttonPayloads: [ButtonPayload] = []
        var imagePayloads: [ImagePayload] = []
        var messagePayloads: [MessagePayload] = []
        var timerPayloads: [TimerPayload] = []
        var theoraPayloads: [TheoraPayload] = []
        for record in records {
            switch record.values {
            case .integers: integerCount += 1
            case .strings: stringCount += 1
            case .objectText(let elements):
                objectCount += 1
                buttonPayloads += elements.compactMap(\.buttonPayload)
                imagePayloads += elements.compactMap(\.imagePayload)
                messagePayloads += elements.compactMap(\.messagePayload)
                timerPayloads += elements.compactMap(\.timerPayload)
                theoraPayloads += elements.compactMap(\.theoraPayload)
            case .absent: absentCount += 1
            }
        }
        return Summary(decodedOffset: offset, integerArrayCount: integerCount,
                       stringArrayCount: stringCount, objectArrayCount: objectCount, absentValueCount: absentCount, buttonPayloads: buttonPayloads, imagePayloads: imagePayloads, messagePayloads: messagePayloads, timerPayloads: timerPayloads, theoraPayloads: theoraPayloads,
                       nextDecodedOffset: nextDecodedOffset,
                       indexed: try Self.inspectValIdx(state: state, at: nextDecodedOffset,
                                                       inspectVersion11: inspectVersion11, visit: visitIndexedGroup))
    }

    let records: [Record]
    let nextDecodedOffset: Int
    private let inspectVersion11: Bool

    func hasOwnedObjectReferences(_ record: Record) -> Bool {
        guard case .objectText(let elements) = record.values else { return false }
        if elements.allSatisfy({ $0.reference.isEmpty }) { return true }
        guard inspectVersion11, record.header[record.header.startIndex + 13] == 0 else { return false }
        let name = record.textFields[0]
        return elements.enumerated().allSatisfy { index, element in
            element.reference.utf8.elementsEqual("0_\(name),\(index)".utf8)
        }
    }

    func isRedundantMessageBaseTexture(_ texture: ImagePayload.TextureSlot,
                                       base: SaveReaderCursor.Reference?) -> Bool {
        // The fifth-game reader reloads the base source separately and
        // visits ordinary texture slots 0–31 at 0x5cf4e7–0x5cf50e.
        guard inspectVersion11, texture.index == 32, texture.embeddedLength == 0,
              let name = texture.name, let base else { return false }
        return name.length == base.length && name.sha256 == base.sha256
    }

    init(state: Data, decodedOffset: Int, inspectVersion11: Bool = false) throws {
        guard (0...state.count).contains(decodedOffset) else {
            throw ResourceError.rejected("invalid_variable_array_bounds")
        }
        self.inspectVersion11 = inspectVersion11
        var offset = decodedOffset

        func take(_ count: Int) throws -> Data.SubSequence {
            guard count >= 0, count <= state.count - offset else {
                throw ResourceError.rejected("invalid_variable_array_bounds")
            }
            let start = state.startIndex + offset
            offset += count
            return state[start..<(start + count)]
        }

        func integer() throws -> Int32 {
            try take(4).withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(as: Int32.self)) }
        }

        func string() throws -> String {
            let units = try take(2).withUnsafeBytes { Int16(littleEndian: $0.loadUnaligned(as: Int16.self)) }
            guard let text = String(data: try take(Int(units) * 2), encoding: .utf16LittleEndian) else {
                throw ResourceError.rejected("invalid_variable_array_utf16")
            }
            return text
        }

        let count = Int(try integer())
        guard (0...min(65536, (state.count - offset) / 22)).contains(count) else {
            throw ResourceError.rejected("invalid_variable_array_count")
        }
        var remainingValues = 1_000_000
        records = try (0..<count).map { _ in
            let start = offset
            let header = try take(18)
            let kind = header[header.startIndex + 12]
            guard kind <= 3 else {
                if inspectVersion11 {
                    throw ResourceError.rejected("unsupported_save_variable_array_type:offset=\(start):kind=\(kind)")
                }
                throw ResourceError.rejected("unsupported_save_variable_array_type")
            }
            let textFields = [try string(), try string()]
            // 0x69eda3 writes type 3 when the value object is null, and
            // 0x69ee41 skips the virtual payload writer for that record.
            if kind == 3 {
                return Record(decodedOffset: start, valueOffset: nil, nextDecodedOffset: offset,
                              header: Data(header), textFields: textFields, values: .absent)
            }
            _ = try take(16)
            let length = Int(try integer())
            let minimumSize = kind == 0 ? 4 : 2
            guard (0...min(remainingValues, (state.count - offset) / minimumSize)).contains(length) else {
                throw ResourceError.rejected("invalid_variable_array_length")
            }
            remainingValues -= length
            let valueOffset = offset
            let values: Values
            switch kind {
            case 0:
                values = .integers(try (0..<length).map { _ in try integer() })
            case 1:
                values = .strings(try (0..<length).map { _ in try string() })
            default:
                let hasObjectPayload = header[header.startIndex + 13] == 0
                let objectType = asciiLower(textFields[1])
                // Fixed EXE VMTs: img/simg use 0x68c250/0x68c1e0;
                // btn/sbtn use 0x68c7b4/0x68c744 for save/load.
                let isButton = objectType == "btn" || objectType == "sbtn"
                let isImage = objectType == "img" || objectType == "simg"
                let isMessage = objectType == "msg"
                let isVersion11Builtin = inspectVersion11 && Self.version11BuiltinObjectTypes.contains(objectType)
                let isVersion11Pool = inspectVersion11 && objectType == "ppngpool"
                guard length == 0 || !hasObjectPayload || objectType == "list" || objectType == "table" || isButton || isImage || isMessage || objectType == "timer" || objectType == "theora" || isVersion11Builtin || isVersion11Pool else {
                    if inspectVersion11 {
                        throw ResourceError.rejected("object_callback_payload_unparsed:offset=\(start)")
                    }
                    throw ResourceError.rejected("object_callback_payload_unparsed")
                }
                values = .objectText(try (0..<length).map { _ in
                    let reference = try string()
                    let payload: TextObjectPayload?
                    if hasObjectPayload {
                        let objectOffset = offset
                        if isVersion11Builtin {
                            // Fifth-game VMT callbacks 0x6b20a8 / 0x6b2118 read and
                            // write the objd header and one opaque 32-bit field.
                            guard try take(4).elementsEqual("objd".utf8), try integer() == 1 else {
                                throw ResourceError.rejected("unsupported_saved_system_object_header")
                            }
                            let baseWord = try integer()
                            return ObjectElement(reference: reference, payload: nil, buttonPayload: nil,
                                                 imagePayload: nil, builtinBaseWord: baseWord)
                        }
                        if objectType == "timer" {
                            // TImoObjectDataTimer.LoadFromStream (0x68f164) reads
                            // the objd wrapper, then TImoTimer.LoadFromStream (0x684948).
                            guard try take(4).elementsEqual("objd".utf8), try integer() == 1 else {
                                throw ResourceError.rejected("unsupported_saved_timer_object_header")
                            }
                            let baseRecordWord = try integer()
                            let fixedOffset = offset
                            let fixed = try take(89)
                            func timerWord(_ offset: Int) -> Int32 {
                                fixed.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: Int32.self)) }
                            }
                            let version = timerWord(0)
                            guard version == 10 else { throw ResourceError.rejected("unsupported_saved_timer_version") }
                            let callbackStrings = try (0..<2).map { _ in
                                let start = offset + 2
                                _ = try string()
                                let base = state.startIndex
                                let payload = Data(state[(base + start)..<(base + offset)])
                                return SaveReaderCursor.Reference(decodedOffset: start, length: payload.count,
                                                                  sha256: payload.sha256Hex)
                            }
                            return ObjectElement(reference: reference, payload: nil, buttonPayload: nil, imagePayload: nil,
                                timerPayload: .init(decodedOffset: objectOffset,
                                    baseRecordWord: baseRecordWord,
                                    fixedRecord: .init(decodedOffset: fixedOffset, length: fixed.count, sha256: Data(fixed).sha256Hex),
                                    interval: timerWord(4), elapsed: timerWord(8), enabledByte: fixed[fixed.startIndex + 12],
                                    updateMask: UInt32(bitPattern: timerWord(13)),
                                    secondaryUpdateMask: UInt32(bitPattern: timerWord(17)), rawUpdateMode: timerWord(21),
                                    callbackStrings: callbackStrings, nextDecodedOffset: offset))
                        }
                        if objectType == "theora" {
                            guard try take(4).elementsEqual("objd".utf8), try integer() == 1 else {
                                throw ResourceError.rejected("unsupported_saved_theora_object_header")
                            }
                            let baseRecordWord = try integer()
                            let fixedOffset = offset
                            let fixed = try take(0x141)
                            func theoraWord(_ rel: Int) -> Int32 {
                                fixed.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(fromByteOffset: rel, as: Int32.self)) }
                            }
                            func theoraByte(_ rel: Int) -> UInt8 {
                                fixed[fixed.startIndex + rel]
                            }
                            let version = theoraWord(0x00)
                            let filenameLength = theoraByte(0x18)
                            let playingByte = theoraByte(0x9c)
                            let enabledByte = theoraByte(0x9d)
                            let videoOnlyByte = theoraByte(0xa6)
                            let blendMode = theoraWord(0xaf)
                            let loopByte = theoraByte(0xb3)
                            let syncSoundChannel = theoraWord(0xb4)
                            let syncToSound = theoraByte(0xb8)
                            let syncOffset = theoraWord(0xb9)
                            let syncLoopLength = theoraWord(0xbd)
                            let field125Byte = theoraByte(0xc1)
                            let textureFilter = theoraByte(0xc2)
                            let trailingZeros = fixed[(fixed.startIndex + 0xc3)..<fixed.endIndex].allSatisfy { $0 == 0 }
                            guard version == 0, filenameLength <= 127, playingByte <= 1, enabledByte <= 1,
                                  videoOnlyByte <= 1, blendMode == 0, loopByte <= 1,
                                  syncSoundChannel == 0, syncToSound == 0, syncOffset == 0, syncLoopLength == 0,
                                  field125Byte <= 1, trailingZeros else {
                                throw ResourceError.rejected("unsupported_saved_theora_payload")
                            }
                            return ObjectElement(reference: reference, payload: nil, buttonPayload: nil, imagePayload: nil,
                                theoraPayload: .init(decodedOffset: objectOffset,
                                    baseRecordWord: baseRecordWord,
                                    fixedRecord: .init(decodedOffset: fixedOffset, length: fixed.count, sha256: Data(fixed).sha256Hex),
                                    x: theoraWord(0x04), y: theoraWord(0x08), z: theoraWord(0x0c),
                                    width: theoraWord(0x10), height: theoraWord(0x14),
                                    filenameOffset: fixedOffset + 0x19, filenameLength: Int(filenameLength),
                                    currentTimeTicks: theoraWord(0x98),
                                    playing: playingByte != 0, enabled: enabledByte != 0,
                                    volume: theoraWord(0x9e), volumeType: theoraWord(0xa2),
                                    videoOnly: videoOnlyByte != 0,
                                    inputMask: theoraWord(0xa7), outputMask: theoraWord(0xab), blendMode: blendMode,
                                    loop: loopByte != 0, field125: field125Byte != 0,
                                    textureFilter: textureFilter, nextDecodedOffset: offset))
                        }
                        if isButton || isImage || isMessage {
                            guard try take(4).elementsEqual("objd".utf8), try integer() == 1 else {
                                throw ResourceError.rejected("unsupported_saved_visual_object_header")
                            }
                            let baseRecordWord = try integer()
                            let libraryOffset = offset
                            var imageSource: SaveReaderCursor.Reference?
                            var imageLayerAuxiliaryFlagsReference: SaveReaderCursor.Reference?
                            var imageTextureSlots: [ImagePayload.TextureSlot] = []
                            var rawActionIndex: Int32 = -1
                            var rawActionElapsed: Int32 = 0
                            var rawActionClockRemainder: Int32 = 0
                            var rawActionSpeed: Int32 = 100
                            var rawAnimationSpeed: Int32 = 100
                            var nativeActionIndex: Int32 = 0
                            var nativeActionElapsed: Int32 = 0
                            var nativeV11AnimationSpeedBits: UInt32?
                            var rawButtonSP: [Int32] = [0, 0]
                            var rawButtonVolumeType: Int32?
                            var buttonSPReference: SaveReaderCursor.Reference?
                            var rawPlacementMode: UInt8 = 0
                            var rawPlacementStrength: Int32 = 0
                            var imageFixedRecord: SaveReaderCursor.Reference?
                            var imageLayerTiming: ImagePayload.LayerTiming?
                            var imageStaticPlacement: SIMD3<Int32>?
                            var imageStaticScale: SIMD3<Int32>?
                            var imageAlignment = SIMD2<Int32>.zero
                            var imageDrawSettings: ImagePayload.DrawSettings?
                            var activePlacement: ImagePayload.ActivePlacement?
                            var imageStaticOpacity: UInt8?
                            var imageOpacityTransition: ImagePayload.OpacityTransition?
                            var imageDrawGate: UInt8 = 0
                            var imageEnableFlag: UInt8 = 0
                            var imageMIFlag: UInt8 = 0
                            var buttonUserStrings: [SaveReaderCursor.Reference] = []
                            var buttonUserIntegerReferences: [SaveReaderCursor.Reference] = []
                            var buttonUserIntegerWords: [Int32] = []
                            var buttonSoundNames: [SaveReaderCursor.Reference] = []
                            var imageGeneratorGroup: SaveReaderCursor.Reference?
                            var imageGeneratorGroupRecords: [SaveImageGenerators.Record] = []
                            var imageFilterNames: [SaveReaderCursor.Reference] = []
                            var imageAnchorName: SaveReaderCursor.Reference?
                            _ = try state.withUnsafeBytes { bytes in
                                try SaveStatePrefix.walkImageLibrary(bytes, take: { count in
                                    let start = offset
                                    _ = try take(count)
                                    return start
                                }, integer: { Int(try integer()) }, stringRange: {
                                    let units = try take(2).withUnsafeBytes {
                                        Int16(littleEndian: $0.loadUnaligned(as: Int16.self))
                                    }
                                    let start = offset
                                    _ = try take(Int(units) * 2)
                                    return start..<offset
                                }, imageSlot: { index, name, offset, length, requested in
                                    .init(index: index, name: name.isEmpty ? nil : .init(decodedOffset: name.lowerBound,
                                        length: name.count, sha256: Data(bytes[name]).sha256Hex),
                                        embeddedOffset: offset, embeddedLength: length, embeddedSignature: nil,
                                        nativeReloadRequested: requested, nativeDecoder: nil)
                                }, visitUserInteger: { range in
                                    if isButton || isImage {
                                        buttonUserIntegerReferences.append(.init(decodedOffset: range.lowerBound,
                                            length: range.count, sha256: Data(bytes[range]).sha256Hex))
                                        buttonUserIntegerWords.append(Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: range.lowerBound, as: Int32.self)))
                                    }
                                }, visitUserString: { range in
                                    if isButton || isImage || isMessage {
                                        buttonUserStrings.append(.init(decodedOffset: range.lowerBound,
                                            length: range.count, sha256: Data(bytes[range]).sha256Hex))
                                    }
                                }, visitSoundName: { range in
                                    if isButton || isMessage {
                                        buttonSoundNames.append(.init(decodedOffset: range.lowerBound,
                                            length: range.count, sha256: Data(bytes[range]).sha256Hex))
                                    }
                                }, visitFilterName: { range in
                                    if isImage {
                                        imageFilterNames.append(.init(decodedOffset: range.lowerBound, length: range.count,
                                            sha256: Data(bytes[range]).sha256Hex))
                                    }
                                }, visitLayerAuxiliaryBytes: { range in
                                    imageLayerAuxiliaryFlagsReference = .init(decodedOffset: range.lowerBound,
                                        length: range.count, sha256: Data(bytes[range]).sha256Hex)
                                }, visitGeneratorGroup: { range, records in
                                    if isImage && !range.isEmpty {
                                        imageGeneratorGroup = .init(decodedOffset: range.lowerBound, length: range.count,
                                            sha256: Data(bytes[range]).sha256Hex)
                                        imageGeneratorGroupRecords = records
                                    }
                                }, visitAnchorName: { range in
                                    if !range.isEmpty {
                                        imageAnchorName = .init(decodedOffset: range.lowerBound, length: range.count,
                                                sha256: Data(bytes[range]).sha256Hex)
                                    }
                                }, visit: { start, _, sourceRange, slots, _ in
                                    imageTextureSlots = slots.map { .init(index: $0.index, name: $0.name, embeddedOffset: $0.embeddedOffset, embeddedLength: $0.embeddedLength) }
                                    let fixed = start..<sourceRange.lowerBound - 2
                                    imageFixedRecord = .init(decodedOffset: start, length: fixed.count,
                                        sha256: Data(bytes[fixed]).sha256Hex)
                                    // 0x5ab666 checks the draw gate; 0x5ad0dc reads the separate enable flag.
                                    imageDrawGate = bytes[start + 0x9f9]
                                    imageEnableFlag = bytes[start + 0x9fa]
                                    imageMIFlag = bytes[start + 0x8b4]
                                    rawPlacementMode = bytes[start + 0x9fd]
                                    func field(_ offset: Int) -> Int32 {
                                        Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: start + offset, as: Int32.self))
                                    }
                                    if isImage {
                                        imageAlignment = SIMD2(field(0x8f1), field(0x8f5))
                                        imageDrawSettings = .init(recordVersion: field(0), channel: field(0x8a0), inputMask: field(0x8bd),
                                            outputMask: field(0x8c1), tabOrder: field(0x8cd), textureFilter: field(0x9b9),
                                            blendMode: field(0x9b5))
                                    }
                                    if isButton {
                                        rawButtonVolumeType = field(0x8b0)
                                        rawButtonSP = [field(0x8c5), field(0x8c9)]
                                        let range = (start + 0x8c5)..<(start + 0x8cd)
                                        buttonSPReference = .init(decodedOffset: range.lowerBound, length: range.count,
                                            sha256: Data(bytes[range]).sha256Hex)
                                    }
                                    if isImage || isButton || isMessage {
                                        let timeRange = (start + 4)..<(start + 0x404)
                                        let auxiliaryRange = (start + 0x404)..<(start + 0x804)
                                        let times: [Int32] = (0..<256).map { field(4 + $0 * 4) }
                                        let auxiliaries: [Int32] = (0..<256).map { field(0x404 + $0 * 4) }
                                        let savedTimeWords = SaveReaderCursor.Reference(decodedOffset: timeRange.lowerBound,
                                            length: timeRange.count, sha256: Data(bytes[timeRange]).sha256Hex)
                                        let savedAuxiliaryWords = SaveReaderCursor.Reference(decodedOffset: auxiliaryRange.lowerBound,
                                            length: auxiliaryRange.count, sha256: Data(bytes[auxiliaryRange]).sha256Hex)
                                        let timing = ImagePayload.LayerTiming(savedTimeWords: savedTimeWords,
                                            savedAuxiliaryWords: savedAuxiliaryWords,
                                            nonzeroTimeCount: times.filter { $0 != 0 }.count,
                                            nonzeroAuxiliaryCount: auxiliaries.filter { $0 != 0 }.count,
                                            timeWords: times, auxiliaryWords: auxiliaries)
                                        imageLayerTiming = timing
                                    }
                                    rawPlacementStrength = field(0x9f1)
                                    if isImage || isButton || isMessage {
                                        // Older local slots use +0x80c. The native reader at 0x5abda9 uses +0x808.
                                        rawActionIndex = field(0x80c)
                                        nativeActionIndex = field(0x808)
                                        // Preserve research-build field names in reports.
                                        rawActionElapsed = field(0x894)
                                        rawActionClockRemainder = field(0x810)
                                        // 0x5abd99 passes +0x8ac to playback-speed setter 0x5ae668.
                                        rawActionSpeed = field(0x8ac)
                                        rawAnimationSpeed = field(0x814)
                                        // 0x5abe21–0x5abe27 restores +0x898 to the manager's action clock.
                                        nativeActionElapsed = field(0x898)
                                        if isImage, inspectVersion11, field(0) == 11 {
                                            // Fifth-title reader 0x5cf689 uses the float at
                                            // +0xa46 in image record version 11.
                                            nativeV11AnimationSpeedBits = UInt32(bitPattern: field(0xa46))
                                        }
                                    }
                                    if isImage {
                                        // 0x5ab74e multiplies the stored alpha into the draw command.
                                        let remaining = field(0x9c9)
                                        let duration = field(0x9cd)
                                        let repeats = field(0xa42)
                                        if remaining == 0, duration == 0 {
                                            imageStaticOpacity = UInt8(exactly: field(0x9bd))
                                        } else if remaining == 0, duration > 0, repeats == 0 {
                                            imageStaticOpacity = UInt8(exactly: field(0x9c5))
                                        } else if duration > 0, remaining >= 0, remaining <= duration,
                                                  duration <= Int32.max / 1024,
                                                  let origin = UInt8(exactly: field(0x9c1)),
                                                  let target = UInt8(exactly: field(0x9c5)) {
                                            // 0x5ab002 uses the signed repeat count when remaining crosses zero.
                                            imageOpacityTransition = .init(origin: origin, target: target,
                                                remaining: remaining, duration: duration, repeats: repeats)
                                        }
                                    }
                                    let placementDuration = field(0x9ed)
                                    let placementRemaining = field(0x9e9)
                                    let placementRepeats = field(0xa3e)
                                    let scale = SIMD3(field(0x959), field(0x965), field(0x971))
                                    let originScale = SIMD3(field(0x955), field(0x961), field(0x96d))
                                    // 0x5ab3ee truncates remaining × 1024 / duration.
                                    // 0x5ac341 selects the destination when this quotient is zero.
                                    let endpointTail = (max(1, placementDuration) - 1) / 1024
                                    if placementDuration <= 0 || placementRemaining <= 0 ||
                                        (placementRepeats == 0 && placementRemaining <= endpointTail) {
                                        let placement = SIMD3(field(0x915), field(0x919), field(0x91d))
                                        // The original stores the evaluated values as single precision.
                                        if (0..<3).allSatisfy({ (-16_777_216...16_777_216).contains(placement[$0]) }) {
                                            imageStaticPlacement = placement
                                        }
                                        // 0x5ab495–0x5ab4fa feeds the three scale components.
                                        // Keep 3D depth and rotation outside this restore subset.
                                        if [0x929, 0x935, 0x941, 0x94d].allSatisfy({ field($0) == 0 }),
                                           scale.z == 100,
                                           (0..<2).allSatisfy({ (-16_777_216...16_777_216).contains(scale[$0]) }) {
                                            imageStaticScale = scale
                                        }
                                    } else if [UInt8(0), 1, 3].contains(bytes[start + 0x9fd]), placementRepeats == 0,
                                              placementRemaining <= min(placementDuration, Int32.max / 1024),
                                              [0x925, 0x929, 0x931, 0x935, 0x93d, 0x941, 0x949, 0x94d].allSatisfy({ field($0) == 0 }),
                                              originScale.z == 100, scale.z == 100,
                                              (0..<2).allSatisfy({ (-16_777_216...16_777_216).contains(originScale[$0]) &&
                                                  (-16_777_216...16_777_216).contains(scale[$0]) }) {
                                        let origin = SIMD3(field(0x909), field(0x90d), field(0x911))
                                        let destination = SIMD3(field(0x915), field(0x919), field(0x91d))
                                        if (0..<3).allSatisfy({ (-16_777_216...16_777_216).contains(origin[$0]) &&
                                            (-16_777_216...16_777_216).contains(destination[$0]) }) &&
                                            (bytes[start + 0x9fd] == 0 || ScriptStorage.PlacementTransition.canSample(
                                                mode: bytes[start + 0x9fd], strength: field(0x9f1))) {
                                            imageStaticScale = originScale
                                            let mode = bytes[start + 0x9fd]
                                            activePlacement = .init(origin: origin, destination: destination, destinationScale: scale,
                                                remaining: mode == 0 ? placementRemaining - endpointTail : placementRemaining,
                                                duration: mode == 0 ? placementRemaining - endpointTail : placementDuration,
                                                mode: mode)
                                        }
                                    }
                                    if !sourceRange.isEmpty {
                                        imageSource = .init(decodedOffset: sourceRange.lowerBound,
                                            length: sourceRange.count, sha256: Data(bytes[sourceRange]).sha256Hex)
                                    }
                                })
                            }
                            if isImage {
                                guard let imageFixedRecord, let imageLayerTiming,
                                      let imageLayerAuxiliaryFlagsReference, let imageDrawSettings else {
                                    throw ResourceError.rejected("missing_saved_image_fixed_record")
                                }
                                return ObjectElement(reference: reference, payload: nil, buttonPayload: nil,
                                    imagePayload: .init(baseRecordWord: baseRecordWord, fixedRecord: imageFixedRecord, userIntegerReferences: buttonUserIntegerReferences, userIntegerWords: buttonUserIntegerWords, userStrings: buttonUserStrings, layerTiming: imageLayerTiming, staticPlacement: imageStaticPlacement, staticScale: imageStaticScale, alignment: imageAlignment, drawSettings: imageDrawSettings, activePlacement: activePlacement, generatorGroup: imageGeneratorGroup, generatorGroupRecords: imageGeneratorGroupRecords, filterNames: imageFilterNames, opacityTransition: imageOpacityTransition, staticOpacity: imageStaticOpacity, textureSlots: imageTextureSlots, rawActionIndex: rawActionIndex, rawActionElapsed: rawActionElapsed, rawActionClockRemainder: rawActionClockRemainder, rawActionSpeed: rawActionSpeed, rawAnimationSpeed: rawAnimationSpeed, nativeActionIndex: nativeActionIndex, nativeActionElapsed: nativeActionElapsed,
                                                        nativeV11AnimationSpeedBits: nativeV11AnimationSpeedBits,
                                                        layerAuxiliaryFlags: imageLayerAuxiliaryFlagsReference, drawGate: imageDrawGate, enableFlag: imageEnableFlag, miFlag: imageMIFlag, decodedOffset: objectOffset, byteLength: offset - objectOffset,
                                                        imageSource: imageSource, anchorName: imageAnchorName, rawPlacementMode: rawPlacementMode,
                                                        rawPlacementStrength: rawPlacementStrength))
                            }
                            let fixedOffset = offset
                            let fixed = try take(189)
                            let returnSpacing = fixed.withUnsafeBytes { bytes in
                                SIMD2(Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: 0x84, as: Int32.self)),
                                      Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: 0x9d, as: Int32.self)))
                            }
                            // 0x678e69–0x678e87 passes these fields to the rectangle setter.
                            let rectangle = fixed.withUnsafeBytes { bytes in
                                (0..<4).map { Int32(littleEndian: bytes.loadUnaligned(
                                    fromByteOffset: 12 + $0 * 4, as: Int32.self)) }
                            }
                            var textReferences: [SaveReaderCursor.Reference] = []
                            let strings = try (0..<5).map { _ in
                                let start = offset
                                _ = try string()
                                if isMessage || isButton {
                                    let payload = Data(state[(state.startIndex + start + 2)..<(state.startIndex + offset)])
                                    textReferences.append(.init(decodedOffset: start + 2, length: payload.count,
                                                                sha256: payload.sha256Hex))
                                }
                                return start
                            }
                            var v12TextTail: SaveReaderCursor.Reference?
                            if inspectVersion11,
                               fixed.withUnsafeBytes({ Int32(littleEndian: $0.loadUnaligned(as: Int32.self)) }) == 12 {
                                // 0x69e0b8 calls the v12 message tail reader at 0x69b2ec.
                                let tailStart = offset
                                guard try integer() == 1 else {
                                    throw ResourceError.rejected("unsupported_saved_message_tail_version")
                                }
                                _ = try take(16)
                                let rows = Int(try integer())
                                guard (0...min(65_536, remainingValues, (state.count - offset) / 20)).contains(rows) else {
                                    throw ResourceError.rejected("invalid_saved_message_tail_row_count")
                                }
                                _ = try take(rows * 20)
                                let entries = Int(try integer())
                                guard (0...min(65_536, remainingValues - rows, (state.count - offset) / 6)).contains(entries) else {
                                    throw ResourceError.rejected("invalid_saved_message_tail_entry_count")
                                }
                                remainingValues -= rows + entries
                                for _ in 0..<entries {
                                    _ = try string()
                                    _ = try integer()
                                }
                                if isButton {
                                    let tail = Data(state[(state.startIndex + tailStart)..<(state.startIndex + offset)])
                                    v12TextTail = .init(decodedOffset: tailStart, length: tail.count, sha256: tail.sha256Hex)
                                }
                            }
                            if isMessage {
                                guard let imageLayerTiming, let imageLayerAuxiliaryFlagsReference else {
                                    throw ResourceError.rejected("missing_saved_message_layer_state")
                                }
                                // 0x68cc34 and 0x68cca4 use the common button
                                // loader/writer without the derived 42-byte tail.
                                return ObjectElement(reference: reference, payload: nil, buttonPayload: nil, imagePayload: nil,
                                    messagePayload: .init(decodedOffset: objectOffset, baseRecordWord: baseRecordWord,
                                        imageLibraryOffset: libraryOffset,
                                        imageSource: imageSource, anchorName: imageAnchorName, fixedRecordOffset: fixedOffset, drawableRectangle: rectangle,
                                        stringOffsets: strings, userStrings: buttonUserStrings, textStrings: textReferences,
                                        rawTextCursor: fixed.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 0x44, as: Int32.self)) },
                                        rawTextMargins: fixed.withUnsafeBytes { bytes in
                                            [0x90, 0x94].map { Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: Int32.self)) }
                                        }, rawKinsokuWordLength: fixed.withUnsafeBytes {
                                            Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 0x8c, as: Int32.self))
                                        }, returnSpacing: returnSpacing, rawAsEnabled: fixed[fixed.startIndex + 0x9a],
                                        rawApEnabled: fixed[fixed.startIndex + 0x9b],
                                        staticPlacement: imageStaticPlacement, staticScale: imageStaticScale,
                                        rawActionIndex: rawActionIndex, rawActionElapsed: rawActionElapsed,
                                        rawActionClockRemainder: rawActionClockRemainder, rawActionSpeed: rawActionSpeed,
                                        rawAnimationSpeed: rawAnimationSpeed,
                                        nativeActionIndex: nativeActionIndex, nativeActionElapsed: nativeActionElapsed,
                                        layerTiming: imageLayerTiming, layerAuxiliaryFlags: imageLayerAuxiliaryFlagsReference,
                                        textureSlots: imageTextureSlots,
                                        rawImageDrawGate: imageDrawGate, rawImageEnableFlag: imageEnableFlag,
                                        nextDecodedOffset: offset))
                            }
                            let buttonOffset = offset
                            let buttonRecord = try take(42)
                            let buttonVersion = buttonRecord.withUnsafeBytes {
                                Int32(littleEndian: $0.loadUnaligned(as: Int32.self))
                            }
                            let checkByte = buttonVersion == 10 ? buttonRecord[buttonRecord.startIndex + 8] : nil
                            let lockByte = buttonVersion == 10 ? buttonRecord[buttonRecord.startIndex + 9] : nil
                            guard let imageLayerTiming, let imageLayerAuxiliaryFlagsReference, let buttonSPReference,
                                  let rawButtonVolumeType else {
                                throw ResourceError.rejected("missing_saved_button_layer_state")
                            }
                            return ObjectElement(reference: reference, payload: nil,
                                buttonPayload: .init(decodedOffset: objectOffset, baseRecordWord: baseRecordWord,
                                    imageLibraryOffset: libraryOffset, imageSource: imageSource, anchorName: imageAnchorName,
                                    fixedRecordOffset: fixedOffset, drawableRectangle: rectangle, stringOffsets: strings,
                                    textStrings: textReferences, v12TextTail: v12TextTail,
                                    rawTextCursor: fixed.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 0x44, as: Int32.self)) },
                                    rawTextMargins: fixed.withUnsafeBytes { bytes in [0x90, 0x94].map { Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: Int32.self)) } },
                                    rawKinsokuWordLength: fixed.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 0x8c, as: Int32.self)) },
                                    returnSpacing: returnSpacing,
                                    rawAsEnabled: fixed[fixed.startIndex + 0x9a],
                                    rawApEnabled: fixed[fixed.startIndex + 0x9b],
                                    userStrings: buttonUserStrings,
                                    userIntegerReferences: buttonUserIntegerReferences, userIntegerWords: buttonUserIntegerWords, soundNames: buttonSoundNames,
                                    textureSlots: imageTextureSlots,
                                    rawImageDrawGate: imageDrawGate, rawImageEnableFlag: imageEnableFlag,
                                    rawButtonState: fixed[fixed.startIndex + 0x98],
                                    rawVolumeType: rawButtonVolumeType,
                                    layerTiming: imageLayerTiming, layerAuxiliaryFlags: imageLayerAuxiliaryFlagsReference,
                                    rawActionIndex: rawActionIndex, rawActionElapsed: rawActionElapsed,
                                    rawActionClockRemainder: rawActionClockRemainder, rawActionSpeed: rawActionSpeed,
                                    rawAnimationSpeed: rawAnimationSpeed,
                                    rawSP: rawButtonSP,
                                    spReference: buttonSPReference,
                                    rawCheckByte: checkByte, rawLockByte: lockByte,
                                    staticPlacement: imageStaticPlacement,
                                    staticScale: activePlacement == nil ? imageStaticScale : nil,
                                    buttonRecordOffset: buttonOffset, nextDecodedOffset: offset), imagePayload: nil)
                        }
                        // Both list (0x68e3cc) and table (0x68f308) read the
                        // base object, then a length-prefixed string list.
                        guard try take(4).elementsEqual("objd".utf8), try integer() == 1 else {
                            throw ResourceError.rejected("unsupported_saved_text_object_header")
                        }
                        let baseField = try integer()
                        let lines = Int(try integer())
                        guard (-1...min(65_535, remainingValues, (state.count - offset) / 2)).contains(lines) else {
                            throw ResourceError.rejected("invalid_saved_text_object_line_count")
                        }
                        remainingValues -= max(0, lines)
                        // The fifth game's ppngpool also reads a UTF-16 name list
                        // (0x6b6074 via 0x4e518c). Preserve it for restoration.
                        payload = TextObjectPayload(decodedOffset: objectOffset, baseField: baseField,
                            declaredLineCount: lines,
                            lines: try (0..<max(0, lines)).map { _ in try string() })
                    } else {
                        payload = nil
                    }
                    return ObjectElement(reference: reference, payload: payload, buttonPayload: nil, imagePayload: nil)
                })
            }
            return Record(decodedOffset: start, valueOffset: valueOffset, nextDecodedOffset: offset,
                          header: Data(header), textFields: textFields, values: values)
        }
        nextDecodedOffset = offset
    }
}
