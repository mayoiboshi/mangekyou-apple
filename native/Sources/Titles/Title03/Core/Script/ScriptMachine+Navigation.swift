import Foundation

extension ScriptMachine {
    static func isStartupBackupSite(_ location: ScriptLocation, line: Int) -> Bool {
        location.sourceFile == "data7.pack/script/exceptionbackup/main.s" &&
            location.sourceSHA256 == "49ed941ece01f3c525dcefa8d99a79d7c5b9e2c9b6f9b9c2248afd820ce99929" &&
            location.lineNumber == line
    }

    static func isStartupCleanupSite(_ location: ScriptLocation, line: Int) -> Bool {
        guard location.sourceFile == "data0.pack/startup.s", location.lineNumber == line else { return false }
        if location.sourceSHA256 == "793c5f20ea7b732168e3211642853e19c4a4be969f2aab84f660616f3c7294d1" {
            return true
        }
        // R631 pins the third-title @@Free cleanup entry, backup deletion, and
        // system-scope e sites to the R305 startup.s copy; native PC cleanup
        // equivalence for this source remains not_tested.
        return location.sourceSHA256 == "7b718e29b2000a658fb66c93b7d48ad366e3625ba01a0ad9c6f34af54b94137e" &&
            [35, 37, 39].contains(line)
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
        (location.sourceFile == "data8.pack/script/title/main.s" && location.lineNumber == 81 &&
            location.sourceSHA256 == "affc85eb52bd090afa48af71c74910eb4bf11f13ac8123de3957a5dc2c3e141c") ||
        (location.sourceFile == "data7.pack/script/title/main.s" && location.lineNumber == 101 &&
            location.byteOffset == 1350 && location.byteLength == 15 &&
            location.rangeSHA256 == "4160550b75776335dba7ac7887cc662bc3c7dacfc873318ba447b812ab614254" &&
            location.sourceSHA256 == "d1bb44660f01e61abd6cc80b272c2e74cd16d2430ab70f8b288fe9fe678dafa0")
    }

    static func isTitleQuitCompletion(_ location: ScriptLocation) -> Bool {
        (location.sourceFile == "data8.pack/script/sequence/onquit.s" && location.lineNumber == 23 &&
            location.sourceSHA256 == "259ef0822d0b06c5d24b2178f8886f19070951097471c44546111ca8efb61a98") ||
        // R630 pinned the third-title OnQuit.s system-scope `e` at this exact
        // byte range. Its native dispatch is still an inferred candidate.
        (location.sourceFile == "data7.pack/script/sequence/onquit.s" && location.lineNumber == 19 &&
            location.byteOffset == 171 && location.byteLength == 2 &&
            location.rangeSHA256 == "0dcf6a495ccbd5bd969f99c08791513379d23ca2b71823738884a057901f6eec" &&
            location.sourceSHA256 == "c8f348d88aff21620ab13e3bb82cb279dcbf6dd9c5d42467184aeceb3b230895")
    }

    package var isWaitingForStartupBackupConfirmation: Bool {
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
        storage.markTitle03ButtonTailUnknown(button.id)
        try dispatchStopCallback(pointer: (button.x, button.y), click: true)
        pendingButton = button.id
        if accept { pendingSlotDeletion?.confirmed = true }
        else { pendingSlotDeletion = nil }
        if let selected = storage.selectedLocalResearchCheckpointMenuSlot,
           storage.localResearchCheckpointMenuSlots[selected] != nil {
            storage.localResearchCheckpointMenuAnswer = accept
            storage.confirmedLocalResearchCheckpointMenuSlot = accept ? selected : nil
        }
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
        storage.markTitle03ButtonTailUnknown(handle)
        try dispatchStopCallback(pointer: (x, y), click: true)
        pendingButton = handle
    }

    var localQuickSelection: Data? {
        let key = Data("selectsavedata.svd".utf8)
        guard nativeCommandProfile == .title03,
              storage.localResearchCheckpointMenuSlots[key]?.fileName == "SelectSaveData.mklocal",
              case .string(let selected) = try? storage.read("_SelectSaveFilename"),
              asciiLower(selected) == "selectsavedata.svd" else { return nil }
        return key
    }

    public mutating func dispatchSystemTaskMenuButton(_ handle: UInt64, x: Int32, y: Int32) throws {
        guard systemTaskMenuButtons.contains(handle) else {
            throw ResourceError.rejected("system_task_menu_button_not_selectable")
        }
        let selectedLocalSlotKey: Data? = {
            guard loadMenuButtons.contains(handle),
                  storage.buttonUserStrings[handle]?[0].map(asciiLower) == "@@!data",
                  let rawName = storage.buttonUserStrings[handle]?[1] else { return nil }
            let key = Data(asciiLower(rawName).utf8)
            return storage.localResearchCheckpointMenuSlots[key] == nil ? nil : key
        }()
        let clearsLocalSlotSelection = storage.buttonUserStrings[handle]?[0].map(asciiLower) == "@@!cancel"
        storage.markTitle03ButtonTailUnknown(handle)
        try dispatchStopCallback(pointer: (x, y), click: true)
        pendingButton = handle
        if let selectedLocalSlotKey {
            storage.selectedLocalResearchCheckpointMenuSlot = selectedLocalSlotKey
            storage.confirmedLocalResearchCheckpointMenuSlot = nil
            storage.localResearchCheckpointMenuAnswer = nil
        } else if clearsLocalSlotSelection {
            storage.selectedLocalResearchCheckpointMenuSlot = nil
            storage.confirmedLocalResearchCheckpointMenuSlot = nil
            storage.localResearchCheckpointMenuAnswer = nil
        }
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

    package var thirdTitleMenuCoverPointer: (x: Int32, y: Int32)? {
        guard canStartFromTitle, program.document.records.indices.contains(pc - 1) else { return nil }
        let location = program.document.records[pc - 1].location
        guard location.sourceFile == "data7.pack/script/title/main.s",
              location.sourceSHA256 == "d1bb44660f01e61abd6cc80b272c2e74cd16d2430ab70f8b288fe9fe678dafa0",
              location.lineNumber == 49,
              let cover = try? storage.read("coveron").integer, cover != 0 else { return nil }
        // The pinned callback dismisses the cover when the pointer moves past x=1000.
        return (1176, 177)
    }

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
        let text = storage.buttonText[handle]
        var font = ScriptStorage.MessageObject.FontSelection(legacyJapanese: text?.usesLegacyJapaneseOutput == true)
        var height: Int32 = 24
        var color: UInt32 = 0xffff_ffff
        for operation in text?.pendingOutput ?? [] {
            guard case .directive(let name, let values) = operation else { break }
            switch name {
            case "f": font.select(values)
            case "s" where values.count == 2: height = min(8192, max(1, values[1]))
            case "c" where values.count == 1: color = UInt32(bitPattern: values[0])
            default: break
            }
        }
        let key = "Font[\(font.slot)].Name"
        let fontName: String?
        if case .string(let name) = storage.fontOverrides[key] {
            fontName = name
        } else {
            fontName = try? storage.configuration?.value(for: key)
        }
        return ChoiceTextStyle(fontName: fontName, height: height, colorARGB: color)
    }

    public func storyChoiceText(_ index: Int32) -> String? {
        guard isWaitingForStoryChoice,
              case .object(let list) = try? storage.read("SelectButtonList") else { return nil }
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
              case .object(let handle) = try? storage.readIndexed("SysButton", 2) else { return nil }
        return handle
    }
}
