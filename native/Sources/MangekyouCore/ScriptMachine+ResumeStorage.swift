import Foundation

extension ScriptMachine {
    mutating func stageSavedObjects(_ input: ResumeInput, positions: ResumePositions,
                                    frames: ResumeFrames, media: ResumeMedia, display: SaveStatePrefix.DisplaySummary,
                                    step: ScriptStep) throws -> ScriptStorage? {
        let slot = input.slot
        let defaultRandomTable = usesDefaultCameraRandomTable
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
            var scalars = try ScriptStorage.stageSavedGlobalScalars(
                arrays, slotHeaderVersion: slot.headerVersion)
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
            // The script dialect belongs to this verified installation;
            // a resumed frame must use the same condition parser as its caller.
            scalars.isTitle02 = step.storage.isTitle02
            // These are live registrations, not paths from the save payload.
            // Preserve the exact optional lock so unknown state still rejects.
            scalars.fileLogPaths = step.storage.fileLogPaths
            scalars.fileLogLocked = step.storage.fileLogLocked
            scalars.fileLogValues = step.storage.fileLogValues
            recordFileLogLifecycle("save_stage", state: step.storage, location: step.record.location)
            scalars.lineLogValues = step.storage.lineLogValues
            scalars.importedLabelHistory = step.storage.importedLabelHistory
            scalars.readOnlySystemBank = step.storage.readOnlySystemBank
            if slot.headerVersion == 11 {
                scalars.allowSavedV11OpaqueBuiltinIdentityCandidates = true
            }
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
        if slot.headerVersion == 11 {
            do {
                saveResumeBoundary?.stagedEmptyImagePool = try staged?.stageSavedEmptyImagePool(arrays)
            } catch {
                saveResumeBoundary?.globalImagePoolIssue = String(describing: error)
            }
        }
        do {
            let counts = try staged?.stageSavedGlobalTextObjects(arrays)
            saveResumeBoundary?.stagedGlobalListCount = counts?.lists
            saveResumeBoundary?.stagedGlobalTableCount = counts?.tables
        } catch {
            saveResumeBoundary?.globalTextObjectIssue = String(describing: error)
        }
        do {
            saveResumeBoundary?.stagedGlobalSoundAliasCount = try staged?.stageSavedSoundAliases(
                arrays, slotHeaderVersion: slot.headerVersion)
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
                    savedState: state, program: resumeInstruction?.program,
                    slotHeaderVersion: slot.headerVersion)
            saveResumeBoundary?.savedButtonTextCandidateChecks = staged?.savedButtonTextCandidateChecks
        } catch {
            saveResumeBoundary?.globalButtonIdentityIssue = String(describing: error)
        }
        do {
            saveResumeBoundary?.stagedGlobalImageIdentityArrayCount =
                try staged?.stageSavedGlobalImageIdentities(arrays, resources: savedVisualResources,
                    savedState: state, researchVideoProfiles: researchVideoSaveProfiles,
                    usesDefaultRandomTable: defaultRandomTable, slotHeaderVersion: slot.headerVersion)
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
        do {
            saveResumeBoundary?.stagedGlobalTheoraArrayCount =
                try staged?.stageSavedGlobalTheoraObjects(arrays, state: state,
                    resources: media.theoraResources)
        } catch {
            saveResumeBoundary?.globalTheoraIdentityIssue = String(describing: error)
        }
        // Hidden images can be enabled after resume, so a named source
        // must survive adoption even when it is not currently drawn.
        if saveResumeBoundary?.globalImageIdentityIssue == nil,
           let image = summary.imagePayloads.first(where: {
               ($0.imageSource != nil || !$0.textureSlots.isEmpty) && !media.unbackedClears.contains($0.decodedOffset) &&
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
                if slot.headerVersion != 11, let handler = savedSceneDrawHandler {
                    do { draw = try handler(previewMachine, .scene).0 }
                    catch { draw = .init(status: .unsupported, issue: String(describing: error)) }
                } else { draw = nil }
                // A disposable message preview can still be drawn after a
                // different visual object failed staging. Do not present
                // that partial scene as a successful restoration.
                let visualIssue = saveResumeBoundary?.globalImageIdentityIssue ??
                    saveResumeBoundary?.globalButtonIdentityIssue ??
                    saveResumeBoundary?.globalMessageIdentityIssue ??
                    saveResumeBoundary?.globalTheoraIdentityIssue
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
        let slot = input.slot
        let state = input.state
        let arrays = frames.arrays
        let summary = frames.summary
        let indexedFrameScalarsAvailable = frames.indexedFrameScalarsAvailable
        let resumeInstruction = positions.active
        let savedReturns = positions.callers
        let retainCandidate = input.retainCandidate
        let stagedObjectCount = (saveResumeBoundary?.stagedGlobalListCount ?? 0)
            + (saveResumeBoundary?.stagedGlobalTableCount ?? 0)
        let builtinIdentityChecks = slot.headerVersion == 11
            ? step.storage.savedBuiltinIdentityChecks(arrays,
                searchPathPrepared: saveResumeBoundary?.stagedSearchPathCount != nil) : []
        let verifiedBuiltinCount = builtinIdentityChecks.count { $0.status == .verified }
        let inferredBuiltinCount = builtinIdentityChecks.count { $0.status == .inferred }
        if slot.headerVersion == 11 {
            var visualOrder: [String: Int] = [:]
            for (index, item) in arrays.records.enumerated() where
                SaveVariableArrays.visualPayloadTypes.contains(asciiLower(item.textFields[1])) {
                let key = Data(asciiLower(item.textFields[0]).utf8).sha256Hex
                visualOrder[key] = index
            }
            saveResumeBoundary?.savedVisualRecordOrder = visualOrder
            saveResumeBoundary?.savedBuiltinIdentityChecks = builtinIdentityChecks
            saveResumeBoundary?.verifiedBuiltinObjectIdentityCount = verifiedBuiltinCount
            saveResumeBoundary?.inferredBuiltinObjectIdentityCount = inferredBuiltinCount
        }
        let emptyPoolCount = saveResumeBoundary?.stagedEmptyImagePool == true ? 1 : 0
        let unstagedObjects = summary.objectArrayCount - stagedObjectCount - verifiedBuiltinCount - inferredBuiltinCount - emptyPoolCount
            - (saveResumeBoundary?.stagedGlobalButtonIdentityArrayCount ?? 0)
            - (saveResumeBoundary?.stagedGlobalImageIdentityArrayCount ?? 0)
            - (saveResumeBoundary?.stagedGlobalMessageIdentityArrayCount ?? 0)
            - (saveResumeBoundary?.stagedGlobalTheoraArrayCount ?? 0)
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
            saveResumeBoundary?.globalImagePoolIssue ??
            saveResumeBoundary?.globalButtonIdentityIssue ??
            saveResumeBoundary?.globalMessageIdentityIssue ??
            saveResumeBoundary?.globalTheoraIdentityIssue ??
            saveResumeBoundary?.globalTimerIdentityIssue {
            storageIssue = issue
        } else if unstagedObjects != 0 {
            storageIssue = "save_global_object_arrays_unrestored"
        } else if let issue = saveResumeBoundary?.globalImageIdentityIssue {
            // An unresolved visual source must remain visible even when the
            // slot also contains the separately inferred opaque builtins.
            storageIssue = issue
        } else if inferredBuiltinCount != 0 {
            storageIssue = "save_global_builtin_identity_only_candidates"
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
                let engine = try SaveEngineState(state: state, at: engineOffset,
                                                 slotHeaderVersion: slot.headerVersion)
                saveResumeBoundary?.engineState = engine
                if slot.headerVersion == 11, var savedStorage = staged {
                    do {
                        let camera = try V11CameraSaveState.restore(engine, in: state,
                                                                   at: savedStorage.visualTicks)
                        savedStorage.v11Camera = camera.camera
                        savedStorage.cameraPriorities = camera.priorities
                        savedStorage.cameraMotion = camera.movement
                        savedStorage.cameraTextureFilter = camera.textureFilter
                        savedStorage.cameraBlendMode = camera.blend
                    } catch {
                        savedStorage.v11Camera.invalidateRestoredClock(error)
                    }
                    staged = savedStorage
                }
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
                try readerStorage.restoreReaderReplacements(cursor, in: state,
                                                            slotHeaderVersion: slot.headerVersion)
                staged = readerStorage
            } catch {
                readerRulesSupported = false
                if storageIssue == nil, readerPrefixesSupported {
                    saveResumeBoundary?.isolatedStorageIssue = String(describing: error)
                }
            }
        }
        let opaqueIdentityTypes = Set(builtinIdentityChecks
            .filter { $0.status == .inferred }.map { asciiLower($0.objectType) })
        let unsupportedBuiltinChecks = builtinIdentityChecks.filter { $0.status == .unsupported }
        let unsupportedBuiltinChecksAreEmptyPoolOnly = unsupportedBuiltinChecks.allSatisfy {
            $0.objectType == "ppngpool" && saveResumeBoundary?.stagedEmptyImagePool == true
        }
        let data8SavedSource = resumeInstruction?.program.document.source.relativePath
            .hasPrefix("data8.pack/scenario/") == true
        let savedReturnSourcesMatch = savedReturns.allSatisfy {
            let source = $0.program.document.source.relativePath
            return source.hasPrefix("data7.pack/") || source.hasPrefix("data8.pack/")
        }
        let opaqueChecks: [(String, Bool)] = [
            ("version_11", slot.headerVersion == 11),
            ("retain_experimental_candidate", retainExperimentalSaveCandidate),
            ("only_opaque_storage_issue", storageIssue == "save_global_builtin_identity_only_candidates"),
            ("all_object_arrays_staged", unstagedObjects == 0),
            ("opaque_count_matches", inferredBuiltinCount == ScriptStorage.v11OpaqueBuiltinIdentityTypes.count),
            ("opaque_types_match", opaqueIdentityTypes == ScriptStorage.v11OpaqueBuiltinIdentityTypes),
            ("unsupported_builtins_empty_pool_only", unsupportedBuiltinChecksAreEmptyPoolOnly),
            ("no_absent_globals", summary.absentValueCount == 0),
            ("reader_prefixes_supported", readerPrefixesSupported),
            ("reader_rules_supported", readerRulesSupported),
            ("repository_available", step.repository != nil),
            ("active_source_is_scenario", data8SavedSource),
            ("return_sources_supported", savedReturnSourcesMatch),
            ("cursor_verified", saveResumeBoundary?.cursorIssue == nil),
            ("timer_identity_verified", saveResumeBoundary?.globalTimerIdentityIssue == nil),
            ("image_identity_verified", saveResumeBoundary?.globalImageIdentityIssue == nil),
            ("button_identity_verified", saveResumeBoundary?.globalButtonIdentityIssue == nil),
            ("message_identity_verified", saveResumeBoundary?.globalMessageIdentityIssue == nil),
            ("theora_identity_verified", saveResumeBoundary?.globalTheoraIdentityIssue == nil),
            ("text_identity_verified", saveResumeBoundary?.globalTextObjectIssue == nil),
            ("object_aliases_verified", saveResumeBoundary?.globalObjectAliasIssue == nil),
            ("sound_aliases_verified", saveResumeBoundary?.globalSoundAliasIssue == nil)
        ]
        let v11OpaqueIdentityOnlyCandidate = opaqueChecks.allSatisfy { $0.1 }
        let storageReadyForCandidate = storageIssue == nil || v11OpaqueIdentityOnlyCandidate
        let stagedChecks: [(String, Bool)] = [
            ("version_11", slot.headerVersion == 11),
            ("retain_candidate", retainCandidate),
            ("header_verified", saveResumeBoundary?.slotHeaderVerification == .verified),
            ("storage_ready", storageIssue == nil),
            ("engine_verified", saveResumeBoundary?.engineState?.status == .verified),
            ("reader_prefixes_supported", readerPrefixesSupported),
            ("reader_rules_supported", readerRulesSupported),
            ("repository_available", step.repository != nil),
            ("active_instruction_resolved", resumeInstruction != nil),
            ("return_count_matches", savedReturns.count == cursor.routines.count - 1)
        ]
        let fullyStagedV11Candidate = stagedChecks.allSatisfy { $0.1 }
        if slot.headerVersion == 11 {
            var checks = Dictionary(uniqueKeysWithValues: opaqueChecks.map { ("opaque_" + $0.0, $0.1) })
            for (name, passed) in stagedChecks { checks["staged_" + name] = passed }
            saveResumeBoundary?.v11AdmissionChecks = checks
        }
        if v11OpaqueIdentityOnlyCandidate {
            saveResumeBoundary?.experimentalV11OpaqueIdentityCandidate = .inferred
        }
        // V11 uses an experimental adoption path for fully staged
        // slots and for the separately pinned opaque-identity profile.
        guard slot.headerVersion <= 10 || fullyStagedV11Candidate ||
                v11OpaqueIdentityOnlyCandidate else {
            throw ResourceError.rejected(slot.headerVersion == 11
                ? "save_restore_v11_admission_unverified" : "save_restore_slot_version_unsupported")
        }
        return ResumeReadiness(storageReady: storageReadyForCandidate,
                               prefixes: readerPrefixesSupported, rules: readerRulesSupported)
    }
}

// Diagnostic only. A command executed in a scope is not necessarily a method
// on that object. Keep its actual action and first site for independent review.
extension ScriptMachine {
    package struct RestoredScopeProbe: Encodable, Sendable {
        struct Hit: Encodable, Sendable {
            var count: Int
            let first: ScriptLocation
        }
        private static let handles: [UInt64: String] = {
            var names = [ScriptStorage.systemHandle: "sys", ScriptStorage.inputHandle: "inp",
                         ScriptStorage.cameraHandle: "camex", ScriptStorage.lineLogHandle: "llog",
                         ScriptStorage.dialogueLogHandle: "log", ScriptStorage.mathHandle: "math",
                         ScriptStorage.temporaryDataHandle: "tdat", ScriptStorage.saveDataHandle: "dat"]
            for name in ScriptStorage.v11OpaqueBuiltinIdentityTypes {
                if let handle = ScriptStorage.v11OpaqueBuiltinHandle(for: Data(name.utf8)) {
                    names[handle] = name
                }
            }
            return names
        }()
        private var hits: [String: Hit] = [:]
        private var omitted = 0
        private let opaqueBindings: [String: Bool]

        init(storage: ScriptStorage) {
            opaqueBindings = Dictionary(uniqueKeysWithValues: ScriptStorage.v11OpaqueBuiltinIdentityTypes.map { name in
                guard case .object(let handle)? = try? storage.read(name) else { return (name, false) }
                return (name, handle == ScriptStorage.v11OpaqueBuiltinHandle(for: Data(name.utf8)))
            })
        }

        mutating func record(_ handle: UInt64, command: String, action: String, location: ScriptLocation) {
            guard let name = Self.handles[handle] else { return }
            let key = name + "/" + command + "/" + action
            guard hits[key] != nil || hits.count < 256 else { omitted += 1; return }
            hits[key, default: Hit(count: 0, first: location)].count += 1
        }
    }

    package mutating func beginRestoredScopeProbe() {
        restoredScopeProbe = RestoredScopeProbe(storage: storage)
    }
}
