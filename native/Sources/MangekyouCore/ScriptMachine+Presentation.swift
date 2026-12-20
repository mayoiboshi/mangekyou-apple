import Foundation

package struct SnowWindowLayerClockSnapshotDiagnostic: Encodable, Sendable {
    package let resource: ScriptLocation
    package let candidateEnabled: Bool
    package let selectedMember: Int32?
    package let extendedContainerMetadata: Bool
    package let auxiliaryFlagsCount: Int?
    package let motionStartTick: Int64?
    package let snapshotVisualTick: Int64?
    package let currentVisualTick: Int64
    package let snapshotTimesCount: Int?
    package let snapshotAuxiliaryCount: Int?
    package let missingRequirements: [String]
}

extension ScriptMachine {
    package struct MessageLayerBindingDiagnostic: Encodable, Sendable {
        package let id: UInt64
        package let enabled: Bool
        package let placement: [Int32]?
        package let textBounds: [Int32]?
        package let committedOperationCount: Int
        package let committedUTF16Units: Int
        package let pendingOperationCount: Int
        package let pendingUTF16Units: Int
        package let backgroundSourceSHA256: String?
        package let backgroundSelectedMember: Int32?
        package let backgroundMotionElapsedTicks: Int32?
        package let backgroundBoundTextureSlots: [Int32]
        package let backgroundHasExtendedContainerMetadata: Bool
        package let backgroundLayerAuxiliaryFlagsCount: Int?
        package let backgroundClockSnapshotVisualTick: Int64?
        package let backgroundClockSnapshotTimesCount: Int?
        package let backgroundClockSnapshotAuxiliaryCount: Int?
        package let backgroundDrawGate: Bool?
        package let asEnabled: Bool
        package let apEnabled: Bool
        package let alignment: [Int32]?
        package let transformScale: [Int32]?
        package let outputMask: Int32?
    }

    package var messageLayerBindingDiagnostics: [MessageLayerBindingDiagnostic] {
        func textUnits(_ operations: [ScriptStorage.MessageObject.Output]) -> Int {
            operations.reduce(into: 0) { count, operation in
                switch operation {
                case .text(let text): count += text.utf16.count
                case .ruby(let base, let annotation): count += base.utf16.count + annotation.utf16.count
                case .directive: break
                }
            }
        }
        return storage.messages.keys.sorted().compactMap { handle in
            guard let message = storage.messages[handle] else { return nil }
            let snapshot = message.backgroundSavedLayerTimeSnapshot
            return .init(id: handle, enabled: message.enabled, placement: message.placement,
                textBounds: message.textBounds,
                committedOperationCount: message.committedOutput.count,
                committedUTF16Units: textUnits(message.committedOutput),
                pendingOperationCount: message.pendingOutput.count,
                pendingUTF16Units: textUnits(message.pendingOutput),
                backgroundSourceSHA256: message.background?.sourceSHA256,
                backgroundSelectedMember: message.backgroundSelectedMember,
                backgroundMotionElapsedTicks: message.backgroundMotionStartTick.map {
                    Int32(clamping: storage.visualTicks - $0)
                },
                backgroundBoundTextureSlots: message.backgroundBoundImages.keys.sorted(),
                backgroundHasExtendedContainerMetadata: message.backgroundHasExtendedContainerMetadata,
                backgroundLayerAuxiliaryFlagsCount: message.backgroundLayerAuxiliaryFlags?.count,
                backgroundClockSnapshotVisualTick: snapshot?.visualTick,
                backgroundClockSnapshotTimesCount: snapshot?.times.count,
                backgroundClockSnapshotAuxiliaryCount: snapshot?.auxiliary.count,
                backgroundDrawGate: message.backgroundDrawGate,
                asEnabled: message.asEnabled, apEnabled: message.apEnabled,
                alignment: message.alignment.map { [$0.0, $0.1] },
                transformScale: message.transform?.scale,
                outputMask: message.outputMask)
        }
    }

    package var snowWindowLayerClockSnapshotDiagnostics: [SnowWindowLayerClockSnapshotDiagnostic] {
        storage.messages.values.compactMap { message in
            guard let resource = message.background,
                  resource.sourceSHA256 == "19eacc32755b0f71334e17fac78e5bcf261e022e6f6031a4042c85618686d463" else {
                return nil
            }
            let snapshot = message.backgroundSavedLayerTimeSnapshot
            var missing: [String] = []
            if message.backgroundSelectedMember != 0 { missing.append("selected_member_zero") }
            if !message.backgroundHasExtendedContainerMetadata { missing.append("extended_container_metadata") }
            if message.backgroundLayerAuxiliaryFlags?.count != 256 { missing.append("auxiliary_flags_256") }
            if snapshot?.visualTick != storage.visualTicks { missing.append("snapshot_tick_matches_visual_tick") }
            if snapshot?.times.count != 256 { missing.append("snapshot_times_256") }
            if snapshot?.auxiliary.count != 256 { missing.append("snapshot_auxiliary_256") }
            return SnowWindowLayerClockSnapshotDiagnostic(
                resource: resource,
                candidateEnabled: researchSnowWindowLiveLayerClockCandidate,
                selectedMember: message.backgroundSelectedMember,
                extendedContainerMetadata: message.backgroundHasExtendedContainerMetadata,
                auxiliaryFlagsCount: message.backgroundLayerAuxiliaryFlags?.count,
                motionStartTick: message.backgroundMotionStartTick,
                snapshotVisualTick: snapshot?.visualTick,
                currentVisualTick: storage.visualTicks,
                snapshotTimesCount: snapshot?.times.count,
                snapshotAuxiliaryCount: snapshot?.auxiliary.count,
                missingRequirements: missing)
        }.sorted { $0.resource.sourceFile < $1.resource.sourceFile }
    }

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
        package var snowSpinDegrees: Float? = nil
        public var fractionalScalePercent: SIMD2<Float>? = nil
        public var isTheoraResource = false
        package var researchVideoLayerTicks: Int32? = nil
        public package(set) var standaloneVideoLayerTicks: Int32? = nil
        public package(set) var researchButtonChecked: Bool? = nil
        package var researchButtonLocked: Bool? = nil
        package var boundTextureLocations: [Int32: ScriptLocation] = [:]
        package var snowBasicSetReleased = false

        public func boundTexture(at slot: Int32) -> ScriptLocation? { boundTextureLocations[slot] }
        package var savedLayerTimeCandidate: [Int32]? = nil
        package var savedLayerAuxiliaryCandidate: [Int32]? = nil
        package var savedLayerTimeVisualTick: Int64? = nil
        package var filterOverrides: [Int32: String] = [:]
        package var imageColor: (multiply: Int32, add: Int32, duration: Int32)? = nil
        package var imageBlendMode: Int32? = nil
    }

    var usesDefaultCameraRandomTable: Bool {
        let path = "system/etc/randomtable.dat"
        guard let catalog = repositoryForPreparation?.catalog, catalog.hasResourceIndex,
              (try? catalog.variants(for: path).isEmpty) == true,
              (try? catalog.isIndexed(path)) == false else { return false }
        return true
    }

    package func sampleFifthTitleCameraForDrawing() throws -> V11CameraSaveState.RenderSample? {
        guard saveWriteHeaderVersion == 11 else { return nil }
        return try storage.v11Camera.renderSample(at: storage.visualTicks, priorities: storage.cameraPriorities,
            textureFilter: storage.cameraTextureFilter, blend: storage.cameraBlendMode,
            usesDefaultRandomTable: usesDefaultCameraRandomTable)
    }

    package mutating func configureSnowCameraTextureFilterProfile(_ enabled: Bool) {
        storage.snowCameraTextureFilterProfileEnabled = enabled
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

    package var dialogueWindowMotionLayerHandle: UInt64? {
        for (handle, image) in storage.images.sorted(by: { $0.key < $1.key }) {
            guard image.isDialogueWindowAnimation,
                  image.selectedMember == (image.enabled ? 0 : 1),
                  let elapsed = image.motionElapsedHundredths(at: storage.visualTicks),
                  elapsed < 100_000 else { continue }
            return handle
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

    func sampledImageTransitionSettings(_ handle: UInt64, _ motion: ScriptStorage.PlacementTransition)
        -> ScriptStorage.MotionSettings? {
        guard (1...Int32.max / 1024).contains(motion.duration),
              (0...motion.duration).contains(motion.elapsed),
              let image = storage.images[handle], let origin = image.placement, origin.count == 3, motion.destination.count == 3,
              let source = image.transform, let target = motion.destinationTransform,
              source.scale.count == 3, target.scale.count == 3,
              source.depth == 0, target.depth == 0, source.rotation == [0, 0, 0], target.rotation == [0, 0, 0],
              source.scale[2] == 100, target.scale[2] == 100 else { return nil }
        let mode = motion.savedMode ?? image.motion?.mode ?? image.savedPlacementMode ?? 1
        let strength = image.motion?.strength ?? image.savedPlacementStrength ?? 100
        guard ScriptStorage.PlacementTransition.canSample(mode: mode, strength: strength),
              (origin + motion.destination + source.scale + target.scale)
                  .allSatisfy({ (-16_777_216...16_777_216).contains($0) }) else { return nil }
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
                motion.sampleSavedAxis(from: placement[0], to: motion.destination[0], mode: sampled.mode, strength: sampled.strength,
                                       fifthTitle: useFifthTitlePlacementSampling),
                motion.sampleSavedAxis(from: placement[1], to: motion.destination[1], mode: sampled.mode, strength: sampled.strength,
                                       fifthTitle: useFifthTitlePlacementSampling)
            )
        }
        guard sampleTitlePlacement || settings?.mode == 3 || settings?.mode == 15 ||
              motion.savedMode == 1 || motion.savedMode == 3 || motion.savedMode == 15 else {
            return (placement[0], placement[1])
        }
        // Script queries still see the committed placement. The original
        // position evaluator quantizes remaining time to 1/1024 (0x5ab3ee).
        let fraction = motion.quantizedProgress
        let mode = motion.savedMode ?? settings?.mode ?? 1
        let strength = settings?.strength ?? storage.images[handle]?.savedPlacementStrength ?? 100
        let progress = ScriptStorage.PlacementTransition.curveProgress(mode: mode, strength: strength,
            fraction: fraction) ?? fraction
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
                                                                   mode: sampled.mode, strength: sampled.strength,
                                       fifthTitle: useFifthTitlePlacementSampling))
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
        storage.buttons.sorted().map { handle in
            ResearchButtonAvailabilitySnapshot(
                handle: handle,
                placement: storage.buttonPlacement[handle],
                scriptTarget: storage.buttonScriptTargets[handle],
                userIntegers: storage.buttonUserIntegers[handle] ?? [:],
                knownLockByte: storage.unknownSavedButtonLocks.contains(handle)
                    ? nil : storage.buttonLocks[handle, default: 0],
                enabled: storage.enabledButtons.contains(handle),
                actionSelectionUnknown: storage.buttonActionSelectionUnknown.contains(handle))
        }
    }

    public var staticImageLayers: [StaticImageLayer] {
        let sampleTitlePlacement = canStartFromTitle
        func hasUnappliedTransform(_ transform: ScriptStorage.ImageTransform?) -> Bool {
            guard let transform else { return false }
            return transform.depth != 0 || transform.scale[2] != 100 || transform.rotation.contains { $0 != 0 }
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
            // Snow +68 is the floating Z angle passed to 0x5d2139.
            // The rounded +945 value is only the saved integer field.
            var snowSpinDegrees: Float?
            var unresolvedScaleTransition = false
            var fractionalScale: SIMD2<Float>?
            if let motion = storage.placementTransitions[handle], let target = motion.destinationTransform {
                if let settings = sampledImageTransitionSettings(handle, motion) {
                    priority = motion.sampleSavedAxis(from: priority, to: motion.destination[2],
                                                      mode: settings.mode, strength: settings.strength,
                                                       fifthTitle: useFifthTitlePlacementSampling)
                    var sampled = SIMD2<Float>(repeating: 0)
                    for axis in 0..<2 {
                        let value = motion.sampleAxis(from: scale[axis], to: target.scale[axis],
                                                      mode: settings.mode, strength: settings.strength,
                                                       fifthTitle: useFifthTitlePlacementSampling)
                        sampled[axis] = value
                        if let exact = Int32(exactly: value) { scale[axis] = exact }
                        else { unresolvedScaleTransition = true }
                    }
                    if unresolvedScaleTransition { fractionalScale = sampled }
                } else if resource.sourceSHA256 == "bcac4d54a7a932e13c802c1294601497c5fb59ae06399798cb6fa793f011b17c",
                          resource.rangeSHA256 == resource.sourceSHA256, resource.byteOffset == 0,
                          placement == [960, 540, 320], motion.destination == placement,
                          motion.duration == 100_000, (0..<motion.duration).contains(motion.elapsed),
                          target.rotation == [0, 0, -360], target.depth == 0, target.loop == -1,
                          target.scale == scale, scale == [100, 100, 100],
                          !anchor.unappliedTransform, !storage.configDisplayNeedsHostUpdate,
                          !hasUnappliedTransform(image.transform),
                          (motion.savedMode ?? image.motion?.mode ?? image.savedPlacementMode) == 3,
                          let strength = image.motion?.strength ?? image.savedPlacementStrength,
                          ScriptStorage.PlacementTransition.canSample(mode: 3, strength: strength) {
                    snowSpinDegrees = motion.sampleAxis(from: 0, to: -360, mode: 3,
                        strength: strength, fifthTitle: true)
                } else if motion.elapsed > 0, target.scale != scale || hasUnappliedTransform(target) {
                    unresolvedScaleTransition = true
                }
            } else if storage.placementTransitions[handle] == nil,
                      let pose = image.transform, pose.depth == 0, pose.loop == 0,
                      pose.rotation == SnowFixedRotation.zTurn.angles,
                      pose.scale == [100, 100, 100], placement == [960, 540, 520],
                      !anchor.unappliedTransform, !storage.configDisplayNeedsHostUpdate,
                      SnowFixedRotation.zTurn.matches(resource, scale: pose.scale,
                          enabled: image.enabled, drawable: image.isDrawable) {
                snowSpinDegrees = Float(pose.rotation[2])
            }
            return StaticImageLayer(id: handle, resource: resource,
                                    x: Int32(clamping: Int64(x) + anchor.x),
                                    y: Int32(clamping: Int64(y) + anchor.y),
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
                                    unappliedTransform: anchor.unappliedTransform || hasUnappliedTransform(image.transform) ||
                                        unresolvedScaleTransition || snowSpinDegrees != nil || storage.configDisplayNeedsHostUpdate, drawChannel: image.drawChannel,
                                    snowSpinDegrees: snowSpinDegrees, fractionalScalePercent: fractionalScale,
                                    isTheoraResource: image.isTheoraResource, researchVideoLayerTicks: researchVideoLayerTicks,
                                    standaloneVideoLayerTicks: image.standaloneVideoLayerTick(at: storage.visualTicks),
                                    boundTextureLocations: image.boundImages,
                                    snowBasicSetReleased: image.snowBasicSetReleased,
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
            return StaticImageLayer(id: handle, resource: resource,
                                    x: Int32(clamping: Int64(x) + anchor.x), y: Int32(clamping: Int64(y) + anchor.y),
                                    priority: Int32(clamping: Int64(placement[2]) + anchor.priority), selectedMember: storage.buttonSelectedMembers[handle],
                                    motionElapsedTicks: storage.buttonMotionStartTicks[handle].map {
                                        Int32(clamping: storage.visualTicks - $0)
                                    },
                                    motionIsAdvancing: storage.enabledButtons.contains(handle) &&
                                        storage.buttonSelectedMembers[handle] != nil,
                                    opacity: 255, scaleXPercent: scale.x, scaleYPercent: scale.y,
                                    hoverResource: !checkedPage && storage.buttonIsKnownUnlocked(handle) ? textures?[1] : nil,
                                    boundRasterPreview: nil, hasExplicitAlignment: false, alignmentXPercent: 0, alignmentYPercent: 0, textureFilter: nil,
                                    unappliedTransform: anchor.unappliedTransform || storage.unknownSavedButtonChecks.contains(handle) ||
                                        storage.unknownSavedButtonLocks.contains(handle) || storage.configDisplayNeedsHostUpdate, drawChannel: nil,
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
            // The V11 image draw byte (+0x9f9) is independent of message text
            // enablement. A restored disabled window with no selected action
            // contributes no background. Its text is still presented separately.
            if message.backgroundDrawGate == false, message.backgroundSelectedMember == nil,
               message.backgroundMotionStartTick == nil, message.backgroundBoundImages.isEmpty,
               resource.sourceSHA256 == "19eacc32755b0f71334e17fac78e5bcf261e022e6f6031a4042c85618686d463" {
                return nil
            }
            let anchor = visualAnchorOffset(handle, sampleTitlePlacement: sampleTitlePlacement)
            let isConfigurationPreview = resource.sourceSHA256 == Self.configurationFontPreviewDigest ||
                resource.sourceSHA256 == Self.configurationOpacityPreviewDigest
            let liveWindowClock = researchSnowWindowLiveLayerClockCandidate &&
                resource.sourceSHA256 == "19eacc32755b0f71334e17fac78e5bcf261e022e6f6031a4042c85618686d463" &&
                message.backgroundSelectedMember == 0 && message.backgroundHasExtendedContainerMetadata &&
                message.backgroundLayerAuxiliaryFlags?.count == 256 &&
                message.backgroundSavedLayerTimeSnapshot?.visualTick == storage.visualTicks &&
                message.backgroundSavedLayerTimeSnapshot?.times.count == 256 &&
                message.backgroundSavedLayerTimeSnapshot?.auxiliary.count == 256
            return StaticImageLayer(id: handle, resource: resource,
                                    x: Int32(clamping: Int64(placement[0]) + anchor.x),
                                    y: Int32(clamping: Int64(placement[1]) + anchor.y),
                                    priority: Int32(clamping: Int64(placement[2]) + anchor.priority), selectedMember: message.backgroundSelectedMember,
                                    motionElapsedTicks: message.backgroundMotionStartTick.map { Int32(clamping: storage.visualTicks - $0) },
                                    motionIsAdvancing: message.backgroundMotionStartTick != nil, opacity: 255,
                                    scaleXPercent: message.transform?.scale[0] ?? 100,
                                    scaleYPercent: message.transform?.scale[1] ?? 100, hoverResource: nil,
                                    boundRasterPreview: message.backgroundBoundImages[0],
                                    hasExplicitAlignment: message.alignment != nil, alignmentXPercent: message.alignment?.0 ?? 0, alignmentYPercent: message.alignment?.1 ?? 0, textureFilter: nil,
                                    unappliedTransform: anchor.unappliedTransform || hasUnappliedTransform(message.transform) ||
                                        (storage.configMessageAlphaNeedsRendering && !isConfigurationPreview) ||
                                        storage.configDisplayNeedsHostUpdate, drawChannel: message.drawChannel,
                                    boundTextureLocations: message.backgroundBoundImages,
                                    savedLayerTimeCandidate: liveWindowClock ? message.backgroundSavedLayerTimeSnapshot?.times : nil,
                                    savedLayerAuxiliaryCandidate: liveWindowClock ? message.backgroundSavedLayerTimeSnapshot?.auxiliary : nil,
                                    savedLayerTimeVisualTick: liveWindowClock ? message.backgroundSavedLayerTimeSnapshot?.visualTick : nil)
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
            public var speedOverride: Int32? = nil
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
        guard storage.enabledButtons.contains(handle), var message = storage.buttonText[handle],
              let bounds = storage.buttonTextBounds[handle], bounds.count == 4,
              message.pendingOutput.isEmpty, !message.committedOutput.isEmpty else { return nil }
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
        return (layer, leadingVerticalOffset)
    }

    static func messageFontName(_ slot: Int32, storage: ScriptStorage) -> String? {
        let key = "Font[\(slot)].Name"
        if case .string(let override) = storage.fontOverrides[key] { return override }
        return try? storage.configuration?.value(for: key)
    }

    func projectedMessageTextLayer(handle: UInt64, message: ScriptStorage.MessageObject,
                                           includeAnchor: Bool = true) -> MessageTextLayer? {
            var runs: [MessageTextLayer.Run] = []
            let defaultSize: Int32 = 24
            var width = defaultSize
            var height = defaultSize
            var colorARGB: UInt32 = 0xffff_ffff
            func fontName(_ slot: Int32) -> String? {
                Self.messageFontName(slot, storage: storage)
            }
            var currentFont = fontName(0)
            var rubyFont: String?
            var rubyWidth: Int32?
            var rubyHeight: Int32?
            var rubyColor: UInt32?
            var unhandledDirectives = Set<String>()
            if storage.configMessageAlphaNeedsRendering { unhandledDirectives.insert("config_message_alpha") }
            if storage.configDisplayNeedsHostUpdate { unhandledDirectives.insert("config_display_state") }
            // Both native classifiers (0x67bf08/0x67bf3c) return false
            // before consulting their tables when the reserve is zero.
            let lineBreakReserve = message.effectiveKinsokuWordLength
            if lineBreakReserve != 0 {
                if !message.prohibitedLineStart.isEmpty { unhandledDirectives.insert("kwb") }
                if !message.prohibitedLineEnd.isEmpty { unhandledDirectives.insert("kwe") }
            }
            if !message.ignoredReturnWords.isEmpty { unhandledDirectives.insert("nsw") }
            if let length = message.kinsokuWordLength, length != 0 { unhandledDirectives.insert("kwl") }
            var estimatedTracking: Int32 = 0
            var speedOverride: Int32?
            for operation in message.committedOutput {
                switch operation {
                case .text(let text):
                    if !text.isEmpty { runs.append(.init(text: text, width: width, height: height, ruby: nil, colorARGB: colorARGB, fontName: currentFont, estimatedTracking: estimatedTracking, speedOverride: speedOverride)) }
                case .ruby(let base, let annotation):
                    if !base.isEmpty {
                        let ruby = MessageTextLayer.Ruby(text: annotation, fontName: rubyFont,
                                                        width: rubyWidth, height: rubyHeight, colorARGB: rubyColor)
                        runs.append(.init(text: base, width: width, height: height, ruby: ruby,
                                          colorARGB: colorARGB, fontName: currentFont, estimatedTracking: estimatedTracking,
                                          speedOverride: speedOverride))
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
                case .directive("s", let size) where size.isEmpty:
                    width = defaultSize
                    height = defaultSize
                case .directive("s", let size) where size.count >= 2:
                    width = min(8192, max(1, size[0]))
                    height = min(8192, max(1, size[1]))
                case .directive("f", let slots) where slots.count == 1:
                    currentFont = fontName(slots[0])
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
                case .directive("spd", let values) where values.count == 1:
                    speedOverride = values[0] == -1 ? nil : values[0]
                case .directive(let name, _):
                    unhandledDirectives.insert(name)
                }
            }
            guard !runs.isEmpty else { return nil }
            let anchor = includeAnchor && storage.visualAnchorNames[handle] != nil
                ? visualAnchorOffset(handle, sampleTitlePlacement: canStartFromTitle) : VisualAnchorOffset()
            if anchor.unappliedTransform { unhandledDirectives.insert("visual_anchor_transform") }
            var canvasBounds: [Int64]?
            if message.enabled, let placement = message.placement, placement.count >= 3,
               let bounds = message.textBounds, bounds.count == 4, bounds[2] > bounds[0], bounds[3] > bounds[1] {
                var origin = [Int64(placement[0]) + anchor.x, Int64(placement[1]) + anchor.y]
                if message.usesTimedCenterText, bounds[0] == 0, bounds[1] == 0 {
                    // The audited type-4 key anchors the live message surface at 50% on both axes.
                    origin[0] -= (Int64(bounds[2]) + 1) / 2
                    origin[1] -= (Int64(bounds[3]) + 1) / 2
                }
                canvasBounds = bounds.enumerated().map { index, endpoint in
                    Int64(endpoint) + origin[index % 2]
                }
            }
            var lineBreakCandidate = lineBreakReserve.map {
                MessageTextLayer.LineBreakCandidate(reserve: $0, prohibitedLineStart: message.prohibitedLineStart,
                                                    prohibitedLineEnd: message.prohibitedLineEnd)
            }
            if message.returnSpacing == nil, unhandledDirectives.contains("kwe"),
               unhandledDirectives.isSubset(of: ["kwe", "kwl"]),
               lineBreakReserve == 1, message.prohibitedLineStart.isEmpty {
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
                    lineBreakCandidate = nil
                }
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
                                    x: Int32(clamping: Int64(message.placement?[0] ?? 0) + anchor.x),
                                    y: Int32(clamping: Int64(message.placement?[1] ?? 0) + anchor.y),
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
