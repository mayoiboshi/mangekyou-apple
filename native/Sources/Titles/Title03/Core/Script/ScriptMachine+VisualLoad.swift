import Foundation

extension ScriptMachine {
    mutating func loadVisualResource(_ step: inout ScriptStep, handle: UInt64) throws {
        let record = step.record
        try record.arity(1)
        let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_image_operand_outside_profile")
        guard case .string(let path) = value, var activeRepository = step.repository else {
            throw ResourceError.rejected("image_resource_path_or_catalog")
        }
        defer { step.repository = activeRepository }
        if path.isEmpty, step.storage.buttons.contains(handle) {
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
            step.storage.buttonResourceNameSources.removeValue(forKey: handle)
            step.storage.buttonImageNames.removeValue(forKey: handle)
            step.action = "button_empty_path_release_candidate"
            return
        }
        if path.isEmpty, step.storage.messages[handle] != nil {
            // Clearing an empty message background is a local candidate rule.
            // FUN_0067dd6c loads three child images and is not evidence for
            // the serialized message background loader; that relationship
            // remains not_tested.
            step.storage.messages[handle]?.background = nil
            step.storage.messages[handle]?.backgroundName = nil
            step.storage.messages[handle]?.backgroundResourceLoadLocation = nil
            step.storage.messages[handle]?.backgroundBoundImages.removeAll()
            step.storage.messages[handle]?.backgroundBoundImageNames.removeAll()
            step.storage.messages[handle]?.backgroundMemberCount = 0
            step.storage.messages[handle]?.backgroundIsTheora = false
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
            // The nil filename branch at 0x5ad775 releases the image payload.
            image.resource = nil
            image.resourceName = nil
            image.legacySerializedResourceName = nil
            image.isTheoraResource = false
            image.standaloneVideoDuration = nil
            image.resourceLoadLocation = nil
            image.boundImages.removeAll()
            image.boundImageNames.removeAll()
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
        step.resourceRequestPath = logical
        let (reference, data) = try activeRepository.readResource(logical)
        let resourceLocation = ScriptLocation(sourceFile: reference.sourceFile,sourceSHA256: reference.sourceSHA256,
            byteOffset: 0,byteLength: data.count,rangeSHA256: data.sha256Hex,lineNumber: 1)
        step.resourceLocation = resourceLocation
        guard let imageLoader else { throw ResourceError.rejected("image_object_decoder_required") }
        let (width, height, memberCount) = try imageLoader(data)
        let motionOnly = width == 0 && height == 0 && memberCount == 0 &&
            step.storage.images[handle] != nil && imageMotionNames?(resourceLocation)?.isEmpty == false
        guard motionOnly || ((1...8192).contains(width) && (1...8192).contains(height)) else {
            throw ResourceError.rejected("image_object_dimensions")
        }
        if allowImageFileLogCandidate {
            step.imageFileLogOutcome = try step.storage.recordImageFileLogCandidate(logical)
            if step.imageFileLogOutcome == .noMatch, firstImageFileLogNoMatchSnapshot == nil {
                step.imageFileLogSnapshot = step.storage.fileLogPatternSnapshot()
            }
        }
        if step.storage.buttons.contains(handle) {
            step.storage.buttonResources[handle] = step.resourceLocation
            step.storage.buttonResourceNames[handle] = path
            step.storage.buttonResourceNameSources[handle] = record.location.sourceFile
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
        } else if var message = step.storage.messages[handle] {
            // This local candidate binds the resolved catalog resource.
            // The fixed-EXE relationship between the message reload
            // path and image-action initialization remains inferred.
            message.background = step.resourceLocation
            message.backgroundName = path
            message.backgroundResourceLoadLocation = record.location
            message.backgroundBoundImages.removeAll()
            message.backgroundBoundImageNames.removeAll()
            message.backgroundMemberCount = memberCount
            message.backgroundIsTheora = data.starts(with: Data("OggS".utf8))
            message.backgroundSelectedMember = nil
            message.backgroundMotionStartTick = nil
            message.backgroundHasExtendedContainerMetadata = data.starts(with: Data("abmp12".utf8))
            message.backgroundLayerAuxiliaryFlags = Array(repeating: 1, count: 256)
            message.backgroundSavedLayerTimeSnapshot = nil
            message.backgroundMotionElapsedBeforeSpeedChange = 0
            message.backgroundRestoredMotionThreshold = nil
            message.backgroundRestoredMotionRemainder = 0
            message.backgroundExtendedDefaultsPrepared = false
            var inferredSingleActionDefault = false
            if message.backgroundHasExtendedContainerMetadata, let resourceLocation = step.resourceLocation,
               imageMotionNames?(resourceLocation)?.count == 1,
               let rowFlags = imageLayerFlags?(resourceLocation, 0),
               !rowFlags.isEmpty, rowFlags.count <= 256,
               rowFlags.allSatisfy({ $0 <= 1 }) {
                // Hypothesis: a message-owned V5 scene shares TImage's
                // action-zero initialization for one-motion ABMP resources.
                message.selectNativeBackgroundMotion(0, at: step.storage.visualTicks,
                                                     rowFlags: rowFlags)
                inferredSingleActionDefault = true
            }
            step.storage.messages[handle] = message
            step.action = inferredSingleActionDefault
                ? "message_background_single_action_zero_inferred"
                : "message_background_load_candidate"
        } else {
            guard var image = step.storage.images[handle] else {
                throw ResourceError.rejected("image_load_requires_image_scope")
            }
            image.extendedDefaultsPrepared = false
            image.extendedScalarValues.removeAll()
            image.resource = step.resourceLocation
            image.resourceName = path
            // The serialized name belongs to the previous restored payload.
            image.legacySerializedResourceName = nil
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
            // A decoded standalone image has no ABMP extended data table.
            image.hasExtendedContainerMetadata = data.starts(with: Data("abmp12".utf8))
            image.uniformABMPCanvasSHA256 = nativeCommandProfile == .title03 &&
                image.hasExtendedContainerMetadata && hasVerifiedUniformABMPCanvas?(resourceLocation) == true
                ? reference.sourceSHA256 : nil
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
        return
    }
}
