import Foundation

extension ScriptMachine {
    mutating func requestDraw(_ step: inout ScriptStep) throws {
        let record = step.record
        if !record.fields.isEmpty { try record.arity(1) }
        let value = record.fields.isEmpty ? ScriptValue.integer(1) : try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_draw_operand")
        guard let count = value.integer else { throw ResourceError.rejected("draw_requires_integer") }
        // 0x6bc98c stores the request, clamped to at least one.
        step.storage.drawRequestCount = max(1,count)
        if scheduleObservedWindowSkipDraws && liveDialogueSkipIsActive {
            let (total, overflow) = windowSkipRequestedDrawFrames.addingReportingOverflow(Int64(max(1, count)))
            guard !overflow else { throw ResourceError.rejected("window_skip_draw_count_overflow") }
            windowSkipRequestedDrawFrames = total
        }
        step.action = "draw_request_candidate"
        if researchStopAtDrawBoundary || (scheduleObservedWindowSkipDraws && liveDialogueSkipIsActive) ||
            (allowResearchSkipTimeCandidate && step.storage.researchSkipTime > 0) {
            recordDrawSchedulerAudit("draw_request", location: record.location, owner: "requestDraw",
                details: ["requestedCount": max(1, count), "pendingSkipTicks": step.storage.researchSkipTime])
            // 0x6ac45f stops the native dispatch loop when +0x94 is positive.
            // The next frame and its audio effects remain unmodelled.
            phase = .waitingForFrame
        }
    }

    mutating func waitForCallback(_ step: inout ScriptStep) throws {
        let record = step.record
        let timed = record.fields.count == 3
        if !timed { try record.arity(1) }
        guard stopCallback == nil else {
            throw ResourceError.rejected("nested_stop_outside_profile")
        }
        let callback = try program.label(step.callLabel())
        guard program.ancestors[callback].isEmpty else {
            throw ResourceError.rejected("stop_callback_inside_control_block")
        }
        try step.storage.initializeButtonRegisters()
        if timed {
            let ticks = try (1...2).map { slot in
                let value = try ScriptExpression.parse(record.field(slot)).readOnly(in: step.storage, rejectingMutation: "mutating_stop_duration")
                guard let integer = value.integer, (0...60_000).contains(integer) else {
                    throw ResourceError.rejected("timed_stop_duration_outside_profile")
                }
                return integer
            }
            // 0x6b0055 changes a zero primary operand to an indefinite wait.
            timedStopRequest = (ticks[0] == 0 ? -1 : ticks[0], ticks[1])
        }
        stopCallback = callback
        phase = .waitingForEvent
        step.action = timed ? "timed_stop_callback_wait_candidate" : "stop_callback_wait_candidate"
    }

    mutating func waitForInput(_ step: inout ScriptStep, command: String) throws {
        let record = step.record
        if command == "wait" {
            try record.arity(1)
            guard !(try record.field(0)).isEmpty else {
                throw ResourceError.rejected("timed_wait_requires_integer")
            }
        }
        guard record.fields.count <= 2 else { throw ResourceError.rejected("click_wait_arity") }
        var countdown: Int32 = -1
        if !record.fields.isEmpty, !(try record.field(0)).isEmpty {
            let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_wait_operand_outside_profile")
            guard let integer = value.integer else { throw ResourceError.rejected("click_wait_requires_integer") }
            countdown = max(-1,integer)
        }
        if record.fields.count == 2, !(try record.field(1)).isEmpty {
            let value = try record.readOperand(1, in: step.storage, rejectingMutation: "mutating_wait_operand_outside_profile")
            guard let integer = value.integer, integer >= 0 else {
                throw ResourceError.rejected("click_wait_requires_integer")
            }
        }
        try step.storage.setClickResult(0)
        if command == "wait" {
            // 0x6b1903 clears ResultClkInt; 0x6b195f only enters mode 3 for positive durations.
            if countdown > 0 {
                clickWaitRemaining = countdown
                phase = .waiting
            }
            step.action = "timed_wait_candidate"
        } else {
            clickWaitRemaining = countdown
            clickWaitInitial = countdown
            phase = .waiting
            step.action = "click_wait_enter_candidate"
        }
    }

    mutating func updateEnabledOrExit(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        if allowTitleQuit, systemLoadTaskID != nil, Self.isTitleQuitCompletion(record.location),
           entryScope == [ScriptStorage.systemHandle] {
            try record.arity(0)
            titleQuitShutdownRequested = true
            systemTaskExitRequested = true
            phase = .finished
            step.action = "title_quit_shutdown_requested"
            return
        }
        if cleanShutdownInProgress, Self.isStartupCleanupSite(record.location, line: 39),
           entryScope == [ScriptStorage.systemHandle] {
            try record.arity(0)
            // The host is already closing after running the startup cleanup entry.
            cleanShutdownInProgress = false
            step.storage.soundChannels.removeAll()
            step.storage.directSoundChannels.removeAll()
            step.storage.timers.removeAll()
            phase = .finished
            step.action = "clean_shutdown_finished"
            return
        }
        if record.fields.count == 1,
           let handle = entryScope.first, entryScope.count == 1 {
            if step.storage.buttonResources[handle] != nil {
                let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_button_enable_operand")
                guard let integer = value.integer, integer != 0 else {
                    throw ResourceError.rejected("button_enable_operand_outside_profile")
                }
                guard !step.storage.unknownSavedButtonText.contains(handle) else {
                    throw ResourceError.rejected("saved_button_text_unverified")
                }
                // 0x6c7a8a chooses the immediate virtual method for
                // nonzero; TButtonLib's slot calls 0x5ab98c without
                // selecting an enable motion.
                step.storage.enabledButtons.insert(handle)
                step.action = "button_enable_immediate_candidate"
                return
            }
            if var image = step.storage.images[handle] {
                let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_image_enable_operand")
                guard let integer = value.integer, integer != 0 else {
                    throw ResourceError.rejected("image_enable_operand_outside_profile")
                }
                image.enabled = true
                image.savedDrawGate = nil
                step.storage.images[handle] = image
                step.action = "image_enable_immediate_candidate"
                return
            }
        }
        try record.arity(0)
        if entryScope.count == 1,
           let handle = entryScope.first, var bar = step.storage.bars[handle] {
            let verticalLog = isLinkedLogTask && bar.resourceLoadMode == 1
            let childSlot = verticalLog ? 0 : 2
            // The fixed type-9 handler calls VMT +0x24 on all three
            // TImageScrollBar child images. Its slot writes draw gates;
            // this script state does not depend on preview metadata.
            // Keep optional *Enable indices only for the CLI scene
            // preview, where they remain a rendering candidate.
            if bar.resources.count == 3,
               let track = bar.resources[1], let child = bar.resources[childSlot],
               let trackNames = imageMotionNames?(track), let childNames = imageMotionNames?(child) {
                let trackEnable = motionIndex("*Enable", in: trackNames)
                let childEnable = motionIndex("*Enable", in: childNames)
                if trackEnable >= 0, childEnable >= 0 {
                    bar.trackEnableMotion = trackEnable
                    if verticalLog { bar.thumbEnableMotion = childEnable }
                    else { bar.progressEnableMotion = childEnable }
                }
            }
            bar.enabled = true
            step.storage.bars[handle] = bar
            step.action = "bar_enable_child_draw_gates_candidate"
            return
        }
        if entryScope.count == 1,
           let handle = entryScope.first, let timer = step.storage.timers[handle] {
            // inferred: second title Script\Title\main.s:172-173 enables a
            // timer that was just given interval 0. The callback takes one
            // tick before it is due (see dispatchDueTimer).
            guard timer.interval > 0 || (step.storage.isTitle02 && timer.interval == 0),
                  timer.callback != nil, timer.argument.isEmpty else {
                throw ResourceError.rejected("timer_enable_outside_profile")
            }
            // 0x6ac823 sets the underlying enable byte.
            step.storage.timers[handle]?.enabled = true
            step.action = "timer_enable_candidate"
            return
        }
        if entryScope.count == 1,
           let handle = entryScope.first, var message = step.storage.messages[handle] {
            // 0x67e67c / 0x67e6a4 forward disable / enable to all message components.
            // TMessageLib::Enable (0x50136c) calls TImageLib::Enable (0x4fcd54), selecting
            // *Enable on the disabled-to-enabled edge (0x4fcda4).
            if !message.enabled, let resource = message.background, let names = imageMotionNames?(resource) {
                let index = motionIndex("*Enable", in: names)
                if index >= 0 {
                    message.selectNativeBackgroundMotion(index, at: step.storage.visualTicks,
                        rowFlags: imageLayerFlags?(resource, index))
                }
            }
            message.enabled = true
            step.storage.messages[handle] = message
            step.action = "message_enable_candidate"
            return
        }
        if let handle = entryScope.first,
           entryScope.count == 1, step.storage.buttons.contains(handle) {
            guard !step.storage.unknownSavedButtonText.contains(handle) else {
                throw ResourceError.rejected("saved_button_text_unverified")
            }
            if step.storage.buttonResources[handle] != nil || step.storage.buttonText[handle] != nil {
                step.storage.enabledButtons.insert(handle)
                step.action = "button_enable_candidate"
            } else {
                step.action = "button_empty_enable_ignored_candidate"
            }
            return
        }
        if let handle = entryScope.first,
           entryScope.count == 1, var movie = step.storage.movies[handle],
           movie.resource != nil {
            movie.enabled = true
            step.storage.movies[handle] = movie
            step.action = "theora_enable_candidate"
            return
        }
        if entryScope.count > 1 {
            var candidate = step.storage
            for handle in entryScope {
                if var message = candidate.messages[handle] {
                    if !message.enabled, let resource = message.background, let names = imageMotionNames?(resource) {
                        let index = motionIndex("*Enable", in: names)
                        if index >= 0 {
                            message.selectNativeBackgroundMotion(index, at: candidate.visualTicks,
                                rowFlags: imageLayerFlags?(resource, index))
                        }
                    }
                    message.enabled = true
                    candidate.messages[handle] = message
                } else if candidate.buttons.contains(handle) {
                    guard !candidate.unknownSavedButtonText.contains(handle) else {
                        throw ResourceError.rejected("saved_button_text_unverified")
                    }
                    if candidate.buttonResources[handle] != nil || candidate.buttonText[handle] != nil {
                        candidate.enabledButtons.insert(handle)
                    }
                } else if var image = candidate.images[handle] {
                    if !image.enabled, let resource = image.resource, let names = imageMotionNames?(resource) {
                        let index = motionIndex("*Enable", in: names)
                        if index >= 0 {
                            image.selectNativeMotion(index, at: candidate.visualTicks,
                                rowFlags: imageLayerFlags?(resource, index))
                        }
                    }
                    image.enabled = true
                    image.savedDrawGate = nil
                    candidate.images[handle] = image
                } else {
                    throw ResourceError.rejected("image_enable_requires_image_scope")
                }
            }
            step.storage = candidate
            step.action = "drawable_group_enable_candidate"
            return
        }
        guard let handle = entryScope.first,
              entryScope.count == 1,
              var image = step.storage.images[handle] else {
            throw ResourceError.rejected("image_enable_requires_image_scope")
        }
        // 0x5aca20 selects the cached *Enable action only on the disabled-to-enabled edge.
        if !image.enabled, let resource = image.resource, let names = imageMotionNames?(resource) {
            let index = motionIndex("*Enable", in: names)
            if index >= 0 {
                image.selectNativeMotion(index, at: step.storage.visualTicks,
                    rowFlags: imageLayerFlags?(resource, index))
            }
        }
        image.enabled = true
        image.savedDrawGate = nil
        step.storage.images[handle] = image
        step.action = image.selectedMember == nil ? "image_enable_default_candidate" : "image_enable_candidate"
    }

    mutating func resetScript(_ step: inout ScriptStep) throws {
        let entryScope = try step.storage.requireTableScope()
        let record = step.record
        try record.arity(0)
        guard entryScope == [ScriptStorage.systemHandle],
              var activeRepository = step.repository else {
            throw ResourceError.rejected("system_restart_requires_repository")
        }
        defer { step.repository = activeRepository }
        let resetFile = asciiLower(record.location.sourceFile)
        let firstReset = usesFirstTitleWindow && resetFile == "data7.pack/script/sequence/onreset.s" &&
            record.location.lineNumber == 14 &&
            record.location.sourceSHA256 == "66db5783c17bb4cd140e51a9249f50e6842963c37f5f473372ff9caf74732337"
        let standardReset = ["data8.pack/script/sequence/onreset.s", "data7.pack/script/sequence/onreset.s"]
            .contains(resetFile) &&
            record.location.sourceSHA256 == "1fc0142991cc70452979bcdc178374773ac47303df3747536b15d532bad5c026"
        let secondReset = step.storage.isTitle02 && resetFile == "data7.pack/script/sequence/onreset.s" &&
            record.location.lineNumber == 19 && record.location.sourceSHA256 == SecondTitleProfile.resetSHA256
        if allowsLinkedTitleReset, step.storage.linkedPrimaryPlayMode != nil, firstReset || secondReset || standardReset {
            linkedTitleResetRequested = true
            systemTaskExitRequested = true
            phase = .finished
            step.action = "linked_title_reset_request_candidate"
            return
        }
        // Deferred opcode 8 reaches 0x6d505c and defaults to
        // startup.s / @@reset before issuing a module transfer.
        step.nextProgram = try activeRepository.load("startup.s")
        step.next = try step.nextProgram.label("@@reset")
        guard step.nextProgram.ancestors[step.next].isEmpty else {
            throw ResourceError.rejected("restart_target_inside_control_block")
        }
        step.storage.releaseLocalMessages(fromFrame: 0)
        step.storage.frames = [ScriptFrame(returnIndex: nil, entryLabel: "@@reset")]
        // 0x6d50be calls 0x5a0ff4, which resets both audio banks.
        step.storage.soundChannels.removeAll()
        step.storage.directSoundChannels.removeAll()
        step.storage.timers.removeAll()
        logJumpCheckpoints.removeAll()
        memoryCheckpoints.removeAll()
        step.storage.serializedMemoryCheckpoints.removeAll()
        step.action = "system_restart_candidate"
    }

    mutating func transitionSystemTask(_ step: inout ScriptStep) throws {
        let record = step.record
        if record.fields.count == 1, try record.field(0) == "0",
           step.storage.linkedPrimaryPlayMode != nil {
            // 0x6b0ff6 posts the mode-zero request to the host.
            systemTaskExitRequested = true
            phase = .finished
            step.action = "system_task_exit_request_candidate"
            return
        }
        try record.arity(2)
        let value = try record.readOperand(0, in: step.storage, rejectingMutation: "mutating_system_task_mode")
        let label = try record.field(1)
        let titleQuit = allowTitleQuit && asciiLower(label) == "@@!quit" &&
            Self.isTitleQuitRequest(record.location)
        let log = asciiLower(label) == "@@!log" && step.storage.linkedPrimaryPlayMode == nil
        // The fourth title's startup dispatcher has an explicit
        // @@!Config entry that opens Script\\Config\\main.s.
        // Keep this profile narrow: only requests with a known
        // host route may leave the primary script machine.
        let knownTask = ["@@!load", "@@!quickload", "@@!config"].contains(asciiLower(label))
        guard value.integer == 1, titleQuit || log || knownTask else {
            throw ResourceError.rejected("system_task_request_outside_profile")
        }
        // 0x6b1002 queues mode 1. The host dispatches the label to SysStartUp.s.
        systemTaskResumeState = (phase, clickWaitRemaining, clickWaitInitial)
        systemTaskRequest = SystemTaskRequest(entryLabel: label, source: record.location)
        phase = .waitingForSystemTask
        step.action = "system_load_task_request_candidate"
    }
}
