import Foundation

extension ScriptMachine {
    /// Encode the template's declared global bindings at the same suspension
    /// boundary used for the experimental thread writer.
    package func encodeTimedWaitGlobals(template: Data,
                                        objectPayloads: [UInt64: Data] = [:],
                                        slotHeaderVersion: Int32 = 10,
                                        savedVisualPaths: [String]? = nil, savedVisualPathFlag: UInt8 = 0) throws -> Data {
        guard liveSaveWait != nil else {
            throw ResourceError.rejected("save_globals_live_wait_outside_profile")
        }
        let arrays = try SaveVariableArrays.readCalVal(state: template, at: 0, slotHeaderVersion: slotHeaderVersion)
        let covered = Set(arrays.records.map { Data(asciiLower($0.textFields[0]).utf8) })
        // Result registers are maintained by the interpreter and are separate
        // from ordinary CalVal declarations in the saved routine format.
        let resultKeys = Set(["resultint", "resultstr", "resultobj", "resultclkint", "resultsubint", "resultsubstr"]
            .map { Data($0.utf8) })
        let missing = Set(storage.global.keys).subtracting(covered).subtracting(resultKeys)
        var visualRepository = repositoryForPreparation
        if slotHeaderVersion == 11, let savedVisualPaths {
            try visualRepository?.restoreSavedSearchPaths(savedVisualPaths, flag: savedVisualPathFlag)
        }
        let identityChecks = saveVisualJPEGCache == nil ? nil : SaveVisualResourceChecks()
        var encodedObjectPayloads = objectPayloads
        var visualPayloadIssues: [Data: String] = [:]
        var visualBindingKeys = missing
        for record in arrays.records where SaveVariableArrays.visualPayloadTypes.contains(asciiLower(record.textFields[1])) {
            guard case .objectText(let elements) = record.values, !elements.isEmpty else { continue }
            visualBindingKeys.insert(Data(asciiLower(record.textFields[0]).utf8))
        }
        for key in visualBindingKeys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            guard let binding = storage.global[key], !binding.elements.isEmpty else { continue }
            let handles = binding.elements.compactMap { value -> UInt64? in
                guard case .object(let handle) = value else { return nil }; return handle
            }
            guard handles.count == binding.elements.count else { continue }
            let imageArray = handles.allSatisfy({ storage.images[$0] != nil })
            let buttonArray = handles.allSatisfy({ storage.buttons.contains($0) })
            let messageArray = handles.allSatisfy({ storage.messages[$0] != nil })
            let movieArray = handles.count == 1 && handles.allSatisfy({ storage.movies[$0] != nil })
            guard imageArray || buttonArray || messageArray || movieArray else { continue }
            do {
                for handle in handles where encodedObjectPayloads[handle] == nil {
                    if imageArray {
                        encodedObjectPayloads[handle] = try SaveVisualObjectEncoder.encodeImageObjectPayload(
                            handle: handle, storage: storage, repository: visualRepository,
                            jpegEncoder: saveTextureJPEGEncoder, jpegCache: saveVisualJPEGCache,
                            identityChecks: identityChecks, researchVideoProfiles: researchVideoSaveProfiles,
                            slotHeaderVersion: slotHeaderVersion, usesDefaultRandomTable: usesDefaultCameraRandomTable,
                            resumeSourceFile: playbackStatus.currentLocation?.sourceFile)
                    } else if buttonArray {
                        encodedObjectPayloads[handle] = try SaveVisualObjectEncoder.encodeButtonObjectPayload(
                            handle: handle, storage: storage, repository: repositoryForPreparation,
                            jpegEncoder: saveTextureJPEGEncoder, jpegCache: saveVisualJPEGCache,
                            identityChecks: identityChecks)
                    } else if messageArray {
                        encodedObjectPayloads[handle] = try SaveVisualObjectEncoder.encodeMessageObjectPayload(
                            handle: handle, storage: storage, repository: repositoryForPreparation,
                            jpegEncoder: saveTextureJPEGEncoder, jpegCache: saveVisualJPEGCache,
                            identityChecks: identityChecks)
                    } else {
                        encodedObjectPayloads[handle] = try SaveVisualObjectEncoder.encodeTheoraObjectPayload(
                            handle: handle, storage: storage)
                    }
                }
            } catch {
                let payloadsForKey = Set(handles)
                visualPayloadIssues[key] = String(describing: error)
                // A partially encoded array cannot be emitted. Keep valid
                // payloads for shared handles that may appear in other arrays.
                for handle in payloadsForKey where encodedObjectPayloads[handle] == nil {
                    encodedObjectPayloads.removeValue(forKey: handle)
                }
            }
        }
        let newBindingKeys = missing.filter {
            SaveVariableArrays.generatedBindingType($0, in: storage, objectPayloads: encodedObjectPayloads) != nil
        }
        if let issue = visualPayloadIssues.first(where: { covered.contains($0.key) || newBindingKeys.contains($0.key) }) {
            throw ResourceError.rejected("save_visual_object_payload_encode_failed:key_sha256=\(issue.key.sha256Hex):\(issue.value)")
        }
        let missingObjects = missing.subtracting(newBindingKeys)
        let aliasKeys = newBindingKeys.filter { storage.globalObjectAliases.contains($0) }
        if !aliasKeys.isEmpty {
            // Verify generated reference-only records in isolation before
            // reporting unrelated unsupported global objects.
            let empty = Data("CalVal\0\0".utf8) + Data([1, 0, 0, 0]) + Data(repeating: 0, count: 8)
            let encoded = try SaveVariableArrays.encodeCalValValues(template: empty, storage: storage, newBindingKeys: aliasKeys)
            let decoded = try SaveVariableArrays.readCalVal(state: encoded, at: 0)
            var staged = ScriptStorage()
            // Owned global images are the lookup context for generated image aliases.
            staged.images = storage.images
            if let images = storage.global[Data("imo_image".utf8)] {
                staged.global[Data("imo_image".utf8)] = images
            }
            let sounds = try staged.stageSavedSoundAliases(decoded)
            let other = try staged.stageSavedObjectAliasReferences(decoded)
            try staged.resolveSavedGlobalObjectAliases()
            guard sounds + other == aliasKeys.count else {
                throw ResourceError.rejected("save_sound_alias_roundtrip_count")
            }
            for key in aliasKeys {
                guard staged.global[key]?.elements == storage.global[key]?.elements,
                      staged.savedObjectAliasTexts(key) == storage.savedObjectAliasTexts(key) else {
                    throw ResourceError.rejected("save_sound_alias_roundtrip_mismatch")
                }
            }
        }
        guard missingObjects.isEmpty else {
            var counts: [String: Int] = [:]
            var visualElements: [String: Int] = [:]
            for key in missingObjects {
                let elements = storage.global[key]?.elements ?? []
                let kinds = Set(elements.map { value -> String in
                    guard case .object(let handle) = value else { return value.typeName }
                    if handle == ScriptStorage.nullHandle { return "null" }
                    if ScriptStorage.isStreamHandle(handle) { return "stream" }
                    if handle == ScriptStorage.cameraHandle { return "camera" }
                    if let image = storage.images[handle] {
                        visualElements[image.resource == nil ? "image_unbound" : "image_bound", default: 0] += 1
                        if let type = storage.visualObjectTypes[handle] { visualElements["declared_" + type, default: 0] += 1 }
                        return "image"
                    }
                    if storage.buttons.contains(handle) {
                        visualElements[storage.buttonResources[handle] == nil ? "button_unbound" : "button_bound", default: 0] += 1
                        if let type = storage.visualObjectTypes[handle] { visualElements["declared_" + type, default: 0] += 1 }
                        return "button"
                    }
                    if storage.messages[handle] != nil { return "message" }
                    if storage.movies[handle] != nil { return "theora" }
                    if storage.tables[handle] != nil { return "table" }
                    if storage.lists[handle] != nil { return "list" }
                    if storage.timers[handle] != nil { return "timer" }
                    return "object"
                })
                let kind = kinds.count > 1 ? "mixed" : (kinds.first ?? "empty")
                counts[kind, default: 0] += 1
                if kind == "image" {
                    let images = elements.compactMap { value -> ScriptStorage.ImageObject? in
                        guard case .object(let handle) = value else { return nil }
                        return storage.images[handle]
                    }
                    if images.count == elements.count, !images.isEmpty {
                        let unbound = images.allSatisfy({ $0.resource == nil && $0.boundImages.isEmpty })
                        let nondrawing = images.allSatisfy({ !$0.isDrawable })
                        if unbound {
                            counts["image_arrays_all_unbound", default: 0] += 1
                        }
                        if nondrawing {
                            counts["image_arrays_all_nondrawing", default: 0] += 1
                        }
                        if unbound && nondrawing {
                            counts["image_arrays_unbound_nondrawing", default: 0] += 1
                            counts["image_unbound_nondrawing_elements", default: 0] += images.count
                            for image in images {
                                if image.placement != nil { counts["image_unbound_has_placement", default: 0] += 1 }
                                if image.transform != nil { counts["image_unbound_has_transform", default: 0] += 1 }
                                if image.motion != nil || image.selectedMember != nil { counts["image_unbound_has_motion", default: 0] += 1 }
                                if image.colorRequest != nil { counts["image_unbound_has_color", default: 0] += 1 }
                                if image.opacityEndpoint != nil || image.immediateOpacity != 255 { counts["image_unbound_has_opacity", default: 0] += 1 }
                                if !image.generatorRequests.isEmpty || !image.generatorFilterRequests.isEmpty || !image.filterOverrides.isEmpty {
                                    counts["image_unbound_has_generator_or_filter", default: 0] += 1
                                }
                            }
                        }
                        if unbound && nondrawing && images.allSatisfy({
                            $0.generatorRequests.isEmpty && $0.generatorFilterRequests.isEmpty &&
                            $0.filterOverrides.isEmpty && $0.transform == nil && $0.placement == nil &&
                            $0.motion == nil && $0.selectedMember == nil && $0.colorRequest == nil &&
                            $0.opacityEndpoint == nil && $0.immediateOpacity == 255
                        }) {
                            counts["image_arrays_selected_fields_default", default: 0] += 1
                        }
                    }
                } else if kind == "button" {
                    for value in elements {
                        guard case .object(let handle) = value else { continue }
                        if storage.enabledButtons.contains(handle) { counts["button_enabled", default: 0] += 1 }
                        if !(storage.buttonImages[handle] ?? [:]).isEmpty { counts["button_has_textures", default: 0] += 1 }
                        if !(storage.buttonSounds[handle] ?? [:]).isEmpty { counts["button_has_sounds", default: 0] += 1 }
                        if !(storage.buttonUserStrings[handle] ?? [:]).isEmpty { counts["button_has_user_strings", default: 0] += 1 }
                        if storage.buttonScriptTargets[handle] != nil { counts["button_has_script_target", default: 0] += 1 }
                        if storage.buttonText[handle] != nil { counts["button_has_text", default: 0] += 1 }
                        if storage.buttonPlacement[handle] != nil { counts["button_has_placement", default: 0] += 1 }
                        if storage.buttonMotion[handle] != nil { counts["button_has_motion", default: 0] += 1 }
                    }
                } else if kind == "message" {
                    let messages = elements.compactMap { value -> ScriptStorage.MessageObject? in
                        guard case .object(let handle) = value else { return nil }
                        return storage.messages[handle]
                    }
                    if messages.count == elements.count, !messages.isEmpty {
                        counts["message_elements", default: 0] += messages.count
                        counts["message_enabled", default: 0] += messages.count { $0.enabled }
                        counts["message_has_background", default: 0] += messages.count { $0.background != nil }
                        counts["message_has_pending_output", default: 0] += messages.count { !$0.pendingOutput.isEmpty }
                        counts["message_has_committed_output", default: 0] += messages.count { !$0.committedOutput.isEmpty }
                        counts["message_primary_source_available", default: 0] += messages.count { $0.primaryTextWriteCandidate() != nil }
                        let textEmpty = messages.allSatisfy({ $0.pendingOutput.isEmpty && $0.committedOutput.isEmpty })
                        let hiddenUnbound = messages.allSatisfy({ !$0.enabled && $0.background == nil && $0.backgroundBoundImages.isEmpty })
                        if textEmpty {
                            counts["message_arrays_all_text_empty", default: 0] += 1
                        }
                        if hiddenUnbound {
                            counts["message_arrays_all_hidden_unbound", default: 0] += 1
                        }
                        if textEmpty && hiddenUnbound {
                            counts["message_arrays_empty_hidden_unbound", default: 0] += 1
                        }
                    }
                }
                if storage.globalObjectAliases.contains(key) {
                    counts["alias", default: 0] += 1
                    let references = storage.globalAliasReferences[key] ?? []
                    counts["alias_reference_known", default: 0] += references.compactMap { $0 }.count
                    counts["alias_reference_unknown", default: 0] += references.count - references.compactMap { $0 }.count
                }
            }
            let detail = counts.merging(visualElements, uniquingKeysWith: +).sorted(by: { $0.key < $1.key }).map { "\($0.key)=\($0.value)" }.joined(separator: " ")
            let payloadIssueDetail = visualPayloadIssues.sorted(by: { $0.key.lexicographicallyPrecedes($1.key) }).map { key, issue in
                "\(String(data: key, encoding: .utf8) ?? key.sha256Hex)=\(issue)"
            }.joined(separator: ";")
            let missingBindingDetails = missingObjects.sorted(by: { $0.lexicographicallyPrecedes($1) }).prefix(64).map { key -> String in
                let name = String(data: key, encoding: .utf8) ?? "sha256:\(key.sha256Hex.prefix(16))"
                let elements = storage.global[key]?.elements ?? []
                let handles = elements.compactMap { value -> UInt64? in
                    guard case .object(let handle) = value else { return nil }
                    return handle
                }
                let kinds = Set(elements.map { value -> String in
                    guard case .object(let handle) = value else { return value.typeName }
                    if storage.buttons.contains(handle) { return "button" }
                    if storage.images[handle] != nil { return "image" }
                    if storage.messages[handle] != nil { return "message" }
                    if storage.movies[handle] != nil { return "theora" }
                    if storage.tables[handle] != nil { return "table" }
                    if storage.lists[handle] != nil { return "list" }
                    if storage.timers[handle] != nil { return "timer" }
                    if ScriptStorage.isStreamHandle(handle) { return "stream" }
                    return "object"
                })
                let kind = kinds.count == 1 ? (kinds.first ?? "empty") : "mixed:\(kinds.sorted().joined(separator: "+"))"
                var state: [String: Int] = [:]
                let images = handles.compactMap { storage.images[$0] }
                if !images.isEmpty {
                    state["image_resource"] = images.count { $0.resource != nil }
                    state["image_drawable"] = images.count { $0.isDrawable }
                    state["image_saved_layer_times"] = images.count { $0.savedLayerTimeSnapshot != nil }
                    state["image_bound_textures"] = images.reduce(0) { $0 + $1.boundImages.count }
                    state["image_placement"] = images.count { $0.placement != nil }
                    state["image_transform"] = images.count { $0.transform != nil }
                    state["image_motion"] = images.count { $0.motion != nil || $0.selectedMember != nil }
                    state["image_opacity_transition"] = images.count { $0.opacityEndpoint != nil }
                    state["image_generators"] = images.reduce(0) { $0 + $1.generatorRequests.count }
                    state["image_generator_filters"] = images.reduce(0) { $0 + $1.generatorFilterRequests.count }
                    state["image_selected_member_set"] = images.count { $0.selectedMember != nil }
                    state["image_motion_start_tick_set"] = images.count { $0.motionStartTick != nil }
                    state["image_extended_container"] = images.count { $0.hasExtendedContainerMetadata }
                    state["image_enabled"] = images.count { $0.enabled }
                    state["image_animation_speed_set"] = images.count { $0.animationSpeed != nil }
                    state["image_animation_speed_nondefault"] = images.count { $0.animationSpeed != nil && $0.animationSpeed != 100 }
                    state["image_playback_speed_nondefault"] = images.count { $0.playbackSpeed != nil && $0.playbackSpeed != 100 }
                    state["image_action_clock_stale"] = images.count {
                        ($0.selectedMember != nil || $0.motionStartTick != nil) &&
                            $0.savedLayerTimeSnapshot?.visualTick != storage.visualTicks
                    }
                    let staleImages = images.filter {
                        ($0.selectedMember != nil || $0.motionStartTick != nil) &&
                            $0.savedLayerTimeSnapshot?.visualTick != storage.visualTicks
                    }
                    for (source, values) in Dictionary(grouping: staleImages, by: {
                        String(($0.resource?.sourceSHA256 ?? "unbound").prefix(12))
                    }) {
                        state["image_action_clock_stale_source_\(source)"] = values.count
                        state["image_action_clock_stale_missing_snapshot_\(source)"] = values.count { $0.savedLayerTimeSnapshot == nil }
                        state["image_action_clock_stale_enabled_\(source)"] = values.count { $0.enabled }
                        state["image_action_clock_stale_extended_\(source)"] = values.count { $0.hasExtendedContainerMetadata }
                        state["image_action_clock_stale_static_single_\(source)"] = values.count {
                            !$0.hasExtendedContainerMetadata && $0.resource != nil && $0.memberCount <= 1
                        }
                        state["image_action_clock_stale_layer_flags_\(source)"] = values.count {
                            $0.layerAuxiliaryFlags?.count == 256
                        }
                        state["image_action_clock_stale_max_tick_gap_\(source)"] = Int(values.compactMap {
                            $0.savedLayerTimeSnapshot.map { storage.visualTicks - $0.visualTick }
                        }.max() ?? 0)
                    }
                    let motionAges = images.compactMap { image -> Int64? in
                        guard let start = image.motionStartTick else { return nil }
                        return max(0, storage.visualTicks - start)
                    }
                    state["image_motion_age_max_ticks"] = Int(motionAges.max() ?? 0)
                    for actionIndex in Set(images.compactMap(\.selectedMember)) {
                        state["image_selected_member_\(actionIndex)"] = images.count { $0.selectedMember == actionIndex }
                    }
                    state["image_member_count_total"] = images.reduce(0) { $0 + $1.memberCount }
                    state["image_member_count_max"] = images.map(\.memberCount).max() ?? 0
                    let requests = Dictionary(grouping: images.flatMap { $0.generatorRequests.values },
                                              by: { $0.arguments.first ?? -1 })
                    for mode in 0...12 {
                        state["image_generator_mode_\(mode)"] = requests[Int32(mode)]?.count ?? 0
                    }
                    let generatorTimes = images.flatMap { $0.generatorRequests.values.map(\.currentTime) }
                    state["image_generator_nonzero_current_time"] = generatorTimes.count { $0 > 0 }
                    state["image_generator_max_current_time"] = Int(generatorTimes.max() ?? 0)
                }
                let buttons = handles.filter { storage.buttons.contains($0) }
                if !buttons.isEmpty {
                    state["button_enabled"] = buttons.count { storage.enabledButtons.contains($0) }
                    state["button_resources"] = buttons.count { storage.buttonResources[$0] != nil }
                    state["button_textures"] = buttons.reduce(0) { $0 + (storage.buttonImages[$1]?.count ?? 0) }
                    state["button_sounds"] = buttons.reduce(0) { $0 + (storage.buttonSounds[$1]?.count ?? 0) }
                    state["button_user_strings"] = buttons.reduce(0) { $0 + (storage.buttonUserStrings[$1]?.count ?? 0) }
                    state["button_user_integers"] = buttons.reduce(0) { $0 + (storage.buttonUserIntegers[$1]?.count ?? 0) }
                    state["button_text"] = buttons.count { storage.buttonText[$0] != nil }
                    state["button_placement"] = buttons.count { storage.buttonPlacement[$0] != nil }
                    state["button_motion"] = buttons.count { storage.buttonMotion[$0] != nil }
                }
                let messages = handles.compactMap { storage.messages[$0] }
                if !messages.isEmpty {
                    state["message_enabled"] = messages.count { $0.enabled }
                    state["message_background"] = messages.count { $0.background != nil }
                    state["message_bound_background_textures"] = messages.reduce(0) { $0 + $1.backgroundBoundImages.count }
                    state["message_committed_operations"] = messages.reduce(0) { $0 + $1.committedOutput.count }
                    state["message_pending_operations"] = messages.reduce(0) { $0 + $1.pendingOutput.count }
                    state["message_primary_text_writable"] = messages.count { $0.primaryTextWriteCandidate() != nil }
                    state["message_text_bounds"] = messages.count { $0.textBounds != nil }
                    state["message_text_margins"] = messages.count { $0.textMargins != nil }
                    state["message_placement_set"] = messages.count { $0.placement != nil }
                    state["message_transform_set"] = messages.count { $0.transform != nil }
                    state["message_alignment_set"] = messages.count { $0.alignment != nil }
                    state["message_volume_type_set"] = messages.count { $0.volumeType != nil }
                    state["message_input_mask_set"] = messages.count { $0.inputMask != nil }
                    state["message_output_mask_set"] = messages.count { $0.outputMask != nil }
                    state["message_draw_channel_set"] = messages.count { $0.drawChannel != nil }
                    state["message_background_extended"] = messages.count { $0.backgroundHasExtendedContainerMetadata }
                    state["message_background_extended_defaults"] = messages.count { $0.backgroundExtendedDefaultsPrepared }
                    state["message_background_selected_member"] = messages.count { $0.backgroundSelectedMember != nil }
                    state["message_background_motion_start"] = messages.count { $0.backgroundMotionStartTick != nil }
                    state["message_background_layer_flags"] = messages.count { $0.backgroundLayerAuxiliaryFlags?.count == 256 }
                    state["message_background_clock_snapshot_current"] = messages.count {
                        $0.backgroundSavedLayerTimeSnapshot?.visualTick == storage.visualTicks
                    }
                    state["message_background_clock_snapshot_stale"] = messages.count {
                        $0.backgroundSavedLayerTimeSnapshot != nil &&
                            $0.backgroundSavedLayerTimeSnapshot?.visualTick != storage.visualTicks
                    }
                    state["message_generator_filters"] = messages.reduce(0) { $0 + $1.generatorFilterRequests.count }
                    state["message_generator_filters_nonempty"] = messages.reduce(0) {
                        $0 + $1.generatorFilterRequests.count(where: { !$0.isEmpty })
                    }
                    for (source, values) in Dictionary(grouping: messages.filter { $0.background != nil }, by: {
                        String(($0.background?.sourceSHA256 ?? "unbound").prefix(12))
                    }) {
                        state["message_background_source_\(source)_objects"] = values.count
                        state["message_background_source_\(source)_extended"] = values.count { $0.backgroundHasExtendedContainerMetadata }
                        state["message_background_source_\(source)_full_location"] = values.count {
                            guard let background = $0.background else { return false }
                            return background.byteOffset == 0 && background.sourceSHA256 == background.rangeSHA256
                        }
                        state["message_background_source_\(source)_recipe_motion_names"] = values.count { message in
                            guard let background = message.background else { return false }
                            return imageMotionNames?(background)?.isEmpty == false
                        }
                        state["message_background_source_\(source)_selected"] = values.count { $0.backgroundSelectedMember != nil }
                        state["message_background_source_\(source)_has_flags"] = values.count {
                            $0.backgroundLayerAuxiliaryFlags?.count == 256
                        }
                        state["message_background_source_\(source)_has_current_clock"] = values.count {
                            $0.backgroundSavedLayerTimeSnapshot?.visualTick == storage.visualTicks
                        }
                        for member in Set(values.compactMap(\.backgroundSelectedMember)) {
                            state["message_background_source_\(source)_member_\(member)"] = values.count {
                                $0.backgroundSelectedMember == member
                            }
                            state["message_background_source_\(source)_member_\(member)_recipe_flags"] = values.count { message in
                                guard let background = message.background else { return false }
                                return imageLayerFlags?(background, member)?.count == 256
                            }
                        }
                    }
                }
                let stateText = state.sorted(by: { $0.key < $1.key }).map { "\($0.key)=\($0.value)" }.joined(separator: ",")
                return "\(name):\(kind)x\(elements.count){\(stateText)}"
            }.joined(separator: ";")
            throw ResourceError.rejected(
                "save_globals_template_missing_bindings: count=\(missingObjects.count) \(detail) missing=\(missingBindingDetails) visual_payload_issues=\(payloadIssueDetail)")
        }
        let encoded = try SaveWorkTrace.measure("save_global_values") {
            try SaveVariableArrays.encodeCalValValues(template: template, storage: storage,
                newBindingKeys: newBindingKeys, objectPayloads: encodedObjectPayloads, slotHeaderVersion: slotHeaderVersion)
        }
        try SaveWorkTrace.measure("save_global_identity_verify") { try identityChecks?.verify() }
        return encoded
    }

    package func encodeTimedWaitSystemFields(template: Data, slotHeaderVersion: Int32 = 10) throws -> Data {
        guard liveSaveWait != nil else {
            throw ResourceError.rejected("save_system_fields_live_wait_outside_profile")
        }
        let updated = try SaveEngineState.replacingSystemFields(in: template, at: 0, names: storage.systemNameSlots,
            releaseArgument: storage.systemReleaseArgument,
            formCloseSaveFilename: storage.formCloseSaveFilename,
            lockMask: storage.systemLockMask, customLockMask: storage.systemCustomLockMask,
            slotHeaderVersion: slotHeaderVersion)
        let checkpoints = (primarySaveRequest?.memoryOptions ?? 0) & 1 == 0 ? storage.serializedMemoryCheckpoints : []
        return try SaveEngineState(state: updated, at: 0, slotHeaderVersion: slotHeaderVersion)
            .replacingMemoryCheckpoints(in: updated, with: checkpoints)
    }

    /// The native slot writer stores seven live system name slots followed by
    /// one empty metadata field. `\n2` writes these slots from system tasks.
    package var nativeSaveMetadata: [String] { storage.systemNameSlots + [""] }

    public static func streamSaveChannelIndex(_ playbackHandle: UInt64) -> Int32? {
        ScriptStorage.streamChannelIndex(playbackHandle)
    }

    package static var streamSaveChannelCount: Int {
        Int(ScriptStorage.streamChannelCount)
    }
}
