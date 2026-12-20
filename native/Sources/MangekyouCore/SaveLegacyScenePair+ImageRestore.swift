import Foundation

extension SaveLegacyScenePair.Scene {
    func restoreImage(in state: Data, forButton: Bool = false,
                      resolve: SaveLegacyVariableArrays.ImageResolver) throws -> ScriptStorage.ImageObject {
        let fixed = try fixedRecord.verifiedBytes(in: state)
        let restoredGeneratorRequests = try LegacyV5GeneratorStateCandidate.restoredTGeneratorRequests(
            from: transitionRecords.map { try $0.verifiedBytes(in: state) })
        guard inlineInputs.dropFirst().allSatisfy({ $0.length == 0 }),
              names.allSatisfy({ $0.length == 0 }), capturedImages.allSatisfy({ $0 == nil }),
              layerImages.count == 32,
              forButton || layerNameGroups[0].allSatisfy({ $0.length == 0 }),
              drawGate <= 1, enableFlag <= 1, placement.duration == 0, placement.remainingTicks == 0,
              placement.start == placement.current, placement.target == placement.current,
              let alpha = UInt8(exactly: opacity.current), let origin = UInt8(exactly: opacity.start),
              let target = UInt8(exactly: opacity.target), opacity.remainingTicks >= 0,
              opacity.duration >= opacity.remainingTicks else { throw ResourceError.rejected("legacy_image_scene_unrestored") }
        var residue = Array(fixed)
        func consume(_ offset: Int, _ length: Int) {
            residue.replaceSubrange(offset..<(offset + length), with: repeatElement(0, count: length))
        }
        func word(at offset: Int) -> Int32 {
            Int32(littleEndian: fixed.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: offset, as: Int32.self)
            })
        }
        func clocks(at offset: Int) -> [Int32] {
            SaveLayerClockWords.runtimeFloatBitPatterns(fromSavedWords:
                (0..<256).map { word(at: offset + 4 * $0) })
        }
        let restoredImageVolume = word(at: 0x002)
        consume(0x002, 4)
        let buttonVolumeType: Int32? = forButton ? word(at: 0x8b0) : nil
        if forButton {
            consume(0x8b0, 4)
            consume(0x97b, 16 + 4 * 0x40)
            Self.consumeButtonExtendedValues(consume)
        }
        let restoredGeneratorFilters: [String]
        if transitionList.length == 0 {
            guard listedTransitionRecords.isEmpty else {
                throw ResourceError.rejected("legacy_image_generator_filter_state_unrestored")
            }
            restoredGeneratorFilters = []
        } else {
            let descriptor = try transitionList.cp932Text(in: state)
            let filters = descriptor.split(separator: "\\", omittingEmptySubsequences: false).map(String.init)
            guard LegacyV5GeneratorStateCandidate.supportsPlainFilterRequests(filters),
                  listedTransitionRecords.count == filters.count,
                  try listedTransitionRecords.allSatisfy({
                      try $0.verifiedBytes(in: state) == LegacyV5GeneratorStateCandidate.defaultFilterRecord
                  }) else {
                throw ResourceError.rejected("legacy_image_generator_filter_state_unrestored")
            }
            restoredGeneratorFilters = filters
        }
        var extendedScalarValues: [Int: Float] = [:]
        for index in 0..<32 {
            let scalar = Float(bitPattern: UInt32(bitPattern: word(at: 0xdc4 + index * 4)))
            guard scalar.isFinite else {
                throw ResourceError.rejected("legacy_image_scene_extended_scalar_outside_profile")
            }
            if scalar != 0 { extendedScalarValues[index] = scalar }
        }
        for offset in [0xc4e, 0xc52, 0xc56, 0xc5a, 0xc5e, 0xc62, 0xee6, 0xeea, 0xeee] {
            guard residue[offset..<(offset+4)].elementsEqual([100,0,0,0]) else { throw ResourceError.rejected("legacy_image_scale_unrestored") }
            consume(offset, 4)
        }
        let savedColorMultiply = word(at: 0xe92)
        let savedColorAdd = word(at: 0xe9e)
        guard (0...0x00ff_ffff).contains(savedColorMultiply),
              (0...0x00ff_ffff).contains(savedColorAdd),
              [0xe8a, 0xe8e, 0xe92].allSatisfy({ word(at: $0) == savedColorMultiply }),
              [0xe96, 0xe9a, 0xe9e].allSatisfy({ word(at: $0) == savedColorAdd }) else {
            throw ResourceError.rejected("legacy_image_color_transition_unrestored")
        }
        for offset in [0xe8a, 0xe8e, 0xe92, 0xe96, 0xe9a, 0xe9e] { consume(offset, 4) }
        let savedInputMask = word(at: 0xa93)
        let savedOutputMask = word(at: 0xa97)
        consume(0xa93, 4)
        consume(0xa97, 4)
        let savedRuntimeSpeedWord = fixed.withUnsafeBytes {
            Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 0xc3d, as: Int32.self))
        }
        let savedTabParameter = fixed.withUnsafeBytes {
            Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 0xc42, as: Int32.self))
        }
        let savedVTNWord = fixed.withUnsafeBytes {
            Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 0xc46, as: Int32.self))
        }
        let savedBlendMode = word(at: 0xdf4)
        let savedTextureFilter = Int32(fixed[0xdf8])
        let savedDrawChannel = word(at: 0x81e)
        let savedAlignmentX = word(at: 0xa8b)
        let savedAlignmentY = word(at: 0xa8f)
        let savedSPX = fixed.withUnsafeBytes {
            Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 0xa9b, as: Int32.self))
        }
        let savedSPY = fixed.withUnsafeBytes {
            Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 0xa9f, as: Int32.self))
        }
        let nativeRuntimeActionSpeed = max(0, savedRuntimeSpeedWord)
        let nativeVtnValue = savedVTNWord == 0 ? Int32(2) : savedVTNWord &- 1
        guard nativeRuntimeActionSpeed <= 3_000 else {
            throw ResourceError.rejected("legacy_image_scene_runtime_speed_outside_profile")
        }
        guard (0...3).contains(savedDrawChannel) else {
            throw ResourceError.rejected("legacy_image_scene_draw_channel_outside_profile")
        }
        consume(0xc3d, 4)
        consume(0xc42, 4)
        consume(0xc46, 4)
        consume(0xdc4, 32 * 4)
        consume(0xdf4, 4)
        consume(0xdf8, 1)
        consume(0x81e, 4)
        consume(0xa8b, 8)
        consume(0xa9b, 8)
        consume(0, 2)
        consume(0x80a, 16)
        consume(0x822, 1 + inlineInputs[0].length)
        consume(0x94a, 48)
        consume(0xdf2, 2)
        let path = try inlineInputs[0].cp932Text(in: state)
        var image: ScriptStorage.ImageObject
        if path.isEmpty {
            image = ScriptStorage.ImageObject()
        } else {
            image = try resolve(path)
        }
        for (index, record) in layerImages.enumerated() {
            let name = try record.name.cp932Text(in: state)
            let payload = try record.payload.verifiedBytes(in: state)
            guard payload.count <= 16 * 1024 * 1024,
                  try encodeScriptCP932(name).count <= Int(UInt16.max),
                  !name.contains("\0"),
                  !name.isEmpty || payload.isEmpty,
                  payload.isEmpty || InventoryScanner.signature(Data(payload.prefix(16))) == "JPEG" else {
                throw ResourceError.rejected("legacy_image_layer_record_unrestored")
            }
            guard !name.isEmpty else { continue }
            let slot = Int32(index)
            image.boundImageNames[slot] = name
            if !payload.isEmpty {
                let digest = payload.sha256Hex
                image.boundImages[slot] = ScriptLocation(
                    sourceFile: "saved-layer/\(digest).jpg", sourceSHA256: digest,
                    byteOffset: 0, byteLength: payload.count, rangeSHA256: digest, lineNumber: 1)
            }
        }
        var restoredFilterOverrides: [Int32: String] = [:]
        for (index, reference) in layerNameGroups[1].enumerated() {
            let value = try reference.cp932Text(in: state)
            guard value.utf8.count <= 8192, !value.contains("\0") else {
                throw ResourceError.rejected("legacy_image_filter_override_name_unrestored")
            }
            if !value.isEmpty { restoredFilterOverrides[Int32(index)] = value }
        }
        let flags = Array(try layerFlags.verifiedBytes(in: state))
        if image.hasExtendedContainerMetadata {
            let action = word(at: 6)
            let elapsed = word(at: 0xee2)
            guard (0..<2).contains(action), elapsed >= 0, flags.allSatisfy({ $0 <= 1 }) else {
                throw ResourceError.rejected("legacy_image_motion_state_unrestored")
            }
            image.selectNativeMotion(action, at: 0, rowFlags: flags)
            image.savedLayerTimeSnapshot = .init(times: clocks(at: 0x00a), auxiliary: clocks(at: 0x40a), visualTick: 0)
            image.motionElapsedBeforeSpeedChange = Int64(elapsed) * 100
            consume(6, 4 + 512 * 4)
            consume(0xee2, 4)
        } else if image.canUseStandaloneVideoClock, image.memberCount == 1,
                  word(at: 6) == 0, word(at: 0xee2) >= 0, flags.count == 256,
                  flags.allSatisfy({ $0 <= 1 }) {
            let elapsed = word(at: 0xee2)
            image.nativeRuntimeActionSpeed = nativeRuntimeActionSpeed
            image.animationSpeed = nativeRuntimeActionSpeed == 0 ? 100 : nativeRuntimeActionSpeed
            image.selectNativeMotion(0, at: 0, rowFlags: flags)
            image.savedLayerTimeSnapshot = .init(times: clocks(at: 0x00a), auxiliary: clocks(at: 0x40a), visualTick: 0)
            image.motionElapsedBeforeSpeedChange = Int64(elapsed) * 100
            guard image.standaloneVideoLayerTick(at: 0) != nil else {
                throw ResourceError.rejected("legacy_image_standalone_video_clock_unrestored")
            }
            consume(6, 4 + 512 * 4)
            consume(0xee2, 4)
        } else if image.resource != nil, !image.isTheoraResource, image.memberCount == 1,
                  word(at: 6) == 0, word(at: 0xee2) == 0, flags.count == 256,
                  flags.allSatisfy({ $0 <= 1 }),
                  (0..<256).allSatisfy({ word(at: 0x00a + 4 * $0) == 0 && word(at: 0x40a + 4 * $0) == 0 }) {
            // The native one-member path never advances its layer clocks after m,0.
            image.selectNativeMotion(0, at: 0, rowFlags: flags)
            image.savedLayerTimeSnapshot = .init(times: clocks(at: 0x00a),
                auxiliary: clocks(at: 0x40a), visualTick: 0)
            image.motionElapsedBeforeSpeedChange = 0
            consume(6, 4 + 512 * 4)
            consume(0xee2, 4)
        } else if path.isEmpty, word(at: 6) == 0, word(at: 0xee2) == 0,
                  flags == Array(repeating: UInt8(1), count: 256),
                  (0..<256).allSatisfy({ word(at: 0x00a + 4 * $0) == 0 && word(at: 0x40a + 4 * $0) == 0 }) {
            // Blank TImage construction leaves no action clocks; its 256 live
            // auxiliary flags retain the manager's all-one default.
            image.layerAuxiliaryFlags = flags
            consume(6, 4 + 512 * 4)
            consume(0xee2, 4)
        } else if flags.contains(where: { $0 != 0 }) {
            throw ResourceError.rejected("legacy_image_scene_unrestored")
        }
        // FUN_00514e94 seeds the native image scalar at scene +0xc30.
        // Match the writer's exact constructor-value check; leave other values
        // in residue so unmodeled state still stops restoration.
        if word(at: 0xc30) == 100 { consume(0xc30, 4) }
        // FUN_00514e94 seeds hidden coordinates at scene +0x932/+0x936.
        // Match the writer's exact constructor-value guard; other values stay
        // visible to the residue check and remain unsupported.
        for offset in [0x932, 0x936] where word(at: offset) == -10_000 {
            consume(offset, 4)
        }
        // FUN_00514e94 restores these constructor flags after clearing the
        // scene block. Accept only the exact default values mirrored by the
        // writer; other byte values remain visible to the residue check.
        for (offset, value) in [(0x97a, UInt8(1)), (0xe45, UInt8(1))]
            where fixed[offset] == value {
            consume(offset, 1)
        }
        guard residue.allSatisfy({ $0 == 0 }) else {
            let offset = residue.firstIndex(where: { $0 != 0 }) ?? -1
            let remaining = residue.count(where: { $0 != 0 })
            throw ResourceError.rejected("legacy_image_fixed_state_unrestored:" +
                "offset=0x\(String(offset, radix: 16)):remaining_nonzero=\(remaining)")
        }
        image.enabled = enableFlag != 0
        image.savedDrawGate = drawGate != 0
        image.volume = restoredImageVolume
        image.volumeType = buttonVolumeType
        image.inputMask = savedInputMask
        image.outputMask = savedOutputMask
        image.nativeTabParameter = savedTabParameter
        image.nativeVtnValue = nativeVtnValue
        image.nativeRuntimeActionSpeed = nativeRuntimeActionSpeed
        image.extendedScalarValues = extendedScalarValues
        image.blendMode = savedBlendMode
        image.textureFilter = savedTextureFilter
        image.drawChannel = savedDrawChannel
        image.alignment = (savedAlignmentX, savedAlignmentY)
        // `mm` mode/strength is outside the V5 scene copy window; resolver defaults after load are inferred.
        image.motion = nil
        image.animationSpeed = nativeRuntimeActionSpeed == 0 ? 100 : nativeRuntimeActionSpeed
        image.hasIndependentActionClock = image.hasIndependentActionClock || image.animationSpeed != 100
        let savedColorDuration = word(at: 0x976)
        guard savedColorDuration >= 0 else {
            throw ResourceError.rejected("legacy_image_color_duration_unrestored")
        }
        image.colorMultiply = savedColorMultiply
        image.colorAdd = savedColorAdd
        image.colorRequest = (Int32(target), savedColorMultiply, 0, savedColorDuration, savedColorAdd)
        image.colorRepeatCount = nil
        image.colorTransitionActive = false
        image.colorTransitionChangesRGB = false
        image.title03ColorSceneState = true
        image.generatorRequests = restoredGeneratorRequests
        image.generatorFilterRequests = restoredGeneratorFilters
        image.filterOverrides = restoredFilterOverrides
        image.nativeSPParameters = savedSPX == 0 && savedSPY == 0 ? nil : SIMD2(savedSPX, savedSPY)
        image.placement = placement.current
        image.immediateOpacity = opacity.duration == 0 ? alpha : origin
        if opacity.duration > 0 {
            image.opacityEndpoint = (target, opacity.remainingTicks, opacity.duration, 0)
        }
        guard image.presentedOpacity == alpha else { throw ResourceError.rejected("legacy_image_opacity_sample_mismatch") }
        return image
    }
}
