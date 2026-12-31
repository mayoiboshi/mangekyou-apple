import Foundation
import CoreText

extension ScriptMachine {
    public struct StaticImageLayer: Sendable {
        public let id: UInt64
        public let resource: ScriptLocation
        public let x: Int32
        public let y: Int32
        public let priority: Int32
        public let selectedMember: Int32?
        public let motionElapsedTicks: Int32?
        public let motionIsAdvancing: Bool
        public let opacity: UInt8
        public let scaleXPercent: Int32
        public let scaleYPercent: Int32
        public let hoverResource: ScriptLocation?
        public let boundRasterPreview: ScriptLocation?
        public let hasExplicitAlignment: Bool
        public let alignmentXPercent: Int32
        public let alignmentYPercent: Int32
        public let textureFilter: Int32?
        public let unappliedTransform: Bool
        public let drawChannel: Int32?
        package var unappliedTransformReasons: [String] = []
        public var fractionalScalePercent: SIMD2<Float>? = nil
        public var isTheoraResource = false
        package var researchVideoLayerTicks: Int32? = nil
        public package(set) var standaloneVideoLayerTicks: Int32? = nil
        public package(set) var researchButtonChecked: Bool? = nil
        package var researchButtonLocked: Bool? = nil
        package var boundTextureLocations: [Int32: ScriptLocation] = [:]

        public func boundTexture(at slot: Int32) -> ScriptLocation? { boundTextureLocations[slot] }
        package var savedLayerTimeCandidate: [Int32]? = nil
        package var savedLayerAuxiliaryCandidate: [Int32]? = nil
        package var filterOverrides: [Int32: String] = [:]
        package var imageColor: (multiply: Int32, add: Int32, duration: Int32)? = nil
        package var imageBlendMode: Int32? = nil
    }

    /// State for the audited window animation's effect on separately drawn controls.
    public var dialogueWindowMotion: (closing: Bool, ticks: Int32, advancing: Bool)? {
        for image in storage.images.values {
            guard image.isDialogueWindowAnimation,
                  image.selectedMember == (image.enabled ? 0 : 1),
                  let elapsed = image.motionElapsedHundredths(at: storage.visualTicks),
                  elapsed < 100_000 else { continue }
            return (!image.enabled, Int32(elapsed / 100), (image.playbackSpeed ?? 100) > 0)
        }
        return nil
    }

    public func imageLoadLocation(_ id: UInt64) -> ScriptLocation? {
        storage.images[id]?.resourceLoadLocation
    }

    package func particleRandomTable() throws -> Data? {
        guard var repository = repositoryForPreparation else { throw ResourceError.rejected("particle_table_catalog_required") }
        let path = "system/etc/RandomTable.dat"
        if try repository.catalog.isIndexed(path) || !repository.catalog.variants(for: path).isEmpty {
            return try repository.readResource(path, byteLimit: 4096).1
        }
        guard repository.catalog.hasResourceIndex else {
            throw ResourceError.rejected("particle_table_catalog_index_required")
        }
        return nil
    }

    // Read-only candidate for fresh CLI scene previews. Image/button masks
    // default to 0xff on the audited native construction path; message masks
    // must be explicit until their default is independently established. The
    // native system draw path can override its output mask per invocation.
    public func researchSceneOutputVisibility(_ handle: UInt64) -> Bool? {
        let output = storage.selectsPrimaryScriptSource ? (storage.linkedPrimaryOutputMask ?? storage.systemOutputMask) : storage.systemOutputMask
        let mask: Int32
        if let image = storage.images[handle] { mask = image.outputMask ?? 0xff }
        else if storage.buttons.contains(handle) { mask = storage.buttonOutputMasks[handle] ?? 0xff }
        else if let message = storage.messages[handle], let explicit = message.outputMask { mask = explicit }
        else { return nil }
        return (mask & output) != 0
    }

    func sampledImageTransitionSettings(_ handle: UInt64, _ motion: ScriptStorage.PlacementTransition,
                                                 retargetThirdTitle: Bool = false)
        -> ScriptStorage.MotionSettings? {
        let thirdTitle = storage.configuration?.summary?.source.sourceSHA256 == ScriptTable.thirdTitleConfigurationSHA256
        guard (1...Int32.max / 1024).contains(motion.duration),
              (0...motion.duration).contains(motion.elapsed),
              let image = storage.images[handle], let origin = image.placement, origin.count == 3, motion.destination.count == 3,
              let source = image.transform ?? (retargetThirdTitle && thirdTitle ? .identity : nil),
              let target = motion.destinationTransform,
              source.scale.count == 3, target.scale.count == 3,
              source.rotation.count == 3, target.rotation.count == 3 else { return nil }
        let coordinates: [Int32]
        if retargetThirdTitle && thirdTitle {
            coordinates = origin + motion.destination + source.scale + target.scale +
                source.rotation + target.rotation + [source.depth, target.depth]
        } else {
            guard source.depth == 0, target.depth == 0, source.rotation == [0, 0, 0], target.rotation == [0, 0, 0],
                  source.scale[2] == 100, target.scale[2] == 100 else { return nil }
            coordinates = origin + motion.destination + source.scale + target.scale
        }
        let mode = motion.savedMode ?? image.motion?.mode ?? image.savedPlacementMode ?? 1
        let strength = image.motion?.strength ?? image.savedPlacementStrength ?? 100
        guard ScriptStorage.PlacementTransition.canSample(mode: mode, strength: strength, thirdTitle: thirdTitle),
              coordinates.allSatisfy({ (-16_777_216...16_777_216).contains($0) }) else { return nil }
        return .init(mode: mode, strength: strength)
    }

    private func sampledPosition(_ handle: UInt64, _ placement: [Int32],
                                 sampleTitlePlacement: Bool) -> (Int32, Int32) {
        let settings = storage.images[handle]?.motion ?? storage.buttonMotion[handle]
        guard let motion = storage.placementTransitions[handle], motion.savedMode != 0 else {
            return (placement[0], placement[1])
        }
        if let sampled = sampledImageTransitionSettings(handle, motion) {
            return (
                motion.sampleSavedAxis(from: placement[0], to: motion.destination[0], mode: sampled.mode, strength: sampled.strength),
                motion.sampleSavedAxis(from: placement[1], to: motion.destination[1], mode: sampled.mode, strength: sampled.strength)
            )
        }
        guard sampleTitlePlacement || settings?.mode == 3 || motion.savedMode == 1 || motion.savedMode == 3 else {
            return (placement[0], placement[1])
        }
        // Script queries still see the committed placement. The original
        // position evaluator quantizes remaining time to 1/1024 (0x5ab3ee).
        let fraction = motion.quantizedProgress
        let progress: Double
        if settings?.mode == 3 || motion.savedMode == 3 {
            // Mode 3 dispatches to 0x50ba30. The original executable
            // initializes the alternate-curve flag to zero.
            let strength = settings?.strength ?? storage.images[handle]?.savedPlacementStrength ?? 100
            progress = 1 - pow(1 - fraction, 1 + 1.4 * Double(strength) / 100)
        } else {
            progress = fraction
        }
        func axis(_ index: Int) -> Int32 {
            if motion.savedMode == 1 {
                return motion.sampleSavedAxis(from: placement[index], to: motion.destination[index])
            }
            let start = Double(placement[index])
            return Int32((start + (Double(motion.destination[index]) - start) * progress).rounded())
        }
        return (axis(0), axis(1))
    }

    private struct VisualAnchorOffset {
        var x: Int64 = 0
        var y: Int64 = 0
        var priority: Int64 = 0
        var unappliedTransform = false
    }

    private func visualAnchorOffset(_ handle: UInt64, sampleTitlePlacement: Bool) -> VisualAnchorOffset {
        guard var reference = storage.visualAnchorNames[handle] else { return .init() }
        var offset = VisualAnchorOffset()
        var seen: Set<UInt64> = [handle]
        func translationOnly(_ transform: ScriptStorage.ImageTransform?) -> Bool {
            guard let transform else { return true }
            return transform.depth == 0 && transform.scale == [100, 100, 100] && transform.rotation == [0, 0, 0]
        }
        while let parent = storage.visualAnchorTarget(reference), let image = storage.images[parent] {
            let motion = storage.placementTransitions[parent]
            guard seen.insert(parent).inserted, translationOnly(image.transform),
                  translationOnly(motion?.destinationTransform),
                  (image.alignment?.x ?? 0) == 0, (image.alignment?.y ?? 0) == 0 else {
                return .init(unappliedTransform: true)
            }
            let placement = image.placement ?? [0, 0, 0]
            let (x, y) = sampledPosition(parent, placement, sampleTitlePlacement: sampleTitlePlacement)
            offset.x += Int64(x)
            offset.y += Int64(y)
            if seen.count == 2 {
                // 0x5adf03 copies only the immediate parent's evaluated Z.
                if let motion, let sampled = sampledImageTransitionSettings(parent, motion) {
                    offset.priority = Int64(motion.sampleSavedAxis(from: placement[2], to: motion.destination[2],
                                                                   mode: sampled.mode, strength: sampled.strength))
                } else {
                    offset.priority = Int64(placement[2])
                }
            }
            guard let next = storage.visualAnchorNames[parent] else { break }
            reference = next
        }
        return offset
    }

    package var researchButtonAvailabilitySnapshots: [ResearchButtonAvailabilitySnapshot] {
        let handles = storage.buttons.sorted()
        let buttonArrayAnchor = handles.first { storage.visualObjectTypes[$0] == "btn" }
        let buttonArrayCandidate = buttonArrayAnchor.map { _ in
            SaveLegacyVariableArrays.GlobalObjectWriter.probeLiveButtonArrayCandidate(
                storage: storage, catalog: repositoryForPreparation?.catalog,
                repository: repositoryForPreparation, jpegEncoder: saveTextureJPEGEncoder)
        }
        let globalObjectCategoriesCandidate = handles.isEmpty ? nil :
            SaveLegacyVariableArrays.GlobalObjectWriter.probeLiveGlobalObjectCategories(
                storage: storage, catalog: repositoryForPreparation?.catalog,
                repository: repositoryForPreparation, jpegEncoder: saveTextureJPEGEncoder)
        return handles.map { handle in
            let textObject = storage.buttonText[handle]
            let textCandidate = textObject?.primaryTextWriteCandidate()
            let buttonEnabled = storage.enabledButtons.contains(handle)
            let textCandidateStatus: EvidenceStatus
            if let _ = textObject {
                if case .some = textCandidate { textCandidateStatus = .inferred }
                else { textCandidateStatus = .unsupported }
            } else {
                textCandidateStatus = .notTested
            }
            let v5RoundTrip: LegacyV5ButtonTextRoundTrip?
            let v5FieldsMatch: Bool?
            let v5RoundTripStatus: EvidenceStatus
            if let textObject {
                do {
                    let roundTrip = try roundTripLegacyV5ButtonText(textObject)
                    v5RoundTrip = roundTrip
                    v5FieldsMatch = roundTrip.fieldsMatch
                    v5RoundTripStatus = roundTrip.fieldsMatch ? .inferred : .unsupported
                } catch {
                    v5RoundTrip = nil
                    v5FieldsMatch = false
                    v5RoundTripStatus = .unsupported
                }
            } else {
                v5RoundTrip = nil
                v5FieldsMatch = nil
                v5RoundTripStatus = .notTested
            }
            let buttonPayloadSubsegments = storage.visualObjectTypes[handle] == "btn"
                ? LegacyV5VisualPayloads(storage: storage, catalog: repositoryForPreparation?.catalog,
                    repository: repositoryForPreparation, jpegEncoder: saveTextureJPEGEncoder)
                    .buttonPayloadSubsegmentProbe(handle: handle, isSystemButton: false,
                        currentVisualTick: storage.visualTicks)
                : nil
            return ResearchButtonAvailabilitySnapshot(
                handle: handle,
                objectType: storage.visualObjectTypes[handle],
                placement: storage.buttonPlacement[handle],
                scriptTarget: storage.buttonScriptTargets[handle],
                userIntegers: storage.buttonUserIntegers[handle] ?? [:],
                userStringSlotCount: storage.buttonUserStrings[handle]?.count ?? 0,
                globalOwnerKeySHA256s: storage.globalObjectOwnerKeySHA256s(for: handle),
                knownCheckByte: storage.unknownSavedButtonChecks.contains(handle)
                    ? nil : storage.buttonCheckVisual[handle, default: 0],
                knownLockByte: storage.unknownSavedButtonLocks.contains(handle)
                    ? nil : storage.buttonLocks[handle, default: 0],
                enabled: buttonEnabled,
                hasResource: storage.buttonResources[handle] != nil,
                resourceMemberCount: storage.buttonResourceMemberCounts[handle],
                hasExtendedContainerMetadata: storage.buttonHasExtendedContainerMetadata.contains(handle),
                selectedMember: storage.buttonSelectedMembers[handle],
                motionStartTickPresent: storage.buttonMotionStartTicks[handle] != nil,
                layerFlagByteCount: storage.buttonLayerAuxiliaryFlags[handle]?.count,
                hasLayerClockSnapshot: storage.buttonSavedLayerTimeSnapshots[handle] != nil,
                imageSlotCount: storage.buttonImages[handle]?.count ?? 0,
                soundSlotCount: storage.buttonSounds[handle]?.count ?? 0,
                buttonVolumeTypeValue: storage.buttonVolumeType[handle],
                legacyTailByteCount: storage.buttonLegacyClickCountdowns[handle].map { _ in
                    ScriptStorage.title03ButtonTailByteCount
                },
                legacyTailAllZero: storage.buttonLegacyClickCountdowns[handle] == 0,
                legacyClickCountdown: storage.buttonLegacyClickCountdowns[handle],
                legacyTailUnknown: storage.buttonLegacyTailUnknown.contains(handle),
                legacyWriterStateIssueCodes: title03ButtonWriterStateIssueCodes(storage: storage, handle: handle),
                actionSelectionUnknown: storage.buttonActionSelectionUnknown.contains(handle),
                buttonTextObjectPresent: textObject.map { _ in true } ?? false,
                buttonTextObjectEnabled: textObject?.enabled,
                buttonTextCandidateStatus: textCandidateStatus,
                displayedTextUTF16Units: textCandidate.map { $0.displayed.utf16.count },
                pendingTextUTF16Units: textCandidate.map { $0.pending.utf16.count },
                committedTextOperationCount: textObject.map { $0.committedOutput.count },
                pendingTextOperationCount: textObject.map { $0.pendingOutput.count },
                visualObjectWriterCursorUTF16Candidate: textCandidate.map { $0.displayed.utf16.count },
                enabledButtonPendingTextCandidate: buttonEnabled ? textCandidate.map { !$0.pending.isEmpty } : false,
                legacyV5TextSubsegmentRoundTripStatus: v5RoundTripStatus,
                legacyV5TextSubsegmentFieldsMatch: v5FieldsMatch,
                legacyV5TextCommittedUTF16Units: v5RoundTrip?.committedUTF16Units,
                legacyV5TextPendingUTF16Units: v5RoundTrip?.pendingUTF16Units,
                legacyV5TextCommittedOperationCount: v5RoundTrip?.committedOperationCount,
                legacyV5TextPendingOperationCount: v5RoundTrip?.pendingOperationCount,
                legacyV5TextBlockHasCursorFieldCandidate: v5RoundTrip.map { _ in false },
                legacyV5TextReaderInitialCursorCandidate: v5RoundTrip.map { _ in 0 },
                legacyV5TextCarriesButtonEnabledCandidate: v5RoundTrip.map { _ in false },
                legacyV5ButtonPayloadSubsegments: buttonPayloadSubsegments,
                legacyV5ButtonArrayCandidate: handle == buttonArrayAnchor ? buttonArrayCandidate : nil,
                legacyV5GlobalObjectCategories: handle == handles.first ? globalObjectCategoriesCandidate : nil)
        }
    }

    /// Restricted third-title camera translation candidate. The native camera
    /// matrix consumes its position channels as an inverse view translation;
    /// scale, rotation, depth projection and fractional raster placement remain
    /// outside this presentation profile.
    private func cameraSceneOffsetCandidate() -> (offset: SIMD2<Int32>, unresolved: Bool, failure: String?) {
        guard nativeCommandProfile == .title03 else { return (.zero, false, nil) }
        let hasCameraState = storage.cameraInitialized || storage.cameraPlacementRequest != nil ||
            !storage.cameraGeneratorRequests.isEmpty || !storage.cameraGeneratorFilterRequests.isEmpty
        guard hasCameraState else { return (.zero, false, nil) }
        let easing = storage.cameraEasingState
        guard easing.currentIsKnown, easing.current.count == 9, easing.current.allSatisfy(\.isFinite) else {
            return (.zero, true, "camera_matrix_state_unavailable")
        }
        var components = easing.current

        func accumulate(_ request: ScriptStorage.GeneratorRequest) -> String? {
            let args = request.arguments
            guard args.count == 8, (0...2).contains(args[6]) else { return "generator_parameters_unmapped" }
            let outputs: [Float]
            if let saved = request.nativeOutputValues {
                outputs = saved
            } else if args[0] == 0 {
                outputs = [0, 0, 0]
            } else {
                let elapsed = Int64(request.currentTime) - Int64(request.startOffset)
                guard !request.active, args[1] >= 0, elapsed >= Int64(request.nativeDuration) else {
                    return "generator_output_unresolved"
                }
                outputs = [0, 0, 0]
            }
            guard outputs.count == 3, outputs.allSatisfy(\.isFinite) else { return "generator_output_invalid" }
            let firstChannel = Int(args[6]) * 3
            for axis in 0..<3 { components[firstChannel + axis] += outputs[axis] }
            return nil
        }

        for request in storage.cameraGeneratorRequests.values.sorted(by: { $0.index < $1.index }) {
            if let failure = accumulate(request) { return (.zero, true, failure) }
        }
        guard storage.cameraGeneratorFilterRequests.count == storage.cameraGeneratorFilterStates.count else {
            return (.zero, true, "generator_filter_state_count_mismatch")
        }
        for request in storage.cameraGeneratorFilterStates {
            guard let request else { return (.zero, true, "generator_filter_state_unavailable") }
            if let failure = accumulate(request) { return (.zero, true, "generator_filter_\(failure)") }
        }

        // FUN_0051e09c adds unit-0 TGenerator outputs to position channels.
        // The view matrix builder negates those channels before drawing.
        guard components[3] == 1, components[4] == 1, components[5] == 1,
              components[6] == 0, components[7] == 0, components[8] == 0,
              components[2] == 0 else { return (.zero, true, "non_translation_camera_matrix") }
        let x = -components[0]
        let y = -components[1]
        guard x.isFinite, y.isFinite, abs(x) <= 16_777_216, abs(y) <= 16_777_216,
              let pixelX = Int32(exactly: x.rounded(.toNearestOrEven)),
              let pixelY = Int32(exactly: y.rounded(.toNearestOrEven)) else {
            return (.zero, true, "camera_translation_out_of_range")
        }
        let fractional = Float(pixelX) != x || Float(pixelY) != y
        return (SIMD2(pixelX, pixelY), fractional, fractional ? "fractional_camera_translation" : nil)
    }

    public var staticImageLayers: [StaticImageLayer] {
        let sampleTitlePlacement = canStartFromTitle
        let camera = cameraSceneOffsetCandidate()
        let cameraX = Int64(camera.offset.x)
        let cameraY = Int64(camera.offset.y)
        func hasUnappliedTransform(_ transform: ScriptStorage.ImageTransform?) -> Bool {
            guard let transform else { return false }
            return transform.depth != 0 || transform.scale[2] != 100 || transform.rotation.contains { $0 != 0 }
        }
        func transformComponentReasons(_ transform: ScriptStorage.ImageTransform?) -> [String] {
            guard let transform else { return [] }
            var reasons: [String] = []
            if transform.depth != 0 { reasons.append("object_depth_unapplied") }
            if transform.scale[2] != 100 { reasons.append("object_z_scale_unapplied") }
            if transform.rotation.contains(where: { $0 != 0 }) { reasons.append("object_rotation_unapplied") }
            return reasons
        }
        func unappliedReasons(cameraUnresolved: Bool, cameraFailure: String?, anchorUnapplied: Bool,
                              objectTransformReasons: [String] = [],
                              scaleTransitionUnresolved: Bool = false,
                              displayConfigurationPending: Bool,
                              buttonCheckUnknown: Bool = false,
                              buttonLockUnknown: Bool = false,
                              messageAlphaPending: Bool = false) -> [String] {
            var reasons: [String] = []
            if cameraUnresolved { reasons.append("camera_unresolved:\(cameraFailure ?? "unknown")") }
            if anchorUnapplied { reasons.append("visual_anchor_transform_unapplied") }
            reasons.append(contentsOf: objectTransformReasons)
            if scaleTransitionUnresolved { reasons.append("scale_transition_unresolved") }
            if displayConfigurationPending { reasons.append("display_configuration_host_update_pending") }
            if buttonCheckUnknown { reasons.append("button_check_state_unknown") }
            if buttonLockUnknown { reasons.append("button_lock_state_unknown") }
            if messageAlphaPending { reasons.append("message_alpha_host_rendering_pending") }
            return reasons
        }
        let images: [StaticImageLayer] = storage.images.compactMap { handle, image in
            guard image.isDrawable, let resource = image.resource,
                  let placement = image.placement, placement.count >= 3 else { return nil }
            let (x, y) = sampledPosition(handle, placement, sampleTitlePlacement: sampleTitlePlacement)
            let anchor = visualAnchorOffset(handle, sampleTitlePlacement: sampleTitlePlacement)
            let researchVideoLayerTicks: Int32? = {
                guard image.isTheoraResource, let snapshot = image.savedLayerTimeSnapshot,
                      snapshot.visualTick == storage.visualTicks, let bits = snapshot.times.first else { return nil }
                let value = Float(bitPattern: UInt32(bitPattern: bits))
                guard value.isFinite, value >= 0 else { return nil }
                return Int32(exactly: value.rounded(.towardZero))
            }()
            var scale = image.transform?.scale ?? [100, 100, 100]
            var priority = placement[2]
            var unresolvedScaleTransition = false
            var fractionalScale: SIMD2<Float>?
            if let motion = storage.placementTransitions[handle], let target = motion.destinationTransform {
                if let settings = sampledImageTransitionSettings(handle, motion) {
                    priority = motion.sampleSavedAxis(from: priority, to: motion.destination[2],
                                                      mode: settings.mode, strength: settings.strength)
                    var sampled = SIMD2<Float>(repeating: 0)
                    for axis in 0..<2 {
                        let value = motion.sampleAxis(from: scale[axis], to: target.scale[axis],
                                                      mode: settings.mode, strength: settings.strength)
                        sampled[axis] = value
                        if let exact = Int32(exactly: value) { scale[axis] = exact }
                        else { unresolvedScaleTransition = true }
                    }
                    if unresolvedScaleTransition { fractionalScale = sampled }
                } else if motion.elapsed > 0, target.scale != scale || hasUnappliedTransform(target) {
                    unresolvedScaleTransition = true
                }
            }
            let transformReasons = unappliedReasons(cameraUnresolved: camera.unresolved,
                cameraFailure: camera.failure,
                anchorUnapplied: anchor.unappliedTransform,
                objectTransformReasons: transformComponentReasons(image.transform),
                scaleTransitionUnresolved: unresolvedScaleTransition,
                displayConfigurationPending: storage.configDisplayNeedsHostUpdate)
            return StaticImageLayer(id: handle, resource: resource,
                                    x: Int32(clamping: Int64(x) + anchor.x + cameraX),
                                    y: Int32(clamping: Int64(y) + anchor.y + cameraY),
                                    priority: Int32(clamping: Int64(priority) + anchor.priority), selectedMember: image.selectedMember,
                                    motionElapsedTicks: image.motionElapsedHundredths(at: storage.visualTicks).map { Int32($0 / 100) },
                                    motionIsAdvancing: image.motionStartTick != nil &&
                                        (!(image.isTheoraResource || image.hasIndependentActionClock) || image.enabled) &&
                                        image.actionAdvancePercent > 0 && !image.standaloneVideoIsPaused(in: researchVideoSaveProfiles),
                                    opacity: image.presentedOpacity,
                                    scaleXPercent: scale[0],
                                    scaleYPercent: scale[1], hoverResource: nil,
                                    boundRasterPreview: image.boundImages[0],
                                    hasExplicitAlignment: image.alignment != nil, alignmentXPercent: image.alignment?.x ?? 0, alignmentYPercent: image.alignment?.y ?? 0, textureFilter: image.textureFilter,
                                    unappliedTransform: !transformReasons.isEmpty, drawChannel: image.drawChannel,
                                    unappliedTransformReasons: transformReasons,
                                    fractionalScalePercent: fractionalScale,
                                    isTheoraResource: image.isTheoraResource, researchVideoLayerTicks: researchVideoLayerTicks,
                                    standaloneVideoLayerTicks: image.standaloneVideoLayerTick(at: storage.visualTicks),
                                    boundTextureLocations: image.boundImages,
                                    savedLayerTimeCandidate: executedSteps == 0 && image.savedLayerTimeSnapshot?.visualTick == storage.visualTicks
                                        ? image.savedLayerTimeSnapshot?.times : nil,
                                    savedLayerAuxiliaryCandidate: executedSteps == 0 && image.savedLayerTimeSnapshot?.visualTick == storage.visualTicks
                                        ? image.savedLayerTimeSnapshot?.auxiliary : nil,
                                    filterOverrides: image.filterOverrides,
                                    imageColor: (image.colorMultiply ?? 0x00ff_ffff, image.colorAdd ?? 0,
                                                 image.colorTransitionActive && image.colorTransitionChangesRGB != false
                                                    ? (image.colorRequest?.duration ?? -1) : 0),
                                    imageBlendMode: image.blendMode)
        }
        let buttons: [StaticImageLayer] = storage.enabledButtons.compactMap { handle in
            let container = storage.buttonResources[handle]
            // The audited load-page *OnCheck action draws texture slot 1.
            let checkedPage = storage.buttonCheckVisual[handle, default: 0] != 0 &&
                container.map { asciiLower($0.sourceFile).hasSuffix("/script/saveload/button_page.b") } == true
            let textures = storage.buttonImages[handle]
            let checkedTexture = checkedPage ? textures?[1] : nil
            let extendedContainer = storage.buttonHasExtendedContainerMetadata.contains(handle)
            guard let resource = checkedTexture ?? (extendedContainer ? container : textures?[0] ?? container),
                  let placement = storage.buttonPlacement[handle], placement.count >= 3 else { return nil }
            let (x, y) = sampledPosition(handle, placement, sampleTitlePlacement: sampleTitlePlacement)
            let anchor = visualAnchorOffset(handle, sampleTitlePlacement: sampleTitlePlacement)
            let scale = storage.savedButtonPlacementScale[handle] ?? SIMD2(100, 100)
            let motionSnapshot = storage.buttonSavedLayerTimeSnapshots[handle]
            let transformReasons = unappliedReasons(cameraUnresolved: camera.unresolved,
                cameraFailure: camera.failure,
                anchorUnapplied: anchor.unappliedTransform,
                displayConfigurationPending: storage.configDisplayNeedsHostUpdate,
                buttonCheckUnknown: storage.unknownSavedButtonChecks.contains(handle),
                buttonLockUnknown: storage.unknownSavedButtonLocks.contains(handle))
            return StaticImageLayer(id: handle, resource: resource,
                                    x: Int32(clamping: Int64(x) + anchor.x + cameraX),
                                    y: Int32(clamping: Int64(y) + anchor.y + cameraY),
                                    priority: Int32(clamping: Int64(placement[2]) + anchor.priority), selectedMember: storage.buttonSelectedMembers[handle],
                                    motionElapsedTicks: storage.buttonMotionStartTicks[handle].map {
                                        Int32(clamping: storage.visualTicks - $0)
                                    },
                                    motionIsAdvancing: storage.enabledButtons.contains(handle) &&
                                        storage.buttonSelectedMembers[handle] != nil,
                                    opacity: 255, scaleXPercent: scale.x, scaleYPercent: scale.y,
                                    hoverResource: !checkedPage && storage.buttonIsKnownUnlocked(handle) ? textures?[1] : nil,
                                    boundRasterPreview: nil, hasExplicitAlignment: false, alignmentXPercent: 0, alignmentYPercent: 0, textureFilter: nil,
                                    unappliedTransform: !transformReasons.isEmpty, drawChannel: nil,
                                    unappliedTransformReasons: transformReasons,
                                    researchButtonChecked: storage.unknownSavedButtonChecks.contains(handle) ? nil : storage.buttonCheckVisual[handle, default: 0] != 0,
                                    researchButtonLocked: storage.unknownSavedButtonLocks.contains(handle) ? nil : storage.buttonLocks[handle, default: 0] != 0,
                                    boundTextureLocations: extendedContainer ? (textures ?? [:]) : [:],
                                    savedLayerTimeCandidate: executedSteps == 0 && motionSnapshot?.visualTick == storage.visualTicks
                                        ? motionSnapshot?.times : nil,
                                    savedLayerAuxiliaryCandidate: executedSteps == 0 && motionSnapshot?.visualTick == storage.visualTicks
                                        ? motionSnapshot?.auxiliary : nil)
        }
        let backgrounds: [StaticImageLayer] = storage.messages.compactMap { handle, message in
            guard message.enabled, let resource = message.background,
                  let placement = message.placement, placement.count >= 3 else { return nil }
            let anchor = visualAnchorOffset(handle, sampleTitlePlacement: sampleTitlePlacement)
            let isConfigurationPreview = resource.sourceSHA256 == Self.configurationFontPreviewDigest ||
                resource.sourceSHA256 == Self.configurationOpacityPreviewDigest
            let transformReasons = unappliedReasons(cameraUnresolved: camera.unresolved,
                cameraFailure: camera.failure,
                anchorUnapplied: anchor.unappliedTransform,
                objectTransformReasons: transformComponentReasons(message.transform),
                displayConfigurationPending: storage.configDisplayNeedsHostUpdate,
                messageAlphaPending: storage.configMessageAlphaNeedsRendering && !isConfigurationPreview)
            return StaticImageLayer(id: handle, resource: resource,
                                    x: Int32(clamping: Int64(placement[0]) + anchor.x + cameraX),
                                    y: Int32(clamping: Int64(placement[1]) + anchor.y + cameraY),
                                    priority: Int32(clamping: Int64(placement[2]) + anchor.priority), selectedMember: message.backgroundSelectedMember,
                                    motionElapsedTicks: message.backgroundMotionElapsed(at: storage.visualTicks).map { Int32(clamping: $0 / 100) },
                                    motionIsAdvancing: message.backgroundMotionStartTick != nil, opacity: 255,
                                    scaleXPercent: message.transform?.scale[0] ?? 100,
                                    scaleYPercent: message.transform?.scale[1] ?? 100, hoverResource: nil,
                                    boundRasterPreview: message.backgroundBoundImages[0],
                                    hasExplicitAlignment: message.alignment != nil, alignmentXPercent: message.alignment?.0 ?? 0, alignmentYPercent: message.alignment?.1 ?? 0, textureFilter: nil,
                                    unappliedTransform: !transformReasons.isEmpty, drawChannel: message.drawChannel,
                                    unappliedTransformReasons: transformReasons,
                                    boundTextureLocations: message.backgroundBoundImages)
        }
        return (images + buttons + backgrounds).sorted { ($0.priority, $0.id) < ($1.priority, $1.id) }
    }

    public struct MessageTextLayer: Sendable {
        public struct LineBreakCandidate: Sendable {
            public let reserve: Int32
            public let prohibitedLineStart: String
            public let prohibitedLineEnd: String
        }

        public struct ReturnSpacing: Sendable {
            public let matching: Int32
            public let ordinary: Int32
            public let words: String
        }

        public struct Ruby: Sendable {
            public let text: String
            public let fontName: String?
            public let width: Int32?
            public let height: Int32?
            public let colorARGB: UInt32?
        }

        public struct Run: Sendable {
            public let text: String
            public let width: Int32
            public let height: Int32
            public let ruby: Ruby?
            public let colorARGB: UInt32
            public let fontName: String?
            public var estimatedTracking: Int32 = 0
            public var horizontalAdvance: Int32? = nil
        }

        public let id: UInt64
        public let runs: [Run]
        public var unhandledDirectives: [String] = []
        public var lineBreakCandidate: LineBreakCandidate? = nil
        public var returnSpacing: ReturnSpacing? = nil
        public var text: String { runs.map(\.text).joined() }
        public let canvasBounds: [Int64]?
        public let surfaceMargins: [Int32]
        public let x: Int32
        public let y: Int32
        public let scaleXPercent: Int32
        public let scaleYPercent: Int32
        public let isVisible: Bool
        public let priority: Int32?

        /// Returns a bounded Core Text surface containing the first extended
        /// grapheme clusters. This is a host presentation candidate; it does
        /// not mutate the script message queue or claim engine reveal parity.
        public func prefixingCharacters(_ requestedCount: Int) -> Self {
            let count = min(max(0, requestedCount), text.count)
            var remaining = count
            var prefixRuns: [Run] = []
            if count > 0 {
                for run in runs {
                    if remaining == 0 { break }
                    let characters = Array(run.text)
                    if characters.isEmpty {
                        if run.horizontalAdvance != nil { prefixRuns.append(run) }
                        continue
                    }
                    let visibleCount = min(remaining, characters.count)
                    prefixRuns.append(.init(
                        text: String(characters.prefix(visibleCount)), width: run.width, height: run.height,
                        ruby: visibleCount == characters.count ? run.ruby : nil,
                        colorARGB: run.colorARGB, fontName: run.fontName,
                        estimatedTracking: run.estimatedTracking, horizontalAdvance: run.horizontalAdvance
                    ))
                    remaining -= visibleCount
                }
            }
            return Self(id: id, runs: prefixRuns, unhandledDirectives: unhandledDirectives,
                        lineBreakCandidate: lineBreakCandidate, returnSpacing: returnSpacing,
                        canvasBounds: canvasBounds, surfaceMargins: surfaceMargins, x: x, y: y,
                        scaleXPercent: scaleXPercent, scaleYPercent: scaleYPercent,
                        isVisible: isVisible, priority: priority)
        }

        package var unscaledSurface: Self {
            Self(id: id, runs: runs, unhandledDirectives: unhandledDirectives, lineBreakCandidate: lineBreakCandidate,
                 returnSpacing: returnSpacing,
                 canvasBounds: canvasBounds, surfaceMargins: surfaceMargins, x: x, y: y,
                 scaleXPercent: 100, scaleYPercent: 100, isVisible: isVisible, priority: priority)
        }
    }

    public func messageSurfaceStatus(_ id: UInt64) -> (pending: Int, committed: Int, hasBounds: Bool)? {
        guard let message = storage.messages[id] else { return nil }
        let bounds = message.textBounds
        let hasBounds = bounds.map { $0.count == 4 && $0[2] > $0[0] && $0[3] > $0[1] } ?? false
        return (message.pendingOutput.count, message.committedOutput.count, hasBounds)
    }

    /// Projects committed message operations and their script-defined text surfaces.
    public var messageTextLayers: [MessageTextLayer] {
        storage.messages.keys.sorted().compactMap { handle in
            guard let message = storage.messages[handle] else { return nil }
            return projectedMessageTextLayer(handle: handle, message: message)
        }
    }

    public func researchButtonTextLayer(_ handle: UInt64) -> (layer: MessageTextLayer, leadingVerticalOffset: Int32)? {
        guard let preview = buttonTextLayerProjection(handle, allowPendingQueueCandidate: false) else { return nil }
        return (preview.layer, preview.leadingVerticalOffset)
    }

    package func researchButtonTextLayerForCapture(_ handle: UInt64)
        -> (layer: MessageTextLayer, leadingVerticalOffset: Int32, pendingOutputProjected: Bool)? {
        buttonTextLayerProjection(handle, allowPendingQueueCandidate: true)
    }

    private func buttonTextLayerProjection(_ handle: UInt64, allowPendingQueueCandidate: Bool)
        -> (layer: MessageTextLayer, leadingVerticalOffset: Int32, pendingOutputProjected: Bool)? {
        guard storage.enabledButtons.contains(handle), var message = storage.buttonText[handle],
              let bounds = storage.buttonTextBounds[handle], bounds.count == 4 else { return nil }
        let pendingOutputProjected = !message.pendingOutput.isEmpty
        if pendingOutputProjected {
            // A third-title save capture can project queued choice-button text
            // to its private surface without mutating the live message queue.
            // Its exact visible reveal point is not yet mapped, so callers must
            // report this as an inferred preview candidate.
            guard allowPendingQueueCandidate, nativeCommandProfile == .title03,
                  message.pendingOutput.count <= 128 else { return nil }
            do { try message.commitOutput() } catch { return nil }
        }
        guard message.pendingOutput.isEmpty, !message.committedOutput.isEmpty else { return nil }
        message.textBounds = bounds
        message.placement = [0, 0, 0]
        message.enabled = true
        var leadingVerticalOffset: Int32 = 0
        for (index, operation) in message.committedOutput.enumerated() {
            switch operation {
            case .directive("f", _), .directive("s", _), .directive("c", _): continue
            case .directive("n", let operands) where operands.count == 1 && operands[0] > 0 &&
                 Int64(operands[0]) < Int64(bounds[3]) - Int64(bounds[1]):
                leadingVerticalOffset = operands[0]
                message.committedOutput.remove(at: index)
            default: break
            }
            break
        }
        guard var layer = projectedMessageTextLayer(handle: handle, message: message, includeAnchor: false) else { return nil }
        if leadingVerticalOffset > 0 { layer.unhandledDirectives.append("button_text_original_vertical_placement_unverified") }
        return (layer, leadingVerticalOffset, pendingOutputProjected)
    }

    package func researchButtonTextLayerAvailability(_ handle: UInt64) -> String {
        let message = storage.buttonText[handle]
        let bounds = storage.buttonTextBounds[handle]
        return "button_enabled=\(storage.enabledButtons.contains(handle) ? 1 : 0):" +
            "text_object=\(message == nil ? 0 : 1):" +
            "bounds_words=\(bounds.map { String($0.count) } ?? "none"):" +
            "pending_ops=\(message.map { String($0.pendingOutput.count) } ?? "none"):" +
            "committed_ops=\(message.map { String($0.committedOutput.count) } ?? "none"):" +
            "text_enabled=\(message.map { $0.enabled ? "1" : "0" } ?? "none")"
    }

    static func messageFontName(_ slot: Int32, storage: ScriptStorage) -> String? {
        let key = "Font[\(slot)].Name"
        if case .string(let override) = storage.fontOverrides[key] { return override }
        return try? storage.configuration?.value(for: key)
    }

    func projectedMessageTextLayer(handle: UInt64, message: ScriptStorage.MessageObject,
                                           includeAnchor: Bool = true) -> MessageTextLayer? {
            var runs: [MessageTextLayer.Run] = []
            var width: Int32 = 24
            var height: Int32 = 24
            var colorARGB: UInt32 = 0xffff_ffff
            func fontName(_ slot: Int32) -> String? {
                Self.messageFontName(slot, storage: storage)
            }
            var currentFont = fontName(0)
            var fontSelection = ScriptStorage.MessageObject.FontSelection(legacyJapanese: message.usesLegacyJapaneseOutput)
            var rubyFont: String?
            var rubyWidth: Int32?
            var rubyHeight: Int32?
            var rubyColor: UInt32?
            var unhandledDirectives = Set<String>()
            if storage.configMessageAlphaNeedsRendering { unhandledDirectives.insert("config_message_alpha") }
            if storage.configDisplayNeedsHostUpdate { unhandledDirectives.insert("config_display_state") }
            // Both native classifiers (0x67bf08/0x67bf3c) return false
            // before consulting their tables when the reserve is zero.
            if message.kinsokuWordLength != 0 {
                if !message.prohibitedLineStart.isEmpty { unhandledDirectives.insert("kwb") }
                if !message.prohibitedLineEnd.isEmpty { unhandledDirectives.insert("kwe") }
            }
            if !message.ignoredReturnWords.isEmpty { unhandledDirectives.insert("nsw") }
            if let length = message.kinsokuWordLength, length != 0 { unhandledDirectives.insert("kwl") }
            var estimatedTracking: Int32 = 0
            for operation in message.committedOutput {
                switch operation {
                case .text(let text):
                    if !text.isEmpty { runs.append(.init(text: text, width: width, height: height, ruby: nil, colorARGB: colorARGB, fontName: currentFont, estimatedTracking: estimatedTracking)) }
                case .centeredText(let text):
                    guard !text.isEmpty else { break }
                    if let bounds = message.textBounds, runs.isEmpty || runs.last?.text.last?.isNewline == true {
                        let font = messageTextFont(name: currentFont, width: width, height: height)
                        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                            .init(kCTFontAttributeName as String): font,
                            .init(kCTKernAttributeName as String): CGFloat(estimatedTracking)
                        ]))
                        let measured = CTLineGetTypographicBounds(line, nil, nil, nil)
                        let available = Double(bounds[2]) - Double(bounds[0])
                        if measured.isFinite {
                            let indent = Int32(clamping: Int64(max(0, (available - measured) / 2).rounded(.down)))
                            if indent > 0 {
                                runs.append(.init(text: "", width: width, height: height, ruby: nil,
                                                  colorARGB: colorARGB, fontName: currentFont, horizontalAdvance: indent))
                            }
                        }
                    } else {
                        unhandledDirectives.insert("legacy_centered_text_absolute_pen_unverified")
                    }
                    runs.append(.init(text: text, width: width, height: height, ruby: nil, colorARGB: colorARGB,
                                      fontName: currentFont, estimatedTracking: estimatedTracking))
                case .ruby(let base, let annotation):
                    if !base.isEmpty {
                        let ruby = MessageTextLayer.Ruby(text: annotation, fontName: rubyFont,
                                                        width: rubyWidth, height: rubyHeight, colorARGB: rubyColor)
                        runs.append(.init(text: base, width: width, height: height, ruby: ruby,
                                          colorARGB: colorARGB, fontName: currentFont, estimatedTracking: estimatedTracking))
                    }
                case .directive("n", let operands):
                    runs.append(.init(text: "\n", width: width, height: height, ruby: nil, colorARGB: colorARGB, fontName: currentFont))
                    if !operands.isEmpty { unhandledDirectives.insert("n") }
                case .directive("i", let operands) where operands[0] > 0:
                    runs.append(.init(text: "", width: width, height: height, ruby: nil, colorARGB: colorARGB,
                                      fontName: currentFont, horizontalAdvance: operands[0]))
                case .directive("i", let operands) where operands[0] == 0:
                    break
                case .directive("pi", let operands) where operands.count == 2:
                    // The original uses this field in glyph measurement. CoreText
                    // tracking is only an approximation; vertical pitch and exact
                    // original glyph placement are not implemented here.
                    estimatedTracking = min(8192, max(-8192, operands[0]))
                    unhandledDirectives.insert("pi")
                case .directive("s", let size) where size.count >= 2:
                    width = min(8192, max(1, size[0]))
                    height = min(8192, max(1, size[1]))
                case .directive("f", let slots):
                    fontSelection.select(slots)
                    currentFont = fontName(fontSelection.slot)
                case .directive("rf", let slots) where slots.count == 1:
                    rubyFont = fontName(slots[0])
                case .directive("rs", let size) where size.count == 2:
                    rubyWidth = min(8192, max(1, size[0]))
                    rubyHeight = min(8192, max(1, size[1]))
                case .directive("rc", let color) where color.count == 1:
                    rubyColor = UInt32(bitPattern: color[0])
                case .directive("c", let color) where color.count == 1:
                    colorARGB = UInt32(bitPattern: color[0])
                case .directive("p", let position) where position == [0, 0]:
                    break
                case .directive(let name, _):
                    unhandledDirectives.insert(name)
                }
            }
            guard !runs.isEmpty else { return nil }
            let anchor = includeAnchor && storage.visualAnchorNames[handle] != nil
                ? visualAnchorOffset(handle, sampleTitlePlacement: canStartFromTitle) : VisualAnchorOffset()
            if anchor.unappliedTransform { unhandledDirectives.insert("visual_anchor_transform") }
            let camera = cameraSceneOffsetCandidate()
            if camera.unresolved { unhandledDirectives.insert("camera_translation_unapplied") }
            var canvasBounds: [Int64]?
            if message.enabled, let placement = message.placement, placement.count >= 3,
               let bounds = message.textBounds, bounds.count == 4, bounds[2] > bounds[0], bounds[3] > bounds[1] {
                var origin = [Int64(placement[0]) + anchor.x + Int64(camera.offset.x),
                              Int64(placement[1]) + anchor.y + Int64(camera.offset.y)]
                if message.usesTimedCenterText, bounds[0] == 0, bounds[1] == 0 {
                    // The audited type-4 key anchors the live message surface at 50% on both axes.
                    origin[0] -= (Int64(bounds[2]) + 1) / 2
                    origin[1] -= (Int64(bounds[3]) + 1) / 2
                }
                canvasBounds = bounds.enumerated().map { index, endpoint in
                    Int64(endpoint) + origin[index % 2]
                }
            }
            var lineBreakReserve = message.kinsokuWordLength
            if lineBreakReserve == 0 {
                // The fixed engine's 0x67bf08/0x67bf3c classifiers return
                // false before either prohibited-character table is read.
                unhandledDirectives.subtract(["kwb", "kwe", "kwl"])
                lineBreakReserve = nil
            }
            if message.returnSpacing == nil, unhandledDirectives.contains("kwe"),
               unhandledDirectives.isSubset(of: ["kwe", "kwl"]),
               (message.kinsokuWordLength ?? 1) == 1, message.prohibitedLineStart.isEmpty {
                let explicitEndUnits = Set(message.prohibitedLineEnd.utf16)
                // The fixed executable's default end table contains opening punctuation
                // and the two less-than signs. With neither table matching any text,
                // the override and default give the same result at 0x67bf3c.
                if runs.allSatisfy({ run in
                    run.ruby == nil && run.horizontalAdvance == nil &&
                        run.text.rangeOfCharacter(from: .newlines) == nil &&
                        explicitEndUnits.isDisjoint(with: run.text.utf16) &&
                        run.text.unicodeScalars.allSatisfy {
                            $0.properties.generalCategory != .openPunctuation &&
                                $0.value != 0x003c && $0.value != 0xff1c
                        }
                }) {
                    unhandledDirectives.remove("kwe")
                    unhandledDirectives.remove("kwl")
                    lineBreakReserve = nil
                }
            }
            if lineBreakReserve == nil, nativeCommandProfile == .title03,
               unhandledDirectives.contains("kwb") || unhandledDirectives.contains("kwe") {
                // The third-title message initializer at 0x51ada9 stores a
                // reserve of two. A table override does not set the reserve.
                lineBreakReserve = 2
            }
            let lineBreakCandidate = lineBreakReserve.map {
                MessageTextLayer.LineBreakCandidate(reserve: $0, prohibitedLineStart: message.prohibitedLineStart,
                                                    prohibitedLineEnd: message.prohibitedLineEnd)
            }
            let returnSpacing = message.returnSpacing.map {
                MessageTextLayer.ReturnSpacing(matching: $0.0, ordinary: $0.1, words: message.ignoredReturnWords)
            }
            if let returnSpacing {
                if returnSpacing.matching != 0 || returnSpacing.ordinary != 0 {
                    unhandledDirectives.insert("ns")
                } else {
                    unhandledDirectives.remove("nsw")
                }
            }
            return MessageTextLayer(id: handle, runs: runs, unhandledDirectives: unhandledDirectives.sorted(),
                                    lineBreakCandidate: lineBreakCandidate, returnSpacing: returnSpacing,
                                    canvasBounds: canvasBounds,
                                    surfaceMargins: message.textMargins ?? [0, 0],
                                    x: Int32(clamping: Int64(message.placement?[0] ?? 0) + anchor.x + Int64(camera.offset.x)),
                                    y: Int32(clamping: Int64(message.placement?[1] ?? 0) + anchor.y + Int64(camera.offset.y)),
                                    scaleXPercent: message.transform?.scale[0] ?? 100,
                                    scaleYPercent: message.transform?.scale[1] ?? 100, isVisible: message.enabled,
                                    priority: canvasBounds == nil ? nil :
                                        message.placement.map { Int32(clamping: Int64($0[2]) + anchor.priority) })
    }

    public struct DialogueHistoryLine: Sendable {
        public let speaker: String
        public let text: String
    }

    public var recentDialogueHistory: [DialogueHistoryLine] {
        storage.dialogueLogEntries.suffix(256).map { .init(speaker: $0.speaker, text: $0.text) }
    }

    package var hasVisibleMessageSurface: Bool { storage.messages.values.contains(where: \.enabled) }

    public var committedMessageText: [String] { messageTextLayers.map(\.text) }
}
