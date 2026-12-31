import Foundation

extension ScriptMachine {
    package var researchWindowAutoUnavailableReason: String? {
        if phase != .waitingForEvent { return "phase" }
        if stopCallback == nil { return "no_stop_callback" }
        if stopCallbackFrameDepth != nil { return "callback_active" }
        if timedStopRequest != nil { return "timed_stop" }
        if isWaitingForStoryChoice { return "story_choice" }
        if isDialogueWindowHidden { return "window_hidden" }
        // MGFuncToLock tests _lkAuto, registered as 0x40 at 0x6bd34e.
        if storage.systemLockMask & 0x40 != 0 { return "system_auto_locked" }
        guard case .object(let handle) = try? storage.readIndexed("SysButton", windowAutoIndex) else { return "missing_button" }
        if !storage.enabledButtons.contains(handle) { return "button_disabled" }
        if !storage.buttonIsKnownUnlocked(handle) { return "button_locked_or_unverified" }
        if storage.buttonUserStrings[handle]?[0].map(asciiLower) != "auto" { return "button_name" }
        if storage.buttonUserStrings[handle]?[1].map(asciiLower) != "@@!avg_onsysbutton_auto" { return "button_target" }
        return nil
    }

    package mutating func dispatchResearchWindowAutoButton(_ handle: UInt64) throws {
        guard researchWindowAutoButton == handle, storage.frames.count < maximumFrames,
              var repository else { throw ResourceError.rejected("window_auto_button_not_selectable") }
        // The verified layout binds this button to the loaded script callback.
        // This direct research event does not simulate pointer hit testing.
        let callback = try repository.load(windowCallbackModule)
        let destination = try callback.label("@@!AVG_OnSysButton_Auto")
        guard callback.ancestors[destination].isEmpty else {
            throw ResourceError.rejected("button_target_inside_control_block")
        }
        self.repository = repository
        storage.frames.append(ScriptFrame(returnIndex: pc, returnProgram: program))
        stopCallbackFrameDepth = storage.frames.count
        transferControl(to: callback, at: destination)
        phase = .ready
    }

    package var researchWindowSkipButton: UInt64? {
        guard researchWindowSkipUnavailableReason == nil,
              case .object(let handle) = try? storage.readIndexed("SysButton", windowSkipIndex) else { return nil }
        return handle
    }

    // Diagnostic only: report the first failed eligibility check at a host boundary.
    package var researchWindowSkipUnavailableReason: String? {
        if phase != .waitingForEvent { return "phase" }
        if stopCallback == nil { return "no_stop_callback" }
        if stopCallbackFrameDepth != nil { return "callback_active" }
        if timedStopRequest != nil { return "timed_stop" }
        if isWaitingForStoryChoice { return "story_choice" }
        if isDialogueWindowHidden { return "window_hidden" }
        if storage.systemLockMask & 0x80 != 0 { return "system_lock" }
        guard case .object(let handle) = try? storage.readIndexed("SysButton", windowSkipIndex) else { return "missing_button" }
        if !storage.enabledButtons.contains(handle) { return "button_disabled" }
        if storage.unknownSavedButtonLocks.contains(handle) { return "button_lock_unverified" }
        if !storage.buttonIsKnownUnlocked(handle) { return "button_locked" }
        if storage.buttonUserStrings[handle]?[0].map(asciiLower) != "skip" { return "button_name" }
        if storage.buttonUserStrings[handle]?[1].map(asciiLower) != "@@!avg_onsysbutton_skip" { return "button_target" }
        return nil
    }

    package mutating func dispatchResearchWindowSkipButton(_ handle: UInt64) throws {
        guard researchWindowSkipButton == handle, storage.frames.count < maximumFrames,
              var repository else { throw ResourceError.rejected("window_skip_button_not_selectable") }
        // The verified layout binds the Skip button here. MGFuncToLock
        // tests _lkSkip (0x80). The direct call is an injected research event.
        let callback = try repository.load(windowCallbackModule)
        let destination = try callback.label("@@!AVG_OnSysButton_Skip")
        guard callback.ancestors[destination].isEmpty else {
            throw ResourceError.rejected("button_target_inside_control_block")
        }
        self.repository = repository
        usesLiveDialogueSkipClock = true
        allowResearchSkipFrameCandidate = true
        allowResearchSkipTimeCandidate = true
        if let restoredSkip = storage.restoredSystemSkip, storage.researchSystemSkip == nil {
            // The verified slot reader resets the engine flag before the first frame.
            storage.researchSystemSkip = restoredSkip
        }
        storage.frames.append(ScriptFrame(returnIndex: pc, returnProgram: program))
        stopCallbackFrameDepth = storage.frames.count
        transferControl(to: callback, at: destination)
        phase = .ready
    }

    package mutating func stopResearchWindowSkip() throws {
        guard phase == .waitingForFrame || phase == .waitingForEvent,
              stopCallbackFrameDepth == nil, !isWaitingForStoryChoice,
              storage.linkedPrimaryPlayMode == nil, storage.researchSkipTime == 0,
              allowResearchSkipFrameCandidate, storage.systemPlayMode == 3 else {
            throw ResourceError.rejected("window_skip_stop_outside_playback_boundary")
        }
        // The original window callback selects mode 0 when toggling mode 3 off.
        // Use the same reset as the interactive host while preserving the pending draw.
        let skipHandoffBefore = researchSkipHandoffHostSnapshot()
        resetDialogueSkip()
        if let skipHandoffBefore {
            recordResearchSkipHandoff("host_forced_skip_stop", before: skipHandoffBefore)
        }
    }

    public var windowLoadButton: UInt64? {
        let canOpenMenu = (phase == .waitingForEvent && stopCallback != nil) ||
            (phase == .waiting && liveSaveWait != nil)
        guard canOpenMenu, stopCallbackFrameDepth == nil,
              timedStopRequest == nil, !isWaitingForStoryChoice, !isDialogueWindowHidden,
              case .object(let handle) = try? storage.readIndexed("SysButton", windowLoadIndex),
              storage.enabledButtons.contains(handle), storage.buttonIsKnownUnlocked(handle),
              storage.buttonUserStrings[handle]?[0].map(asciiLower) == "load",
              storage.buttonUserStrings[handle]?[1].map(asciiLower) == "@@!load" else { return nil }
        return handle
    }

    public var windowSaveButton: UInt64? {
        let canOpenMenu = (phase == .waitingForEvent && stopCallback != nil) ||
            (phase == .waiting && liveSaveWait != nil)
        guard canOpenMenu, stopCallbackFrameDepth == nil,
              timedStopRequest == nil, !isWaitingForStoryChoice, !isDialogueWindowHidden,
              case .object(let handle) = try? storage.readIndexed("SysButton", 4),
              storage.enabledButtons.contains(handle), storage.buttonIsKnownUnlocked(handle),
              storage.buttonUserStrings[handle]?[0].map(asciiLower) == "save",
              storage.buttonUserStrings[handle]?[1].map(asciiLower) == "@@!save" else { return nil }
        return handle
    }

    package var researchWindowSaveUnavailableReason: String? {
        if phase == .waiting {
            guard liveSaveWait != nil else { return "wait_state_unsupported" }
        } else if phase == .waitingForEvent {
            guard stopCallback != nil else { return "no_stop_callback" }
        } else {
            return "phase"
        }
        if stopCallbackFrameDepth != nil { return "callback_active" }
        if timedStopRequest != nil { return "timed_stop" }
        if isWaitingForStoryChoice { return "story_choice" }
        if isDialogueWindowHidden { return "window_hidden" }
        guard case .object(let handle) = try? storage.readIndexed("SysButton", 4) else { return "missing_button" }
        if !storage.enabledButtons.contains(handle) { return "button_disabled" }
        if !storage.buttonIsKnownUnlocked(handle) { return "button_locked_or_unverified" }
        if storage.buttonUserStrings[handle]?[0].map(asciiLower) != "save" { return "button_name" }
        if storage.buttonUserStrings[handle]?[1].map(asciiLower) != "@@!save" { return "button_target" }
        return nil
    }

    public mutating func dispatchWindowSaveButton(_ handle: UInt64) throws {
        guard windowSaveButton == handle, let source = playbackStatus.currentLocation else {
            throw ResourceError.rejected("window_save_button_not_selectable")
        }
        // SysButton[4] in layout_window.s routes to sysstartup.s / @@!Save.
        systemTaskResumeState = (phase, clickWaitRemaining, clickWaitInitial)
        systemTaskRequest = SystemTaskRequest(entryLabel: "@@!Save", source: source)
        returnsToDialogueAfterLoad = true
        phase = .waitingForSystemTask
    }

    /// Research-only entry for the native quick-save system label. The caller
    /// supplies an already validated ordinary save wait; no key mapping is implied.
    package mutating func dispatchResearchQuickSave(_ handle: UInt64) throws {
        guard windowSaveButton == handle, let source = playbackStatus.currentLocation else {
            throw ResourceError.rejected("window_save_button_not_selectable")
        }
        systemTaskResumeState = (phase, clickWaitRemaining, clickWaitInitial)
        systemTaskRequest = SystemTaskRequest(entryLabel: "@@!QuickSave", source: source)
        returnsToDialogueAfterLoad = true
        phase = .waitingForSystemTask
    }

    private var canDispatchQuickSystemTask: Bool {
        guard repository != nil, saveDirectory != nil, systemLoadRollback == nil,
              stopCallbackFrameDepth == nil, timedStopRequest == nil else { return false }
        return (phase == .waiting && clickWaitRemaining != nil) ||
            (phase == .waitingForEvent && stopCallback != nil)
    }

    package var canDispatchQuickSave: Bool {
        // The engine checks bit 1 for quicksave. Save assembly also needs a
        // verified continuation at the point where the host paused the VM.
        canDispatchQuickSystemTask && storage.systemLockMask & 0x02 == 0 && liveSaveWait != nil
    }

    package var canDispatchQuickLoad: Bool {
        canDispatchQuickSystemTask && storage.systemLockMask & 0x04 == 0
    }

    package mutating func dispatchQuickSave() throws {
        guard canDispatchQuickSave else { throw ResourceError.rejected("quick_save_unavailable") }
        try beginSuspendedSystemTask("@@!QuickSave")
    }

    package mutating func dispatchQuickLoad() throws {
        guard canDispatchQuickLoad else { throw ResourceError.rejected("quick_load_unavailable") }
        try beginSuspendedSystemTask("@@!QuickLoad")
    }

    private mutating func beginSuspendedSystemTask(_ label: String) throws {
        guard let source = playbackStatus.currentLocation else {
            throw ResourceError.rejected("system_task_location_unavailable")
        }
        // Native 0x6d5a59/0x6d5a80 pass the default label through the
        // shared system-thread launcher at 0x6d5528.
        systemTaskResumeState = (phase, clickWaitRemaining, clickWaitInitial)
        systemTaskRequest = SystemTaskRequest(entryLabel: label, source: source)
        returnsToDialogueAfterLoad = true
        phase = .waitingForSystemTask
    }

    public mutating func dispatchWindowLoadButton(_ handle: UInt64) throws {
        guard windowLoadButton == handle, let source = playbackStatus.currentLocation else {
            throw ResourceError.rejected("window_load_button_not_selectable")
        }
        // Native host entry for the verified load registration.
        systemTaskResumeState = (phase, clickWaitRemaining, clickWaitInitial)
        systemTaskRequest = SystemTaskRequest(entryLabel: "@@!Load", source: source)
        returnsToDialogueAfterLoad = true
        phase = .waitingForSystemTask
    }

    public func canDispatchDialogueLogShortcut(keyCode: Int32) -> Bool {
        guard phase == .waitingForEvent, stopCallbackFrameDepth == nil,
              isResearchMessageTextWait || isResearchMessageAutoWait,
              !isDialogueWindowHidden, storage.systemKeyEnabled == true || acceptsFirstDialogueInput,
              let binding = storage.systemKeyBindings[keyCode], asciiLower(binding.name) == "log",
              binding.target.map(asciiLower) == "@@!log" else { return false }
        // The native action classifier returns 6 for log and checks lock bit 0x10 at 0x6c08b7.
        return storage.systemLockMask & 0x10 == 0
    }

    public mutating func dispatchDialogueLogShortcut(keyCode: Int32) throws {
        guard canDispatchDialogueLogShortcut(keyCode: keyCode), let source = playbackStatus.currentLocation else {
            throw ResourceError.rejected("dialogue_log_shortcut_unavailable")
        }
        systemTaskResumeState = (phase, clickWaitRemaining, clickWaitInitial)
        systemTaskRequest = SystemTaskRequest(entryLabel: "@@!Log", source: source)
        phase = .waitingForSystemTask
    }

    private mutating func dispatchWindowSystemButtonCallback(_ target: String) throws {
        guard phase == .waitingForEvent, stopCallbackFrameDepth == nil,
              stopCallback != nil, storage.frames.count < maximumFrames,
              asciiLower(target).hasPrefix("@@!avg_onsysbutton_"),
              var repository else {
            throw ResourceError.rejected("window_system_button_callback_unavailable")
        }
        let callback = try repository.load(windowCallbackModule)
        let destination = try callback.label(target)
        guard callback.ancestors[destination].isEmpty else {
            throw ResourceError.rejected("window_system_button_target_inside_control_block")
        }
        self.repository = repository
        storage.frames.append(ScriptFrame(returnIndex: pc, returnProgram: program))
        stopCallbackFrameDepth = storage.frames.count
        transferControl(to: callback, at: destination)
        phase = .ready
    }

    public mutating func dispatchWindowViewButton(_ handle: UInt64) throws {
        guard windowViewButton == handle else {
            throw ResourceError.rejected("window_view_button_not_selectable")
        }
        try dispatchWindowSystemButtonCallback("@@!Avg_OnSysButton_View")
    }

    /// Dispatch one event cycle while the script is suspended at stop.
    public mutating func dispatchStopCallback(pointer: (x: Int32, y: Int32)? = nil, buttonIndex: Int32? = nil, buttonArray: String = "Button", click: Bool = false, elapsedTicks: Int32 = 0,
                                              dispatchOwner: String = #function, dispatchFile: String = #fileID,
                                              dispatchLine: Int = #line) throws {
        guard phase == .waitingForEvent, let callback = stopCallback,
              stopCallbackFrameDepth == nil, storage.frames.count < maximumFrames, elapsedTicks >= 0 else {
            throw ResourceError.rejected("pending_stop_callback_required")
        }
        let callbackLocation = callback < program.document.records.count
            ? program.document.records[callback].location : nil
        recordDrawSchedulerAudit("stop_callback_dispatch", location: playbackStatus.currentLocation,
            owner: dispatchOwner, details: ["file": dispatchFile, "line": dispatchLine, "click": click,
                                            "elapsedTicks": elapsedTicks])
        let skipHandoffBefore = researchSkipHandoffHostSnapshot()
        if researchUnboundDiagnosticEnabled {
            var event: [String: Any] = [
                "event": "input_dispatch",
                "sourceFile": playbackStatus.currentLocation?.sourceFile ?? "",
                "sourceSHA256": playbackStatus.currentLocation?.sourceSHA256 ?? "",
                "lineNumber": playbackStatus.currentLocation?.lineNumber ?? -1,
                "byteOffset": playbackStatus.currentLocation?.byteOffset ?? -1,
                "callbackSourceFile": callbackLocation?.sourceFile ?? "",
                "callbackSourceSHA256": callbackLocation?.sourceSHA256 ?? "",
                "callbackLineNumber": callbackLocation?.lineNumber ?? -1,
                "buttonArraySHA256": Data(asciiLower(buttonArray).utf8).sha256Hex,
                "click": click,
                "elapsedTicks": elapsedTicks,
                "phase": phase.rawValue,
                "callDepth": storage.frames.count,
                "scopeHandles": (storage.frames.last?.tableScope ?? []).map(String.init),
                "bindingState": researchUnboundBindingPresence(for: buttonArray, in: storage)
            ]
            event["buttonIndex"] = buttonIndex.map { $0 as Any } ?? NSNull()
            recordResearchUnboundDiagnosticEvent(event)
        }
        var soundmodeBarInput = false
        if click, buttonIndex == nil, let pointer {
            // Soundmode's fixed SeekBar/VolumeBar are type-9 objects whose
            // data8 `l2` layout supplies an empty thumb plus a resource-backed
            // horizontal track. This bounded Mac candidate uses the pinned
            // track extents and absolute mode-zero placement; it does not claim
            // the original engine's transformed hit polygon or rounding mode.
            for handle in storage.bars.keys.sorted() {
                guard var bar = storage.bars[handle], bar.enabled, !bar.locked,
                      bar.placementSet, let size = bar.hitTrackSize,
                      bar.resources.count == 3, let track = bar.resources[1],
                      let callbackName = bar.userStrings[0],
                      let value = SoundmodeBarPointerCandidate.value(callback: callbackName,
                          trackSHA256: track.sourceSHA256, trackSize: size,
                          origin: SIMD2(bar.placement[0], bar.placement[1]), maximum: bar.maximum,
                          pointer: SIMD2(pointer.x, pointer.y)) else { continue }
                if value != bar.value {
                    bar.movePointer(to: value, changeCycles: 4)
                    storage.bars[handle] = bar
                }
                soundmodeBarInput = true
                break
            }
        }
        if let buttonIndex {
            guard !buttonArray.isEmpty, buttonArray.utf8.count <= 64,
                  buttonArray.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }) else {
                throw ResourceError.rejected("stop_button_not_selectable")
            }
            let selectedValue: ScriptValue
            do {
                selectedValue = try storage.readIndexed(buttonArray,buttonIndex)
            } catch let error as ResourceError {
                if let lookup = error.unboundNameLookup {
                    var event: [String: Any] = [
                        "event": "input_lookup_failure",
                        "lookupKind": lookup.kind,
                        "nameSHA256": lookup.nameSHA256,
                        "buttonArraySHA256": Data(asciiLower(buttonArray).utf8).sha256Hex,
                        "buttonIndex": Int(buttonIndex),
                        "sourceFile": playbackStatus.currentLocation?.sourceFile ?? "",
                        "sourceSHA256": playbackStatus.currentLocation?.sourceSHA256 ?? "",
                        "lineNumber": playbackStatus.currentLocation?.lineNumber ?? -1,
                        "callbackSourceFile": callbackLocation?.sourceFile ?? "",
                        "callbackSourceSHA256": callbackLocation?.sourceSHA256 ?? "",
                        "callbackLineNumber": callbackLocation?.lineNumber ?? -1,
                        "callDepth": storage.frames.count,
                        "scopeHandles": (storage.frames.last?.tableScope ?? []).map(String.init),
                        "bindingState": researchUnboundBindingPresence(for: buttonArray, in: storage)
                    ]
                    event["lookupIndex"] = lookup.index.map { $0 as Any } ?? NSNull()
                    recordResearchUnboundDiagnosticEvent(event)
                }
                throw error
            }
            guard case .object(let handle) = selectedValue else {
                throw ResourceError.rejected("stop_button_not_selectable")
            }
            if researchUnboundDiagnosticEnabled {
                recordResearchUnboundDiagnosticEvent([
                    "event": "input_lookup_success",
                    "lookupKind": "indexed",
                    "index": Int(buttonIndex),
                    "buttonArraySHA256": Data(asciiLower(buttonArray).utf8).sha256Hex,
                    "selectedHandle": handle,
                    "selectedHandleIsButton": storage.buttons.contains(handle),
                    "selectedHandleEnabled": storage.enabledButtons.contains(handle),
                    "sourceFile": playbackStatus.currentLocation?.sourceFile ?? "",
                    "sourceSHA256": playbackStatus.currentLocation?.sourceSHA256 ?? "",
                    "lineNumber": playbackStatus.currentLocation?.lineNumber ?? -1,
                    "callbackSourceFile": callbackLocation?.sourceFile ?? "",
                    "callbackSourceSHA256": callbackLocation?.sourceSHA256 ?? "",
                    "callbackLineNumber": callbackLocation?.lineNumber ?? -1,
                    "callDepth": storage.frames.count,
                    "scopeHandles": storage.frames.last?.tableScope ?? []
                ])
            }
            let target = stopCallbackTarget(handle)
            let imageInput = storage.images[handle].map { $0.enabled && ($0.inputMask ?? 0) != 0 } ?? false
            let inputButton = storage.buttons.contains(handle) && storage.enabledButtons.contains(handle) &&
                storage.buttonIsKnownUnlocked(handle) && !hostManagedWindowButtonHandles.contains(handle) &&
                (target != nil || storage.buttonUserIntegers[handle]?[0] != nil ||
                 !(storage.buttonUserStrings[handle]?[0]?.isEmpty ?? true))
            guard inputButton || imageInput else {
                throw ResourceError.rejected("stop_button_not_selectable")
            }
            let array = asciiLower(buttonArray)
            if array == "sysbutton", buttonIndex == windowSkipIndex, !allowsDialogueSkipAtCurrentWait { return }
            if array == "sysbutton", buttonIndex == windowSkipIndex, asciiLower(target ?? "") == "@@!avg_onsysbutton_skip" {
                usesLiveDialogueSkipClock = true
                allowResearchSkipFrameCandidate = true
                allowResearchSkipTimeCandidate = true
                storage.researchSystemSkip = false
            }
            switch (array, buttonIndex, asciiLower(target ?? "")) {
            case ("sysbutton", windowConfigurationIndex, "@@!config"): try beginSuspendedSystemTask("@@!Config"); return
            case ("uppermenu_button", 0, "@@!quit"): try beginSuspendedSystemTask("@@!Quit"); return
            case ("uppermenu_button", 1, "@@!reset"): try beginSuspendedSystemTask("@@!Reset"); return
            default: break
            }
            pendingButton = handle
            if array == "sysbutton", asciiLower(target ?? "").hasPrefix("@@!avg_onsysbutton_") {
                try dispatchWindowSystemButtonCallback(target ?? "")
                return
            }
        }
        advanceFirstDialogueWait(elapsed: elapsedTicks, clicked: click)
        if let request = timedStopRequest {
            // The original stop update publishes +0x50 before invoking its callback.
            storage.resultStopInt = request.duration
        }
        storage.frames.append(ScriptFrame(returnIndex: pc,returnProgram: program))
        callbackElapsedTicks = elapsedTicks
        // The bar consumes a validated pointer release before ordinary button handling.
        pendingClick = click && !soundmodeBarInput
        barInputCallbackActive = soundmodeBarInput
        pointerPosition = pointer
        if let pointer { lastPointerPosition = pointer }
        stopCallbackFrameDepth = storage.frames.count
        transferControl(to: program, at: callback)
        phase = .ready
        if let skipHandoffBefore {
            recordResearchSkipHandoff("callback_dispatch_return", before: skipHandoffBefore,
                details: ["click": click, "buttonIndex": buttonIndex.map { $0 as Any } ?? NSNull(),
                          "elapsedTicks": elapsedTicks])
        }
    }

    public mutating func dispatchSoundmodeBarValueChange(handle: UInt64, value: Int32) throws {
        guard phase == .waitingForEvent, stopCallback != nil, stopCallbackFrameDepth == nil,
              storage.frames.count < maximumFrames,
              let bar = storage.bars[handle], bar.enabled, !bar.locked, bar.placementSet,
              value >= 0, value <= bar.maximum, value != bar.value,
              soundmodeBarControls.contains(where: { $0.handle == handle }) else {
            throw ResourceError.rejected("soundmode_bar_value_change_outside_profile")
        }
        try dispatchStopCallback()
        storage.bars[handle]?.movePointer(to: value, changeCycles: 4)
    }

    // The second title samples the pointer from ViewScroll, even if no
    // button event is delivered. Sample once per presented window frame.
    package var secondTitleViewTimerActive: Bool {
        guard storage.isTitle02, timerReturn == nil else { return false }
        let live = storage.timers.values.filter { $0.enabled && $0.callback != nil }
        return live.count == 1 && live[0].interval == 0 &&
            live[0].callback?.label.lowercased() == "@@!viewscroll"
    }

    package mutating func updateSecondTitlePointer(x: Int32, y: Int32) {
        guard secondTitleViewTimerActive, (0..<1280).contains(x), (0..<720).contains(y) else { return }
        lastPointerPosition = (x,y)
        pointerPosition = (x,y)
    }

    /// The most recent explicit host sample survives a stop-callback handoff.
    package var currentPointerSample: (x: Int32, y: Int32)? { pointerPosition ?? lastPointerPosition }

    /// Supply the host's current pointer position before the first script step.
    /// This is an input sample only; it does not dispatch a mouse event.
    package mutating func supplyInitialPointerSample(_ position: (x: Int32, y: Int32)) throws {
        guard phase == .ready, (-32768...32767).contains(position.x),
              (-32768...32767).contains(position.y) else {
            throw ResourceError.rejected("initial_pointer_sample_outside_profile")
        }
        pointerPosition = position
        lastPointerPosition = position
    }

    /// Research-only value event; the host may attach a pointer sample after a bounded
    /// resource-region candidate. Native hit-region selection and visual updates remain unproven.
    package mutating func dispatchSyntheticBarChange(name: String, value: Int32,
        pointer: (x: Int32, y: Int32)? = nil, objectUpdates: Int32 = 0) throws {
        guard inspectUnrenderedBars, allowLiveSoundPositionQuery,
              (0...4).contains(objectUpdates),
              case .object(let handle) = try storage.read(name), let bar = storage.bars[handle],
              bar.enabled, !bar.locked, value >= 0, value <= bar.maximum, value != bar.value,
              bar.changeCyclesRemaining == 0, !(bar.userStrings[0] ?? "").isEmpty else {
            throw ResourceError.rejected("synthetic_bar_change_outside_profile")
        }
        try dispatchStopCallback(pointer: pointer)
        barInputCallbackActive = true
        // 0x67e424 sets the native change marker to four after a value change.
        // Explicit synthetic updates only; generic elapsed ticks do not establish
        // how many times the native host scheduled this object.
        storage.bars[handle]?.movePointer(to: value, changeCycles: 4 - objectUpdates)
    }
}
