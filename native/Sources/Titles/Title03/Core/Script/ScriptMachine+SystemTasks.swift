import Foundation

private final class LocalResearchCheckpointTransfer: @unchecked Sendable {
    private let lock = NSLock()
    private var candidate: Data?
    private var issue: String?

    func store(candidate: Data?, issue: String?) {
        lock.lock()
        self.candidate = candidate
        self.issue = issue
        lock.unlock()
    }

    func snapshot() -> (candidate: Data?, issue: String?) {
        lock.lock()
        defer { lock.unlock() }
        return (candidate, issue)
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
                                                     titleCheckpoint: ScriptMachine) throws {
        guard systemTaskEntryLabel.map(asciiLower) == "@@!reset", task.linkedTitleResetRequested,
              titleCheckpoint.canStartFromTitle else {
            throw ResourceError.rejected("confirmed_title_reset_requires_title_checkpoint")
        }
        var previous = self
        try previous.finishSystemLoadTask(task)
        var restored = titleCheckpoint
        // Restore the actual title wait and its caller context. Only copy
        // persistent data across the boundary, leaving scene handles behind.
        restored.systemDataSaveTarget = previous.systemDataSaveTarget
        restored.saveSources = previous.saveSources
        restored.storage.sessionSaveNames = previous.storage.sessionSaveNames
        restored.storage.sessionSaveMetadata = previous.storage.sessionSaveMetadata
        restored.storage.sessionSaveThumbnails = previous.storage.sessionSaveThumbnails
        restored.storage.systemNameSlots = previous.storage.systemNameSlots
        restored.storage.lineLogValues = previous.storage.lineLogValues
        restored.storage.fileLogValues = previous.storage.fileLogValues
        restored.storage.importedLabelHistory = previous.storage.importedLabelHistory
        restored.observedReadDialogueKeys = previous.observedReadDialogueKeys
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
            case suspendedPrimary, restoredCheckpoint, activeImageBinding, title03Effect
        }
        struct Binding: Sendable {
            let slot: Int32
            let path: String
        }
        public let priority: Int32
        package let scene: Scene
        package let location: ScriptLocation
        let handle: UInt64
        var binding: Binding? = nil

        package var imageBindingTarget: (handle: UInt64, slot: Int32)? {
            binding.map { (handle, $0.slot) }
        }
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
              request.binding == nil,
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
        image.extendedDefaultsPrepared = false
        image.extendedScalarValues.removeAll()
        image.hasExtendedContainerMetadata = false
        storage.images[request.handle] = image
        screenCaptureRequest = nil
        phase = .ready
    }

    package func activeScreenCaptureScene() throws -> ScriptMachine {
        guard phase == .waitingForScreenCapture, let request = screenCaptureRequest,
              request.scene == .activeImageBinding || request.scene == .title03Effect else {
            throw ResourceError.rejected("active_screen_capture_not_pending")
        }
        var scene = self
        scene.screenCaptureRequest = nil
        scene.phase = .ready
        return scene
    }

    package mutating func finishTitle03EffectCapture(_ png: Data?) throws {
        guard phase == .waitingForScreenCapture, screenCaptureRequest?.scene == .title03Effect else {
            throw ResourceError.rejected("title03_effect_capture_not_pending")
        }
        if let png {
            guard (1...8 * 1024 * 1024).contains(png.count), InventoryScanner.signature(png) == "PNG" else {
                throw ResourceError.rejected("invalid_title03_effect_capture")
            }
        }
        replayEffectSurface = png
        screenCaptureRequest = nil
        phase = .ready
    }

    package mutating func supplyActiveImageBindingCapture(_ png: Data, width: Int, height: Int) throws {
        guard phase == .waitingForScreenCapture, let request = screenCaptureRequest,
              request.scene == .activeImageBinding, let binding = request.binding,
              var image = storage.images[request.handle], width == 1280, height == 720,
              (1...8 * 1024 * 1024).contains(png.count), InventoryScanner.signature(png) == "PNG" else {
            throw ResourceError.rejected("invalid_active_scene_image_binding_capture")
        }
        let name = "active-scene-capture.png"
        let digest = png.sha256Hex
        let location = ScriptLocation(sourceFile: name, sourceSHA256: digest, byteOffset: 0,
                                      byteLength: png.count, rangeSHA256: digest, lineNumber: 1)
        let existing = storage.savedTextureData.filter { $0.key.sourceFile == name }
        guard existing[location] != nil || (existing.count < 8 && png.count <= 32 * 1024 * 1024 -
              existing.values.reduce(0, { $0 + $1.count })) else {
            throw ResourceError.rejected("active_scene_image_binding_capture_limit")
        }
        storage.savedTextureData[location] = png
        image.boundImages[binding.slot] = location
        image.boundImageNames[binding.slot] = binding.path
        storage.images[request.handle] = image
        screenCaptureRequest = nil
        phase = .ready
    }

    public mutating func startSystemLoadTask() throws -> ScriptMachine {
        guard phase == .waitingForSystemTask, let request = systemTaskRequest,
              var taskRepository = repository else {
            throw ResourceError.rejected("pending_system_task_required")
        }
        let startup = try taskRepository.load("sysstartup.s")
        var task = try ScriptMachine(program: startup, allowExperimental: true, entryLabel: request.entryLabel,
            maximumSteps: 15_000, maximumFrames: maximumFrames, repository: taskRepository,
            configuration: storage.configuration, imageLoader: imageLoader, imageMemberLookup: imageMemberLookup,
            imageExtendedValues: imageExtendedValues, imageMotionNames: imageMotionNames,
            imageLayerFlags: imageLayerFlags,
            imageLayerClockAdvance: imageLayerClockAdvance,
            saveTextureJPEGEncoder: saveTextureJPEGEncoder,
            retainFullTrace: retainFullTrace)
        task.coverageSourceFile = coverageSourceFile
        task.captureSourceVisits = captureSourceVisits
        task.nativeCommandProfile = nativeCommandProfile
        if let researchTGeneratorSeed {
            let digest = try task.installResearchTGeneratorRandomTable(seed: researchTGeneratorSeed)
            FileHandle.standardError.write(Data(
                "research_system_task_tgenerator_table_seed=\(researchTGeneratorSeed) count=1024 sha256=\(digest)\n".utf8))
        }
        task.hasVerifiedUniformABMPCanvas = hasVerifiedUniformABMPCanvas
        task.storage.copyConfigurationValues(from: storage)
        task.storage.directSoundChannelCount = storage.directSoundChannelCount
        task.directSoundLockMilliseconds = directSoundLockMilliseconds
        task.includeResearchSceneObjectInventory = includeResearchSceneObjectInventory
        task.captureTitle03LocalResearchCheckpoint = captureTitle03LocalResearchCheckpoint
        task.researchLocalCheckpointSystemDataSHA256 = researchLocalCheckpointSystemDataSHA256
        task.localMenuPredecessor = localMenuPredecessor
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
        task.storage.fileLogValues = storage.fileLogValues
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
        task.storage.localResearchCheckpointMenuSlots = storage.localResearchCheckpointMenuSlots
        if asciiLower(request.entryLabel) == "@@!quickload",
           let key = task.localQuickSelection {
            task.storage.selectedLocalResearchCheckpointMenuSlot = key
        }
        task.storage.systemNameSlots = storage.systemNameSlots
        task.saveDirectory = saveDirectory
        task.inferSaveStateSeed = inferSaveStateSeed
        task.saveHeaderTemplate = saveHeaderTemplate
        task.systemDataSaveTarget = systemDataSaveTarget
        task.inspectSaveRestoreBoundary = inspectSaveRestoreBoundary
        task.listNameLocale = listNameLocale
        task.savedMotionUpdateThreshold = savedMotionUpdateThreshold
        task.researchVideoSaveProfiles = researchVideoSaveProfiles
        task.saveSources = saveSources
        task.activeLegacyV5DonorSourceName = activeLegacyV5DonorSourceName
        task.researchDirectSoundLockRangeCandidateEnabled = researchDirectSoundLockRangeCandidateEnabled
        task.retainExperimentalSaveCandidate = retainExperimentalSaveCandidate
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
        task.storage.selectedLocalResearchCheckpointMenuSlot = nil
        task.storage.global[Data("_selectsavefilename".utf8)] = .init(elements: [.string(slot)])
        return task
    }

    public mutating func runSystemLoadTask(_ task: inout ScriptMachine,
                                           streamPositions: [Int32: Int32] = [:],
                                           streamPans: [Int32: SavedStreamPanSample] = [:],
                                           streamVolumes: [Int32: SavedDelayedVolumeSample] = [:],
                                           streamCurrentVolumes: [Int32: Int32] = [:],
                                           streamRepeats: [Int32: SavedFiniteRepeatSample] = [:],
                                           displaySurfaces: [Int: Data] = [:],
                                           thumbnail: Data? = nil) throws {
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
        if ["@@!save", "@@!quicksave"].contains(asciiLower(systemTaskEntryLabel ?? "")) {
            task.sourceCoveragePrimarySnapshotAtSaveStart = saveSnapshot.sourceCoverageSnapshotForSaveTask()
        }
        if includeResearchSceneObjectInventory {
            task.saveWriterSourceSceneObjectInventory = saveSnapshot.researchSceneObjectInventory
        }
        let localCheckpointTransfer = LocalResearchCheckpointTransfer()
        task.saveWriteHandler = { name, metadata, taskStorage, expectedSystemSHA256 in
            var writer = saveSnapshot
            do {
                let publication = try writer.publishSaveSlot(name, metadata: metadata, taskStorage: taskStorage,
                    expectedSystemSHA256: expectedSystemSHA256, streamPositions: streamPositions, streamPans: streamPans,
                    streamVolumes: streamVolumes, streamCurrentVolumes: streamCurrentVolumes,
                    streamRepeats: streamRepeats,
                    displaySurfaces: displaySurfaces, thumbnail: thumbnail)
                localCheckpointTransfer.store(candidate: writer.title03LocalResearchCheckpointCandidate,
                    issue: writer.title03LocalResearchCheckpointIssue)
                return publication
            } catch {
                localCheckpointTransfer.store(candidate: writer.title03LocalResearchCheckpointCandidate,
                    issue: writer.title03LocalResearchCheckpointIssue)
                throw error
            }
        }
        defer {
            let localCheckpoint = localCheckpointTransfer.snapshot()
            if localCheckpoint.candidate != nil || localCheckpoint.issue != nil {
                title03LocalResearchCheckpointCandidate = localCheckpoint.candidate
                title03LocalResearchCheckpointIssue = localCheckpoint.issue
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
