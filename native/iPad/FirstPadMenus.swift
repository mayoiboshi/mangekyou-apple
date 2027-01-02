import CoreGraphics
import Foundation
import MangekyouCore
import MangekyouMedia

/// The menu script owns its own display and input table. Keep the suspended
/// game's state, audio clock and immutable capture until the script returns.
struct PadMenuTask {
    let id = UUID()
    let entry: String
    var primary: ScriptMachine
    var captures: [ScriptLocation: CGImage] = [:]
    var thumbnail: Data?
    var previewChannel: UInt64?
    var remainingLogSteps = 0
    var pageText: [FirstPadFrame.Message] = []
}

extension FirstPadRuntime {
    var page: PadPage {
        if let menu {
            switch menu.entry {
            case "@@!save": return .save
            case "@@!load": return .load
            case "@@!config": return .config
            case "@@!log": return .log
            default: return .prompt
            }
        }
        switch vm.playbackStatus.currentLocation?.sourceSHA256 {
        case ScriptMachine.firstAlbumPage: return vm.isFirstAlbumViewer ? .viewer : .album
        case ScriptMachine.firstMusicPage: return .music
        case ScriptMachine.firstReplayPage: return .replay
        default: break
        }
        if !vm.titleButtons.isEmpty { return vm.titleStartButton == nil ? .extras : .title }
        if vm.isWaitingForStoryChoice { return .choice }
        return atTitle ? .startup : .story
    }

    func openRequestedMenu() throws {
        guard menu == nil, let entry = vm.systemTaskRequest?.entryLabel.lowercased() else {
            throw ResourceError.rejected("ipad_menu_request")
        }
        let task = try vm.startSystemLoadTask(interactiveFirstMenu: true)
        menu = PadMenuTask(entry: entry, primary: vm)
        vm = task
        lastAutomaticLine = nil
        PadDiagnostics.event("enter_" + page.rawValue)
    }

    func runMenu(positions: [UInt64: Double]) throws {
        guard var running = menu else { throw ResourceError.rejected("ipad_missing_parent") }
        let extents = streams
        try running.primary.runSystemLoadTask(&vm, thumbnail: running.thumbnail, saveAudioSampler: { primary in
            var seeks = [Int32: ScriptMachine.SavedStreamSeekSample]()
            for (channel, current) in primary.activeStreamPlaybackSnapshots {
                guard let location = current.source, let step = current.step,
                      let index = ScriptMachine.streamSaveChannelIndex(channel),
                      let extent = extents[location.sourceSHA256], extent.seconds > 0,
                      let elapsed = positions[channel], elapsed >= 0,
                      let sample = ScriptMachine.SavedStreamSeekSample(source: location, playbackStep: step,
                          observedSeconds: elapsed.truncatingRemainder(dividingBy: extent.seconds), extent: extent)
                else { return SystemSaveAudioObservation(machine: primary, issue: "ipad_live_stream_not_ready") }
                seeks[index] = sample
            }
            return SystemSaveAudioObservation(machine: primary, positions: seeks.mapValues(\.milliseconds), seeks: seeks)
        })
        menu = running
        if let notice = vm.takeFirstSlotDeletionNotice() {
            pendingNotice = notice.message
        }
    }

    // A slot that cannot be read or serialized must not take the active
    // game down with the file menu. Use the VM's own linked-task rollback.
    func recoverFileMenu() -> Bool {
        guard var parent = menu?.primary, page.files, vm.phase == .stopped || vm.lastSaveWriteIssue != nil,
              parent.abortSystemLoad() else { return false }
        #if DEBUG
        if PadDiagnostics.enabled {
            let reason = vm.lastSaveWriteIssue ?? vm.playbackStatus.stopReason ?? "unknown"
            let detail = reason.components(separatedBy: "visual_payload_issues=").last ?? reason
            print("pad_file_issue=\(detail.prefix(384))")
        }
        #endif
        let writing = vm.lastSaveWriteIssue != nil
        PadDiagnostics.event(writing ? "saveInterrupted" : "loadInterrupted")
        if patch != nil {
            pendingNotice = writing ? "未能完成存档操作，已返回游戏。请检查存档后重试。" : "无法读取这个存档，已返回游戏。"
        } else {
            pendingNotice = writing ? "セーブの操作に失敗しました。ゲームに戻ります。" : "ロードに失敗しました。ゲームに戻ります。"
        }
        vm = parent
        menu = nil
        return true
    }

    func captureScene() throws -> FirstPadFrame {
        guard let menu else { throw ResourceError.rejected("ipad_menu_capture") }
        var scene = try menu.primary.systemTaskCaptureScene(for: vm)
        swap(&scene, &vm)
        defer { swap(&scene, &vm) }
        return try frame(snapshot: true)
    }

    func supplyCapture(_ png: Data) throws {
        guard let request = vm.screenCaptureRequest, let active = menu, active.captures.count < 8,
              (1...8 * 1024 * 1024).contains(png.count) else { throw ResourceError.rejected("ipad_menu_capture") }
        let image = try ResourceImage.decode(png).image
        guard image.width == 1280, image.height == 720 else { throw ResourceError.rejected("ipad_capture_geometry") }
        let source = ScriptModuleReference(logicalPath: "system-capture.png", sourceFile: "system-capture.png",
                                           sourceSHA256: png.sha256Hex).wholeFileLocation(byteLength: png.count)
        try vm.supplyScreenCapture(source, width: image.width, height: image.height)
        if request.scene == .suspendedPrimary { menu?.thumbnail = try ResourceImage.encodeSaveThumbnailJPEG(image) }
        menu?.captures[source] = image
    }

    func finishMenu() throws -> Event? {
        guard let task = menu, vm.systemTaskExitRequested else {
            throw ResourceError.rejected("ipad_menu_exit")
        }
        var parent = task.primary
        let event: Event
        if vm.completedLinkedLogJump {
            _ = try parent.resumeFourthTitleLogCheckpoint(from: vm)
            event = .restore
            resetPresentation()
        } else if vm.titleQuitShutdownRequested {
            try parent.beginCleanShutdown(afterQuit: vm)
            try parent.run(stepQuota: 100)
            guard parent.phase == .finished, parent.lastSaveWriteIssue == nil else {
                throw ResourceError.rejected(parent.lastSaveWriteIssue ?? "ipad_quit_incomplete")
            }
            event = .finished
        } else if vm.linkedTitleResetRequested {
            guard let checkpoint = titleCheckpoint else { throw ResourceError.rejected("ipad_title_checkpoint") }
            try parent.restartAfterLinkedTitleReset(vm, titleCheckpoint: checkpoint, firstStartup: startup)
            titleCheckpoint = nil
            atTitle = true
            resetPresentation()
            event = .restore
        } else if task.entry == "@@!config" {
            configurationDigest = try parent.finishDesktopConfiguration(vm, in: configuration,
                                                                       expectedSHA256: configurationDigest)
            event = .closeMenu
        } else {
            try parent.finishSystemLoadTask(vm)
            event = .closeMenu
        }
        PadDiagnostics.event("exit_" + page.rawValue)
        vm = parent
        menu = nil
        return event
    }

    private func resetPresentation() {
        transition.reset()
        textPresentation = nil
        sceneLoop = nil
        lastAutomaticLine = nil
        voiceChannel = nil
        heldVoice = nil
        pendingMovie = false
        streams.removeAll()
    }

    func restoreSlot() throws -> Event {
        guard var parent = menu?.primary else { throw ResourceError.rejected("ipad_load_without_parent") }
        let count = try parent.resumeFourthTitleSlot(from: vm)
        menu = nil
        vm = parent
        atTitle = false
        resetPresentation()
        PadDiagnostics.event("loaded", ["audio": count])
        return .restore
    }

    func buttonCue(_ control: FirstPadFrame.Control) throws -> PadSound? {
        guard let ref = vm.buttonSound(control.id, slot: 1) else { return nil }
        let gain = try vm.researchButtonSound(control.id, slot: 1, fallbackType: 3).categoryGain
        return PadSound(data: try payload(ref, media: true), channel: PadMixer.cueChannel,
                        repeats: 0, seek: 0, gain: Float(gain) / 256)
    }

    func press(_ control: FirstPadFrame.Control, step: Int, point: CGPoint?) throws {
        guard control.enabled, step == vm.playbackStatus.steps else { return }
        let id = control.id
        // An explicit story click wait can have file controls too.
        if menu == nil && control.action == .save && id == vm.windowSaveButton {
            try vm.dispatchWindowSaveButton(id)
            return
        }
        if menu == nil && control.action == .resume && id == vm.windowLoadButton {
            try vm.dispatchWindowLoadButton(id)
            return
        }
        guard vm.phase == .waitingForEvent else { return }
        if vm.isWaitingForLoadConfirmation {
            guard let answer = vm.loadConfirmationButtons[id] else { return }
            _ = try vm.dispatchLoadConfirmation(accept: answer)
            return
        }
        if control.action == .choice {
            guard let index = vm.visibleStoryChoiceButtons[id] ?? vm.storyChoiceButtons[id] else { return }
            try select(index)
            return
        }
        guard let item = vm.firstTitleDisplayLayers.first(where: { $0.id == id }) else { return }
        let pointer = point.map { (Int32($0.x.rounded()), Int32($0.y.rounded())) } ?? (item.x, item.y)
        if menu != nil, vm.systemTaskMenuButtons.contains(id) {
            try vm.dispatchSystemTaskMenuButton(id, x: pointer.0, y: pointer.1)
        } else if let index = vm.titleButtons[id] {
            if vm.titleButtonTarget(id) == "@@!start" { try start() }
            else {
                try vm.dispatchStopCallback(pointer: pointer, buttonIndex: index,
                                            buttonArray: vm.titleButtonArrayName, click: true)
            }
        } else if let binding = vm.stopCallbackButtons[id] ?? vm.stopCallbackUserInputButtons[id] {
            try vm.dispatchStopCallback(pointer: pointer, buttonIndex: binding.index, buttonArray: binding.array,
                                        click: false)
        }
    }

    func openLog() throws {
        guard menu == nil, vm.canDispatchDialogueLogShortcut(keyCode: 0x10009) else { return }
        try vm.dispatchDialogueLogShortcut(keyCode: 0x10009)
    }

    func buttonBack() throws {
        guard vm.phase == .waitingForEvent else { return }
        if vm.isWaitingForLoadConfirmation {
            _ = try vm.dispatchLoadConfirmation(accept: false)
        } else if vm.isWaitingInDialogueLog || !vm.systemTaskMenuButtons.isEmpty {
            try vm.dispatchLoadMenuEscape()
        } else if page == .viewer {
            try vm.dispatchAlbumViewerKey(0x1001b)
        } else if page == .config || page.collection {
            try vm.dispatchFirstMenuEscape()
        } else if page == .extras, let key = vm.titleButtons.keys.first(where: { vm.titleButtonTarget($0) == "@@!back_title" }),
                  let index = vm.titleButtons[key] {
            try vm.dispatchStopCallback(buttonIndex: index, buttonArray: vm.titleButtonArrayName, click: true)
        }
    }

    func changeBar(handle: UInt64, value: Int32) throws {
        guard !vm.isWaitingForLoadConfirmation, let bar = vm.soundmodeBarControls.first(where: { $0.handle == handle }),
              !bar.locked, (0...bar.maximum).contains(value), bar.value != value else { return }
        try vm.dispatchSoundmodeBarValueChange(handle: handle, value: value)
    }

    func scrollLog(_ steps: Int) throws {
        guard vm.isWaitingInDialogueLog, !vm.isWaitingForLoadConfirmation else { return }
        menu?.remainingLogSteps = min(5, max(-5, steps))
        _ = try sendLogStep()
    }

    // The script reads only the sign of a wheel event. Drain a long swipe
    // one row per callback and stop at the edge without exiting the page.
    func sendLogStep() throws -> Bool {
        guard let steps = menu?.remainingLogSteps, steps != 0 else { return false }
        guard let bar = vm.dialogueLogScrollbar, !bar.locked, !vm.isWaitingForLoadConfirmation,
              steps > 0 ? bar.value > 0 : bar.value < bar.maximum else {
            menu?.remainingLogSteps = 0
            return false
        }
        menu?.remainingLogSteps = steps - steps.signum()
        try vm.dispatchDialogueLogWheel(steps > 0 ? 120 : -120)
        return true
    }

    func scrollLog(to y: Int32) throws {
        guard vm.isWaitingInDialogueLog, let bar = vm.dialogueLogScrollbar, !bar.locked else { return }
        _ = try vm.dispatchDialogueLogScrollbar(y: max(bar.y, min(bar.y + bar.railHeight, y)))
    }

    func musicTick() throws {
        guard page == .music, vm.phase == .waitingForEvent, !vm.isWaitingForLoadConfirmation else { return }
        try vm.dispatchStopCallback(pointer: (-1, -1))
    }

    func moveViewer(_ point: CGPoint) throws {
        guard page == .viewer, vm.isFirstAlbumViewer else { return }
        let x = min(1279, max(0, Int32(point.x.rounded())))
        let y = min(719, max(0, Int32(point.y.rounded())))
        try vm.dispatchStopCallback(pointer: (x, y))
    }

    func seeked(_ request: ScriptMachine.SoundSeekRequest) throws {
        try vm.acknowledgeSoundSeek(request)
    }

    func finishedPreview(_ channel: UInt64, step: Int, session: UUID) {
        guard menu?.id == session else { return }
        vm.acknowledgeSoundCompletion(channel: channel, playbackStartStep: step)
    }

    func setFont(_ name: String?) throws {
        guard page == .config, !vm.isWaitingForLoadConfirmation else { return }
        try vm.chooseFirstDialogueFont(name)
    }

    func acknowledgeDisplay(_ revision: UInt64, wide: Int32?) throws {
        guard vm.displayConfigurationHostRequest?.revision == revision else { return }
        try vm.acknowledgeMacDisplayConfigurationHost(revision: revision, appliedFullScreenValue: wide, refreshed: true)
    }
}
