import Foundation

extension SaveLegacyScenePair.Scene {
    // 0x51240c and 0x511aac convert the two banks of 16 runtime floats
    // to and from integers at these offsets in the serialized scene.
    private static let buttonExtendedOffsets =
        (0..<16).map { 0xea2 + 4 * $0 } + (0..<16).map { 0xf0a + 4 * $0 }

    static func consumeButtonExtendedValues(_ consume: (Int, Int) -> Void) {
        for offset in buttonExtendedOffsets { consume(offset, 4) }
    }

    func restoredButtonExtendedValues(in state: Data) throws -> [Int: Int32] {
        let fixed = try fixedRecord.verifiedBytes(in: state)
        guard fixed.count == 0x12a8 else {
            throw ResourceError.rejected("legacy_scene_button_extended_record_size")
        }
        var values: [Int: Int32] = [:]
        for (index, offset) in Self.buttonExtendedOffsets.enumerated() {
            let word = fixed.withUnsafeBytes {
                Int32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: Int32.self))
            }
            guard Int32(exactly: Float(word)) == word else {
                throw ResourceError.rejected("legacy_scene_button_extended_value_unrestored")
            }
            if word != 0 { values[index] = word }
        }
        return values
    }

    /// Encode mapped TButton scene, layer, sound-name and user fields. The Swift
    /// model association, resource gate projection, layer JPEG bytes and sound-name
    /// normalization remain inferred. The second string group remains unsupported.
    func replacingSimpleButtonState(in state: Data, image: ScriptStorage.ImageObject,
                                    sourceName: String, soundNames: [String],
                                    layerImages: [(name: String, payload: Data)],
                                    userIntegers: [Int: Int32], userStrings: [Int: String],
                                    extendedValues: [Int: Int32] = [:], currentVisualTick: Int64 = 0) throws -> Data {
        guard extendedValues.allSatisfy({ index, value in
            Self.buttonExtendedOffsets.indices.contains(index) && Int32(exactly: Float(value)) == value
        }) else {
            throw ResourceError.rejected("legacy_scene_button_extended_value_outside_profile")
        }
        guard userIntegers.keys.allSatisfy({ (0..<4).contains($0) }),
              userStrings.keys.allSatisfy({ (0..<4).contains($0) }), soundNames.count == 32,
              layerImages.count == 32,
              layerNameGroups.count == 2, layerNameGroups.allSatisfy({ $0.count == 32 }),
              layerNameGroups.joined().allSatisfy({ $0.length == 0 }) else {
            throw ResourceError.rejected("legacy_scene_button_user_slot_outside_profile")
        }
        let start = fixedRecord.decodedOffset
        var output = try replacingSimpleImageState(in: state, image: image, sourceName: sourceName,
            hasActivePlacementTransition: false, allowButtonVolumeTypeCandidate: true,
            currentVisualTick: currentVisualTick)
        guard output.count >= 0x12a8 else {
            throw ResourceError.rejected("legacy_scene_button_fixed_block_bounds")
        }
        let layerStart = self.layerImages[0].name.decodedOffset - start - 2
        let firstGroupStart = layerNameGroups[0][0].decodedOffset - start - 2
        let secondGroupStart = layerNameGroups[1][0].decodedOffset - start - 2
        guard (0x12a8...output.count).contains(layerStart),
              layerStart <= firstGroupStart,
              firstGroupStart <= secondGroupStart, secondGroupStart <= output.count else {
            throw ResourceError.rejected("legacy_scene_button_variable_group_bounds")
        }
        var layerCursor = layerStart
        for record in self.layerImages {
            guard record.name.decodedOffset - start == layerCursor + 2,
                  record.payload.decodedOffset >= start,
                  record.payload.decodedOffset - start == layerCursor + 2 + record.name.length + 4 else {
                throw ResourceError.rejected("legacy_scene_button_layer_layout")
            }
            layerCursor = record.payload.decodedOffset - start + record.payload.length
        }
        guard layerCursor == firstGroupStart else {
            throw ResourceError.rejected("legacy_scene_button_layer_layout")
        }
        var groupCursor = firstGroupStart
        for reference in layerNameGroups[0] {
            guard reference.decodedOffset - start == groupCursor + 2 else {
                throw ResourceError.rejected("legacy_scene_button_sound_group_layout")
            }
            groupCursor += 2 + reference.length
        }
        guard groupCursor == secondGroupStart else {
            throw ResourceError.rejected("legacy_scene_button_sound_group_layout")
        }
        var rebuilt = Data(output.prefix(layerStart))
        func appendBounded(_ bytes: Data) throws {
            guard rebuilt.count <= SaveEnvelope.maxFileBytes,
                  bytes.count <= SaveEnvelope.maxFileBytes - rebuilt.count else {
                throw ResourceError.rejected("legacy_scene_button_layer_size_limit")
            }
            rebuilt.append(bytes)
        }
        func appendInt32(_ value: Int32) throws {
            guard rebuilt.count <= SaveEnvelope.maxFileBytes - 4 else {
                throw ResourceError.rejected("legacy_scene_button_layer_size_limit")
            }
            withUnsafeBytes(of: value.littleEndian) { rebuilt.append(contentsOf: $0) }
        }
        func appendANSI(_ text: String) throws {
            let bytes = try encodeScriptCP932(text)
            guard !bytes.contains(0), let length = UInt16(exactly: bytes.count),
                  rebuilt.count <= SaveEnvelope.maxFileBytes - 2 - bytes.count else {
                throw ResourceError.rejected("legacy_scene_button_sound_name_bounds")
            }
            withUnsafeBytes(of: length.littleEndian) { rebuilt.append(contentsOf: $0) }
            rebuilt.append(bytes)
        }
        for layer in layerImages {
            guard layer.payload.count <= 16 * 1024 * 1024,
                  let length = Int32(exactly: layer.payload.count) else {
                throw ResourceError.rejected("legacy_scene_button_layer_payload_bounds")
            }
            try appendANSI(layer.name)
            try appendInt32(length)
            try appendBounded(layer.payload)
        }
        for name in soundNames { try appendANSI(name) }
        let suffixLength = output.count - secondGroupStart
        guard suffixLength <= SaveEnvelope.maxFileBytes - rebuilt.count else {
            throw ResourceError.rejected("legacy_scene_button_sound_tail_size_limit")
        }
        rebuilt.append(contentsOf: output[secondGroupStart...])
        output = rebuilt
        func put(_ value: Int32, at offset: Int) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) {
                output.replaceSubrange(offset..<(offset + 4), with: $0)
            }
        }
        for (index, offset) in Self.buttonExtendedOffsets.enumerated() {
            put(extendedValues[index] ?? 0, at: offset)
        }
        // FUN_00555e1c ui=0x6975 writes four dwords at object+0xc7f.
        for index in 0..<4 { put(userIntegers[index] ?? 0, at: 0x97b + index * 4) }
        // us=0x7375 writes four zero-terminated buffers of 0x40 bytes at object+0xc8f.
        for index in 0..<4 {
            let value = userStrings[index] ?? ""
            let bytes = try encodeScriptCP932(value)
            guard bytes.count <= 0x3f, !bytes.contains(0) else {
                throw ResourceError.rejected("legacy_scene_button_user_string_bounds")
            }
            let start = 0x98b + index * 0x40
            output.replaceSubrange(start..<(start + 0x40), with: Data(repeating: 0, count: 0x40))
            output.replaceSubrange(start..<(start + bytes.count), with: bytes)
        }
        return output
    }
}
