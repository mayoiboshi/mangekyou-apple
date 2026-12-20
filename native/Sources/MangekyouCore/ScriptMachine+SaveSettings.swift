import Foundation

extension ScriptMachine {
    public func value(named name: String) throws -> ScriptValue { try storage.read(name) }

    /// Explicit research import; automatic label-history tracking remains unsupported.
    package mutating func stageSystemDataScalars(_ source: SaveSystemData) throws -> Int {
        guard executedSteps == 0, phase == .ready, storage.system.isEmpty else {
            throw ResourceError.rejected("system_data_requires_fresh_session")
        }
        let bindings = try source.scalarBindings()
        var candidate = storage
        candidate.system = bindings
        candidate.fileLogValues = source.fileLog.values
        if nativeCommandProfile == .title03,
           program.document.source.relativePath == "data0.pack/startup.s",
           candidate.frames[0].entryLabel == nil {
            // Fresh GameThread initialization calls 0x53f64c at 0x54ebcc
            // to reset runtime state, including the file-log registration at +0x5f0.
            candidate.resetFileLogRegistration(legacySlots: true)
        }
        candidate.lineLogValues = source.labelLog.values
        candidate.importedLabelHistory = true
        try candidate.validate()
        storage = candidate
        return bindings.count
    }

    package mutating func configureSystemDataSave(name: String, headerTemplate: Data, expectedSHA256: String?) throws {
        guard executedSteps == 0, phase == .ready,
              try SafeDirectory.components(name).count == 1,
              headerTemplate.count == 44 || (headerTemplate.count == 32 &&
                  storage.configuration?.summary?.source.sourceSHA256 == ScriptTable.thirdTitleConfigurationSHA256) else {
            throw ResourceError.rejected("system_data_save_configuration_invalid")
        }
        if expectedSHA256 == nil, headerTemplate.count == 32, nativeCommandProfile == .title03,
           program.document.source.relativePath == "data0.pack/startup.s",
           storage.frames[0].entryLabel == nil, !storage.importedLabelHistory {
            // 0x54ebcc -> 0x53f64c initializes the registration even without an imported system file.
            storage.resetFileLogRegistration(legacySlots: true)
        }
        systemDataSaveTarget = .init(name: name, headerTemplate: headerTemplate, sha256: expectedSHA256)
    }

    package func encodeResearchSystemData(_ source: SaveSystemData) throws -> Data {
        try source.replacingScalars(from: storage)
    }

    /// Configure host-owned fourth-title saves from a verified executable used
    /// only as a read-only source of format verification constants.
    public mutating func configureFourthTitleSaveDirectory(
        _ directory: SafeDirectory, reference: SafeDirectory, executable: String,
        validateThumbnail: ((Data) throws -> Void)? = nil
    ) throws {
        let slotTemplate = try SaveEnvelope.slotHeaderTemplate(from: reference, executable: executable)
        let systemTemplate = try SaveSystemData.headerTemplate(from: reference, executable: executable)
        var configured = self
        try SaveTransaction.withRecoveredDirectory(directory) { _ in
            let entries = try SaveSlotInventory.scanForPlayback(directory, headerTemplate: slotTemplate,
                                                                validateThumbnail: validateThumbnail)
            let slots = entries.filter { $0.status == .verified && $0.envelope?.slot?.savedLocalTime != nil }
            let systemName = "SystemData.dat"
            let matching = entries.filter { asciiLower($0.name) == asciiLower(systemName) }
            guard matching.count <= 1 else { throw ResourceError.rejected("system_data_name_ambiguous") }
            let name = matching.first?.name ?? systemName
            let bytes = try directory.readIfPresent(name, limit: SaveEnvelope.maxFileBytes)
            if let bytes {
                let source = try SaveSystemData(data: bytes, headerTemplate: systemTemplate)
                _ = try configured.stageSystemDataScalars(source)
            }
            try configured.configureSystemDataSave(name: name, headerTemplate: systemTemplate,
                                                   expectedSHA256: bytes?.sha256Hex)
            try configured.setReadOnlySaveSlots(slots, directory: directory, headerTemplate: slotTemplate)
        }
        configured.retainExperimentalSaveCandidate = true
        self = configured
    }

    public mutating func resumeFourthTitleSlot(from task: ScriptMachine) throws -> Int {
        var staged = self
        let audio = try staged.adoptExperimentalSaveCandidate(from: task)
        guard audio.gaps.isEmpty else {
            throw ResourceError.rejected(audio.gaps[0].reason)
        }
        staged.storage.copyConfigurationValues(from: storage)
        if let mode = try? storage.read("#SkipMode").integer, (0...1).contains(mode) {
            try staged.storage.write("#SkipMode", .integer(mode))
        }
        self = staged
        return audio.scheduledStreams + audio.scheduledDirectSounds
    }

    package mutating func setReadOnlySaveSlots(_ entries: [SaveSlotInventory.Entry], directory: SafeDirectory? = nil,
                                               inferStateSeed: Bool = false, headerTemplate: Data? = nil,
                                               verifyUntransformedHeaders: Bool = true) throws {
        guard executedSteps == 0, phase == .ready else {
            throw ResourceError.rejected("save_slots_require_fresh_session")
        }
        let legacySlotTemplate = headerTemplate?.count == 32 &&
            storage.configuration?.summary?.source.sourceSHA256 == ScriptTable.thirdTitleConfigurationSHA256
        if let headerTemplate, (headerTemplate.count != 40 && !legacySlotTemplate) || inferStateSeed {
            throw ResourceError.rejected("invalid_save_header_template_configuration")
        }
        storage.sessionSaveNames = Set(entries.compactMap { entry in
            guard entry.status == .verified else { return nil }
            if entry.envelope?.kind == "slot" { return Data(asciiLower(entry.name).utf8) }
            guard legacySlotTemplate, entry.legacySlot?.version == 5,
                  entry.stateValidation == .verified,
                  entry.legacyDirectChannelCount != nil, entry.legacyStreamChannelCount != nil else { return nil }
            return Data(asciiLower(entry.name).utf8)
        })
        storage.sessionSaveMetadata.removeAll()
        storage.sessionSaveThumbnails.removeAll()
        saveDirectory = directory
        inferSaveStateSeed = inferStateSeed
        saveHeaderTemplate = headerTemplate
        saveSources.removeAll()
        for entry in entries where entry.status == .verified {
            let key = Data(asciiLower(entry.name).utf8)
            if let slot = entry.envelope?.slot, let strings = entry.metadata {
                storage.sessionSaveMetadata[key] = (strings, slot.savedLocalTime)
                storage.sessionSaveThumbnails[key] = entry.thumbnail
                if let digest = entry.sourceSHA256 {
                    saveSources[key] = .init(name: entry.name, sha256: digest,
                        verifyHeader: verifyUntransformedHeaders || slot.transformed,
                        legacyV5: false, legacyStateValidated: true,
                        legacyDirectChannelCount: nil, legacyStreamChannelCount: nil)
                }
            } else if legacySlotTemplate, let slot = entry.legacySlot, slot.version == 5,
                      let strings = entry.metadata, let digest = entry.sourceSHA256 {
                storage.sessionSaveMetadata[key] = (strings, slot.savedLocalTime)
                storage.sessionSaveThumbnails[key] = entry.thumbnail
                saveSources[key] = .init(name: entry.name, sha256: digest, verifyHeader: true,
                    legacyV5: true, legacyStateValidated: entry.stateValidation == .verified,
                    legacyDirectChannelCount: entry.legacyDirectChannelCount,
                    legacyStreamChannelCount: entry.legacyStreamChannelCount)
            }
        }
    }

    package mutating func registerTitle03LocalCheckpointMenuSlot(menuName: String,
                                                                 fileName: String,
                                                                 bytes: Data) throws {
        guard executedSteps == 0, phase == .ready else {
            throw ResourceError.rejected("local_checkpoint_menu_registration_outside_profile")
        }
        try installLocalSlot(menuName: menuName, fileName: fileName, bytes: bytes)
    }

    package mutating func registerTitle03LocalQuickCheckpointMenuSlot(originFile: String, bytes: Data) throws {
        guard executedSteps == 0, phase == .ready else {
            throw ResourceError.rejected("local_quick_registration_outside_profile")
        }
        try bindLocalQuickCheckpointIdentity(bytes, originFile: originFile)
        try installLocalSlot(menuName: "SelectSaveData.svd", fileName: "SelectSaveData.mklocal", bytes: bytes)
    }

    package mutating func publishLocalQuickSlot(_ bytes: Data, originFile: String) throws {
        let file = "SelectSaveData.mklocal"
        let key = Data("selectsavedata.svd".utf8)
        guard nativeCommandProfile == .title03, phase == .waitingForEvent,
              canDispatchQuickLoad, systemDataSaveTarget == nil, saveSources.isEmpty,
              activeLegacyV5DonorSourceName == nil, let saveDirectory,
              !storage.localResearchCheckpointMenuSlots.isEmpty,
              !storage.sessionSaveNames.contains(key),
              try !saveDirectory.entries().contains(where: {
                  asciiLower($0.name) == asciiLower(file) || asciiLower($0.name).hasSuffix(".svd")
              }) else { throw ResourceError.rejected("local_quick_destination_not_isolated") }
        let payload = try Title03LocalResearchCheckpoint.decode(bytes)
        try bindLocalQuickCheckpointIdentity(bytes, originFile: originFile)
        guard try acceptsLocalMenuIdentity(payload, file: file, digest: bytes.sha256Hex),
              payload.resumeLocation.sourceSHA256 == playbackStatus.currentLocation?.sourceSHA256,
              payload.resumeLocation.sourceFile == playbackStatus.currentLocation?.sourceFile else {
            throw ResourceError.rejected("local_quick_source_mismatch")
        }
        let receipt = try saveDirectory.replaceAtomically(file, data: bytes,
            limit: Title03LocalResearchCheckpoint.maximumBytes, expectedDestination: .absent)
        guard receipt.directorySyncError == nil else { throw ResourceError.rejected("local_quick_sync_failed") }
        try installLocalSlot(menuName: "SelectSaveData.svd", fileName: file, bytes: bytes)
    }

    private mutating func installLocalSlot(menuName: String, fileName: String, bytes: Data) throws {
        guard nativeCommandProfile == .title03,
              storage.configuration?.summary?.source.sourceSHA256 == ScriptTable.thirdTitleConfigurationSHA256,
              let saveDirectory,
              try SafeDirectory.components(menuName).count == 1,
              try SafeDirectory.components(fileName).count == 1,
              menuName.lowercased().hasSuffix(".svd"),
              fileName.lowercased().hasSuffix(".mklocal"),
              let menuStem = menuName.split(separator: ".").first,
              let fileStem = fileName.split(separator: ".").first,
              String(menuStem).caseInsensitiveCompare(String(fileStem)) == .orderedSame,
              bytes.count <= Title03LocalResearchCheckpoint.maximumBytes,
              bytes.sha256Hex.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil else {
            throw ResourceError.rejected("local_checkpoint_menu_registration_outside_profile")
        }
        let actual = try saveDirectory.read(fileName, limit: Title03LocalResearchCheckpoint.maximumBytes)
        guard actual == bytes else { throw ResourceError.rejected("local_checkpoint_menu_file_changed") }
        guard try !saveDirectory.entries().contains(where: { $0.name.lowercased().hasSuffix(".svd") }) else {
            throw ResourceError.rejected("local_checkpoint_menu_v5_directory_not_empty")
        }
        let payload = try Title03LocalResearchCheckpoint.decode(actual)
        guard try acceptsLocalMenuIdentity(payload, file: fileName, digest: actual.sha256Hex),
              payload.resumeLocation.sourceSHA256.range(of: #"^[a-f0-9]{64}$"#,
                options: .regularExpression) != nil else {
            throw ResourceError.rejected("local_checkpoint_menu_state_identity_mismatch")
        }
        let key = Data(asciiLower(menuName).utf8)
        guard !storage.sessionSaveNames.contains(key), storage.localResearchCheckpointMenuSlots[key] == nil else {
            throw ResourceError.rejected("local_checkpoint_menu_slot_collision")
        }
        let date = try saveDirectory.modificationDate(fileName)
        let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard [components.year, components.month, components.day,
               components.hour, components.minute, components.second].allSatisfy({ $0 != nil }) else {
            throw ResourceError.rejected("local_checkpoint_menu_file_date_unavailable")
        }
        // These strings describe the private format itself. They do not claim
        // V5 save metadata; the menu receives no thumbnail and SystemData.dat
        // remains the imported read-only input.
        storage.sessionSaveNames.insert(key)
        storage.sessionSaveMetadata[key] = (["Local research checkpoint", fileName,
            "MANGEKYOU-LOCAL-03", "", "", "", ""], components)
        storage.sessionSaveThumbnails.removeValue(forKey: key)
        storage.localResearchCheckpointMenuSlots[key] = .init(menuName: menuName,
            fileName: fileName, sha256: actual.sha256Hex, resumeLocation: payload.resumeLocation.scriptLocation)
    }

    package func title03LocalResearchCheckpointMenuSlot(named menuName: String)
        -> Title03LocalResearchCheckpointMenuSlot? {
        storage.localResearchCheckpointMenuSlots[Data(asciiLower(menuName).utf8)]
    }

    package var title03SelectedLocalResearchCheckpointMenuSlotName: String? {
        guard let key = storage.selectedLocalResearchCheckpointMenuSlot else { return nil }
        return storage.localResearchCheckpointMenuSlots[key]?.menuName
    }

    package var title03ConfirmedLocalResearchCheckpointMenuSlotName: String? {
        guard let key = storage.confirmedLocalResearchCheckpointMenuSlot else { return nil }
        return storage.localResearchCheckpointMenuSlots[key]?.menuName
    }

    package var title03LocalResearchCheckpointMenuAnswer: Bool? {
        storage.localResearchCheckpointMenuAnswer
    }

    package static func resolveSaveSlotName(_ name: String, entries: [DirectoryEntry]) throws -> String {
        let key = Data(asciiLower(name).utf8)
        let matches = entries.filter { Data(asciiLower($0.name).utf8) == key }
        guard matches.count <= 1 else { throw ResourceError.rejected("ambiguous_save_slot_name") }
        return matches.first?.name ?? name
    }

    var liveSaveWait: (remaining: Int32, initial: Int32, mode: UInt8, command: String, stopLabel: String?, commandIndex: Int)? {
        guard timerReturn == nil, pc > 0 else { return nil }
        if phase == .waitingForPrimarySave, let request = primarySaveRequest {
            if request.macSafetyBackupWithoutThumbnail, let macExceptionBackupLiveWaitOverride {
                return macExceptionBackupLiveWaitOverride
            }
            return (0, 0, 0, "ret", nil, request.resumeIndex)
        }
        let records = program.document.records
        var previousCommand: ScriptRecord?
        var previousCommandIndex: Int?
        for index in records.indices.prefix(pc).reversed() {
            let record = records[index]
            if record.kind == .command {
                previousCommand = record
                previousCommandIndex = index
                break
            }
            guard record.kind == .bom || record.kind == .layout || record.kind == .empty else { return nil }
        }
        guard let previousCommand, let previousCommandIndex,
              let command = previousCommand.command.map(asciiLower) else { return nil }
        if allowTitleQuit, phase == .waitingForSystemTask, systemTaskEntryLabel == "@@!Quit",
           systemTaskResumeState?.phase == .ready, stopCallbackFrameDepth == nil,
           !storage.formCloseSaveFilename.isEmpty, command == "thrd",
           Self.isTitleQuitRequest(previousCommand.location),
           let resumeIndex = records.indices.dropFirst(pc).first(where: { records[$0].kind != .layout }) {
            let resume = records[resumeIndex]
            if resume.command.map(asciiLower) == "jmp", resume.fields.count == 1,
               asciiLower(resume.fields[0].raw) == "@@!selectpage",
               resume.location.sourceFile == previousCommand.location.sourceFile,
               resume.location.sourceSHA256 == previousCommand.location.sourceSHA256,
               resume.location.lineNumber == previousCommand.location.lineNumber + 1 {
                // The title thread is suspended after thrd; loading resumes
                // at its ordinary jump back to the title selection page.
                return (0, 0, 0, "jmp", nil, resumeIndex)
            }
        }
        let waitState: (remaining: Int32, initial: Int32?)?
        if phase == .waiting {
            waitState = clickWaitRemaining.map { ($0, clickWaitInitial) }
        } else if phase == .waitingForSystemTask, ["@@!Save", "@@!QuickSave"].contains(systemTaskEntryLabel ?? ""),
                  let resume = systemTaskResumeState, resume.phase == .waiting,
                  let remaining = resume.clickWaitRemaining {
            waitState = (remaining, resume.clickWaitInitial)
        } else {
            waitState = nil
        }
        if stopCallback == nil, let waitState {
            if command == "wait", waitState.remaining > 0 {
                return (waitState.remaining, waitState.initial ?? 0, 3, command, nil, previousCommandIndex)
            }
            if command == "clk", let initial = waitState.initial,
               (waitState.remaining == -1 && initial == -1) ||
                (waitState.remaining >= 0 && waitState.remaining <= initial) {
                return (waitState.remaining, initial, 4, command, nil, previousCommandIndex)
            }
        }
        let waitingAtSaveMenu = phase == .waitingForSystemTask && ["@@!Save", "@@!QuickSave"].contains(systemTaskEntryLabel ?? "")
        if (phase == .waitingForEvent || waitingAtSaveMenu), command == "stop", timedStopRequest == nil,
           stopCallbackFrameDepth == nil, let callback = stopCallback {
            let fields = previousCommand.fields
            if fields.count == 1, fields[0].key == nil, fields[0].raw.hasPrefix("@@"),
               (try? program.label(fields[0].raw)) == callback {
                return (-1, -1, 2, command, fields[0].raw, previousCommandIndex)
            }
        }
        return nil
    }
}
