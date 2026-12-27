import Foundation
import CoreGraphics
import ImageIO

extension SaveVisualObjectEncoder {
    private static func defaultButtonClassRecord() -> Data {
        var data = Data(repeating: 0, count: 189)
        append(Int32(11), at: 0, to: &data)
        // Constructor fields established by 0x67bd2c. These are the class
        // record words; per-object rectangle and text values are overlaid later.
        let words: [(Int, Int32)] = [
            (0x04, 0), (0x08, 0), (0x1c, 0), (0x20, 0), (0x24, 0), (0x28, 0),
            (0x34, 0x20), (0x38, 0x20), (0x3c, 0x20), (0x40, 0x20),
            (0x44, 0), (0x48, -1), (0x4c, -1), (0x50, 12), (0x54, 12),
            (0x58, -1), (0x5c, -1), (0x60, 7), (0x64, 0), (0x68, 0), (0x6c, 0),
            (0x70, -8), (0x74, 0), (0x78, 0), (0x84, 0), (0x88, -1),
            (0x8c, 1), (0x90, 0), (0x94, 0), (0x9d, 0)
        ]
        for (offset, value) in words { append(value, at: offset, to: &data) }
        return data
    }

    static func encodeButtonObjectPayload(handle: UInt64, storage: ScriptStorage,
                                          repository: ScriptRepository?,
                                          jpegEncoder: (@Sendable (Data) throws -> Data)? = nil, jpegCache: SaveVisualJPEGCache? = nil,
                                          identityChecks: SaveVisualResourceChecks? = nil) throws -> Data {
        guard storage.buttons.contains(handle),
              let baseWord = storage.savedObjectBaseWords[handle] else {
            throw ResourceError.rejected("save_button_object_identity_unavailable")
        }
        guard !storage.unknownSavedButtonLocks.contains(handle),
              !storage.unknownSavedButtonChecks.contains(handle),
              !storage.buttonMI.contains(handle),
              !storage.buttonActionSelectionUnknown.contains(handle) else {
            throw ResourceError.rejected("save_button_class_state_unmapped")
        }
        guard (storage.buttonSelectedMembers[handle] == nil) == (storage.buttonMotionStartTicks[handle] == nil) else {
            throw ResourceError.rejected("save_button_action_identity_unavailable")
        }
        let resource = storage.buttonResources[handle]
        let resourceName = storage.buttonResourceNames[handle]
        let serializedName = try serializedResourceName(resourceName,
            location: resource, repository: repository, checks: identityChecks)
        guard (resource == nil) == (resourceName == nil) else {
            throw ResourceError.rejected("save_button_resource_identity_unavailable")
        }
        if let resource {
            guard let repository else { throw ResourceError.rejected("save_button_resource_repository_unavailable") }
            let bytes = try repository.directory.read(resource.sourceFile, limit: 32 * 1024 * 1024)
            guard bytes.sha256Hex == resource.sourceSHA256,
                  resource.byteOffset >= 0, resource.byteOffset <= bytes.count,
                  resource.byteLength <= bytes.count - resource.byteOffset else {
                throw ResourceError.rejected("save_button_resource_identity_mismatch")
            }
            let start = bytes.startIndex + resource.byteOffset
            let content = Data(bytes[start..<(start + resource.byteLength)])
            guard content.sha256Hex == resource.rangeSHA256 else {
                throw ResourceError.rejected("save_button_resource_range_mismatch")
            }
            let extended = content.starts(with: Data("abmp12".utf8))
            guard extended == storage.buttonHasExtendedContainerMetadata.contains(handle) else {
                throw ResourceError.rejected("save_button_extended_resource_identity_unmapped")
            }
            if storage.enabledButtons.contains(handle) &&
                (extended || storage.buttonResourceMemberCounts[handle, default: 0] > 1) {
                guard storage.buttonSelectedMembers[handle] != nil,
                      storage.buttonSavedLayerTimeSnapshots[handle]?.visualTick == storage.visualTicks,
                      storage.buttonLayerAuxiliaryFlags[handle]?.count == 256 else {
                    let source = resource.sourceSHA256.prefix(12)
                    let member = storage.buttonSelectedMembers[handle].map(String.init) ?? "none"
                    let snapshot = storage.buttonSavedLayerTimeSnapshots[handle]
                    throw ResourceError.rejected(
                        "save_button_active_background_clock_unmapped:source=\(source):member=\(member):extended=\(extended ? 1 : 0):flags=\(storage.buttonLayerAuxiliaryFlags[handle]?.count ?? 0):start=\(storage.buttonMotionStartTicks[handle] ?? -1):snapshot=\(snapshot.map { String($0.visualTick) } ?? "none"):visual=\(storage.visualTicks)")
                }
            }
        }

        let imageNames = storage.buttonImageNames[handle] ?? [:]
        let imageLocations = storage.buttonImages[handle] ?? [:]
        guard Set(imageNames.keys) == Set(imageLocations.keys),
              imageNames.keys.allSatisfy({ (0..<33).contains($0) }) else {
            throw ResourceError.rejected("save_button_texture_name_mapping_incomplete")
        }
        let textureSlots = try (0..<33).map { index -> TextureSlot in
            guard let name = imageNames[Int32(index)] else { return .init(name: "", jpeg: nil) }
            guard let location = imageLocations[Int32(index)] else {
                throw ResourceError.rejected("save_button_texture_payload_unavailable")
            }
            let source = try Self.readTexture(location, storage: storage, repository: repository)
            return .init(name: Self.nativeJPEGName(name), jpeg: try Self.jpegRepresentation(source, fallback: jpegEncoder, cache: jpegCache))
        }
        let buttonSounds = storage.buttonSounds[handle] ?? [:]
        let buttonSoundNames = storage.buttonSoundNames[handle] ?? [:]
        guard Set(buttonSounds.keys) == Set(buttonSoundNames.keys),
              buttonSoundNames.keys.allSatisfy({ (0..<32).contains($0) }) else {
            throw ResourceError.rejected("save_button_sound_name_mapping_incomplete")
        }
        let soundSlots = try (0..<32).map { index -> String in
            let slot = Int32(index)
            guard let name = buttonSoundNames[slot] else { return "" }
            guard let location = buttonSounds[slot] else {
                throw ResourceError.rejected("save_button_sound_resource_unavailable")
            }
            return try serializedResourceName(name, location: location, repository: repository, checks: identityChecks)
        }

        let integers = storage.buttonUserIntegers[handle] ?? [:]
        let userStrings = storage.buttonUserStrings[handle] ?? [:]
        guard integers.keys.allSatisfy({ (0..<8).contains($0) }),
              userStrings.keys.allSatisfy({ (0..<8).contains($0) }) else {
            throw ResourceError.rejected("save_button_user_field_index_outside_profile")
        }

        var imageFixed = defaultImageFixedRecord()
        func storeImage(_ value: Int32, at offsets: [Int]) {
            for offset in offsets { Self.append(value, at: offset, to: &imageFixed) }
        }
        let placement = storage.buttonPlacement[handle] ?? [0, 0, 0]
        guard placement.count == 3 else { throw ResourceError.rejected("save_button_placement_shape") }
        storeImage(placement[0], at: [0x8fd, 0x909, 0x915])
        storeImage(placement[1], at: [0x901, 0x90d, 0x919])
        storeImage(placement[2], at: [0x905, 0x911, 0x91d])
        if let sp = storage.buttonSP[handle] {
            guard sp.count == 2 else { throw ResourceError.rejected("save_button_sp_shape") }
            storeImage(sp[0], at: [0x8c5])
            storeImage(sp[1], at: [0x8c9])
        }
        let scale: [Int32]
        if let savedScale = storage.savedButtonPlacementScale[handle] {
            scale = [savedScale.x, savedScale.y]
        } else {
            scale = [100, 100]
        }
        guard scale.count == 2 else { throw ResourceError.rejected("save_button_scale_shape") }
        storeImage(scale[0], at: [0x951, 0x955, 0x959])
        storeImage(scale[1], at: [0x95d, 0x961, 0x965])
        storeImage(storage.buttonVolumeType[handle] ?? 2, at: [0x8b0])
        storeImage(storage.buttonTabOrder[handle] ?? 0, at: [0x8cd])
        storeImage(storage.buttonInputMasks[handle] ?? 0xff, at: [0x8bd])
        storeImage(storage.buttonOutputMasks[handle] ?? 0xff, at: [0x8c1])
        if let motion = storage.buttonMotion[handle] {
            imageFixed[0x9fd] = motion.mode
            storeImage(motion.strength, at: [0x9f1])
        }
        storeImage(storage.buttonSelectedMembers[handle] ?? 0, at: [0x80c])
        storeImage(0, at: [0x814])
        storeImage(100, at: [0x8ac])
        if let startTick = storage.buttonMotionStartTicks[handle] {
            let elapsed = max(0, storage.visualTicks - startTick)
            guard let elapsedTicks = Int32(exactly: elapsed) else {
                throw ResourceError.rejected("save_button_action_elapsed_unavailable")
            }
            storeImage(elapsedTicks, at: [0x894])
            storeImage(0, at: [0x810])
        }
        if let snapshot = storage.buttonSavedLayerTimeSnapshots[handle] {
            guard snapshot.visualTick == storage.visualTicks,
                  snapshot.times.count == 256, snapshot.auxiliary.count == 256 else {
                throw ResourceError.rejected("save_button_layer_clock_snapshot_mismatch")
            }
            for (index, word) in try SaveLayerClockWords.savedWords(fromRuntimeFloatBitPatterns: snapshot.times).enumerated() {
                Self.append(word, at: 4 + index * 4, to: &imageFixed)
            }
            for (index, word) in try SaveLayerClockWords.savedWords(fromRuntimeFloatBitPatterns: snapshot.auxiliary).enumerated() {
                Self.append(word, at: 0x404 + index * 4, to: &imageFixed)
            }
        }
        imageFixed[0x9f9] = (resource != nil || !imageLocations.isEmpty) ? 1 : 0
        imageFixed[0x9fa] = storage.enabledButtons.contains(handle) ? 1 : 0

        let retainedOpaqueText = storage.savedButtonTextOpaque[handle]
        let opaqueText = retainedOpaqueText != nil && !storage.dirtySavedButtonText.contains(handle)
            ? retainedOpaqueText : nil
        if storage.unknownSavedButtonText.contains(handle) {
            guard !storage.enabledButtons.contains(handle),
                  let opaqueText, opaqueText.fixedRecord.count == 189, opaqueText.strings.count == 5 else {
                throw ResourceError.rejected("saved_button_text_unverified")
            }
        }
        var buttonRecord = opaqueText?.fixedRecord ?? defaultButtonClassRecord()
        let rectangle = storage.buttonTextBounds[handle] ?? storage.drawableRectangles[handle] ?? [0, 0, 0, 0]
        guard rectangle.count == 4, rectangle[2] >= rectangle[0], rectangle[3] >= rectangle[1] else {
            throw ResourceError.rejected("save_button_rectangle_outside_profile")
        }
        if opaqueText == nil {
            for (index, value) in rectangle.enumerated() { Self.append(value, at: 12 + index * 4, to: &buttonRecord) }
        }

        var strings = opaqueText?.strings ?? Array(repeating: "", count: 5)
        if opaqueText == nil, let text = storage.buttonText[handle] {
            guard let candidate = text.primaryTextWriteCandidate() else {
                throw ResourceError.rejected("save_button_text_state_unmapped")
            }
            guard !storage.enabledButtons.contains(handle) || candidate.pending.isEmpty else {
                throw ResourceError.rejected("save_enabled_button_pending_text_unmapped")
            }
            strings = [candidate.displayed, candidate.pending, text.prohibitedLineStart,
                       text.prohibitedLineEnd, text.ignoredReturnWords]
            guard let cursor = Int32(exactly: candidate.displayed.utf16.count) else {
                throw ResourceError.rejected("save_button_text_cursor_outside_profile")
            }
            Self.append(cursor, at: 0x44, to: &buttonRecord)
            let margins = text.textMargins ?? [0, 0]
            guard margins.count == 2 else { throw ResourceError.rejected("save_button_text_margins_shape") }
            Self.append(margins[0], at: 0x90, to: &buttonRecord)
            Self.append(margins[1], at: 0x94, to: &buttonRecord)
            Self.append(text.kinsokuWordLength ?? 1, at: 0x8c, to: &buttonRecord)
            if let spacing = text.returnSpacing {
                Self.append(spacing.0, at: 0x84, to: &buttonRecord)
                Self.append(spacing.1, at: 0x9d, to: &buttonRecord)
            }
            buttonRecord[0x9a] = text.asEnabled ? 1 : 0
            buttonRecord[0x9b] = text.apEnabled ? 1 : 0
        }
        var tail = Data(repeating: 0, count: 42)
        Self.append(Int32(10), at: 0, to: &tail)
        tail[8] = storage.buttonCheckVisual[handle, default: 0]
        tail[9] = storage.buttonLocks[handle, default: 0]
        let library = try encodeImageLibrary(fixedRecord: imageFixed, sourceName: serializedName,
            textureSlots: textureSlots, soundNames: soundSlots,
            auxiliaryNames: Array(repeating: "", count: 32),
            auxiliaryBytes: Data(storage.buttonLayerAuxiliaryFlags[handle] ?? Array(repeating: 1, count: 256)),
            generatorRecords: Array(repeating: defaultGeneratorRecord(), count: 4), generatorGroup: "",
            userIntegers: (0..<8).map { integers[$0] ?? 0 },
            userStrings: (0..<8).map { userStrings[$0] ?? "" }, finalString: storage.visualAnchorNames[handle] ?? "")
        return try encodeButtonObjectPayload(baseRecordWord: baseWord, imageLibrary: library,
            fixedRecord: buttonRecord, strings: strings, buttonTail: tail, v12TextTail: opaqueText?.v12Tail)
    }
}
