import Foundation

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
        public var fractionalScalePercent: SIMD2<Float>? = nil
        public var isTheoraResource = false
        package var researchVideoLayerTicks: Int32? = nil
        public package(set) var standaloneVideoLayerTicks: Int32? = nil
        public package(set) var researchButtonChecked: Bool? = nil
        package var researchButtonLocked: Bool? = nil
        package var boundTextureLocations: [Int32: ScriptLocation] = [:]
        package var clearedBoundTextureSlots: Set<Int32> = []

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
        else if let movie = storage.movies[handle] { mask = movie.outputMask }
        else { return nil }
        return (mask & output) != 0
    }

    /// Active draw-group visibility for this script thread's own object manager
    /// (`TImoScript` +0x255 at 0x529497 -> 0x523948). Image/message/button/theora
    /// objects all initialize `outputMask` to `0xff` (`0x4febd5`, `0x503c02`,
    /// `0x504171`, `0x51340c`) and skip rendering when `(mask & output) == 0`.
    public func isVisibleInActiveOutputMask(_ handle: UInt64) -> Bool {
        let output = storage.systemOutputMask
        let mask: Int32
        if let image = storage.images[handle] { mask = image.outputMask ?? 0xff }
        else if storage.buttons.contains(handle) { mask = storage.buttonOutputMasks[handle] ?? 0xff }
        else if let message = storage.messages[handle] { mask = message.outputMask ?? 0xff }
        else if let movie = storage.movies[handle] { mask = movie.outputMask }
        else { return true }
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
                } else if motion.elapsed > 0, target.scale != scale || hasUnappliedTransform(target) {
                    unresolvedScaleTransition = true
                }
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
                                        unresolvedScaleTransition || storage.configDisplayNeedsHostUpdate, drawChannel: image.drawChannel,
                                    fractionalScalePercent: fractionalScale,
                                    isTheoraResource: image.isTheoraResource, researchVideoLayerTicks: researchVideoLayerTicks,
                                    standaloneVideoLayerTicks: image.standaloneVideoLayerTick(at: storage.visualTicks),
                                    boundTextureLocations: image.boundImages,
                                    clearedBoundTextureSlots: image.clearedBoundImages,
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
            let anchor = visualAnchorOffset(handle, sampleTitlePlacement: sampleTitlePlacement)
            let isConfigurationPreview = resource.sourceSHA256 == Self.configurationFontPreviewDigest ||
                resource.sourceSHA256 == Self.configurationOpacityPreviewDigest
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
                                    boundTextureLocations: message.backgroundBoundImages)
        }
        let movies: [StaticImageLayer] = storage.movies.compactMap { handle, movie in
            guard movie.enabled, let resource = movie.resource,
                  let placement = movie.placement, placement.count >= 2 else { return nil }
            let anchor = visualAnchorOffset(handle, sampleTitlePlacement: sampleTitlePlacement)
            let clampedTicks: Int32
            if let duration = movie.durationTicks, duration > 0 {
                clampedTicks = movie.loop
                    ? ((movie.currentTimeTicks % duration) + duration) % duration
                    : min(max(0, movie.currentTimeTicks), duration - 1)
            } else {
                clampedTicks = max(0, movie.currentTimeTicks)
            }
            let resized = movie.size != nil && movie.naturalSize != nil &&
                (movie.size!.0 != movie.naturalSize!.0 || movie.size!.1 != movie.naturalSize!.1)
            return StaticImageLayer(id: handle, resource: resource,
                                    x: Int32(clamping: Int64(placement[0]) + anchor.x),
                                    y: Int32(clamping: Int64(placement[1]) + anchor.y),
                                    priority: Int32(clamping: Int64(placement.count >= 3 ? placement[2] : 0) + anchor.priority),
                                    selectedMember: 0,
                                    motionElapsedTicks: clampedTicks,
                                    motionIsAdvancing: movie.playing, opacity: 255,
                                    scaleXPercent: 100, scaleYPercent: 100, hoverResource: nil,
                                    boundRasterPreview: nil,
                                    hasExplicitAlignment: false, alignmentXPercent: 0, alignmentYPercent: 0,
                                    textureFilter: movie.textureFilter.map(Int32.init),
                                    unappliedTransform: anchor.unappliedTransform || movie.blendMode != 0 ||
                                        resized || storage.configDisplayNeedsHostUpdate,
                                    drawChannel: nil,
                                    isTheoraResource: true,
                                    standaloneVideoLayerTicks: clampedTicks)
        }
        return (images + buttons + backgrounds + movies).sorted { ($0.priority, $0.id) < ($1.priority, $1.id) }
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

        /// Project a bounded prefix using Swift extended grapheme clusters. This does not mutate stored output.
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
                        estimatedTracking: run.estimatedTracking, horizontalAdvance: run.horizontalAdvance,
                        speedOverride: run.speedOverride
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
            var width: Int32 = 24
            var height: Int32 = 24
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
            if message.kinsokuWordLength != 0 {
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
            let hasLineTable = !message.prohibitedLineStart.isEmpty || !message.prohibitedLineEnd.isEmpty
            let effectiveKinsoku = message.kinsokuWordLength ??
                (message.returnSpacing != nil ? (hasLineTable ? 1 : 0) : nil)
            var lineBreakCandidate = effectiveKinsoku.map {
                MessageTextLayer.LineBreakCandidate(reserve: $0, prohibitedLineStart: message.prohibitedLineStart,
                                                    prohibitedLineEnd: message.prohibitedLineEnd)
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

    public struct TheoraObjectSnapshot: Encodable, Sendable, Equatable {
        public let id: UInt64
        public let name: String?
        public let sourceFile: String?
        public let enabled: Bool
        public let playing: Bool
        public let loop: Bool
        public let currentTimeTicks: Int32
        public let durationTicks: Int32?
        public let placement: [Int32]?
    }

    public var theoraObjectSnapshots: [TheoraObjectSnapshot] {
        storage.movies.keys.sorted().compactMap { handle -> TheoraObjectSnapshot? in
            guard let movie = storage.movies[handle] else { return nil }
            let matches = storage.global.compactMap { key, binding -> String? in
                guard !storage.globalObjectAliases.contains(key),
                      binding.elements.count == 1,
                      binding.elements[0] == .object(handle) else { return nil }
                return String(data: key, encoding: .utf8)
            }
            let name = matches.count == 1 ? matches[0] : nil
            return TheoraObjectSnapshot(
                id: handle,
                name: name,
                sourceFile: movie.resource?.sourceFile,
                enabled: movie.enabled,
                playing: movie.playing,
                loop: movie.loop,
                currentTimeTicks: movie.currentTimeTicks,
                durationTicks: movie.durationTicks,
                placement: movie.placement)
        }
    }
}
