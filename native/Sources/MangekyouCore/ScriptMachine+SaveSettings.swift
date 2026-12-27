import Foundation

extension ScriptMachine {
    public func value(named name: String) throws -> ScriptValue { try storage.read(name) }

    /// The primary machine owns the active task even when a load is followed
    /// immediately by another system action in the same host session.
    package var isWaitingForSlotSave: Bool {
        phase == .waitingForSystemTask && (systemTaskEntryLabel == "@@!Save" || systemTaskEntryLabel == "@@!QuickSave")
    }

    /// Explicit research import; automatic label-history tracking remains unsupported.
    package mutating func stageSystemDataScalars(_ source: SaveSystemData, reloadName: String? = nil) throws -> Int {
        guard executedSteps == 0, phase == .ready, storage.system.isEmpty else {
            throw ResourceError.rejected("system_data_requires_fresh_session")
        }
        let bindings = try source.scalarBindings()
        var candidate = storage
        candidate.system = bindings
        candidate.fileLogValues = source.fileLog.values
        candidate.lineLogValues = source.labelLog.values
        candidate.importedLabelHistory = true
        if let reloadName {
            guard try SafeDirectory.components(reloadName).count == 1 else {
                throw ResourceError.rejected("system_data_source_not_pinned")
            }
            candidate.readOnlySystemBank = .init(filename: reloadName, bindings: bindings,
                fileLog: source.fileLog.values, labelLog: source.labelLog.values)
        }
        try candidate.validate()
        storage = candidate
        return bindings.count
    }

    package mutating func configureSystemDataSave(name: String, headerTemplate: Data, expectedSHA256: String?) throws {
        guard executedSteps == 0, phase == .ready,
              try SafeDirectory.components(name).count == 1, headerTemplate.count == 44 else {
            throw ResourceError.rejected("system_data_save_configuration_invalid")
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
                                               verifyUntransformedHeaders: Bool = true,
                                               writeHeaderVersion: Int32 = 10) throws {
        guard executedSteps == 0, phase == .ready else {
            throw ResourceError.rejected("save_slots_require_fresh_session")
        }
        if let headerTemplate, headerTemplate.count != 40 || inferStateSeed {
            throw ResourceError.rejected("invalid_save_header_template_configuration")
        }
        guard writeHeaderVersion == 10 || (writeHeaderVersion == 11 && headerTemplate != nil) else {
            throw ResourceError.rejected("invalid_save_header_template_configuration")
        }
        storage.sessionSaveNames = Set(entries.compactMap {
            guard $0.status == .verified, $0.envelope?.kind == "slot" else { return nil }
            return Data(asciiLower($0.name).utf8)
        })
        storage.sessionSaveMetadata.removeAll()
        storage.sessionSaveThumbnails.removeAll()
        saveDirectory = directory
        inferSaveStateSeed = inferStateSeed
        saveHeaderTemplate = headerTemplate
        saveWriteHeaderVersion = writeHeaderVersion
        saveSources.removeAll()
        for entry in entries where entry.status == .verified {
            guard let slot = entry.envelope?.slot, let strings = entry.metadata else { continue }
            let key = Data(asciiLower(entry.name).utf8)
            storage.sessionSaveMetadata[key] = (strings, slot.savedLocalTime)
            storage.sessionSaveThumbnails[key] = entry.thumbnail
            if let digest = entry.sourceSHA256 {
                saveSources[key] = (entry.name, digest, verifyUntransformedHeaders || slot.transformed)
            }
        }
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
        } else if isWaitingForSlotSave,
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
        if (phase == .waitingForEvent || isWaitingForSlotSave), command == "stop", timedStopRequest == nil,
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
