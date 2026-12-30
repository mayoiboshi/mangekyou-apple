import Foundation

// The host samples at the actual slot publication, after servicing real player
// completions. Only the audio state from this observation is returned to the
// suspended primary machine.
package struct SystemSaveAudioObservation: Sendable {
    package let machine: ScriptMachine
    package let positions: [Int32: Int32]
    package let seeks: [Int32: ScriptMachine.SavedStreamSeekSample]
    package let pans: [Int32: ScriptMachine.SavedStreamPanSample]
    package let volumes: [Int32: ScriptMachine.SavedDelayedVolumeSample]
    package let repeats: [Int32: ScriptMachine.SavedFiniteRepeatSample]
    package let issue: String?

    package init(machine: ScriptMachine, positions: [Int32: Int32] = [:],
                 seeks: [Int32: ScriptMachine.SavedStreamSeekSample] = [:],
                 pans: [Int32: ScriptMachine.SavedStreamPanSample] = [:],
                 volumes: [Int32: ScriptMachine.SavedDelayedVolumeSample] = [:],
                 repeats: [Int32: ScriptMachine.SavedFiniteRepeatSample] = [:], issue: String? = nil) {
        self.machine = machine
        self.positions = positions
        self.seeks = seeks
        self.pans = pans
        self.volumes = volumes
        self.repeats = repeats
        self.issue = issue
    }
}

private final class SystemSaveAudioObservationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var observation: SystemSaveAudioObservation?

    func store(_ value: SystemSaveAudioObservation) {
        lock.lock()
        defer { lock.unlock() }
        observation = value
    }

    func load() -> SystemSaveAudioObservation? {
        lock.lock()
        defer { lock.unlock() }
        return observation
    }
}

extension ScriptMachine {
    public mutating func finishSystemLoadTask(_ task: ScriptMachine) throws {
        guard phase == .waitingForSystemTask, task.systemTaskExitRequested,
              let rollback = systemLoadRollback, task.systemLoadTaskID == rollback.id,
              !task.completedLinkedLogJump else {
            throw ResourceError.rejected("system_task_exit_required")
        }
        if systemTaskEntryLabel.map(asciiLower) == "@@!config" {
            if let mode = try? task.storage.read("#SkipMode").integer, (0...1).contains(mode) {
                try storage.write("#SkipMode", .integer(mode))
            }
            storage.copyConfigurationValues(from: task.storage)
        }
        storage.configDisplayOverrides = task.storage.configDisplayOverrides
        storage.configDisplayNeedsHostUpdate = task.storage.configDisplayNeedsHostUpdate
        storage.configDisplayRefreshRequested = task.storage.configDisplayRefreshRequested
        storage.configDisplayRevision = task.storage.configDisplayRevision
        storage.configDisplayHostApplied = task.storage.configDisplayHostApplied
        storage.configDisplayHostAppliedKeys = task.storage.configDisplayHostAppliedKeys
        systemLoadRollback = nil
        systemTaskEntryLabel = nil
        if let resume = systemTaskResumeState {
            phase = resume.phase
            clickWaitRemaining = resume.clickWaitRemaining
            clickWaitInitial = resume.clickWaitInitial
        } else {
            phase = returnsToDialogueAfterLoad ? .waitingForEvent : .ready
        }
        systemTaskResumeState = nil
        returnsToDialogueAfterLoad = false
    }

    public mutating func restartAfterLinkedTitleReset(_ task: ScriptMachine,
                                                 titleCheckpoint: ScriptMachine,
                                                 firstStartup: ScriptMachine? = nil) throws {
        guard systemTaskEntryLabel.map(asciiLower) == "@@!reset", task.linkedTitleResetRequested,
              titleCheckpoint.canStartFromTitle else {
            throw ResourceError.rejected("confirmed_title_reset_requires_title_checkpoint")
        }
        var previous = self
        try previous.finishSystemLoadTask(task)
        var restored = titleCheckpoint
        if usesFirstTitleWindow {
            // The linked system task cannot own movie playback. Resume the
            // primary VM at the original startup reset label so it can
            // present the logo and restart BGM with new media handles.
            guard let initial = firstStartup, initial.usesFirstTitleWindow, initial.phase == .ready,
                  initial.program.document.source.relativePath == "data0.pack/startup.s",
                  initial.program.document.source.sha256 == "754a343bd5dd17442d38ad8d5ad358af026eceb87d0d8205e825834edfa55c7c"
            else { throw ResourceError.rejected("first_startup_checkpoint_unavailable") }
            let start = try initial.program.label("@@reset")
            guard initial.program.ancestors[start].isEmpty else { throw ResourceError.rejected("restart_target_inside_control_block") }
            restored = initial
            restored.storage.frames = [ScriptFrame(returnIndex: nil, entryLabel: "@@reset")]
            restored.transferControl(to: initial.program, at: start)
        }
        // Restore the actual title wait and its caller context. Only copy
        // persistent data across the boundary, leaving scene handles behind.
        restored.systemDataSaveTarget = previous.systemDataSaveTarget
        restored.saveSources = previous.saveSources
        restored.storage.sessionSaveNames = previous.storage.sessionSaveNames
        restored.storage.sessionSaveMetadata = previous.storage.sessionSaveMetadata
        restored.storage.sessionSaveThumbnails = previous.storage.sessionSaveThumbnails
        restored.storage.systemNameSlots = previous.storage.systemNameSlots
        if previous.saveWriteHeaderVersion == 11 || usesFirstTitleWindow {
            // Keep system scalars across a return to title, but retain title-local
            // object handles and callback results from the title checkpoint.
            for (key, binding) in previous.storage.system where key.first == 0x23 {
                guard !binding.elements.isEmpty,
                      binding.elements.allSatisfy({ $0.integer != nil }) ||
                      binding.elements.allSatisfy({ $0.typeName == "string" }) else { continue }
                restored.storage.system[key] = binding
            }
        } else {
            restored.storage.system = previous.storage.system
        }
        restored.storage.lineLogValues = previous.storage.lineLogValues
        restored.storage.fileLogValues = previous.storage.fileLogValues
        restored.storage.importedLabelHistory = previous.storage.importedLabelHistory
        restored.observedReadDialogueKeys = previous.observedReadDialogueKeys
        restored.researchEngineField98WriteCount = previous.researchEngineField98WriteCount
        restored.researchLastEngineField98Write = previous.researchLastEngineField98Write
        restored.storage.fontOverrides = previous.storage.fontOverrides
        restored.storage.configMessageOverrides = previous.storage.configMessageOverrides
        restored.storage.configMessageAlphaNeedsRendering = previous.storage.configMessageAlphaNeedsRendering
        restored.storage.configDisplayOverrides = previous.storage.configDisplayOverrides
        restored.storage.configDisplayNeedsHostUpdate = previous.storage.configDisplayNeedsHostUpdate
        restored.storage.configDisplayRefreshRequested = previous.storage.configDisplayRefreshRequested
        restored.storage.configDisplayRevision = previous.storage.configDisplayRevision
        restored.storage.configDisplayHostApplied = previous.storage.configDisplayHostApplied
        restored.storage.configDisplayHostAppliedKeys = previous.storage.configDisplayHostAppliedKeys
        restored.storage.actorVolumeOverrides = previous.storage.actorVolumeOverrides
        restored.storage.actorMuteOverrides = previous.storage.actorMuteOverrides
        restored.storage.configVoiceValues = previous.storage.configVoiceValues
        restored.storage.configVoiceModes = previous.storage.configVoiceModes
        if let skipMode = try? previous.storage.read("#SkipMode").integer {
            try restored.storage.write("#SkipMode", .integer(skipMode))
        }
        try restored.storage.validate()
        self = restored
    }

    /// Host recovery for a failed save restore. The failed guest task
    /// remains stopped so the caller can retain its diagnostics.
    package mutating func discardFailedSaveLoadTask(_ task: ScriptMachine) throws {
        guard phase == .waitingForSystemTask, task.phase == .stopped,
              task.failedSaveRestore,
              let rollback = systemLoadRollback, task.systemLoadTaskID == rollback.id else {
            throw ResourceError.rejected("failed_save_load_task_required")
        }
        _ = abortSystemLoad()
    }

    package mutating func abortSystemLoad() -> Bool {
        guard phase == .waitingForSystemTask else { return false }
        if let rollback = systemLoadRollback {
            storage.system = rollback.bindings
            storage.systemInputMask = rollback.mask
            storage.systemOutputMask = rollback.outputMask
            storage.systemPlayMode = rollback.mode
            storage.systemNameSlots = rollback.nameSlots
        }
        systemLoadRollback = nil
        systemTaskRequest = nil
        systemTaskEntryLabel = nil
        if let resume = systemTaskResumeState {
            phase = resume.phase
            clickWaitRemaining = resume.clickWaitRemaining
            clickWaitInitial = resume.clickWaitInitial
        } else {
            phase = returnsToDialogueAfterLoad ? .waitingForEvent : .ready
        }
        systemTaskResumeState = nil
        returnsToDialogueAfterLoad = false
        return true
    }

    public struct ScreenCaptureRequest: Sendable {
        package enum Scene: String, Encodable, Sendable {
            case suspendedPrimary, restoredCheckpoint
        }
        public let priority: Int32
        package let scene: Scene
        package let location: ScriptLocation
        let handle: UInt64
    }

    public struct TextInputRequest: Sendable {
        public let initialText: String
        public let title: String?
        public let prompt: String
        public let confirmLabel: String
        public let cancelLabel: String?
    }

    public mutating func supplyTextInput(_ text: String, confirmed: Bool) throws {
        guard phase == .waitingForTextInput, let request = textInputRequest else {
            throw ResourceError.rejected("text_input_not_pending")
        }
        guard confirmed || request.cancelLabel != nil, text.utf8.count <= 8192,
              !text.contains(where: { $0.isNewline || $0 == "\0" }) else {
            throw ResourceError.rejected("text_input_response_outside_profile")
        }
        var candidate = storage
        candidate.clearResultBindings()
        try candidate.resultInteger(confirmed ? 1 : 0)
        try candidate.resultString(text)
        storage = candidate
        textInputRequest = nil
        phase = .ready
    }

    public func systemTaskCaptureScene(for task: ScriptMachine) throws -> ScriptMachine {
        guard phase == .waitingForSystemTask, let rollback = systemLoadRollback, rollback.id == task.systemLoadTaskID,
              let request = task.screenCaptureRequest else {
            throw ResourceError.rejected("game_thread_capture_scene_unavailable")
        }
        if request.scene == .restoredCheckpoint {
            guard task.isLinkedLogTask, task.pendingMemoryCheckpointRestore == .temporary,
                  let staged = task.savedExecutionCandidate else {
                throw ResourceError.rejected("game_thread_capture_checkpoint_unavailable")
            }
            // Render a disposable snapshot. The menu can still fail before the host adopts the checkpoint.
            return try prepareSavedExecution(staged, maximumSteps: maximumSteps, retainFullTrace: false)
        }
        return try pausedSystemTaskScene()
    }

    package func pausedSystemTaskScene() throws -> ScriptMachine {
        guard phase == .waitingForSystemTask, systemLoadRollback != nil,
              let resume = systemTaskResumeState else {
            throw ResourceError.rejected("game_thread_capture_scene_unavailable")
        }
        var paused = self
        paused.phase = resume.phase
        paused.clickWaitRemaining = resume.clickWaitRemaining
        paused.clickWaitInitial = resume.clickWaitInitial
        return paused
    }

    public mutating func supplyScreenCapture(_ source: ScriptLocation, width: Int, height: Int) throws {
        guard phase == .waitingForScreenCapture, let request = screenCaptureRequest,
              var image = storage.images[request.handle],
              width == 1280, height == 720, source.byteOffset == 0,
              (1...8 * 1024 * 1024).contains(source.byteLength) else {
            throw ResourceError.rejected("invalid_game_thread_image_capture")
        }
        image.resource = source
        image.resourceName = nil
        image.isTheoraResource = false
        image.standaloneVideoDuration = nil
        image.resourceLoadLocation = request.location
        image.width = width
        image.height = height
        image.memberCount = 1
        image.selectedMember = nil
        image.motionStartTick = nil
        image.savedLayerTimeSnapshot = nil
        image.layerAuxiliaryFlags = Array(repeating: 1, count: 256)
        image.restoredMotionThreshold = nil
        image.restoredMotionRemainder = 0
        image.layerClockRemainder = 0
        image.boundImages.removeAll()
        image.boundImageNames.removeAll()
        image.clearedBoundImages.removeAll()
        image.extendedDefaultsPrepared = false
        image.extendedScalarValues.removeAll()
        image.hasExtendedContainerMetadata = false
        storage.images[request.handle] = image
        screenCaptureRequest = nil
        phase = .ready
    }

    public mutating func startSystemLoadTask() throws -> ScriptMachine {
        try startSystemLoadTask(interactiveFirstMenu: false)
    }

    package mutating func startSystemLoadTask(interactiveFirstMenu: Bool) throws -> ScriptMachine {
        guard phase == .waitingForSystemTask, let request = systemTaskRequest,
              var taskRepository = repository else {
            throw ResourceError.rejected("pending_system_task_required")
        }
        let startup = try taskRepository.load("sysstartup.s")
        // A single trip through all 15 save/load pages exceeds 15,000 steps.
        // Keep that limit per dispatch in runSystemLoadTask. A live menu can
        // service many user events under the primary player's lifetime cap.
        let interactive = interactiveFirstMenu && usesFirstTitleWindow && !retainFullTrace &&
            ["@@!save", "@@!load", "@@!config", "@@!log"].contains(asciiLower(request.entryLabel))
        var task = try ScriptMachine(program: startup, allowExperimental: true, entryLabel: request.entryLabel,
            maximumSteps: interactive ? maximumSteps : 15_000, maximumFrames: maximumFrames, repository: taskRepository,
            configuration: storage.configuration, imageLoader: imageLoader, imageMemberLookup: imageMemberLookup,
            imageExtendedValues: imageExtendedValues, imageMotionNames: imageMotionNames,
            imageMemoLines: imageMemoLines,
            imageLayerFlags: imageLayerFlags,
            imageLayerClockAdvance: imageLayerClockAdvance,
            saveTextureJPEGEncoder: saveTextureJPEGEncoder,
            retainFullTrace: retainFullTrace)
        task.storage.copyConfigurationValues(from: storage)
        task.storage.directSoundChannelCount = storage.directSoundChannelCount
        task.directSoundLockMilliseconds = directSoundLockMilliseconds
        task.storage.readOnlySystemBank = storage.readOnlySystemBank
        // FUN_006bca4c initializes these names in each native script thread;
        // the regular load menu also references _SelectSaveFilename.
        for (name, value) in [("_selectsavefilename", "SelectSaveData.svd"),
                              ("_backupsavefilename", "BackupSaveData.svd"),
                              ("_quicksavefilename", "QuickSaveData.svd")] {
            task.storage.global[Data(name.utf8)] = .init(elements: [.string(value)])
        }
        task.allowTitleQuit = allowTitleQuit && asciiLower(request.entryLabel) == "@@!quit"
        task.allowsLinkedTitleReset = asciiLower(request.entryLabel) == "@@!reset"
        task.storage.linkedPrimaryPlayMode = storage.systemPlayMode
        task.storage.linkedPrimaryInputMask = storage.systemInputMask
        task.storage.linkedPrimaryOutputMask = storage.systemOutputMask
        task.storage.linkedPrimaryFormCloseSaveFilename = storage.formCloseSaveFilename
        // FileLog registration and lock state belong to the running host.
        // Carry them into the system task alongside the current log values.
        recordFileLogLifecycle("system_task_parent", state: storage)
        task.storage.fileLogPaths = storage.fileLogPaths
        task.storage.fileLogLocked = storage.fileLogLocked
        task.storage.fileLogValues = storage.fileLogValues
        task.recordFileLogLifecycle("system_task_created", state: task.storage)
        task.storage.lineLogValues = storage.lineLogValues
        task.storage.syncDialogueLog(from: storage)
        if asciiLower(request.entryLabel) == "@@!log" {
            task.linkedLogJumpCheckpoints = logJumpCheckpoints
            task.storage.isLogMenu = true
        }
        task.storage.importedLabelHistory = storage.importedLabelHistory
        task.storage.sessionSaveNames = storage.sessionSaveNames
        task.storage.sessionSaveMetadata = storage.sessionSaveMetadata
        task.storage.sessionSaveThumbnails = storage.sessionSaveThumbnails
        task.storage.systemNameSlots = storage.systemNameSlots
        task.saveDirectory = saveDirectory
        task.inferSaveStateSeed = inferSaveStateSeed
        task.saveHeaderTemplate = saveHeaderTemplate
        task.saveWriteHeaderVersion = saveWriteHeaderVersion
        task.systemDataSaveTarget = systemDataSaveTarget
        task.inspectSaveRestoreBoundary = inspectSaveRestoreBoundary
        task.listNameLocale = listNameLocale
        task.savedMotionUpdateThreshold = savedMotionUpdateThreshold
        task.researchVideoSaveProfiles = researchVideoSaveProfiles
        task.saveSources = saveSources
        task.retainExperimentalSaveCandidate = retainExperimentalSaveCandidate
        task.allowResearchSkipFrameCandidate = allowResearchSkipFrameCandidate
        task.allowResearchSkipTimeCandidate = allowResearchSkipTimeCandidate
        let taskID = UUID()
        task.systemLoadTaskID = taskID
        systemLoadRollback = (taskID, storage.system, storage.systemInputMask, storage.systemOutputMask, storage.systemPlayMode, storage.systemNameSlots)
        systemTaskEntryLabel = request.entryLabel
        systemTaskRequest = nil
        return task
    }

    package mutating func startAutosaveLoadTask(slot: String) throws -> ScriptMachine {
        guard Self.isPrimaryAutosaveSlotName(slot), systemTaskRequest?.entryLabel == "@@!QuickLoad" else {
            throw ResourceError.rejected("autosave_load_task_requires_autosave_slot")
        }
        var task = try startSystemLoadTask()
        // Reuse the direct load flow with a per-task path. The normal quick slot
        // and the primary thread's bindings keep their original names.
        task.storage.global[Data("_selectsavefilename".utf8)] = .init(elements: [.string(slot)])
        return task
    }

    public mutating func runSystemLoadTask(_ task: inout ScriptMachine,
                                           streamPositions: [Int32: Int32] = [:],
                                           streamPans: [Int32: SavedStreamPanSample] = [:],
                                           streamVolumes: [Int32: SavedDelayedVolumeSample] = [:],
                                           streamRepeats: [Int32: SavedFiniteRepeatSample] = [:],
                                           displaySurfaces: [Int: Data] = [:],
                                           thumbnail: Data? = nil) throws {
        try runSystemLoadTask(&task, streamPositions: streamPositions, streamPans: streamPans,
            streamVolumes: streamVolumes, streamRepeats: streamRepeats, displaySurfaces: displaySurfaces,
            thumbnail: thumbnail, saveAudioSampler: nil)
    }

    package mutating func runSystemLoadTask(_ task: inout ScriptMachine,
                                           streamPositions: [Int32: Int32] = [:],
                                           streamPans: [Int32: SavedStreamPanSample] = [:],
                                           streamVolumes: [Int32: SavedDelayedVolumeSample] = [:],
                                           streamRepeats: [Int32: SavedFiniteRepeatSample] = [:],
                                           displaySurfaces: [Int: Data] = [:],
                                           thumbnail: Data? = nil,
                                           saveAudioSampler: (@Sendable (ScriptMachine) -> SystemSaveAudioObservation)?) throws {
        guard phase == .waitingForSystemTask, task.storage.linkedPrimaryPlayMode != nil,
              let rollback = systemLoadRollback, task.systemLoadTaskID == rollback.id else {
            throw ResourceError.rejected("linked_system_task_required")
        }
        task.storage.linkedPrimaryPlayMode = storage.systemPlayMode
        task.storage.linkedPrimaryInputMask = storage.systemInputMask
        task.storage.linkedPrimaryOutputMask = storage.systemOutputMask
        task.storage.linkedPrimaryFormCloseSaveFilename = storage.formCloseSaveFilename
        task.storage.systemNameSlots = storage.systemNameSlots
        // The primary machine is suspended while the task uses the shared svar table.
        task.storage.system = storage.system
        let saveSnapshot = self
        let audioObservation = SystemSaveAudioObservationBox()
        task.saveWriteHandler = { name, metadata, taskStorage, expectedSystemSHA256 in
            var writer = saveSnapshot
            var positions = streamPositions
            var seeks = [Int32: SavedStreamSeekSample]()
            var pans = streamPans
            var volumes = streamVolumes
            var repeats = streamRepeats
            if let saveAudioSampler {
                let observed = saveAudioSampler(saveSnapshot)
                audioObservation.store(observed)
                if let issue = observed.issue { throw ResourceError.rejected(issue) }
                writer.storage.soundChannels = observed.machine.storage.soundChannels
                positions = observed.positions
                seeks = observed.seeks
                pans = observed.pans
                volumes = observed.volumes
                repeats = observed.repeats
            }
            return try writer.publishSaveSlot(name, metadata: metadata, taskStorage: taskStorage,
                expectedSystemSHA256: expectedSystemSHA256, streamPositions: positions, streamSeeks: seeks, streamPans: pans,
                streamVolumes: volumes, streamRepeats: repeats,
                displaySurfaces: displaySurfaces, thumbnail: thumbnail)
        }
        defer {
            if let observed = audioObservation.load() {
                storage.soundChannels = observed.machine.storage.soundChannels
            }
            systemDataSaveTarget = task.systemDataSaveTarget
            storage.system = task.storage.system
            storage.systemNameSlots = task.storage.systemNameSlots
            storage.sessionSaveNames = task.storage.sessionSaveNames
            storage.sessionSaveMetadata = task.storage.sessionSaveMetadata
            storage.sessionSaveThumbnails = task.storage.sessionSaveThumbnails
            saveSources = task.saveSources
            storage.syncDialogueLog(from: task.storage)
            if let mask = task.storage.linkedPrimaryInputMask { storage.systemInputMask = mask }
            if let mask = task.storage.linkedPrimaryOutputMask { storage.systemOutputMask = mask }
            if let mode = task.storage.linkedPrimaryPlayMode { storage.systemPlayMode = mode }
        }
        try task.run(stepQuota: 15_000)
    }

    public struct SystemTaskRequest: Sendable {
        public let entryLabel: String
        public let source: ScriptLocation
    }
}

extension ScriptMachine {
    package struct PersistentStateObservation: Encodable {
        let variables: [String: String]
        let fileLog: [String: Int32]
        let labelLog: [String: Int32]
        let flags: [String: Int32]
        let readCount: Int
        let extraAvailable: Bool
        let streamSources: [String]
    }

    package func persistentStateObservation() throws -> PersistentStateObservation {
        let encoder = JSONEncoder()
        var variables: [String: String] = [:]
        for (name, binding) in storage.system {
            let values = binding.elements.map { value -> String in
                switch value {
                case .integer(let number): return "i" + String(number)
                case .string(let text): return "s" + text
                case .object: return "object"
                }
            }
            variables[name.sha256Hex] = try encoder.encode(values).sha256Hex
        }
        var flags: [String: Int32] = [:]
        for key in ["#spopenflag", "#k_clearflag", "#r_clearflag", "#kr_clearflag", "#m_clearflag", "#skipmode"] {
            flags[key] = try? storage.read(key).integer
        }
        return PersistentStateObservation(variables: variables,
            fileLog: Dictionary(uniqueKeysWithValues: storage.fileLogValues.map { ($0.key.sha256Hex, $0.value) }),
            labelLog: Dictionary(uniqueKeysWithValues: storage.lineLogValues.map { ($0.key.sha256Hex, $0.value) }),
            flags: flags, readCount: observedReadDialogueKeys.count,
            extraAvailable: titleButtons.keys.contains { titleButtonTarget($0) == "@@!extra" },
            streamSources: activeStreamPlaybackSnapshots.values.compactMap { $0.source?.sourceSHA256 }.sorted())
    }
}
