import Foundation

extension ScriptMachine {
    mutating func startNextSavedAudio() {
        guard !savedAudioStarts.isEmpty else {
            if let previous = phaseAfterSavedAudioStarts { phase = previous }
            phaseAfterSavedAudioStarts = nil
            return
        }
        let channel = savedAudioStarts.removeFirst()
        storage.soundChannels[channel]?.playing = true
        let startStep = executedSteps
        storage.soundChannels[channel]?.playbackStartStep = startStep
        storage.soundChannels[channel]?.naturalCompletionStep = nil
        storage.soundChannels[channel]?.volumeControlToken = nil
        storage.soundChannels[channel]?.panControlToken = nil
        soundPlaybackChannel = channel
        soundPlaybackRequest = storage.soundChannels[channel]?.resource
        phase = .waitingForMedia
    }

    package struct ExperimentalSaveAudio: Encodable, Sendable {
        package var validatedImageFilterCount = 0
        package struct Gap: Encodable, Sendable {
            let recordOffset: Int
            let reason: String
            let status: EvidenceStatus = .unsupported
        }
        package var stagedStreams = 0
        package var scheduledStreams = 0
        package var scheduledDirectSounds = 0
        package var restoredStreamNames = 0
        package var unrestoredSavedStreamNames = 0
        package var restoredStreamFilters = 0
        package var unrestoredSavedStreamFilters = 0
        package var gaps: [Gap] = []
    }

    package struct ExperimentalScopeSnapshot: Encodable, Sendable {
        package let handleCount: Int
        package let handleKinds: [String]
        package let cameraInitialized: Bool
    }

    package var experimentalScopeSnapshot: ExperimentalScopeSnapshot {
        let handles = storage.frames.last?.tableScope ?? []
        let kinds = handles.map { handle -> String in
            if handle == ScriptStorage.cameraHandle { return "camera" }
            if storage.images[handle] != nil { return "image" }
            if storage.messages[handle] != nil { return "message" }
            if storage.buttons.contains(handle) { return "button" }
            if storage.tables[handle] != nil { return "table" }
            if storage.lists[handle] != nil { return "list" }
            return "unresolved"
        }
        return ExperimentalScopeSnapshot(handleCount: handles.count, handleKinds: kinds,
                                         cameraInitialized: storage.cameraInitialized)
    }

    @discardableResult
    package mutating func adoptExperimentalSaveCandidate(
        from task: ScriptMachine, directBufferBytes: ((ScriptLocation) throws -> Int)? = nil,
        menuReverbSlotSHA256: String? = nil, unfilteredSlotSHA256: String? = nil
    ) throws -> ExperimentalSaveAudio {
        guard retainExperimentalSaveCandidate, phase == .waitingForSystemTask,
              let rollback = systemLoadRollback, rollback.id == task.systemLoadTaskID,
              task.phase == .stopped, task.stopReason == "save_restore_candidate_ready",
              let staged = task.savedExecutionCandidate else {
            throw ResourceError.rejected("saved_execution_candidate_unavailable")
        }
        guard menuReverbSlotSHA256 == nil || unfilteredSlotSHA256 == nil else {
            throw ResourceError.rejected("conflicting_verified_slot_profiles")
        }
        if let digest = menuReverbSlotSHA256 ?? unfilteredSlotSHA256 {
            guard systemTaskEntryLabel.map(asciiLower) == "@@!load",
                  task.verifiedDiskV11SHA256 == digest else {
                throw ResourceError.rejected("verified_slot_identity_mismatch")
            }
        }
        if unfilteredSlotSHA256 != nil {
            guard let prefix = task.saveResumeBoundary?.statePrefix,
                  prefix.ssndReferences.count == 32, staged.streamFilters.count == 32,
                  staged.streamFilters.values.allSatisfy({ $0.isEmpty }),
                  prefix.ssndReferences.allSatisfy({ ($0.streamChannel?.rawMode ?? 255) <= 3 }) else {
                throw ResourceError.rejected("saved_unfiltered_stream_bank_unverified")
            }
            let verifiedSeeks = Set((task.saveResumeBoundary?.stagedStreamSeeks ?? [])
                .filter { $0.status == .verified }.map(\.recordOffset))
            guard prefix.ssndReferences.allSatisfy({ entry in
                entry.streamChannel?.rawMode == 0 || verifiedSeeks.contains(entry.record.decodedOffset)
            }) else {
                throw ResourceError.rejected("saved_unfiltered_stream_seek_unverified")
            }
        }
        return try adoptSavedExecution(staged, boundary: task.saveResumeBoundary, capturedDisplay: task.savedCapturedDisplay,
                                       directBufferBytes: directBufferBytes, verifiedMenuReverb: menuReverbSlotSHA256 != nil)
    }

    package var stoppedAtStartupBackupLoad: Bool {
        guard phase == .stopped, storage.linkedPrimaryPlayMode == nil,
              let location = playbackStatus.currentLocation else { return false }
        return Self.isStartupBackupSite(location, line: 31)
    }

    package mutating func adoptStartupBackupCandidate(
        directBufferBytes: ((ScriptLocation) throws -> Int)?
    ) throws -> ExperimentalSaveAudio {
        guard retainExperimentalSaveCandidate, stoppedAtStartupBackupLoad,
              stopReason == "save_restore_candidate_ready", let staged = savedExecutionCandidate else {
            throw ResourceError.rejected("startup_backup_candidate_unavailable")
        }
        return try adoptSavedExecution(staged, boundary: saveResumeBoundary, capturedDisplay: savedCapturedDisplay,
                                       directBufferBytes: directBufferBytes)
    }

    package mutating func continueStartupAfterBackupFailure() throws {
        guard stoppedAtStartupBackupLoad else {
            throw ResourceError.rejected("startup_backup_load_not_active")
        }
        try continueAfterFailedInPlaceSaveRestore()
    }

    package var stoppedAtMemoryCheckpointLoad: Bool {
        phase == .stopped && pendingMemoryCheckpointRestore != nil && storage.linkedPrimaryPlayMode == nil
    }

    public enum FourthTitleInPlaceRestore: Sendable, Equatable {
        case startupBackup, memoryCheckpoint
    }

    public var pendingFourthTitleInPlaceRestore: FourthTitleInPlaceRestore? {
        if stoppedAtStartupBackupLoad { return .startupBackup }
        if stoppedAtMemoryCheckpointLoad { return .memoryCheckpoint }
        return nil
    }

    /// Stage the saved continuation without replacing the current machine on failure.
    public mutating func resumeFourthTitleInPlaceSave() throws -> Int {
        guard let request = pendingFourthTitleInPlaceRestore else {
            throw ResourceError.rejected("in_place_save_restore_not_pending")
        }
        var staged = self
        let audio = request == .startupBackup
            ? try staged.adoptStartupBackupCandidate(directBufferBytes: nil)
            : try staged.adoptMemoryCheckpointCandidate(directBufferBytes: nil)
        guard audio.gaps.isEmpty else { throw ResourceError.rejected(audio.gaps[0].reason) }
        self = staged
        return audio.scheduledStreams + audio.scheduledDirectSounds
    }

    public mutating func declineFourthTitleInPlaceSave() throws {
        guard pendingFourthTitleInPlaceRestore != nil else {
            throw ResourceError.rejected("in_place_save_restore_not_pending")
        }
        try continueAfterFailedInPlaceSaveRestore()
    }

    package var researchEmbeddedSelectionSHA256: String? {
        guard let index = storage.serializedMemoryCheckpointIndex(named: "SelectSaveData.svd") else { return nil }
        return storage.serializedMemoryCheckpoints[index].stream.sha256Hex
    }

    package func stageResearchSelectionCheckpointRestore() throws -> (machine: ScriptMachine, sha256: String, boundary: ScriptLocation)? {
        guard storage.linkedPrimaryPlayMode == nil, systemTaskRequest == nil, phase != .stopped, phase != .finished else {
            throw ResourceError.rejected("selection_checkpoint_probe_requires_restored_primary")
        }
        let source = #"""
        \scp,mdat
        \l,"SelectSaveData.svd"
        """#
        var staged = self
        let checkpointProgram = try ScriptProgram(ScriptDocument(data: Data(source.utf8),
            relativePath: "research/selection-checkpoint-restore.s"))
        staged.transferControl(to: checkpointProgram, at: 0)
        staged.storage.frames = [ScriptFrame(returnIndex: nil)]
        staged.stopCallback = nil
        staged.stopCallbackFrameDepth = nil
        staged.inspectSaveRestoreBoundary = true
        staged.phase = .ready
        try staged.run(stepQuota: 64)
        if staged.stoppedAtMemoryCheckpointLoad,
           let index = storage.serializedMemoryCheckpointIndex(named: "SelectSaveData.svd"),
           let boundary = staged.saveResumeBoundary?.location {
            return (staged, storage.serializedMemoryCheckpoints[index].stream.sha256Hex, boundary)
        }
        if staged.phase == .finished, try staged.storage.readIndexed("ResultInt", 0).integer == 0 { return nil }
        throw ResourceError.rejected(staged.stopReason ?? "selection_checkpoint_probe_did_not_reach_load")
    }

    package mutating func adoptMemoryCheckpointCandidate(
        directBufferBytes: ((ScriptLocation) throws -> Int)?
    ) throws -> ExperimentalSaveAudio {
        guard stoppedAtMemoryCheckpointLoad,
              stopReason == "save_restore_candidate_ready", let staged = savedExecutionCandidate else {
            throw ResourceError.rejected("memory_checkpoint_candidate_unavailable")
        }
        return try adoptSavedExecution(staged, boundary: saveResumeBoundary, capturedDisplay: savedCapturedDisplay,
                                       directBufferBytes: directBufferBytes,
                                       preserveTemporaryCheckpoints: pendingMemoryCheckpointRestore == .temporary)
    }

    package var isLinkedLogTask: Bool { linkedLogJumpCheckpoints != nil }

    public var completedLinkedLogJump: Bool {
        phase == .finished && systemTaskExitRequested && isLinkedLogTask &&
            pendingMemoryCheckpointRestore == .temporary && savedExecutionCandidate != nil
    }

    func prepareSavedExecution(
        _ staged: SavedExecutionCandidate, maximumSteps: Int, retainFullTrace: Bool
    ) throws -> ScriptMachine {
        guard var restored = try Self.makeSavedExecutionMachine(
            program: staged.program, index: staged.index, storage: staged.storage,
            repository: staged.repository, wait: staged.wait, clickInitial: staged.clickInitial, stopLabel: staged.stopLabel,
            maximumSteps: maximumSteps, maximumFrames: maximumFrames, retainFullTrace: retainFullTrace,
            imageLoader: imageLoader, imageMemberLookup: imageMemberLookup,
            imageExtendedValues: imageExtendedValues, imageMotionNames: imageMotionNames,
            imageMemoLines: imageMemoLines,
            imageLayerFlags: imageLayerFlags, imageLayerClockAdvance: imageLayerClockAdvance,
            saveTextureJPEGEncoder: saveTextureJPEGEncoder
        ) else { throw ResourceError.rejected("saved_execution_candidate_invalid") }
        restored.listNameLocale = listNameLocale
        return restored
    }

    func runRestoredSubroutine(
        at destination: Int, label: String, staged: SavedExecutionCandidate, failurePrefix: String
    ) throws -> SavedExecutionCandidate {
        guard staged.program.ancestors[destination].isEmpty else {
            throw ResourceError.rejected("call_target_inside_control_block")
        }
        let callerDepth = staged.storage.frames.count
        guard callerDepth < maximumFrames else { throw ResourceError.rejected("call_frame_limit") }
        var restored = try prepareSavedExecution(staged, maximumSteps: 2048, retainFullTrace: false)

        // Run on a staged copy so the caller can commit changes at its restore boundary.
        let callerProgram = restored.program
        restored.storage.frames.append(.init(returnIndex: restored.pc, returnProgram: callerProgram, entryLabel: label,
            parameterCount: 0, integerParameters: Array(repeating: 0, count: 16),
            stringParameters: Array(repeating: "", count: 16)))
        try restored.transferControl(to: callerProgram, at: callerProgram.label(label))
        restored.phase = .ready
        while restored.phase == .ready && restored.storage.frames.count > callerDepth {
            if Task.isCancelled { throw ResourceError.rejected("machine_cancelled") }
            restored.step()
        }
        guard restored.phase == .ready, restored.storage.frames.count == callerDepth, restored.pc == staged.index,
              restored.program.document.records.indices.contains(restored.pc),
              restored.program.document.records[restored.pc].location == callerProgram.document.records[staged.index].location else {
            throw ResourceError.rejected("\(failurePrefix)_\(restored.stopReason ?? restored.phase.rawValue)")
        }
        var updated = staged
        updated.storage = restored.storage
        updated.repository = restored.repository
        return updated
    }

    public mutating func resumeFourthTitleLogCheckpoint(from task: ScriptMachine) throws -> Int {
        var staged = self
        let audio = try staged.adoptLinkedLogJump(from: task, directBufferBytes: nil)
        guard audio.gaps.isEmpty else { throw ResourceError.rejected(audio.gaps[0].reason) }
        self = staged
        return audio.scheduledStreams + audio.scheduledDirectSounds
    }

    package mutating func adoptLinkedLogJump(
        from task: ScriptMachine, directBufferBytes: ((ScriptLocation) throws -> Int)?
    ) throws -> ExperimentalSaveAudio {
        guard phase == .waitingForSystemTask, systemTaskEntryLabel.map(asciiLower) == "@@!log",
              let rollback = systemLoadRollback, rollback.id == task.systemLoadTaskID,
              task.completedLinkedLogJump, let staged = task.savedExecutionCandidate else {
            throw ResourceError.rejected("linked_log_jump_candidate_unavailable")
        }
        return try adoptSavedExecution(staged, boundary: task.saveResumeBoundary, capturedDisplay: task.savedCapturedDisplay,
                                       directBufferBytes: directBufferBytes, preserveTemporaryCheckpoints: true)
    }

    package mutating func continueAfterMemoryCheckpointFailure() throws {
        guard stoppedAtMemoryCheckpointLoad else {
            throw ResourceError.rejected("memory_checkpoint_load_not_active")
        }
        try continueAfterFailedInPlaceSaveRestore()
    }

    private mutating func continueAfterFailedInPlaceSaveRestore() throws {
        storage.clearResultBindings()
        try storage.resultInteger(0)
        transferControl(to: program, at: pc + 1)
        failedSaveRestore = false
        pendingMemoryCheckpointRestore = nil
        savedExecutionCandidate = nil
        stopReason = nil
        phase = .ready
    }

    private mutating func adoptSavedExecution(
        _ staged: SavedExecutionCandidate, boundary: SaveResumeBoundary?, capturedDisplay: Data?,
        directBufferBytes: ((ScriptLocation) throws -> Int)?, preserveTemporaryCheckpoints: Bool = false,
        verifiedMenuReverb: Bool = false
    ) throws -> ExperimentalSaveAudio {
        try staged.storage.requireKnownSavedButtonStatesForAdoption()
        let verifiedFilters: Int
        if let saveImageFilterValidator {
            verifiedFilters = try staged.storage.validateSavedImageFilters(saveImageFilterValidator,
                videoProfiles: researchVideoSaveProfiles, resourceIdentity: saveImageResourceIdentityValidator)
        } else {
            try staged.storage.requireSupportedSavedImageFiltersForAdoption()
            verifiedFilters = 0
        }
        guard !staged.storage.images.values.contains(where: {
            $0.isTheoraResource && $0.researchVideoProfile(in: researchVideoSaveProfiles) == nil &&
                $0.standaloneVideoLayerTick(at: staged.storage.visualTicks) == nil
        }) else {
            throw ResourceError.rejected("saved_standalone_video_clock_unverified")
        }
        var restored = try prepareSavedExecution(staged, maximumSteps: maximumSteps, retainFullTrace: retainFullTrace)
        // Configuration.json and its research overlay are session settings, not V11 story-slot state.
        restored.storage.copyConfigurationValues(from: storage)
        try restoreFileLogRegistration(&restored, staged: staged)
        restored.storage.unknownStreamFieldsOnRestore = true
        for handle in Array(restored.storage.soundChannels.keys) where ScriptStorage.isStreamHandle(handle) {
            restored.storage.soundChannels[handle]?.requestedSourceNameKnown = false
            restored.storage.soundChannels[handle]?.filterRequestKnown = false
            restored.storage.soundChannels[handle]?.volumeFilterCandidate = nil
            restored.storage.soundChannels[handle]?.filterChainCandidateText = nil
        }
        var audio = ExperimentalSaveAudio()
        audio.validatedImageFilterCount = verifiedFilters
        if let boundary, let prefix = boundary.statePrefix {
            // 0x5a0390 reloads the channel, restores player flags, and
            // applies the written delay triplets if their gates are positive.
            let volumeDelays = try prefix.ssndReferences.map { try $0.streamChannel?.savedVolumeDelay() }
            restored.storage.unknownStreamFieldsOnRestore =
                !prefix.streamPlayerFlagsMatchFreshLoadDefaults
            let seeks = Dictionary(uniqueKeysWithValues: boundary.stagedStreamSeeks
                .filter { $0.status == .verified }.map { ($0.recordOffset, $0) })
            let directResources = Dictionary(uniqueKeysWithValues: (boundary.directSoundResources ?? [])
                .compactMap { match in match.stagedLocation.map { (match.recordOffset, $0) } })
            restored.storage.directSoundChannelCount = storage.directSoundChannelCount
            restored.storage.directSoundChannels.removeAll()
            var directProbes = 0
            for (index, record) in prefix.dsndReferences.enumerated() {
                let offset = record.record.decodedOffset
                guard let channel = record.directChannel, channel.resumeDispatch != .bypassed else { continue }
                let resource = directResources[offset]
                let path = staged.directNames[index]
                // Native mode 1 and a short mode-2 buffer still have a
                // loaded resource. Stage the script-visible channel first.
                guard index < Int(restored.storage.directSoundChannelCount) else {
                    if record.directReloadRequested == true || channel.rawMode != 0 {
                        audio.gaps.append(.init(recordOffset: offset, reason: "saved_direct_channel_restore_unsupported"))
                    }
                    continue
                }
                guard channel.rawMode <= 3, channel.rawValueAt09 <= 31, (0...256).contains(channel.volumeInput),
                      (record.directReloadRequested == true || channel.rawMode != 0)
                        ? (resource != nil && path != nil) : resource == nil else {
                    audio.gaps.append(.init(recordOffset: offset,
                                            reason: "saved_direct_channel_restore_unsupported"))
                    continue
                }
                let handle = ScriptStorage.directSoundHandle(index)
                let type = Int32(channel.rawValueAt09)
                restored.storage.directSoundChannels[handle] = .init(resource: resource, resourceName: path,
                    volume: channel.volumeInput, volumeType: type)
                guard let looping = channel.loopingRequested, let resource else { continue }
                if let minimum = channel.minimumDecodedBufferBytes {
                    guard let directBufferBytes, directProbes < 4 else {
                        audio.gaps.append(.init(recordOffset: offset, reason: "saved_direct_buffer_check_unavailable"))
                        continue
                    }
                    directProbes += 1
                    do {
                        // A short buffer intentionally does not start in mode 2.
                        guard try directBufferBytes(resource) >= minimum else { continue }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        audio.gaps.append(.init(recordOffset: offset, reason: "saved_direct_buffer_check_failed"))
                        continue
                    }
                }
                // 0x5a100c dispatches direct buffers to a separate bank.
                // Keep their host playback IDs outside the indexed stream range.
                restored.storage.soundChannels[handle] = .init(loopRequest: looping ? -1 : 0,
                    volumeType: type, appliedVolumeType: type, volume: channel.volumeInput, resource: resource)
                restored.savedAudioStarts.append(handle)
                audio.scheduledDirectSounds += 1
            }
            var logChains: [Int32: String] = [:]
            var menuStreamDiagnostics: [String] = []
            for (index, record) in prefix.ssndReferences.enumerated() where record.streamChannel?.rawMode != 0 {
                guard let stream = record.streamChannel, let seek = seeks[record.record.decodedOffset],
                      case .object(let handle) = try? restored.storage.readIndexed("snd", Int32(index)) else {
                    audio.gaps.append(.init(recordOffset: record.record.decodedOffset,
                                            reason: "saved_stream_source_position_or_channel_unresolved"))
                    continue
                }
                let filter = staged.streamFilters[Int32(index)]
                let nonLoopChain = (stream.rawMode == 1 || stream.rawMode == 2) &&
                    (stream.resumeRepeatCount ?? 0) == 0 &&
                    ScriptStorage.matchesMenuReverb(index: index, name: staged.streamNames[Int32(index)],
                                                    source: seek.source, filter: filter ?? "")
                let loopChain = stream.rawMode == 3 && stream.resumeRepeatCount == -1 &&
                    ScriptStorage.matchesMenuLoopReverb(index: index, name: staged.streamNames[Int32(index)],
                                                        source: seek.source, filter: filter ?? "")
                if verifiedMenuReverb {
                    let nameHash = staged.streamNames[Int32(index)].map { Data($0.utf8).sha256Hex } ?? "none"
                    let filterHash = filter.map { Data($0.utf8).sha256Hex } ?? "none"
                    menuStreamDiagnostics.append("index=\(index):mode=\(stream.rawMode):repeats=\(stream.resumeRepeatCount.map(String.init) ?? "none"):source=\(seek.source.sourceSHA256):name=\(nameHash):filter=\(filterHash):match=\(nonLoopChain || loopChain)")
                }
                let diskChain = verifiedMenuReverb && (nonLoopChain || loopChain)
                if preserveTemporaryCheckpoints || diskChain, saveWriteHeaderVersion == 11, allowLiveSoundFilterChainHandoff,
                   let filter, ScriptStorage.isObservedLogReverb(filter),
                   let name = staged.streamNames[Int32(index)], !name.isEmpty {
                    logChains[Int32(index)] = filter
                } else if filter != "" {
                    audio.gaps.append(.init(recordOffset: record.record.decodedOffset,
                                            reason: "saved_stream_filter_application_unverified"))
                    continue
                }
                // 0x5c39c4..0x5c3a06 set volume and pan after loading the stream.
                restored.storage.soundChannels[handle] = .init(seekSecondsRequest: seek.seconds,
                    panRequest: (stream.resumePan, 0, 0), volume: stream.resumeVolume, resource: seek.source)
                restored.storage.soundChannels[handle]?.requestedSourceNameKnown = false
                restored.storage.soundChannels[handle]?.filterRequestKnown = false
                audio.stagedStreams += 1
                if stream.rawMode == 1, let control = volumeDelays[index] {
                    restored.storage.soundChannels[handle]?.stoppedStreamVolumeBaseline = stream.resumeVolume
                    restored.storage.soundChannels[handle]?.stoppedStreamVolumeDelayFrames = stream.rawPlayerStateWords510To524[2]
                    restored.storage.soundChannels[handle]?.volume = control.target
                    restored.storage.soundChannels[handle]?.volumeDuration = control.duration
                    restored.storage.soundChannels[handle]?.volumeDelay = control.delay
                    restored.storage.soundChannels[handle]?.volumeLastDuration = stream.rawVolumeControlArgumentAt08
                    restored.storage.soundChannels[handle]?.volumeChangePending = true
                    if let pan = stream.savedPanDelay {
                        restored.storage.soundChannels[handle]?.savedPanBaseline = stream.resumePan
                        restored.storage.soundChannels[handle]?.savedPanDelayOperands = (pan.targetBits, pan.durationBits)
                        restored.storage.soundChannels[handle]?.stoppedStreamPanDelayFrames = stream.rawPlayerStateWords510To524[5]
                        restored.storage.soundChannels[handle]?.panRequest = (control.target, control.duration, pan.delay)
                        restored.storage.soundChannels[handle]?.panLastDuration = stream.rawPanControlArgumentAt21
                        restored.storage.soundChannels[handle]?.panChangePending = true
                    }
                }
                if let repeats = stream.resumeRepeatCount {
                    if repeats >= -1 {
                        restored.storage.soundChannels[handle]?.loopRequest = repeats
                        // 0x5c39c4..0x5c39e4 sets zero gain, then requests a
                        // 2000 ms transition to the stored gain.
                        restored.storage.soundChannels[handle]?.volumeDuration = 2000
                        restored.storage.soundChannels[handle]?.volumeLastDuration = 2000
                        restored.storage.soundChannels[handle]?.volumeChangePending = true
                        if let control = volumeDelays[index] {
                            restored.storage.soundChannels[handle]?.savedVolumeRampTarget = stream.resumeVolume
                            restored.storage.soundChannels[handle]?.volume = control.target
                            restored.storage.soundChannels[handle]?.volumeDuration = control.duration
                            restored.storage.soundChannels[handle]?.volumeDelay = control.delay
                            if let pan = stream.savedPanDelay {
                                restored.storage.soundChannels[handle]?.savedPanBaseline = stream.resumePan
                                restored.storage.soundChannels[handle]?.savedPanDelayOperands = (pan.targetBits, pan.durationBits)
                                restored.storage.soundChannels[handle]?.panRequest = (control.target, control.duration, pan.delay)
                                restored.storage.soundChannels[handle]?.panChangePending = true
                            }
                        }
                        restored.savedAudioStarts.append(handle)
                        audio.scheduledStreams += 1
                    } else {
                        audio.gaps.append(.init(recordOffset: record.record.decodedOffset,
                                                reason: "saved_stream_repeat_counter_unresolved"))
                    }
                }
            }
            if verifiedMenuReverb && logChains.count != 1 {
                let detail = menuStreamDiagnostics.prefix(8).joined(separator: ";")
                throw ResourceError.rejected("menu_reverb_chain_not_verified:count=\(logChains.count):streams=\(detail)")
            }
            audio.restoredStreamNames = restored.storage.stageSavedStreamNames(staged.streamNames)
            audio.unrestoredSavedStreamNames = min(32, prefix.ssndReferences.count) - audio.restoredStreamNames
            audio.restoredStreamFilters = restored.storage.stageSavedStreamFilters(staged.streamFilters, observedLogChains: logChains)
            audio.unrestoredSavedStreamFilters = min(32, prefix.ssndReferences.count) - audio.restoredStreamFilters
            let savedVolumeTypes = Dictionary(uniqueKeysWithValues: prefix.ssndReferences.prefix(32).enumerated().compactMap { index, entry in
                entry.streamChannel.map { (Int32(index), $0.rawVolumeType) }
            })
            try restored.storage.stageSavedStreamVolumeTypes(savedVolumeTypes)
            // The native reader applies volume and pan even when +0x10 says
            // there is no loaded stream. Preserve those controls so a later
            // play or save cannot mistake an idle nonzero pan for the default.
            for (index, entry) in prefix.ssndReferences.prefix(32).enumerated() {
                guard let stream = entry.streamChannel, stream.rawMode == 0 else { continue }
                try restored.storage.stageSavedIdleStreamControls(stream, index: Int32(index))
            }
        }
        if !restored.savedAudioStarts.isEmpty {
            restored.phaseAfterSavedAudioStarts = restored.phase
            restored.startNextSavedAudio()
        }
        restored.replayEffectSurface = capturedDisplay
        restored.saveDirectory = saveDirectory
        restored.allowPrimarySave = allowPrimarySave
        restored.allowTemporaryLogCheckpoints = allowTemporaryLogCheckpoints
        restored.allowTitleQuit = allowTitleQuit
        if boundary?.engineState == nil {
            restored.storage.formCloseSaveFilename = storage.formCloseSaveFilename
        }
        restored.systemDataSaveTarget = systemDataSaveTarget
        restored.saveSources = saveSources
        restored.saveHeaderTemplate = saveHeaderTemplate
        restored.saveWriteHeaderVersion = saveWriteHeaderVersion
        restored.inferSaveStateSeed = inferSaveStateSeed
        restored.inspectSaveRestoreBoundary = inspectSaveRestoreBoundary
        restored.retainExperimentalSaveCandidate = retainExperimentalSaveCandidate
        restored.saveVisualJPEGCache = saveVisualJPEGCache
        restored.saveImageFilterValidator = saveImageFilterValidator
        restored.saveImageResourceIdentityValidator = saveImageResourceIdentityValidator
        restored.researchVideoSaveProfiles = researchVideoSaveProfiles
        restored.allowLiveSoundSwapHandoff = allowLiveSoundSwapHandoff
        restored.allowLiveSoundPositionQuery = allowLiveSoundPositionQuery
        restored.allowLiveSoundFilterHandoff = allowLiveSoundFilterHandoff
        restored.allowLiveSoundFilterChainHandoff = allowLiveSoundFilterChainHandoff
        restored.directSoundLockMilliseconds = directSoundLockMilliseconds
        restored.savedMotionUpdateThreshold = savedMotionUpdateThreshold
        // Explicit label-research options belong to the host session, not to
        // the serialized slot. Preserve them without enabling either by default.
        restored.allowLabelHistoryCandidate = allowLabelHistoryCandidate
        restored.observedReadDialogueKeys = observedReadDialogueKeys
        // ?mp reads the host's last sample even outside a callback. Keep the
        // sample across adoption, never the old callback's transient event.
        restored.lastPointerPosition = lastPointerPosition
        restored.researchEngineField98WriteCount = researchEngineField98WriteCount
        restored.researchLastEngineField98Write = researchLastEngineField98Write
        restored.allowLabelProgressCandidate = allowLabelProgressCandidate
        restored.researchLabelLogLineageEnabled = researchLabelLogLineageEnabled
        restored.researchLabelLogLineageEpoch = researchLabelLogLineageEpoch + 1
        restored.researchLabelLogLineageEvents = researchLabelLogLineageEvents
        restored.researchLabelLogLineageEventsOmitted = researchLabelLogLineageEventsOmitted
        if researchLabelLogLineageEnabled {
            var restoredValuesByHash: [String: Int32] = [:]
            for (key, value) in restored.storage.lineLogValues {
                restoredValuesByHash[key.sha256Hex] = value
            }
            restored.researchLabelLogLineageLastWrites = researchLabelLogLineageLastWrites.filter {
                restoredValuesByHash[$0.key] == $0.value.value
            }
        }
        restored.allowImageFileLogCandidate = allowImageFileLogCandidate
        restored.allowAudioFileLogCandidate = allowAudioFileLogCandidate
        restored.captureSourceVisits = captureSourceVisits
        restored.useFifthTitlePlacementSampling = useFifthTitlePlacementSampling
        restored.coverageSourceFile = coverageSourceFile
        if preserveTemporaryCheckpoints {
            // The log-jump load keeps the temporary ring in the running interpreter.
            // Its serialized state carries only the separate mdat container.
            restored.logJumpLimit = logJumpLimit
            restored.logJumpCheckpoints = logJumpCheckpoints
            // In-place restoration keeps the primary session's registered inputs.
            // The log task has its own key table and clears it before exiting.
            restored.storage.systemKeyEnabled = storage.systemKeyEnabled
            restored.storage.systemKeyBindings = storage.systemKeyBindings
        } else if restored.storage.systemKeyBindings.isEmpty,
                  let destination = try? staged.program.label("@@!Avg_OnKeySet"),
                  staged.program.document.records.indices.contains(destination),
                  restored.canRestoreStoryKeys(at: staged.program.document.records[destination].location) {
            // The disk candidate lacks the transient input table. Use the same
            // registration routine as Avg_Create, with the staged settings.
            let inputs = try runRestoredSubroutine(at: destination, label: "@@!Avg_OnKeySet", staged: staged,
                                                   failurePrefix: "saved_story_input_initialization").storage
            restored.storage.systemKeyEnabled = inputs.systemKeyEnabled
            restored.storage.systemKeyBindings = inputs.systemKeyBindings
            restored.storage.mouseGestureMode = inputs.mouseGestureMode
            restored.storage.swipeSettings = inputs.swipeSettings
        }
        self = restored
        return audio
    }

    private func canRestoreStoryKeys(at location: ScriptLocation) -> Bool {
        let file = asciiLower(location.sourceFile)
        if usesFirstTitleWindow {
            // Title 01 Avg_Create checks vexs (declaration), then creates a
            // zero-initialized integer. The key table itself isn't serialized.
            guard storage.global[Data("avg_initflag".utf8)]?.first.integer != nil else { return false }
            switch file {
            case "data7.pack/library/avg/avgsystem_custom.s":
                return location.sourceSHA256 == "461525d07e5911c522442a667a1c70c944c337bd48fce61b2c4963ecdf836c6e"
            case "data8.pack/library/avg/avgsystem_custom.s":
                return location.sourceSHA256 == "857c2123cba15b7eb77193129e9d01976df96f16ae238be089fd8796676c3e46"
            default: return false
            }
        }
        return (try? storage.read("Avg_InitFlag").integer) == 1 &&
            ["data7.pack/avg/avgsystem_custom.s", "data8.pack/avg/avgsystem_custom.s"].contains(file)
    }

    struct SavedExecutionCandidate: Sendable {
        let program: ScriptProgram
        let index: Int
        var storage: ScriptStorage
        var repository: ScriptRepository?
        let wait: Int32?
        let clickInitial: Int32?
        let stopLabel: String?
        let streamNames: [Int32: String]
        let directNames: [Int: String]
        let streamFilters: [Int32: String]
    }
}
