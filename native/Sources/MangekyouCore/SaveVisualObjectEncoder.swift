import Foundation
import CoreGraphics
import ImageIO

/// Bounded writers for the shared visual-object save layout. Object-specific
/// fixed records are supplied by a separate, fully mapped encoder.
package enum SaveVisualObjectEncoder {
    package struct TextureSlot: Sendable {
        package let name: String
        package let jpeg: Data?

        package init(name: String, jpeg: Data?) {
            self.name = name
            self.jpeg = jpeg
        }
    }

    package static func defaultGeneratorRecord() -> Data {
        var data = Data("vgene\0\0\0".utf8)
        append(Int32(3), to: &data)
        data.append(contentsOf: [0, 0, 2])
        for word: UInt32 in [1, 1, 0, 0, 0, 0, 0, 0, 0] {
            append(word, to: &data)
        }
        data.append(0)
        append(UInt32(0), to: &data)
        return data
    }

    /// Encode mapped g-command input fields when the caller also supplies the
    /// live interpolation outputs. Those output words depend on the generator
    /// clock and must not be guessed from the request alone.
    static func encodeGeneratorRecord(_ request: ScriptStorage.GeneratorRequest,
                                      outputWords: [UInt32]) throws -> Data {
        guard request.arguments.count == 8, outputWords.count == 3,
              (0...12).contains(request.arguments[0]),
              (0...2).contains(request.arguments[6]),
              (0...6).contains(request.arguments[7]) else {
            throw ResourceError.rejected("save_visual_generator_request_outside_profile")
        }
        let unit: Float
        switch request.arguments[6] {
        case 0: unit = 1
        case 1: unit = 0.01
        default: unit = 0.0027777778
        }
        let rawDuration = request.arguments[1]
        let duration = max(0, rawDuration)
        let normalizedDuration = duration == 0 ? Int32(1) : duration
        let persistent = request.persistent || rawDuration < 0
        func scaled(_ value: Int32) -> UInt32 {
            (Float(value) * unit).bitPattern
        }
        var data = Data("vgene\0\0\0".utf8)
        append(Int32(3), to: &data)
        data.append(UInt8(truncatingIfNeeded: request.arguments[0]))
        data.append(UInt8(truncatingIfNeeded: request.arguments[6]))
        data.append(UInt8(truncatingIfNeeded: request.arguments[7]))
        append(request.currentTime & 0x0fff_ffff, to: &data)
        append(UInt32(bitPattern: normalizedDuration), to: &data)
        append(UInt32(bitPattern: request.arguments[2]), to: &data)
        append(scaled(request.arguments[5]), to: &data)
        append(scaled(request.arguments[4]), to: &data)
        append(scaled(request.arguments[3]), to: &data)
        for word in outputWords { append(word, to: &data) }
        data.append(persistent ? 1 : 0)
        append(UInt32(0), to: &data)
        guard data.count == 56 else { throw ResourceError.rejected("save_visual_generator_record_length") }
        return data
    }

    /// Build the fixed img/simg prefix from the static constructor reset at
    /// 0x5ae1fc and its immediate setter calls. This is only a constructor
    /// baseline; callers must overlay every live object field before emission.
    package static func defaultImageFixedRecord() -> Data {
        var data = Data(repeating: 0, count: 0xA5E)
        func word(_ value: Int32, at offset: Int) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) {
                data.replaceSubrange(offset..<(offset + 4), with: $0)
            }
        }
        func byte(_ value: UInt8, at offset: Int) { data[offset] = value }
        word(10, at: 0)
        word(256, at: 0x804)
        word(100, at: 0x810)
        for offset in [0x8fd, 0x901, 0x905, 0x909, 0x90d, 0x911, 0x915, 0x919, 0x91d,
                       0x921, 0x925, 0x929, 0x92d, 0x931, 0x935, 0x939, 0x93d, 0x941,
                       0x945, 0x949, 0x94d] {
            word(0, at: offset)
        }
        for offset in [0x951, 0x955, 0x959, 0x95d, 0x961, 0x965, 0x969, 0x96d, 0x971] {
            word(100, at: offset)
        }
        word(Int32(bitPattern: 0xffff_d8f0), at: 0x8b5)
        word(Int32(bitPattern: 0xffff_d8f0), at: 0x8b9)
        word(0xff, at: 0x8bd)
        word(0xff, at: 0x8c1)
        word(0, at: 0x8c5)
        word(0, at: 0x8c9)
        word(1, at: 0x8f9)
        word(0xff, at: 0x9bd)
        word(0xff, at: 0x9c1)
        word(0xff, at: 0x9c5)
        word(0, at: 0x9c9)
        word(0, at: 0x9cd)
        word(0x00ff_ffff, at: 0x9d1)
        word(0x00ff_ffff, at: 0x9d5)
        word(0x00ff_ffff, at: 0x9d9)
        word(0, at: 0x9dd)
        word(0, at: 0x9e1)
        word(0, at: 0x9e5)
        word(0, at: 0x9e9)
        word(0, at: 0x9ed)
        word(100, at: 0x9f1)
        byte(0, at: 0x9f9)
        byte(0, at: 0x9fa)
        byte(0, at: 0x9fb)
        byte(1, at: 0x9fd)
        word(2, at: 0x8b0)
        word(0, at: 0xa42)
        return data
    }

    /// Encode the shared image-library section that precedes img/btn/msg class
    /// payloads. The fixed 0xa5e block and all object fields must be supplied
    /// from a separately mapped state; this routine never invents them.
    package static func encodeImageLibrary(fixedRecord: Data, sourceName: String,
                                          textureSlots: [TextureSlot], soundNames: [String],
                                          auxiliaryNames: [String], auxiliaryBytes: Data,
                                          generatorRecords: [Data], generatorGroup: String,
                                          generatorGroupRecords: [Data] = [],
                                          userIntegers: [Int32], userStrings: [String],
                                          finalString: String) throws -> Data {
        guard fixedRecord.count == 0xA5E,
              textureSlots.count == 33, soundNames.count == 32, auxiliaryNames.count == 32,
              auxiliaryBytes.count == 256, generatorRecords.count == 4,
              ((generatorGroup.isEmpty && generatorGroupRecords.isEmpty) ||
               (V11CameraSaveState.imageFilterInitialClock(generatorGroup) != nil && generatorGroupRecords.count == 1)),
              userIntegers.count == 8, userStrings.count == 8 else {
            throw ResourceError.rejected("save_visual_image_library_shape")
        }
        for record in generatorRecords + generatorGroupRecords {
            guard record.count == 56, record.prefix(8).elementsEqual("vgene\0\0\0".utf8),
                  record.withUnsafeBytes({ Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 8, as: Int32.self)) }) == 3 else {
                throw ResourceError.rejected("save_visual_generator_record_shape")
            }
        }
        var output = Data()
        func appendBounded(_ bytes: Data) throws {
            guard bytes.count <= SaveEnvelope.maxFileBytes - output.count else {
                throw ResourceError.rejected("save_visual_image_library_size_limit")
            }
            output.append(bytes)
        }
        func appendText(_ text: String) throws {
            guard text.utf8.count <= 8192, let units = Int16(exactly: text.utf16.count),
                  let bytes = text.data(using: .utf16LittleEndian) else {
                throw ResourceError.rejected("save_visual_image_library_string_limit")
            }
            append(units, to: &output)
            try appendBounded(bytes)
        }
        try appendBounded(fixedRecord)
        try appendText(sourceName)
        var embeddedBytes = 0
        for slot in textureSlots {
            try appendText(slot.name)
            let jpeg = slot.jpeg ?? Data()
            guard jpeg.count <= 16 * 1024 * 1024 - embeddedBytes,
                  jpeg.isEmpty || InventoryScanner.signature(Data(jpeg.prefix(16))) == "JPEG" else {
                throw ResourceError.rejected("save_visual_texture_jpeg_outside_profile")
            }
            embeddedBytes += jpeg.count
            guard let count = Int32(exactly: jpeg.count) else {
                throw ResourceError.rejected("save_visual_texture_length")
            }
            append(count, to: &output)
            try appendBounded(jpeg)
        }
        for name in soundNames { try appendText(name) }
        for name in auxiliaryNames { try appendText(name) }
        try appendBounded(auxiliaryBytes)
        for record in generatorRecords { try appendBounded(record) }
        try appendText(generatorGroup)
        for record in generatorGroupRecords { try appendBounded(record) }
        for (integer, string) in zip(userIntegers, userStrings) {
            append(integer, to: &output)
            try appendText(string)
        }
        try appendText(finalString)
        return output
    }

    package static func encodeImageObjectPayload(baseRecordWord: Int32, imageLibrary: Data) throws -> Data {
        try encodeObjectPayloadHeader(baseRecordWord: baseRecordWord, imageLibrary: imageLibrary)
    }

    package static func encodeDefaultImageObjectPayload(baseRecordWord: Int32, sourceName: String = "",
                                                        userIntegers: [Int32] = Array(repeating: 0, count: 8),
                                                        userStrings: [String] = Array(repeating: "", count: 8)) throws -> Data {
        let library = try encodeImageLibrary(fixedRecord: defaultImageFixedRecord(), sourceName: sourceName,
            textureSlots: Array(repeating: .init(name: "", jpeg: nil), count: 33),
            soundNames: Array(repeating: "", count: 32),
            auxiliaryNames: Array(repeating: "", count: 32), auxiliaryBytes: Data(repeating: 1, count: 256),
            generatorRecords: Array(repeating: defaultGeneratorRecord(), count: 4), generatorGroup: "",
            userIntegers: userIntegers, userStrings: userStrings, finalString: "")
        return try encodeImageObjectPayload(baseRecordWord: baseRecordWord, imageLibrary: library)
    }

    static func encodeImageObjectPayload(handle: UInt64, storage: ScriptStorage,
                                         repository: ScriptRepository?,
                                         jpegEncoder: (@Sendable (Data) throws -> Data)? = nil,
                                         jpegCache: SaveVisualJPEGCache? = nil,
                                         identityChecks: SaveVisualResourceChecks? = nil,
                                         researchVideoProfiles: [String: ResearchVideoSaveProfile] = [:],
                                         slotHeaderVersion: Int32 = 10,
                                         usesDefaultRandomTable: Bool = false,
                                         resumeSourceFile: String? = nil) throws -> Data {
        guard let image = storage.images[handle], let baseWord = storage.savedObjectBaseWords[handle] else {
            throw ResourceError.rejected("save_image_object_identity_unavailable")
        }
        let filter = image.generatorFilterRequests.last ?? ""
        let randomBindingOK = !K04RandomBezierProfile.supports(filter) ||
            (usesDefaultRandomTable && K04RandomBezierProfile.matches(source: image.resource,
                member: image.selectedMember, bindings: image.boundImages, descriptors: image.generatorFilterRequests))
        let supportedGroup = randomBindingOK && image.generatorFilterModeClock != nil &&
            V11CameraSaveState.imageFilterInitialClock(filter) != nil
        guard (filter.isEmpty || supportedGroup), image.filterOverrides.keys.allSatisfy({ (0..<32).contains($0) }) else {
            let descriptor = image.generatorFilterRequests.last ?? ""
            throw ResourceError.rejected("save_image_generator_filter_state_unmapped:generator_count=\(image.generatorFilterRequests.count):descriptor_utf16=\(descriptor.utf16.count):descriptor_sha256=\(Data(descriptor.utf8).sha256Hex):override_count=\(image.filterOverrides.count)")
        }
        guard (image.selectedMember == nil) == (image.motionStartTick == nil) else {
            throw ResourceError.rejected("save_image_action_identity_unavailable")
        }
        // The fixed record already preserves an in-flight alpha endpoint.
        // Only transitions that change RGB need another encoding path.
        guard !image.colorTransitionActive || image.colorTransitionChangesRGB == false else {
            throw ResourceError.rejected("save_image_color_transition_unmapped")
        }
        let researchVideo = image.researchVideoProfile(in: researchVideoProfiles)
        let nativeVideo = image.canUseStandaloneVideoClock && researchVideo == nil
        if nativeVideo {
            guard image.standaloneVideoLayerTick(at: storage.visualTicks) != nil,
                  (image.playbackSpeed ?? 100) == 100 ||
                    (slotHeaderVersion == 11 && image.hasIndependentActionClock) else {
                throw ResourceError.rejected("save_standalone_video_clock_unverified")
            }
        } else if image.isTheoraResource {
            let snapshotLag = image.savedLayerTimeSnapshot.map {
                storage.visualTicks >= $0.visualTick ? storage.visualTicks - $0.visualTick : -1
            } ?? -1
            let storedPosition = image.savedLayerTimeSnapshot?.times.first.map {
                Float(bitPattern: UInt32(bitPattern: $0))
            } ?? .nan
            let elapsedAtSnapshot = image.savedLayerTimeSnapshot.flatMap {
                image.motionElapsedHundredths(at: $0.visualTick)
            } ?? -1
            let elapsedAtCurrent = image.motionElapsedHundredths(at: storage.visualTicks) ?? -1
            let elapsedForStoredPosition = snapshotLag == 0 ? elapsedAtSnapshot : elapsedAtCurrent
            guard let profile = researchVideo, image.selectedMember == 0, image.memberCount == 1, image.enabled,
                  let snapshot = image.savedLayerTimeSnapshot,
                  snapshot.times.count == 256, snapshot.auxiliary.count == 256,
                  snapshot.auxiliary[0] == 0,
                  storedPosition.isFinite, storedPosition >= 0, storedPosition < Float(profile.duration),
                  profile.maximumStaleSnapshotTicks <= 33, snapshotLag >= 0,
                  snapshotLag <= profile.maximumStaleSnapshotTicks,
                  elapsedForStoredPosition >= 0, elapsedForStoredPosition % 100 == 0,
                  storedPosition == Float((elapsedForStoredPosition / 100) % Int64(profile.duration)) else {
                let source = image.resource?.sourceFile ?? "none"
                let digest = image.resource?.sourceSHA256 ?? "none"
                let duration = researchVideo?.duration ?? image.standaloneVideoDuration ?? -1
                let selected = image.selectedMember.map(String.init) ?? "none"
                let savedTick = image.savedLayerTimeSnapshot?.visualTick ?? -1
                let startTick = image.motionStartTick ?? -1
                let filterState = image.filterOverrides.keys.sorted().compactMap { key in
                    image.filterOverrides[key].map { "\(key):\(Data($0.utf8).sha256Hex)" }
                }.joined(separator: ",")
                throw ResourceError.rejected(
                    "save_image_theora_state_unmapped:source=\(source):sha256=\(digest):duration=\(duration):selected=\(selected):start_tick=\(startTick):saved_tick=\(savedTick):visual_tick=\(storage.visualTicks):stored_position=\(storedPosition):elapsed_snapshot=\(elapsedAtSnapshot):elapsed_current=\(elapsedAtCurrent):standalone_clock=\(nativeVideo):filters=\(filterState.isEmpty ? "none" : filterState)")
            }
        }
        guard !image.hasExtendedContainerMetadata || image.layerAuxiliaryFlags?.count == 256 else {
            let source = image.resource?.sourceFile ?? "none"
            let member = image.selectedMember.map(String.init) ?? "none"
            throw ResourceError.rejected(
                "save_image_extended_container_state_unmapped:resource=\(image.resourceName ?? "none"):source=\(source):member=\(member):member_count=\(image.memberCount):layer_flags=\(image.layerAuxiliaryFlags?.count ?? -1)")
        }
        let writesV11MotionClock = slotHeaderVersion == 11 && image.hasIndependentActionClock &&
            image.selectedMember != nil && (nativeVideo || image.hasExtendedContainerMetadata && !image.isTheoraResource)
        var serializedLayerRemainder: Int32 = 0
        if image.selectedMember != nil || image.motionStartTick != nil {
            if !writesV11MotionClock, image.layerClockRemainder != 0 {
                // 0x5ac184 converts the layer remainder via 0x50a840
                // (FISTP). The engine's default control word rounds to even.
                guard image.hasIndependentActionClock, !image.isTheoraResource,
                      image.layerClockRemainder > 0,
                      let rounded = Int32(exactly: image.layerClockRemainder.rounded(.toNearestOrEven)) else {
                    throw ResourceError.rejected("save_image_action_clock_remainder_unmapped")
                }
                serializedLayerRemainder = rounded
            }
            let actionSnapshotLag = image.savedLayerTimeSnapshot.map {
                storage.visualTicks >= $0.visualTick ? storage.visualTicks - $0.visualTick : -1
            } ?? -1
            let researchActionSnapshotLagAccepted = researchVideo.map {
                $0.maximumStaleSnapshotTicks <= 33 && actionSnapshotLag >= 0 &&
                    actionSnapshotLag <= $0.maximumStaleSnapshotTicks
            } ?? false
            guard let snapshot = image.savedLayerTimeSnapshot,
                  snapshot.visualTick == storage.visualTicks || researchActionSnapshotLagAccepted,
                  snapshot.times.count == 256, snapshot.auxiliary.count == 256 else {
                let source = image.resource?.sourceSHA256.prefix(12) ?? "unbound"
                let member = image.selectedMember.map(String.init) ?? "none"
                let snapshotTick = image.savedLayerTimeSnapshot.map { String($0.visualTick) } ?? "none"
                let firstTimes = image.savedLayerTimeSnapshot?.times.prefix(4).map { String($0) }.joined(separator: ",") ?? "none"
                let firstAuxiliary = image.savedLayerTimeSnapshot?.auxiliary.prefix(4).map { String($0) }.joined(separator: ",") ?? "none"
                throw ResourceError.rejected(
                    "save_image_action_clock_unmapped:source=\(source):member=\(member):extended=\(image.hasExtendedContainerMetadata ? 1 : 0):flags=\(image.layerAuxiliaryFlags?.count ?? 0):animation_speed=\(image.animationSpeed ?? -1):playback_speed=\(image.playbackSpeed ?? -1):enabled=\(image.enabled ? 1 : 0):start=\(image.motionStartTick ?? -1):snapshot=\(snapshotTick):times=\(firstTimes):aux=\(firstAuxiliary):visual=\(storage.visualTicks)")
            }
        }
        guard (image.resource == nil) == (image.resourceName == nil),
              image.memberCount <= 1 || (image.hasExtendedContainerMetadata && image.resourceName != nil) else {
            throw ResourceError.rejected("save_image_resource_identity_unavailable")
        }
        let placement = image.placement ?? [0, 0, 0]
        let transform = image.transform ?? .init(depth: 0, scale: [100, 100, 100], rotation: [0, 0, 0], loop: 0)
        guard placement.count == 3, transform.scale.count == 3, transform.rotation.count == 3,
              transform.depth == 0, transform.rotation == [0, 0, 0], transform.loop == 0,
              (0..<3).allSatisfy({ (-16_777_216...16_777_216).contains(placement[$0]) &&
                  (-16_777_216...16_777_216).contains(transform.scale[$0]) }) else {
            throw ResourceError.rejected("save_image_transform_outside_profile")
        }
        let userIntegers = storage.buttonUserIntegers[handle] ?? [:]
        let userStrings = storage.buttonUserStrings[handle] ?? [:]
        guard userIntegers.keys.allSatisfy({ (0..<8).contains($0) }),
              userStrings.keys.allSatisfy({ (0..<8).contains($0) }) else {
            throw ResourceError.rejected("save_image_user_field_index_outside_profile")
        }

        var fixed = defaultImageFixedRecord()
        func store(_ value: Int32, at offsets: [Int]) {
            for offset in offsets { Self.append(value, at: offset, to: &fixed) }
        }
        store(placement[0], at: [0x8fd, 0x909, 0x915])
        store(placement[1], at: [0x901, 0x90d, 0x919])
        store(placement[2], at: [0x905, 0x911, 0x91d])
        store(transform.scale[0], at: [0x951, 0x955, 0x959])
        store(transform.scale[1], at: [0x95d, 0x961, 0x965])
        store(transform.scale[2], at: [0x969, 0x96d, 0x971])
        let motionMode = image.motion?.mode ?? image.savedPlacementMode ?? 1
        let motionStrength = image.motion?.strength ?? image.savedPlacementStrength ?? 100
        if let transition = storage.placementTransitions[handle] {
            guard ScriptStorage.PlacementTransition.canSample(mode: motionMode, strength: motionStrength),
                  transition.savedMode == nil || transition.savedMode == motionMode,
                  transition.duration > 0, transition.duration <= Int32.max / 1024,
                  transition.elapsed >= 0, transition.elapsed < transition.duration,
                  transition.destination.count == 3, let target = transition.destinationTransform,
                  target.depth == 0, target.rotation == [0, 0, 0], target.loop == 0,
                  target.scale.count == 3, transform.scale[2] == 100, target.scale[2] == 100,
                  (0..<3).allSatisfy({ (-16_777_216...16_777_216).contains(transition.destination[$0]) &&
                      (-16_777_216...16_777_216).contains(target.scale[$0]) }) else {
                let target = transition.destinationTransform
                throw ResourceError.rejected("save_image_active_placement_unmapped:mode=\(motionMode):saved_mode=\(transition.savedMode.map(String.init) ?? "none"):duration=\(transition.duration):elapsed=\(transition.elapsed):target_depth=\(target?.depth ?? -1):target_loop=\(target?.loop ?? -1):target_scale=\(target?.scale.map(String.init).joined(separator: ",") ?? "none"):target_rotation=\(target?.rotation.map(String.init).joined(separator: ",") ?? "none")")
            }
            let current = (0..<3).map {
                transition.sampleSavedAxis(from: placement[$0], to: transition.destination[$0],
                                           mode: motionMode, strength: motionStrength)
            }
            let currentScale = (0..<3).map {
                transition.sampleSavedAxis(from: transform.scale[$0], to: target.scale[$0],
                                           mode: motionMode, strength: motionStrength)
            }
            for (axis, offsets) in [[0x8fd, 0x909, 0x915], [0x901, 0x90d, 0x919], [0x905, 0x911, 0x91d]].enumerated() {
                store(current[axis], at: [offsets[0]])
                store(placement[axis], at: [offsets[1]])
                store(transition.destination[axis], at: [offsets[2]])
            }
            for (axis, offsets) in [[0x951, 0x955, 0x959], [0x95d, 0x961, 0x965], [0x969, 0x96d, 0x971]].enumerated() {
                store(currentScale[axis], at: [offsets[0]])
                store(transform.scale[axis], at: [offsets[1]])
                store(target.scale[axis], at: [offsets[2]])
            }
            store(transition.duration - transition.elapsed, at: [0x9e9])
            store(transition.duration, at: [0x9ed])
        }
        fixed[0x9fd] = motionMode
        store(motionStrength, at: [0x9f1])
        store(image.volume ?? 256, at: [0x804])
        let actionElapsed = image.motionElapsedHundredths(at: storage.visualTicks)
        store(image.playbackSpeed ?? 100, at: [0x8ac])
        if writesV11MotionClock {
            let speed = image.animationSpeed ?? 100
            guard let action = image.selectedMember, action >= 0, (0...3000).contains(speed),
                  image.layerClockRemainder.isFinite, image.layerClockRemainder >= 0,
                  let elapsed = actionElapsed, elapsed >= 0,
                  let elapsedTicks = Int32(exactly: Float(Double(elapsed) / 100).rounded(.toNearestOrAwayFromZero)) else {
                throw ResourceError.rejected("save_image_action_elapsed_unavailable")
            }
            // Fifth-title writer 0x5cf8cc emits the block at object +0x330.
            // It clears +0x814, rounds the manager's float clock into +0x898,
            // and retains the float speed at +0xa46 as well as its integer mirror.
            store(11, at: [0])
            store(action, at: [0x808])
            store(speed, at: [0x810])
            store(0, at: [0x814])
            store(elapsedTicks, at: [0x898])
            store(Int32(bitPattern: Float(speed).bitPattern), at: [0xa46])
        } else {
            store(image.selectedMember ?? 0, at: [0x80c])
            // The earlier layout uses its legacy arrangement to distinguish
            // a nondefault speed at the origin from a clock remainder.
            let legacyClockAtOrigin = image.hasIndependentActionClock &&
                actionElapsed.map { (0..<100).contains($0) } == true &&
                (image.animationSpeed ?? 100) > 0 && (image.animationSpeed ?? 100) != 100 &&
                serializedLayerRemainder == 0
            let nativeClock = nativeVideo || image.hasIndependentActionClock && !legacyClockAtOrigin
            if nativeClock {
                store(image.selectedMember ?? 0, at: [0x808])
                store(image.animationSpeed ?? 100, at: [0x810])
                store(serializedLayerRemainder, at: [0x814])
            } else {
                store(image.animationSpeed ?? 0, at: [0x814])
            }
            if image.selectedMember != nil {
                guard let elapsed = actionElapsed, elapsed >= 0,
                      var elapsedTicks = Int32(exactly: elapsed / 100) else {
                    throw ResourceError.rejected("save_image_action_elapsed_unavailable")
                }
                // The first AVG's 1% click marker can be saved while both
                // clocks are still on the same fractional first tick. V10
                // otherwise truncates 0.8 to zero but rounds its remainder
                // to one, which is indistinguishable from a legacy speed.
                // Quantize both together only for that exact, live binding.
                if slotHeaderVersion == 10, nativeClock, image.hasIndependentActionClock,
                   image.selectedMember == 0, image.animationSpeed == 1, elapsedTicks == 0,
                   serializedLayerRemainder == 1, (50..<100).contains(elapsed),
                   abs(Float(elapsed) / 100 - image.layerClockRemainder) < 0.0001,
                   storage.global[Data("cursorimage".utf8)]?.elements == [.object(handle)],
                   let source = image.resource, source.byteOffset == 0, source.rangeSHA256 == source.sourceSHA256,
                   source.sourceFile == "data7.pack/library/avg/window/click.b",
                   source.sourceSHA256 == "8ebcf5053480aae6faf085abffa649b392304cba64da6a7f976ecf13ddd8419a" {
                    elapsedTicks = serializedLayerRemainder
                }
                // At member 0, speed 0, and elapsed origin, both layouts
                // write the same bytes when the layer remainder is also zero.
                let zeroSpeedOriginIsByteEquivalent = nativeClock && image.hasIndependentActionClock &&
                    image.selectedMember == 0 && elapsedTicks == 0 && (image.animationSpeed ?? 100) == 0 &&
                    serializedLayerRemainder == 0
                if nativeClock, image.hasIndependentActionClock, elapsedTicks == 0,
                   ((image.animationSpeed ?? 100) != 100 || serializedLayerRemainder != 0),
                   !zeroSpeedOriginIsByteEquivalent {
                    throw ResourceError.rejected(
                        "save_image_native_clock_at_origin_ambiguous:member=\(image.selectedMember ?? -1):speed=\(image.animationSpeed ?? -1):elapsed=\(actionElapsed ?? -1):remainder=\(serializedLayerRemainder):independent=\(image.hasIndependentActionClock ? 1 : 0)")
                }
                store(elapsedTicks, at: [nativeClock ? 0x898 : 0x894])
                if !nativeClock { store(0, at: [0x810]) }
            }
            if image.restoredMotionThreshold != nil, !nativeClock {
                guard let clock = Int32(exactly: image.restoredMotionRemainder / 100) else {
                    throw ResourceError.rejected("save_image_action_clock_remainder_unavailable")
                }
                store(clock, at: [0x810])
            }
        }
        store(image.volumeType ?? 2, at: [0x8b0])
        // Native img mi writes object +0xbec, inside the fixed record starting at +0x338.
        fixed[0x8b4] = image.miFlag
        store(image.tabOrder ?? 0, at: [0x8cd])
        store(image.alignment?.x ?? 0, at: [0x8f1])
        store(image.alignment?.y ?? 0, at: [0x8f5])
        store(image.blendMode ?? 0, at: [0x9b5])
        store(image.textureFilter ?? 0, at: [0x9b9])
        store(image.inputMask ?? 0xff, at: [0x8bd])
        store(image.outputMask ?? 0xff, at: [0x8c1])
        store(image.drawChannel ?? 0, at: [0x8a0])
        store(image.colorMultiply ?? 0x00ff_ffff, at: [0x9d1, 0x9d5, 0x9d9])
        store(image.colorAdd ?? 0, at: [0x9dd, 0x9e1, 0x9e5])
        let drawGate = image.savedDrawGate ?? image.enabled
        fixed[0x9f9] = drawGate ? 1 : 0
        fixed[0x9fa] = image.enabled ? 1 : 0
        if let opacity = image.opacityEndpoint {
            guard opacity.duration > 0, opacity.remaining >= 0, opacity.remaining <= opacity.duration else {
                throw ResourceError.rejected("save_image_opacity_transition_invalid")
            }
            store(Int32(image.immediateOpacity), at: [0x9bd, 0x9c1])
            store(Int32(opacity.value), at: [0x9c5])
            store(opacity.remaining, at: [0x9c9])
            store(opacity.duration, at: [0x9cd])
            store(opacity.repeats, at: [0xa42])
        } else {
            store(Int32(image.immediateOpacity), at: [0x9bd, 0x9c1, 0x9c5])
            store(image.colorRepeatCount ?? 0, at: [0xa42])
        }
        if let snapshot = image.savedLayerTimeSnapshot {
            let snapshotLag = storage.visualTicks >= snapshot.visualTick
                ? storage.visualTicks - snapshot.visualTick : -1
            let researchFrameLagAccepted = researchVideo.map {
                $0.maximumStaleSnapshotTicks <= 33 && snapshotLag >= 0 && snapshotLag <= $0.maximumStaleSnapshotTicks
            } ?? false
            guard snapshot.visualTick == storage.visualTicks || researchFrameLagAccepted,
                  snapshot.times.count == 256, snapshot.auxiliary.count == 256 else {
                throw ResourceError.rejected("save_image_layer_clock_snapshot_mismatch")
            }
            for (index, word) in try SaveLayerClockWords.savedWords(fromRuntimeFloatBitPatterns: snapshot.times).enumerated() {
                Self.append(word, at: 4 + index * 4, to: &fixed)
            }
            for (index, word) in try SaveLayerClockWords.savedWords(fromRuntimeFloatBitPatterns: snapshot.auxiliary).enumerated() {
                Self.append(word, at: 0x404 + index * 4, to: &fixed)
            }
        }

        let imageNames = image.boundImageNames
        guard Set(imageNames.keys) == Set(image.boundImages.keys),
              imageNames.keys.allSatisfy({ (0..<33).contains($0) }),
              image.clearedBoundImages.isDisjoint(with: image.boundImages.keys),
              image.clearedBoundImages.allSatisfy({ (0..<33).contains($0) }) else {
            throw ResourceError.rejected("save_image_texture_name_mapping_incomplete")
        }
        let slots = try (0..<33).map { index -> TextureSlot in
            if image.clearedBoundImages.contains(Int32(index)) {
                return .init(name: "@", jpeg: nil)
            }
            guard let name = imageNames[Int32(index)] else { return .init(name: "", jpeg: nil) }
            guard let location = image.boundImages[Int32(index)] else {
                throw ResourceError.rejected("save_image_texture_payload_unavailable")
            }
            if location.sourceFile.lowercased().hasSuffix(".ogv") {
                guard slotHeaderVersion == 11, index == 0, imageNames.count == 1,
                      image.hasExtendedContainerMetadata, image.selectedMember == 0,
                      let binding = V11MotionVideoBinding.resolve(owner: image.resource, name: name),
                      binding.matches(location), let repository else {
                    throw ResourceError.rejected("save_motion_video_texture_unverified")
                }
                _ = try Self.serializedResourceName(name, location: location, repository: repository, checks: identityChecks)
                return .init(name: name, jpeg: nil)
            }
            let source = try Self.readTexture(location, storage: storage, repository: repository)
            return .init(name: Self.nativeJPEGName(name), jpeg: try Self.jpegRepresentation(source, fallback: jpegEncoder, cache: jpegCache))
        }
        let integerWords = (0..<8).map { userIntegers[$0] ?? 0 }
        let stringWords = (0..<8).map { userStrings[$0] ?? "" }
        var generatorRecords = Array(repeating: defaultGeneratorRecord(), count: 4)
        for (index, request) in image.generatorRequests {
            guard (0..<4).contains(index), request.arguments.first == 0 else {
                throw ResourceError.rejected("save_image_generator_mode_unmapped")
            }
            // The native mode-0 branch returns zero for all three output
            // channels; the remaining request fields and live +0x04 counter
            // are still serialized from the tracked request.
            generatorRecords[Int(index)] = try encodeGeneratorRecord(request, outputWords: [0, 0, 0])
        }
        let groupRecords: [Data]
        if supportedGroup, let clock = image.generatorFilterModeClock {
            groupRecords = [try V11CameraSaveState.imageFilterRecord(filter, clock: clock,
                usesDefaultRandomTable: usesDefaultRandomTable)]
        } else {
            groupRecords = []
        }
        let sourceName: String
        let standaloneAction = image.resource != nil && image.memberCount == 1 &&
            !image.hasExtendedContainerMetadata &&
            image.selectedMember == 0 && image.boundImages.isEmpty
        if standaloneAction || K04RandomBezierProfile.supports(filter) ||
            K04RandomBezierProfile.matchesStandaloneSource(image.resource, member: image.selectedMember,
                                                          bindings: image.boundImages) {
            // Preserve the script's spelling when it resolves to the same
            // pinned resource. V11 must not replace backslashes with slashes.
            let canonical = try serializedResourceName(image.resourceName, location: image.resource, repository: repository, checks: identityChecks)
            func normalizedName(_ value: String) -> Data {
                Data(asciiLower(value.replacingOccurrences(of: "\\", with: "/")).utf8)
            }
            if standaloneAction, let name = image.resourceName, normalizedName(name) == normalizedName(canonical) {
                sourceName = name
            } else if let repository, let name = image.resourceName, let source = image.resource,
               let reference = try? repository.catalog.resolve(name),
               reference.sourceFile.utf8.elementsEqual(source.sourceFile.utf8),
               reference.sourceSHA256 == source.sourceSHA256 {
                sourceName = name
            } else {
                guard !K04RandomBezierProfile.supports(filter),
                      !K04RandomBezierProfile.matchesStandaloneSource(image.resource, member: image.selectedMember,
                                                                      bindings: image.boundImages) else {
                    throw ResourceError.rejected("save_k04_random_resource_name_identity")
                }
                sourceName = canonical
            }
        } else {
            let canonical = try serializedResourceName(image.resourceName, location: image.resource, repository: repository, checks: identityChecks)
            if let repository, let name = image.resourceName, let source = image.resource, let owner = resumeSourceFile,
               source.byteOffset == 0, source.rangeSHA256 == source.sourceSHA256,
               let resolved = try? repository.catalog.savedVisualResourcePath(name, currentSourceFile: owner),
               let reference = try? repository.catalog.resolve(resolved),
               reference.sourceFile.utf8.elementsEqual(source.sourceFile.utf8),
               reference.sourceSHA256 == source.sourceSHA256 {
                // Keep the script-visible spelling only when the saved
                // search paths resolve it to this exact source at resume.
                sourceName = name
            } else {
                sourceName = canonical
            }
        }
        let library = try encodeImageLibrary(fixedRecord: fixed,
            sourceName: sourceName,
            textureSlots: slots, soundNames: Array(repeating: "", count: 32),
            auxiliaryNames: (0..<32).map { image.filterOverrides[Int32($0)] ?? "" },
            auxiliaryBytes: Data(image.layerAuxiliaryFlags ?? Array(repeating: 1, count: 256)),
            generatorRecords: generatorRecords, generatorGroup: filter,
            generatorGroupRecords: groupRecords,
            userIntegers: integerWords, userStrings: stringWords, finalString: storage.visualAnchorNames[handle] ?? "")
        return try encodeImageObjectPayload(baseRecordWord: baseWord, imageLibrary: library)
    }

    package static func encodeMessageObjectPayload(baseRecordWord: Int32, imageLibrary: Data,
                                                   fixedRecord: Data, strings: [String]) throws -> Data {
        try encodeSharedVisualObjectPayload(baseRecordWord: baseRecordWord, imageLibrary: imageLibrary,
                                            fixedRecord: fixedRecord, strings: strings, buttonTail: nil)
    }

    package static func encodeButtonObjectPayload(baseRecordWord: Int32, imageLibrary: Data,
                                                  fixedRecord: Data, strings: [String],
                                                  buttonTail: Data, v12TextTail: Data? = nil) throws -> Data {
        try encodeSharedVisualObjectPayload(baseRecordWord: baseRecordWord, imageLibrary: imageLibrary,
                                            fixedRecord: fixedRecord, strings: strings, buttonTail: buttonTail,
                                            v12TextTail: v12TextTail)
    }

    private static func encodeObjectPayloadHeader(baseRecordWord: Int32, imageLibrary: Data) throws -> Data {
        guard imageLibrary.count <= SaveEnvelope.maxFileBytes - 12 else {
            throw ResourceError.rejected("save_visual_object_payload_size_limit")
        }
        var output = Data("objd".utf8)
        append(Int32(1), to: &output)
        append(baseRecordWord, to: &output)
        output.append(imageLibrary)
        return output
    }

    private static func encodeSharedVisualObjectPayload(baseRecordWord: Int32, imageLibrary: Data,
                                                        fixedRecord: Data, strings: [String],
                                                        buttonTail: Data?, v12TextTail: Data? = nil) throws -> Data {
        guard fixedRecord.count == 189, strings.count == 5,
              buttonTail == nil || buttonTail?.count == 42 else {
            throw ResourceError.rejected("save_visual_shared_record_shape")
        }
        let textVersion = fixedRecord.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(as: Int32.self)) }
        guard (textVersion == 12) == (v12TextTail != nil),
              (v12TextTail?.count ?? 28) >= 28 else {
            throw ResourceError.rejected("save_visual_v12_text_tail_shape")
        }
        var output = try encodeObjectPayloadHeader(baseRecordWord: baseRecordWord, imageLibrary: imageLibrary)
        guard fixedRecord.count <= SaveEnvelope.maxFileBytes - output.count else {
            throw ResourceError.rejected("save_visual_object_payload_size_limit")
        }
        output.append(fixedRecord)
        for string in strings {
            guard string.utf8.count <= 8192, let units = Int16(exactly: string.utf16.count),
                  let bytes = string.data(using: .utf16LittleEndian),
                  bytes.count + 2 <= SaveEnvelope.maxFileBytes - output.count else {
                throw ResourceError.rejected("save_visual_object_string_limit")
            }
            append(units, to: &output)
            output.append(bytes)
        }
        guard (v12TextTail?.count ?? 0) + (buttonTail?.count ?? 0) <= SaveEnvelope.maxFileBytes - output.count else {
            throw ResourceError.rejected("save_visual_object_payload_size_limit")
        }
        if let v12TextTail { output.append(v12TextTail) }
        if let buttonTail { output.append(buttonTail) }
        return output
    }

    static func append(_ value: Int32, at offset: Int, to data: inout Data) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) {
            data.replaceSubrange(offset..<(offset + 4), with: $0)
        }
    }

    static func serializedResourceName(_ fallback: String?, location: ScriptLocation?,
                                       repository: ScriptRepository?, checks: SaveVisualResourceChecks? = nil) throws -> String {
        guard let location else { return fallback ?? "" }
        guard let repository else {
            guard let fallback else { throw ResourceError.rejected("save_visual_resource_name_unavailable") }
            return fallback
        }
        if let checks {
            try checks.check(location, repository: repository) {
                try validateSerializedResource(location, repository: repository)
            }
        } else {
            try validateSerializedResource(location, repository: repository)
        }
        if let packRange = location.sourceFile.range(of: ".pack/") {
            let logicalName = String(location.sourceFile[packRange.upperBound...])
            guard !logicalName.isEmpty, try SafeDirectory.components(logicalName).count <= 32 else {
                throw ResourceError.rejected("save_visual_resource_name_outside_profile")
            }
            return logicalName
        }
        guard let fallback else { throw ResourceError.rejected("save_visual_resource_name_unavailable") }
        return fallback
    }

    fileprivate static func validateSerializedResource(_ location: ScriptLocation,
                                                       repository: ScriptRepository) throws {
        if location.sourceFile.lowercased().hasSuffix(".ogv"), location.byteOffset == 0,
           location.rangeSHA256 == location.sourceSHA256 {
            try repository.directory.withFile(location.sourceFile) { fd, size in
                guard size == Int64(location.byteLength), size <= ScriptMovieHeader.standaloneVideoByteLimit,
                      try SafeDirectory.movieSHA256(fd: fd, size: size) == location.sourceSHA256 else {
                    throw ResourceError.rejected("save_visual_resource_name_identity")
                }
            }
        } else {
            let bytes = try repository.directory.read(location.sourceFile, limit: 32 * 1024 * 1024)
            guard bytes.sha256Hex == location.sourceSHA256,
                  location.byteOffset >= 0, location.byteOffset <= bytes.count,
                  location.byteLength >= 0, location.byteLength <= bytes.count - location.byteOffset else {
                throw ResourceError.rejected("save_visual_resource_name_identity")
            }
            if location.byteOffset == 0, location.byteLength == bytes.count {
                guard location.rangeSHA256 == location.sourceSHA256 else {
                    throw ResourceError.rejected("save_visual_resource_range_identity")
                }
                return
            }
            let start = bytes.startIndex + location.byteOffset
            let range = Data(bytes[start..<(start + location.byteLength)])
            guard range.sha256Hex == location.rangeSHA256 else {
                throw ResourceError.rejected("save_visual_resource_range_identity")
            }
        }
    }

    /// 0x4162e8 replaces the saved texture suffix with `.jpg` after the
    /// native writer has encoded its cached bitmap as JPEG.
    static func nativeJPEGName(_ name: String) -> String {
        (name as NSString).deletingPathExtension + ".jpg"
    }

    static func readTexture(_ location: ScriptLocation, storage: ScriptStorage,
                                    repository: ScriptRepository?) throws -> Data {
        if let embedded = storage.savedTextureData[location] { return embedded }
        guard let repository, location.byteLength > 0, location.byteLength <= 16 * 1024 * 1024 else {
            throw ResourceError.rejected("save_visual_texture_source_unavailable")
        }
        let bytes = try repository.firstFaceData(location)
            ?? repository.directory.read(location.sourceFile, limit: 32 * 1024 * 1024)
        guard bytes.sha256Hex == location.sourceSHA256,
              location.byteOffset >= 0, location.byteOffset <= bytes.count,
              location.byteLength <= bytes.count - location.byteOffset else {
            throw ResourceError.rejected("save_visual_texture_source_identity")
        }
        if location.byteOffset == 0, location.byteLength == bytes.count {
            guard location.rangeSHA256 == location.sourceSHA256 else {
                throw ResourceError.rejected("save_visual_texture_range_identity")
            }
            return bytes
        }
        let lowerBound = bytes.startIndex + location.byteOffset
        let upperBound = lowerBound + location.byteLength
        let range = Data(bytes[lowerBound..<upperBound])
        guard range.sha256Hex == location.rangeSHA256 else {
            throw ResourceError.rejected("save_visual_texture_range_identity")
        }
        return range
    }

    package static func jpegRepresentation(_ source: Data,
                                          fallback: (@Sendable (Data) throws -> Data)?,
                                          cache: SaveVisualJPEGCache? = nil) throws -> Data {
        guard source.count <= 16 * 1024 * 1024 else {
            throw ResourceError.rejected("save_visual_texture_decode_outside_profile")
        }
        if let cache, let jpeg = cache.lookup(source) {
            if cache.verifyHits {
                let fresh = try jpegRepresentation(source, fallback: fallback)
                guard fresh == jpeg else { throw ResourceError.rejected("save_visual_jpeg_cache_mismatch") }
            }
            SaveWorkTrace.measure("save_jpeg_cache_hit") { () }
            return jpeg
        }
        guard let imageSource = CGImageSourceCreateWithData(source as CFData, nil),
              CGImageSourceGetCount(imageSource) == 1,
              let image = CGImageSourceCreateImageAtIndex(imageSource, 0, nil),
              image.width > 0, image.height > 0, image.width <= 8192, image.height <= 8192 else {
            guard let fallback else {
                throw ResourceError.rejected("save_visual_texture_decode_outside_profile")
            }
            let jpeg = try fallback(source)
            guard jpeg.count <= 16 * 1024 * 1024,
                  InventoryScanner.signature(Data(jpeg.prefix(16))) == "JPEG" else {
                throw ResourceError.rejected("save_visual_texture_fallback_output_outside_profile")
            }
            cache?.store(source: source, jpeg: jpeg)
            return jpeg
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else {
            throw ResourceError.rejected("save_visual_jpeg_destination_unavailable")
        }
        CGImageDestinationAddImage(destination, image,
            [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ResourceError.rejected("save_visual_jpeg_encode_failed")
        }
        let jpeg = output as Data
        guard InventoryScanner.signature(Data(jpeg.prefix(16))) == "JPEG" else {
            throw ResourceError.rejected("save_visual_jpeg_signature")
        }
        cache?.store(source: source, jpeg: jpeg)
        return jpeg
    }

    static func encodeTheoraObjectPayload(handle: UInt64, storage: ScriptStorage) throws -> Data {
        guard let movie = storage.movies[handle], let baseWord = storage.savedObjectBaseWords[handle],
              movie.blendMode == 0 else {
            throw ResourceError.rejected("save_theora_object_state_unsupported")
        }
        let name = movie.resourceName ?? ""
        let dosJapanese = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(0x0420))
        guard let nameBytes = name.data(using: dosJapanese, allowLossyConversion: false),
              String(data: nameBytes, encoding: dosJapanese) == name,
              nameBytes.count <= 127 else {
            throw ResourceError.rejected("save_theora_filename_outside_profile")
        }
        let placement = movie.placement ?? []
        let x = placement.indices.contains(0) ? placement[0] : 0
        let y = placement.indices.contains(1) ? placement[1] : 0
        let z = placement.indices.contains(2) ? placement[2] : 0
        let width = movie.size?.0 ?? 256
        let height = movie.size?.1 ?? 256
        var data = Data("objd".utf8)
        append(Int32(1), to: &data)
        append(baseWord, to: &data)
        append(Int32(0), to: &data)
        append(x, to: &data)
        append(y, to: &data)
        append(z, to: &data)
        append(width, to: &data)
        append(height, to: &data)
        data.append(UInt8(nameBytes.count))
        data.append(nameBytes)
        if nameBytes.count < 127 {
            data.append(contentsOf: repeatElement(UInt8(0), count: 127 - nameBytes.count))
        }
        append(movie.currentTimeTicks, to: &data)
        data.append(movie.playing ? 1 : 0)
        data.append(movie.enabled ? 1 : 0)
        append(movie.volume ?? 256, to: &data)
        append(movie.volumeTarget ?? 0, to: &data)
        data.append(movie.videoOnly ? 1 : 0)
        append(movie.inputMask, to: &data)
        append(movie.outputMask, to: &data)
        append(movie.blendMode, to: &data)
        data.append(movie.loop ? 1 : 0)
        data.append(contentsOf: repeatElement(UInt8(0), count: 13))
        data.append(movie.field125 ? 1 : 0)
        data.append(movie.textureFilter ?? 0)
        data.append(contentsOf: repeatElement(UInt8(0), count: 126))
        guard data.count == 12 + 0x141 else {
            throw ResourceError.rejected("save_theora_payload_size_mismatch")
        }
        return data
    }

    static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
    }
}

// Session-local cache for a host-supplied deterministic JPEG encoder. Keys
// compare the complete source bytes. Resource identity is checked before
// reaching this cache, and failed encodes are never retained.
package final class SaveVisualJPEGCache: @unchecked Sendable {
    private let lock = NSLock()
    private let byteLimit = 32 * 1024 * 1024
    private let entryLimit = 64
    private var entries: [Data: Data] = [:]
    private var order: [Data] = []
    private var bytes = 0
    let verifyHits = ProcessInfo.processInfo.environment["MANGEKYOU_VERIFY_SAVE_JPEG_CACHE"] == "1"

    func lookup(_ source: Data) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return entries[source]
    }

    func store(source: Data, jpeg: Data) {
        guard source.count <= byteLimit, jpeg.count <= byteLimit - source.count else { return }
        lock.lock()
        defer { lock.unlock() }
        guard entries[source] == nil else { return }
        let cost = source.count + jpeg.count
        while !order.isEmpty && (entries.count >= entryLimit || bytes > byteLimit - cost) {
            let oldest = order.removeFirst()
            if let old = entries.removeValue(forKey: oldest) {
                bytes -= oldest.count + old.count
            }
        }
        // Keep only the bytes accounted for by the limit, even for a slice.
        let key = source.withUnsafeBytes { Data($0) }
        entries[key] = jpeg
        order.append(key)
        bytes += cost
    }
}

// Checks are scoped to one save candidate. Repeated references may reuse a
// successful identity check, and every reused source is checked again before
// the candidate returns. A failed check is never cached.
final class SaveVisualResourceChecks {
    private struct Key: Hashable {
        let file: Data
        let source: String
        let offset: Int
        let length: Int
        let range: String
        let root: Data
    }
    private struct Entry {
        let location: ScriptLocation
        let repository: ScriptRepository
    }
    private var entries: [Key: Entry] = [:]
    private var hits = 0
    private var uncached = 0

    func check(_ location: ScriptLocation, repository: ScriptRepository,
               validate: () throws -> Void) throws {
        let key = Key(file: Data(location.sourceFile.utf8), source: location.sourceSHA256,
            offset: location.byteOffset, length: location.byteLength, range: location.rangeSHA256,
            root: Data(repository.directory.root.path.utf8))
        if entries[key] != nil {
            hits += 1
            return
        }
        try validate()
        if entries.count < 256 {
            entries[key] = Entry(location: location, repository: repository)
        } else {
            uncached += 1
        }
    }

    func verify() throws {
        try SaveWorkTrace.measure("save_resource_revalidate") {
            for entry in entries.values {
                try SaveVisualObjectEncoder.validateSerializedResource(entry.location, repository: entry.repository)
            }
        }
        if SaveWorkTrace.active {
            let receipt: [String: Any] = ["hits": hits, "verifiedSources": entries.count, "uncached": uncached]
            if let data = try? JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys]) {
                FileHandle.standardError.write(Data("story_resource_checks=".utf8) + data + Data([10]))
            }
        }
    }
}
