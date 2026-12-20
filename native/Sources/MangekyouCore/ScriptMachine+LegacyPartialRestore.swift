import Foundation

extension ScriptMachine {
    /// Apply the captured V5 combined CalVal group to storage built only from
    /// the serialized thread/reader context and CalVal bytes. No live objects,
    /// engine fields, or Flash fields are copied into the restored candidate.
    package mutating func probeLiveLegacyV5CombinedObjectRestore(
        thread: Data, reader: Data, globalProbe: LegacyV5GlobalObjectCategoriesProbe,
        combinedCalVal: Data?, directBank: Data?, streamBank: Data?, streamCount: Int
    ) -> String {
        let imageLoaderCandidate = imageLoader
        let imageMotionNameResolver = imageMotionNames
        let uniformABMPCanvasValidator = hasVerifiedUniformABMPCanvas
        localPortraitProofs.removeAll()
        title03LocalResearchCheckpointCandidate = nil
        title03LocalResearchCheckpointIssue = captureTitle03LocalResearchCheckpoint
            ? "v5_restore_probe_pending" : nil
        guard globalProbe.combinedGlobalGroup.status == .inferred, let combinedCalVal else {
            return "v5_object_restore=unsupported:stage=combined_global_writer:" +
                "code=\(globalProbe.combinedGlobalGroup.issueCode ?? "combined_candidate_unavailable"):" +
                "expected_keys=\(globalProbe.combinedGlobalGroup.expectedCalValKeyCount):" +
                "object_records=\(globalProbe.combinedGlobalGroup.objectCandidateRecordCount)"
        }
        var observations: [String] = []
        let v5Arrays: SaveLegacyVariableArrays
        do {
            v5Arrays = try SaveLegacyVariableArrays(state: combinedCalVal, at: 0)
            guard v5Arrays.nextDecodedOffset == combinedCalVal.count,
                  v5Arrays.globals.records.count == globalProbe.combinedGlobalGroup.expectedCalValKeyCount else {
                throw ResourceError.rejected("v5_combined_calval_reader_boundary")
            }
            let objectTypes = try v5Arrays.objectDescriptorCounts(in: combinedCalVal)
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }.joined(separator: ",")
            let aliasRecords = v5Arrays.globals.records.count { $0.rawObjectFlag == 1 }
            let messageVolumeObservations = globalProbe.volumeBindings.filter { $0.category == "msg" }
            let messageConstructorDefaults = messageVolumeObservations.reduce(0) {
                $0 + $1.constructorDefaultVolumeCandidateAppliedCount
            }
            observations.append("v5_calval=verified:records=\(v5Arrays.globals.records.count):" +
                "object_types=\(objectTypes):aliases=\(aliasRecords):" +
                "message_constructor_volume_defaults=\(messageConstructorDefaults):" +
                "reader_consumed=1:opaque_scalar_header_bytes=12")
        } catch {
            return "v5_object_restore=unsupported:stage=combined_global_reader:" +
                "code=\(Self.partialRestoreIssueCode(error))"
        }

        guard let repository = repositoryForPreparation, let imageLoaderCandidate else {
            return "v5_object_restore=unsupported:stage=resume_context:" +
                "code=partial_v5_object_restore_host_context_unavailable"
        }
        let threadReaderState = thread + reader
        do {
            let decodedThread = try SaveLegacyThread(state: threadReaderState)
            guard decodedThread.nextDecodedOffset == thread.count else {
                throw ResourceError.rejected("partial_v5_thread_boundary")
            }
            let decodedReader = try SaveLegacyReader(state: threadReaderState,
                                                       decodedOffset: decodedThread.nextDecodedOffset)
            guard decodedReader.nextDecodedOffset == threadReaderState.count else {
                throw ResourceError.rejected("partial_v5_reader_boundary")
            }
            var resumeRepository = repository
            let resumed = try SaveLegacyThreadReaderRestoreContext(
                state: threadReaderState, thread: decodedThread, reader: decodedReader)
                .resolveResumePosition(repository: &resumeRepository)
            guard resumed.frames.count == decodedThread.routines.count,
                  decodedThread.routines.count == storage.frames.count else {
                throw ResourceError.rejected("partial_v5_resume_frame_count_mismatch")
            }

            var candidateState = threadReaderState
            let variableOffset = candidateState.count
            candidateState.append(combinedCalVal)
            let positionedCalVal = try SaveLegacyVariableArrays(state: candidateState, at: variableOffset)
            let indexedState = try positionedCalVal.replacingIndexedLocalScalars(
                in: candidateState, frames: storage.frames)
            let variables = try SaveLegacyVariableArrays(state: indexedState, at: variableOffset)
            guard variables.nextDecodedOffset == indexedState.count,
                  variables.indexedGroups.count == decodedThread.routines.count,
                  variables.indexedGroups.count == resumed.frames.count else {
                throw ResourceError.rejected("partial_v5_validx_group_map_mismatch")
            }

            let imageResolver: SaveLegacyVariableArrays.ImageResolver = { path in
                let logical = try resumeRepository.catalog.resourcePath(path,
                    currentSourceFile: resumed.location.sourceFile)
                let (reference, data) = try resumeRepository.readResource(logical)
                let location = reference.wholeFileLocation(byteLength: data.count)
                let abmp = data.starts(with: Data("abmp12".utf8))
                let isTheoraResource = (try? ScriptMovieHeader.theoraDimensions(data)) != nil
                let standaloneVideoDuration: Int32?
                if isTheoraResource {
                    guard logical.lowercased().hasSuffix(".ogv"),
                          let duration = try? ScriptMovieHeader.standaloneTheoraDuration(data) else {
                        throw ResourceError.rejected("legacy_image_theora_timing_outside_profile")
                    }
                    standaloneVideoDuration = duration
                } else {
                    standaloneVideoDuration = nil
                }
                let format = InventoryScanner.signature(Data(data.prefix(16)))
                guard abmp || isTheoraResource || ["PNG", "JPEG", "BMP", "DPNG", "ARGB"].contains(format) else {
                    throw ResourceError.rejected("legacy_image_resource_unrestored")
                }
                let (width, height, count) = try imageLoaderCandidate(data)
                let titleCover = reference.sourceSHA256 ==
                    "674a784f25fbc9a302d04a99aa4c39f9590ce80c0f38f3d72edd36613592d3e6"
                let motionOnly = abmp && width == 0 && height == 0 && count == 0 &&
                    (titleCover || imageMotionNameResolver?(location)?.isEmpty == false)
                guard motionOnly || ((1...8192).contains(width) && (1...8192).contains(height)) else {
                    throw ResourceError.rejected("image_object_dimensions")
                }
                var image = ScriptStorage.ImageObject()
                image.resource = location
                image.resourceName = reference.logicalPath
                if !path.isEmpty { image.legacySerializedResourceName = path }
                image.resourceLoadLocation = resumed.location
                image.hasExtendedContainerMetadata = abmp
                image.isTheoraResource = isTheoraResource
                image.standaloneVideoDuration = standaloneVideoDuration
                image.uniformABMPCanvasSHA256 = abmp && uniformABMPCanvasValidator?(location) == true
                    ? location.sourceSHA256 : nil
                image.width = motionOnly ? nil : width
                image.height = motionOnly ? nil : height
                image.memberCount = count
                return image
            }
            let resolveButtonSound: SaveLegacyVariableArrays.SoundResolver = { path in
                let logical = try resumeRepository.catalog.resourcePath(path,
                    currentSourceFile: resumed.location.sourceFile)
                let (reference, data) = try resumeRepository.readResource(logical)
                guard data.count >= 12, data.prefix(4) == Data("RIFF".utf8),
                      data[8..<12] == Data("WAVE".utf8) else {
                    throw ResourceError.rejected("legacy_direct_audio_requires_wave")
                }
                return (ScriptLocation(sourceFile: reference.sourceFile,
                    sourceSHA256: reference.sourceSHA256, byteOffset: 0, byteLength: data.count,
                    rangeSHA256: data.sha256Hex, lineNumber: 1), reference.logicalPath)
            }
            var singletonAliasArrayEvidence: [Data: LegacySingletonAliasArrayRestoreEvidence] = [:]
            for key in storage.globalObjectAliases {
                guard let binding = storage.global[key], binding.elements.count == 1,
                      binding.explicitArray,
                      let declarationLocation = storage.legacySingletonGlobalObjectAliasArrayDeclarations[key],
                      let references = storage.globalAliasReferences[key], references.count == 1 else { continue }
                singletonAliasArrayEvidence[key] = .init(declarationLocation: declarationLocation,
                    liveReferences: references)
            }

            var restored = try variables.stageStorage(in: indexedState,
                routines: decodedThread.routines, frames: resumed.frames,
                resolveImage: imageResolver, resolveButtonSound: resolveButtonSound,
                legacyStreamCount: streamCount, inferGlobalObjectArrayShapeFromOwnerIdentity: true,
                singletonGlobalAliasArrayEvidence: singletonAliasArrayEvidence,
                buttonSoundSourceContext: resumed.location.sourceFile)
            restored.configuration = storage.configuration
            restored.directSoundChannelCount = storage.directSoundChannelCount

            let resultKeys = SaveVariableArrays.routineResultBindingKeys
            let liveKeys = Set(storage.global.keys).subtracting(resultKeys)
            let restoredKeys = Set(restored.global.keys).subtracting(resultKeys)
            let globalKeysMatch = liveKeys == restoredKeys
            var liveObjectKeys = Set<Data>()
            var restoredObjectKeys = Set<Data>()
            for (key, binding) in storage.global where binding.elements.contains(where: {
                if case .object = $0 { return true }; return false
            }) { liveObjectKeys.insert(key) }
            for (key, binding) in restored.global where binding.elements.contains(where: {
                if case .object = $0 { return true }; return false
            }) { restoredObjectKeys.insert(key) }

            func objectType(_ handle: UInt64, in value: ScriptStorage) -> String? {
                if handle == ScriptStorage.systemHandle { return "sys" }
                if handle == ScriptStorage.nullHandle { return "null" }
                if let type = value.visualObjectTypes[handle] { return asciiLower(type) }
                if value.images[handle] != nil { return "img" }
                if value.messages[handle] != nil { return "msg" }
                if value.buttons.contains(handle) { return "btn" }
                if value.lists[handle] != nil { return "list" }
                if value.tables[handle] != nil { return "table" }
                if value.timers[handle] != nil { return "timer" }
                if value.movies[handle] != nil { return "movie" }
                if value.bars[handle] != nil { return "bar" }
                if let index = ScriptStorage.streamChannelIndex(handle) { return "snd_\(index)" }
                if let index = ScriptStorage.directSoundIndex(handle) { return "dsnd_\(index)" }
                return nil
            }
            func objectBindingProjection(_ value: ScriptStorage) -> (hashes: [Data: [String]], inferredNames: Int) {
                var result: [Data: [String]] = [:]
                var inferredNames = 0
                for (key, binding) in value.global where binding.elements.contains(where: {
                    if case .object = $0 { return true }; return false
                }) {
                    var projections = ["header:\(binding.explicitArray ? 1 : 0):\(binding.elements.count)"]
                    var complete = true
                    for element in binding.elements {
                        guard case .object(let handle) = element,
                              let type = objectType(handle, in: value) else {
                            complete = false
                            break
                        }
                        let typeSHA256 = Data(asciiLower(type).utf8).sha256Hex
                        let identitySHA256: String
                        if handle == ScriptStorage.systemHandle || handle == ScriptStorage.nullHandle ||
                            ScriptStorage.streamChannelIndex(handle) != nil ||
                            ScriptStorage.directSoundIndex(handle) != nil {
                            identitySHA256 = Data("builtin:\(type)".utf8).sha256Hex
                        } else {
                            guard let identity = try? value.legacyObjectOwnerIdentity(
                                for: handle, allowInferredArrayName: true) else {
                                complete = false
                                break
                            }
                            if identity.status == .inferred { inferredNames += 1 }
                            identitySHA256 = Data(asciiLower(identity.name).utf8).sha256Hex
                        }
                        projections.append("\(typeSHA256):\(identitySHA256)")
                    }
                    if complete { result[key] = projections }
                }
                return (result, inferredNames)
            }
            let liveObjects = objectBindingProjection(storage)
            let restoredObjects = objectBindingProjection(restored)
            let objectBindingsMatch = liveObjectKeys == restoredObjectKeys && liveObjects.hashes == restoredObjects.hashes
            let aliasKeysMatch = storage.globalObjectAliases == restored.globalObjectAliases
            let aliasReferencesMatch = aliasKeysMatch && storage.globalObjectAliases.allSatisfy {
                storage.globalAliasReferences[$0] == restored.globalAliasReferences[$0]
            }
            let restoredSingletonAliasEvidence = singletonAliasArrayEvidence.filter { key, evidence in
                restored.global[key]?.explicitArray == true &&
                    restored.globalAliasReferences[key] == evidence.liveReferences
            }
            func scopeProjection(_ value: ScriptStorage) -> [[String]]? {
                value.frames.map { frame in
                    frame.tableScope.compactMap { handle in
                        if handle == ScriptStorage.systemHandle { return "sys" }
                        if handle == ScriptStorage.nullHandle { return "null" }
                        guard let name = value.legacyObjectInstanceNamesByHandle[handle] else { return nil }
                        return Data(asciiLower(name).utf8).sha256Hex
                    }
                }
            }
            let liveScope = scopeProjection(storage)
            let restoredScope = scopeProjection(restored)
            let scopeMatch = liveScope != nil && restoredScope != nil && liveScope == restoredScope

            var reencodedCandidate: Data?
            let reencodedProbe = SaveLegacyVariableArrays.GlobalObjectWriter.probeLiveGlobalObjectCategories(
                storage: restored, catalog: resumeRepository.catalog, repository: resumeRepository,
                jpegEncoder: saveTextureJPEGEncoder,
                captureCombinedCandidate: { reencodedCandidate = $0 })
            let byteExact = reencodedCandidate == combinedCalVal
            let firstDifferentRecord: (keySHA256: String, byteOffset: Int, sceneFixedOffset: Int?,
                                       sceneFixedStartOffsets: [Int], segment: String)?
            if byteExact {
                firstDifferentRecord = nil
            } else if let reencodedCandidate {
                firstDifferentRecord = Self.partialRestoreFirstV5RecordDifference(
                    original: combinedCalVal, restored: reencodedCandidate)
            } else {
                firstDifferentRecord = nil
            }
            let mismatchedObjectKey = Set(liveObjects.hashes.keys).union(restoredObjects.hashes.keys)
                .sorted(by: { $0.lexicographicallyPrecedes($1) })
                .first { liveObjects.hashes[$0] != restoredObjects.hashes[$0] }
            let mismatchedObjectKind: String
            if let key = mismatchedObjectKey, storage.globalObjectAliases.contains(key) {
                mismatchedObjectKind = "alias"
            } else if let key = mismatchedObjectKey,
                      let binding = storage.global[key],
                      case .object(let handle)? = binding.elements.first,
                      let type = objectType(handle, in: storage) {
                mismatchedObjectKind = String(type.unicodeScalars.filter {
                    CharacterSet.alphanumerics.contains($0) || $0 == "_"
                })
            } else {
                mismatchedObjectKind = mismatchedObjectKey == nil ? "none" : "unmapped"
            }
            let liveObjectEntries = mismatchedObjectKey.flatMap { liveObjects.hashes[$0] } ?? []
            let restoredObjectEntries = mismatchedObjectKey.flatMap { restoredObjects.hashes[$0] } ?? []
            let objectEntryMismatch = zip(liveObjectEntries, restoredObjectEntries).enumerated()
                .first(where: { $0.element.0 != $0.element.1 })
            let objectEntryMismatchDescription: String
            if liveObjectEntries.first != restoredObjectEntries.first {
                objectEntryMismatchDescription = "header"
            } else if let objectEntryMismatch {
                objectEntryMismatchDescription = String(max(0, objectEntryMismatch.offset - 1))
            } else {
                objectEntryMismatchDescription = "none"
            }
            let liveObjectEntryAtMismatch = objectEntryMismatch.map { liveObjectEntries[$0.offset] } ?? "none"
            let restoredObjectEntryAtMismatch = objectEntryMismatch.map { restoredObjectEntries[$0.offset] } ?? "none"
            let sceneMismatchOffset = firstDifferentRecord.flatMap { $0.sceneFixedOffset }
            let firstSceneFixedStart = firstDifferentRecord?.sceneFixedStartOffsets.first
            let singletonAliasDeclarationSummary = restoredSingletonAliasEvidence.values
                .map { "\($0.declarationLocation.sourceFile):\($0.declarationLocation.lineNumber):\($0.declarationLocation.rangeSHA256)" }
                .sorted().joined(separator: "|")
            observations.append("v5_object_stage=\(globalKeysMatch && objectBindingsMatch && aliasReferencesMatch && scopeMatch ? "inferred" : "unsupported"):" +
                "global_keyset_match=\(globalKeysMatch ? 1 : 0):" +
                "object_bindings=\(liveObjectKeys.count):restored_object_bindings=\(restoredObjectKeys.count):" +
                "object_identity_match=\(objectBindingsMatch ? 1 : 0):" +
                "first_mismatched_object_binding_key_sha256=\(mismatchedObjectKey?.sha256Hex ?? "none"):" +
                "first_mismatched_object_binding_kind=\(mismatchedObjectKind):" +
                "object_binding_difference_index=\(objectEntryMismatchDescription):" +
                "live_object_entry_projection=\(liveObjectEntryAtMismatch):" +
                "restored_object_entry_projection=\(restoredObjectEntryAtMismatch):" +
                "inferred_object_owner_names=\(liveObjects.inferredNames + restoredObjects.inferredNames):" +
                "alias_bindings=\(storage.globalObjectAliases.count):" +
                "alias_references_match=\(aliasReferencesMatch ? 1 : 0):" +
                "singleton_alias_array_evidence_matches=\(restoredSingletonAliasEvidence.count):" +
                "singleton_alias_array_declarations=\(singletonAliasDeclarationSummary):" +
                "scope_frames=\(restored.frames.count):scope_match=\(scopeMatch ? 1 : 0):" +
                "restored_writer_status=\(reencodedProbe.combinedGlobalGroup.status.rawValue):" +
                "calval_bytes_exact=\(byteExact ? 1 : 0):" +
                "first_mismatched_record_key_sha256=\(firstDifferentRecord?.keySHA256 ?? "none"):" +
                "first_mismatched_record_byte_offset=\(firstDifferentRecord.map { String($0.byteOffset) } ?? "none"):" +
                "first_mismatched_record_segment=\(firstDifferentRecord?.segment ?? "none"):" +
                "first_mismatched_scene_fixed_offset=\(sceneMismatchOffset.map { String($0) } ?? "none"):" +
                "first_scene_fixed_start_offset=\(firstSceneFixedStart.map { String($0) } ?? "none"):" +
                "scene_fixed_count=\(firstDifferentRecord?.sceneFixedStartOffsets.count ?? 0)")

            if captureTitle03LocalResearchCheckpoint {
                if !byteExact {
                    title03LocalResearchCheckpointIssue = "v5_calval_reencode_mismatch"
                } else if !globalKeysMatch || !objectBindingsMatch || !aliasReferencesMatch || !scopeMatch {
                    title03LocalResearchCheckpointIssue = "v5_object_identity_or_scope_mismatch" +
                        "_global_keys_\(globalKeysMatch ? 1 : 0)" +
                        "_object_bindings_\(objectBindingsMatch ? 1 : 0)" +
                        "_aliases_\(aliasReferencesMatch ? 1 : 0)" +
                        "_scope_\(scopeMatch ? 1 : 0)" +
                        "_writer_\(reencodedProbe.combinedGlobalGroup.status.rawValue)" +
                        "_kind_\(mismatchedObjectKind)" +
                        "_key_\(mismatchedObjectKey.map { String($0.sha256Hex.prefix(12)) } ?? "none")" +
                        "_entry_\(objectEntryMismatchDescription)"
                } else if let directBank {
                    do {
                        let declarationEvidence = singletonAliasArrayEvidence.map { key, evidence in
                            Title03LocalResearchCheckpoint.AliasArrayEvidence(key: key,
                                declaration: .init(evidence.declarationLocation), references: evidence.liveReferences)
                        }
                        let cameraState = try Title03LocalResearchCheckpoint.CameraStateSnapshot(storage: storage)
                        var unsupportedSections = ["engine_fixed_1199_bytes", "flash_state", "camera_matrix_buffers"]
                        if streamBank == nil { unsupportedSections.append("stream_audio_current_volume_sample") }
                        let streamPlaybackIdentities: [Title03LocalResearchCheckpoint.StreamPlaybackIdentity]?
                        if streamBank != nil {
                            var identities: [Title03LocalResearchCheckpoint.StreamPlaybackIdentity] = []
                            var missingPlaybackStep = false
                            for (handle, channel) in storage.soundChannels
                                where ScriptStorage.isStreamHandle(handle) && channel.playing {
                                guard let index = ScriptStorage.streamChannelIndex(handle),
                                      let source = channel.resource else {
                                    throw ResourceError.rejected("local_checkpoint_stream_identity_unmapped")
                                }
                                if channel.playbackStartStep == nil { missingPlaybackStep = true }
                                identities.append(.init(index: index, sourceSHA256: source.sourceSHA256,
                                    playbackStartStep: channel.playbackStartStep))
                            }
                            streamPlaybackIdentities = identities.sorted { $0.index < $1.index }
                            if missingPlaybackStep {
                                unsupportedSections.append("stream_playback_start_step_unavailable")
                            }
                        } else {
                            streamPlaybackIdentities = nil
                        }
                        let checkpoint = try Title03LocalResearchCheckpoint.Payload(
                            thread: thread, reader: reader, indexedState: indexedState,
                            directBank: directBank, streamBank: streamBank,
                            directSoundCount: Int(storage.directSoundChannelCount), streamSoundCount: streamCount,
                            tGeneratorSeed: researchTGeneratorSeed,
                            resumeLocation: resumed.location, aliasArrayEvidence: declarationEvidence,
                            systemDataDecodedSHA256: researchLocalCheckpointSystemDataSHA256,
                            dialogueLogEntries: storage.dialogueLogEntries.map(Title03LocalResearchCheckpoint.DialogueLogEntry.init),
                            dialogueLogBytes: storage.dialogueLogBytes,
                            streamPlaybackIdentities: streamPlaybackIdentities,
                            systemLocks: .init(standard: storage.systemLockMask, custom: storage.systemCustomLockMask),
                            cameraState: cameraState,
                            unsupportedSections: unsupportedSections)
                        var proofs: [UInt64: ScriptStorage.DormantPortrait] = [:]
                        for (handle, image) in storage.images where !image.filterOverrides.isEmpty {
                            guard let live = try storage.dormantPortrait(handle) else { continue }
                            let matches = try restored.images.keys.compactMap { try restored.dormantPortrait($0) }
                                .filter { $0.owner == live.owner }
                            let layer = try storage.title03ImageLayerCandidates(image: image,
                                repository: resumeRepository, jpegEncoder: saveTextureJPEGEncoder)[Int(live.slot)]
                            guard matches.count == 1, let saved = matches.first,
                                  saved.source == live.source, saved.slot == live.slot,
                                  saved.descriptor == live.descriptor, !layer.payload.isEmpty,
                                  saved.texture.sourceSHA256 == layer.payload.sha256Hex,
                                  restored.savedTextureData[saved.texture] == layer.payload else {
                                throw ResourceError.rejected("local_portrait_roundtrip_mismatch")
                            }
                            proofs[handle] = live
                            FileHandle.standardError.write(Data("local_portrait_verified=1 source=\(live.source.sourceSHA256) descriptor=\(Data(live.descriptor.utf8).sha256Hex) slot=\(live.slot) jpeg=\(layer.payload.sha256Hex)\n".utf8))
                        }
                        title03LocalResearchCheckpointCandidate = try Title03LocalResearchCheckpoint.encode(checkpoint)
                        localPortraitProofs = proofs
                        title03LocalResearchCheckpointIssue = "candidate_ready"
                    } catch {
                        title03LocalResearchCheckpointIssue = "candidate_encode_unsupported:\(Self.partialRestoreIssueCode(error))"
                    }
                } else {
                    title03LocalResearchCheckpointIssue = "direct_audio_bank_unavailable"
                }
            }
        } catch {
            observations.append("v5_object_stage=unsupported:\(Self.partialRestoreIssueEvidence(error))")
        }
        return "v5_combined_restore=inferred:" + observations.joined(separator: ",") +
            ",full_slot_publication=unsupported:engine_and_flash_sections_unavailable"
    }

    package mutating func captureLocalCheckpointAtLiveSaveWait(
        streamPositions: [Int32: Int32],
        streamPans: [Int32: SavedStreamPanSample],
        streamVolumes: [Int32: SavedDelayedVolumeSample],
        streamCurrentVolumes: [Int32: Int32],
        streamRepeats: [Int32: SavedFiniteRepeatSample]
    ) -> String {
        localPortraitProofs.removeAll()
        title03LocalResearchCheckpointCandidate = nil
        guard captureTitle03LocalResearchCheckpoint else {
            title03LocalResearchCheckpointIssue = "capture_not_enabled"
            return "unsupported:capture_not_enabled"
        }
        do {
            let prefix = try encodeLiveLegacyV5ThreadAndReaderCandidate()
            let (globalProbe, combinedCalVal) = captureLiveLegacyV5GlobalCalValCandidate()
            guard globalProbe.combinedGlobalGroup.status == .inferred, combinedCalVal != nil else {
                let group = globalProbe.combinedGlobalGroup
                let code = group.issueCode
                    .map { String($0.split(separator: ":", maxSplits: 1).first ?? "unsupported") }
                    ?? (combinedCalVal == nil ? "combined_calval_missing" : "global_group_not_inferred")
                let categoryCounts = globalProbe.categories.map {
                    "\($0.category)=\($0.encodedRecordCount)/\($0.liveBindingCount)/\($0.unsupportedBindingCount)"
                }.joined(separator: ",")
                let categoryIssues = globalProbe.categories.filter { $0.unsupportedBindingCount > 0 }
                    .map { category in
                        let reasons = category.unsupportedReasons.keys.sorted().map {
                            "\($0)=\(category.unsupportedReasons[$0] ?? 0)"
                        }.joined(separator: "+")
                        return "\(category.category):\(reasons.isEmpty ? "unclassified" : reasons)"
                    }.joined(separator: ",")
                title03LocalResearchCheckpointIssue = "v5_global_calval_candidate_unsupported:\(code)" +
                    ":overall=\(globalProbe.status.rawValue):group=\(group.status.rawValue)" +
                    ":scalar_source=\(group.scalarSourceCandidateBindingCount):scalar_results=\(group.scalarRoutineResultBindingCount)" +
                    ":intersection=\(group.scalarObjectKeyIntersectionCount)" +
                    ":unaccounted=\(group.unaccountedCalValKeyCount):unexpected=\(group.unexpectedCalValKeyCount)" +
                    ":object_records=\(group.objectCandidateRecordCount):expected_keys=\(group.expectedCalValKeyCount)" +
                    ":category_counts=\(categoryCounts):category_issues=\(categoryIssues)" +
                    ":nonbutton_issue=\(globalProbe.nonButtonCandidateIssueCode ?? "none")"
                return "unsupported:\(title03LocalResearchCheckpointIssue ?? "v5_global_calval_candidate_unsupported")"
            }
            let directCount = Int(storage.directSoundChannelCount)
            let directBank = try SaveLegacyAudioBank.encodeLiveDirectBankCandidate(
                count: directCount, storage: storage, catalog: repositoryForPreparation?.catalog)
            let streamCount = legacyStreamBankOutputChannelCount ?? Int(ScriptStorage.streamChannelCount)
            let streamBank: Data?
            do {
                streamBank = try SaveLegacyAudioBank.encodeLiveStreamBankCandidate(
                    count: streamCount, storage: storage, positions: streamPositions,
                    panSamples: streamPans, currentVolumeSamples: streamCurrentVolumes,
                    repeatSamples: streamRepeats)
            } catch {
                streamBank = nil
            }
            _ = probeLiveLegacyV5CombinedObjectRestore(
                thread: prefix.thread, reader: prefix.reader,
                globalProbe: globalProbe, combinedCalVal: combinedCalVal,
                directBank: directBank, streamBank: streamBank, streamCount: streamCount)
            guard title03LocalResearchCheckpointCandidate != nil else {
                let issue = title03LocalResearchCheckpointIssue ?? "candidate_not_created"
                return "unsupported:\(issue)"
            }
            return "inferred:candidate_ready:stream_bank=\(streamBank == nil ? "unsupported" : "inferred")"
        } catch {
            let issue = Self.partialRestoreIssueCode(error)
            title03LocalResearchCheckpointIssue = "save_dispatch_capture_unsupported:\(issue)"
            return "unsupported:save_dispatch_capture_unsupported:\(issue)"
        }
    }

    private static func partialRestoreFirstV5RecordDifference(original: Data, restored: Data) ->
        (keySHA256: String, byteOffset: Int, sceneFixedOffset: Int?,
         sceneFixedStartOffsets: [Int], segment: String)? {
        func spans(_ data: Data) throws -> [Data: Data] {
            let arrays = try SaveLegacyVariableArrays(state: data, at: 0)
            var result: [Data: Data] = [:]
            for (index, record) in arrays.globals.records.enumerated() {
                let start = record.fixedRecord.decodedOffset
                let end = index + 1 < arrays.globals.records.count
                    ? arrays.globals.records[index + 1].fixedRecord.decodedOffset
                    : (arrays.indexedSectionOffset ?? arrays.nextDecodedOffset)
                guard (0...data.count).contains(start), (start...data.count).contains(end) else {
                    throw ResourceError.rejected("v5_record_span_bounds")
                }
                let key = Data(asciiLower(try record.name.cp932Text(in: data)).utf8)
                result[key] = Data(data[start..<end])
            }
            return result
        }
        guard let originalSpans = try? spans(original), let restoredSpans = try? spans(restored) else {
            return nil
        }
        for key in Set(originalSpans.keys).union(restoredSpans.keys)
            .sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            guard let originalRecord = originalSpans[key], let restoredRecord = restoredSpans[key],
                  originalRecord != restoredRecord else { continue }
            let sharedCount = min(originalRecord.count, restoredRecord.count)
            let offset = zip(originalRecord.prefix(sharedCount), restoredRecord.prefix(sharedCount))
                .enumerated().first(where: { $0.element.0 != $0.element.1 })?.offset ?? sharedCount
            // Scene references are decoded from the entire CalVal group.
            // Only the byte comparison above is relative to a record slice.
            let sceneFixedStartOffsets = partialRestoreSceneFixedStartOffsets(in: original,
                recordKeySHA256: key.sha256Hex)
            let sceneFixedOffset = sceneFixedStartOffsets.first {
                offset >= $0 && offset < $0 + 0x12a8
            }.map { offset - $0 }
            let segment = partialRestoreRecordSegment(in: original, recordKeySHA256: key.sha256Hex,
                recordByteOffset: offset)
            return (key.sha256Hex, offset, sceneFixedOffset, sceneFixedStartOffsets, segment)
        }
        return nil
    }

    private static func partialRestoreSceneFixedStartOffsets(in state: Data, recordKeySHA256: String) -> [Int] {
        guard let arrays = try? SaveLegacyVariableArrays(state: state, at: 0) else { return [] }
        var result: [Int] = []
        for record in arrays.globals.records {
            guard let name = try? record.name.cp932Text(in: state),
                  Data(asciiLower(name).utf8).sha256Hex == recordKeySHA256,
                  case .objects(let objects) = record.values else { continue }
            for object in objects {
                let scene: SaveLegacyScenePair.Scene?
                switch object.payload {
                case .scene(let value): scene = value
                case .message(let value): scene = value.scene
                case .button(let value, _): scene = value.scene
                case .scrollBar(_, _, let scenes): scene = scenes.first
                default: scene = nil
                }
                guard let scene else { continue }
                let start = scene.fixedRecord.decodedOffset - record.fixedRecord.decodedOffset
                guard start >= 0 else { continue }
                result.append(start)
            }
        }
        return result
    }

    private static func partialRestoreRecordSegment(in state: Data, recordKeySHA256: String,
                                                    recordByteOffset: Int) -> String {
        guard let arrays = try? SaveLegacyVariableArrays(state: state, at: 0) else { return "record_unparsed" }
        typealias Segment = (start: Int, end: Int, label: String)
        for record in arrays.globals.records {
            guard let name = try? record.name.cp932Text(in: state),
                  Data(asciiLower(name).utf8).sha256Hex == recordKeySHA256,
                  case .objects(let objects) = record.values else { continue }
            let recordStart = record.fixedRecord.decodedOffset
            let absoluteOffset = recordStart + recordByteOffset
            var segments: [Segment] = []
            func add(_ start: Int, _ end: Int, _ label: String) {
                guard start >= recordStart, end > start else { return }
                segments.append((start, end, label))
            }
            func addString(_ reference: SaveReaderCursor.Reference, _ label: String) {
                add(reference.decodedOffset - 2, reference.decodedOffset + reference.length, label)
            }
            func addImageRecord(_ image: SaveLegacyScenePair.ImageRecord, _ label: String) {
                addString(image.name, label + ".name")
                add(image.payload.decodedOffset - 4, image.payload.decodedOffset + image.payload.length,
                    label + ".payload")
            }
            func addScene(_ scene: SaveLegacyScenePair.Scene, _ index: Int) {
                let prefix = "scene\(index)"
                add(scene.fixedRecord.decodedOffset, scene.fixedRecord.decodedOffset + 0x12a8,
                    prefix + ".fixed")
                for (slot, reference) in scene.names.enumerated() {
                    addString(reference, "\(prefix).name[\(slot)]")
                }
                for (slot, image) in scene.capturedImages.enumerated() {
                    if let image { addImageRecord(image, "\(prefix).captured_image[\(slot)]") }
                }
                for (slot, image) in scene.layerImages.enumerated() {
                    addImageRecord(image, "\(prefix).layer_image[\(slot)]")
                }
                for (group, names) in scene.layerNameGroups.enumerated() {
                    for (slot, reference) in names.enumerated() {
                        addString(reference, "\(prefix).layer_name_group[\(group)][\(slot)]")
                    }
                }
                add(scene.layerFlags.decodedOffset, scene.layerFlags.decodedOffset + scene.layerFlags.length,
                    prefix + ".layer_flags")
                for (slot, reference) in scene.transitionRecords.enumerated() {
                    add(reference.decodedOffset, reference.decodedOffset + reference.length,
                        "\(prefix).transition[\(slot)]")
                }
                addString(scene.transitionList, prefix + ".transition_list")
                for (slot, reference) in scene.listedTransitionRecords.enumerated() {
                    add(reference.decodedOffset, reference.decodedOffset + reference.length,
                        "\(prefix).listed_transition[\(slot)]")
                }
            }
            for (objectIndex, object) in objects.enumerated() {
                switch object.payload {
                case .scene(let scene): addScene(scene, objectIndex)
                case .message(let message): addScene(message.scene, objectIndex)
                case .button(let message, _): addScene(message.scene, objectIndex)
                case .scrollBar(_, _, let scenes):
                    for (sceneIndex, scene) in scenes.enumerated() {
                        addScene(scene, objectIndex * scenes.count + sceneIndex)
                    }
                default: break
                }
            }
            return segments.first(where: { absoluteOffset >= $0.start && absoluteOffset < $0.end })?.label
                ?? "record_payload_unmapped"
        }
        return "record_not_found"
    }

    private static func partialRestoreIssueCode(_ error: Error) -> String {
        guard case ResourceError.rejected(let issue) = error else { return "unexpected" }
        return issue.split(separator: ":", maxSplits: 1).first.map(String.init) ?? "rejected"
    }

    private static func partialRestoreIssueEvidence(_ error: Error) -> String {
        guard case ResourceError.rejected(let issue) = error else { return "code=unexpected" }
        guard issue.hasPrefix("legacy_v5_object_restore_failed:") else {
            return "code=\(issue.split(separator: ":", maxSplits: 1).first.map(String.init) ?? "rejected")"
        }
        return issue
    }


}
