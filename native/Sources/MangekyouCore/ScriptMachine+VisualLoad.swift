import Foundation

extension ScriptMachine {
    mutating func loadVisualResource(_ step: inout ScriptStep, handle: UInt64) throws {
        let record = step.record
        try record.arity(1)
        let operand = try record.field(0)
        let value: ScriptValue
        if operand.isEmpty {
            // The dialog layout leaves the filename field empty for a rasterless button.
            value = .string("")
        } else {
            value = try ScriptExpression.parse(operand).readOnly(in: step.storage, rejectingMutation: "mutating_image_operand_outside_profile")
        }
        guard case .string(let path) = value, var activeRepository = step.repository else {
            throw ResourceError.rejected("image_resource_path_or_catalog")
        }
        defer { step.repository = activeRepository }
        if path.isEmpty, step.storage.buttons.contains(handle) {
            if allowImageFileLogCandidate && !imageFileLogDiagnosticTargetKeySHA256s.isEmpty {
                step.imageFileLogDiagnosticBindingHandle = handle
            }
            // The drawable loader at 0x6c7093 forwards nil to 0x5ad775.
            step.storage.buttonResources.removeValue(forKey: handle)
            step.storage.buttonResourceMemberCounts.removeValue(forKey: handle)
            step.storage.buttonHasExtendedContainerMetadata.remove(handle)
            step.storage.buttonSelectedMembers.removeValue(forKey: handle)
            step.storage.buttonMotionStartTicks.removeValue(forKey: handle)
            step.storage.buttonLayerAuxiliaryFlags.removeValue(forKey: handle)
            step.storage.buttonSavedLayerTimeSnapshots.removeValue(forKey: handle)
            step.storage.buttonActionSelectionUnknown.remove(handle)
            step.storage.buttonImages.removeValue(forKey: handle)
            step.storage.buttonResourceNames.removeValue(forKey: handle)
            step.storage.buttonImageNames.removeValue(forKey: handle)
            step.action = "button_empty_path_release_candidate"
            return
        }
        if path.isEmpty, step.storage.messages[handle] != nil {
            if allowImageFileLogCandidate && !imageFileLogDiagnosticTargetKeySHA256s.isEmpty {
                step.imageFileLogDiagnosticBindingHandle = handle
            }
            // Clearing an empty message background is a local candidate rule.
            // FUN_0067dd6c loads three child images and is not evidence for
            // the serialized message background loader; that relationship
            // remains not_tested.
            step.storage.messages[handle]?.background = nil
            step.storage.messages[handle]?.backgroundName = nil
            step.storage.messages[handle]?.backgroundBoundImages.removeAll()
            step.storage.messages[handle]?.backgroundBoundImageNames.removeAll()
            step.storage.messages[handle]?.backgroundMemberCount = 0
            step.storage.messages[handle]?.backgroundSelectedMember = nil
            step.storage.messages[handle]?.backgroundMotionStartTick = nil
            step.storage.messages[handle]?.backgroundHasExtendedContainerMetadata = false
            step.storage.messages[handle]?.backgroundLayerAuxiliaryFlags = Array(repeating: 1, count: 256)
            step.storage.messages[handle]?.backgroundSavedLayerTimeSnapshot = nil
            step.storage.messages[handle]?.backgroundMotionElapsedBeforeSpeedChange = 0
            step.storage.messages[handle]?.backgroundRestoredMotionThreshold = nil
            step.storage.messages[handle]?.backgroundRestoredMotionRemainder = 0
            step.storage.messages[handle]?.backgroundExtendedDefaultsPrepared = false
            step.action = "message_empty_background_release_candidate"
            return
        }
        if path.isEmpty, var image = step.storage.images[handle] {
            if allowImageFileLogCandidate && !imageFileLogDiagnosticTargetKeySHA256s.isEmpty {
                step.imageFileLogDiagnosticBindingHandle = handle
            }
            // The nil filename branch at 0x5ad775 releases the image payload.
            image.resource = nil
            image.resourceName = nil
            image.isTheoraResource = false
            image.standaloneVideoDuration = nil
            image.resourceLoadLocation = nil
            image.boundImages.removeAll()
            image.boundImageNames.removeAll()
            image.snowBasicSetReleased = false
            image.hasExtendedContainerMetadata = false
            image.extendedDefaultsPrepared = false
            image.extendedScalarValues.removeAll()
            image.width = nil
            image.height = nil
            image.selectedMember = nil
            image.motionStartTick = nil
            image.savedLayerTimeSnapshot = nil
            image.layerAuxiliaryFlags = Array(repeating: 1, count: 256)
            image.motionElapsedBeforeSpeedChange = 0
            image.restoredMotionThreshold = nil
            image.restoredMotionRemainder = 0
            image.layerClockRemainder = 0
            image.memberCount = 0
            step.storage.images[handle] = image
            step.action = "image_empty_path_release_candidate"
            return
        }
        let capturePrefix = "$$$gamethreadimagez,"
        let foldedPath = asciiLower(path)
        if foldedPath.hasPrefix(capturePrefix), foldedPath.hasSuffix(".bmp"),
           let priority = Int32(foldedPath.dropFirst(capturePrefix.count).dropLast(4)) {
            // imoscripter_base.s maps %%%capture_ operands into this host namespace.
            guard step.storage.linkedPrimaryPlayMode != nil, step.storage.images[handle] != nil else {
                throw ResourceError.rejected("game_thread_image_capture_required: \(priority)")
            }
            let scene: ScreenCaptureRequest.Scene = isLinkedLogTask && pendingMemoryCheckpointRestore == .temporary &&
                savedExecutionCandidate != nil ? .restoredCheckpoint : .suspendedPrimary
            screenCaptureRequest = ScreenCaptureRequest(priority: priority, scene: scene,
                                                        location: record.location, handle: handle)
            phase = .waitingForScreenCapture
            step.action = "game_thread_image_capture_request_candidate"
            return
        }
        let logical = try activeRepository.catalog.resourcePath(path,currentSourceFile: record.location.sourceFile)
        let (reference, data) = try activeRepository.readResource(logical)
        let resourceLocation = ScriptLocation(sourceFile: reference.sourceFile,sourceSHA256: reference.sourceSHA256,
            byteOffset: 0,byteLength: data.count,rangeSHA256: data.sha256Hex,lineNumber: 1)
        step.resourceLocation = resourceLocation
        guard let imageLoader else { throw ResourceError.rejected("image_object_decoder_required") }
        let (width, height, memberCount) = try imageLoader(data)
        let motionOnly = width == 0 && height == 0 && memberCount == 0 &&
            (step.storage.images[handle] != nil || step.storage.buttons.contains(handle)) &&
            imageMotionNames?(resourceLocation)?.isEmpty == false
        guard motionOnly || ((1...16_000).contains(width) && (1...16_000).contains(height)) else {
            throw ResourceError.rejected("image_object_dimensions")
        }
        if allowImageFileLogCandidate && !imageFileLogDiagnosticTargetKeySHA256s.isEmpty {
            step.imageFileLogDiagnosticBindingHandle = handle
        }
        if allowImageFileLogCandidate {
            let key = Data(asciiLower(logical.replacingOccurrences(of: "/", with: "\\")).utf8)
            let keySHA256 = imageFileLogKeySHA256(logical)
            let previousValue = step.storage.fileLogValues[key]
            step.imageFileLogOutcome = try step.storage.recordImageFileLogCandidate(logical)
            if imageFileLogDiagnosticTargetKeySHA256s.contains(keySHA256) {
                let currentValue = step.storage.fileLogValues[key]
                let image = step.storage.images[handle]
                if researchStopAtDrawBoundaryForImageFileLogCandidate && step.imageFileLogOutcome == .matched {
                    step.researchStopAtDrawBoundaryAfterTargetFileLog = true
                }
                step.imageFileLogDiagnostic = ImageFileLogDiagnosticEvent(
                    kind: "decoded_resource_filelog_candidate", step: executedSteps + 1,
                    sourceLocation: record.location,
                    callerLocations: boundedScriptCallSiteStack(step.storage.frames),
                    callDepth: step.storage.frames.count,
                    instruction: record.command ?? "unknown", objectHandle: handle,
                    bindingGeneration: nextImageFileLogDiagnosticBindingGeneration(for: handle),
                    filterOverrideIndicesAtLoad: image?.filterOverrides.keys.sorted() ?? [],
                    filterDescriptorSHA256sAtLoad: (image?.filterOverrides.sorted(by: { $0.key < $1.key }) ?? []).map {
                        "\($0.key):\(Data($0.value.utf8).sha256Hex)"
                    },
                    boundTextureSlotsAtLoad: image?.boundImages.keys.sorted() ?? [],
                    keySHA256: keySHA256,
                    resourceSHA256: resourceLocation.rangeSHA256,
                    outcome: step.imageFileLogOutcome?.rawValue ?? "unknown",
                    valueBefore: previousValue, valueAfter: currentValue,
                    valueDelta: currentValue.map { Int64($0) - Int64(previousValue ?? 0) },
                    resourceDecoded: true,
                    displayEvidence: "not_observed_by_core_renderer")
            }
            if step.imageFileLogOutcome == .noMatch, firstImageFileLogNoMatchSnapshot == nil {
                step.imageFileLogSnapshot = step.storage.fileLogPatternSnapshot()
            }
        }
        if step.storage.buttons.contains(handle) {
            step.storage.buttonResources[handle] = step.resourceLocation
            step.storage.buttonResourceNames[handle] = path
            step.storage.buttonResourceMemberCounts[handle] = memberCount
            if data.starts(with: Data("abmp12".utf8)) {
                step.storage.buttonHasExtendedContainerMetadata.insert(handle)
            } else {
                step.storage.buttonHasExtendedContainerMetadata.remove(handle)
            }
            let motionCount = imageMotionNames?(resourceLocation)?.count ?? 0
            if memberCount > 0 || motionCount > 0 {
                let rowFlags = imageLayerFlags?(resourceLocation, 0)
                step.storage.selectNativeButtonMotion(handle, index: 0,
                    at: step.storage.visualTicks, rowFlags: rowFlags)
            } else {
                step.storage.buttonSelectedMembers.removeValue(forKey: handle)
                step.storage.buttonMotionStartTicks.removeValue(forKey: handle)
                step.storage.buttonSavedLayerTimeSnapshots.removeValue(forKey: handle)
                step.storage.buttonLayerAuxiliaryFlags[handle] = Array(repeating: 1, count: 256)
            }
            step.action = "button_resource_load_candidate"
        } else if step.storage.messages[handle] != nil {
            // This local candidate binds the resolved catalog resource.
            // The fixed-EXE relationship between its message image reload
            // path and the inspected command dispatcher remains not_tested.
            step.storage.messages[handle]?.backgroundDrawGate = nil
            step.storage.messages[handle]?.background = step.resourceLocation
            step.storage.messages[handle]?.backgroundName = path
            step.storage.messages[handle]?.backgroundBoundImages.removeAll()
            step.storage.messages[handle]?.backgroundBoundImageNames.removeAll()
            step.storage.messages[handle]?.backgroundMemberCount = memberCount
            step.storage.messages[handle]?.backgroundSelectedMember = nil
            step.storage.messages[handle]?.backgroundMotionStartTick = nil
            step.storage.messages[handle]?.backgroundHasExtendedContainerMetadata = data.starts(with: Data("abmp12".utf8))
            step.storage.messages[handle]?.backgroundLayerAuxiliaryFlags = Array(repeating: 1, count: 256)
            step.storage.messages[handle]?.backgroundSavedLayerTimeSnapshot = nil
            step.storage.messages[handle]?.backgroundMotionElapsedBeforeSpeedChange = 0
            step.storage.messages[handle]?.backgroundRestoredMotionThreshold = nil
            step.storage.messages[handle]?.backgroundRestoredMotionRemainder = 0
            step.storage.messages[handle]?.backgroundExtendedDefaultsPrepared = false
            step.action = "message_background_load_candidate"
        } else {
            guard var image = step.storage.images[handle] else {
                throw ResourceError.rejected("image_load_requires_image_scope")
            }
            image.extendedDefaultsPrepared = false
            image.extendedScalarValues.removeAll()
            if image.resource != step.resourceLocation {
                // A restored update threshold belongs to the previous image resource.
                image.restoredMotionThreshold = nil
            }
            image.resource = step.resourceLocation
            image.resourceName = path
            let theoraDimensions = data.starts(with: Data("OggS".utf8))
                ? try? ScriptMovieHeader.theoraDimensions(data) : nil
            if let theoraDimensions {
                guard theoraDimensions.0 == width, theoraDimensions.1 == height else {
                    throw ResourceError.rejected("theora_image_header_dimensions_mismatch")
                }
            }
            image.isTheoraResource = theoraDimensions != nil
            image.standaloneVideoDuration = theoraDimensions != nil && path.lowercased().hasSuffix(".ogv")
                ? try? ScriptMovieHeader.standaloneTheoraDuration(data) : nil
            image.resourceLoadLocation = record.location
            image.boundImages.removeAll()
            image.boundImageNames.removeAll()
            image.snowBasicSetReleased = false
            // A decoded standalone image has no ABMP extended data table.
            image.hasExtendedContainerMetadata = data.starts(with: Data("abmp12".utf8))
            image.width = motionOnly ? nil : width
            image.height = motionOnly ? nil : height
            image.memberCount = memberCount
            if image.hasExtendedContainerMetadata {
                image.layerAuxiliaryFlags = Array(repeating: 1, count: 256)
                image.savedLayerTimeSnapshot = .init(times: Array(repeating: 0, count: 256),
                    auxiliary: Array(repeating: 0, count: 256), visualTick: step.storage.visualTicks)
            }
            // The successful image loader calls 0x57e96c, which
            // initializes the selected motion through 0x57e840(..., 0, 0).
            let standaloneVideoAction = theoraDimensions != nil && memberCount == 1
            let motionCount = imageMotionNames?(resourceLocation)?.count ?? 0
            if memberCount > 0 || motionCount > 0 || standaloneVideoAction {
                image.selectNativeMotion(0, at: step.storage.visualTicks,
                    rowFlags: imageLayerFlags?(resourceLocation, 0))
            } else {
                image.selectedMember = nil
                image.motionStartTick = nil
                if !image.hasExtendedContainerMetadata {
                    image.savedLayerTimeSnapshot = nil
                    image.layerAuxiliaryFlags = Array(repeating: 1, count: 256)
                }
                image.motionElapsedBeforeSpeedChange = 0
                image.restoredMotionThreshold = nil
                image.restoredMotionRemainder = 0
                image.layerClockRemainder = 0
            }
            step.storage.images[handle] = image
            step.action = "image_load_candidate"
        }
        step.imageFileLogDiagnostic?.postDecodeBindingAction = step.action
        return
    }

    package func imageFileLogDiagnosticBindingSnapshot(for handle: UInt64) -> ImageFileLogDiagnosticBindingSnapshot {
        let generation = imageFileLogDiagnosticBindingGenerations[handle] ?? 0
        if let image = storage.images[handle] {
            return .init(objectHandle: handle, bindingGeneration: generation, bindingKind: "image",
                         resourceSHA256: image.resource?.sourceSHA256, drawable: image.isDrawable,
                         hasPlacement: image.placement != nil)
        }
        if let message = storage.messages[handle] {
            return .init(objectHandle: handle, bindingGeneration: generation, bindingKind: "message_background",
                         resourceSHA256: message.background?.sourceSHA256, drawable: message.enabled,
                         hasPlacement: message.placement != nil)
        }
        if let resource = storage.buttonResources[handle] {
            return .init(objectHandle: handle, bindingGeneration: generation, bindingKind: "button_resource",
                         resourceSHA256: resource.sourceSHA256, drawable: storage.enabledButtons.contains(handle),
                         hasPlacement: storage.buttonPlacement[handle] != nil)
        }
        return .init(objectHandle: handle, bindingGeneration: generation, bindingKind: "absent",
                     resourceSHA256: nil, drawable: false, hasPlacement: false)
    }
}

extension ScriptMachine {
    // Preserve only a live AVG session's registrations. Never manufacture a
    // path, replace a lock or transfer FileLog values from a different bank.
    package mutating func preserveSnowFileLogRegistration(from parent: ScriptMachine) throws {
        guard !parent.storage.fileLogPaths.isEmpty, parent.storage.fileLogLocked == false,
              storage.fileLogLocked != true, !allowImageFileLogCandidate,
              storage.fileLogValues == parent.storage.fileLogValues,
              storage.fileLogPaths.isEmpty || storage.fileLogPaths == parent.storage.fileLogPaths else {
            throw ResourceError.rejected("snow_live_file_log_registration_unavailable")
        }
        storage.fileLogPaths = parent.storage.fileLogPaths
        storage.fileLogLocked = parent.storage.fileLogLocked
    }

    // Mirror the active Snow album script's still-image lookup order
    // (main.s:305-322,425-432). Ignore movies and action containers.
    // A higher-priority indexed variant blocks fallback even if not copied.
    package struct VisibleSnowCG {
        package let handle: UInt64
        package let source: ScriptLocation
        package let entry: String
        fileprivate let logical: String
    }

    package func visibleSnowCGCandidates() throws -> [VisibleSnowCG] {
        guard phase == .waitingForEvent, hasScopedStop, !allowImageFileLogCandidate,
              !isWaitingForStoryChoice, storage.fileLogLocked == false,
              !storage.fileLogPaths.isEmpty, let catalog = repository?.catalog, catalog.hasResourceIndex,
              let directory = repository?.directory,
              let story = sourceVisits.values.filter({ $0.lastLocation.sourceFile.contains("/scenario/本編/") })
                .max(by: { $0.lastStep < $1.lastStep }),
              story.lastLocation.sourceFile.hasPrefix("data8.pack/scenario/本編/"),
              playbackStatus.currentLocation?.sourceFile.hasSuffix("/imoscripter_custom.s") == true,
              try catalog.resolve("script/albummode/main.s").sourceSHA256 ==
                "3001c57648b38b62d829447a69e7a11e14b2f989e76b259bd1d031169c4efbf1" else {
            throw ResourceError.rejected("snow_visible_cg_story_context_required")
        }
        var stems: [Data: String] = [:]
        for page in 1...3 {
            let ref = try catalog.resolve("thumbnail/album/list_c0\(page).txt")
            let bytes = try directory.read(ref.sourceFile, limit: 512 * 1024)
            guard bytes.sha256Hex == ref.sourceSHA256, bytes.starts(with: [0xff, 0xfe]),
                  let text = String(data: bytes.dropFirst(2), encoding: .utf16LittleEndian) else {
                throw ResourceError.rejected("snow_album_list_identity_or_encoding")
            }
            let rows = text.split(whereSeparator: { $0.isNewline })
            guard rows.count == (page == 3 ? 2 : 24) else {
                throw ResourceError.rejected("snow_album_list_size")
            }
            for (index, row) in rows.enumerated() {
                let fields = row.split(separator: ",", omittingEmptySubsequences: false)
                let entry = String(format: "cg_%02d", (page - 1) * 24 + index + 1)
                guard (2...2048).contains(fields.count), fields.first.map(String.init) == entry else {
                    throw ResourceError.rejected("snow_album_row_identity")
                }
                for field in fields.dropFirst() where !field.isEmpty {
                    let stem = asciiLower(String(field))
                    guard stem.utf8.count <= 512, !stem.contains("/"), !stem.contains("\\"),
                          !stem.contains(".") else { continue }
                    stems[Data(stem.utf8)] = entry
                }
            }
        }
        var result: [VisibleSnowCG] = []
        for layer in staticImageLayers {
            let source = layer.resource
            guard layer.opacity == 255, !layer.unappliedTransform, layer.filterOverrides.isEmpty,
                  !layer.isTheoraResource, layer.boundTextureLocations.isEmpty,
                  source.byteOffset == 0, source.rangeSHA256 == source.sourceSHA256,
                  let ref = catalog.reference(forPhysical: source.sourceFile),
                  ref.sourceSHA256 == source.sourceSHA256 else { continue }
            let logical = asciiLower(ref.logicalPath.replacingOccurrences(of: "\\", with: "/"))
            guard logical.hasSuffix(".png") || logical.hasSuffix(".jpg"),
                  let leaf = logical.split(separator: "/").last else { continue }
            let stem = String(leaf.dropLast(4))
            guard let entry = stems[Data(stem.utf8)] else { continue }
            var first: String?
            search: for folder in ["画像/ev/", "画像/cutin/", "画像/"] {
                for ext in [".jpg", ".png", ".b", ""] {
                    let path = folder + stem + ext
                    if try catalog.isIndexed(path) || !catalog.variants(for: path).isEmpty {
                        first = path
                        break search
                    }
                }
            }
            guard let first, Data(first.utf8) == Data(logical.utf8),
                  try catalog.resolve(first) == ref else { continue }
            let key = first.replacingOccurrences(of: "/", with: "\\")
            guard try storage.imageFileLogEligibility(key) == .matched else { continue }
            result.append(.init(handle: layer.id, source: source, entry: entry, logical: key))
            guard result.count <= 8 else { throw ResourceError.rejected("snow_visible_cg_layer_limit") }
        }
        return result
    }

    package mutating func recordVisibleSnowCG(_ handles: Set<UInt64>) throws -> [String] {
        let candidates = try visibleSnowCGCandidates().filter { handles.contains($0.handle) }
        guard !handles.isEmpty, candidates.count == handles.count else {
            throw ResourceError.rejected("snow_visible_cg_binding_mismatch")
        }
        var staged = storage
        var outcomes: [String] = []
        for item in candidates {
            if (staged.fileLogValues[Data(item.logical.utf8)] ?? 0) > 0 {
                outcomes.append(item.entry + "=already_recorded")
                continue
            }
            guard try staged.recordImageFileLogCandidate(item.logical) == .matched else {
                throw ResourceError.rejected("snow_visible_cg_gate_changed")
            }
            outcomes.append(item.entry + "=inferred")
        }
        storage = staged
        return outcomes
    }
}
