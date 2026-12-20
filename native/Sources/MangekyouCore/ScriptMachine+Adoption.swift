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
        from task: ScriptMachine, directBufferBytes: ((ScriptLocation) throws -> Int)? = nil
    ) throws -> ExperimentalSaveAudio {
        guard retainExperimentalSaveCandidate, phase == .waitingForSystemTask,
              let rollback = systemLoadRollback, rollback.id == task.systemLoadTaskID,
              task.phase == .stopped, task.stopReason == "save_restore_candidate_ready",
              let staged = task.savedExecutionCandidate else {
            throw ResourceError.rejected("saved_execution_candidate_unavailable")
        }
        return try adoptSavedExecution(staged, boundary: task.saveResumeBoundary, capturedDisplay: task.savedCapturedDisplay,
                                       directBufferBytes: directBufferBytes)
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
            imageLayerFlags: imageLayerFlags, imageLayerClockAdvance: imageLayerClockAdvance,
            saveTextureJPEGEncoder: saveTextureJPEGEncoder
        ) else { throw ResourceError.rejected("saved_execution_candidate_invalid") }
        restored.listNameLocale = listNameLocale
        restored.nativeCommandProfile = nativeCommandProfile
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
        directBufferBytes: ((ScriptLocation) throws -> Int)?, preserveTemporaryCheckpoints: Bool = false
    ) throws -> ExperimentalSaveAudio {
        try staged.storage.requireKnownSavedButtonStatesForAdoption()
        let verifiedFilters: Int
        if let saveImageFilterValidator {
            verifiedFilters = try staged.storage.validateSavedImageFilters(saveImageFilterValidator,
                                                                                videoProfiles: researchVideoSaveProfiles)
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
        restored.activeLegacyV5DonorSourceName = staged.legacyV5SourceName
        restored.researchDirectSoundLockRangeCandidateEnabled = researchDirectSoundLockRangeCandidateEnabled
        restored.directSoundLockRangeObservations = directSoundLockRangeObservations
        // System configuration is loaded outside the storyline slot. A title
        // Load must keep the current session's config overrides while adopting
        // the saved execution state, just as a linked title reset does.
        restored.storage.copyConfigurationValues(from: storage)
        var audio = ExperimentalSaveAudio()
        audio.validatedImageFilterCount = verifiedFilters
        if let count = staged.legacyStreamChannelCount {
            restored.storage.unknownStreamFieldsOnRestore = count != Int(ScriptStorage.streamChannelCount)
            audio.stagedStreams = count
            audio.restoredStreamNames = count
            audio.restoredStreamFilters = count
            for index in 0..<count {
                guard case .object(let handle) = try restored.storage.readIndexed("snd", Int32(index)),
                      let channel = restored.storage.soundChannels[handle], channel.playing else { continue }
                // FUN_0050acc4 seeks, then fades from zero to the saved gain.
                restored.storage.soundChannels[handle]?.playing = false
                restored.storage.soundChannels[handle]?.volumeDuration = 2000
                restored.storage.soundChannels[handle]?.volumeLastDuration = 2000
                restored.storage.soundChannels[handle]?.volumeChangePending = true
                restored.savedAudioStarts.append(handle)
                audio.scheduledStreams += 1
            }
        } else {
            restored.storage.unknownStreamFieldsOnRestore = true
            for handle in Array(restored.storage.soundChannels.keys) where ScriptStorage.isStreamHandle(handle) {
                restored.storage.soundChannels[handle]?.requestedSourceNameKnown = false
                restored.storage.soundChannels[handle]?.filterRequestKnown = false
                restored.storage.soundChannels[handle]?.volumeFilterCandidate = nil
                restored.storage.soundChannels[handle]?.filterChainCandidateText = nil
            }
        }
        for playback in staged.legacyDirectAudioPlaybacks {
            guard (0..<16).contains(playback.channelIndex),
                  playback.loopRequest == 0 || playback.loopRequest == -1 else {
                audio.gaps.append(.init(recordOffset: 0,
                    reason: "legacy_direct_audio_playback_request_outside_profile"))
                continue
            }
            let handle = ScriptStorage.directSoundHandle(playback.channelIndex)
            guard let direct = restored.storage.directSoundChannels[handle],
                  let resource = direct.resource else {
                audio.gaps.append(.init(recordOffset: 0,
                    reason: "legacy_direct_audio_playback_resource_unresolved"))
                continue
            }
            let now = UInt32(truncatingIfNeeded: DispatchTime.now().uptimeNanoseconds / 1_000_000)
            restored.storage.directSoundChannels[handle]?.lastStartTick = now
            restored.storage.soundChannels[handle] = .init(loopRequest: playback.loopRequest,
                volumeType: direct.volumeType, appliedVolumeType: direct.volumeType,
                volume: direct.volume, resource: resource)
            restored.savedAudioStarts.append(handle)
            audio.scheduledDirectSounds += 1
        }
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
            for (index, record) in prefix.ssndReferences.enumerated() where record.streamChannel?.rawMode != 0 {
                guard let stream = record.streamChannel, let seek = seeks[record.record.decodedOffset],
                      case .object(let handle) = try? restored.storage.readIndexed("snd", Int32(index)) else {
                    audio.gaps.append(.init(recordOffset: record.record.decodedOffset,
                                            reason: "saved_stream_source_position_or_channel_unresolved"))
                    continue
                }
                guard let filter = staged.streamFilters[Int32(index)], filter.isEmpty else {
                    audio.gaps.append(.init(recordOffset: record.record.decodedOffset,
                                            reason: "saved_stream_filter_application_unverified"))
                    continue
                }
                // 0x5a053e and 0x5a0560 set volume and pan before the play gate.
                restored.storage.soundChannels[handle] = .init(seekSecondsRequest: seek.seconds,
                    panRequest: (stream.resumePan, 0, 0), volume: stream.resumeVolume, resource: seek.source)
                // FUN_0050acc4 restores the V5 play option from +0x90, then
                // passes zero for the second option to FUN_0050b454.
                try restored.storage.setStreamPlayOptions(handle,
                    option491: Int32(stream.rawMode), option495: 0)
                try restored.storage.recordStreamV5PanTransition(handle,
                    target: max(-256, min(256, stream.resumePan)), durationMilliseconds: 0, delayMilliseconds: 0)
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
                        try restored.storage.recordStreamV5PanTransition(handle,
                            target: max(-256, min(256, control.target)),
                            durationMilliseconds: control.duration, delayMilliseconds: 0)
                        restored.storage.soundChannels[handle]?.panLastDuration = stream.rawPanControlArgumentAt21
                        restored.storage.soundChannels[handle]?.panChangePending = true
                    }
                }
                if let repeats = stream.resumeRepeatCount {
                    if repeats >= -1 {
                        restored.storage.soundChannels[handle]?.loopRequest = repeats
                        // 0x5a0528–0x5a056a sets zero gain, requests a 2000 ms
                        // transition to the stored gain, and restores pan immediately.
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
                                try restored.storage.recordStreamV5PanTransition(handle,
                                    target: max(-256, min(256, control.target)),
                                    durationMilliseconds: control.duration, delayMilliseconds: 0)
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
            audio.restoredStreamNames = restored.storage.stageSavedStreamNames(staged.streamNames)
            audio.unrestoredSavedStreamNames = min(32, prefix.ssndReferences.count) - audio.restoredStreamNames
            audio.restoredStreamFilters = restored.storage.stageSavedStreamFilters(staged.streamFilters)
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
        restored.captureTitle03Effects = captureTitle03Effects
        restored.allowActiveSceneImageBindingCapture = allowActiveSceneImageBindingCapture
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
        restored.inferSaveStateSeed = inferSaveStateSeed
        restored.retainExperimentalSaveCandidate = retainExperimentalSaveCandidate
        restored.saveImageFilterValidator = saveImageFilterValidator
        restored.hasVerifiedUniformABMPCanvas = hasVerifiedUniformABMPCanvas
        restored.researchVideoSaveProfiles = researchVideoSaveProfiles
        restored.allowLiveSoundSwapHandoff = allowLiveSoundSwapHandoff
        restored.directSoundLockMilliseconds = directSoundLockMilliseconds
        restored.savedMotionUpdateThreshold = savedMotionUpdateThreshold
        // Explicit label-research options belong to the host session, not to
        // the serialized slot. Preserve them without enabling either by default.
        restored.allowLabelHistoryCandidate = allowLabelHistoryCandidate
        restored.observedReadDialogueKeys = observedReadDialogueKeys
        restored.allowLabelProgressCandidate = allowLabelProgressCandidate
        restored.allowImageFileLogCandidate = allowImageFileLogCandidate
        restored.allowAudioFileLogCandidate = allowAudioFileLogCandidate
        restored.captureSourceVisits = captureSourceVisits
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
            restored.storage.title03SystemKeyOrder = storage.title03SystemKeyOrder
        } else if restored.storage.title03SystemKeyOrder == nil, restored.storage.systemKeyBindings.isEmpty,
                  (try? restored.storage.read("Avg_InitFlag").integer) == 1,
                  let destination = try? staged.program.label("@@!Avg_OnKeySet"),
                  ["data7.pack/avg/avgsystem_custom.s", "data8.pack/avg/avgsystem_custom.s"].contains(
                    asciiLower(staged.program.document.records[destination].location.sourceFile)) {
            // The disk candidate lacks the transient input table. Use the same
            // registration routine as Avg_Create, with the staged settings.
            let inputs = try runRestoredSubroutine(at: destination, label: "@@!Avg_OnKeySet", staged: staged,
                                                   failurePrefix: "saved_story_input_initialization").storage
            restored.storage.systemKeyEnabled = inputs.systemKeyEnabled
            restored.storage.systemKeyBindings = inputs.systemKeyBindings
            restored.storage.title03SystemKeyOrder = inputs.title03SystemKeyOrder
            restored.storage.mouseGestureMode = inputs.mouseGestureMode
            restored.storage.swipeSettings = inputs.swipeSettings
        }
        self = restored
        return audio
    }

    struct SavedExecutionCandidate: Sendable {
        struct DirectAudioPlayback: Sendable {
            let recordOffset: Int
            let channelIndex: Int
            let loopRequest: Int32
        }
        let program: ScriptProgram
        let index: Int
        var storage: ScriptStorage
        var repository: ScriptRepository?
        let wait: Int32?
        let clickInitial: Int32?
        let stopLabel: String?
        let legacyV5SourceName: String?
        let streamNames: [Int32: String]
        let directNames: [Int: String]
        let streamFilters: [Int32: String]
        var legacyDirectAudioPlaybacks: [DirectAudioPlayback] = []
        var legacyStreamChannelCount: Int?
    }
}
