import Foundation

extension ScriptMachine {
    // The local Yes/No control formats its prompt through [pc,%s]. The generic
    // projection maps a nonnumeric code unit to "_". Show the live argument
    // on that one surface, without editing the VM's committed text or saves.
    package var secondDisplayMessages: [MessageTextLayer] {
        guard storage.isTitle02 else { return messageTextLayers }
        let locale = repository?.secondLocalization
        let dialog = storage.frames.reversed().first { frame in
            guard let label = frame.entryLabel.map(asciiLower) else { return false }
            return ["@@!dialogshowanswer", "@@!dialogshowmessage", "@@!dialogkeepmessageenable"].contains(label)
        }
        let prompt = dialog?.stringParameters?.first
        let task = playbackStatus.currentLocation?.sourceFile ?? ""
        let menu =
            task.contains("/script/saveload/") || task.contains("/script/config/") || task.contains("/script/dialog/")
        let inMusic = task.contains("/script/soundmode/")
        if prompt == nil && !(menu && locale != nil) && !inMusic { return messageTextLayers }
        return storage.messages.keys.sorted().compactMap { handle in
            guard var item = storage.messages[handle] else { return nil }
            if item.background?.sourceSHA256 == SecondTitleProfile.dialogSurfaceSHA,
                let prompt, !prompt.isEmpty, prompt.utf8.count <= 8192
            {
                let translated = locale?.prompt(prompt, frames: storage.frames) ?? prompt
                item.committedOutput = item.committedOutput.map { $0 == .text("_") ? .text(translated) : $0 }
            } else if inMusic,
                item.background?.sourceSHA256 == "6bc736bafc4cd9201c690042ce31aab147a59d052a920212d6f043a4c673efc9",
                case .string(let text) = try? storage.read("SeekCaption"), text.utf8.count < 8192
            {
                let caption = locale?.musicCaption(text) ?? text
                item.committedOutput = item.committedOutput.map { $0 == .text("_") ? .text(caption) : $0 }
            } else if menu, locale != nil {
                item.committedOutput = item.committedOutput.map { command in
                    guard case .text(let value) = command else { return command }
                    switch value {
                    case "データなし": return .text("没有存档")
                    case "「サンプルテキスト」": return .text("「 美 少 女 万 华 镜 」")
                    case "   美 少 女 万 華 鏡": return .text("   美 少 女 万 华 镜　")
                    default: return command
                    }
                }
            }
            return projectedMessageTextLayer(handle: handle, message: item)
        }
    }

    package var secondDialogueFont: String? { Self.messageFontName(0, storage: storage) }

    package mutating func chooseSecondDialogueFont(_ name: String?) throws {
        guard storage.isTitle02, phase == .waitingForEvent,
            playbackStatus.currentLocation?.sourceSHA256 == SecondTitleProfile.configScriptSHA,
            stopCallbackButtons.values.contains(where: { $0.array == "font_configbutton" && $0.index == 0 })
        else { throw ResourceError.rejected("second_font_menu_not_active") }
        if let name {
            guard (1...240).contains(name.utf8.count), !name.contains(where: { $0.isNewline || $0 == "\0" })
            else { throw ResourceError.rejected("second_font_name") }
            storage.fontOverrides["Font[0].Name"] = .string(name)
        } else {
            storage.fontOverrides.removeValue(forKey: "Font[0].Name")
        }
    }

    package mutating func secondRenderQuality() -> Bool {
        guard storage.isTitle02 else { return false }
        guard let interlace = storage.configDisplayOverrides["Interlace"] else {
            return (try? storage.configuration?.value(for: "Interlace")) == "1"
        }
        if storage.configDisplayNeedsHostUpdate {
            storage.configDisplayHostAppliedKeys.insert("Interlace")
            let changed = storage.configDisplayOverrides.keys.contains {
                !storage.configDisplayHostAppliedKeys.contains($0)
            }
            storage.configDisplayNeedsHostUpdate = changed || storage.configDisplayRefreshRequested
            if !storage.configDisplayNeedsHostUpdate { storage.configDisplayHostApplied = true }
        }
        return interlace != 0
    }
}

extension ScriptMachine {
    /// In this edition the auto callback checks the remaining countdown
    /// every fourth event and then tests the live voice channel itself.
    package mutating func advanceSecondAuto(ticks: Int32, newLine: Bool) throws {
        guard storage.isTitle02, isResearchMessageAutoWait, isDialogueAutoActive, ticks >= 0 else {
            throw ResourceError.rejected("second_auto_clock_outside_dialogue")
        }
        if newLine {
            func setting(_ name: String, default fallback: Int32) -> Int64 {
                let text = try? storage.configuration?.value(for: name)
                let value =
                    storage.configMessageOverrides[name] ?? text.flatMap(ScriptExpression.integerTextCache) ?? fallback
                return Int64(min(60000, max(0, value)))
            }
            let fixed = setting("AutoPlayClickTime", default: 1200)
            let perCharacter = setting("AutoPlayWaitTime", default: 40)
            let count = Int64(storage.dialogueLogEntries.last?.text.utf16.count ?? 0)
            storage.systemAutoPlayValue = Int32(clamping: fixed + count * perCharacter)
        }
        storage.systemAutoPlayValue = max(0, storage.systemAutoPlayValue - min(ticks, storage.systemAutoPlayValue))
        try dispatchStopCallback(elapsedTicks: ticks)
    }
}

extension ScriptMachine {
    /// The log's Voice_Sub plays on volume type 1. The original script splits
    /// a speaker at the full-width delimiter before consulting the actor slots.
    package func secondHistoryGain(speaker: String) throws -> Float {
        guard storage.isTitle02 else { throw ResourceError.rejected("second_history_volume_title") }
        if try storage.configAudioSlot(1, volume: false) == 1 { return 0 }
        let bus = try storage.configAudioSlot(1, volume: true)
        let name = String(speaker.prefix { $0 != "＠" })
        var voice: Int32 = 256
        if let i = storage.voiceActorAliases?.firstIndex(where: { aliases in
            aliases.contains { $0 == "*" || $0.utf8.elementsEqual(name.utf8) }
        }) {
            let slot = Int32(i)
            let muteKey = try storage.configuration?.value(for: "ActorMute[\(i)]")
            let gainKey = try storage.configuration?.value(for: "ActorVolume[\(i)]")
            let mute = storage.actorMuteOverrides[slot] ?? muteKey.flatMap(ScriptExpression.integerTextCache) ?? 0
            if mute != 0 { return 0 }
            voice = storage.actorVolumeOverrides[slot] ?? gainKey.flatMap(ScriptExpression.integerTextCache) ?? 256
        }
        guard (0...256).contains(bus), (0...256).contains(voice) else {
            throw ResourceError.rejected("second_history_gain_outside_profile")
        }
        return Float(bus * voice) / 65536
    }
}
