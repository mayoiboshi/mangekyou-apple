import AppKit
import AVFoundation
import Foundation
import MangekyouCore
import MangekyouMedia

/// Per-window state for the isolated --verify-title02 launcher. Normal
/// sessions do not allocate this driver and never submit scripted input.
@MainActor
final class SecondWindowChecks {
    enum Step {
        case pass, wait, finish, forward(Bool)
        case start(PlayerSession.Input), input(PlayerSession.Input)
    }

    struct Music {
        let playing: Int
        let gain: Float
        let bus: Float
        let streams: String
        let seconds: Double
    }

    private let mode = SecondLocalLaunch.checkMode
    private var storyClicks = 0
    private var voiceRemaining: Double = 0
    private var routeIndex = 0
    private var interruptObserved = false
    private var galleryStep = 0
    private var autoTest = 0
    private var autoBodies = [String]()
    private var autoStart: Double = 0
    private var voiceAutoLine = 0
    private var letterboxFrames = 0

    private enum CommandPhase {
        case title, entering, automatic(Int), stopping(Int)
    }
    private var commandPhase = CommandPhase.title

    /// Inject at the same instant that a menu action can race the timer.
    /// Both requests go through the actual window handlers and finishWork.
    func duringTimer(_ input: PlayerSession.Input, frame: PlayerState, start: () -> Void, stop: () -> Void) {
        guard mode == "commands" else { return }
        switch (commandPhase, input) {
        case (.title, .timerTick) where frame.allowsSecondTitleAction:
            commandPhase = .entering
            start()
        case (.automatic(let count), .dialogueClock) where frame.canStopSecondAuto:
            commandPhase = .stopping(count)
            stop()
        default: break
        }
    }

    private func commands(_ frame: PlayerState, session: PlayerSession) async throws -> Step {
        guard frame.secondCanAdvance else { return .pass }
        let count = await session.historyForReader().count
        switch commandPhase {
        case .entering:
            guard count > 0, frame.secondAutoAvailable, !frame.dialogueAutoActive else {
                throw ResourceError.rejected("second_input_start_failed")
            }
            commandPhase = .automatic(count)
            return .input(.secondAuto)
        case .automatic(let original):
            guard count == original, frame.dialogueAutoActive else {
                throw ResourceError.rejected("second_input_auto_start_failed")
            }
            return .wait
        case .stopping(let original):
            guard count == original else { throw ResourceError.rejected("second_input_advanced_on_stop") }
            if frame.dialogueAutoActive { return .wait }
            let line = "second_timer_controls before=\(original) after=\(count) active=0"
            FileHandle.standardError.write(Data((line + "\n").utf8))
            return .finish
        case .title:
            throw ResourceError.rejected("second_input_start_missing")
        }
    }

    func advance(
        _ next: PlayerState, session: PlayerSession, started: Bool,
        slot: URL?, capture: () throws -> Data, steps: () -> Int?,
        speech: (String) async throws -> Double,
        music: () async throws -> Music,
        streams: () async throws -> Int
    ) async throws -> Step {
        guard next.second else { throw ResourceError.rejected("second_check_wrong_profile") }
        if mode == "commands" { return try await commands(next, session: session) }
        if let section = SecondLocalLaunch.galleryMode, next.status.phase == .waitingForEvent,
            !next.isSystemLoadFrame
        {
            return try await gallery(
                next, section: section, slot: slot, capture: capture,
                session: session, music: music)
        }
        if next.canStartFromTitle, !started {
            if mode.hasPrefix("cold-") {
                let flags = await session.secondFlags()
                FileHandle.standardError.write(
                    Data("second_cold flags=\(flags.map(String.init).joined(separator:","))\n".utf8))
            }
            if mode == "option" {
                guard let id = next.titleButtonLabels.first(where: { $0.value == "设置" })?.key,
                    let index = next.titleButtons[id], let button = next.layers.first(where: { $0.id == id })
                else {
                    throw ResourceError.rejected("second_config_button_unavailable")
                }
                return .start(
                    .canvasClick(x: Int32(button.bounds.midX), y: Int32(button.bounds.midY), titleButton: index))
            }
        }
        guard started else { return .pass }
        if mode == "first-choice" {
            if next.waitingForChoice {
                let hashes = try verifyChoices(next)
                guard next.unavailableLayers.isEmpty, next.choicesOnCanvas else {
                    throw ResourceError.rejected("second_first_choice_layers")
                }
                let line = "second_options count=\(hashes.count) labels=\(hashes.joined(separator:",")) selected=0"
                FileHandle.standardError.write(Data((line + "\n").utf8))
                return .finish
            }
            if next.secondCanAdvance { return .forward(false) }
        }
        if let plan = SecondLocalLaunch.fastChoices {
            return try await route(next, plan: plan, session: session)
        }
        if mode == "story", next.status.phase == .waitingForEvent, !next.isSystemLoadFrame,
            !next.waitingForChoice, next.windowSaveButton != nil, !next.messages.isEmpty
        {
            return try await story(next, session: session)
        }
        guard next.secondCanAdvance else { return .pass }
        switch mode {
        case "letterbox":
            if !interruptObserved {
                interruptObserved = true
                return .forward(false)
            }
            if letterboxFrames >= 2 {
                let line = "second_letterbox samples=\(letterboxFrames) clicks=\(storyClicks) top=0,101 bottom=520,200"
                FileHandle.standardError.write(Data((line + "\n").utf8))
                return .finish
            }
            guard storyClicks < 48 else { throw ResourceError.rejected("second_letterbox_not_presented") }
            storyClicks += 1
            return .input(.click)
        case "automatic": return try await automatic(next, session: session)
        case "voice-auto": return try await spokenLine(next, session: session, speech: speech)
        case "history": return try await history(next, session: session, steps: steps)
        case "interrupt", "read-only": return try await interrupt(next, session: session, streams: streams)
        default: return .pass
        }
    }

    private func story(_ next: PlayerState, session: PlayerSession) async throws -> Step {
        let visible = next.messageLayers.filter { $0.isVisible && $0.canvasBounds != nil }
        let history = await session.dialogueHistory()
        guard
            let text = history.last(where: { item in
                !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && visible.contains(where: { $0.text.contains(item.text) })
            })?.text
        else { throw ResourceError.rejected("second_story_body_not_visible") }
        let digest = Data(text.utf8).sha256Hex
        FileHandle.standardError.write(
            Data(
                "second_story input=\(storyClicks) step=\(next.status.steps) visible=\(visible.count) text=\(digest)\n"
                    .utf8))
        if storyClicks == 28 {
            return .finish
        }
        storyClicks += 1
        try await Task.sleep(for: .milliseconds(250))
        return .input(.click)
    }

    private func route(_ next: PlayerState, plan: [Int32], session: PlayerSession) async throws -> Step {
        if next.canStartFromTitle {
            let flags = await session.secondFlags()
            guard routeIndex == plan.count else { throw ResourceError.rejected("second_fast_premature_return") }
            let result =
                "second_route title=1 steps=\(next.status.steps) flags=\(flags.map(String.init).joined(separator:",")) choices=\(routeIndex)"
            FileHandle.standardError.write(Data((result + "\n").utf8))
            return .finish
        } else if next.waitingForChoice {
            guard routeIndex < plan.count, next.choices == [0, 1],
                next.choices.allSatisfy({ next.choiceText[$0]?.isEmpty == false })
            else {
                throw ResourceError.rejected("second_choice_binding")
            }
            let command = plan[routeIndex]
            let hashes = next.choices.map { Data((next.choiceText[$0] ?? "").utf8).sha256Hex }
            let triggers = next.layers.filter { next.choiceButtons[$0.id] != nil && $0.opacity > 0 }
            let receipt =
                "second_choice index=\(routeIndex) value=\(command) labels=\(hashes.joined(separator:",")) drawn=\(triggers.count) missing=\(next.unavailableLayers.count)"
            FileHandle.standardError.write(Data((receipt + "\n").utf8))
            routeIndex += 1
            return .input(.choice(command))
        } else if next.secondCanAdvance {
            return .forward(false)
        } else if let entry = next.textInput {
            return .input(.submitText(entry.initialText.isEmpty ? "検証" : entry.initialText, true))
        }
        return .pass
    }

    private func interrupt(_ next: PlayerState, session: PlayerSession, streams: () async throws -> Int) async throws
        -> Step
    {
        if !interruptObserved {
            interruptObserved = true
            return .forward(mode == "read-only")
        }
        let count = try await streams()
        let current = await session.dialogueHistory()
        guard let body = current.last?.text,
            next.messageLayers.contains(where: { $0.isVisible && $0.text.contains(body) })
        else {
            throw ResourceError.rejected("second_skip_transfer_visibility")
        }
        FileHandle.standardError.write(
            Data("second_interrupt position=\(current.count) streams=\(count) body=\(Data(body.utf8).sha256Hex)\n".utf8)
        )
        return .finish
    }

    private func automatic(_ next: PlayerState, session: PlayerSession) async throws -> Step {
        let entries = await session.dialogueHistory()
        guard let line = entries.last, !line.text.isEmpty,
            next.messageLayers.contains(where: { $0.isVisible && $0.text.contains(line.text) })
        else {
            throw ResourceError.rejected("second_auto_missing_text")
        }
        let h = Data(line.text.utf8).sha256Hex
        if autoBodies.last != h {
            autoBodies.append(h)
            FileHandle.standardError.write(
                Data("second_auto row=\(entries.count) text=\(h) enabled=\(next.dialogueAutoActive)\n".utf8))
        }
        if autoTest == 0 {
            guard next.secondAutoAvailable else { throw ResourceError.rejected("second_auto_missing_button") }
            autoTest = 1
            autoStart = ProcessInfo.processInfo.systemUptime
            return .input(.secondAuto)
        }
        if autoTest == 1 && next.dialogueAutoActive {
            if autoBodies.count < 4 { return .wait }
            autoTest = 2
            return .input(.secondAuto)
        }
        guard autoTest == 2, !next.dialogueAutoActive, autoBodies.count == 4 else {
            throw ResourceError.rejected("second_auto_not_stopped")
        }
        let dt = ProcessInfo.processInfo.systemUptime - autoStart
        FileHandle.standardError.write(Data("second_auto_stopped elapsed=\(dt) lines=\(entries.count)\n".utf8))
        return .finish
    }

    private func spokenLine(
        _ next: PlayerState, session: PlayerSession,
        speech: (String) async throws -> Double
    ) async throws -> Step {
        let entries = await session.historyForReader()
        guard let line = entries.last, entries.count <= 24 else {
            throw ResourceError.rejected("second_auto_voice_position")
        }
        if autoTest == 0 {
            if line.voice.isEmpty {
                return .input(.click)
            }
            guard next.secondAutoAvailable, await session.secondWaitsForSpeech() else {
                throw ResourceError.rejected("second_auto_voice_not_enabled")
            }
            voiceRemaining = try await speech(line.voice)
            voiceAutoLine = entries.count
            autoStart = ProcessInfo.processInfo.systemUptime
            autoTest = 1
            return .input(.secondAuto)
        }
        if autoTest == 1, next.dialogueAutoActive {
            if entries.count == voiceAutoLine { return .wait }
            let elapsed = ProcessInfo.processInfo.systemUptime - autoStart
            guard entries.count == voiceAutoLine + 1, voiceRemaining > 0,
                elapsed + 0.12 >= voiceRemaining
            else {
                throw ResourceError.rejected("second_auto_cut_off_voice")
            }
            FileHandle.standardError.write(
                Data("second_auto_voice row=\(voiceAutoLine) remaining=\(voiceRemaining) elapsed=\(elapsed)\n".utf8))
            autoTest = 2
            return .input(.click)
        }
        guard autoTest == 2, !next.dialogueAutoActive, entries.count == voiceAutoLine + 1 else {
            throw ResourceError.rejected("second_auto_cancel_advanced")
        }
        return .finish
    }

    private func history(_ next: PlayerState, session: PlayerSession, steps: () -> Int?) async throws -> Step {
        let entries = await session.historyForReader()
        if entries.count < 21 {
            return .input(.click)
        }
        guard entries.count == 21, let voiced = entries.first(where: { !$0.voice.isEmpty }),
            !voiced.speaker.isEmpty, SecondHistoryView.matches(voiced, query: voiced.speaker, voicedOnly: true),
            !SecondHistoryView.matches(entries[0], query: "", voicedOnly: true)
        else {
            throw ResourceError.rejected("second_history_binding")
        }
        let (bytes, gain) = try await session.secondHistoryAudio(voiced.voice)
        guard (0...1).contains(gain) else { throw ResourceError.rejected("second_history_mix") }
        let replay = try AVAudioPlayer(data: bytes)
        replay.volume = 0
        guard replay.play() else { throw ResourceError.rejected("second_history_play") }
        try await Task.sleep(for: .milliseconds(220))
        let played = replay.currentTime
        replay.stop()
        guard played > 0, steps() == next.status.steps else { throw ResourceError.rejected("second_history_seek") }
        FileHandle.standardError.write(
            Data(
                "second_history lines=\(entries.count) voices=\(entries.filter{ !$0.voice.isEmpty }.count) seconds=\(played) gain=\(gain) preserved=1\n"
                    .utf8))
        return .finish
    }

    nonisolated static func verifyReturnImages(_ layer: PlayerLayer, chinese: SecondLocalization?) throws {
        guard let chinese, let hover = layer.hoverImage else {
            throw ResourceError.rejected("second_config_return_hover")
        }
        func pixels(_ image: CGImage) throws -> Data {
            guard image.width == 128, image.height == 48, let data = image.dataProvider?.data else {
                throw ResourceError.rejected("second_config_return_dimensions")
            }
            return data as Data
        }
        for (state, rendered) in [("off", layer.image), ("on", hover)] {
            let file = "data7.pack/script/config/戻る_" + state + ".png"
            guard let expected = try chinese.picture(file: file, offset: 0, hash: ""),
                try pixels(rendered) == pixels(ResourceImage.decode(expected).image)
            else {
                throw ResourceError.rejected("second_config_return_mismatch_" + state)
            }
            FileHandle.standardError.write(
                Data("second_return_texture state=\(state) image=\(expected.sha256Hex)\n".utf8))
        }
    }

    private func verifyChoices(_ frame: PlayerState) throws -> [String] {
        let controls = frame.layers.filter { frame.choiceButtons[$0.id] != nil && $0.opacity > 0 }
        let hitCount = controls.filter { button in
            let center = CGPoint(x: button.bounds.midX, y: button.bounds.midY)
            return button.secondSelection && button.choiceTransition?.alpha == 255 && abs(center.x - 640) <= 1
                && button.containsInteractivePoint(center)
                && controls.filter { $0.containsInteractivePoint(center) }.count == 1
        }.count
        guard frame.waitingForChoice, frame.choices == [0, 1], controls.count == 2, hitCount == 2,
            frame.choices.allSatisfy({ frame.choiceText[$0]?.isEmpty == false })
        else {
            throw ResourceError.rejected("second_choice_missing")
        }
        return frame.choices.map { Data((frame.choiceText[$0] ?? "").utf8).sha256Hex }
    }

    private func gallery(
        _ next: PlayerState, section: String, slot: URL?, capture: () throws -> Data,
        session: PlayerSession, music: () async throws -> Music
    ) async throws -> Step {
        let target = galleryStep == 0 ? "相册" : section
        if galleryStep < 2 {
            guard let handle = next.titleButtonLabels.first(where: { $0.value == target })?.key,
                let index = next.titleButtons[handle],
                let control = next.layers.first(where: { $0.id == handle })
            else {
                throw ResourceError.rejected("second_gallery_target_unavailable_\(galleryStep)")
            }
            galleryStep += 1
            return .input(
                .canvasClick(x: Int32(control.bounds.midX), y: Int32(control.bounds.midY), titleButton: index))
        }
        if galleryStep == 2 {
            let targets = next.stopCallbackButtons.values.map { "\($0.array).\($0.index)" }.sorted()
            let page = next.status.currentLocation?.sourceFile ?? "-"
            let note =
                "second_gallery page=\(page) step=\(galleryStep) controls=\(targets.joined(separator:",")) missing=\(next.unavailableLayers.count) bars=\(next.soundmodeBarControls.count)"
            FileHandle.standardError.write(Data((note + "\n").utf8))
            guard let current = slot, let tag = CommandLine.arguments.last else {
                throw ResourceError.rejected("second_gallery_save_dir")
            }
            let folder = current.deletingLastPathComponent().appendingPathComponent(tag)
            let png = try capture()
            try png.write(to: folder.appendingPathComponent("gallery.png"), options: .withoutOverwriting)
        }
        let action = try await galleryAction(next, session: session, music: music)
        galleryStep += 1
        return action
    }

    private func galleryAction(
        _ frame: PlayerState, session: PlayerSession,
        music: () async throws -> Music
    ) async throws -> Step {
        let stage = galleryStep
        let source = frame.status.currentLocation?.sourceSHA256 ?? ""
        let title = frame.titleButtonLabels.first { $0.value == "返回" }
        let controls = frame.stopCallbackButtons
        func press(_ group: String, _ index: Int32) throws -> Step {
            guard let ref = controls.first(where: { $0.value.array == group && $0.value.index == index }),
                let picture = frame.layers.first(where: { $0.id == ref.key }), picture.opacity > 0,
                !picture.bounds.intersection(CGRect(x: 0, y: 0, width: 1280, height: 720)).isEmpty
            else {
                throw ResourceError.rejected("second_gallery_unavailable_\(group)_\(index)_\(stage)")
            }
            return .input(
                .scriptButtonClick(
                    x: Int32(picture.bounds.midX), y: Int32(picture.bounds.midY), array: group, index: index))
        }
        let marker =
            "second_gallery_action step=\(stage) source=\(source.prefix(9)) layers=\(frame.layers.count) missing=\(frame.unavailableLayers.count)"
        FileHandle.standardError.write(Data((marker + "\n").utf8))
        if let title, let index = frame.titleButtons[title.key],
            let back = frame.layers.first(where: { $0.id == title.key })
        {
            return .input(.canvasClick(x: Int32(back.bounds.midX), y: Int32(back.bounds.midY), titleButton: index))
        }
        if frame.canStartFromTitle {
            guard stage > 4 else { throw ResourceError.rejected("second_gallery_early_title") }
            return .finish
        }
        if mode == "cg-motion" {
            switch stage {
            case 2: guard source == SecondTitleProfile.albumSHA else { break }; return try press("pagebutton", 1)
            case 3: guard source == SecondTitleProfile.albumSHA else { break }; return try press("thumbutton", 5)
            case 4, 5, 6:
                guard frame.albumViewer else { break }
                let receipt = try await session.verifySecondAlbumMotion()
                FileHandle.standardError.write(Data("second_album_motion step=\(stage) \(receipt)\n".utf8))
                if stage == 4 { return try press("viewbutton", 1) }
                if stage == 5 { return try press("viewbutton", 3) }
                return .input(.albumViewerKey(0x1001b))
            case 7: guard frame.albumViewer else { break }; return .input(.albumViewerKey(0x1001b))
            case 8: guard source == SecondTitleProfile.albumSHA else { break }; return try press("button", 0)
            default: break
            }
        } else if mode == "cg" {
            switch stage {
            case 2:
                guard source == SecondTitleProfile.albumSHA else { break }
                return try press("thumbutton", 0)
            case 3: guard frame.albumViewer else { break }; return try press("viewbutton", 1)
            case 4: guard frame.albumViewer else { break }; return try press("viewbutton", 1)
            case 5: guard frame.albumViewer else { break }; return try press("viewbutton", 3)
            case 6: guard frame.albumViewer else { break }; return try press("viewbutton", 0)
            case 7: guard frame.albumViewer else { break }; return .input(.albumViewerKey(0x1001b))
            case 8: guard source == SecondTitleProfile.albumSHA else { break }; return try press("pagebutton", 1)
            case 9: guard source == SecondTitleProfile.albumSHA else { break }; return try press("pagebutton", 0)
            case 10: return try press("button", 0)
            default: break
            }
        } else if mode == "music" {
            guard source == SecondTitleProfile.musicSHA else {
                throw ResourceError.rejected("second_music_control_lost")
            }
            if stage >= 3 {
                try await Task.sleep(for: .milliseconds(300))
                let sample = try await music()
                let loopState = try await session.secondMusicLoopFlag()
                let event =
                    "second_music step=\(stage) playing=\(sample.playing) streams=\(sample.streams) position=\(sample.seconds) gain=\(sample.gain) bus=\(sample.bus) loop=\(loopState ? 1 : 0)"
                FileHandle.standardError.write(Data((event + "\n").utf8))
            }
            switch stage {
            case 2: return try press("soundbutton", 0)
            case 3: return try press("controlbutton", 2)
            case 4: return try press("controlbutton", 1)
            case 5: return try press("controlbutton", 1)
            case 6: return try press("controlbutton", 3)
            case 7, 8:
                let code = stage == 7 ? "@@!seek" : "@@!volume"
                guard let bar = frame.soundmodeBarControls.first(where: { $0.callbackName == code && !$0.locked })
                else {
                    throw ResourceError.rejected("second_music_slider_unavailable_\(stage)")
                }
                let value = bar.value == bar.maximum / 2 ? bar.maximum / 4 : bar.maximum / 2
                return .input(.scriptBarValueChange(handle: bar.handle, value: value))
            case 9: return try press("controlbutton", 0)
            case 10: return try press("button", 0)
            default: break
            }
        } else if mode == "memory" || mode == "memory-choice" {
            switch stage {
            case 2: guard source == SecondTitleProfile.memorySHA else { break }; return try press("pagebutton", 1)
            case 3: guard source == SecondTitleProfile.memorySHA else { break }; return try press("pagebutton", 0)
            case 4:
                guard source == SecondTitleProfile.memorySHA else { break };
                return try press("thumbutton", mode == "memory-choice" ? 5 : 0)
            case 5:
                guard frame.secondCanAdvance,
                    frame.messageLayers.contains(where: { $0.isVisible && $0.canvasBounds != nil })
                else {
                    throw ResourceError.rejected("second_memory_no_story")
                }
                return .forward(false)
            case 6 where mode == "memory-choice":
                let pair = try verifyChoices(frame)
                FileHandle.standardError.write(
                    Data(
                        "second_memory_choice value=1 centered=\(pair.count) labels=\(pair.joined(separator:",")) drawn=\(pair.count)\n"
                            .utf8))
                return .input(.choice(1))
            case 7 where mode == "memory-choice":
                guard frame.secondCanAdvance else { throw ResourceError.rejected("second_replay_did_not_resume") }
                return .forward(false)
            case 6, 8: guard source == SecondTitleProfile.memorySHA else { break }; return try press("button", 0)
            default: break
            }
        }
        throw ResourceError.rejected("second_gallery_unexpected_step_\(stage)")
    }

    private var observedFrames = Set<String>()
    func observe(
        _ frame: PlayerState, override: String?, slot: URL?, muted: Bool,
        capture: () throws -> Data
    ) {
        if mode == "letterbox", frame.layers.contains(where: { layer in
            guard layer.isSecondMotion, layer.opacity > 0, let draws = layer.fifthDraws, draws.count == 2,
                  draws.allSatisfy({ $0.alpha == 255 && $0.blend == 1 && $0.image.width == 1280 })
            else { return false }
            return draws[0].image.height == 101 && draws[0].rect == CGRect(x: 0, y: 0, width: 1280, height: 101)
                && draws[1].image.height == 200 && draws[1].rect == CGRect(x: 0, y: 520, width: 1280, height: 200)
        }) {
            letterboxFrames += 1
        }
        let label: String
        if let override {
            label = override
        } else if frame.isWaitingForLoadConfirmation {
            label = "confirm"
        } else if frame.status.steps == 0 && frame.status.phase == .waitingForEvent && !frame.isSystemLoadFrame {
            label = "restored"
        } else if frame.isSystemLoadFrame && frame.status.phase == .waitingForEvent {
            label = "menu"
        } else if frame.canStartFromTitle && frame.status.phase == .waitingForEvent {
            label = "title"
        } else if frame.status.phase == .waitingForEvent
            && frame.messageLayers.contains(where: { $0.isVisible && $0.canvasBounds != nil })
        {
            let active = frame.layers.contains { $0.id == frame.windowSaveButton && $0.opacity == 255 }
            label = active ? "ready" : "dialogue"
        } else {
            return
        }
        guard observedFrames.insert(label).inserted else { return }
        do {
            guard let slot, let mode = CommandLine.arguments.last, muted else {
                throw ResourceError.rejected("second_window_check_state")
            }
            let buttonRects = frame.layers.filter {
                frame.titleButtons[$0.id] != nil || frame.stopCallbackButtons[$0.id] != nil
                    || frame.loadConfirmationButtons[$0.id] != nil || $0.id == frame.windowSaveButton
                    || $0.id == frame.windowLoadButton
            }
            .map { "\($0.id)@\(Int($0.bounds.midX)),\(Int($0.bounds.midY))" }
            let visible = frame.messageLayers.filter { $0.isVisible && $0.canvasBounds != nil }
            if label == "confirm" {
                let prompts = visible.filter {
                    $0.backgroundResource?.sourceSHA256 == SecondTitleProfile.dialogSurfaceSHA
                }
                guard prompts.count == 1, prompts[0].text != "_", prompts[0].text.count > 1,
                    frame.loadConfirmationButtons.count == 2
                else { throw ResourceError.rejected("second_prompt_missing") }
            }
            let digest = Data(visible.map(\.text).joined(separator: "\n").utf8).sha256Hex
            let pixels = try capture()
            let url = slot.deletingLastPathComponent().appendingPathComponent(mode)
                .appendingPathComponent(label + ".png")
            try pixels.write(to: url, options: .withoutOverwriting)
            let record =
                "second_window=\(label) language=\(frame.secondChinese ? "zh-Hans" : "ja") muted=1 visible=\(NSApp.windows.contains { $0.isVisible }) classes=\(frame.layers.count) rejected=\(frame.unavailableLayers.count) controls=\(buttonRects.joined(separator: "/")) messages=\(visible.count) text=\(digest) frame=\(pixels.sha256Hex)"
            FileHandle.standardError.write(Data((record + "\n").utf8))
        } catch {
            FileHandle.standardError.write(Data("second_window_error=\(error)\n".utf8))
        }
    }

}

extension SecondLocalLaunch {
    static var galleryMode: String? {
        guard checking else { return nil }
        switch checkMode {
        case "cg", "cg-motion": return "CG 鉴赏"
        case "memory", "memory-choice": return "回想"
        case "music": return "音乐鉴赏"
        default: return nil
        }
    }

    static var fastChoices: [Int32]? {
        guard checking else { return nil }
        switch checkMode {
        case "route-a": return [0, 0, 0, 1]
        case "route-b": return [0, 0, 0, 0, 0, 0]
        case "route-c": return [0, 0, 0, 0, 1]
        case "route-d": return [0, 0, 0, 0, 0, 1]
        default: return nil
        }
    }
}
