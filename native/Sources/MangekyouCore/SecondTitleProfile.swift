import Foundation

/// Identity of the second-title installation. The Mac host owns a distinct
/// save namespace. Windows slots, system files and header templates are not
/// accepted as Orchard saves for this title.
package enum SecondTitleProfile {
    package static let executableSHA256 = "f4b36fbbdb42bae105517354d3ce02412c8a5ab7e55703dd37f15805afcd2d08"
    package static let configSHA256 = "5f1ba4cb1642dd21fb25b67bb42518318a0110d40b17284a100d035e124bc3f3"
    package static let configScriptSHA = "e2692ec865584f240178def71c1aaa4361c932bc4a474b13d901e3f4f8c50fc5"
    package static let dialogSurfaceSHA = "e9e051914a635c38f06a211b0c1bc9789a0e373ce6ac3218657c6bb2b5863014"
    package static let albumSHA = "55a8a734d2887a2eae5332abd365c4f4cd214abe0123e5ce53b0062f72bec141"
    package static let viewerSHA = "2d76d4ea741b0a846375ae8176e03b9f54361a1e45ab11bd493e6e3534359cc1"
    package static let memorySHA = "f89e3a4f96848f84e5655235eb443c6ee11ca5e4df5d3dc4a96a2127e2c23428"
    package static let trackSHA = "87ae235a32570fa08551f789452c350b7b392767006f05f6dfe4b0544a469c13"
    package static let musicSHA = "ec584ad66fd14e711291073f304afd79bc421b1970835703c4e584fc35f95342"
    static let configLayoutSHA = "68b13a460cc0e55d689959291e62387361443d4972e44e057ca71ab3e0047d59"
    static let configKnobSHA = "1bf2d1cd0df639fdcc2a18ff0e8c5ff1e5884b14d9f1cc37bd39c5b9280a49e5"
    static let configTracks: [String:Int32] = [
        "f1f63822d96d87e4210836f2f1441faa2fdd4bdcb6f38f183211272df5b9199a":480,
        "729b08c3d4230cb64b55890a45a53a7e628d2c82cde43b9bbdd5ae9273d8985b":256,
    ]
    package static let startupSHA256 = "7b718e29b2000a658fb66c93b7d48ad366e3625ba01a0ad9c6f34af54b94137e"
    package static let titleSHA256 = "511e6fe6e737d44daba9ff61bd685cda2fa70f99aeeccfaf3ee3688c7abe450a"
    static let quitSHA256 = "c8f348d88aff21620ab13e3bb82cb279dcbf6dd9c5d42467184aeceb3b230895"
    static let resetSHA256 = "45df25b462137c29e276d9fcf2851eaeafd2fe6747914f7c7fbe1b8f0ad03771"

    static func leavesRouteCase(_ jump: ScriptLocation, from block: ScriptLocation, to label: ScriptLocation) -> Bool {
        guard jump.sourceFile == "data7.pack/avg/include_route.s",
            jump.sourceSHA256 == "a891500669b0c2ffefd010d4a8f468a875ac2ed736db1809d4c0b2e02332a66e",
            block.sourceFile == jump.sourceFile, block.sourceSHA256 == jump.sourceSHA256
        else { return false }
        switch (block.lineNumber, jump.lineNumber) {
        case (170, 172), (188, 190):
            return label.sourceFile == "data8.pack/scenario/root.s"
                && label.sourceSHA256 == "5b3a56632c77a90ae561fc9c8c23d81d802d55b32722bcecebd5e1450a1b5a02"
        case (170, 174):
            return label.sourceFile.hasPrefix("data6.pack/scenario/本編/")
                || label.sourceFile.hasPrefix("data8.pack/scenario/本編/")
        default:
            return false
        }
    }

    // Version 10 is the supported native writer layout. Both markers are
    // local format identifiers, independent of any Windows save headers.
    static let slotMarker = marker("Orchard.Mangekyou.02.slot.v1")
    package static let systemMarker = marker("Orchard.Mangekyou.02.system.v1") + Data("OR02".utf8)

    private static func marker(_ name: String) -> Data {
        let prefix = Data(name.utf8)
        return prefix + Data(repeating: 0, count: 40 - prefix.count)
    }
}

extension ScriptMachine {
    // The local Yes/No control formats its prompt through [pc,%s]. The generic
    // projection maps a nonnumeric code unit to "_". Show the live argument
    // on that one surface, without editing the VM's committed text or saves.
    package var secondDisplayMessages: [MessageTextLayer] {
        guard storage.isTitle02 else { return messageTextLayers }
        let locale = repository?.secondLocalization
        let dialog = storage.frames.reversed().first { frame in
            guard let label = frame.entryLabel.map(asciiLower) else { return false }
            return ["@@!dialogshowanswer","@@!dialogshowmessage","@@!dialogkeepmessageenable"].contains(label)
        }
        let prompt = dialog?.stringParameters?.first
        let task = playbackStatus.currentLocation?.sourceFile ?? ""
        let menu = task.contains("/script/saveload/") || task.contains("/script/config/") || task.contains("/script/dialog/")
        let inMusic = task.contains("/script/soundmode/")
        if prompt == nil && !(menu && locale != nil) && !inMusic { return messageTextLayers }
        return storage.messages.keys.sorted().compactMap { handle in
            guard var item = storage.messages[handle] else { return nil }
            if item.background?.sourceSHA256 == SecondTitleProfile.dialogSurfaceSHA,
               let prompt, !prompt.isEmpty, prompt.utf8.count <= 8192 {
                let translated = locale?.prompt(prompt,frames:storage.frames) ?? prompt
                item.committedOutput = item.committedOutput.map { $0 == .text("_") ? .text(translated) : $0 }
            } else if inMusic, item.background?.sourceSHA256 ==
                "6bc736bafc4cd9201c690042ce31aab147a59d052a920212d6f043a4c673efc9",
                case .string(let text) = try? storage.read("SeekCaption"), text.utf8.count < 8192 {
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
            return projectedMessageTextLayer(handle:handle,message:item)
        }
    }

    package var secondDialogueFont: String? { Self.messageFontName(0, storage:storage) }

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
            return (try? storage.configuration?.value(for:"Interlace")) == "1"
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
                let text = try? storage.configuration?.value(for:name)
                let value = storage.configMessageOverrides[name] ?? text.flatMap(ScriptExpression.integerTextCache) ?? fallback
                return Int64(min(60000,max(0,value)))
            }
            let fixed = setting("AutoPlayClickTime",default:1200)
            let perCharacter = setting("AutoPlayWaitTime",default:40)
            let count = Int64(storage.dialogueLogEntries.last?.text.utf16.count ?? 0)
            storage.systemAutoPlayValue = Int32(clamping:fixed + count * perCharacter)
        }
        storage.systemAutoPlayValue = max(0,storage.systemAutoPlayValue - min(ticks,storage.systemAutoPlayValue))
        try dispatchStopCallback(elapsedTicks:ticks)
    }
}

extension ScriptMachine {
    /// The log's Voice_Sub plays on volume type 1. The original script splits
    /// a speaker at the full-width delimiter before consulting the actor slots.
    package func secondHistoryGain(speaker: String) throws -> Float {
        guard storage.isTitle02 else { throw ResourceError.rejected("second_history_volume_title") }
        if try storage.configAudioSlot(1,volume:false) == 1 { return 0 }
        let bus = try storage.configAudioSlot(1,volume:true)
        let name = String(speaker.prefix { $0 != "＠" })
        var voice: Int32 = 256
        if let i = storage.voiceActorAliases?.firstIndex(where:{ aliases in
            aliases.contains { $0 == "*" || $0.utf8.elementsEqual(name.utf8) }
        }) {
            let slot = Int32(i)
            let muteKey = try storage.configuration?.value(for:"ActorMute[\(i)]")
            let gainKey = try storage.configuration?.value(for:"ActorVolume[\(i)]")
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
