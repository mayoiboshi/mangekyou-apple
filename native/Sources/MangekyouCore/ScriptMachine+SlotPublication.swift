import Foundation

package struct SlotPublicationDiagnostic: Encodable, Sendable {
    package let path: String
    package let slotName: String
    package let slotSHA256: String
    package let systemDataSHA256: String?
    package let directorySyncError: Int32?
    package let cleanupIssue: String?
    package let sessionRefreshIssue: String?
    package let result: String
}

extension ScriptMachine {
    mutating func publishSaveSlot(_ name: String, metadata: [String], taskStorage: ScriptStorage,
                                          expectedSystemSHA256: String?, streamPositions: [Int32: Int32],
                                          streamPans: [Int32: SavedStreamPanSample],
                                          streamVolumes: [Int32: SavedDelayedVolumeSample],
                                          streamRepeats: [Int32: SavedFiniteRepeatSample],
                                          displaySurfaces: [Int: Data], thumbnail: Data?) throws -> SlotPublication {
        guard let directory = saveDirectory else {
            throw ResourceError.rejected("save_write_directory_unavailable")
        }
        return try SaveTransaction.withRecoveredDirectory(directory) { transaction in
            let systemTarget = systemDataSaveTarget
            let originalSystem = try systemTarget.flatMap {
                try directory.readIfPresent($0.name, limit: SaveEnvelope.maxFileBytes)
            }
            if systemTarget != nil, originalSystem?.sha256Hex != expectedSystemSHA256 {
                throw ResourceError.rejected("system_data_changed_since_session_load")
            }
            let destination = try Self.resolveSaveSlotName(name, entries: directory.entries())
            let slot = try prepareTimedWaitSlotCandidate(destination, metadata: metadata,
                streamPositions: streamPositions, streamPans: streamPans,
                streamVolumes: streamVolumes, streamRepeats: streamRepeats,
                displaySurfaces: displaySurfaces, thumbnail: thumbnail)
            if let systemTarget {
                let updated: Data
                if let originalSystem {
                    let source = try SaveSystemData(data: originalSystem, headerTemplate: systemTarget.headerTemplate)
                    updated = try source.replacingScalars(from: taskStorage)
                } else {
                    updated = try SaveSystemData.encodeNew(from: taskStorage, headerTemplate: systemTarget.headerTemplate, seed: slot.seed)
                }
                if updated != originalSystem {
                    let receipt = try transaction.replacePair(slotName: destination, slotData: slot.data, slotSeed: slot.seed,
                        expectedSlot: slot.expectedDestination, systemName: systemTarget.name,
                        originalSystem: originalSystem, updatedSystem: updated)
                    return .init(receipt: receipt, name: destination, sha256: slot.data.sha256Hex,
                                 systemDataSHA256: updated.sha256Hex)
                }
            }
            let receipt = try SaveEnvelope.replaceSlotAtomically(destination, in: directory,
                with: slot.data, seed: slot.seed, expectedDestination: slot.expectedDestination)
            return .init(receipt: receipt, name: destination, sha256: slot.data.sha256Hex)
        }
    }

    @discardableResult
    mutating func recordSlotPublication(_ publication: SlotPublication, into candidate: inout ScriptStorage,
                                        path: String) -> String {
        if let sha256 = publication.systemDataSHA256 { systemDataSaveTarget?.sha256 = sha256 }
        var sessionRefreshIssue: String?
        if let saveDirectory {
            do {
                let bytes = try saveDirectory.read(publication.name, limit: SaveEnvelope.maxFileBytes)
                guard bytes.sha256Hex == publication.sha256 else {
                    throw ResourceError.rejected("save_slot_changed_after_publication")
                }
                try candidate.recordSessionSaveSlot(name: publication.name, bytes: bytes)
                saveSources[Data(asciiLower(publication.name).utf8)] =
                    (publication.name, publication.sha256, true)
            } catch {
                // Publication already occurred; an old digest or
                // partially refreshed metadata must not describe it.
                let key = Data(asciiLower(publication.name).utf8)
                candidate.forgetSessionSaveSlot(key)
                saveSources.removeValue(forKey: key)
                sessionRefreshIssue = String(describing: error)
            }
        }
        let durabilityIssue = publication.receipt.directorySyncError.map {
            "save_committed_directory_sync_unconfirmed_errno_\($0)"
        } ?? publication.receipt.cleanupIssue
        if var issue = durabilityIssue {
            if let sessionRefreshIssue {
                issue += "; save_committed_session_slot_refresh_unconfirmed: \(sessionRefreshIssue)"
            }
            lastSaveWriteIssue = issue
            let result = "save_slot_write_durability_unconfirmed"
            lastSlotPublicationDiagnostic = .init(path: path, slotName: publication.name,
                slotSHA256: publication.sha256, systemDataSHA256: publication.systemDataSHA256,
                directorySyncError: publication.receipt.directorySyncError,
                cleanupIssue: publication.receipt.cleanupIssue, sessionRefreshIssue: sessionRefreshIssue,
                result: result)
            return result
        } else if let sessionRefreshIssue {
            lastSaveWriteIssue = "save_committed_session_slot_refresh_unconfirmed: \(sessionRefreshIssue)"
            let result = "save_slot_write_committed_index_refresh_unconfirmed"
            lastSlotPublicationDiagnostic = .init(path: path, slotName: publication.name,
                slotSHA256: publication.sha256, systemDataSHA256: publication.systemDataSHA256,
                directorySyncError: publication.receipt.directorySyncError,
                cleanupIssue: publication.receipt.cleanupIssue, sessionRefreshIssue: sessionRefreshIssue,
                result: result)
            return result
        } else {
            lastSaveWriteIssue = nil
            let result = "save_slot_write_candidate"
            lastSlotPublicationDiagnostic = .init(path: path, slotName: publication.name,
                slotSHA256: publication.sha256, systemDataSHA256: publication.systemDataSHA256,
                directorySyncError: publication.receipt.directorySyncError,
                cleanupIssue: publication.receipt.cleanupIssue, sessionRefreshIssue: nil, result: result)
            return result
        }
    }

    // Both primary save commands in these pinned misc.s files return
    // immediately after the slot write. The fifth title stores the same
    // bytes as the second fourth-title profile under a different package.
    private static let primarySaveSources: [String: Set<String>] = [
        "data7.pack/misc/misc.s": [
            "2bab8e247a68c514c82533bf4aee67f22009a0827efe7b7f841f82a3fb300c5c",
            "4d500449080cb39b3399d757ba1208496ff4d3fad6dac226dec69b9fcd532305",
        ],
        "data8.pack/misc/misc.s": ["4d500449080cb39b3399d757ba1208496ff4d3fad6dac226dec69b9fcd532305"],
        "local-cn.pack/script/misc/misc.s": ["567caa42ce08c020373dc9e0d647ede683748598c1949aa709f8bb08be469428"],
    ]

    private static let temporarySaveSources: [String: Set<String>] = [
        "data7.pack/avg/avgsystem_logjump.s": [
            "202d77c8eb8147897c836c3f2ec43061a9e3ccad008fae405a3541117d6c2e8b",
            "e9b23c788e8c27e8bbafa8a93ec17446fd3309060b69f16cc349f605ecf28aaf",
        ],
        "data7.pack/avg2/avgsystem_logjump.s": ["e9b23c788e8c27e8bbafa8a93ec17446fd3309060b69f16cc349f605ecf28aaf"],
        "data8.pack/avg/avgsystem_logjump.s": ["e9b23c788e8c27e8bbafa8a93ec17446fd3309060b69f16cc349f605ecf28aaf"],
    ]

    enum CheckpointScope: String, Sendable {
        case disk = "dat"
        case memory = "mdat"
        case temporary = "tdat"

        var handle: UInt64 {
            switch self {
            case .disk: ScriptStorage.saveDataHandle
            case .memory: ScriptStorage.memoryDataHandle
            case .temporary: ScriptStorage.temporaryDataHandle
            }
        }
    }

    static func checkpointScope(at resume: ScriptRecord, slotHeaderVersion: Int32? = nil) -> CheckpointScope? {
        if isPrimarySaveReturn(resume) { return .disk }
        // Snow's V11 autosave captures the disk-data scope before the next
        // source instruction switches to sys to clear the save name.
        if slotHeaderVersion == 11, resume.kind == .command, resume.command.map(asciiLower) == "scp",
           resume.fields.count == 1, asciiLower(resume.fields[0].value) == "sys",
           resume.location.sourceFile == "data7.pack/misc/misc.s",
           resume.location.sourceSHA256 == "3004d492c63d55a7812adfe56e9547f227c65bb911cf8ac2c8c14a02c8fb41c3",
           resume.location.lineNumber == 432, resume.location.byteOffset == 14668 {
            return .disk
        }
        if isPrimaryMemorySaveResume(resume) { return .memory }
        if resume.kind == .command && resume.command.map(asciiLower) == "ret" && resume.fields.isEmpty &&
            resume.location.lineNumber == 107 &&
            temporarySaveSources[resume.location.sourceFile]?.contains(resume.location.sourceSHA256) == true {
            return .temporary
        }
        return nil
    }

    func makePrimaryTemporarySaveRequest(record: ScriptRecord, next: Int, name: String,
                                                 options: Int32, mode: Int32, candidate: ScriptStorage) -> PrimarySaveRequest? {
        guard allowPrimarySave || allowTemporaryLogCheckpoints,
              saveHeaderTemplate != nil, candidate.linkedPrimaryPlayMode == nil,
              options == 14, (1...2).contains(mode), logJumpLimit > 0,
              candidate.frames.last?.entryLabel.map(asciiLower) == "@@!avg_logjumpgamesave",
              record.location.lineNumber == 106,
              Self.temporarySaveSources[record.location.sourceFile]?.contains(record.location.sourceSHA256) == true,
              let resume = program.document.records.indices.dropFirst(next).first(where: { index in
                  let kind = program.document.records[index].kind
                  return kind != .layout && kind != .empty
              }), Self.checkpointScope(at: program.document.records[resume]) == .temporary,
              program.document.records[resume].location.sourceFile == record.location.sourceFile else { return nil }
        return .init(priority: 0, name: name, memoryOptions: options, temporaryMode: mode,
                     metadata: candidate.systemNameSlots + [""], resumeIndex: resume)
    }

    mutating func storeTemporaryCheckpoint(_ checkpoint: TemporaryCheckpoint) {
        guard logJumpLimit > 0 else { return }
        logJumpCheckpoints.removeAll { $0.key == checkpoint.key }
        if logJumpCheckpoints.count == logJumpLimit { logJumpCheckpoints.removeFirst() }
        logJumpCheckpoints.append(checkpoint)
    }

    private static func isPrimarySaveReturn(_ record: ScriptRecord) -> Bool {
        record.kind == .command && record.command.map(asciiLower) == "ret" && record.fields.isEmpty &&
            [388, 441].contains(record.location.lineNumber) &&
            primarySaveSources[record.location.sourceFile]?.contains(record.location.sourceSHA256) == true
    }

    private static func isPrimaryMemorySaveResume(_ record: ScriptRecord) -> Bool {
        record.kind == .command && record.command.map(asciiLower) == "scp" &&
            record.fields.count == 1 && asciiLower(record.fields[0].value) == "mdat" &&
            record.location.lineNumber == 424 &&
            primarySaveSources[record.location.sourceFile]?.contains(record.location.sourceSHA256) == true
    }

    func makePrimaryMemorySaveRequest(record: ScriptRecord, next: Int, name: String,
                                              options: Int32, mode: Int32, candidate: ScriptStorage) -> PrimarySaveRequest? {
        let key = asciiLower(name)
        guard allowPrimarySave, systemDataSaveTarget != nil, saveDirectory != nil, saveHeaderTemplate != nil,
              candidate.linkedPrimaryPlayMode == nil, mode == 2,
              (key == "selectsavedata.svd" && options == 0x0b) || (key == "scenesavedata.svd" && options == 0x0a),
              candidate.frames.last?.entryLabel.map(asciiLower) == "@@!misc_memorysave",
              record.location.lineNumber == 422,
              Self.primarySaveSources[record.location.sourceFile]?.contains(record.location.sourceSHA256) == true,
              let resume = program.document.records.indices.dropFirst(next).first(where: { index in
                  let kind = program.document.records[index].kind
                  return kind != .layout && kind != .empty
              }), Self.isPrimaryMemorySaveResume(program.document.records[resume]),
              program.document.records[resume].location.sourceFile == record.location.sourceFile else { return nil }
        // Both supported memory-save options omit the thumbnail capture.
        return .init(priority: 0, name: name, memoryOptions: options,
                     metadata: candidate.systemNameSlots + [""], resumeIndex: resume)
    }

    package static func isPrimaryAutosaveSlotName(_ name: String) -> Bool {
        let name = asciiLower(name)
        let prefix = "autosavedata"
        let suffix = ".svd"
        guard name.utf8.count <= 255, name.hasPrefix(prefix), name.hasSuffix(suffix) else { return false }
        let digits = name.utf8.dropFirst(prefix.utf8.count).dropLast(suffix.utf8.count)
        return !digits.isEmpty && digits.allSatisfy { (48...57).contains($0) }
    }

    func makePrimarySaveRequest(record: ScriptRecord, next: Int, name: String,
                                        metadata: [String], candidate: ScriptStorage) -> PrimarySaveRequest? {
        let line = record.location.lineNumber
        let label = candidate.frames.last?.entryLabel.map(asciiLower)
        let auto = line == 387 && label == "@@!misc_autosave" && Self.isPrimaryAutosaveSlotName(name)
        let backup = line == 440 && label == "@@!misc_exceptionerrorsave" && asciiLower(name) == "exceptionbackup.svd"
        // Snow resumes at scp,sys before clearing the save name, not at ret.
        // Reuse the same pinned V11 resume boundary as slot restoration.
        let snowAuto = saveWriteHeaderVersion == 11 && line == 431 &&
            label == "@@!misc_autosave" && Self.isPrimaryAutosaveSlotName(name) &&
            record.location.sourceFile == "data7.pack/misc/misc.s" &&
            record.location.sourceSHA256 == "3004d492c63d55a7812adfe56e9547f227c65bb911cf8ac2c8c14a02c8fb41c3"
        let knownReturn = (auto || backup) &&
            Self.primarySaveSources[record.location.sourceFile]?.contains(record.location.sourceSHA256) == true
        guard snowAuto || knownReturn,
              let priority = candidate.thumbnailPriorities?.0,
              systemDataSaveTarget != nil, saveDirectory != nil,
              let resumeIndex = program.document.records.indices.dropFirst(next).first(where: { index in
                  let kind = program.document.records[index].kind
                  return kind != .layout && kind != .empty
              }) else { return nil }
        let resume = program.document.records[resumeIndex]
        guard Self.checkpointScope(at: resume, slotHeaderVersion: saveWriteHeaderVersion) == .disk,
              resume.location.sourceFile == record.location.sourceFile,
              resume.location.lineNumber == line + 1 else { return nil }
        return .init(priority: priority, name: name, metadata: metadata, resumeIndex: resumeIndex)
    }

    /// Commit only the in-memory jump checkpoint requested by the verified log script.
    public mutating func capturePendingLogCheckpoint(streamPositions: [Int32: Int32]) throws {
        guard primarySaveRequest?.temporary == true else {
            throw ResourceError.rejected("temporary_checkpoint_not_pending")
        }
        try publishPrimarySave(streamPositions: streamPositions, streamPans: [:], streamVolumes: [:],
                               streamRepeats: [:], thumbnail: Data())
    }

    public mutating func declinePendingLogCheckpoint(_ error: Error) throws {
        guard primarySaveRequest?.temporary == true else {
            throw ResourceError.rejected("temporary_checkpoint_not_pending")
        }
        try failPrimarySave(error)
    }

    public func canUseDialogueLogJump(_ handle: UInt64) -> Bool {
        guard let strings = storage.buttonUserStrings[handle],
              strings[0].map(asciiLower) == "@@!logjump", let name = strings[1] else { return false }
        let key = Data(asciiLower(name).utf8)
        return linkedLogJumpCheckpoints?.contains { $0.key == key && $0.stream != nil } == true
    }

    package mutating func publishPrimarySave(streamPositions: [Int32: Int32],
                                             streamPans: [Int32: SavedStreamPanSample],
                                             streamVolumes: [Int32: SavedDelayedVolumeSample],
                                             streamRepeats: [Int32: SavedFiniteRepeatSample],
                                             thumbnail: Data) throws {
        guard phase == .waitingForPrimarySave, let request = primarySaveRequest else {
            throw ResourceError.rejected("primary_save_not_pending")
        }
        var candidate = storage
        candidate.clearResultBindings()
        try candidate.resultInteger(1)
        if request.memoryOptions != nil {
            let usesV11Checkpoint = saveWriteHeaderVersion == 11
            guard saveWriteHeaderVersion == 10 || usesV11Checkpoint else {
                throw ResourceError.rejected("save_memory_checkpoint_write_version_unsupported")
            }
            guard let header = saveHeaderTemplate, let name = request.name.data(using: .utf16LittleEndian) else {
                throw ResourceError.rejected("memory_checkpoint_capture_configuration")
            }
            let template: Data
            if usesV11Checkpoint {
                template = try makeV11TimedWaitSaveTemplate()
            } else {
                let thread = try encodeTimedWaitThread(readerOpaqueFields: Data(repeating: 0, count: 64), allowsIndexedLocals: true)
                template = try TimedWaitSaveTemplate.emptyState(thread: thread)
            }
            let timing = try Self.currentSaveTiming()
            let stream = try encodeTimedWaitResearchSlot(template: template, positions: streamPositions, streamPans: streamPans,
                streamVolumes: streamVolumes, streamRepeats: streamRepeats, metadata: request.metadata,
                thumbnail: Data(), savedDays: timing.days, seed: timing.seed, packedCodec: request.temporaryMode == 1 ? 0 : 1,
                clearHeaderTemplate: header, headerSeed: timing.seed, channelCount: Self.streamSaveChannelCount,
                slotHeaderVersion: saveWriteHeaderVersion)
            let decoded = try SaveEnvelope.decodeSlotState(stream, seed: SaveEnvelope.validatedSlotSeed(stream, clearTemplate: header))
            if usesV11Checkpoint, ProcessInfo.processInfo.environment["MANGEKYOU_RESEARCH_P4_TIMING_TRACE"] == "1" {
                try verifySnowCheckpointRotation(decoded, name: request.name)
            }
            let key = Data(asciiLower(request.name).utf8)
            if request.temporary {
                storeTemporaryCheckpoint(.init(key: key, stream: stream))
                lastSaveWriteIssue = nil
            } else {
                let fields = withUnsafeBytes(of: timing.days.bitPattern.littleEndian) { Data($0) }
                let checkpoint = SaveEngineState.MemoryCheckpoint(nameUTF16: name, fixedFields: fields, stream: stream)
                if let index = candidate.serializedMemoryCheckpointIndex(named: request.name) {
                    candidate.serializedMemoryCheckpoints[index] = checkpoint
                } else {
                    candidate.serializedMemoryCheckpoints.append(checkpoint)
                }
                try publishStandaloneSystemData(candidate, seed: timing.seed)
                memoryCheckpoints.removeValue(forKey: key)
            }
        } else {
            var writer = self
            let publication = try writer.publishSaveSlot(request.name, metadata: request.metadata, taskStorage: candidate,
                expectedSystemSHA256: systemDataSaveTarget?.sha256, streamPositions: streamPositions, streamPans: streamPans,
                streamVolumes: streamVolumes, streamRepeats: streamRepeats, displaySurfaces: [:], thumbnail: thumbnail)
            recordSlotPublication(publication, into: &candidate, path: "primarySaveRequest")
            if macExceptionBackupContinuation != nil, asciiLower(request.name) == "exceptionbackup.svd" {
                macExceptionBackupContinuation?.saveCommitted = true
            }
        }
        storage = candidate
        primarySaveRequest = nil
        macExceptionBackupLiveWaitOverride = nil
        phase = .ready
    }

    private func verifySnowCheckpointRotation(_ state: Data, name: String) throws {
        guard let elements = storage.global[Data("imo_image".utf8)]?.elements else { return }
        for (index, value) in elements.enumerated() {
            guard case .object(let handle) = value, let image = storage.images[handle] else { continue }
            let motion = storage.placementTransitions[handle]
            let active = motion?.destinationTransform?.rotation == [0, 0, -360]
            guard active || image.transform?.rotation == [0, 0, -360] ||
                  image.transform?.rotation == [0, 180, 0] else { continue }
            let reader = try SaveReaderCursor(threadState: state)
            let prefix = try SaveStatePrefix(state: state, after: reader)
            let arrays = try SaveVariableArrays.readCalVal(state: state, at: prefix.locateCalVal(in: state),
                                                         slotHeaderVersion: 11)
            guard let record = arrays.records.first(where: { asciiLower($0.textFields[0]) == "imo_image" }),
                  case .objectText(let restored) = record.values, restored.indices.contains(index),
                  let payload = restored[index].imagePayload,
                  payload.activePlacement?.snowSpin == true || payload.fixedSnowRotation != nil,
                  active || payload.fixedSnowRotation?.angles == image.transform?.rotation,
                  let scale = payload.staticScale, [scale.x, scale.y, scale.z] == image.transform?.scale,
                  (payload.drawGate != 0) == image.isDrawable, (payload.enableFlag != 0) == image.enabled,
                  payload.textureSlots.isEmpty,
                  active == (payload.activePlacement?.snowSpin == true),
                  !active || payload.activePlacement?.origin == image.placement.map({ SIMD3($0) }),
                  !active || payload.activePlacement?.destination == motion.map({ SIMD3($0.destination) }),
                  payload.activePlacement?.remaining == motion.map({ $0.duration - $0.elapsed }),
                  payload.activePlacement?.duration == motion?.duration,
                  let source = payload.imageSource,
                  try source.utf16Text(in: state) == SaveVisualObjectEncoder.serializedResourceName(
                      image.resourceName, location: image.resource, repository: repository) else {
                throw ResourceError.rejected("snow_checkpoint_rotation_roundtrip_mismatch")
            }
            let receipt = "snow_checkpoint_decoded=\(name) index=\(index) active=\(active) remaining=\(payload.activePlacement?.remaining ?? 0)\n"
            FileHandle.standardError.write(Data(receipt.utf8))
        }
    }

    package mutating func failPrimarySave(_ error: Error) throws {
        guard phase == .waitingForPrimarySave, let request = primarySaveRequest else {
            throw ResourceError.rejected("primary_save_not_pending")
        }
        if request.temporary {
            let key = Data(asciiLower(request.name).utf8)
            if !logJumpCheckpoints.contains(where: { $0.key == key }) {
                storeTemporaryCheckpoint(.init(key: key, stream: nil))
            }
        } else if let options = request.memoryOptions, storage.serializedMemoryCheckpointIndex(named: request.name) == nil {
            // Preserve the bounded runtime snapshot used by the script's retry loop.
            // It remains distinct from an encoded checkpoint that can be adopted.
            memoryCheckpoints[Data(asciiLower(request.name).utf8)] = .init(name: request.name, options: options,
                mode: 2, storage: storage, program: program, resumeIndex: request.resumeIndex)
        }
        storage.clearResultBindings()
        try storage.resultInteger(0)
        lastSaveWriteIssue = String(describing: error)
        if macExceptionBackupContinuation != nil, asciiLower(request.name) == "exceptionbackup.svd" {
            macExceptionBackupContinuation?.saveIssue = String(describing: error)
        }
        primarySaveRequest = nil
        macExceptionBackupLiveWaitOverride = nil
        phase = .ready
    }

    package mutating func synchronizeSystemDataAfterRestore(from previous: ScriptMachine) -> String? {
        guard systemDataSaveTarget != nil else { return nil }
        // Keep the session-wide values and read history from before the restore.
        // The host invokes this only after the restored playback passes preflight.
        do {
            try publishStandaloneSystemData(previous.storage, seed: Self.currentSaveTiming().seed)
            return lastSaveWriteIssue
        } catch {
            return String(describing: error)
        }
    }

    mutating func publishStandaloneSystemData(_ snapshot: ScriptStorage, seed: UInt32) throws {
        guard let directory = saveDirectory, let systemTarget = systemDataSaveTarget else {
            throw ResourceError.rejected("memory_checkpoint_system_data_unavailable")
        }
        let (digest, issue) = try SaveTransaction.withRecoveredDirectory(directory) { _ in
            let original = try directory.readIfPresent(systemTarget.name, limit: SaveEnvelope.maxFileBytes)
            guard original?.sha256Hex == systemTarget.sha256 else {
                throw ResourceError.rejected("system_data_changed_since_session_load")
            }
            let updated: Data
            if let original {
                let source = try SaveSystemData(data: original, headerTemplate: systemTarget.headerTemplate)
                updated = try source.replacingScalars(from: snapshot)
            } else {
                updated = try SaveSystemData.encodeNew(from: snapshot, headerTemplate: systemTarget.headerTemplate, seed: seed)
            }
            let digest = updated.sha256Hex
            guard updated != original else { return (digest, nil as String?) }
            let expected = systemTarget.sha256.map(SafeDirectory.AtomicDestinationExpectation.sha256) ?? .absent
            let receipt = try directory.replaceAtomically(systemTarget.name, data: updated, expectedDestination: expected)
            return (digest, receipt.directorySyncError.map { "save_committed_directory_sync_unconfirmed_errno_\($0)" })
        }
        systemDataSaveTarget?.sha256 = digest
        lastSaveWriteIssue = issue
    }

    mutating func publishSaveOperations(_ step: inout ScriptStep) throws {
        let record = step.record
        if let pendingSaveWrite = step.pendingSaveWrite {
            if saveWriteHandler == nil, allowPrimarySave,
               let request = makePrimarySaveRequest(record: record, next: step.next, name: pendingSaveWrite.name,
                                                    metadata: pendingSaveWrite.metadata, candidate: step.storage) {
                primarySaveRequest = request
                phase = .waitingForPrimarySave
                step.action = asciiLower(request.name) == "exceptionbackup.svd"
                    ? "exception_backup_requested" : "primary_autosave_requested"
            } else {
                do {
                    guard let saveWriteHandler else {
                        throw ResourceError.rejected("save_write_context_unavailable")
                    }
                    step.storage.clearResultBindings()
                    try step.storage.resultInteger(1)
                    let publication = try saveWriteHandler(pendingSaveWrite.name, pendingSaveWrite.metadata, step.storage,
                                                           systemDataSaveTarget?.sha256)
                    step.action = recordSlotPublication(publication, into: &step.storage, path: "saveWriteHandler")
                } catch {
                    lastSaveWriteIssue = String(describing: error)
                    step.storage.clearResultBindings()
                    try step.storage.resultInteger(0)
                    step.action = "save_slot_write_failed"
                }
            }
        }
        if let pendingSaveDeletion = step.pendingSaveDeletion {
            let name = asciiLower(pendingSaveDeletion)
            let key = Data(name.utf8)
            let selection = pendingSlotDeletion
            let startupCleanup = cleanShutdownInProgress &&
                Self.isStartupCleanupSite(record.location, line: 37) && name == "exceptionbackup.svd"
            pendingSlotDeletion = nil
            do {
                let confirmedMenuSlot = selection.map { $0.confirmed && $0.name == name } ?? false
                guard (startupCleanup || confirmedMenuSlot), name.hasSuffix(".svd"),
                      let directory = saveDirectory, saveHeaderTemplate != nil else {
                    throw ResourceError.rejected("save_delete_slot_not_confirmed_or_unavailable")
                }
                if startupCleanup, let issue = lastSaveWriteIssue {
                    throw ResourceError.rejected(issue)
                }
                let deletion: (removed: Bool, syncError: Int32?) = try SaveTransaction.withRecoveredDirectory(directory) { _ in
                    let entries = try directory.entries()
                    let resolved = try Self.resolveSaveSlotName(pendingSaveDeletion, entries: entries)
                    if startupCleanup, saveSources[key] == nil {
                        guard !entries.contains(where: { $0.name == resolved }) else {
                            throw ResourceError.rejected("startup_backup_not_verified_for_cleanup")
                        }
                        return (false, nil)
                    }
                    guard try step.storage.containsSessionSave(pendingSaveDeletion), let source = saveSources[key],
                          startupCleanup || source.sha256 == selection?.sha256 else {
                        throw ResourceError.rejected("save_delete_slot_not_confirmed_or_unavailable")
                    }
                    guard resolved == source.name else { throw ResourceError.rejected("save_delete_destination_changed") }
                    let syncError = try directory.removeMatchingFile(source.name, sha256: source.sha256,
                                                                     limit: SaveEnvelope.maxFileBytes)
                    return (true, syncError)
                }
                step.storage.forgetSessionSaveSlot(key)
                saveSources.removeValue(forKey: key)
                lastSaveWriteIssue = deletion.syncError.map { "save_committed_directory_sync_unconfirmed_errno_\($0)" }
                if !deletion.removed {
                    try step.storage.resultInteger(0)
                    step.action = "startup_backup_cleanup_absent"
                } else if deletion.syncError != nil {
                    step.action = "save_slot_delete_durability_unconfirmed"
                } else {
                    step.action = startupCleanup ? "startup_backup_cleanup_removed" : "save_slot_delete_candidate"
                }
            } catch {
                lastSaveWriteIssue = String(describing: error)
                step.storage.clearResultBindings()
                try step.storage.resultInteger(0)
                step.action = "save_slot_delete_failed"
            }
        }
    }

    struct SlotPublication: Sendable {
        let receipt: SafeDirectory.AtomicReplacementReceipt
        let name: String
        let sha256: String
        var systemDataSHA256: String? = nil
    }
    package struct PrimarySaveRequest: Sendable {
        package let priority: Int32
        package let name: String
        var memoryOptions: Int32? = nil
        var temporaryMode: Int32? = nil
        var macSafetyBackupWithoutThumbnail = false
        var temporary: Bool { temporaryMode != nil }
        package var needsThumbnail: Bool { memoryOptions == nil && !macSafetyBackupWithoutThumbnail }
        package var isMacExceptionBackup: Bool { macSafetyBackupWithoutThumbnail }
        let metadata: [String]
        let resumeIndex: Int
    }
}
