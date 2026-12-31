import Foundation

/// TImoGraphicU and TImoSystemKeyU, immediately following the two scene slots.
package struct SaveLegacyGraphicAndKeyState: Encodable {
    private static let graphicsFixedSize = 0x8a1
    private static let defaultTransform: [Int32] = [0, 0, 100, 100, 0]
    private static let timingModes: Set<UInt8> = Set(1...4).union(7...8).union(12...20)

    // The title's fileless fade-in resets its embedded ImageLib and sets mode 2.
    // Its frame callback clamps elapsed time to duration and changes mode 2 to 0.
    static func title03GraphicsRecord(
        storage: ScriptStorage, cursor: SaveLegacyScenePair.InitialCursor, streamCount: Int,
        encodeCapture: () throws -> Data
    ) throws -> Data {
        guard (2...Int(ScriptStorage.streamChannelCount)).contains(streamCount),
              storage.fadeInRule == nil, storage.fadeInAnimation == nil else {
            throw ResourceError.rejected("legacy_graphics_effect_outside_profile")
        }
        var mode: UInt8 = storage.effectCapturePriority == nil ? 0 : 1
        var priority = storage.effectCapturePriority ?? 65_535
        var elapsed: Int32 = 0, duration: Int32 = 0
        if let requestedDuration = storage.fadeInDuration {
            guard storage.fadeInMode == 0, requestedDuration > 0,
                  let start = storage.fadeInStartTick, start <= storage.visualTicks else {
                throw ResourceError.rejected("legacy_graphics_fade_outside_profile")
            }
            duration = requestedDuration
            elapsed = min(duration, Int32(clamping: storage.visualTicks - start))
            priority = storage.fadeInPriority ?? 60_000
            mode = elapsed == duration ? 0 : 2
        }
        let transform = storage.fadeTransform ?? defaultTransform
        guard transform.count == defaultTransform.count else {
            throw ResourceError.rejected("legacy_graphics_transform_outside_profile")
        }
        let timing = storage.fadeTiming ?? (mode: 1, power: 100)
        let timingMode = timingModes.contains(timing.mode) ? timing.mode : 1
        var data = Data(repeating: 0, count: graphicsFixedSize)
        func store(_ value: Int32, at offset: Int) {
            withUnsafeBytes(of: value.littleEndian) { bytes in
                data.replaceSubrange(offset..<(offset + 4), with: bytes)
            }
        }
        // TImoGraphicU writes from instance +0x2c. The two default
        // target indices come from the texture and stream managers.
        store(Int32(bitPattern: storage.effectBackgroundColor ?? 0xff00_0000), at: 0)
        data[0x85] = mode
        store(elapsed, at: 0x86)
        store(duration, at: 0x8a)
        store(Int32(bitPattern: storage.effectFillColor ?? 0), at: 0x8e)
        data[0x97] = storage.effectField5F ?? UInt8(cursor.surfaceIndex)
        data[0x98] = UInt8(streamCount - 2)
        store(priority, at: 0x99)
        store(255, at: 0xa5)
        store(2, at: 0xa9)
        store(3, at: 0xad)
        data[0xb2] = timingMode
        data[0xb3] = UInt8(min(200, max(0, timing.power)))
        store(transform[0], at: 0xb4)
        store(transform[1], at: 0xb8)
        store(max(50, transform[2]), at: 0xbc)
        store(max(50, transform[3]), at: 0xc0)
        store(transform[4], at: 0xc4)

        // 0x5282e7 tests the live mode and capture validity. A completed
        // fade keeps its clock fields, and its retained bitmap is omitted.
        let needsCapture = mode != 0 && storage.effectCapturePriority != nil
        if needsCapture { data[0x9d] = 1 }
        data.append(cursor.encoded())
        if needsCapture {
            let payload = try encodeCapture()
            guard (1...8 * 1024 * 1024).contains(payload.count),
                  InventoryScanner.signature(payload) == "JPEG" else {
                throw ResourceError.rejected("legacy_graphics_capture_payload_invalid")
            }
            let name = Data("Capture.jpg".utf8)
            withUnsafeBytes(of: UInt16(name.count).littleEndian) { data.append(contentsOf: $0) }
            data.append(name)
            withUnsafeBytes(of: Int32(payload.count).littleEndian) { data.append(contentsOf: $0) }
            data.append(payload)
        }
        return data
    }

    struct Graphics: Encodable {
        let fixedRecord: SaveReaderCursor.Reference
        let version: Int32
        let mode: UInt8
        let scene: SaveLegacyScenePair.Scene
        let captures: [SaveLegacyScenePair.ImageRecord?]
    }

    struct KeyBinding: Encodable {
        let key: Int32
        let strings: [SaveReaderCursor.Reference]
    }

    struct Gesture: Encodable {
        let name: SaveReaderCursor.Reference
        let integerFields: [Int32]
    }

    struct SystemKeys: Encodable {
        let offset: Int
        let version: Int32
        let rawFlag: UInt8
        let bindings: [KeyBinding]
        let rawGestureState: Int32?
        let gestures: [Gesture]
    }

    let graphics: Graphics
    let systemKeys: SystemKeys
    package let nextDecodedOffset: Int

    package init(state: Data, after scenePair: SaveLegacyScenePair) throws {
        let start = scenePair.nextDecodedOffset
        guard (0...state.count).contains(start), state.count <= SaveEnvelope.maxFileBytes else {
            throw ResourceError.rejected("legacy_graphic_key_state_bounds")
        }
        (graphics, systemKeys, nextDecodedOffset) = try state.withUnsafeBytes { bytes in
            var input = LegacyStateCursor(bytes: bytes, offset: start)
            let graphics = try Self.readGraphics(in: &input)
            let keys = try Self.readSystemKeys(in: &input)
            return (graphics, keys, input.offset)
        }
    }

    func graphicsBytes(in state: Data) throws -> Data {
        let start = graphics.fixedRecord.decodedOffset
        guard (0...state.count).contains(start), (start...state.count).contains(systemKeys.offset) else {
            throw ResourceError.rejected("legacy_graphics_record_bounds")
        }
        return state.subdata(in: start..<systemKeys.offset)
    }

    func systemKeyBytes(in state: Data) throws -> Data {
        let start = systemKeys.offset
        guard (0...state.count).contains(start), (start...state.count).contains(nextDecodedOffset) else {
            throw ResourceError.rejected("legacy_system_key_record_bounds")
        }
        return state.subdata(in: start..<nextDecodedOffset)
    }

    static func title03SystemKeyRecord(storage: ScriptStorage) throws -> Data? {
        guard let order = storage.title03SystemKeyOrder else { return nil }
        guard order.count == storage.systemKeyBindings.count, order.count <= 512,
              Set(order) == Set(storage.systemKeyBindings.keys) else {
            throw ResourceError.rejected("legacy_system_key_registration_order")
        }
        var data = Data()
        func word(_ value: Int32) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        word(0x145873)
        word(1)
        data.append(1) // 0x539e04 stores a locked key table in the slot.
        word(Int32(order.count))
        for key in order {
            guard let binding = storage.systemKeyBindings[key] else {
                throw ResourceError.rejected("legacy_system_key_binding_missing")
            }
            word(key)
            for field in [binding.name, binding.target ?? "", binding.legacyNumericText, binding.legacyExtraText] {
                let bytes = try encodeScriptCP932(field)
                guard bytes.count <= Int(UInt16.max),
                      bytes.count + 2 <= SaveEnvelope.maxFileBytes - data.count else {
                    throw ResourceError.rejected("legacy_system_key_string_size")
                }
                withUnsafeBytes(of: UInt16(bytes.count).littleEndian) { data.append(contentsOf: $0) }
                data.append(bytes)
            }
        }
        // 0x539964 sets the gesture state and clears all 27 records.
        word(12)
        data.append(contentsOf: repeatElement(0, count: 27 * (2 + 3 * 4)))
        return data
    }

    func restoreTitle03SystemKeys(in state: Data, storage: inout ScriptStorage) {
        guard systemKeys.version == 1, systemKeys.rawFlag <= 1, systemKeys.rawGestureState == 12,
              systemKeys.bindings.count <= 512, systemKeys.gestures.count == 27,
              systemKeys.gestures.allSatisfy({
                  $0.name.length == 0 && $0.integerFields == [0, 0, 0]
              }) else { return }
        var bindings: [Int32: ScriptStorage.SystemKeyBinding] = [:]
        var order: [Int32] = []
        for binding in systemKeys.bindings {
            guard bindings[binding.key] == nil, binding.strings.count == 4,
                  let fields = try? binding.strings.map({ try $0.cp932Text(in: state) }) else { return }
            bindings[binding.key] = .init(name: fields[0], target: fields[1].isEmpty ? nil : fields[1],
                                          legacyNumericText: fields[2], legacyExtraText: fields[3])
            order.append(binding.key)
        }
        storage.title03SystemKeyOrder = order
        storage.systemKeyBindings = bindings
        storage.systemKeyEnabled = systemKeys.rawFlag == 0
    }

    func replacingRecords(in state: Data, graphics: Data? = nil, keys: Data? = nil) throws -> Data {
        let oldGraphics = try graphicsBytes(in: state)
        let oldKeys = try systemKeyBytes(in: state)
        let newGraphics = graphics ?? oldGraphics
        let newKeys = keys ?? oldKeys
        guard newGraphics.count + newKeys.count <= SaveEnvelope.maxFileBytes -
                (state.count - oldGraphics.count - oldKeys.count) else {
            throw ResourceError.rejected("legacy_graphics_and_keys_replacement_size_limit")
        }
        var result = Data(state.prefix(self.graphics.fixedRecord.decodedOffset))
        result.append(newGraphics)
        result.append(newKeys)
        result.append(state.suffix(from: nextDecodedOffset))
        return result
    }

    func restoreSettledTitle03Graphics(in state: Data, streamCount: Int,
                                       storage: inout ScriptStorage) throws {
        guard graphics.version == 3, graphics.mode == 0, graphics.captures.allSatisfy({ $0 == nil }),
              let cursor = storage.title03InitialCursor,
              (2...Int(ScriptStorage.streamChannelCount)).contains(streamCount) else { return }
        let fixed = try graphics.fixedRecord.verifiedBytes(in: state)
        func word(at offset: Int) -> Int32 {
            fixed.withUnsafeBytes {
                Int32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: Int32.self))
            }
        }
        let elapsed = word(at: 0x86), duration = word(at: 0x8a)
        let fill = UInt32(bitPattern: word(at: 0x8e))
        let priority = word(at: 0x99)
        guard elapsed == duration, duration >= 0, fill == 0 || fill == 0xff00_0000,
              duration > 0 || (fill == 0 && priority == 65_535) else { return }
        var candidate = storage
        candidate.effectBackgroundColor = UInt32(bitPattern: word(at: 0))
        candidate.effectField5F = fixed[0x97]
        candidate.fadeTiming = (fixed[0xb2], Int32(fixed[0xb3]))
        candidate.fadeTransform = (0..<5).map { word(at: 0xb4 + $0 * 4) }
        if duration > 0 {
            candidate.fadeInMode = 0
            candidate.fadeInDuration = duration
            candidate.fadeInStartTick = candidate.visualTicks - Int64(duration)
            candidate.fadeInPriority = priority
            if fill != 0 {
                candidate.effectFillColor = fill
                candidate.effectCapturePriority = priority
            }
        }
        let expected = try Self.title03GraphicsRecord(storage: candidate, cursor: cursor,
            streamCount: streamCount) { throw ResourceError.rejected("legacy_graphics_unexpected_capture") }
        guard try expected == graphicsBytes(in: state) else { return }
        candidate.title03GraphicsKnown = true
        storage = candidate
    }

    private static func readGraphics(in input: inout LegacyStateCursor) throws -> Graphics {
        let fixed = try input.reference(length: graphicsFixedSize)
        let start = fixed.decodedOffset
        // The fixed record begins at object +0x2c. Its version is at object +0xd9.
        let version = Int32(littleEndian: input.bytes.loadUnaligned(fromByteOffset: start + 0xad, as: Int32.self))
        guard (0...3).contains(version) else { throw ResourceError.rejected("unsupported_legacy_graphics_version") }
        let scene = try SaveLegacyScenePair.readScene(in: &input)
        // 0x527ea4 tests capture flags at object +0xc9 plus the selected index (0 or 2).
        let captures: [SaveLegacyScenePair.ImageRecord?] = try [0, 2].map { index in
            guard (index == 0 || version >= 2), input.bytes[start + 0x9d + index] != 0 else { return nil }
            return try SaveLegacyScenePair.imageRecord(in: &input)
        }
        return .init(fixedRecord: fixed, version: version, mode: input.bytes[start + 0x85],
                     scene: scene, captures: captures)
    }

    private static func readSystemKeys(in input: inout LegacyStateCursor) throws -> SystemKeys {
        let start = input.offset
        let version: Int32
        if try input.integer() == 0x145873 {
            version = try input.integer()
            guard version == 1 else { throw ResourceError.rejected("unsupported_legacy_system_keys_version") }
        } else {
            // The reader at 0x5399f6 rewinds the signature probe for an unversioned record.
            input.offset = start
            version = 0
        }
        let flag = input.bytes[try input.take(1)]
        let count = Int(try input.integer())
        guard (0...65_535).contains(count), count <= input.remaining / 12 else {
            throw ResourceError.rejected("legacy_system_key_count_bounds")
        }
        let bindings = try (0..<count).map { _ in
            let key = try input.integer()
            let strings = try (0..<4).map { _ in try input.ansiString() }
            return KeyBinding(key: key, strings: strings)
        }
        let rawGestureState = version == 1 ? try input.integer() : nil
        let gestureCount = version == 1 ? 27 : 0
        let gestures = try (0..<gestureCount).map { _ in
            let name = try input.ansiString()
            let fields = try (0..<3).map { _ in try input.integer() }
            return Gesture(name: name, integerFields: fields)
        }
        return .init(offset: start, version: version, rawFlag: flag, bindings: bindings,
                     rawGestureState: rawGestureState, gestures: gestures)
    }
}
