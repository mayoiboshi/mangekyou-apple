import Foundation

extension ScriptMachine {
    // Ordinary slots start at one. Keep the chain within the first two verified
    // pages (0...7 and 8...15), and retain the original total slot byte budget.
    package static let localPublicationLimit = 15
    package static let localPublicationByteLimit = 8 * Title03LocalResearchCheckpoint.maximumBytes

    package mutating func bindLocalMenuPredecessor(_ previous: SaveSystemData, successorSHA256: String,
                                                   slots: [String: String], additionalOrigins: [String: SaveSystemData] = [:],
                                                   overwrittenOrigins: [String: SaveSystemData] = [:]) throws {
        guard nativeCommandProfile == .title03, executedSteps == 0, localMenuPredecessor == nil,
              researchLocalCheckpointSystemDataSHA256 != nil, !slots.isEmpty, slots.count <= 32,
              let saveDirectory, try saveDirectory.read("SystemData.dat", limit: SaveEnvelope.maxFileBytes).sha256Hex == successorSHA256 else {
            throw ResourceError.rejected("local_menu_publication_context_invalid")
        }
        guard additionalOrigins.keys.allSatisfy({ slots[$0] != nil }) else {
            throw ResourceError.rejected("local_publication_unbound_origin")
        }
        var decoded = slots.mapValues { _ in previous.summary.decodedSHA256 }
        var preceding = previous
        // Each publication introduces exactly one contiguous slot. Filename
        // ordering would put generation 10 before 2 and compare the wrong logs.
        guard additionalOrigins.isEmpty || (slots.count <= Self.localPublicationLimit &&
                additionalOrigins.count == slots.count - 1) else {
            throw ResourceError.rejected("local_resave_origin_count")
        }
        for offset in 0..<additionalOrigins.count {
            let name = "SaveData\(offset + 2).mklocal"
            guard let origin = additionalOrigins[name] else {
                throw ResourceError.rejected("local_publication_unbound_origin")
            }
            // Compare the actual imported key/value tables, including zero-valued
            // entries. Equal counts cannot detect lost keys or a position rollback.
            guard preceding.fileLog.values.allSatisfy({ key, value in origin.fileLog.values[key].map { $0 >= value } == true }),
                  preceding.labelLog.values.allSatisfy({ key, value in origin.labelLog.values[key].map { $0 >= value } == true }),
                  origin.fileLog.values.allSatisfy({ key, value in storage.fileLogValues[key].map { $0 >= value } == true }),
                  origin.labelLog.values.allSatisfy({ key, value in storage.lineLogValues[key].map { $0 >= value } == true }) else {
                throw ResourceError.rejected("local_resave_publication_log_regression")
            }
            decoded[name] = origin.summary.decodedSHA256
            preceding = origin
            FileHandle.standardError.write(Data(
                "local_resave_logs_verified=1 files=\(origin.fileLog.values.count) labels=\(origin.labelLog.values.count)\n".utf8))
        }
        for (name, origin) in overwrittenOrigins {
            guard slots[name] != nil,
                  previous.fileLog.values.allSatisfy({ key, value in origin.fileLog.values[key].map { $0 >= value } == true }),
                  previous.labelLog.values.allSatisfy({ key, value in origin.labelLog.values[key].map { $0 >= value } == true }),
                  origin.fileLog.values.allSatisfy({ key, value in storage.fileLogValues[key].map { $0 >= value } == true }),
                  origin.labelLog.values.allSatisfy({ key, value in storage.lineLogValues[key].map { $0 >= value } == true }) else {
                throw ResourceError.rejected("local_overwrite_origin_regression")
            }
            decoded[name] = origin.summary.decodedSHA256
        }
        localMenuPredecessor = (decoded, successorSHA256, slots)
    }

    package func permitsLocalOverwrite(_ name: String, priorSHA256: String) -> Bool {
        nativeCommandProfile == .title03 && localMenuPredecessor?.slots[name] == priorSHA256 &&
            storage.localResearchCheckpointMenuSlots.values.contains(where: { $0.fileName == name && $0.sha256 == priorSHA256 })
    }

    package func verifyLocalPublicationLogs(_ prior: SaveSystemData, after: SaveSystemData) throws {
        guard prior.fileLog.values.allSatisfy({ key, value in after.fileLog.values[key].map { $0 >= value } == true }),
              prior.labelLog.values.allSatisfy({ key, value in after.labelLog.values[key].map { $0 >= value } == true }) else {
            throw ResourceError.rejected("local_overwrite_log_regression")
        }
    }

    func acceptsLocalMenuIdentity(_ payload: Title03LocalResearchCheckpoint.Payload,
                                  file: String, digest: String) throws -> Bool {
        guard let link = localMenuPredecessor else {
            return payload.systemDataDecodedSHA256 == researchLocalCheckpointSystemDataSHA256
        }
        guard let saveDirectory, link.slots[file] == digest,
              payload.systemDataDecodedSHA256 == link.decoded[file], link.decoded[file] != nil else { return false }
        return try saveDirectory.read("SystemData.dat", limit: SaveEnvelope.maxFileBytes).sha256Hex == link.successor
    }

    package mutating func bindLocalQuickCheckpointIdentity(_ bytes: Data, originFile: String) throws {
        let file = "SelectSaveData.mklocal"
        guard nativeCommandProfile == .title03, var link = localMenuPredecessor,
              let saveDirectory, let origin = researchLocalCheckpointSystemDataSHA256,
              let sourceDigest = link.slots[originFile], link.decoded[originFile] != nil,
              link.slots[file] == nil, link.decoded[file] == nil,
              bytes.count <= Title03LocalResearchCheckpoint.maximumBytes,
              try saveDirectory.read("SystemData.dat", limit: SaveEnvelope.maxFileBytes).sha256Hex == link.successor
        else { throw ResourceError.rejected("local_quick_publication_origin_missing") }
        guard try saveDirectory.read(originFile, limit: Title03LocalResearchCheckpoint.maximumBytes).sha256Hex == sourceDigest else {
            throw ResourceError.rejected("local_quick_publication_source_changed")
        }
        let payload = try Title03LocalResearchCheckpoint.decode(bytes)
        guard payload.systemDataDecodedSHA256 == origin,
              payload.resumeLocation.sourceSHA256.range(of: #"^[a-f0-9]{64}$"#,
                options: .regularExpression) != nil else {
            throw ResourceError.rejected("local_quick_publication_identity_mismatch")
        }
        link.slots[file] = bytes.sha256Hex
        link.decoded[file] = origin
        localMenuPredecessor = link
    }

    // The pinned dialogue routine sets one actor entry after cfg.?cv.
    // No other change to the imported array is authorized by that assignment.
    mutating func observeLocalActorEnable(_ updated: ScriptStorage) {
        let key = Data("#configvoiceactor".utf8)
        guard let old = storage.system[key]?.elements, let new = updated.system[key]?.elements,
              old.count == 64, new.count == old.count else { return }
        let changed = old.indices.filter { old[$0] != new[$0] }
        guard changed.count == 1, let i = changed.first, old[i].integer == 0,
              new[i].integer == 1 else { return }
        observedLocalActorEnables.insert(i)
    }

    // Record actual assignments at the pinned route exits; never write a flag here.
    mutating func observeLocalClearFlag(_ updated: ScriptStorage, line: Int) {
        let name: String
        switch line {
        case 2248: name = "#a_clearflag"
        case 2340: name = "#d_clearflag"
        case 2433: name = "#h_clearflag"
        case 2488: name = "#r_clearflag"
        case 2249, 2341, 2434, 2489: name = "#spopenflag"
        default: return
        }
        let key = Data(name.utf8)
        guard let value = updated.system[key]?.elements, value.count == 1,
              value[0].integer == 1 else { return }
        observedLocalClearFlags.insert(key)
    }

    package func checkLocalProgress(_ imported: SaveSystemData, completedEnding: Bool = false,
                                    observedBGM: (before: Int32, after: Int32)? = nil) throws {
        guard imported.summary.decodedSHA256 == researchLocalCheckpointSystemDataSHA256,
              imported.fileLog.values.allSatisfy({ key, value in storage.fileLogValues[key].map { $0 >= value } == true }),
              imported.labelLog.values.allSatisfy({ key, value in storage.lineLogValues[key].map { $0 >= value } == true }) else {
            throw ResourceError.rejected("local_publication_log_regression")
        }
        let bindings = try imported.scalarBindings()
        let excluded = Set(["#runcount", "#newsavefilename", "#autosavefileindex"])
        for (key, binding) in bindings where !excluded.contains(String(decoding: key, as: UTF8.self)) {
            if key == Data("#bgmvolume".utf8), let change = observedBGM,
               binding.elements.count == 1, binding.elements[0].integer == change.before,
               let live = storage.system[key]?.elements, live.count == 1, live[0].integer == change.after {
                FileHandle.standardError.write(Data("local_bgm_assignment=1 before=\(change.before) after=\(change.after)\n".utf8))
                continue
            }
            if completedEnding, observedLocalClearFlags.contains(key), binding.elements.count == 1,
               binding.elements[0].integer == 0, let live = storage.system[key]?.elements,
               live.count == 1, live[0].integer == 1 {
                FileHandle.standardError.write(Data("local_clear_assignment=1 key=\(key.sha256Hex)\n".utf8))
                continue
            }
            if key == Data("#configvoiceactor".utf8), !observedLocalActorEnables.isEmpty,
               let live = storage.system[key]?.elements, live.count == 64, binding.elements.count == live.count,
               live.indices.allSatisfy({ i in
                   live[i] == binding.elements[i] || (observedLocalActorEnables.contains(i) &&
                       binding.elements[i].integer == 0 && live[i].integer == 1)
               }) {
                FileHandle.standardError.write(Data("local_actor_enables_observed=\(observedLocalActorEnables.count)\n".utf8))
                continue
            }
            guard storage.system[key]?.elements == binding.elements else {
                throw ResourceError.rejected("local_publication_scalar_changed:" + key.sha256Hex)
            }
        }
        FileHandle.standardError.write(Data(
            "local_progress_preserved=1 files=\(storage.fileLogValues.count) labels=\(storage.lineLogValues.count)\n".utf8))
    }

    // A newly published ordinary slot must match the current system. Validate
    // inherited slots against their own origins before attaching the destination
    // only after the real Quit task has finished and both files are rechecked.
    package mutating func beginLocalSaveShutdown(afterQuit task: ScriptMachine,
        directory: SafeDirectory, systemHeader: Data, expectedSHA256: String,
        imported: SaveSystemData, slotSHA256: String, destination: String, overwrittenSHA256: String? = nil) throws {
        let prior = storage.localResearchCheckpointMenuSlots.values
        var inventory: Set<String> = ["SystemData.dat", destination]
        let expectedNames = Set((0..<prior.count).map { "SaveData\($0 + 1).mklocal" })
        let overwriteValid = overwrittenSHA256.map { permitsLocalOverwrite(destination, priorSHA256: $0) } ?? false
        guard (overwriteValid || (overwrittenSHA256 == nil && prior.count < Self.localPublicationLimit &&
                    destination == "SaveData\(prior.count + 1).mklocal")),
              Set(prior.map(\.fileName)) == expectedNames,
              prior.isEmpty || (localMenuPredecessor?.successor == expectedSHA256 &&
                  localMenuPredecessor?.slots.count == prior.count) else {
            throw ResourceError.rejected("local_save_shutdown_inventory")
        }
        for slot in prior {
            let old = try directory.read(slot.fileName, limit: Title03LocalResearchCheckpoint.maximumBytes)
            if overwriteValid && slot.fileName == destination {
                guard old.sha256Hex == slotSHA256 else { throw ResourceError.rejected("local_overwrite_new_slot_changed") }
                continue
            }
            guard old.sha256Hex == slot.sha256 else { throw ResourceError.rejected("local_save_prior_changed") }
            try validateTitle03LocalResearchCheckpointMenuPayload(old, for: slot)
            inventory.insert(slot.fileName)
        }
        guard nativeCommandProfile == .title03, task.titleQuitShutdownRequested,
              systemTaskEntryLabel.map(asciiLower) == "@@!quit", systemDataSaveTarget == nil,
              saveSources.isEmpty, activeLegacyV5DonorSourceName == nil,
              saveHeaderTemplate?.count == 32, systemHeader.count == 32,
              saveDirectory?.root == directory.root,
              imported.summary.decodedSHA256 == researchLocalCheckpointSystemDataSHA256,
              try Set(directory.entries().map(\.name)) == inventory else {
            throw ResourceError.rejected("local_save_shutdown_outside_profile")
        }
        let original = try directory.read("SystemData.dat", limit: SaveEnvelope.maxFileBytes)
        let bytes = try directory.read(destination, limit: Title03LocalResearchCheckpoint.maximumBytes)
        guard original.sha256Hex == expectedSHA256, bytes.sha256Hex == slotSHA256,
              try SaveSystemData(data: original, headerTemplate: systemHeader).summary.decodedSHA256 ==
                imported.summary.decodedSHA256,
              try Title03LocalResearchCheckpoint.decode(bytes).systemDataDecodedSHA256 == imported.summary.decodedSHA256
        else { throw ResourceError.rejected("local_save_shutdown_identity_mismatch") }
        var closing = self
        closing.systemDataSaveTarget = .init(name: "SystemData.dat", headerTemplate: systemHeader, sha256: expectedSHA256)
        try closing.beginCleanShutdown(afterQuit: task)
        self = closing
    }

    package func verifyEndingLogs(_ prior: SaveSystemData, after: SaveSystemData) throws {
        guard prior.fileLog.values.allSatisfy({ key, value in after.fileLog.values[key].map { $0 >= value } == true }),
              prior.labelLog.values.allSatisfy({ key, value in after.labelLog.values[key].map { $0 >= value } == true }),
              try after.scalarBindings()[Data("#spopenflag".utf8)]?.elements.first?.integer == 1 else {
            throw ResourceError.rejected("local_ending_progress_not_preserved")
        }
    }

    package mutating func beginLocalSettingsShutdown(afterQuit task: ScriptMachine,
        directory: SafeDirectory, slotHeader: Data, systemHeader: Data,
        expectedSHA256: String, imported: SaveSystemData) throws {
        guard nativeCommandProfile == .title03, task.titleQuitShutdownRequested,
              systemTaskEntryLabel.map(asciiLower) == "@@!quit", systemDataSaveTarget == nil,
              saveSources.isEmpty, activeLegacyV5DonorSourceName == nil,
              slotHeader.count == 32, systemHeader.count == 32,
              imported.summary.decodedSHA256 == researchLocalCheckpointSystemDataSHA256,
              let link = localMenuPredecessor, link.successor == expectedSHA256,
              !storage.localResearchCheckpointMenuSlots.isEmpty,
              try !directory.entries().contains(where: { $0.name.lowercased().hasSuffix(".svd") }) else {
            throw ResourceError.rejected("local_settings_shutdown_outside_profile")
        }
        let original = try directory.read("SystemData.dat", limit: SaveEnvelope.maxFileBytes)
        guard original.sha256Hex == expectedSHA256,
              try SaveSystemData(data: original, headerTemplate: systemHeader).summary.decodedSHA256 ==
                imported.summary.decodedSHA256 else {
            throw ResourceError.rejected("local_settings_system_changed")
        }
        for (file, sha) in link.slots {
            guard try directory.read(file, limit: Title03LocalResearchCheckpoint.maximumBytes).sha256Hex == sha else {
                throw ResourceError.rejected("local_settings_prior_slot_changed")
            }
        }
        var closing = self
        closing.saveDirectory = directory
        closing.saveHeaderTemplate = slotHeader
        closing.systemDataSaveTarget = .init(name: "SystemData.dat", headerTemplate: systemHeader, sha256: expectedSHA256)
        try closing.beginCleanShutdown(afterQuit: task)
        self = closing
    }

    // Only the confirmed Quit task can attach a host-provided system write target.
    // The checkpoint itself supplies neither a directory nor write permissions.
    package mutating func beginLocalEndingShutdown(afterQuit task: ScriptMachine,
        directory: SafeDirectory, slotHeader: Data, systemHeader: Data,
        expectedSHA256: String, imported: SaveSystemData) throws {
        guard nativeCommandProfile == .title03, task.titleQuitShutdownRequested,
              systemTaskEntryLabel.map(asciiLower) == "@@!quit", systemDataSaveTarget == nil,
              saveSources.isEmpty, slotHeader.count == 32, systemHeader.count == 32,
              imported.summary.decodedSHA256 == researchLocalCheckpointSystemDataSHA256,
              !storage.localResearchCheckpointMenuSlots.isEmpty,
              try !directory.entries().contains(where: { $0.name.lowercased().hasSuffix(".svd") }) else {
            throw ResourceError.rejected("local_ending_shutdown_outside_profile")
        }
        let original = try directory.read("SystemData.dat", limit: SaveEnvelope.maxFileBytes)
        guard original.sha256Hex == expectedSHA256,
              try SaveSystemData(data: original, headerTemplate: systemHeader).summary.decodedSHA256 ==
                imported.summary.decodedSHA256 else {
            throw ResourceError.rejected("local_ending_system_changed")
        }
        if let link = localMenuPredecessor {
            guard link.successor == expectedSHA256 else {
                throw ResourceError.rejected("local_ending_chain_mismatch")
            }
            for (file, digest) in link.slots {
                guard try directory.read(file, limit: Title03LocalResearchCheckpoint.maximumBytes).sha256Hex == digest else {
                    throw ResourceError.rejected("local_ending_prior_slot_changed")
                }
            }
        }
        var closing = self
        closing.saveDirectory = directory
        closing.saveHeaderTemplate = slotHeader
        closing.systemDataSaveTarget = .init(name: "SystemData.dat", headerTemplate: systemHeader, sha256: expectedSHA256)
        try closing.beginCleanShutdown(afterQuit: task)
        self = closing
    }

    package func validateTitle03LocalResearchCheckpointMenuPayload(
        _ data: Data, for slot: Title03LocalResearchCheckpointMenuSlot
    ) throws {
        let payload = try Title03LocalResearchCheckpoint.decode(data)
        guard try acceptsLocalMenuIdentity(payload, file: slot.fileName, digest: data.sha256Hex),
              payload.resumeLocation.scriptLocation == slot.resumeLocation else {
            throw ResourceError.rejected("local_checkpoint_menu_payload_identity_mismatch")
        }
    }

    package func title03LocalCheckpointPreviewSources(referencedBy names: Set<String>) -> [String: Data] {
        storage.localRestoreTextObjectPreviewSources.filter { names.contains($0.key) }
    }

    package mutating func consumeLocalCheckpointStreamSeek(channel: UInt64,
                                                            expectedSeconds: Double) throws {
        guard Self.streamSaveChannelIndex(channel) != nil,
              var sound = storage.soundChannels[channel], sound.playing,
              sound.resource != nil, sound.seekRequest == nil,
              sound.seekSecondsRequest == expectedSeconds else {
            throw ResourceError.rejected("local_checkpoint_stream_seek_identity_mismatch")
        }
        sound.seekSecondsRequest = nil
        storage.soundChannels[channel] = sound
    }

    package mutating func restoreTitle03LocalResearchCheckpoint(_ data: Data, menuDestination: String? = nil,
                                                                overwriteSHA256: String? = nil) throws -> String {
        let payload = try Title03LocalResearchCheckpoint.decode(data)
        let imageLoaderCandidate = imageLoader
        let imageMotionNameResolver = imageMotionNames
        let uniformABMPCanvasValidator = hasVerifiedUniformABMPCanvas
        if localMenuPredecessor != nil {
            let digest = data.sha256Hex
            guard let slot = storage.localResearchCheckpointMenuSlots.values.first(where: { $0.sha256 == digest }),
                  try acceptsLocalMenuIdentity(payload, file: slot.fileName, digest: digest) else {
                throw ResourceError.rejected("local_menu_restore_publication_mismatch")
            }
        } else if payload.systemDataDecodedSHA256 != researchLocalCheckpointSystemDataSHA256 {
            throw ResourceError.rejected("title03_local_checkpoint_runtime_input_mismatch")
        }
        guard payload.tGeneratorSeed == researchTGeneratorSeed,
              payload.directSoundCount == Int(storage.directSoundChannelCount),
              let repository = repositoryForPreparation, let imageLoaderCandidate else {
            throw ResourceError.rejected("title03_local_checkpoint_runtime_input_mismatch")
        }

        let threadReaderState = payload.thread + payload.reader
        let decodedThread = try SaveLegacyThread(state: threadReaderState)
        guard decodedThread.nextDecodedOffset == payload.thread.count else {
            throw ResourceError.rejected("title03_local_checkpoint_thread_boundary")
        }
        let decodedReader = try SaveLegacyReader(state: threadReaderState,
            decodedOffset: decodedThread.nextDecodedOffset)
        guard decodedReader.nextDecodedOffset == threadReaderState.count,
              payload.indexedState.starts(with: threadReaderState) else {
            throw ResourceError.rejected("title03_local_checkpoint_reader_boundary")
        }
        var resumeRepository = repository
        let resumed = try SaveLegacyThreadReaderRestoreContext(
            state: threadReaderState, thread: decodedThread, reader: decodedReader)
            .resolveResumePosition(repository: &resumeRepository)
        let savedLocation = payload.resumeLocation
        guard resumed.location.sourceFile == savedLocation.sourceFile,
              resumed.location.sourceSHA256 == savedLocation.sourceSHA256,
              resumed.location.byteOffset == savedLocation.byteOffset,
              resumed.location.byteLength == savedLocation.byteLength,
              resumed.location.rangeSHA256 == savedLocation.rangeSHA256,
              resumed.location.lineNumber == savedLocation.lineNumber else {
            throw ResourceError.rejected("title03_local_checkpoint_resume_identity_mismatch")
        }

        let variableOffset = threadReaderState.count
        let variables = try SaveLegacyVariableArrays(state: payload.indexedState, at: variableOffset)
        guard variables.nextDecodedOffset == payload.indexedState.count,
              variables.indexedGroups.count == decodedThread.routines.count,
              variables.indexedGroups.count == resumed.frames.count else {
            throw ResourceError.rejected("title03_local_checkpoint_variable_boundary")
        }

        var aliasEvidence: [Data: LegacySingletonAliasArrayRestoreEvidence] = [:]
        for item in payload.aliasArrayEvidence {
            try Self.validateLocalAliasArrayEvidence(item, repository: &resumeRepository)
            aliasEvidence[item.key] = .init(declarationLocation: item.declaration.scriptLocation,
                                             liveReferences: item.references)
        }

        let imageResolver: SaveLegacyVariableArrays.ImageResolver = { path in
            let logical = try resumeRepository.catalog.resourcePath(path,
                currentSourceFile: resumed.location.sourceFile)
            let (reference, bytes) = try resumeRepository.readResource(logical)
            let location = reference.wholeFileLocation(byteLength: bytes.count)
            let isABMP = bytes.starts(with: Data("abmp12".utf8))
            let isTheora = (try? ScriptMovieHeader.theoraDimensions(bytes)) != nil
            let movieDuration: Int32?
            if isTheora {
                guard logical.lowercased().hasSuffix(".ogv"),
                      let duration = try? ScriptMovieHeader.standaloneTheoraDuration(bytes) else {
                    throw ResourceError.rejected("legacy_image_theora_timing_outside_profile")
                }
                movieDuration = duration
            } else {
                movieDuration = nil
            }
            let format = InventoryScanner.signature(Data(bytes.prefix(16)))
            guard isABMP || isTheora || ["PNG", "JPEG", "BMP", "DPNG", "ARGB"].contains(format) else {
                throw ResourceError.rejected("legacy_image_resource_unrestored")
            }
            let (width, height, members) = try imageLoaderCandidate(bytes)
            let motionOnly = isABMP && width == 0 && height == 0 && members == 0 &&
                (reference.sourceSHA256 == "674a784f25fbc9a302d04a99aa4c39f9590ce80c0f38f3d72edd36613592d3e6" ||
                 imageMotionNameResolver?(location)?.isEmpty == false)
            guard motionOnly || ((1...8192).contains(width) && (1...8192).contains(height)) else {
                throw ResourceError.rejected("image_object_dimensions")
            }
            var image = ScriptStorage.ImageObject()
            image.resource = location
            image.resourceName = reference.logicalPath
            image.legacySerializedResourceName = path.isEmpty ? nil : path
            image.resourceLoadLocation = resumed.location
            image.hasExtendedContainerMetadata = isABMP
            image.isTheoraResource = isTheora
            image.standaloneVideoDuration = movieDuration
            image.uniformABMPCanvasSHA256 = isABMP && uniformABMPCanvasValidator?(location) == true
                ? location.sourceSHA256 : nil
            image.width = motionOnly ? nil : width
            image.height = motionOnly ? nil : height
            image.memberCount = members
            return image
        }
        let resolveButtonSound: SaveLegacyVariableArrays.SoundResolver = { path in
            let logical = try resumeRepository.catalog.resourcePath(path,
                currentSourceFile: resumed.location.sourceFile)
            let (reference, bytes) = try resumeRepository.readResource(logical)
            guard bytes.count >= 12, bytes.prefix(4) == Data("RIFF".utf8),
                  bytes[8..<12] == Data("WAVE".utf8) else {
                throw ResourceError.rejected("legacy_direct_audio_requires_wave")
            }
            return (reference.wholeFileLocation(byteLength: bytes.count), reference.logicalPath)
        }

        var restored = try variables.stageStorage(in: payload.indexedState,
            routines: decodedThread.routines, frames: resumed.frames,
            resolveImage: imageResolver, resolveButtonSound: resolveButtonSound,
            legacyStreamCount: payload.streamSoundCount,
            inferGlobalObjectArrayShapeFromOwnerIdentity: true,
            singletonGlobalAliasArrayEvidence: aliasEvidence,
            buttonSoundSourceContext: resumed.location.sourceFile,
            captureLocalCheckpointTextPreviews: true)
        // stageStorage uses this evidence to restore singleton alias-array
        // shape, but does not retain the declaration provenance needed by a
        // later checkpoint generation. Reattach only the already validated
        // declaration locations so a second save can preserve the same shape.
        for item in payload.aliasArrayEvidence {
            restored.legacySingletonGlobalObjectAliasArrayDeclarations[item.key] =
                item.declaration.scriptLocation
        }
        for handle in restored.images.keys {
            if let saved = try restored.dormantPortrait(handle) {
                guard let bytes = restored.savedTextureData[saved.texture],
                      bytes.sha256Hex == saved.texture.sourceSHA256 else {
                    throw ResourceError.rejected("local_portrait_texture_identity")
                }
                FileHandle.standardError.write(Data("local_portrait_restored=1 source=\(saved.source.sourceSHA256) descriptor=\(Data(saved.descriptor.utf8).sha256Hex) slot=\(saved.slot) jpeg=\(bytes.sha256Hex)\n".utf8))
            }
        }
        try decodedReader.restoreRuntimeConfiguration(in: threadReaderState, storage: &restored)
        restored.system = storage.system
        restored.configuration = storage.configuration
        // Configuration belongs to the host session and survives a local story restore.
        restored.copyConfigurationValues(from: storage)
        restored.fileLogValues = storage.fileLogValues
        if allowImageFileLogCandidate || allowAudioFileLogCandidate {
            // Legacy local checkpoints kept Imo_Setting, but no FileLog path table.
            // Reapply only the pinned Avg_Create_FileLog operation (avgsystem.s:72-85).
            // Existing log values and lock state come from the imported host session.
            guard let registration = storage.legacyFileLogRegistration,
                  restored.registeredFileLogPaths.isEmpty,
                  try restored.read("Avg_InitFlag").integer != nil,
                  case .object(let setting) = try restored.read("Imo_Setting"),
                  let raw = try restored.tables[setting]?.value(for: "FileLog"),
                  Data(raw.utf8).sha256Hex == "95db1de215405ddd388f74499ca5bbf7a6012a572f457f89edfb07b4690e8464",
                  try resumeRepository.directory.read("data7.pack/avg/avgsystem.s", limit: 1024 * 1024).sha256Hex ==
                    "fc51368bbc8b46cab1adf93ddb128e373b5f5eb5f556de3f2bc8c9fb37b7e411" else {
                throw ResourceError.rejected("local_checkpoint_file_log_profile_unverified")
            }
            // A second local load may already contain the exact paths installed
            // by this pinned operation. Rebuild once and verify the live slots.
            let initiallyEmpty = registration.slots.allSatisfy { $0.isEmpty }
            restored.legacyFileLogPathSlots = Array(repeating: "", count: SaveLegacyEngineState.FileLogRegistration.slotCount)
            restored.fileLogLocked = registration.locked
            for path in ScriptStringList.splitUnquoted(raw, separator: ",") {
                try restored.addFileLogPath(path)
            }
            guard initiallyEmpty || registration.slots == restored.legacyFileLogPathSlots else {
                throw ResourceError.rejected("local_checkpoint_file_log_registration_changed")
            }
            FileHandle.standardError.write(Data(
                "local_file_log_registration=inferred paths=\(restored.registeredFileLogPaths.count) locked=\(registration.locked) entries=\(restored.fileLogValues.count) reused=\(!initiallyEmpty)\n".utf8))
        }
        restored.lineLogValues = storage.lineLogValues
        restored.importedLabelHistory = storage.importedLabelHistory
        if let dialogueLogEntries = payload.dialogueLogEntries,
           let dialogueLogBytes = payload.dialogueLogBytes {
            for entry in dialogueLogEntries {
                try Self.validateLocalDialogueLogSource(entry.location.scriptLocation,
                    repository: &resumeRepository)
            }
            restored.dialogueLogEntries = dialogueLogEntries.map(\.storageEntry)
            restored.dialogueLogBytes = dialogueLogBytes
        }
        restored.sessionSaveNames = storage.sessionSaveNames
        restored.sessionSaveMetadata = storage.sessionSaveMetadata
        restored.sessionSaveThumbnails = storage.sessionSaveThumbnails
        restored.localResearchCheckpointMenuSlots = storage.localResearchCheckpointMenuSlots
        restored.systemNameSlots = storage.systemNameSlots
        if let locks = payload.systemLocks {
            restored.systemLockMask = locks.standard
            restored.systemCustomLockMask = locks.custom
        }
        restored.systemKeyEnabled = storage.systemKeyEnabled
        restored.systemKeyBindings = storage.systemKeyBindings
        restored.title03SystemKeyOrder = storage.title03SystemKeyOrder
        restored.directSoundChannelCount = Int32(payload.directSoundCount)
        restored.nativeTGeneratorRandomTable = storage.nativeTGeneratorRandomTable
        restored.unknownStreamFieldsOnRestore = payload.streamBank == nil

        guard let directBank = payload.directBank else {
            throw ResourceError.rejected("title03_local_checkpoint_direct_audio_bank_missing")
        }
        let parsedStreamCount = payload.streamBank == nil ? 0 : payload.streamSoundCount
        let audioState = directBank + (payload.streamBank ?? Data())
        let audioBanks = try SaveLegacyAudioBank(state: audioState, offset: 0,
            directCount: payload.directSoundCount, streamCount: parsedStreamCount)
        guard audioBanks.nextDecodedOffset == audioState.count else {
            throw ResourceError.rejected("title03_local_checkpoint_audio_boundary")
        }
        let directAudio = Self.stageLegacyDirectAudioChannels(from: audioBanks, state: audioState,
            into: &restored, resolveResource: { path in
                let logical = try resumeRepository.catalog.resourcePath(path,
                    currentSourceFile: resumed.location.sourceFile)
                let (reference, bytes) = try resumeRepository.readResource(logical)
                guard bytes.count >= 12, bytes.prefix(4) == Data("RIFF".utf8),
                      bytes[8..<12] == Data("WAVE".utf8) else {
                    throw ResourceError.rejected("legacy_direct_audio_requires_wave")
                }
                return (reference.wholeFileLocation(byteLength: bytes.count), reference.logicalPath)
            })
        guard directAudio.status == .inferred else {
            throw ResourceError.rejected("title03_local_checkpoint_direct_audio_unsupported")
        }
        if payload.streamBank != nil {
            try audioBanks.stageStreamChannels(in: audioState, storage: &restored, resolve: { path in
                let logical = try resumeRepository.catalog.resourcePath(path,
                    currentSourceFile: resumed.location.sourceFile)
                let (reference, bytes) = try resumeRepository.readResource(logical)
                let format = InventoryScanner.signature(Data(bytes.prefix(16)))
                guard format == "Ogg" || format == "WAV" else {
                    throw ResourceError.rejected("legacy_stream_audio_resource_unsupported")
                }
                return reference.wholeFileLocation(byteLength: bytes.count)
            })
            restored.unknownStreamFieldsOnRestore = false
        }
        if let identities = payload.streamPlaybackIdentities {
            let restoredIndices = Set(restored.soundChannels.compactMap { handle, sound in
                ScriptStorage.isStreamHandle(handle) && sound.playing
                    ? ScriptStorage.streamChannelIndex(handle) : nil
            })
            guard restoredIndices == Set(identities.map(\.index)) else {
                throw ResourceError.rejected("title03_local_checkpoint_stream_identity_set_mismatch")
            }
            for identity in identities {
                guard case .object(let handle) = try restored.readIndexed("snd", identity.index),
                      var sound = restored.soundChannels[handle], sound.playing,
                      sound.resource?.sourceSHA256 == identity.sourceSHA256 else {
                    throw ResourceError.rejected("title03_local_checkpoint_stream_identity_mismatch")
                }
                sound.playbackStartStep = identity.playbackStartStep
                restored.soundChannels[handle] = sound
            }
        } else if payload.streamBank != nil {
            // Older version-1 local envelopes did not retain this host identity.
            restored.unknownStreamFieldsOnRestore = true
        }
        if let cameraState = payload.cameraState {
            if let location = cameraState.placementRequest?.location {
                try Self.validateLocalDialogueLogSource(location.scriptLocation, repository: &resumeRepository)
            }
            try cameraState.restore(into: &restored)
        }

        guard var resumedMachine = try Self.makeSavedExecutionMachine(
            program: resumed.program, index: resumed.index, storage: restored,
            repository: resumeRepository, wait: resumed.remainingWait,
            clickInitial: resumed.clickInitial, stopLabel: resumed.stopLabel,
            maximumSteps: maximumSteps, maximumFrames: maximumFrames,
            retainFullTrace: retainFullTrace, imageLoader: imageLoaderCandidate,
            imageMemberLookup: imageMemberLookup, imageExtendedValues: imageExtendedValues,
            imageMotionNames: imageMotionNames, imageLayerFlags: imageLayerFlags,
            imageLayerClockAdvance: imageLayerClockAdvance,
            saveTextureJPEGEncoder: saveTextureJPEGEncoder) else {
            throw ResourceError.rejected("title03_local_checkpoint_machine_unavailable")
        }
        if menuDestination == nil,
           let quick = storage.localResearchCheckpointMenuSlots[Data("selectsavedata.svd".utf8)],
           quick.fileName == "SelectSaveData.mklocal" {
            guard let saveDirectory, systemDataSaveTarget == nil, saveSources.isEmpty,
                  activeLegacyV5DonorSourceName == nil,
                  try saveDirectory.read(quick.fileName, limit: Title03LocalResearchCheckpoint.maximumBytes).sha256Hex == quick.sha256,
                  try !saveDirectory.entries().contains(where: { asciiLower($0.name).hasSuffix(".svd") })
            else { throw ResourceError.rejected("local_quick_restore_not_isolated") }
            resumedMachine.saveDirectory = saveDirectory
        }
        if let menuDestination {
            // Retain only the host's isolated destination and validated V5 header.
            // Never import a donor or SystemData writeback target from a checkpoint.
            let overwriteAllowed: Bool
            if let overwriteSHA256, let saveDirectory {
                let actual = try saveDirectory.read(menuDestination, limit: Title03LocalResearchCheckpoint.maximumBytes).sha256Hex
                overwriteAllowed = permitsLocalOverwrite(menuDestination, priorSHA256: overwriteSHA256) && actual == overwriteSHA256
            } else { overwriteAllowed = false }
            guard let saveDirectory, saveHeaderTemplate?.count == 32,
                  systemDataSaveTarget == nil, saveSources.isEmpty,
                  storage.localResearchCheckpointMenuSlots.values.filter({ $0.sha256 == data.sha256Hex }).count == 1,
                  overwriteSHA256 == nil || overwriteAllowed,
                  try !saveDirectory.entries().contains(where: {
                      $0.name.lowercased().hasSuffix(".svd") || (!overwriteAllowed && asciiLower($0.name) == asciiLower(menuDestination))
                  }) else {
                throw ResourceError.rejected("local_menu_resave_destination_not_isolated")
            }
            resumedMachine.saveDirectory = saveDirectory
            resumedMachine.saveHeaderTemplate = saveHeaderTemplate
            resumedMachine.saveImageFilterValidator = saveImageFilterValidator
        }
        resumedMachine.nativeCommandProfile = nativeCommandProfile
        // The host supplied this bounded setting; the saved audio bank does not own it.
        resumedMachine.directSoundLockMilliseconds = directSoundLockMilliseconds
        resumedMachine.observedReadDialogueKeys = observedReadDialogueKeys
        resumedMachine.allowLiveSoundPositionQuery = allowLiveSoundPositionQuery
        resumedMachine.allowLiveSoundSwapHandoff = allowLiveSoundSwapHandoff
        resumedMachine.allowActiveSceneImageBindingCapture = allowActiveSceneImageBindingCapture
        resumedMachine.allowLabelHistoryCandidate = allowLabelHistoryCandidate
        resumedMachine.allowLabelProgressCandidate = allowLabelProgressCandidate
        resumedMachine.allowImageFileLogCandidate = allowImageFileLogCandidate
        resumedMachine.allowAudioFileLogCandidate = allowAudioFileLogCandidate
        resumedMachine.listNameLocale = listNameLocale
        resumedMachine.captureSourceVisits = captureSourceVisits
        resumedMachine.captureTitle03Effects = captureTitle03Effects
        resumedMachine.inspectCameraStateLifecycle = inspectCameraStateLifecycle
        resumedMachine.includeResearchSceneObjectInventory = includeResearchSceneObjectInventory
        resumedMachine.researchTGeneratorSeed = researchTGeneratorSeed
        resumedMachine.localMenuPredecessor = localMenuPredecessor
        resumedMachine.researchLocalCheckpointSystemDataSHA256 = researchLocalCheckpointSystemDataSHA256
        resumedMachine.captureTitle03LocalResearchCheckpoint = captureTitle03LocalResearchCheckpoint
        // A local checkpoint resumes the story after the title registered its
        // own keys. Recreate the story bindings through the pinned initializer.
        if nativeCommandProfile == .title03,
           !resumedMachine.storage.systemKeyBindings.values.contains(where: { asciiLower($0.name) == "log" }),
           (try? resumedMachine.storage.read("Avg_InitFlag").integer) == 1 {
            let keys = try resumeRepository.load("avg/avgsystem_custom.s")
            guard keys.document.source.sha256 == "845b4cfdadcc9b8ad9979f5759f7800286e0b6a747a919f1b57a63b75b729e29" else {
                throw ResourceError.rejected("local_story_keys_source_changed")
            }
            let destination = try keys.label("@@!Avg_OnKeySet")
            guard keys.ancestors[destination].isEmpty, resumedMachine.storage.frames.count < maximumFrames else {
                throw ResourceError.rejected("local_story_keys_boundary")
            }
            var probe = resumedMachine
            let caller = probe.program, index = probe.pc, depth = probe.storage.frames.count
            probe.repository = resumeRepository
            probe.storage.frames.append(.init(returnIndex: index, returnProgram: caller, entryLabel: "@@!Avg_OnKeySet",
                parameterCount: 0, integerParameters: Array(repeating: 0, count: 16),
                stringParameters: Array(repeating: "", count: 16)))
            probe.transferControl(to: keys, at: destination)
            probe.phase = .ready
            for _ in 0..<2048 where probe.phase == .ready && probe.storage.frames.count > depth {
                if Task.isCancelled { throw ResourceError.rejected("machine_cancelled") }
                probe.step()
            }
            guard probe.phase == .ready, probe.pc == index, probe.storage.frames.count == depth,
                  probe.program.document.source.sha256 == caller.document.source.sha256,
                  probe.storage.systemKeyBindings.values.contains(where: { asciiLower($0.name) == "log" && $0.target.map(asciiLower) == "@@!log" }) else {
                throw ResourceError.rejected("local_story_keys_initialization_failed")
            }
            resumedMachine.repository = probe.repository
            resumedMachine.storage.systemKeyEnabled = probe.storage.systemKeyEnabled
            resumedMachine.storage.systemKeyBindings = probe.storage.systemKeyBindings
            resumedMachine.storage.title03SystemKeyOrder = probe.storage.title03SystemKeyOrder
            resumedMachine.storage.mouseGestureMode = probe.storage.mouseGestureMode
            resumedMachine.storage.swipeSettings = probe.storage.swipeSettings
            FileHandle.standardError.write(Data("local_story_keys_restored=inferred source=845b4cfdadcc9b8ad9979f5759f7800286e0b6a747a919f1b57a63b75b729e29\n".utf8))
        }
        self = resumedMachine
        var unsupportedSections = payload.unsupportedSections
        if payload.cameraState == nil { unsupportedSections.append("camera_runtime_state") }
        if payload.dialogueLogEntries == nil || payload.dialogueLogBytes == nil {
            unsupportedSections.append("dialogue_log_history")
        }
        if payload.streamBank != nil && payload.streamPlaybackIdentities == nil {
            unsupportedSections.append("stream_playback_step_identity")
        }
        let missing = unsupportedSections.joined(separator: ",")
        return "status=inferred:location=\(resumed.location.sourceFile):\(resumed.location.lineNumber):" +
            "unsupported_sections=\(missing.isEmpty ? "none" : missing)"
    }

    private static func validateLocalDialogueLogSource(_ location: ScriptLocation,
                                                       repository: inout ScriptRepository) throws {
        guard let reference = repository.catalog.reference(forPhysical: location.sourceFile),
              reference.sourceSHA256 == location.sourceSHA256 else {
            throw ResourceError.rejected("title03_local_dialogue_source_mismatch")
        }
        let (loadedReference, data) = try repository.readResource(reference.logicalPath)
        guard loadedReference.sourceFile == location.sourceFile,
              loadedReference.sourceSHA256 == location.sourceSHA256,
              location.byteOffset >= 0, location.byteLength > 0,
              location.byteOffset <= data.count,
              location.byteLength <= data.count - location.byteOffset,
              Data(data[location.byteOffset..<(location.byteOffset + location.byteLength)]).sha256Hex ==
                location.rangeSHA256 else {
            throw ResourceError.rejected("title03_local_dialogue_range_mismatch")
        }
    }

    private static func validateLocalAliasArrayEvidence(_ evidence: Title03LocalResearchCheckpoint.AliasArrayEvidence,
                                                        repository: inout ScriptRepository) throws {
        let location = evidence.declaration.scriptLocation
        guard let reference = repository.catalog.reference(forPhysical: location.sourceFile),
              reference.sourceSHA256 == location.sourceSHA256 else {
            throw ResourceError.rejected("title03_local_alias_declaration_source_mismatch")
        }
        let (loadedReference, data) = try repository.readResource(reference.logicalPath)
        guard loadedReference.sourceFile == location.sourceFile,
              loadedReference.sourceSHA256 == location.sourceSHA256,
              location.byteOffset <= data.count,
              location.byteLength <= data.count - location.byteOffset,
              Data(data[location.byteOffset..<(location.byteOffset + location.byteLength)]).sha256Hex == location.rangeSHA256 else {
            throw ResourceError.rejected("title03_local_alias_declaration_range_mismatch")
        }
        let document = try ScriptDocument(data: data, relativePath: location.sourceFile)
        guard let record = document.records.first(where: { $0.location == location }),
              record.command.map(asciiLower) == "gvar",
              asciiLower(try record.field(0)) == "obj" else {
            throw ResourceError.rejected("title03_local_alias_declaration_command_mismatch")
        }
        let matchingArrayDeclaration = try record.fields.indices.dropFirst().contains { index in
            guard case .indexed(let name, _) = try ScriptExpression.parse(record.field(index)) else { return false }
            return Data(asciiLower(name).utf8) == evidence.key
        }
        guard matchingArrayDeclaration else {
            throw ResourceError.rejected("title03_local_alias_declaration_name_mismatch")
        }
    }
}
