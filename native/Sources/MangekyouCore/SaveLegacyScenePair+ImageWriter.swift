import Foundation

extension SaveLegacyScenePair.Scene {
    /// Candidate mapping: the third-title fo setter writes +0x1fc+4*slot,
    /// which FUN_00512460 serializes as the second 32-string name group.
    private func replacingFilterOverrideNameGroup(in output: Data, state: Data,
                                                   sceneStart: Int,
                                                   overrides: [Int32: String]) throws -> Data {
        guard layerNameGroups.count == 2, layerNameGroups[1].count == 32,
              overrides.keys.allSatisfy({ (0..<32).contains($0) }) else {
            throw ResourceError.rejected("legacy_scene_filter_override_slot_shape")
        }
        let group = layerNameGroups[1]
        let groupStart = group[0].decodedOffset - sceneStart - 2
        var groupEnd = groupStart
        for reference in group {
            guard reference.decodedOffset - sceneStart == groupEnd + 2 else {
                throw ResourceError.rejected("legacy_scene_filter_override_group_layout")
            }
            groupEnd += 2 + reference.length
        }
        guard groupStart >= 0x12a8, groupStart <= groupEnd, groupEnd <= output.count else {
            throw ResourceError.rejected("legacy_scene_filter_override_group_bounds")
        }
        var encodedGroup = Data()
        for index in 0..<32 {
            let value = overrides[Int32(index)] ?? ""
            let bytes = try encodeScriptCP932(value)
            guard bytes.count <= 8192, !bytes.contains(0),
                  let length = UInt16(exactly: bytes.count),
                  encodedGroup.count <= SaveEnvelope.maxFileBytes - 2 - bytes.count else {
                throw ResourceError.rejected("legacy_scene_filter_override_name_bounds")
            }
            withUnsafeBytes(of: length.littleEndian) { encodedGroup.append(contentsOf: $0) }
            encodedGroup.append(bytes)
        }
        guard output.count - (groupEnd - groupStart) <= SaveEnvelope.maxFileBytes - encodedGroup.count else {
            throw ResourceError.rejected("legacy_scene_filter_override_size_limit")
        }
        var result = output
        result.replaceSubrange(groupStart..<groupEnd, with: encodedGroup)
        return result
    }

    private func replacingLayerImageRecords(in output: Data, state: Data,
                                             sceneStart: Int,
                                             layers: [(name: String, payload: Data)]) throws -> Data {
        guard layers.count == 32, layerImages.count == 32 else {
            throw ResourceError.rejected("legacy_scene_layer_image_slot_shape")
        }
        let layerStart = layerImages[0].name.decodedOffset - sceneStart - 2
        var layerEnd = layerStart
        for record in layerImages {
            guard record.name.decodedOffset - sceneStart == layerEnd + 2,
                  record.name.length >= 0,
                  record.payload.decodedOffset - sceneStart == layerEnd + 2 + record.name.length + 4 else {
                throw ResourceError.rejected("legacy_scene_layer_image_layout")
            }
            _ = try record.name.verifiedBytes(in: state)
            _ = try record.payload.verifiedBytes(in: state)
            layerEnd = record.payload.decodedOffset - sceneStart + record.payload.length
        }
        guard layerStart >= 0x12a8, layerStart <= layerEnd, layerEnd <= output.count else {
            throw ResourceError.rejected("legacy_scene_layer_image_bounds")
        }
        var encoded = Data()
        func append(_ bytes: Data) throws {
            guard encoded.count <= SaveEnvelope.maxFileBytes,
                  bytes.count <= SaveEnvelope.maxFileBytes - encoded.count else {
                throw ResourceError.rejected("legacy_scene_layer_image_size_limit")
            }
            encoded.append(bytes)
        }
        for layer in layers {
            let name = try encodeScriptCP932(layer.name)
            guard !name.contains(0), let nameLength = UInt16(exactly: name.count),
                  layer.payload.count <= 16 * 1024 * 1024,
                  let payloadLength = Int32(exactly: layer.payload.count),
                  !layer.name.isEmpty || layer.payload.isEmpty,
                  layer.payload.isEmpty || InventoryScanner.signature(Data(layer.payload.prefix(16))) == "JPEG" else {
                throw ResourceError.rejected("legacy_scene_layer_image_record_bounds")
            }
            withUnsafeBytes(of: nameLength.littleEndian) { encoded.append(contentsOf: $0) }
            try append(name)
            withUnsafeBytes(of: payloadLength.littleEndian) { encoded.append(contentsOf: $0) }
            try append(layer.payload)
        }
        guard output.count - (layerEnd - layerStart) <= SaveEnvelope.maxFileBytes - encoded.count else {
            throw ResourceError.rejected("legacy_scene_layer_image_size_limit")
        }
        var result = output
        result.replaceSubrange(layerStart..<layerEnd, with: encoded)
        return result
    }

    private typealias ActionClock = (selectedMember: Int32, elapsedTicks: Int32, flags: [UInt8],
                                     times: [Int32], auxiliary: [Int32])

    private func savedActionClock(for image: ScriptStorage.ImageObject, at currentVisualTick: Int64) throws
        -> (standalone: Bool, action: ActionClock?) {
        var standaloneVideoClockState = false
        let extendedActionState: ActionClock?
        if image.hasExtendedContainerMetadata {
            let snapshot = image.savedLayerTimeSnapshot
            let flags = image.layerAuxiliaryFlags
            let actionClockIssues: [(String, Bool)] = [
                ("theora_resource", image.isTheoraResource),
                ("selected_member_missing", image.selectedMember == nil),
                ("selected_member_range", image.selectedMember.map { !(0..<2).contains($0) } ?? false),
                ("motion_start_tick_missing", image.motionStartTick == nil),
                ("independent_action_clock", image.hasIndependentActionClock &&
                    image.nativeRuntimeActionSpeed == nil),
                ("restored_threshold", image.restoredMotionThreshold != nil),
                ("restored_remainder", image.restoredMotionRemainder != 0),
                ("layer_clock_remainder", image.layerClockRemainder != 0),
                ("layer_flags_missing", flags == nil),
                ("layer_flags_count", flags != nil && flags?.count != 256),
                ("layer_flags_value", flags?.contains(where: { $0 > 1 }) == true),
                ("layer_snapshot_missing", snapshot == nil),
                ("layer_snapshot_tick", snapshot != nil && snapshot?.visualTick != currentVisualTick),
                ("layer_snapshot_shape", snapshot != nil &&
                    (snapshot?.times.count != 256 || snapshot?.auxiliary.count != 256))
            ]
            let actionClockIssueCodes = actionClockIssues.filter { $0.1 }.map(\.0)
            if !actionClockIssueCodes.isEmpty {
                var diagnostics = actionClockIssueCodes
                if let speed = image.playbackSpeed {
                    diagnostics.append("playback_speed_field_set")
                    diagnostics.append(speed == 100 ? "playback_speed_default" : "playback_speed_nondefault")
                }
                if let speed = image.animationSpeed {
                    diagnostics.append("animation_speed_field_set")
                    diagnostics.append(speed == 100 ? "animation_speed_default" : "animation_speed_nondefault")
                }
                let filterDigests = image.filterOverrides.keys.sorted().compactMap { slot -> String? in
                    guard let descriptor = image.filterOverrides[slot] else { return nil }
                    return "\(slot)=\(Data(descriptor.utf8).sha256Hex)"
                }.joined(separator: ",")
                let resource = image.resource
                let elapsed = image.motionElapsedHundredths(at: currentVisualTick).map(String.init) ?? "none"
                let sourceFile = resource?.sourceFile ?? "none"
                let sourceSHA256 = resource?.sourceSHA256 ?? "none"
                let selectedMember = image.selectedMember.map { String($0) } ?? "none"
                let snapshotTick = snapshot.map { String($0.visualTick) } ?? "none"
                let flagCount = flags.map { String($0.count) } ?? "none"
                let reasonCodes = diagnostics.joined(separator: "+")
                let details = [
                    "legacy_abmp_action_clock_rejected=1",
                    "source_file=\(sourceFile)", "source_sha256=\(sourceSHA256)",
                    "member=\(selectedMember)", "member_count=\(String(describing: image.memberCount))",
                    "enabled=\(image.enabled)", "extended=\(image.hasExtendedContainerMetadata)",
                    "bound_count=\(image.boundImages.count)", "filter_sha256=\(filterDigests)",
                    "elapsed_hundredths=\(elapsed)", "visual_tick=\(currentVisualTick)",
                    "snapshot_tick=\(snapshotTick)", "layer_flags_count=\(flagCount)",
                    "reasons=\(reasonCodes)"
                ].joined(separator: " ") + "\n"
                FileHandle.standardError.write(Data(details.utf8))
                throw ResourceError.rejected("legacy_scene_abmp_action_clock_candidate_outside_profile_" +
                    diagnostics.joined(separator: "_and_"))
            }
            guard let selectedMember = image.selectedMember, let savedFlags = flags,
                  let savedSnapshot = snapshot,
                  let elapsedHundredths = image.motionElapsedHundredths(at: currentVisualTick) else {
                throw ResourceError.rejected("legacy_scene_abmp_action_clock_candidate_unresolved")
            }
            guard elapsedHundredths >= 0 else {
                throw ResourceError.rejected("legacy_scene_abmp_action_clock_candidate_negative_elapsed")
            }
            guard elapsedHundredths.isMultiple(of: 100) else {
                throw ResourceError.rejected("legacy_scene_abmp_action_clock_candidate_fractional_elapsed")
            }
            guard let elapsedTicks = Int32(exactly: elapsedHundredths / 100) else {
                throw ResourceError.rejected("legacy_scene_abmp_action_clock_candidate_elapsed_range")
            }
            extendedActionState = (selectedMember, elapsedTicks, savedFlags,
                try SaveLayerClockWords.savedWords(fromRuntimeFloatBitPatterns: savedSnapshot.times),
                try SaveLayerClockWords.savedWords(fromRuntimeFloatBitPatterns: savedSnapshot.auxiliary))
        } else if image.canUseStandaloneVideoClock, !image.hasExtendedContainerMetadata,
                  image.memberCount == 1, image.selectedMember == 0,
                  let savedFlags = image.layerAuxiliaryFlags, savedFlags.count == 256,
                  savedFlags.allSatisfy({ $0 <= 1 }),
                  let savedSnapshot = image.savedLayerTimeSnapshot,
                  savedSnapshot.visualTick == currentVisualTick,
                  savedSnapshot.times.count == 256, savedSnapshot.auxiliary.count == 256,
                  let elapsedHundredths = image.motionElapsedHundredths(at: currentVisualTick),
                  elapsedHundredths >= 0, elapsedHundredths.isMultiple(of: 100),
                  let elapsedTicks = Int32(exactly: elapsedHundredths / 100),
                  image.standaloneVideoLayerTick(at: currentVisualTick) != nil {
            // The standalone Theora candidate is limited to its verified first-layer loop clock.
            standaloneVideoClockState = true
            extendedActionState = (0, elapsedTicks, savedFlags,
                try SaveLayerClockWords.savedWords(fromRuntimeFloatBitPatterns: savedSnapshot.times),
                try SaveLayerClockWords.savedWords(fromRuntimeFloatBitPatterns: savedSnapshot.auxiliary))
        } else if !image.isTheoraResource, image.resource != nil, image.memberCount == 1,
                  image.selectedMember == 0, image.motionStartTick != nil,
                  !image.hasIndependentActionClock, image.motionElapsedBeforeSpeedChange >= 0,
                  image.restoredMotionThreshold == nil, image.restoredMotionRemainder == 0,
                  image.layerClockRemainder == 0, (image.playbackSpeed ?? 100) == 100,
                  (image.animationSpeed ?? 100) == 100,
                  let snapshot = image.savedLayerTimeSnapshot,
                  snapshot.visualTick == currentVisualTick, snapshot.times.count == 256,
                  snapshot.auxiliary.count == 256,
                  snapshot.times.allSatisfy({ $0 == 0 }), snapshot.auxiliary.allSatisfy({ $0 == 0 }),
                  let flags = image.layerAuxiliaryFlags, flags.count == 256,
                  flags.allSatisfy({ $0 <= 1 }) {
            // FUN_005131e4 stores the selected member at scene +0x6. A one-frame
            // member-zero selection has no advancing image clock; FUN_004f25e4
            // resets its layer clocks to zero. Elapsed time carried across a
            // playback-speed assignment does not affect this single frame.
            extendedActionState = (0, 0, flags,
                try SaveLayerClockWords.savedWords(fromRuntimeFloatBitPatterns: snapshot.times),
                try SaveLayerClockWords.savedWords(fromRuntimeFloatBitPatterns: snapshot.auxiliary))
        } else {
            guard image.selectedMember == nil, image.motionStartTick == nil else {
                let snapshot = image.savedLayerTimeSnapshot
                let nameSHA256 = image.resourceName.map { Data($0.utf8).sha256Hex } ?? "none"
                let resourceSHA256 = image.resource?.sourceSHA256 ?? "none"
                let nonzeroTimes = snapshot?.times.filter { $0 != 0 }.count ?? -1
                let nonzeroAuxiliary = snapshot?.auxiliary.filter { $0 != 0 }.count ?? -1
                let flagCount = image.layerAuxiliaryFlags?.count ?? -1
                let invalidFlagCount = image.layerAuxiliaryFlags?.filter { $0 > 1 }.count ?? -1
                let issue = image.isTheoraResource
                    ? "legacy_scene_standalone_video_clock_outside_profile" : "legacy_scene_action_state_requires_abmp_container"
                throw ResourceError.rejected(issue +
                    ":resource_name_sha256=\(nameSHA256):resource_sha256=\(resourceSHA256)" +
                    ":members=\(image.memberCount):extended=\(image.hasExtendedContainerMetadata ? 1 : 0)" +
                    ":theora=\(image.isTheoraResource ? 1 : 0):video_duration=\(image.standaloneVideoDuration ?? -1)" +
                    ":standalone_tick=\(image.standaloneVideoLayerTick(at: currentVisualTick).map(String.init) ?? "none")" +
                    ":selected=\(image.selectedMember.map(String.init) ?? "none")" +
                    ":motion_start=\(image.motionStartTick.map(String.init) ?? "none")" +
                    ":snapshot_tick=\(snapshot.map { String($0.visualTick) } ?? "none")" +
                    ":snapshot_shape=\(snapshot.map { "\($0.times.count)x\($0.auxiliary.count)" } ?? "none")" +
                    ":nonzero_times=\(nonzeroTimes):nonzero_auxiliary=\(nonzeroAuxiliary)" +
                    ":layer_flags=\(flagCount):invalid_layer_flags=\(invalidFlagCount)"
                )
            }
            extendedActionState = nil
        }
        return (standaloneVideoClockState, extendedActionState)
    }

    /// Rebuild the mapped V5 image header while preserving its complete scene tail.
    /// ABMP12 action clocks require their action, flags and clock snapshot. A
    /// single-member non-ABMP selection is supported only at member zero with
    /// zero layer clocks and a complete binary auxiliary-flag snapshot.
    func replacingSimpleImageState(in state: Data, image: ScriptStorage.ImageObject,
                                   sourceName: String, hasActivePlacementTransition: Bool,
                                   allowButtonVolumeTypeCandidate: Bool = false,
                                   currentVisualTick: Int64 = 0,
                                   layerImageCandidates: [(name: String, payload: Data)]? = nil) throws -> Data {
        let start = fixedRecord.decodedOffset
        let fixedEnd = start + 0x12a8
        guard state.count <= SaveEnvelope.maxFileBytes, fixedRecord.length == 0x12a8,
              start >= 0, fixedEnd <= nextDecodedOffset, nextDecodedOffset <= state.count else {
            throw ResourceError.rejected("legacy_scene_image_layout_bounds_outside_profile")
        }
        let donorFixed = try fixedRecord.verifiedBytes(in: state)
        let serializedLayerImages = layerImageCandidates ??
            Array(repeating: (name: "", payload: Data()), count: 32)
        guard serializedLayerImages.count == 32 else {
            throw ResourceError.rejected("legacy_scene_layer_image_slot_shape")
        }
        if let layerImageCandidates {
            let expectedNames = Set(image.boundImageNames.filter { !$0.value.isEmpty }.keys)
            let candidateNames = Set(layerImageCandidates.enumerated().compactMap {
                $0.element.name.isEmpty ? nil : Int32($0.offset)
            })
            let expectedPayloads = Set(image.boundImages.keys)
            let candidatePayloads = Set(layerImageCandidates.enumerated().compactMap {
                $0.element.payload.isEmpty ? nil : Int32($0.offset)
            })
            guard expectedNames == candidateNames, expectedPayloads == candidatePayloads else {
                throw ResourceError.rejected("legacy_scene_layer_image_live_mapping_mismatch")
            }
        }
        func donorWord(at offset: Int) -> Int32 {
            Int32(littleEndian: donorFixed.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: offset, as: Int32.self)
            })
        }
        // FUN_005131bc stores g2 names in the image filter list. The V5 writer
        // serializes its descriptor and one default TGenerator per plain name;
        // parameterized descriptors and mode clocks stay outside this subset.
        let title03GeneratorRequestsState =
            LegacyV5GeneratorStateCandidate.supportsTGeneratorRequests(image.generatorRequests)
        let title03PlainGeneratorFilterState = image.generatorFilterModeClock == nil &&
            ((image.generatorFilterRequests.isEmpty && transitionList.length == 0 &&
                listedTransitionRecords.isEmpty) ||
                LegacyV5GeneratorStateCandidate.supportsPlainFilterRequests(image.generatorFilterRequests))
        let title03GeneratorTailState = image.generatorFilterModeClock == nil &&
            title03GeneratorRequestsState && title03PlainGeneratorFilterState &&
            (!image.generatorRequests.isEmpty || !image.generatorFilterRequests.isEmpty)
        let sceneStructureIssues: [(String, Bool)] = [
            ("inline_input_count", inlineInputs.count != 8),
            ("name_count", names.count != 16),
            ("capture_count", capturedImages.count != 8),
            ("layer_image_count", layerImages.count != 32),
            ("layer_name_group_count", layerNameGroups.count != 2 ||
                !layerNameGroups.allSatisfy({ $0.count == 32 })),
            ("transition_record_count", transitionRecords.count != 4),
            ("inline_inputs", !inlineInputs.dropFirst().allSatisfy({ $0.length == 0 })),
            ("names", !names.allSatisfy({ $0.length == 0 })),
            ("captured_images", !capturedImages.allSatisfy({ $0 == nil })),
            ("first_layer_name_group", layerNameGroups.first.map { group in
                !group.allSatisfy({ $0.length == 0 })
            } ?? true),
            ("layer_flag_length", layerFlags.length != 256),
            ("transition_list", !title03PlainGeneratorFilterState &&
                (transitionList.length != 0 || !listedTransitionRecords.isEmpty))
        ]
        if let issue = sceneStructureIssues.first(where: { $0.1 })?.0 {
            throw ResourceError.rejected("legacy_scene_image_state_outside_profile_\(issue)")
        }
        let (standaloneVideoClockState, extendedActionState) = try savedActionClock(
            for: image, at: currentVisualTick)
        // Third-title FUN_00512460/FUN_00511af4 serialize only 0x12a8 bytes beginning at image+0x304.
        // The `mm` mode/strength fields at image+0x2bd/+0x2cf lie before that block;
        // omitting them and restoring the resolver's default is an inferred candidate.
        let title03StaticColorScene = image.title03ColorSceneState &&
            image.colorRequest?.duration == 0 && image.colorRequest?.repeats == 0 &&
            image.colorRepeatCount == nil && image.opacityEndpoint == nil &&
            !image.colorTransitionActive && image.colorTransitionChangesRGB != true &&
            image.colorRequest?.alpha == Int32(image.immediateOpacity) &&
            image.colorRequest?.multiply == (image.colorMultiply ?? 0x00ff_ffff) &&
            image.colorRequest?.add == (image.colorAdd ?? 0)
        let title03Multiply = image.colorMultiply ?? 0x00ff_ffff
        let title03Add = image.colorAdd ?? 0
        // FUN_00513634 writes the image volume at image+0x306. The V5 scene
        // copy begins at image+0x304; the separate child-pointer write is not
        // mapped into this scene block.
        // FUN_00514e94 calls FUN_00513634 with 0x100 for the shared
        // TImage/TButton constructor. A TButton with no explicit `vol` keeps
        // that constructor default; the mapped message profile remains zero.
        let savedVolume = donorWord(at: 0x002)
        let title03ImageVolumeState = image.volume != nil || savedVolume == 0 ||
            (allowButtonVolumeTypeCandidate && savedVolume == 0x100)
        guard !title03StaticColorScene ||
            ((0...0x00ff_ffff).contains(title03Multiply) && (0...0x00ff_ffff).contains(title03Add)) else {
            throw ResourceError.rejected("legacy_scene_image_color_outside_profile")
        }
        let imageStateIssues: [(String, Bool)] = [
            ("active_placement_transition", hasActivePlacementTransition),
            ("bound_images", layerImageCandidates == nil && !image.boundImages.isEmpty),
            ("bound_image_names", layerImageCandidates == nil && !image.boundImageNames.isEmpty),
            ("generator_requests", !image.generatorRequests.isEmpty && !title03GeneratorRequestsState),
            ("generator_filter_requests", !image.generatorFilterRequests.isEmpty && !title03PlainGeneratorFilterState),
            ("generator_filter_mode_clock", image.generatorFilterModeClock != nil),
            ("theora_resource", image.isTheoraResource && !standaloneVideoClockState),
            ("saved_placement_mode", image.savedPlacementMode != nil),
            ("saved_placement_strength", image.savedPlacementStrength != nil),
            ("color_request", image.colorRequest != nil && !title03StaticColorScene),
            ("color_multiply", image.colorMultiply != nil && !title03StaticColorScene),
            ("color_add", image.colorAdd != nil && !title03StaticColorScene),
            ("color_repeat_count", image.colorRepeatCount != nil),
            ("color_transition", image.colorTransitionActive),
            ("mi_flag", image.miFlag != 0),
            ("tab_order", image.tabOrder != nil),
            ("playback_speed", image.playbackSpeed != nil && image.playbackSpeed != 100),
            ("animation_speed", image.animationSpeed != nil && image.animationSpeed != 100 &&
                image.nativeRuntimeActionSpeed == nil),
            ("volume", !title03ImageVolumeState),
            ("volume_type", !allowButtonVolumeTypeCandidate && image.volumeType != nil && image.volumeType != 0)
        ]
        let imageStateIssueCodes = imageStateIssues.filter { $0.1 }.map(\.0)
        if !imageStateIssueCodes.isEmpty {
            var diagnosticCodes = imageStateIssueCodes
            if !image.generatorFilterRequests.isEmpty && !title03PlainGeneratorFilterState {
                diagnosticCodes.append(contentsOf: LegacyV5GeneratorStateCandidate.unsupportedFilterShapeReasons(
                    image.generatorFilterRequests))
            }
            throw ResourceError.rejected("legacy_scene_image_state_outside_profile_" +
                diagnosticCodes.joined(separator: "_and_"))
        }
        let originalLayerFlags = try layerFlags.verifiedBytes(in: state)
        let liveLayerFlagsMatchOriginal = image.layerAuxiliaryFlags.map { flags in
            flags.count == 256 && flags.allSatisfy({ $0 <= 1 }) && Data(flags) == originalLayerFlags
        } ?? false
        let layerFlagsSupported = extendedActionState.map {
            $0.flags.count == 256 && $0.flags.allSatisfy({ $0 <= 1 })
        } ?? (originalLayerFlags.allSatisfy({ $0 == 0 }) || liveLayerFlagsMatchOriginal)
        let pathBytes = try encodeScriptCP932(sourceName)
        let blankResourceState = image.isBlankLegacyScene(named: sourceName)
        let blankLayerClockState = blankResourceState && image.savedLayerTimeSnapshot == nil &&
            image.layerAuxiliaryFlags == Array(repeating: UInt8(1), count: 256) &&
            image.motionElapsedBeforeSpeedChange == 0 && image.restoredMotionThreshold == nil &&
            image.restoredMotionRemainder == 0 && image.layerClockRemainder == 0
        var layoutIssueCodes: [String] = []
        if pathBytes.count > 127 { layoutIssueCodes.append("resource_path_too_long") }
        if !blankResourceState && (pathBytes.isEmpty || !pathBytes.allSatisfy({ $0 >= 0x20 && $0 != 0x7f })) {
            layoutIssueCodes.append("resource_path_byte_shape")
        }
        if drawGate > 1 { layoutIssueCodes.append("draw_gate_value") }
        if enableFlag > 1 { layoutIssueCodes.append("enable_flag_value") }
        let invalidTransitionLengths = transitionRecords.map(\.length).filter { $0 != 48 }
        if !invalidTransitionLengths.isEmpty {
            layoutIssueCodes.append("transition_record_lengths_" + invalidTransitionLengths.map(String.init).joined(separator: "_"))
        }
        if !layerFlagsSupported {
            if let extendedActionState {
                let invalidFlagCount = extendedActionState.flags.filter { $0 > 1 }.count
                layoutIssueCodes.append("extended_layer_flags_invalid_count_\(invalidFlagCount)")
            } else if let liveFlags = image.layerAuxiliaryFlags {
                let mismatchCount = zip(liveFlags, originalLayerFlags).filter { pair in pair.0 != pair.1 }.count +
                    abs(liveFlags.count - originalLayerFlags.count)
                let nonBinaryCount = liveFlags.filter { $0 > 1 }.count
                layoutIssueCodes.append("legacy_layer_flags_live_mismatch_\(mismatchCount)_nonbinary_\(nonBinaryCount)")
            } else {
                layoutIssueCodes.append("legacy_layer_flags_live_state_missing")
            }
        }
        guard layoutIssueCodes.isEmpty else {
            throw ResourceError.rejected("legacy_scene_image_layout_outside_profile:" +
                                         layoutIssueCodes.joined(separator: "_and_"))
        }
        let donorGeneratorSlots = try transitionRecords.map { try $0.verifiedBytes(in: state) }
        let donorGenerators = try LegacyV5GeneratorStateCandidate.restoredTGeneratorRequests(from: donorGeneratorSlots)
        guard try donorGeneratorSlots.enumerated().allSatisfy({ index, bytes in
            if bytes == LegacyV5GeneratorStateCandidate.emptyTGeneratorRecord { return true }
            guard let request = donorGenerators[Int32(index)] else { return false }
            return bytes == (try LegacyV5GeneratorStateCandidate.tGeneratorRecord(request))
        }) else {
            throw ResourceError.rejected("legacy_scene_image_generator_slot_state_unmapped")
        }
        let oldPathLength = Int(state[start + 0x822])
        guard oldPathLength <= 127 else { throw ResourceError.rejected("legacy_scene_inline_input_length") }

        var fixed = donorFixed
        if blankLayerClockState && extendedActionState == nil {
            // The statically mapped blank TImage constructor clears the fixed
            // scene record; do not retain donor layer clocks for this empty image.
            fixed.replaceSubrange(0x00a..<0x80a, with: Data(repeating: 0, count: 0x800))
            fixed.replaceSubrange(0xee2..<0xee6, with: Data(repeating: 0, count: 4))
        }
        func word(at offset: Int) -> Int32 {
            Int32(littleEndian: fixed.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: offset, as: Int32.self)
            })
        }
        func put(_ value: Int32, at offset: Int) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) {
                fixed.replaceSubrange(offset..<(offset + 4), with: $0)
            }
        }
        guard image.extendedScalarValues.keys.allSatisfy({ (0..<32).contains($0) }) else {
            throw ResourceError.rejected("legacy_scene_image_extended_scalar_index_outside_profile")
        }
        guard image.memberCount <= 1 || (image.resource != nil && image.resourceName != nil) else {
            throw ResourceError.rejected("legacy_scene_image_member_count_resource_identity_missing")
        }
        guard fixed[0xdf2] == 1, fixed[0xdf3] == 6 else {
            throw ResourceError.rejected("legacy_scene_image_version_mismatch")
        }
        let savedDrawChannel = word(at: 0x81e)
        guard (0...3).contains(savedDrawChannel) else {
            throw ResourceError.rejected("legacy_scene_image_draw_channel_outside_profile")
        }
        if let drawChannel = image.drawChannel {
            guard (0...3).contains(drawChannel) else {
                throw ResourceError.rejected("legacy_scene_image_draw_channel_outside_profile")
            }
        } else if savedDrawChannel != 0 {
            throw ResourceError.rejected("legacy_scene_image_draw_channel_unmapped")
        }
        let savedAlignmentX = word(at: 0xa8b)
        let savedAlignmentY = word(at: 0xa8f)
        if image.alignment == nil, savedAlignmentX != 0 || savedAlignmentY != 0 {
            throw ResourceError.rejected("legacy_scene_image_alignment_unmapped")
        }
        var residue = Array(fixed)
        func consume(_ offset: Int, _ length: Int) {
            residue.replaceSubrange(offset..<(offset + length), with: repeatElement(0, count: length))
        }
        // FUN_00514e94 stores 100 at object+0xf34 (scene +0xc30).
        if word(at: 0xc30) == 100 { consume(0xc30, 4) }
        for offset in [0xc4e, 0xc52, 0xc56, 0xc5a, 0xc5e, 0xc62, 0xee6, 0xeea, 0xeee] {
            guard word(at: offset) == 100 else {
                throw ResourceError.rejected("legacy_scene_image_scale_outside_profile")
            }
            consume(offset, 4)
        }
        if title03StaticColorScene {
            for offset in [0xe8a, 0xe8e, 0xe92, 0xe96, 0xe9a, 0xe9e] {
                consume(offset, 4)
            }
        } else {
            for offset in [0xe8a, 0xe8e, 0xe92] {
                guard word(at: offset) == 0x00ff_ffff else {
                    throw ResourceError.rejected("legacy_scene_image_color_outside_profile")
                }
                consume(offset, 4)
            }
        }
        consume(0, 2)
        consume(0x002, 4)
        consume(0x80a, 16)
        consume(0x81e, 4)
        consume(0xa8b, 8)
        consume(0x822, 1 + oldPathLength)
        consume(0xc3d, 4)
        consume(0xc42, 4)
        consume(0xc46, 4)
        consume(0xdc4, 32 * 4)
        consume(0xdf4, 4)
        consume(0xdf8, 1)
        consume(0xa9b, 8)
        consume(0x94a, 48)
        consume(0xa93, 4)
        consume(0xa97, 4)
        consume(0xdf2, 2)
        // FUN_00514e94 seeds hidden coordinates at scene +0x932/+0x936.
        // Retain only that exact constructor value; other nonzero overrides
        // remain visible to the residue guard below.
        for offset in [0x932, 0x936] where word(at: offset) == -10_000 {
            consume(offset, 4)
        }
        // FUN_00514e94 clears the scene then restores these two constructor
        // flags. Preserve only their observed native default; other nonzero
        // values remain visible to the residue guard below.
        for (offset, value) in [(0x97a, UInt8(1)), (0xe45, UInt8(1))]
            where fixed[offset] == value {
            consume(offset, 1)
        }
        if allowButtonVolumeTypeCandidate, image.volumeType != nil {
            // Candidate raw TButton word at scene +0x8b0. FUN_00512460 copies
            // the enclosing 0x12a8 scene block; its association with the
            // button `vol` model remains inferred.
            consume(0x8b0, 4)
        }
        if extendedActionState != nil {
            consume(6, 4 + 512 * 4)
            consume(0xee2, 4)
        }
        if let firstUnmappedOffset = residue.firstIndex(where: { $0 != 0 }) {
            let snapshot = image.savedLayerTimeSnapshot
            let sourceNameSHA256 = image.resourceName.map { Data($0.utf8).sha256Hex } ?? "none"
            let resourceSHA256 = image.resource?.sourceSHA256 ?? "none"
            let snapshotShape = snapshot.map { "\($0.times.count)x\($0.auxiliary.count)" } ?? "none"
            let nonzeroTimes = snapshot?.times.filter { $0 != 0 }.count ?? -1
            let nonzeroAuxiliary = snapshot?.auxiliary.filter { $0 != 0 }.count ?? -1
            let flagCount = image.layerAuxiliaryFlags?.count ?? -1
            let nonbinaryFlagCount = image.layerAuxiliaryFlags?.filter { $0 > 1 }.count ?? -1
            let wordValue = firstUnmappedOffset + 4 <= fixed.count ? String(word(at: firstUnmappedOffset)) : "short"
            throw ResourceError.rejected(
                "legacy_scene_image_fixed_state_unmapped:offset=\(String(firstUnmappedOffset, radix: 16))" +
                ":word=\(wordValue):source_name_sha256=\(sourceNameSHA256):resource_sha256=\(resourceSHA256)" +
                ":extended=\(image.hasExtendedContainerMetadata ? 1 : 0):members=\(image.memberCount)" +
                ":selected=\(image.selectedMember.map(String.init) ?? "none")" +
                ":motion_start=\(image.motionStartTick.map(String.init) ?? "none")" +
                ":snapshot_tick=\(snapshot.map { String($0.visualTick) } ?? "none")" +
                ":snapshot_shape=\(snapshotShape):nonzero_times=\(nonzeroTimes):nonzero_auxiliary=\(nonzeroAuxiliary)" +
                ":layer_flags=\(flagCount):nonbinary_flags=\(nonbinaryFlagCount)"
            )
        }

        let placement = image.placement ?? [0, 0, 0]
        guard placement.count == 3,
              placement.allSatisfy({ (-16_777_216...16_777_216).contains($0) }),
              Int32(exactly: image.presentedOpacity) != nil,
              Int32(exactly: image.immediateOpacity) != nil else {
            throw ResourceError.rejected("legacy_scene_image_live_fields_outside_profile")
        }
        let opacityTarget: UInt8
        let opacityRemaining: Int32
        let opacityDuration: Int32
        if let endpoint = image.opacityEndpoint {
            guard endpoint.repeats == 0, endpoint.duration > 0,
                  endpoint.remaining >= 0, endpoint.remaining <= endpoint.duration else {
                throw ResourceError.rejected("legacy_scene_image_opacity_transition_outside_profile")
            }
            opacityTarget = endpoint.value
            opacityRemaining = endpoint.remaining
            opacityDuration = endpoint.duration
        } else {
            opacityTarget = image.immediateOpacity
            opacityRemaining = 0
            opacityDuration = 0
        }
        guard image.filterOverrides.keys.allSatisfy({ (0..<32).contains($0) }) else {
            throw ResourceError.rejected("legacy_scene_image_filter_override_index_outside_profile")
        }
        fixed[0] = (image.savedDrawGate ?? image.enabled) ? 1 : 0
        fixed[1] = image.enabled ? 1 : 0
        if let volume = image.volume {
            put(volume, at: 0x002)
        }
        if allowButtonVolumeTypeCandidate, let volumeType = image.volumeType {
            put(volumeType, at: 0x8b0)
        }
        for (index, value) in placement.enumerated() {
            put(value, at: 0x80a + index * 4)
            put(value, at: 0x94a + index * 4)
            put(value, at: 0x956 + index * 4)
        }
        put(Int32(image.presentedOpacity), at: 0x816)
        put(Int32(0), at: 0x962)
        put(Int32(0), at: 0x966)
        put(Int32(image.immediateOpacity), at: 0x96a)
        put(Int32(opacityTarget), at: 0x96e)
        put(opacityRemaining, at: 0x972)
        put(opacityDuration, at: 0x976)
        if title03StaticColorScene {
            for offset in [0xe8a, 0xe8e, 0xe92] { put(title03Multiply, at: offset) }
            for offset in [0xe96, 0xe9a, 0xe9e] { put(title03Add, at: offset) }
        }
        let nativeTabParameter = image.nativeTabParameter ?? 0
        let runtimeActionSpeed = image.nativeRuntimeActionSpeed ?? 100
        let vtnValue = image.nativeVtnValue ?? 2
        guard (0...3_000).contains(runtimeActionSpeed) else {
            throw ResourceError.rejected("legacy_scene_image_runtime_speed_outside_profile")
        }
        put(runtimeActionSpeed, at: 0xc3d)
        put(nativeTabParameter, at: 0xc42)
        put(vtnValue &+ 1, at: 0xc46)
        if let drawChannel = image.drawChannel { put(drawChannel, at: 0x81e) }
        if let alignment = image.alignment {
            put(alignment.x, at: 0xa8b)
            put(alignment.y, at: 0xa8f)
        }
        if let blendMode = image.blendMode, let scalar = image.extendedScalarValues[12],
           UInt32(bitPattern: blendMode) != scalar.bitPattern {
            throw ResourceError.rejected("legacy_scene_image_blend_scalar_alias_mismatch")
        }
        if let textureFilter = image.textureFilter, let scalar = image.extendedScalarValues[13],
           UInt8(truncatingIfNeeded: textureFilter) != UInt8(truncatingIfNeeded: scalar.bitPattern) {
            throw ResourceError.rejected("legacy_scene_image_filter_scalar_alias_mismatch")
        }
        for index in 0..<32 {
            let scalar = image.extendedScalarValues[index] ?? 0
            guard scalar.isFinite else {
                throw ResourceError.rejected("legacy_scene_image_extended_scalar_outside_profile")
            }
            put(Int32(bitPattern: scalar.bitPattern), at: 0xdc4 + index * 4)
        }
        fixed[0xdf2] = 1
        fixed[0xdf3] = 6
        if let blendMode = image.blendMode { put(blendMode, at: 0xdf4) }
        if let textureFilter = image.textureFilter {
            fixed[0xdf8] = UInt8(truncatingIfNeeded: textureFilter)
        }
        // 0x515023 resets both drawable fields. A donor may have run sp on
        // its own object, so rebuild the pair even when the live object uses defaults.
        put(image.nativeSPParameters?.x ?? 0, at: 0xa9b)
        put(image.nativeSPParameters?.y ?? 0, at: 0xa9f)
        if let extendedActionState {
            put(extendedActionState.selectedMember, at: 6)
            put(extendedActionState.elapsedTicks, at: 0xee2)
            for (index, value) in extendedActionState.times.enumerated() {
                put(value, at: 0x00a + index * 4)
            }
            for (index, value) in extendedActionState.auxiliary.enumerated() {
                put(value, at: 0x40a + index * 4)
            }
        }
        // FUN_0055be38 writes both masks as dwords on the shared drawable base.
        // Its scene copy starts at object+0x304, so object+0xd97/+0xd9b are
        // scene fixed offsets +0xa93/+0xa97. The native constructor defaults both to 0xff.
        put(image.inputMask ?? 0xff, at: 0xa93)
        put(image.outputMask ?? 0xff, at: 0xa97)
        fixed.replaceSubrange(0x822..<0x8a2, with:
            Data([UInt8(pathBytes.count)]) + pathBytes + Data(repeating: 0, count: 127 - pathBytes.count))
        var output = Data(state[start..<nextDecodedOffset])
        output.replaceSubrange(0..<fixed.count, with: fixed)
        if title03GeneratorTailState || !donorGenerators.isEmpty {
            guard transitionRecords.count == 4,
                  let slotStart = transitionRecords.first?.decodedOffset,
                  transitionRecords.enumerated().allSatisfy({
                      $0.element.decodedOffset == slotStart + $0.offset * 48 && $0.element.length == 48
                  }),
                  slotStart - start >= fixed.count,
                  slotStart - start <= output.count else {
                throw ResourceError.rejected("legacy_scene_image_generator_slots_unmapped")
            }
            var generatorSlots = Array(repeating: LegacyV5GeneratorStateCandidate.emptyTGeneratorRecord, count: 4)
            for (index, request) in image.generatorRequests {
                guard (0..<4).contains(index) else {
                    throw ResourceError.rejected("legacy_scene_image_generator_index_outside_profile")
                }
                generatorSlots[Int(index)] = try LegacyV5GeneratorStateCandidate.tGeneratorRecord(request)
            }
            var generatorTail = Data()
            for slot in generatorSlots { generatorTail.append(slot) }
            if !image.generatorFilterRequests.isEmpty {
                let descriptor = try encodeScriptCP932(image.generatorFilterRequests.joined(separator: "\\"))
                guard !descriptor.isEmpty, let descriptorLength = Int16(exactly: descriptor.count) else {
                    throw ResourceError.rejected("legacy_scene_image_generator_filter_descriptor_bounds")
                }
                withUnsafeBytes(of: descriptorLength.littleEndian) { generatorTail.append(contentsOf: $0) }
                generatorTail.append(descriptor)
                for _ in image.generatorFilterRequests {
                    generatorTail.append(LegacyV5GeneratorStateCandidate.defaultFilterRecord)
                }
            } else {
                guard transitionList.length == 0, listedTransitionRecords.isEmpty,
                      slotStart + generatorTail.count + MemoryLayout<Int16>.size == nextDecodedOffset else {
                    throw ResourceError.rejected("legacy_scene_image_generator_tail_unmapped")
                }
                withUnsafeBytes(of: Int16(0).littleEndian) { generatorTail.append(contentsOf: $0) }
            }
            guard generatorTail.count <= SaveEnvelope.maxFileBytes - (output.count - (slotStart - start)) else {
                throw ResourceError.rejected("legacy_scene_image_generator_filter_size_limit")
            }
            output.replaceSubrange((slotStart - start)..<output.count, with: generatorTail)
        }
        if let extendedActionState {
            let flagStart = layerFlags.decodedOffset - start
            guard flagStart >= fixed.count,
                  flagStart <= output.count - extendedActionState.flags.count else {
                throw ResourceError.rejected("legacy_scene_image_layer_flags_bounds")
            }
            output.replaceSubrange(flagStart..<(flagStart + extendedActionState.flags.count),
                with: Data(extendedActionState.flags))
        }
        output = try replacingFilterOverrideNameGroup(in: output, state: state,
            sceneStart: start, overrides: image.filterOverrides)
        output = try replacingLayerImageRecords(in: output, state: state,
            sceneStart: start, layers: serializedLayerImages)
        return output
    }
}
