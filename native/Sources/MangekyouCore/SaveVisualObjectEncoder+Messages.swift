import Foundation
import CoreGraphics
import ImageIO

extension SaveVisualObjectEncoder {
    static func encodeMessageObjectPayload(handle: UInt64, storage: ScriptStorage,
                                           repository: ScriptRepository?,
                                           jpegEncoder: (@Sendable (Data) throws -> Data)? = nil) throws -> Data {
        guard let message = storage.messages[handle],
              let baseWord = storage.savedObjectBaseWords[handle] else {
            throw ResourceError.rejected("save_message_object_identity_unavailable")
        }
        guard message.generatorFilterRequests.allSatisfy(\.isEmpty),
              storage.buttonUserIntegers[handle]?.isEmpty != false,
              storage.buttonSoundNames[handle]?.isEmpty != false,
              storage.buttonSounds[handle]?.isEmpty != false else {
            throw ResourceError.rejected("save_message_shared_library_state_unmapped")
        }
        guard (message.background == nil) == (message.backgroundName == nil) else {
            throw ResourceError.rejected("save_message_background_identity_unavailable")
        }
        if (message.backgroundSelectedMember == nil) != (message.backgroundMotionStartTick == nil) {
            throw ResourceError.rejected("save_message_background_motion_identity_unavailable")
        }
        if let snapshot = message.backgroundSavedLayerTimeSnapshot {
            guard snapshot.visualTick == storage.visualTicks,
                  snapshot.times.count == 256, snapshot.auxiliary.count == 256 else {
                let source = message.background?.sourceSHA256.prefix(12) ?? "unbound"
                let member = message.backgroundSelectedMember.map(String.init) ?? "none"
                throw ResourceError.rejected(
                    "save_message_background_clock_snapshot_mismatch:source=\(source):member=\(member):extended=\(message.backgroundHasExtendedContainerMetadata ? 1 : 0):flags=\(message.backgroundLayerAuxiliaryFlags?.count ?? 0):animation_speed=\(message.backgroundAnimationSpeed):playback_speed=\(message.backgroundPlaybackSpeed):start=\(message.backgroundMotionStartTick ?? -1):snapshot=\(snapshot.visualTick):visual=\(storage.visualTicks):times=\(snapshot.times.count):aux=\(snapshot.auxiliary.count)")
            }
        }
        guard !message.backgroundHasExtendedContainerMetadata ||
                message.backgroundLayerAuxiliaryFlags?.count == 256 else {
            let source = message.background?.sourceSHA256.prefix(12) ?? "unbound"
            let offset = message.background?.byteOffset ?? -1
            let member = message.backgroundSelectedMember.map(String.init) ?? "none"
            throw ResourceError.rejected(
                "save_message_extended_background_flags_unmapped:source=\(source):offset=\(offset):members=\(message.backgroundMemberCount):member=\(member):flags=\(message.backgroundLayerAuxiliaryFlags?.count ?? 0)")
        }
        if message.enabled, message.backgroundSelectedMember != nil {
            guard message.backgroundSavedLayerTimeSnapshot?.visualTick == storage.visualTicks else {
                let source = message.background?.sourceSHA256.prefix(12) ?? "unbound"
                let member = message.backgroundSelectedMember.map(String.init) ?? "none"
                let snapshot = message.backgroundSavedLayerTimeSnapshot
                throw ResourceError.rejected(
                    "save_message_active_background_clock_unmapped:source=\(source):members=\(message.backgroundMemberCount):extended=\(message.backgroundHasExtendedContainerMetadata ? 1 : 0):enabled=\(message.enabled ? 1 : 0):member=\(member):snapshot=\(snapshot.map { String($0.visualTick) } ?? "none"):times=\(snapshot?.times.count ?? 0):aux=\(snapshot?.auxiliary.count ?? 0):visual=\(storage.visualTicks)")
            }
        }

        let placement = message.placement ?? [0, 0, 0]
        let transform = message.transform ?? .init(depth: 0, scale: [100, 100, 100], rotation: [0, 0, 0], loop: 0)
        guard placement.count == 3, transform.scale.count == 3, transform.rotation.count == 3,
              transform.depth == 0, transform.rotation == [0, 0, 0], transform.loop == 0,
              (0..<3).allSatisfy({ (-16_777_216...16_777_216).contains(placement[$0]) &&
                  (-16_777_216...16_777_216).contains(transform.scale[$0]) }) else {
            throw ResourceError.rejected("save_message_transform_outside_profile")
        }
        guard let text = message.primaryTextWriteCandidate(),
              let rectangle = message.textBounds, rectangle.count == 4,
              rectangle[2] >= rectangle[0], rectangle[3] >= rectangle[1],
              let cursor = Int32(exactly: text.displayed.utf16.count) else {
            throw ResourceError.rejected("save_message_text_state_unmapped")
        }
        let margins = message.textMargins ?? [0, 0]
        guard margins.count == 2 else { throw ResourceError.rejected("save_message_text_margins_shape") }
        let kinsoku = message.effectiveKinsokuWordLength ?? 0

        var imageFixed = defaultImageFixedRecord()
        func storeImage(_ value: Int32, at offsets: [Int]) {
            for offset in offsets { Self.append(value, at: offset, to: &imageFixed) }
        }
        storeImage(placement[0], at: [0x8fd, 0x909, 0x915])
        storeImage(placement[1], at: [0x901, 0x90d, 0x919])
        storeImage(placement[2], at: [0x905, 0x911, 0x91d])
        storeImage(transform.scale[0], at: [0x951, 0x955, 0x959])
        storeImage(transform.scale[1], at: [0x95d, 0x961, 0x965])
        storeImage(transform.scale[2], at: [0x969, 0x96d, 0x971])
        storeImage(message.volumeType ?? 2, at: [0x8b0])
        storeImage(message.inputMask ?? 0xff, at: [0x8bd])
        storeImage(message.outputMask ?? 0xff, at: [0x8c1])
        storeImage(message.drawChannel ?? 0, at: [0x8a0])
        guard message.backgroundPlaybackSpeed == 100 else {
            throw ResourceError.rejected("save_message_playback_speed_outside_profile")
        }
        storeImage(message.backgroundAnimationSpeed, at: [0x814])
        storeImage(message.backgroundPlaybackSpeed, at: [0x8ac])
        storeImage(message.alignment?.0 ?? 0, at: [0x8f1])
        storeImage(message.alignment?.1 ?? 0, at: [0x8f5])
        // The Snow window may already have *Enable selected while the
        // message itself is hidden at the y11-01 auto-save. Preserve that
        // live action separately from +9fa, which still gates visibility.
        // Never reconstruct a selection from an all-zero saved clock.
        let selectedSnowWindow = message.background?.sourceSHA256 ==
            "19eacc32755b0f71334e17fac78e5bcf261e022e6f6031a4042c85618686d463" &&
            message.backgroundSelectedMember == 0 && message.backgroundHasExtendedContainerMetadata &&
            message.backgroundBoundImages.isEmpty && message.backgroundLayerAuxiliaryFlags?.count == 256 &&
            message.backgroundSavedLayerTimeSnapshot?.visualTick == storage.visualTicks
        imageFixed[0x9f9] = (message.backgroundDrawGate ?? (message.enabled || selectedSnowWindow)) ? 1 : 0
        if !message.enabled, message.background?.sourceSHA256 == "19eacc32755b0f71334e17fac78e5bcf261e022e6f6031a4042c85618686d463",
           ProcessInfo.processInfo.environment["MANGEKYOU_RESEARCH_P4_TIMING_TRACE"] == "1" {
            let trace = "snow_hidden_window selected=\(message.backgroundSelectedMember ?? -1) explicit=\(String(describing: message.backgroundDrawGate)) clock=\(selectedSnowWindow) draw=\(imageFixed[0x9f9])\n"
            FileHandle.standardError.write(Data(trace.utf8))
        }
        imageFixed[0x9fa] = message.enabled ? 1 : 0
        if let member = message.backgroundSelectedMember {
            guard let elapsed = message.backgroundMotionElapsed(at: storage.visualTicks), elapsed >= 0,
                  let elapsedTicks = Int32(exactly: elapsed / 100) else {
                throw ResourceError.rejected("save_message_background_elapsed_unavailable")
            }
            guard message.backgroundAnimationSpeed == 0, message.backgroundRestoredMotionRemainder == 0 else {
                throw ResourceError.rejected("save_message_background_clock_outside_profile")
            }
            // The host advances supported message backgrounds at normal speed.
            // 0x5ac11f and 0x5ac1a9 write the action and elapsed time relative to +0x338.
            storeImage(member, at: [0x808])
            storeImage(elapsedTicks, at: [0x898])
        }
        if let snapshot = message.backgroundSavedLayerTimeSnapshot {
            for (index, word) in try SaveLayerClockWords.savedWords(fromRuntimeFloatBitPatterns: snapshot.times).enumerated() {
                Self.append(word, at: 4 + index * 4, to: &imageFixed)
            }
            for (index, word) in try SaveLayerClockWords.savedWords(fromRuntimeFloatBitPatterns: snapshot.auxiliary).enumerated() {
                Self.append(word, at: 0x404 + index * 4, to: &imageFixed)
            }
        }

        let imageNames = message.backgroundBoundImageNames
        let imageLocations = message.backgroundBoundImages
        guard Set(imageNames.keys) == Set(imageLocations.keys),
              imageNames.keys.allSatisfy({ (0..<33).contains($0) }) else {
            throw ResourceError.rejected("save_message_texture_name_mapping_incomplete")
        }
        let textureSlots = try (0..<33).map { index -> TextureSlot in
            guard let name = imageNames[Int32(index)] else { return .init(name: "", jpeg: nil) }
            guard let location = imageLocations[Int32(index)] else {
                throw ResourceError.rejected("save_message_texture_payload_unavailable")
            }
            let source = try Self.readTexture(location, storage: storage, repository: repository)
            return .init(name: Self.nativeJPEGName(name), jpeg: try Self.jpegRepresentation(source, fallback: jpegEncoder))
        }
        let userStrings = storage.buttonUserStrings[handle] ?? [:]
        guard userStrings.keys.allSatisfy({ (0..<8).contains($0) }) else {
            throw ResourceError.rejected("save_message_user_string_index_outside_profile")
        }
        let soundNames = Array(repeating: "", count: 32)
        let library = try encodeImageLibrary(fixedRecord: imageFixed,
            sourceName: try serializedResourceName(message.backgroundName, location: message.background,
                repository: repository), textureSlots: textureSlots,
            soundNames: soundNames, auxiliaryNames: Array(repeating: "", count: 32),
            auxiliaryBytes: Data(message.backgroundLayerAuxiliaryFlags ?? Array(repeating: 1, count: 256)),
            generatorRecords: Array(repeating: defaultGeneratorRecord(), count: 4), generatorGroup: "",
            userIntegers: Array(repeating: 0, count: 8),
            userStrings: (0..<8).map { userStrings[$0] ?? "" }, finalString: storage.visualAnchorNames[handle] ?? "")

        var messageRecord = Data(repeating: 0, count: 189)
        Self.append(Int32(11), at: 0, to: &messageRecord)
        for (index, value) in rectangle.enumerated() { Self.append(value, at: 12 + index * 4, to: &messageRecord) }
        Self.append(cursor, at: 0x44, to: &messageRecord)
        Self.append(margins[0], at: 0x90, to: &messageRecord)
        Self.append(margins[1], at: 0x94, to: &messageRecord)
        Self.append(kinsoku, at: 0x8c, to: &messageRecord)
        // With the fixed record at EBP-0xc5, the reader at 0x678ead and
        // 0x678eb6 restores these two words into object +0xe90 and +0xea9.
        if let spacing = message.returnSpacing {
            Self.append(spacing.0, at: 0x84, to: &messageRecord)
            Self.append(spacing.1, at: 0x9d, to: &messageRecord)
        }
        messageRecord[0x9a] = message.asEnabled ? 1 : 0
        messageRecord[0x9b] = message.apEnabled ? 1 : 0
        // The UTF-16 cursor separates drawn and queued text in the primary buffer.
        let strings = [text.displayed + text.pending, "", message.prohibitedLineStart,
                       message.prohibitedLineEnd, message.ignoredReturnWords]
        return try encodeMessageObjectPayload(baseRecordWord: baseWord, imageLibrary: library,
            fixedRecord: messageRecord, strings: strings)
    }
}
