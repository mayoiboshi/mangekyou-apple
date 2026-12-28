import Foundation

extension ScriptMachine {
    public var titleButtonArrayName: String {
        (try? storage.readIndexed("Button", 0)) != nil ? "Button" :
            ((try? storage.readIndexed("Select_Button", 0)) != nil ? "Select_Button" : "Button")
    }

    public var titleButtons: [UInt64: Int32] {
        guard phase == .waitingForEvent, stopCallbackFrameDepth == nil,
              stopCallback != nil, stopCallback == (try? program.label("@@!OnStopEvent")),
              pc > 0, asciiLower(program.document.records[pc - 1].location.sourceFile).hasSuffix("/script/title/main.s")
        else { return [:] }
        let arrayName = titleButtonArrayName
        var buttons: [UInt64: Int32] = [:]
        for index: Int32 in 0...5 {
            guard case .object(let handle) = try? storage.readIndexed(arrayName, index),
                  storage.enabledButtons.contains(handle), storage.buttonIsKnownUnlocked(handle),
                  storage.buttonScriptTargets[handle] != nil else { continue }
            if buttons[handle] == nil { buttons[handle] = index }
        }
        return buttons
    }

    /// Enabled, unlocked button objects reachable through current global arrays
    /// while a stop callback is waiting. The host must keep the array identity
    /// because callbacks such as album and memory menus index non-`Button`
    /// arrays when resolving the selected object.
    public var stopCallbackButtons: [UInt64: StopCallbackButton] {
        guard phase == .waitingForEvent, stopCallbackFrameDepth == nil, stopCallback != nil else { return [:] }
        let hostManagedButtons = hostManagedWindowButtonHandles
        var arrays = storage.system
        arrays.merge(storage.global, uniquingKeysWith: { _, global in global })
        if let locals = storage.frames.last?.locals {
            arrays.merge(locals, uniquingKeysWith: { _, local in local })
        }
        var candidates: [UInt64: [StopCallbackButton]] = [:]
        for (key, binding) in arrays {
            guard let array = String(data: key, encoding: .utf8),
                  array.range(of: #"^#?[a-z_][a-z_0-9]*$"#, options: .regularExpression) != nil else { continue }
            for (offset, value) in binding.elements.enumerated() {
                guard let index = Int32(exactly: offset), case .object(let handle) = value,
                      storage.buttons.contains(handle), storage.enabledButtons.contains(handle),
                      storage.buttonIsKnownUnlocked(handle), !hostManagedButtons.contains(handle),
                      stopCallbackTarget(handle) != nil else { continue }
                candidates[handle, default: []].append(.init(array: array, index: index))
            }
        }
        // Select_Button is authoritative at the first title's own stop. A
        // previously clicked button can also be referenced by a script local.
        if usesFirstTitleWindow, titleButtonArrayName == "Select_Button" {
            for (handle, index) in titleButtons {
                let exact = StopCallbackButton(array: "select_button", index: index)
                if candidates[handle]?.contains(exact) == true { candidates[handle] = [exact] }
            }
        }
        // Do not infer a callback array from an otherwise ambiguous alias.
        return candidates.compactMapValues { matches in
            guard matches.count == 1, let button = matches.first else { return nil }
            if button.array == "sysbutton", button.index == windowSkipIndex, !allowsDialogueSkipAtCurrentWait { return nil }
            return button
        }
    }

    public var stopCallbackUserInputButtons: [UInt64: StopCallbackButton] {
        guard phase == .waitingForEvent, stopCallbackFrameDepth == nil, stopCallback != nil else { return [:] }
        var arrays = storage.system
        arrays.merge(storage.global, uniquingKeysWith: { _, global in global })
        if let locals = storage.frames.last?.locals {
            arrays.merge(locals, uniquingKeysWith: { _, local in local })
        }
        var candidates: [UInt64: [StopCallbackButton]] = [:]
        for (key, binding) in arrays {
            guard let array = String(data: key, encoding: .utf8),
                  array.range(of: #"^#?[a-z_][a-z_0-9]*$"#, options: .regularExpression) != nil else { continue }
            for (offset, value) in binding.elements.enumerated() {
                guard let index = Int32(exactly: offset), case .object(let handle) = value,
                      storage.buttons.contains(handle), storage.enabledButtons.contains(handle),
                      storage.buttonIsKnownUnlocked(handle), !hostManagedWindowButtonHandles.contains(handle),
                      (storage.buttonUserIntegers[handle]?[0] != nil ||
                       !(storage.buttonUserStrings[handle]?[0]?.isEmpty ?? true)) else { continue }
                candidates[handle, default: []].append(.init(array: array, index: index))
            }
        }
        return candidates.compactMapValues { matches in
            guard matches.count == 1 else { return nil }
            return matches.first
        }
    }

    public var stopCallbackImageInputs: [UInt64: StopCallbackButton] {
        guard phase == .waitingForEvent, stopCallbackFrameDepth == nil, stopCallback != nil else { return [:] }
        var arrays = storage.system
        arrays.merge(storage.global, uniquingKeysWith: { _, global in global })
        if let locals = storage.frames.last?.locals {
            arrays.merge(locals, uniquingKeysWith: { _, local in local })
        }
        var candidates: [UInt64: [StopCallbackButton]] = [:]
        for (key, binding) in arrays {
            guard let array = String(data: key, encoding: .utf8),
                  array.range(of: #"^#?[a-z_][a-z_0-9]*$"#, options: .regularExpression) != nil else { continue }
            for (offset, value) in binding.elements.enumerated() {
                guard let index = Int32(exactly: offset), case .object(let handle) = value,
                      let image = storage.images[handle], image.enabled,
                      let inputMask = image.inputMask, inputMask != 0 else { continue }
                candidates[handle, default: []].append(.init(array: array, index: index))
            }
        }
        return candidates.compactMapValues { matches in
            guard matches.count == 1 else { return nil }
            return matches.first
        }
    }

    public var loadMenuButtons: Set<UInt64> {
        guard phase == .waitingForEvent, stopCallbackFrameDepth == nil,
              stopCallback != nil, stopCallback == (try? program.label("@@!OnStopEvent")),
              pc > 0, asciiLower(program.document.records[pc - 1].location.sourceFile).hasSuffix("/script/saveload/main_load.s")
        else { return [] }
        return Set(storage.enabledButtons.filter {
            storage.buttonIsKnownUnlocked($0) &&
            ["@@!pagechange", "@@!cancel", "@@!data", "@@!quickload", "@@!delete"].contains((storage.buttonUserStrings[$0]?[0]).map(asciiLower) ?? "")
        })
    }

    public var saveMenuButtons: Set<UInt64> {
        guard phase == .waitingForEvent, stopCallbackFrameDepth == nil,
              stopCallback != nil, stopCallback == (try? program.label("@@!OnStopEvent")),
              pc > 0, asciiLower(program.document.records[pc - 1].location.sourceFile).hasSuffix("/script/saveload/main_save.s")
        else { return [] }
        return Set(storage.enabledButtons.filter {
            storage.buttonIsKnownUnlocked($0) &&
            ["@@!pagechange", "@@!cancel", "@@!data", "@@!delete"].contains((storage.buttonUserStrings[$0]?[0]).map(asciiLower) ?? "")
        })
    }

    public var isWaitingInDialogueLog: Bool {
        isLinkedLogTask && phase == .waitingForEvent && stopCallbackFrameDepth == nil &&
            stopCallback != nil && stopCallback == (try? program.label("@@!OnStopEvent")) &&
            pc > 0 && asciiLower(program.document.records[pc - 1].location.sourceFile).hasSuffix("/script/log/main.s")
    }

    package var dialogueLogButtons: Set<UInt64> {
        guard isWaitingInDialogueLog else { return [] }
        return Set(storage.enabledButtons.filter {
            storage.buttonIsKnownUnlocked($0) &&
                ["@@!logjump", "@@!voice", "@@!cancel"].contains(storage.buttonUserStrings[$0]?[0].map(asciiLower) ?? "")
        })
    }

    private var logJumpButtons: Set<UInt64> {
        dialogueLogButtons.filter { storage.buttonUserStrings[$0]?[0].map(asciiLower) == "@@!logjump" }
    }

    public var systemTaskMenuButtons: Set<UInt64> { loadMenuButtons.union(saveMenuButtons).union(dialogueLogButtons) }

    package func logJumpButton(named name: String) throws -> UInt64? {
        let matches = logJumpButtons.filter { storage.buttonUserStrings[$0]?[1].map(asciiLower) == asciiLower(name) }
        guard matches.count <= 1 else { throw ResourceError.rejected("log_jump_button_ambiguous") }
        return matches.first
    }

    package var visibleLogJumpCheckpoints: [String] {
        logJumpButtons.compactMap { storage.buttonUserStrings[$0]?[1] }.sorted()
    }

    public var systemTaskSlotAccessibilityLabels: [UInt64: String] {
        let buttons = systemTaskMenuButtons.filter {
            let action = storage.buttonUserStrings[$0]?[0].map(asciiLower)
            return action == "@@!data" || action == "@@!delete" || action == "@@!logjump" || action == "@@!voice"
        }
        return buttons.reduce(into: [:]) { labels, handle in
            let action = storage.buttonUserStrings[handle]?[0].map(asciiLower)
            if action == "@@!logjump" || action == "@@!voice" {
                labels[handle] = action == "@@!voice" ? "重播语音" : "回到这条对白"
                return
            }
            let verb = action == "@@!delete" ? "删除" : (saveMenuButtons.contains(handle) ? "保存" : "读取")
            let rawName = storage.buttonUserStrings[handle]?[1] ?? ""
            let filename = (rawName as NSString).lastPathComponent
            let stem = (filename as NSString).deletingPathExtension
            let prefix = "savedata"
            let suffix = asciiLower(stem).hasPrefix(prefix) ? String(stem.dropFirst(prefix.count)) : ""
            guard filename.lowercased().hasSuffix(".svd"), let index = Int(suffix), index >= 0 else {
                labels[handle] = "\(verb)存档槽"
                return
            }
            labels[handle] = "\(verb)存档槽 \(index + 1)"
        }
    }

    package func saveSlotButton(named name: String) throws -> UInt64? {
        let matches = saveMenuButtons.filter {
            storage.buttonUserStrings[$0]?[0].map(asciiLower) == "@@!data" &&
                storage.buttonUserStrings[$0]?[1].map(asciiLower) == asciiLower(name)
        }
        guard matches.count <= 1 else { throw ResourceError.rejected("save_slot_button_ambiguous") }
        return matches.first
    }

    package func registeredSaveSlotSHA256(named name: String) -> String? {
        saveSources[Data(asciiLower(name).utf8)]?.sha256
    }

    package func deleteSlotButton(named name: String) throws -> UInt64? {
        guard try storage.containsSessionSave(name) else { return nil }
        let matches = systemTaskMenuButtons.filter {
            storage.buttonUserStrings[$0]?[0].map(asciiLower) == "@@!delete" &&
                storage.buttonUserStrings[$0]?[1].map(asciiLower) == asciiLower(name)
        }
        guard matches.count <= 1 else { throw ResourceError.rejected("delete_slot_button_ambiguous") }
        return matches.first
    }

    public func isLoadMenuCancelButton(_ handle: UInt64) -> Bool {
        (storage.buttonUserStrings[handle]?[0]).map(asciiLower) == "@@!cancel"
    }

    package func loadSlotButton(named name: String) throws -> UInt64? {
        guard try storage.containsSessionSave(name) else { return nil }
        let matches = loadMenuButtons.filter {
            storage.buttonUserStrings[$0]?[0].map(asciiLower) == "@@!data" &&
                storage.buttonUserStrings[$0]?[1].map(asciiLower) == asciiLower(name)
        }
        guard matches.count <= 1 else { throw ResourceError.rejected("load_slot_button_ambiguous") }
        return matches.first
    }

    package var isWaitingForLoadConfirmation: Bool {
        guard phase == .waitingForEvent, stopCallbackFrameDepth == nil,
              let stopCallback, stopCallback == (try? program.label("@@!Dialog_YesNoOnStop")),
              pc > 0 else { return false }
        let source = asciiLower(program.document.records[pc - 1].location.sourceFile)
        return source.hasSuffix("/script/dialog/main.s") || source.hasSuffix("/library/dialog/main.s")
    }

    static let startupBackupSources: [String: Set<String>] = [
        "data7.pack/script/exceptionbackup/main.s": [
            "49ed941ece01f3c525dcefa8d99a79d7c5b9e2c9b6f9b9c2248afd820ce99929",
            "8ead4af5fbbe939b499f99ef6facf64ada0502d586f4f9c43f1e7229dc1bd9d0",
        ],
        "data9.pack/script/exceptionbackup/main.s": ["df5bcc09163ade55df4892cbfafd8dfd39ee9232e9b2640a898485b87553128f"],
    ]
}
