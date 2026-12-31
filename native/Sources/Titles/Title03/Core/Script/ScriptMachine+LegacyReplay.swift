import Foundation

extension ScriptMachine {
    package struct LegacyCalculationProbe: Encodable {
        let command: SaveLegacyReader.CommandPosition
        let destinationSHA256: String
        let localDestination: Bool
        let restoredResultSnapshot: Bool
        let before: Int32
        let after: Int32
        let trace: ScriptTrace
    }

    struct LegacyDirectAudioStageSummary: Encodable, Sendable {
        struct Playback: Encodable, Sendable {
            let recordOffset: Int
            let channelIndex: Int
            let loopRequest: Int32
        }
        let status: EvidenceStatus
        let channelCount: Int
        let stagedChannelCount: Int
        let skippedDefaultChannelCount: Int
        let unsupportedChannelCount: Int
        let scheduledPlaybackCount: Int
        let playbackModes: [Playback]
        let issueCodes: [String]
    }

    /// Stage direct channels whose fixed fields and name are statically mapped.
    /// Native states 2/3 request one-shot/loop playback; host audio equivalence
    /// remains untested even when a request can be scheduled.
    static func stageLegacyDirectAudioChannels(
        from decoded: SaveLegacyDecodedState,
        into storage: inout ScriptStorage,
        resolveResource: ((String) throws -> (ScriptLocation, String))? = nil
    ) -> LegacyDirectAudioStageSummary {
        stageLegacyDirectAudioChannels(from: decoded.audioBanks, state: decoded.state,
            into: &storage, resolveResource: resolveResource)
    }

    static func stageLegacyDirectAudioChannels(
        from audioBanks: SaveLegacyAudioBank, state: Data,
        into storage: inout ScriptStorage,
        resolveResource: ((String) throws -> (ScriptLocation, String))? = nil
    ) -> LegacyDirectAudioStageSummary {
        let channels = audioBanks.directChannels
        var staged = storage
        staged.directSoundChannels.removeAll()
        staged.directSoundChannelCount = Int32(min(channels.count, 16))
        var stagedCount = 0
        var skippedDefaultCount = 0
        var unsupportedCount = max(0, channels.count - 16)
        var playbackModes: [LegacyDirectAudioStageSummary.Playback] = []
        var issues: Set<String> = []

        if channels.count > 16 {
            issues.insert("legacy_direct_audio_channel_count_outside_profile")
        }

        for (index, channel) in channels.prefix(16).enumerated() {
            do {
                let fixed = try channel.fixedRecord.verifiedBytes(in: state)
                guard fixed.count == 0x112 else {
                    unsupportedCount += 1
                    issues.insert("legacy_direct_audio_record_bounds")
                    continue
                }
                let allZero = channel.rawVersion == 0 && channel.strings.isEmpty && fixed.allSatisfy { $0 == 0 }
                if allZero {
                    skippedDefaultCount += 1
                    continue
                }
                guard channel.rawVersion == 2, channel.strings.count == 1 else {
                    unsupportedCount += 1
                    issues.insert("legacy_direct_audio_record_version_outside_profile")
                    continue
                }
                func word(at offset: Int) -> Int32 {
                    Int32(littleEndian: fixed.withUnsafeBytes {
                        $0.loadUnaligned(fromByteOffset: offset, as: Int32.self)
                    })
                }
                let rawVolume = word(at: 0x80)
                let rawVolumeType = word(at: 0x85)
                let rawState = fixed[fixed.startIndex + 0x84]
                let rawLoadBranch = fixed[fixed.startIndex + 0x8d]
                guard (0...256).contains(rawVolume), (0...31).contains(rawVolumeType) else {
                    unsupportedCount += 1
                    issues.insert("legacy_direct_audio_value_outside_profile")
                    continue
                }
                guard rawLoadBranch == 0 else {
                    unsupportedCount += 1
                    issues.insert("legacy_direct_audio_alternate_load_branch_unrestored")
                    continue
                }
                guard rawState <= 3 else {
                    unsupportedCount += 1
                    issues.insert("legacy_direct_audio_unknown_mode_unrestored")
                    continue
                }
                let savedName = try channel.strings[0].cp932Text(in: state)
                guard savedName.utf8.count <= 8192,
                      !savedName.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else {
                    unsupportedCount += 1
                    issues.insert("legacy_direct_audio_name_outside_profile")
                    continue
                }
                let resolved: (ScriptLocation, String)?
                if savedName.isEmpty {
                    resolved = nil
                } else if let resolveResource {
                    do {
                        resolved = try resolveResource(savedName)
                    } catch {
                        resolved = nil
                        unsupportedCount += 1
                        issues.insert("legacy_direct_audio_resource_unresolved")
                        continue
                    }
                } else {
                    unsupportedCount += 1
                    issues.insert("legacy_direct_audio_resource_resolver_missing")
                    continue
                }
                guard rawState == 0 || resolved != nil else {
                    unsupportedCount += 1
                    issues.insert("legacy_direct_audio_buffer_without_resource")
                    continue
                }
                let handle = ScriptStorage.directSoundHandle(index)
                staged.directSoundChannels[handle] = .init(
                    resource: resolved?.0, resourceName: resolved?.1,
                    volume: rawVolume, volumeType: rawVolumeType)
                if rawState == 2 || rawState == 3 {
                    // Native 0x50a2a4 chooses the DirectSound Play call by raw
                    // state: 2 uses flags 0 (one-shot), 3 flags 1 (looping).
                    playbackModes.append(.init(recordOffset: channel.fixedRecord.decodedOffset,
                        channelIndex: index,
                        loopRequest: rawState == 2 ? 0 : -1))
                }
                stagedCount += 1
            } catch {
                unsupportedCount += 1
                issues.insert("legacy_direct_audio_record_invalid")
            }
        }
        storage = staged
        return .init(status: unsupportedCount == 0 ? .inferred : .unsupported,
            channelCount: channels.count, stagedChannelCount: stagedCount,
            skippedDefaultChannelCount: skippedDefaultCount,
            unsupportedChannelCount: unsupportedCount, scheduledPlaybackCount: playbackModes.count,
            playbackModes: playbackModes, issueCodes: issues.sorted())
    }

    package struct LegacyTimedWaitProbe: Encodable {
        let cursor: SaveLegacyReader.SourcePosition
        let successorIndex: Int
        let successor: ScriptLocation
        let remainingAtRestore: Int32
        let elapsedWhileWaiting: Int32
        let remainingAfterAdvance: Int32
        let phaseAfterExpiry: ScriptMachinePhase
    }

    /// Execute one pinned scalar command in an isolated machine assembled from a legacy slot.
    package static func probeLegacySavedCalculation(
        state: Data, thread: SaveLegacyThread, reader: SaveLegacyReader,
        variables: SaveLegacyVariableArrays, engine: SaveLegacyEngineState,
        repository: inout ScriptRepository
    ) throws -> LegacyCalculationProbe {
        let staged = try legacyProbeStorage(state: state, thread: thread, reader: reader,
            variables: variables, engine: engine, expectedState: 0, issue: "legacy_calculation_frame_outside_profile")
        let context = try reader.resolveCommandContext(in: state, repository: &repository)
        let index = context.position.instructionIndex
        let record = context.program.document.records[index]
        guard record.command.map(asciiLower) == "cal", record.fields.count == 1,
              record.fields[0].key == nil,
              case .binary("=", .name(let destination), _) = try ScriptExpression.parse(record.fields[0].raw) else {
            throw ResourceError.rejected("legacy_calculation_command_outside_profile")
        }
        let storage = staged.storage
        let key = Data(asciiLower(destination).utf8)
        let local = storage.frames[0].locals[key] != nil
        guard local || storage.global[key] != nil,
              let before = try storage.read(destination).integer,
              var machine = try makeSavedExecutionMachine(
                program: context.program, index: index, storage: storage, repository: repository,
                wait: nil, maximumSteps: 2, retainFullTrace: true, imageLoader: nil,
                imageMemberLookup: nil, imageExtendedValues: nil, imageMotionNames: nil) else {
            throw ResourceError.rejected("legacy_calculation_destination_unrestored")
        }
        guard let trace = machine.step(), machine.phase == .ready, trace.reason == nil,
              trace.location == record.location, machine.pc == index + 1,
              let after = try machine.storage.read(destination).integer else {
            throw ResourceError.rejected("legacy_calculation_step_unverified")
        }
        return .init(command: context.position, destinationSHA256: key.sha256Hex,
                     localDestination: local, restoredResultSnapshot: staged.root.resultSnapshot != nil,
                     before: before, after: after, trace: trace)
    }

    /// Reconstruct a saved finite wait whose native countdown fields advance together.
    package static func probeLegacySavedTimedWait(
        state: Data, thread: SaveLegacyThread, reader: SaveLegacyReader,
        variables: SaveLegacyVariableArrays, engine: SaveLegacyEngineState,
        repository: inout ScriptRepository
    ) throws -> LegacyTimedWaitProbe {
        let staged = try legacyProbeStorage(state: state, thread: thread, reader: reader,
            variables: variables, engine: engine, expectedState: 3, issue: "legacy_timed_wait_frame_outside_profile")
        let remaining = staged.root.integerFields[0]
        // The title-3 wait dispatch at 0x541970 initializes both fields, and
        // 0x53d82b and 0x53d83b advance them together.
        guard remaining > 0, remaining == staged.root.integerFields[1] else {
            throw ResourceError.rejected("legacy_timed_wait_countdown_outside_profile")
        }
        let context = try reader.resolveSuspendedContext(in: state, repository: &repository, command: "wait")
        guard var machine = try makeSavedExecutionMachine(
            program: context.program, index: context.successorIndex, storage: staged.storage,
            repository: repository, wait: remaining, maximumSteps: 2, retainFullTrace: true,
            imageLoader: nil, imageMemberLookup: nil, imageExtendedValues: nil, imageMotionNames: nil
        ) else { throw ResourceError.rejected("legacy_timed_wait_resume_position_unrestored") }
        let elapsed = remaining / 2
        try machine.advanceClickWait(ticks: elapsed)
        guard machine.phase == .waiting, let afterPartial = machine.clickWaitRemaining,
              afterPartial == remaining - elapsed else {
            throw ResourceError.rejected("legacy_timed_wait_partial_advance_unverified")
        }
        try machine.advanceClickWait(ticks: afterPartial)
        guard machine.phase == .ready, machine.clickWaitRemaining == nil,
              machine.pc == context.successorIndex else {
            throw ResourceError.rejected("legacy_timed_wait_expiry_unverified")
        }
        return .init(cursor: context.position, successorIndex: context.successorIndex,
                     successor: context.program.document.records[context.successorIndex].location,
                     remainingAtRestore: remaining, elapsedWhileWaiting: elapsed,
                     remainingAfterAdvance: afterPartial, phaseAfterExpiry: machine.phase)
    }

    private static func legacyProbeStorage(
        state: Data, thread: SaveLegacyThread, reader: SaveLegacyReader,
        variables: SaveLegacyVariableArrays, engine: SaveLegacyEngineState,
        expectedState: UInt8, issue: String, resolveImage: SaveLegacyVariableArrays.ImageResolver? = nil
    ) throws -> (storage: ScriptStorage, root: SaveLegacyThread.Routine) {
        guard thread.controlBlockCount == 0, thread.totalRoutines == 1, let root = thread.routines.first,
              root.rawState == expectedState,
              reader.replacements.isEmpty, try reader.hasZeroedOpaqueFixedFields(in: state),
              engine.checkpoints.isEmpty, engine.nextDecodedOffset == state.count else {
            throw ResourceError.rejected(issue)
        }
        var storage = try variables.stageRootStorage(in: state, routine: root, resolveImage: resolveImage)
        try applyLegacyLogControls(engine, state: state, storage: &storage)
        return (storage, root)
    }

    private static func applyLegacyLogControls(_ engine: SaveLegacyEngineState, state: Data,
                                               storage: inout ScriptStorage) throws {
        let fileLog = try engine.fileLogRegistration(in: state)
        storage.legacyFileLogPathSlots = fileLog.slots
        storage.fileLogLocked = fileLog.locked
        storage.lineLogLockTag = engine.rawFlag
    }

    static func stageLegacyDialogueLog(_ prefix: SaveLegacyStatePrefix, state: Data,
                                       location: ScriptLocation,
                                       storage: inout ScriptStorage) throws {
        let entries = try prefix.decodedDialogueLog(in: state)
        let byteCount = entries.reduce(0) {
            $0 + $1.speaker.utf8.count + $1.text.utf8.count + $1.voice.utf8.count + $1.extra.utf8.count
        }
        guard byteCount <= 16 * 1024 * 1024 else {
            throw ResourceError.rejected("legacy_saved_dialogue_log_budget")
        }
        storage.dialogueLogEntries = entries.reversed().map {
            .init(location: location, speaker: $0.speaker, text: $0.text, voice: $0.voice,
                 extra: $0.extra, integerFields: $0.integerFields)
        }
        storage.dialogueLogBytes = byteCount
    }

    static func legacyExperimentalCandidateStorage(
        decoded: SaveLegacyDecodedState, position: SaveLegacyDecodedState.ResumePosition,
        hostStorage: ScriptStorage,
        resolveImage: SaveLegacyVariableArrays.ImageResolver?,
        resolveDirectAudio: ((String) throws -> (ScriptLocation, String))?,
        resolveStreamAudio: ((String) throws -> ScriptLocation)?,
        directAudioSummary: inout LegacyDirectAudioStageSummary?
    ) throws -> ScriptStorage {
        guard decoded.statePrefix.pathReferences.count <= 64, decoded.statePrefix.rawPathFlag <= 1,
              decoded.engine.checkpoints.isEmpty else {
            throw ResourceError.rejected("legacy_resume_reader_or_checkpoint_state_unrestored")
        }
        var storage = try decoded.variables.stageStorage(in: decoded.state, routines: decoded.thread.routines,
            frames: position.frames, resolveImage: resolveImage, resolveButtonSound: resolveDirectAudio,
            legacyStreamCount: decoded.audioBanks.streamChannels.count)
        storage.cameraGeneratorRequests = try decoded.engine.camera.restoredGenerators(in: decoded.state)
        let cameraFilters = try decoded.engine.camera.restoredGeneratorFilters(in: decoded.state)
        storage.cameraGeneratorFilterRequests = cameraFilters.descriptors
        storage.cameraGeneratorFilterStates = cameraFilters.generators.map(Optional.some)
        try decoded.audioBanks.stageStreamChannels(in: decoded.state, storage: &storage, resolve: resolveStreamAudio)
        try decoded.reader.restoreRuntimeConfiguration(in: decoded.state, storage: &storage)
        try applyLegacyLogControls(decoded.engine, state: decoded.state, storage: &storage)
        try stageLegacyDialogueLog(decoded.statePrefix, state: decoded.state,
                                   location: position.location, storage: &storage)
        let hostSettings = hostStorage.system.filter { key, binding in
            key.first == 0x23 && binding.elements.allSatisfy {
                switch $0 {
                case .integer, .string: return true
                case .object: return false
                }
            }
        }
        storage.system.merge(hostSettings, uniquingKeysWith: { saved, _ in saved })
        storage.configuration = hostStorage.configuration
        storage.fileLogValues = hostStorage.fileLogValues
        storage.lineLogValues = hostStorage.lineLogValues
        storage.importedLabelHistory = hostStorage.importedLabelHistory
        storage.sessionSaveNames = hostStorage.sessionSaveNames
        storage.sessionSaveMetadata = hostStorage.sessionSaveMetadata
        storage.sessionSaveThumbnails = hostStorage.sessionSaveThumbnails
        storage.systemNameSlots = hostStorage.systemNameSlots
        // A V5 reader leaves +0xc4 alone when the presence byte is clear.
        storage.systemFrameEventName = try decoded.engine.optionalName?.verifiedBytes(in: decoded.state)
            ?? hostStorage.systemFrameEventName
        storage.systemInputMask = hostStorage.systemInputMask
        storage.systemOutputMask = hostStorage.systemOutputMask
        storage.systemPlayMode = hostStorage.systemPlayMode
        storage.systemLockMask = hostStorage.systemLockMask
        storage.systemCustomLockMask = hostStorage.systemCustomLockMask
        storage.systemAutoPlayValue = hostStorage.systemAutoPlayValue
        storage.systemReleaseArgument = hostStorage.systemReleaseArgument
        storage.formCloseSaveFilename = hostStorage.formCloseSaveFilename
        directAudioSummary = Self.stageLegacyDirectAudioChannels(
            from: decoded, into: &storage, resolveResource: resolveDirectAudio)
        if let cursor = SaveLegacyScenePair.InitialCursor(targetCount: storage.directSoundChannelCount),
           decoded.scenes.matchesInitialCursors(in: decoded.state, cursor: cursor) {
            storage.title03InitialCursor = cursor
            try decoded.graphicsKeys.restoreSettledTitle03Graphics(in: decoded.state,
                streamCount: decoded.audioBanks.streamChannels.count, storage: &storage)
        }
        decoded.graphicsKeys.restoreTitle03SystemKeys(in: decoded.state, storage: &storage)
        storage.title03PresentationAtRest = try decoded.presentation.bytes(in: decoded.state) ==
            SaveLegacyPresentationState.title03AtRestRecord()
        if position.stopLabel != nil { try storage.initializeButtonRegisters() }
        try storage.validate()
        return storage
    }
}
