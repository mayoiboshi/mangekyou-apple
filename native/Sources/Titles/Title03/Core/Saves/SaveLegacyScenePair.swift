import Foundation

/// The two version-6 scene records written after the audio banks.
package struct SaveLegacyScenePair: Encodable {
    /// FUN_00514e94 reaches FUN_00513634 with 0x100 for TImageLib+0x306.
    /// This is a constructor candidate only; it does not seed donor-backed writes.
    static let title03NativeConstructorVolumeCandidate: Int32 = 0x100

    /// A cursor holder that has no resource, captures or active transitions.
    struct InitialCursor {
        let surfaceIndex: Int32

        init?(targetCount: Int32) {
            guard (5...16).contains(targetCount) else { return nil }
            // 0x509c3f reserves one target. 0x515082 selects the slot four below it.
            surfaceIndex = targetCount - 5
        }

        func encoded() -> Data {
            var data = SaveLegacyScenePair.title03ImageConstructorFixedRecordCandidate()
            func store(_ value: Int32, at offsets: [Int]) {
                withUnsafeBytes(of: value.littleEndian) { bytes in
                    for offset in offsets {
                        data.replaceSubrange(offset..<(offset + 4), with: bytes)
                    }
                }
            }
            // Cursor-holder overrides follow the shared image constructor.
            store(-1, at: [0x81a])
            store(surfaceIndex, at: [0x81e])
            // This cursor-specific word is not written by the shared TButton constructor.
            store(100, at: [0xc4a])
            data.replaceSubrange(0xe66..<0xe86, with: repeatElement(UInt8(255), count: 32))

            // Empty names, layer payloads, and layer name groups.
            data.append(contentsOf: repeatElement(0, count: 16 * 2 + 32 * 6 + 2 * 32 * 2))
            data.append(contentsOf: repeatElement(1, count: 256))
            for _ in 0..<4 {
                data.append(LegacyV5GeneratorStateCandidate.defaultCameraTGeneratorRecord)
            }
            data.append(contentsOf: [0, 0]) // Empty transition list.
            return data
        }
    }

    /// Construct one bounded scene candidate from the shared TImage/TButton
    /// constructor profile, without the cursor-only surface selector fields.
    /// Runtime layer flags are supplied by the live object and are not guessed.
    static func buttonConstructorSceneTemplateCandidate(layerFlags: [UInt8]) throws ->
        (state: Data, scene: Scene) {
        guard layerFlags.count == 256, layerFlags.allSatisfy({ $0 <= 1 }) else {
            throw ResourceError.rejected("legacy_button_constructor_layer_flags_unavailable")
        }
        var state = title03ImageConstructorFixedRecordCandidate()
        func appendANSI(_ bytes: Data) throws {
            guard let length = UInt16(exactly: bytes.count),
                  state.count <= SaveEnvelope.maxFileBytes - 2 - bytes.count else {
                throw ResourceError.rejected("legacy_button_constructor_scene_size")
            }
            withUnsafeBytes(of: length.littleEndian) { state.append(contentsOf: $0) }
            state.append(bytes)
        }
        func appendImageRecord() throws {
            try appendANSI(Data())
            withUnsafeBytes(of: Int32(0).littleEndian) { state.append(contentsOf: $0) }
        }
        for _ in 0..<16 { try appendANSI(Data()) }
        for _ in 0..<32 { try appendImageRecord() }
        for _ in 0..<64 { try appendANSI(Data()) }
        state.append(contentsOf: layerFlags)
        // A button image with no generator requests uses the empty image-slot
        // records; the defaultCamera TGenerator belongs to the cursor candidate.
        for _ in 0..<4 { state.append(LegacyV5GeneratorStateCandidate.emptyTGeneratorRecord) }
        try appendANSI(Data())
        let scene = try state.withUnsafeBytes { bytes -> Scene in
            var input = LegacyStateCursor(bytes: bytes, offset: 0)
            let scene = try Self.readScene(in: &input)
            guard input.remaining == 0 else {
                throw ResourceError.rejected("legacy_button_constructor_scene_reader_tail")
            }
            return scene
        }
        return (state, scene)
    }

    /// FUN_00514e94 clears the 0x12a8 scene block then applies these default
    /// writes. The TButton path reaches the same initializer through FUN_00510cfc
    /// and again through FUN_0051ad94. The cursor-only surface index is excluded.
    private static func title03ImageConstructorFixedRecordCandidate() -> Data {
        var data = Data(repeating: 0, count: 0x12a8)
        func store(_ value: Int32, at offsets: [Int]) {
            withUnsafeBytes(of: value.littleEndian) { bytes in
                for offset in offsets {
                    data.replaceSubrange(offset..<(offset + 4), with: bytes)
                }
            }
        }
        store(title03NativeConstructorVolumeCandidate, at: [2])
        store(-10_000, at: [0x932, 0x936])
        store(255, at: [0x816, 0x96a, 0x96e, 0xa93, 0xa97])
        store(0x00ff_ffff, at: [0xe8a, 0xe8e, 0xe92])
        store(100, at: [0xc30, 0xc3d, 0xc4e, 0xc52, 0xc56,
                        0xc5a, 0xc5e, 0xc62, 0xee6, 0xeea, 0xeee])
        store(2, at: [0xc46])
        data[0x97a] = 1
        data[0xe45] = 1
        data[0xdf2] = 1
        data[0xdf3] = 6
        return data
    }

    struct ImageRecord: Encodable {
        let name: SaveReaderCursor.Reference
        let payload: SaveReaderCursor.Reference
    }

    struct Placement: Encodable {
        let current: [Int32]
        let start: [Int32]
        let target: [Int32]
        let remainingTicks: Int32
        let duration: Int32
    }

    struct Opacity: Encodable {
        let current: Int32
        let start: Int32
        let target: Int32
        let remainingTicks: Int32
        let duration: Int32
    }

    struct Scene: Encodable {
        let drawGate: UInt8
        let enableFlag: UInt8
        let opacity: Opacity
        let placement: Placement
        let inlineInputs: [SaveReaderCursor.Reference]
        let fixedRecord: SaveReaderCursor.Reference
        let names: [SaveReaderCursor.Reference]
        let capturedImages: [ImageRecord?]
        let layerImages: [ImageRecord]
        let layerNameGroups: [[SaveReaderCursor.Reference]]
        let layerFlags: SaveReaderCursor.Reference
        let transitionRecords: [SaveReaderCursor.Reference]
        let transitionList: SaveReaderCursor.Reference
        let listedTransitionRecords: [SaveReaderCursor.Reference]
        let nextDecodedOffset: Int
    }

    let scenes: [Scene]
    package let nextDecodedOffset: Int

    package init(state: Data, after audioBanks: SaveLegacyAudioBank) throws {
        try self.init(state: state, offset: audioBanks.nextDecodedOffset)
    }

    package init(state: Data, offset start: Int) throws {
        guard (0...state.count).contains(start), state.count <= SaveEnvelope.maxFileBytes else {
            throw ResourceError.rejected("legacy_scene_pair_bounds")
        }
        (scenes, nextDecodedOffset) = try state.withUnsafeBytes { bytes in
            var input = LegacyStateCursor(bytes: bytes, offset: start)
            let scenes = try (0..<2).map { _ in try Self.readScene(in: &input) }
            return (scenes, input.offset)
        }
    }

    func replacingInitialCursors(in state: Data, with cursor: InitialCursor) throws -> Data {
        let start = scenes[0].fixedRecord.decodedOffset
        let end = nextDecodedOffset
        let record = cursor.encoded()
        guard (0...state.count).contains(start), (start...state.count).contains(end),
              record.count * 2 <= SaveEnvelope.maxFileBytes - (state.count - (end - start)) else {
            throw ResourceError.rejected("legacy_cursor_replacement_bounds")
        }
        var result = Data(state.prefix(start))
        result.append(record)
        result.append(record)
        result.append(state.suffix(from: end))
        return result
    }

    func matchesInitialCursors(in state: Data, cursor: InitialCursor) -> Bool {
        let record = cursor.encoded()
        return scenes.allSatisfy { scene in
            let start = scene.fixedRecord.decodedOffset
            let end = scene.nextDecodedOffset
            return (0...state.count).contains(start) && (start...state.count).contains(end) &&
                state[start..<end].elementsEqual(record)
        }
    }

    static func readScene(in input: inout LegacyStateCursor) throws -> Scene {
        let fixed = try input.reference(length: 0x12a8)
        let start = fixed.decodedOffset
        // 0x512687 writes these two versions. The reader branches on each.
        guard input.bytes[start + 0xdf2] == 1, input.bytes[start + 0xdf3] == 6 else {
            throw ResourceError.rejected("unsupported_legacy_scene_record_version")
        }
        // 0x512d64 writes three consecutive signed words for each placement state.
        func word(at offset: Int) -> Int32 {
            Int32(littleEndian: input.bytes.loadUnaligned(fromByteOffset: start + offset, as: Int32.self))
        }
        func placementWords(at offset: Int) -> [Int32] {
            (0..<3).map { word(at: offset + 4 * $0) }
        }
        let placement = Placement(current: placementWords(at: 0x80a), start: placementWords(at: 0x94a),
                                  target: placementWords(at: 0x956), remainingTicks: word(at: 0x962),
                                  duration: word(at: 0x966))
        // 0x510fac samples the saved opacity endpoints into the draw value at +0x816.
        let opacity = Opacity(current: word(at: 0x816), start: word(at: 0x96a), target: word(at: 0x96e),
                              remainingTicks: word(at: 0x972), duration: word(at: 0x976))
        // The scene loader passes these eight ShortString[127] fields to 0x513ce0.
        let inputOffsets = [0x822, 0x8a2, 0xaa8, 0xb28, 0xba8, 0xc72, 0xcf2, 0xd72]
        let inlineInputs = try inputOffsets.map { offset in
            let length = Int(input.bytes[start + offset])
            guard length <= 127 else { throw ResourceError.rejected("legacy_scene_inline_input_length") }
            var field = LegacyStateCursor(bytes: input.bytes, offset: start + offset + 1)
            return try field.reference(length: length)
        }
        let names = try (0..<16).map { _ in try input.ansiString() }
        let capturedImages: [ImageRecord?] = try (0..<8).map { slot in
            guard input.bytes[start + 0xc28 + slot] == 1 else { return nil }
            return try imageRecord(in: &input)
        }
        let layerImages = try (0..<32).map { _ in try imageRecord(in: &input) }
        let layerNameGroups = try (0..<2).map { _ in
            try (0..<32).map { _ in try input.ansiString() }
        }
        let layerFlags = try input.reference(length: 256)
        let transitions = try (0..<4).map { _ in try transitionRecord(in: &input) }
        let list = try input.ansiString()
        let count = transitionCount(in: input.bytes[list.decodedOffset..<(list.decodedOffset + list.length)])
        guard count <= input.remaining / 48 else { throw ResourceError.rejected("legacy_scene_list_bounds") }
        let listedTransitions = try (0..<count).map { _ in try transitionRecord(in: &input) }
        return .init(drawGate: input.bytes[start], enableFlag: input.bytes[start + 1], opacity: opacity,
                     placement: placement, inlineInputs: inlineInputs, fixedRecord: fixed, names: names, capturedImages: capturedImages, layerImages: layerImages,
                     layerNameGroups: layerNameGroups, layerFlags: layerFlags, transitionRecords: transitions,
                     transitionList: list, listedTransitionRecords: listedTransitions, nextDecodedOffset: input.offset)
    }

    static func imageRecord(in input: inout LegacyStateCursor) throws -> ImageRecord {
        let name = try input.ansiString()
        let length = Int(try input.integer())
        guard length >= 0 else { throw ResourceError.rejected("legacy_scene_image_length") }
        return .init(name: name, payload: try input.reference(length: length))
    }

    static func transitionRecord(in input: inout LegacyStateCursor) throws -> SaveReaderCursor.Reference {
        let record = try input.reference(length: 48)
        let version = Int32(littleEndian: input.bytes.loadUnaligned(fromByteOffset: record.decodedOffset, as: Int32.self))
        guard version == 3 else { throw ResourceError.rejected("unsupported_legacy_scene_transition_version") }
        return record
    }

    static func transitionCount(in descriptor: Slice<UnsafeRawBufferPointer>) -> Int {
        // 0x510a44 splits the descriptor with 0x48431c before creating one object per token.
        var index = descriptor.startIndex
        var count = 0
        var depth = 0
        var quoted = false
        var hasText = false
        var lastWasSeparator = false
        while index < descriptor.endIndex {
            let byte = descriptor[index]
            index += 1
            let pair = ((0x81...0x9f).contains(byte) || byte >= 0xe0) && index < descriptor.endIndex
            lastWasSeparator = byte == 0x5c
            if pair {
                hasText = true
                index += 1
                continue
            }
            if byte == 0x0d, index < descriptor.endIndex, descriptor[index] == 0x0a {
                count += 1
                hasText = false
                index += 1
                continue
            }
            switch byte {
            case 0x09, 0x20: continue
            case 0x22: quoted.toggle()
            case 0x28, 0x5b, 0x7b: depth += 1
            case 0x29, 0x5d, 0x7d: depth -= 1
            case 0x5c where depth == 0 && !quoted:
                count += 1
                hasText = false
                continue
            default: break
            }
            hasText = true
        }
        if hasText { count += 1 }
        if lastWasSeparator { count += 1 }
        return count
    }
}
