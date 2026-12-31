import Foundation

extension ScriptMachine {
    mutating func stageSavedObjects(_ input: ResumeInput, positions: ResumePositions,
                                    frames: ResumeFrames, media: ResumeMedia, display: SaveStatePrefix.DisplaySummary,
                                    step: ScriptStep) throws -> ScriptStorage? {
        let state = input.state
        let arrays = frames.arrays
        let summary = frames.summary
        let root = input.cursor.routines.count == 1 ? input.cursor.routines.first : nil
        let shadowed = frames.shadowed
        let resumeInstruction = positions.active
        let savedTextureData = media.textures
        let savedButtonSounds = media.buttonSounds
        let savedVisualResources = media.visualResources
        var staged: ScriptStorage?
        do {
            var scalars = try ScriptStorage.stageSavedGlobalScalars(arrays)
            // Native load replaces the auxiliary list at +0x08.
            // flog ?g reads the separate backing store at +0x04.
            // Settings such as #MouseGestureEnable are initialized
            // by misc/value.s in the primary machine's shared svar table.
            scalars.system = step.storage.system.filter { key, binding in
                key.first == 0x23 && binding.elements.allSatisfy {
                    switch $0 {
                    case .integer, .string: return true
                    default: return false
                    }
                }
            }
            scalars.savedTextureData = savedTextureData
            scalars.configuration = step.storage.configuration
            scalars.fileLogValues = step.storage.fileLogValues
            scalars.lineLogValues = step.storage.lineLogValues
            scalars.importedLabelHistory = step.storage.importedLabelHistory
            // Slot availability belongs to the host session, not the saved execution stack.
            scalars.sessionSaveNames = step.storage.sessionSaveNames
            scalars.sessionSaveMetadata = step.storage.sessionSaveMetadata
            scalars.sessionSaveThumbnails = step.storage.sessionSaveThumbnails
            scalars.effectCapturePriority = display.capturePriority
            staged = scalars
            saveResumeBoundary?.stagedGlobalScalarCount = scalars.global.count
        } catch {
            saveResumeBoundary?.globalScalarIssue = String(describing: error)
        }
        do {
            let counts = try staged?.stageSavedGlobalTextObjects(arrays)
            saveResumeBoundary?.stagedGlobalListCount = counts?.lists
            saveResumeBoundary?.stagedGlobalTableCount = counts?.tables
        } catch {
            saveResumeBoundary?.globalTextObjectIssue = String(describing: error)
        }
        do {
            saveResumeBoundary?.stagedGlobalSoundAliasCount = try staged?.stageSavedSoundAliases(arrays)
        } catch {
            saveResumeBoundary?.globalSoundAliasIssue = String(describing: error)
        }
        do {
            saveResumeBoundary?.stagedGlobalObjectAliasCount =
                try staged?.stageSavedObjectAliasReferences(arrays)
        } catch {
            saveResumeBoundary?.globalObjectAliasIssue = String(describing: error)
        }
        do {
            saveResumeBoundary?.stagedGlobalButtonIdentityArrayCount =
                try staged?.stageSavedGlobalButtonIdentities(arrays, resources: savedVisualResources.mapValues(\.location),
                    resourceNames: savedVisualResources.compactMapValues(\.resourceName),
                    textures: savedVisualResources.mapValues(\.boundTextures),
                    textureNames: savedVisualResources.mapValues(\.boundTextureNames), sounds: savedButtonSounds,
                    resourceDetails: savedVisualResources,
                    savedState: state, program: resumeInstruction?.program)
        } catch {
            saveResumeBoundary?.globalButtonIdentityIssue = String(describing: error)
        }
        do {
            saveResumeBoundary?.stagedGlobalImageIdentityArrayCount =
                try staged?.stageSavedGlobalImageIdentities(arrays, resources: savedVisualResources,
                    savedState: state, researchVideoProfiles: researchVideoSaveProfiles)
        } catch {
            saveResumeBoundary?.globalImageIdentityIssue = String(describing: error)
        }
        do {
            saveResumeBoundary?.stagedGlobalMessageIdentityArrayCount =
                try staged?.stageSavedGlobalMessageIdentities(arrays, state: state,
                    resources: savedVisualResources)
        } catch {
            saveResumeBoundary?.globalMessageIdentityIssue = String(describing: error)
        }
        // Hidden images can be enabled after resume, so a named source
        // must survive adoption even when it is not currently drawn.
        if saveResumeBoundary?.globalImageIdentityIssue == nil,
           let image = summary.imagePayloads.first(where: {
               ($0.imageSource != nil || !$0.textureSlots.isEmpty) &&
                   savedVisualResources[$0.decodedOffset] == nil
           }) {
            let reason = image.drawGate != 0
                ? "saved_drawable_image_resource_unrestored" : "saved_hidden_image_resource_unrestored"
            saveResumeBoundary?.globalImageIdentityIssue = "\(reason):\(image.decodedOffset)"
        }
        if !summary.messagePayloads.isEmpty, var previewStorage = staged {
            do {
                let count = try previewStorage.stageSavedMessagePreviews(
                    arrays, state: state, resources: savedVisualResources)
                let previewMachine = savedMessagePreview(using: previewStorage)
                let visible = previewMachine.messageTextLayers.count { $0.isVisible }
                var draw: SavedDisplayDraw?
                if let handler = savedSceneDrawHandler {
                    do { draw = try handler(previewMachine, .scene).0 }
                    catch { draw = .init(status: .unsupported, issue: String(describing: error)) }
                } else { draw = nil }
                // A disposable message preview can still be drawn after a
                // different visual object failed staging. Do not present
                // that partial scene as a successful restoration.
                let visualIssue = saveResumeBoundary?.globalImageIdentityIssue ??
                    saveResumeBoundary?.globalButtonIdentityIssue ??
                    saveResumeBoundary?.globalMessageIdentityIssue
                if visualIssue != nil, draw != nil {
                    draw?.status = .unsupported
                    draw?.issue = "saved_visual_object_restore_incomplete"
                }
                saveResumeBoundary?.savedMessagePreview = .init(
                    status: visualIssue == nil ? .inferred : .unsupported,
                    arrayCount: count, visibleTextLayerCount: visible, draw: draw, issue: visualIssue)
            } catch {
                saveResumeBoundary?.savedMessagePreview = .init(status: .unsupported,
                    arrayCount: nil, visibleTextLayerCount: nil, draw: nil, issue: String(describing: error))
            }
        }
        // A single root snapshot can share the isolated restored global storage.
        // Multiple routines require a verified mapping to live interpreter frames.
        if let root,
           root.hasResultSnapshot, staged != nil {
            do {
                try staged?.stageRoutineResultScalars(from: root, in: state)
                saveResumeBoundary?.stagedRootResultScalarSnapshot = .verified
            } catch {
                saveResumeBoundary?.stagedRootResultScalarSnapshot = .unsupported
                saveResumeBoundary?.rootResultScalarIssue = String(describing: error)
            }
            if root.nonEmptyResultObjectReferenceCount != 0 {
                let checks = try staged?.savedResultObjectChecks(from: root, in: state, indexedStatus: summary.indexed.status, shadowed: shadowed)
                saveResumeBoundary?.rootResultObjectChecks = checks
                saveResumeBoundary?.inferredRootResultObjectMatchCount = checks?.count { $0.status == .inferred }
                saveResumeBoundary?.rootResultObjectIssue = "save_result_object_identity_unresolved"
            }
        }
        do {
            saveResumeBoundary?.stagedGlobalInactiveTimerArrayCount =
                try staged?.stageSavedInactiveTimers(arrays)
        } catch {
            saveResumeBoundary?.globalTimerIdentityIssue = String(describing: error)
        }
        do {
            saveResumeBoundary?.stagedGlobalActiveCallbackTimerArrayCount =
                try staged?.stageSavedEnabledCallbackTimers(arrays, state: state,
                    program: resumeInstruction?.program)
        } catch {
            saveResumeBoundary?.globalTimerIdentityIssue = String(describing: error)
        }
        do {
            try staged?.resolveSavedGlobalObjectAliases()
        } catch {
            saveResumeBoundary?.globalObjectAliasIssue = String(describing: error)
        }
        return staged
    }

    struct ResumeReadiness {
        let storageReady: Bool
        let prefixes: Bool
        let rules: Bool
    }

    mutating func validateStagedObjects(_ input: ResumeInput, positions: ResumePositions,
                                        frames: ResumeFrames, staged: inout ScriptStorage?,
                                        step: ScriptStep) throws -> ResumeReadiness {
        let cursor = input.cursor
        let state = input.state
        let arrays = frames.arrays
        let summary = frames.summary
        let indexedFrameScalarsAvailable = frames.indexedFrameScalarsAvailable
        let stagedObjectCount = (saveResumeBoundary?.stagedGlobalListCount ?? 0)
            + (saveResumeBoundary?.stagedGlobalTableCount ?? 0)
        let unstagedObjects = summary.objectArrayCount - stagedObjectCount
            - (saveResumeBoundary?.stagedGlobalButtonIdentityArrayCount ?? 0)
            - (saveResumeBoundary?.stagedGlobalImageIdentityArrayCount ?? 0)
            - (saveResumeBoundary?.stagedGlobalMessageIdentityArrayCount ?? 0)
            - (saveResumeBoundary?.stagedGlobalInactiveTimerArrayCount ?? 0)
            - (saveResumeBoundary?.stagedGlobalActiveCallbackTimerArrayCount ?? 0)
            - (saveResumeBoundary?.stagedGlobalSoundAliasCount ?? 0)
            - (saveResumeBoundary?.stagedGlobalObjectAliasCount ?? 0)
        saveResumeBoundary?.unstagedGlobalObjectArrayCount = unstagedObjects
        if summary.absentValueCount != 0 {
            saveResumeBoundary?.firstAbsentGlobalBindingOffset = arrays.records.first {
                if case .absent = $0.values { return true }
                return false
            }?.decodedOffset
        }
        let storageIssue: String?
        if let issue = saveResumeBoundary?.globalScalarIssue ??
            saveResumeBoundary?.globalTextObjectIssue ?? saveResumeBoundary?.globalSoundAliasIssue ??
            saveResumeBoundary?.globalObjectAliasIssue ??
            saveResumeBoundary?.globalButtonIdentityIssue ??
            saveResumeBoundary?.globalMessageIdentityIssue ??
            saveResumeBoundary?.globalTimerIdentityIssue {
            storageIssue = issue
        } else if unstagedObjects != 0 {
            storageIssue = "save_global_object_arrays_unrestored"
        } else if let issue = saveResumeBoundary?.globalImageIdentityIssue {
            storageIssue = issue
        } else if summary.absentValueCount != 0 {
            storageIssue = "save_global_absent_bindings_unrestored"
        } else if !indexedFrameScalarsAvailable {
            storageIssue = "save_indexed_frame_bindings_unrestored"
        } else {
            storageIssue = nil
        }
        saveResumeBoundary?.isolatedStorageIssue = storageIssue
        if summary.indexed.status != .unsupported {
            let engineOffset = summary.indexed.nextDecodedOffset ?? summary.nextDecodedOffset
            if engineOffset < state.count {
                let engine = try SaveEngineState(state: state, at: engineOffset)
                saveResumeBoundary?.engineState = engine
                let names = try engine.systemNameSlots(in: state)
                guard names.count == step.storage.systemNameSlots.count else {
                    throw ResourceError.rejected("save_system_name_slot_count")
                }
                // Keep restored values in the same isolated storage.
                // The live interpreter still owns its existing handles.
                staged?.systemNameSlots = names
                staged?.systemLockMask = engine.systemLockMask
                staged?.systemCustomLockMask = engine.systemCustomLockMask
                staged?.systemReleaseArgument = try engine.systemReleaseArgument(in: state)
                staged?.formCloseSaveFilename = try engine.formCloseSaveFilename(in: state)
                if engine.status == .verified {
                    staged?.serializedMemoryCheckpoints = try engine.memoryCheckpoints(in: state)
                    saveResumeBoundary?.stagedMemoryCheckpointCount = staged?.serializedMemoryCheckpoints.count
                    // 0x6ae1c5 calls 0x6b9c54 before returning success.
                    staged?.restoredSystemSkip = false
                    staged?.systemPlayMode = 0
                }
                saveResumeBoundary?.stagedSystemNameSlotCount = staged?.systemNameSlots.count
            }
        }
        var readerPrefixesSupported = true
        do {
            var readerStorage = staged ?? ScriptStorage()
            try readerStorage.restoreReaderPrefixes(cursor, in: state)
            if staged != nil { staged = readerStorage }
        } catch ResourceError.rejected("saved_reader_prefix_outside_profile") {
            readerPrefixesSupported = false
            if storageIssue == nil {
                saveResumeBoundary?.isolatedStorageIssue = "saved_reader_prefix_outside_profile"
            }
        }
        var readerRulesSupported = true
        if cursor.replaceEnableByte != 0, var readerStorage = staged {
            do {
                try readerStorage.restoreReaderReplacements(cursor, in: state)
                staged = readerStorage
            } catch {
                readerRulesSupported = false
                if storageIssue == nil, readerPrefixesSupported {
                    saveResumeBoundary?.isolatedStorageIssue = String(describing: error)
                }
            }
        }
        return ResumeReadiness(storageReady: storageIssue == nil,
                               prefixes: readerPrefixesSupported, rules: readerRulesSupported)
    }
}
