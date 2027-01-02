import Foundation

extension ScriptRepository {
    /// Both rendering and save encoding must read a bound face through the
    /// same verified catalog. A replay need not have a loose copy of it.
    package func firstFaceData(_ location: ScriptLocation) throws -> Data? {
        guard let logical = FirstTitleProfile.faceName(location.sourceFile),
              catalog.reference(forPhysical: "data0.pack/startup.s")?.sourceSHA256 == FirstTitleProfile.startup
        else { return nil }
        var reader = self
        let (reference, bytes) = try reader.readResource(logical, byteLimit: FirstTitleProfile.faceByteLimit)
        guard reference.wholeFileLocation(byteLength: bytes.count) == location else {
            throw ResourceError.rejected("first_face_binding_identity")
        }
        return bytes
    }
}

extension ScriptMachine {
    /// The five controls of the first title use different indices. Bind the
    /// layout to the startup identity and keep per-button target checks.
    package var usesFirstTitleWindow: Bool {
        repository?.catalog.reference(forPhysical: "data0.pack/startup.s")?.sourceSHA256 ==
            FirstTitleProfile.startup
    }

    private func firstSlotSites(_ location: ScriptLocation) -> (delete: Int, notice: Int)? {
        guard usesFirstTitleWindow, systemLoadTaskID != nil else { return nil }
        switch location.sourceSHA256 {
        case "b6c3fee4ccb95c2143dc1c67646f8b03f975bebe78fd69f78aacc2201444b6eb": return (95, 113)
        case "b89c8b2b642e4ebb74be5a0c60365b80a0c93373621bd8f0d7bfd5477ad27dcb": return (92, 110)
        default: return nil
        }
    }

    // Both file menus switch to the primary dat table for the confirmed delete.
    // Slot publication still checks the selected name, digest and on-disk file.
    func permitsFirstSlotDeletion(at location: ScriptLocation) -> Bool {
        pendingSlotDeletion?.confirmed == true && firstSlotSites(location)?.delete == location.lineNumber
    }

    package struct FirstSlotDeletionNotice: Sendable {
        package let title, message, dismissal: String
        package let fileChanged: Bool
    }

    // These two failure branches display a single close button, then refresh
    // the same page. No dialog result is read by the script.
    mutating func presentFirstSlotDeletionError(_ step: inout ScriptStep) throws {
        let location = step.record.location
        guard firstSlotSites(location)?.notice == location.lineNumber, let issue = lastSaveWriteIssue,
              step.record.fields.count == 9,
              case .object(let handle) = try step.record.readOperand(0, in: step.storage,
                  rejectingMutation: "mutating_slot_error_list"),
              let list = step.storage.lists[handle], list.lineCount == 5 else {
            throw ResourceError.rejected("first_slot_error_dialog_outside_profile")
        }
        firstSlotDeletionNotice = try FirstSlotDeletionNotice(
            title: step.callLabel(2), message: list.rawLines.joined(separator: "\n"),
            dismissal: step.callLabel(5), fileChanged: issue == "atomic_replace_destination_changed" ||
                issue == "save_delete_destination_changed")
        step.action = "first_slot_deletion_notice"
    }

    package mutating func takeFirstSlotDeletionNotice() -> FirstSlotDeletionNotice? {
        defer { firstSlotDeletionNotice = nil }
        return firstSlotDeletionNotice
    }

    /// The original AVG callback reads sys ?ap on every tick and resumes
    /// only at zero. The speaker's own channel can still defer the play.
    mutating func advanceFirstDialogueWait(elapsed: Int32, clicked: Bool) {
        guard usesFirstTitleWindow, isResearchMessageAutoWait else { return }
        if clicked || (3...5).contains(storage.systemPlayMode) {
            storage.systemAutoPlayValue = 0
        } else if elapsed > 0, storage.systemPlayMode == 2 {
            storage.systemAutoPlayValue = max(0, max(0, storage.systemAutoPlayValue) - elapsed)
        }
    }

    package var acceptsFirstDialogueInput: Bool {
        usesFirstTitleWindow && phase == .waitingForEvent && stopCallbackFrameDepth == nil &&
            !isWaitingForStoryChoice && (isResearchMessageTextWait || isResearchMessageAutoWait) &&
            storage.systemKeyEnabled != false
    }

    /// The story alternates between AVG callbacks and explicit \clk
    /// instructions (in particular while the kaleidoscope is playing).
    /// The saved program counter already points past the active wait.
    package var firstStoryClickWait: Bool {
        guard phase == .waiting, clickWaitRemaining != nil, systemLoadTaskID == nil,
              usesFirstTitleWindow, pc > 0, program.document.records.indices.contains(pc - 1)
        else { return false }
        let record = program.document.records[pc - 1]
        return record.kind == .command && record.command == "clk" &&
            record.location.sourceFile.hasPrefix("data0.pack/scenario/ks_01/kk_")
    }

    /// Hints for the host's decoder only. Never load a new script, execute
    /// ahead or decide a branch. Only the actual sound request starts a track.
    package var firstSkipAudioPaths: [String] {
        guard liveDialogueSkipIsActive, acceptsFirstDialogueInput,
              let catalog = repository?.catalog, let story = researchCurrentStoryDialoguePosition else { return [] }
        func available(_ name: String) -> Bool {
            catalog.reference(forPhysical: "data1.pack/" + name) != nil || (try? catalog.isIndexed(name)) == true
        }
        for frame in storage.frames.reversed() {
            guard let records = frame.returnProgram?.document.records, let index = frame.returnIndex,
                  index > 0, records.indices.contains(index - 1), records[index - 1].location == story
            else { continue }
            var voices = [String]()
            var music: String?
            for record in records[index...].prefix(192) {
                guard record.location.sourceFile == story.sourceFile else { break }
                if voices.count < 2, record.kind == .sound, let id = record.identifier, id.hasSuffix("％") {
                    let name = "voice/\(asciiLower(String(id.dropLast()))).ogg"
                    if !voices.contains(name), available(name) { voices.append(name) }
                } else if music == nil, record.kind == .lineTag, record.command == "mload",
                          record.fields.count >= 2, record.fields[0].value == "BGM1" {
                    let name = asciiLower(record.fields[1].value)
                    if name.hasPrefix("nbgm"), available("music/\(name).ogg") {
                        music = "music/\(name).ogg"
                    }
                }
                if voices.count == 2 && music != nil { break }
            }
            if let music { voices.append(music) }
            return voices
        }
        return []
    }

    package var firstCanHideWindow: Bool {
        guard acceptsFirstDialogueInput, !isDialogueWindowHidden,
              let entry = storage.systemKeyBindings[0x10020] else { return false }
        return asciiLower(entry.name) == "view"
    }

    package mutating func hideFirstDialogueWindow() throws {
        guard firstCanHideWindow else { throw ResourceError.rejected("first_view_binding_unavailable") }
        cancelLiveDialogueSkip()
        storage.systemPlayMode = 1
    }

    package var firstCanOpenConfiguration: Bool {
        guard acceptsFirstDialogueInput, !isDialogueWindowHidden,
              let key = storage.systemKeyBindings[0x1001b],
              asciiLower(key.name) == "config", key.target.map(asciiLower) == "@@!config",
              case .object(let handle) = try? storage.readIndexed("SysButton", windowConfigurationIndex) else {
            return false
        }
        return storage.enabledButtons.contains(handle) && storage.buttonIsKnownUnlocked(handle)
    }

    package static let firstConfigurationPage = "915835db552e4eb515a12a26a799ebc72737511cb129657191d7efca0a211872"
    package static let firstMusicPage = "07f5a87383060824ff22bbce6be75ab0e60faa129e340dcc717f722a3b90eea8"
    package static let firstAlbumPage = "96d6310a20d6b9cd5b186ff48d52ff02bdbfc2f0f61dc2d142375154c2977e68"
    package static let firstReplayPage = "a07f9bb53532b2b906ae7dabdf35f215ec8050158a779a3b58534782d84b4a3d"

    func canRestoreFirstStoryKeys(at location: ScriptLocation) -> Bool {
        // Title 01 Avg_Create checks vexs (declaration), then creates a
        // zero-initialized integer. The key table itself isn't serialized.
        guard storage.global[Data("avg_initflag".utf8)]?.first.integer != nil else { return false }
        switch asciiLower(location.sourceFile) {
        case "data7.pack/library/avg/avgsystem_custom.s":
            return location.sourceSHA256 == "461525d07e5911c522442a667a1c70c944c337bd48fce61b2c4963ecdf836c6e"
        case "data8.pack/library/avg/avgsystem_custom.s":
            return location.sourceSHA256 == "857c2123cba15b7eb77193129e9d01976df96f16ae238be089fd8796676c3e46"
        default: return false
        }
    }

    package var isFirstAlbumViewer: Bool {
        guard usesFirstTitleWindow, phase == .waitingForEvent,
              let callback = researchStopCallbackLocation else { return false }
        return callback.sourceSHA256 == Self.firstAlbumPage && callback.lineNumber == 162
    }

    // Only the rendering pass can apply the quality setting. Full-screen
    // switches and refreshes still require the window's own acknowledgement.
    package mutating func takeFirstRenderQuality() -> Bool {
        guard usesFirstTitleWindow else { return false }
        let key = "Interlace"
        guard let value = storage.configDisplayOverrides[key] else {
            return (try? storage.configuration?.value(for: key)) == "1"
        }
        if storage.configDisplayNeedsHostUpdate {
            storage.configDisplayHostAppliedKeys.insert(key)
            updateDisplayHostStatus()
        }
        return value != 0
    }

    /// With no selected button or changed slider, these menu callbacks
    /// still query right click and Escape during the left-click cycle.
    static func firstRoomKeyQuery(_ location: ScriptLocation) -> Bool {
        switch (location.sourceSHA256, location.lineNumber) {
        case (firstAlbumPage,154), (firstReplayPage,102), (firstMusicPage,282): return true
        default: return false
        }
    }

    /// Each of these pages handles right click and Escape together in k2.
    /// In particular, the music room stops a playing track on the first
    /// cancel and only leaves the room on the next one.
    package mutating func dispatchFirstMenuEscape() throws {
        guard usesFirstTitleWindow, phase == .waitingForEvent, stopCallbackFrameDepth == nil,
              let callback = researchStopCallbackLocation,
              callback.sourceSHA256 == playbackStatus.currentLocation?.sourceSHA256,
              [Self.firstConfigurationPage, Self.firstAlbumPage, Self.firstReplayPage,
               Self.firstMusicPage].contains(callback.sourceSHA256),
              stopCallback != nil, stopCallback == (try? program.label("@@!OnStopEvent")) else {
            throw ResourceError.rejected("first_menu_escape_outside_profile")
        }
        try dispatchStopCallback()
        pendingLoadEscape = true
    }

    package var firstDialogueFont: String? { Self.messageFontName(0, storage: storage) }

    /// Only the two AVG text objects in the first title use these combinations.
    /// Keep the script's fill and honor any live overrides of the font slot.
    package var firstSpeakerOutline: (handle: UInt64, argb: UInt32)? {
        firstTextOutline("nametext", slot: 1, style: 5)
    }

    package var firstDialogueOutline: (handle: UInt64, argb: UInt32)? {
        firstTextOutline("messagetext", slot: 0, style: 13)
    }

    // Some AVG calls wait inside MessageText. Save the named object just
    // like a scoped image, never the transient handle or an arbitrary message.
    static func isFirstDialogueScope(_ handle: UInt64, in storage: ScriptStorage) -> Bool {
        storage.messages[handle] != nil &&
            storage.global[Data("messagetext".utf8)]?.elements == [.object(handle)]
    }

    private func firstTextOutline(_ name: String, slot: Int, style: Int32) -> (UInt64, UInt32)? {
        guard usesFirstTitleWindow,
              case .object(let id) = storage.global[Data(name.utf8)]?.first,
              storage.messages[id] != nil, let edge = firstFontEdge(slot:slot,style:style) else { return nil }
        return (id,edge)
    }

    package var firstSettingsEdge: UInt32? {
        guard usesFirstTitleWindow, playbackStatus.currentLocation?.sourceSHA256 == Self.firstConfigurationPage
        else { return nil }
        return firstFontEdge(slot:0,style:13)
    }

    private func firstFontEdge(slot: Int, style: Int32) -> UInt32? {
        func option(_ property: String) -> Int32? {
            let key = "Font[\(slot)]." + property
            if let value = storage.fontOverrides[key] { return value.integer }
            guard let text = try? storage.configuration?.value(for: key) else { return nil }
            return ScriptExpression.integerTextCache(text)
        }
        guard option("Style") == style, let rgb = option("StyleColor"), (0...0x00ff_ffff).contains(rgb) else {
            return nil
        }
        return 0xff00_0000 | UInt32(rgb)
    }

    /// The first dialog's [pc,%s] carries a literal phrase, unlike the
    /// numeric pc instruction. Project the active call's text on its own
    /// surface without changing numeric text handling or the saved VM.
    package var firstDisplayMessages: [MessageTextLayer] {
        if usesFirstTitleWindow, playbackStatus.currentLocation?.sourceSHA256 == Self.firstConfigurationPage {
            return storage.messages.keys.sorted().compactMap { handle in
                guard var message = storage.messages[handle] else { return nil }
                // Layout.s queues this sample without the explicit mc used by
                // the font preview. Project it on a copy, never drain the VM.
                if message.background?.sourceSHA256 == Self.firstConfigurationOpacityPreview {
                    if message.committedOutput.isEmpty { message.committedOutput = message.pendingOutput }
                    // Its initial [n,10] moves the pen by ten pixels, not a
                    // line of Core Text. The host uses the authored offset.
                    message.committedOutput.removeAll { $0 == .directive(name:"n", operands:[10]) }
                }
                return projectedMessageTextLayer(handle:handle,message:message)
            }
        }
        guard usesFirstTitleWindow,
              let frame = storage.frames.reversed().first(where: { frame in
                  guard let label = frame.entryLabel.map(asciiLower) else { return false }
                  return ["@@!dialogshowanswer", "@@!dialogshowmessage", "@@!dialogkeepmessageenable"].contains(label)
              }),
              let prompt = frame.stringParameters?.first, !prompt.isEmpty, prompt.utf8.count <= 8192
        else { return messageTextLayers }
        return storage.messages.keys.sorted().compactMap { handle in
            guard var message = storage.messages[handle] else { return nil }
            if message.background?.sourceSHA256 == Self.firstDialogSurface {
                message.committedOutput = message.committedOutput.map { $0 == .text("_") ? .text(prompt) : $0 }
            }
            return projectedMessageTextLayer(handle: handle, message: message)
        }
    }

    package static let firstDialogSurface = "2c306a6587b2c1c198ee4c9d3f7617dd53607556e0da544bef527cda66ee0ff5"

    /// Expose only the live script's navigation bindings and enabled tab stops.
    /// The player intersects these with its current visible hit regions.
    package struct FirstMenuKeys: Sendable {
        package let order: [UInt64: Int32]
        package let movement: [Int32: Int]
    }

    package var firstMenuKeys: FirstMenuKeys? {
        guard usesFirstTitleWindow, phase == .waitingForEvent, stopCallbackFrameDepth == nil,
              !isDialogueWindowHidden, storage.systemKeyEnabled != false else { return nil }
        var movement: [Int32: Int] = [:]
        for key: Int32 in 0x25...0x28 {
            guard let binding = storage.systemKeyBindings[key] else { continue }
            switch asciiLower(binding.name) {
            case "selecttabnext": movement[key] = 1
            case "selecttabprev": movement[key] = -1
            case "selecttab100next": movement[key] = 100
            case "selecttab100prev": movement[key] = -100
            default: break
            }
        }
        guard !movement.isEmpty else { return nil }
        let order = storage.buttonTabOrder.filter {
            storage.enabledButtons.contains($0.key) && storage.buttonIsKnownUnlocked($0.key)
        }
        return order.isEmpty ? nil : FirstMenuKeys(order: order, movement: movement)
    }

    package mutating func chooseFirstDialogueFont(_ name: String?) throws {
        guard usesFirstTitleWindow, phase == .waitingForEvent,
              playbackStatus.currentLocation?.sourceSHA256 == Self.firstConfigurationPage,
              stopCallbackButtons.values.contains(where: { $0.array == "font_configbutton" && $0.index == 0 })
        else { throw ResourceError.rejected("first_font_menu_not_active") }
        if let name {
            guard (1...240).contains(name.utf8.count), !name.contains(where: { $0.isNewline || $0 == "\0" })
            else { throw ResourceError.rejected("first_invalid_font_name") }
            storage.fontOverrides["Font[0].Name"] = .string(name)
        } else {
            storage.fontOverrides.removeValue(forKey: "Font[0].Name")
        }
    }

    static let firstLogLayout = "94194b4098f29f55ea10745c9fa831e26e3003dbd9fcbc1fd24460dbfc265c22"
    package static let firstLogScript = "5c30a965200d9be73cf499fd79e210e3c21382413b3731642ddb88d624bc75d6"
    package static let firstLogTrack = "73ac52d7234986200436c35c4bdec151b82ca9c9458c5f35db3d607a72aa1227"
    static let firstLogKnob = "c64cf403e65ad428b56b8414b91eec36972683bc9b9cbd909f4937d70d1ce348"

    package static let firstConfigurationFontPreview =
        "427c9c751aca19b3d1ff8cf3094b906fc2ac08518dd93b5db46b805a964cbbbc"
    package static let firstConfigurationOpacityPreview =
        "13d6339cce23637a3ede2a590102125a0ed53de6022b6ab495451d5468d771a9"

    var windowAutoIndex: Int32 { usesFirstTitleWindow ? 1 : 2 }
    var windowSkipIndex: Int32 { usesFirstTitleWindow ? 2 : 3 }
    var windowLoadIndex: Int32 { usesFirstTitleWindow ? 3 : 5 }
    var windowConfigurationIndex: Int32 { usesFirstTitleWindow ? 0 : 8 }
    var windowCallbackModule: String {
        usesFirstTitleWindow ? "library/avg/avgsystem_custom.s" : "avg/avgsystem_custom.s"
    }

    /// The first title enables the background and petal objects without
    /// issuing a placement command. Only supply the origin for those assets
    /// in the presentation copy. Save and replay state must not change.
    package var firstTitleDisplayLayers: [StaticImageLayer] {
        var presentation = self
        for (id, image) in storage.images where image.isDrawable && image.placement == nil {
            guard let source = image.resource else { continue }
            switch source.sourceSHA256 {
            case "d5db74a6f5fdbc0915e07159886373c55cff1e1a562748425c991bf8fbdf74c3",
                 "8816cf7e089371f20b6d7fb93d276d060d038009f1428f4c1d952c951622a5a2",
                 "66f34f1ab097713c8c5a7502690da4e35048d7c387260cdcec55650ba3f7573c":
                presentation.storage.images[id]?.placement = [0, 0, 0]
            default: continue
            }
        }
        return presentation.staticImageLayers
    }
}
