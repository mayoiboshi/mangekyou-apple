import Foundation

extension ScriptMachine {
    static func isStartupBackupSite(_ location: ScriptLocation, line: Int) -> Bool {
        location.lineNumber == line &&
            startupBackupSources[location.sourceFile]?.contains(location.sourceSHA256) == true
    }

    static func isStartupCleanupSite(_ location: ScriptLocation, line: Int) -> Bool {
        if location.sourceFile == "data0.pack/startup.s",
           location.sourceSHA256 == SecondTitleProfile.startupSHA256 ||
           location.sourceSHA256 == "793c5f20ea7b732168e3211642853e19c4a4be969f2aab84f660616f3c7294d1" {
            return location.lineNumber == line
        }
        return location.sourceFile == "data0.pack/startup.s" &&
            location.sourceSHA256 == "754a343bd5dd17442d38ad8d5ad358af026eceb87d0d8205e825834edfa55c7c" &&
            location.lineNumber == line + 4
    }

    package mutating func beginCleanShutdown() throws {
        guard phase == .waiting || phase == .waitingForEvent || phase == .finished,
              storage.linkedPrimaryPlayMode == nil, !isWaitingForStartupBackupConfirmation,
              !cleanShutdownInProgress else {
            throw ResourceError.rejected("clean_shutdown_requires_initialized_session")
        }
        try enterCleanShutdownScript()
    }

    package mutating func beginCleanShutdown(afterQuit task: ScriptMachine) throws {
        guard systemTaskEntryLabel.map(asciiLower) == "@@!quit", task.titleQuitShutdownRequested,
              task.lastSaveWriteIssue == nil else {
            throw ResourceError.rejected(task.lastSaveWriteIssue ?? "confirmed_title_quit_required")
        }
        var closing = self
        try closing.finishSystemLoadTask(task)
        if closing.saveDirectory != nil, closing.saveHeaderTemplate != nil {
            try closing.enterCleanShutdownScript()
        } else {
            closing.lastSaveWriteIssue = closing.saveDirectory == nil ? nil : "save_write_header_template_unavailable"
            closing.storage.soundChannels.removeAll()
            closing.storage.directSoundChannels.removeAll()
            closing.storage.timers.removeAll()
            closing.phase = .finished
        }
        self = closing
    }

    private mutating func enterCleanShutdownScript() throws {
        guard var pinned = repository, saveDirectory != nil, saveHeaderTemplate != nil else {
            throw ResourceError.rejected("clean_shutdown_requires_initialized_session")
        }
        let startup = try pinned.load("startup.s")
        let entry = try startup.label("@@Free")
        guard Self.isStartupCleanupSite(startup.document.records[entry].location, line: 35),
              startup.ancestors[entry].isEmpty else {
            throw ResourceError.rejected("startup_cleanup_entry_not_verified")
        }
        if systemDataSaveTarget != nil {
            // Publish the live system state before cleanup can remove the recovery slot.
            let seed = try Self.currentSaveTiming().seed
            try publishStandaloneSystemData(storage, seed: seed)
        } else {
            lastSaveWriteIssue = nil
        }
        repository = pinned
        transferControl(to: startup, at: entry)
        storage.frames = [ScriptFrame(returnIndex: nil, entryLabel: "@@Free")]
        // The cleanup entry starts a fresh reader. A restored dialogue
        // reader may still have a story-only prefix for empty lines.
        storage.noWordLineText = nil
        storage.exceptTextPrefix = nil
        cleanShutdownInProgress = true
        phase = .ready
    }

    static func isTitleQuitRequest(_ location: ScriptLocation) -> Bool {
        switch (location.sourceFile, location.lineNumber) {
        case ("data8.pack/script/title/main.s", 81):
            return location.sourceSHA256 == "affc85eb52bd090afa48af71c74910eb4bf11f13ac8123de3957a5dc2c3e141c"
        case ("data7.pack/script/title/main.s", 69):
            return location.sourceSHA256 == SecondTitleProfile.titleSHA256
        case ("data7.pack/script/title/main.s", 96):
            return location.sourceSHA256 == "90b4c2a8ab7a4c63c2579ebd779771655d85b7ff5b49f81b8d5813c64f8eaee3"
        case ("data7.pack/script/title/main.s", 46):
            return location.sourceSHA256 == "77f0e1395a0a322ba9b79b6e3cc81af2de869d5545b33fe4f0d0155e7d0328d3"
        default:
            return false
        }
    }

    static func isTitleQuitCompletion(_ location: ScriptLocation) -> Bool {
        if location.sourceFile == "data7.pack/script/sequence/onquit.s", location.lineNumber == 19 {
            return location.sourceSHA256 == SecondTitleProfile.quitSHA256
        }
        return (location.sourceFile == "data8.pack/script/sequence/onquit.s" ||
         location.sourceFile == "data7.pack/script/sequence/onquit.s") && location.lineNumber == 23 &&
            location.sourceSHA256 == "259ef0822d0b06c5d24b2178f8886f19070951097471c44546111ca8efb61a98" ||
        (location.sourceFile == "data7.pack/script/sequence/onquit.s" && location.lineNumber == 14 &&
            location.sourceSHA256 == "bc0cdbe76f738eb861526ee4ec2f4cc73cccad70ab5279adbf19b31e9b836f9d")
    }

    public var isWaitingForStartupBackupConfirmation: Bool {
        guard isWaitingForLoadConfirmation, storage.linkedPrimaryPlayMode == nil else { return false }
        return storage.frames.contains { frame in
            guard let caller = frame.returnProgram, let next = frame.returnIndex,
                  caller.document.records.indices.contains(next - 1) else { return false }
            return Self.isStartupBackupSite(caller.document.records[next - 1].location, line: 25)
        }
    }

    package var isWaitingForSaveDeletionConfirmation: Bool {
        pendingSlotDeletion != nil && isWaitingForLoadConfirmation
    }

    public var loadConfirmationButtons: [UInt64: Bool] {
        guard isWaitingForLoadConfirmation else { return [:] }
        var buttons: [UInt64: Bool] = [:]
        for handle in storage.enabledButtons where storage.buttonIsKnownUnlocked(handle) {
            switch storage.buttonUserStrings[handle]?[0].map(asciiLower) {
            case "yes": buttons[handle] = true
            case "no": buttons[handle] = false
            default: break
            }
        }
        return buttons
    }

    public mutating func dispatchLoadConfirmation(accept: Bool) throws -> Bool {
        guard isWaitingForLoadConfirmation else { return false }
        let buttons = loadConfirmationButtons
        let matches = staticImageLayers.filter { buttons[$0.id] == accept }
        guard matches.count == 1, let button = matches.first else {
            throw ResourceError.rejected("load_confirmation_button_unavailable")
        }
        try dispatchStopCallback(pointer: (button.x, button.y), click: true)
        pendingButton = button.id
        if accept { pendingSlotDeletion?.confirmed = true }
        else { pendingSlotDeletion = nil }
        return true
    }

    public func loadPageIndex(_ handle: UInt64) -> Int32? {
        guard let label = storage.buttonUserStrings[handle]?[0], asciiLower(label) == "@@!pagechange",
              let page = storage.buttonUserIntegers[handle]?[0], page >= 0 else { return nil }
        return page
    }

    public func isLoadPageChecked(_ handle: UInt64) -> Bool {
        loadPageIndex(handle) != nil && storage.buttonCheckVisual[handle, default: 0] != 0
    }

    public mutating func dispatchLoadMenuEscape() throws {
        guard isWaitingInDialogueLog || !systemTaskMenuButtons.isEmpty else {
            throw ResourceError.rejected("load_menu_escape_outside_profile")
        }
        try dispatchStopCallback()
        pendingLoadEscape = true
        pendingSlotDeletion = nil
    }

    package enum DialogueLogNavigation: String, Sendable {
        case up, down, pageUp = "page-up", pageDown = "page-down"

        var keyCode: Int32 {
            switch self {
            case .up: 0x26
            case .down: 0x28
            case .pageUp: 0x21
            case .pageDown: 0x22
            }
        }
    }

    package mutating func dispatchDialogueLogNavigation(_ navigation: DialogueLogNavigation) throws {
        guard isWaitingInDialogueLog else { throw ResourceError.rejected("dialogue_log_navigation_unavailable") }
        try dispatchStopCallback()
        pendingDialogueLogNavigation = navigation
    }

    package static let maximumDialogueLogWheelDelta: Int32 = 4_096

    package mutating func dispatchDialogueLogWheel(_ delta: Int32) throws {
        guard isWaitingInDialogueLog, delta != 0,
              (-Self.maximumDialogueLogWheelDelta...Self.maximumDialogueLogWheelDelta).contains(delta) else {
            throw ResourceError.rejected("dialogue_log_wheel_event_unavailable")
        }
        try dispatchStopCallback()
        pendingDialogueLogWheel = delta
    }

    public mutating func dispatchLoadMenuButton(_ handle: UInt64, x: Int32, y: Int32) throws {
        guard loadMenuButtons.contains(handle) else {
            throw ResourceError.rejected("load_menu_button_not_selectable")
        }
        try dispatchStopCallback(pointer: (x, y), click: true)
        pendingButton = handle
    }

    public mutating func dispatchSystemTaskMenuButton(_ handle: UInt64, x: Int32, y: Int32) throws {
        guard systemTaskMenuButtons.contains(handle) else {
            throw ResourceError.rejected("system_task_menu_button_not_selectable")
        }
        try dispatchStopCallback(pointer: (x, y), click: true)
        pendingButton = handle
        if systemLoadTaskID != nil, storage.buttonUserStrings[handle]?[0].map(asciiLower) == "@@!delete",
           let name = storage.buttonUserStrings[handle]?[1].map(asciiLower),
           let source = saveSources[Data(name.utf8)] {
            pendingSlotDeletion = (name, source.sha256, false)
        } else {
            pendingSlotDeletion = nil
        }
    }

    public func titleButtonTarget(_ handle: UInt64) -> String? {
        storage.buttonScriptTargets[handle].map(asciiLower)
    }

    /// General stop callbacks may store their handler in a nonzero `us` slot.
    /// Keep the one-field title adapter authoritative; expose a multi-field
    /// button only when its nonzero strings identify exactly one label.
    func stopCallbackTarget(_ handle: UInt64) -> String? {
        if let target = storage.buttonScriptTargets[handle] { return target }
        let targets = (storage.buttonUserStrings[handle] ?? [:])
            .filter { $0.key > 0 && $0.value.hasPrefix("@@") }
            .sorted { $0.key < $1.key }
        guard targets.count == 1 else { return nil }
        return targets[0].value
    }

    var hostManagedWindowButtonHandles: Set<UInt64> {
        Set([windowViewButton, windowSaveButton, windowLoadButton].compactMap { $0 })
    }

    public func buttonSound(_ handle: UInt64, slot: Int32) -> ScriptLocation? {
        storage.buttonSounds[handle]?[slot]
    }

    public var titleStartButton: UInt64? {
        titleButtons.first { handle, index in
            index == 0 && titleButtonTarget(handle) == "@@!start"
        }?.key
    }

    public var canStartFromTitle: Bool { titleStartButton != nil }

    public var isWaitingForStoryChoice: Bool {
        phase == .waitingForEvent && stopCallbackFrameDepth == nil &&
            stopCallback == (try? program.label("@@!Avg_SelectOnStopEvent")) && stopCallback != nil
    }

    public var visibleStoryChoiceButtons: [UInt64: Int32] {
        guard isWaitingForStoryChoice else { return [:] }
        var buttons: [UInt64: Int32] = [:]
        for index: Int32 in 0..<6 {
            guard case .object(let handle) = try? storage.readIndexed("SelectButton", index),
                  storage.enabledButtons.contains(handle),
                  storage.buttonUserIntegers[handle]?[0] == index else { continue }
            buttons[handle] = index
        }
        return buttons
    }

    public var storyChoiceButtons: [UInt64: Int32] {
        visibleStoryChoiceButtons.filter { storage.buttonIsKnownUnlocked($0.key) }
    }

    public var availableStoryChoices: [Int32] { storyChoiceButtons.values.sorted() }

    public func storyChoiceTextSize(_ handle: UInt64) -> (width: Int32, height: Int32)? {
        guard let bounds = storage.buttonTextBounds[handle], bounds.count == 4,
              bounds[2] > bounds[0], bounds[3] > bounds[1] else { return nil }
        return (Int32(clamping: Int64(bounds[2]) - Int64(bounds[0])),
                Int32(clamping: Int64(bounds[3]) - Int64(bounds[1])))
    }

    public struct ChoiceTextStyle: Sendable {
        public let fontName: String?
        public let height: Int32
        public let colorARGB: UInt32
    }

    public func storyChoiceTextStyle(_ handle: UInt64) -> ChoiceTextStyle {
        var slot: Int32 = 0
        var height: Int32 = 24
        var color: UInt32 = 0xffff_ffff
        for operation in storage.buttonText[handle]?.pendingOutput ?? [] {
            guard case .directive(let name, let values) = operation else { break }
            switch name {
            case "f" where values.count == 1: slot = values[0]
            case "s" where values.count == 2: height = min(8192, max(1, values[1]))
            case "c" where values.count == 1: color = UInt32(bitPattern: values[0])
            default: break
            }
        }
        let key = "Font[\(slot)].Name"
        let fontName: String?
        if case .string(let name) = storage.fontOverrides[key] {
            fontName = name
        } else {
            fontName = try? storage.configuration?.value(for: key)
        }
        return ChoiceTextStyle(fontName: fontName, height: height, colorARGB: color)
    }

    public func storyChoiceText(_ index: Int32) -> String? {
        guard isWaitingForStoryChoice else { return nil }
        // The first AVG selection routine forwards ParamStr[0...3] to the
        // buttons and then waits in this same call frame, without a list.
        if usesFirstTitleWindow,
           researchStopCallbackLocation?.sourceSHA256 == "9170e435c104355dc9f5f4f56ea106231bef2c33b07d3a024a7b2cba2cbdce0d" {
            guard (0..<4).contains(index), visibleStoryChoiceButtons.values.contains(index),
                  case .string(let value) = try? storage.readIndexed("ParamStr",index), !value.isEmpty
            else { return nil }
            return value
        }
        guard case .object(let list) = try? storage.read("SelectButtonList") else { return nil }
        return try? storage.lists[list]?.line(at: index)
    }

    public mutating func dispatchStoryChoice(_ index: Int32) throws {
        guard isWaitingForStoryChoice, index >= 0,
              case .object(let handle) = try storage.readIndexed("SelectButton", index),
              storage.enabledButtons.contains(handle), storage.buttonIsKnownUnlocked(handle),
              storage.buttonUserIntegers[handle]?[0] == index else {
            throw ResourceError.rejected("story_choice_not_selectable")
        }
        try dispatchStopCallback()
        pendingButton = handle
    }

    public var isDialogueWindowHidden: Bool { storage.systemPlayMode == 1 }

    public mutating func restoreDialogueWindow() {
        if isDialogueWindowHidden { storage.systemPlayMode = 0 }
    }

    public var windowViewButton: UInt64? {
        guard phase == .waitingForEvent, stopCallback != nil, stopCallbackFrameDepth == nil,
              timedStopRequest == nil, !isWaitingForStoryChoice,
              case .object(let handle) = try? storage.readIndexed("SysButton", 0),
              storage.enabledButtons.contains(handle), storage.buttonIsKnownUnlocked(handle),
              let target = storage.buttonUserStrings[handle]?[1],
              asciiLower(target) == "@@!avg_onsysbutton_view" else { return nil }
        return handle
    }

    package var researchWindowAutoButton: UInt64? {
        guard researchWindowAutoUnavailableReason == nil,
              case .object(let handle) = try? storage.readIndexed("SysButton", windowAutoIndex) else { return nil }
        return handle
    }
}

extension ScriptMachine {
    package var atSoundMenu: Bool {
        guard phase == .waitingForEvent, let site = playbackStatus.currentLocation else { return false }
        return (site.sourceSHA256 == "5ebcf8c924b57b75e92fdf74095812778a54d5f12f8e98f1156effded947f2aa" ||
                storage.isTitle02 && site.sourceSHA256 == SecondTitleProfile.musicSHA) &&
            site.lineNumber == 15 && stopCallbackFrameDepth == nil
    }

    package mutating func dispatchSoundCancelKey() throws {
        guard atSoundMenu else { throw ResourceError.rejected("sound_cancel_outside_menu") }
        try dispatchStopCallback()
        pendingLoadEscape = true
    }
}
