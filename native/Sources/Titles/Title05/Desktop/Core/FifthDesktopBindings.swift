import Foundation

// Built only into the local desktop engine. Voice buttons carry the callback
// and a character name in separate fields. Only the first is executable.
extension ScriptMachine {
    package mutating func registerFifthVoiceButtons() throws {
        guard phase == .waitingForEvent,
              let location = playbackStatus.currentLocation,
              location.sourceFile == "data9.pack/script/config/main.s",
              location.sourceSHA256 == "8683107c6c64219d222e04402d635b4d366b3968b7fb9d0b3fd0769e9729e462"
        else { return }
        for handle in storage.enabledButtons {
            guard storage.buttonResources[handle]?.sourceSHA256 ==
                    "4627b597fe38dc93a3d6124e3fec9683309426244a8d61bfeeb4ff916f9624d9",
                  let strings = storage.buttonUserStrings[handle],
                  let target = strings[0], asciiLower(target) == "@@!charavoice",
                  let name = strings[1], !name.isEmpty, !name.hasPrefix("@@"),
                  strings.count == 2 else { continue }
            let address = try program.label(target)
            guard program.ancestors[address].isEmpty else {
                throw ResourceError.rejected("fifth_config_voice_target_inside_block")
            }
            storage.buttonScriptTargets[handle] = target
        }
    }
}

extension ScriptMachine {
    /// The localized Yes/No script formats its message as [pc,%s]. Its
    /// literal prompt lives on the active dialog frame. Preserve the numeric
    /// code-unit instruction and all serialized text in the shared engine.
    package var fifthDisplayMessages: [MessageTextLayer] {
        let surface: String
        let prompt: String
        if playbackStatus.currentLocation?.sourceSHA256 ==
            "5ebcf8c924b57b75e92fdf74095812778a54d5f12f8e98f1156effded947f2aa",
           case .string(let caption) = try? storage.read("SeekCaption") {
            surface = "6bc736bafc4cd9201c690042ce31aab147a59d052a920212d6f043a4c673efc9"
            prompt = caption
        } else {
            guard let frame = storage.frames.reversed().first(where: { frame in
                guard let label = frame.entryLabel.map(asciiLower) else { return false }
                return label == "@@!dialogshowanswer" || label == "@@!dialogshowmessage" ||
                    label == "@@!dialogkeepmessageenable"
            }), let text = frame.stringParameters?.first else { return messageTextLayers }
            surface = "7c0cb9495c6a551403d42832ee067caa42d31677cfcbbb4ef0f4e3489ab70c55"
            prompt = text
        }
        guard !prompt.isEmpty, prompt.utf8.count <= 8192 else { return messageTextLayers }
        return storage.messages.keys.sorted().compactMap { handle in
            guard var message = storage.messages[handle] else { return nil }
            if message.background?.sourceSHA256 == surface,
               message.committedOutput.contains(.text("_")) {
                message.committedOutput = message.committedOutput.map { $0 == .text("_") ? .text(prompt) : $0 }
            }
            return projectedMessageTextLayer(handle: handle, message: message)
        }
    }
}

extension ScriptMachine {
    // Save an isolated overlay authenticated against the selected config.
    // A display value applied to this window still needs applying on the
    // next launch, even if the callback has already been acknowledged.
    package mutating func restoreFifthPreferences(from directory: SafeDirectory) throws -> String? {
        guard let data = try directory.readIfPresent("Configuration.json", limit: 65536) else { return nil }
        try applyResearchConfigurationOverlay(data)
        return data.sha256Hex
    }

    package mutating func finishFifthPreferences(_ task: ScriptMachine, in directory: SafeDirectory,
                                                expected: String?) throws -> String {
        guard systemTaskEntryLabel.map(asciiLower) == "@@!config" else {
            throw ResourceError.rejected("fifth_config_task_required")
        }
        var updated = self
        try updated.finishSystemLoadTask(task)
        // The menu resolves aliases in its own storage. Copy that verified
        // table so its actor checkboxes remain bound to the same characters.
        if let aliases = task.storage.voiceActorAliases {
            updated.storage.voiceActorAliases = aliases
            updated.storage.researchExpectedActorAliasSHA256 = try JSONEncoder().encode(aliases).sha256Hex
        }
        var saved = updated
        if !saved.storage.configDisplayOverrides.isEmpty { saved.storage.configDisplayNeedsHostUpdate = true }
        let data = try saved.encodeResearchConfigurationOverlay()
        let hash = data.sha256Hex
        if hash != expected {
            let destination = expected.map(SafeDirectory.AtomicDestinationExpectation.sha256) ?? .absent
            let receipt = try directory.replaceAtomically("Configuration.json", data: data, limit: 65536,
                                                          expectedDestination: destination)
            updated.lastSaveWriteIssue = receipt.directorySyncError.map {
                "configuration_committed_directory_sync_unconfirmed_errno_\($0)"
            }
        }
        self = updated
        return hash
    }

    package var fifthDialogueFont: String? { Self.messageFontName(0, storage: storage) }

    // Native font chooser for the verified configuration screen. Use the
    // same font slot 0 addressed by its OS dialog request.
    package mutating func chooseFifthDialogueFont(_ name: String?) throws {
        guard phase == .waitingForEvent,
              playbackStatus.currentLocation?.sourceSHA256 ==
                "8683107c6c64219d222e04402d635b4d366b3968b7fb9d0b3fd0769e9729e462",
              stopCallbackButtons.values.contains(where: { $0.array == "font_configbutton" && $0.index == 0 })
        else { throw ResourceError.rejected("fifth_font_menu_not_active") }
        if let name {
            guard (1...240).contains(name.utf8.count), !name.contains(where: { $0.isNewline || $0 == "\0" })
            else { throw ResourceError.rejected("fifth_invalid_font_name") }
            storage.fontOverrides["Font[0].Name"] = .string(name)
        } else {
            storage.fontOverrides.removeValue(forKey: "Font[0].Name")
        }
    }
}

extension ScriptMachine {
    /// Return the script's quality setting to the native renderer. The desktop
    /// host renders the low-quality mode at half linear resolution. It does
    /// not emulate a physical interlaced display. Window and refresh requests
    /// remain pending until AppKit reports their actual completion.
    package mutating func takeFifthRenderQuality() -> Bool {
        let key = "Interlace"
        guard let setting = storage.configDisplayOverrides[key] else {
            return (try? storage.configuration?.value(for: key)) == "1"
        }
        if storage.configDisplayNeedsHostUpdate {
            storage.configDisplayHostAppliedKeys.insert(key)
            let waiting = storage.configDisplayOverrides.keys.contains {
                !storage.configDisplayHostAppliedKeys.contains($0)
            }
            storage.configDisplayNeedsHostUpdate = waiting || storage.configDisplayRefreshRequested
            if !storage.configDisplayNeedsHostUpdate { storage.configDisplayHostApplied = true }
        }
        return setting != 0
    }
}
