import Foundation

package struct SystemTaskExitClockResetCandidate: Encodable, Sendable {
    package let taskEntryLabel: String
    package let pendingSkipTicksBeforeReset: Int32
    package let engineZeroClockBeforeReset: Int32?
    package let nativeResetOffsets: [String]
    package let unmodeledFrameCounterOffset: String
    package let status: EvidenceStatus = .inferred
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
        restored.storage.snowCameraTextureFilterProfileEnabled = previous.storage.snowCameraTextureFilterProfileEnabled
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
              source.byteOffset == 0,
              (1...8 * 1024 * 1024).contains(source.byteLength) else {
            throw ResourceError.rejected("invalid_game_thread_image_capture")
        }
        let size = try Self.logicalCanvasSize(configuration: storage.configuration)
        guard width == Int(size.x), height == Int(size.y) else {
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

    public mutating func startSystemLoadTask() throws -> ScriptMachine {
        guard phase == .waitingForSystemTask, let request = systemTaskRequest,
              var taskRepository = repository else {
            throw ResourceError.rejected("pending_system_task_required")
        }
        let startup = try taskRepository.load("sysstartup.s")
        // The Snow title's populated autosave page reaches the sound reset
        // loop in common.s:624 at step 15,000, after confirming the slot.
        // Keep each run chunk bounded, allowing one more chunk for Load only.
        let snowLoad = asciiLower(request.entryLabel) == "@@!load" &&
            startup.document.source.sha256 == "3bf2faefd8b7c468560cf329d9cbdd006ad25c3df01c9e2cff2dbdb9ef887edf"
        var task = try ScriptMachine(program: startup, allowExperimental: true, entryLabel: request.entryLabel,
            maximumSteps: snowLoad ? 30_000 : 15_000, maximumFrames: maximumFrames, repository: taskRepository,
            configuration: storage.configuration, imageLoader: imageLoader, imageMemberLookup: imageMemberLookup,
            imageExtendedValues: imageExtendedValues, imageMotionNames: imageMotionNames,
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
        task.storage.linkedPrimaryLockMask = storage.systemLockMask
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
                                           thumbnail: Data? = nil,
                                           yieldAfterSavePublication: Bool = false,
                                           savePublicationYieldConsumed: Bool = false) throws {
        guard phase == .waitingForSystemTask, task.storage.linkedPrimaryPlayMode != nil,
              let rollback = systemLoadRollback, task.systemLoadTaskID == rollback.id else {
            throw ResourceError.rejected("linked_system_task_required")
        }
        task.storage.linkedPrimaryPlayMode = storage.systemPlayMode
        task.storage.linkedPrimaryLockMask = storage.systemLockMask
        task.storage.linkedPrimaryInputMask = storage.systemInputMask
        task.storage.linkedPrimaryOutputMask = storage.systemOutputMask
        task.storage.linkedPrimaryFormCloseSaveFilename = storage.formCloseSaveFilename
        task.storage.systemNameSlots = storage.systemNameSlots
        // The primary machine is suspended while the task uses the shared svar table.
        task.storage.system = storage.system
        let saveSnapshot = self
        task.saveWriteHandler = { name, metadata, taskStorage, expectedSystemSHA256 in
            var writer = saveSnapshot
            return try writer.publishSaveSlot(name, metadata: metadata, taskStorage: taskStorage,
                expectedSystemSHA256: expectedSystemSHA256, streamPositions: streamPositions, streamPans: streamPans,
                streamVolumes: streamVolumes, streamRepeats: streamRepeats,
                displaySurfaces: displaySurfaces, thumbnail: thumbnail)
        }
        defer {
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
        var lastSkipTimeConsumption: String?
        var lastSystemTaskRunChunk: String?
        let taskEntry = systemTaskEntryLabel.map(asciiLower)
        repeat {
            let runStartStep = task.playbackStatus.steps
            let runStartPhase = task.phase.rawValue
            let allowSkipAtRunStart = task.allowResearchSkipTimeCandidate
            try task.run(stepQuota: yieldAfterSavePublication ? 1 : 15_000)
            lastSystemTaskRunChunk = "steps=\(runStartStep)..\(task.playbackStatus.steps)" +
                ":phase=\(runStartPhase)->\(task.phase.rawValue)" +
                ":allow_skip=\(allowSkipAtRunStart ? 1 : 0)->\(task.allowResearchSkipTimeCandidate ? 1 : 0)"
            let pending = task.pendingResearchSkipTime
            let quickSavePublication = task.lastSlotPublicationDiagnostic
            let committedQuickSave = taskEntry == "@@!quicksave" && task.lastSaveWriteIssue == nil &&
                quickSavePublication.map {
                    ["saveWriteHandler", "primarySaveRequest"].contains($0.path) &&
                        $0.result == "save_slot_write_candidate" &&
                        asciiLower($0.slotName).hasPrefix("quicksavedata") &&
                        asciiLower($0.slotName).hasSuffix(".svd")
                } == true
            let confirmedQuickLoadCancellation = taskEntry == "@@!quickload" &&
                task.researchConfirmedQuickLoadCancel && task.lastSaveWriteIssue == nil &&
                task.lastSlotPublicationDiagnostic.map(\.result) == nil
            let confirmedQuickLoadNoSlotExit = taskEntry == "@@!quickload" &&
                task.researchQuickLoadMissingSlotExitCandidate && !task.researchConfirmedQuickLoadCancel &&
                task.lastSaveWriteIssue == nil && task.lastSlotPublicationDiagnostic.map(\.result) == nil
            let confirmedTitleQuitCancellation = taskEntry == "@@!quit" && task.allowTitleQuit &&
                task.researchConfirmedTitleQuitCancellation && !task.titleQuitShutdownRequested &&
                task.lastSaveWriteIssue == nil && task.lastSlotPublicationDiagnostic.map(\.result) == nil
            let confirmedTitleQuitTermination = taskEntry == "@@!quit" && task.allowTitleQuit &&
                task.titleQuitShutdownRequested && task.lastSaveWriteIssue == nil &&
                task.lastSlotPublicationDiagnostic.map(\.result) == nil
            let publishedNormalSaveCandidate = yieldAfterSavePublication && !savePublicationYieldConsumed &&
                taskEntry == "@@!save" && !task.systemTaskExitRequested && task.lastSaveWriteIssue == nil &&
                task.lastSlotPublicationDiagnostic.map {
                    $0.path == "saveWriteHandler" && $0.result == "save_slot_write_candidate"
                } == true
            if publishedNormalSaveCandidate {
                if task.phase != .stopped && task.phase != .finished {
                    FileHandle.standardError.write(Data(
                        "system_task_save_publication_yield=1 entry=@@!Save phase=\(task.phase.rawValue) steps=\(task.playbackStatus.steps)\n".utf8))
                    return
                }
                FileHandle.standardError.write(Data(
                    "system_task_save_publication_yield_blocked=1 entry=@@!Save phase=\(task.phase.rawValue) steps=\(task.playbackStatus.steps) stop=\(task.stopReason ?? "none")\n".utf8))
            }
            let readyToLeavePublishedSave = taskEntry == "@@!save" && task.phase == .waitingForEvent &&
                !task.systemTaskExitRequested && task.saveMenuButtons.count > 0 && task.lastSaveWriteIssue == nil &&
                task.lastSlotPublicationDiagnostic.map {
                    $0.path == "saveWriteHandler" && $0.result == "save_slot_write_candidate"
                } == true
            if readyToLeavePublishedSave {
                // Yield at the ordinary Save menu's post-publication wait so
                // the host can dispatch its recorded Escape before the bounded
                // task machine consumes the remaining menu loop steps.
                return
            }
            if task.phase == .finished, task.systemTaskExitRequested, confirmedTitleQuitTermination {
                // OnQuit.s reached its verified application-exit callback. Preserve
                // the child clock state for the terminal report; there is no parent
                // continuation to reset or resume.
                return
            }
            if task.phase == .finished, task.systemTaskExitRequested,
               let taskEntry, (["@@!save", "@@!load", "@@!config"].contains(taskEntry) ||
                committedQuickSave || confirmedQuickLoadCancellation || confirmedQuickLoadNoSlotExit ||
                confirmedTitleQuitCancellation) {
                // Static evidence verifies the embedded-PE 0x17 child-exit
                // handler at outer EXE offsets 3687740/86 and 3472837/24:
                // reset +0x50 child, then post restore to +0x4c parent.
                // Mapping linked task exits to that handler is inferred.
                // QuickSave additionally requires a successful QuickSaveData*.svd
                // publication receipt; an exit or failed/cancelled save alone
                // must not clear the child clock boundary.
                // QuickLoad is admitted only after the supported negative
                // confirmation callback was actually dispatched and no slot
                // write occurred. The separate no-slot candidate is set only
                // after the isolated inventory has been checked empty.
                // Title Quit cancellation is admitted only after its unique No
                // callback was dispatched and the Quit script did not request
                // application termination. A confirmed Quit follows the separate
                // terminal path above and never resets or resumes the child clock.
                task.systemTaskExitClockResetCandidate = .init(taskEntryLabel: taskEntry,
                    pendingSkipTicksBeforeReset: pending,
                    engineZeroClockBeforeReset: task.storage.engineField98,
                    nativeResetOffsets: ["+0x98", "+0xa0"],
                    unmodeledFrameCounterOffset: "+0x9c")
                task.storage.researchSkipTime = 0
                task.storage.engineField98 = 0
                return
            }
            guard pending > 0, task.phase != .stopped else { return }
            let finiteWait = task.phase == .waiting && (task.clickWaitRemaining ?? -1) >= 0
            let untimedEvent = task.phase == .waitingForEvent && task.timedStopRequest == nil
            guard pending <= 60_000, finiteWait || untimedEvent else {
                let taskLocation = task.playbackStatus.currentLocation
                    .map { "\($0.sourceFile):\($0.lineNumber)" } ?? "none"
                let parentLocation = playbackStatus.currentLocation
                    .map { "\($0.sourceFile):\($0.lineNumber)" } ?? "none"
                let publication = task.lastSlotPublicationDiagnostic
                let saveIssueCode = task.lastSaveWriteIssue.map {
                    String($0.split(separator: ":", maxSplits: 1).first ?? Substring($0))
                } ?? "none"
                let fields = [
                    "entry=\(systemTaskEntryLabel ?? "none")",
                    "task_phase=\(task.phase.rawValue)",
                    "task_exit_requested=\(task.systemTaskExitRequested ? 1 : 0)",
                    "task_at=\(taskLocation)",
                    "save_handler=\(task.saveWriteHandler == nil ? 0 : 1)",
                    "save_write_issue=\(saveIssueCode)",
                    "slot_publication_path=\(publication?.path ?? "none")",
                    "slot_publication_name=\(publication?.slotName ?? "none")",
                    "slot_publication_result=\(publication?.result ?? "none")",
                    "slot_publication_sha256=\(publication?.slotSHA256 ?? "none")",
                    "pending=\(pending)",
                    "allow_skip_candidate=\(task.allowResearchSkipTimeCandidate ? 1 : 0)",
                    "last_run=\(lastSystemTaskRunChunk ?? "none")",
                    "last_accum=\(task.lastResearchSkipTimeAccumulation ?? "none")",
                    "last_enable=\(task.lastResearchSkipTimeCandidateEnable ?? "none")",
                    "last_consume=\(lastSkipTimeConsumption ?? "none")",
                    "parent_phase=\(phase.rawValue)",
                    "parent_at=\(parentLocation)",
                    "parent_pending=\(storage.researchSkipTime)",
                    "parent_engine98=\(storage.engineField98 ?? -1)",
                ].joined(separator: ":")
                throw ResourceError.rejected("system_task_skip_clock_boundary_unsupported:\(fields)")
            }
            // Sample one headless task frame. The native zero flag suppresses
            // its base tick before the accumulated skip time is consumed.
            let ticks: Int32
            let consumptionLocation = task.playbackStatus.currentLocation
                .map { "\($0.sourceFile):\($0.lineNumber)" } ?? "none"
            let consumptionPhase = task.phase.rawValue
            let pendingBeforeConsumption = task.pendingResearchSkipTime
            let consumedBefore = task.researchSkipTimeConsumed
            if task.researchZeroWaitClockPending {
                ticks = try task.consumeResearchWaitZeroClock(hostTicks: 1, allowUntimedEventFrame: true,
                                                              allowLinkedSystemTask: true)
            } else {
                ticks = try task.consumeResearchSkipTime(hostTicks: 1, allowLinkedSystemTask: true)
            }
            lastSkipTimeConsumption = "\(consumptionLocation):phase=\(consumptionPhase)" +
                ":pending_before=\(pendingBeforeConsumption):host_ticks=1:effective_ticks=\(ticks)" +
                ":consumed_delta=\(task.researchSkipTimeConsumed - consumedBefore)" +
                ":pending_after=\(task.pendingResearchSkipTime)"
            if finiteWait { try task.advanceClickWait(ticks: ticks) }
            try task.advancePlacementClock(ticks: ticks)
        } while task.phase == .ready
    }

    public struct SystemTaskRequest: Sendable {
        public let entryLabel: String
        public let source: ScriptLocation
    }
}
