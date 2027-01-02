#if DEBUG
import Foundation
import MangekyouCore
import MangekyouMedia

/// Runs only with --pad-smoke, in an isolated save/config directory. Resolve
/// the same touch targets as the view rather than invoking a save helper.
extension FirstPadSession {
    func checkMenus() async {
        guard PadDiagnostics.enabled else { return }
        do {
            try await ready(.title)
            if CommandLine.arguments.contains("--pad-menu-skip") {
                try await tap("game.start", .story)
                let start = lineChanges
                activate(.skip)
                let expiry = ContinuousClock.now.advanced(by: .seconds(20))
                while lineChanges - start < 65 {
                    guard ContinuousClock.now < expiry else { throw ResourceError.rejected("skip_timeout") }
                    try await Task.sleep(for: .milliseconds(4))
                }
                emptyTap()
                try await ready(.story)
                try await Task.sleep(for: .seconds(4))
                showLog()
                try await ready(.log)
                scrollLog(older: true)
                try await ready(.log)
                scrollLog(older: false)
                try await ready(.log)
                try await tap("game.back", .story)
                let before = frame?.messages.map { $0.layer.text }
                try await writeSlot(11)
                try await openSlot(11)
                guard frame?.messages.map({ $0.layer.text }) == before else { throw ResourceError.rejected("skip_load_wrong_line") }
                emptyTap()
                try await ready(.story)
                guard frame?.messages.map({ $0.layer.text }) != before else { throw ResourceError.rejected("skip_load_stuck") }
                PadDiagnostics.event("skipSavePassed")
                return
            }
            if CommandLine.arguments.contains("--pad-load-check") {
                try await openSlot(9)
                if CommandLine.arguments.contains("--pad-reading-check") { try await testReading() }
                return
            }
            if CommandLine.arguments.contains("--pad-save-check") {
                try await tap("game.start", .story)
                try await writeSlot(9)
                return
            }
            try await checkFiles()
            try await checkOptions()
            try await checkExtras()
            try await tap("game.exit", .prompt, confirm: true)
            try await tap("dialog.no", .title)
            try await tap("game.start", .story)
            try await checkStory()
            PadDiagnostics.event("menuCheckPassed")
        } catch is CancellationError {} catch {
            print("pad_menu_issue=\(String(describing: error).prefix(110))")
            PadDiagnostics.event("menuCheckFailed")
        }
    }

    private func ready(_ page: PadPage, confirm: Bool = false) async throws {
        let expiry = ContinuousClock.now.advanced(by: .seconds(25))
        repeat {
            try await Task.sleep(for: .milliseconds(30))
            if error != nil { throw ResourceError.rejected("menu_player_error") }
            guard inputReady, let frame else { continue }
            guard frame.page == page, frame.confirmation == confirm else {
                throw ResourceError.rejected("menu_expected_\(page.rawValue)_\(confirm)_got_\(frame.page.rawValue)_\(frame.confirmation)")
            }
            guard frame.failures.isEmpty else { throw ResourceError.rejected("menu_incomplete_\(page.rawValue)") }
            if confirm && (Set(frame.actions.map(\.identifier)) != ["dialog.yes", "dialog.no"] || !frame.sliders.isEmpty) {
                throw ResourceError.rejected("menu_not_modal")
            }
            return
        } while ContinuousClock.now < expiry
        throw ResourceError.rejected("menu_timeout_\(page.rawValue)")
    }

    private func control(_ prefix: String) throws -> FirstPadFrame.Control {
        guard let c = frame?.actions.first(where: { $0.identifier == prefix || $0.identifier.hasPrefix(prefix + ".") }),
              overlay == nil, !hidden else { throw ResourceError.rejected("menu_unavailable_" + prefix) }
        let targets = PadTargets(frame: frame, dialog: nil, hidden: hidden, upper: upper, scale: 0.86)
        guard targets.hit(CGPoint(x: c.frame.midX, y: c.frame.midY))?.id == c.id else {
            throw ResourceError.rejected("menu_wrong_hit_" + prefix)
        }
        return c
    }

    private func tap(_ prefix: String, _ page: PadPage, confirm: Bool = false) async throws {
        let button = try control(prefix)
        PadDiagnostics.event("press_" + button.identifier)
        perform(button, at: CGPoint(x: button.frame.midX, y: button.frame.midY))
        try await ready(page, confirm: confirm)
    }

    private func pageOfSlot(_ number: Int, in page: PadPage) async throws {
        let tab = (number - 1) / 8 + 1
        if frame?.slotPage != tab { try await tap("page.\(tab)", page) }
        guard frame?.slotPage == tab else { throw ResourceError.rejected("menu_wrong_page") }
    }

    private func checkFiles() async throws {
        try await tap("game.resume", .load)
        for index in 1...15 { _ = try control("page.\(index)") }
        try await pageOfSlot(120, in: .load)
        try await pageOfSlot(1, in: .load)
        try await tap("game.back", .title)
        PadDiagnostics.event("filePagesPassed")
    }

    private func checkOptions() async throws {
        try await tap("game.settings", .config)
        guard frame?.sliders.count == 9, frame?.controls.count == 17 else { throw ResourceError.rejected("config_controls") }
        for name in ["mastervolume", "bgmvolume", "windowalpha"] {
            guard let slider = frame?.sliders.first(where: { frame?.sliderNames[$0.handle] == name }) else {
                throw ResourceError.rejected("config_bar_" + name)
            }
            let changed: Int32 = slider.value == 0 ? 10 : 0
            for value in [changed, slider.value] {
                guard let bar = frame?.sliders.first(where: { $0.handle == slider.handle }) else {
                    throw ResourceError.rejected("config_changed_handle")
                }
                commitSlider(bar, value: value)
                try await ready(.config)
                guard frame?.sliders.first(where: { $0.handle == slider.handle })?.value == value else {
                    throw ResourceError.rejected("config_value_" + name)
                }
                if name == "bgmvolume" || name == "mastervolume" {
                    guard let gain = mixer.activeGameGain, (gain == 0) == (value == 0) else {
                        throw ResourceError.rejected("config_gain_" + name)
                    }
                    PadDiagnostics.event("gain_" + name, ["value": Int(value), "node": Int(256 * gain)])
                }
            }
        }
        try await tap("config.init", .config, confirm: true)
        try await tap("dialog.no", .config)
        for name in ["font", "systeminfo"] {
            try await tap("config." + name, .config)
            guard overlay != nil else { throw ResourceError.rejected("config_host_" + name) }
            if name == "font" { cycleFont(1) }
            hostAnswer(false)
        }
        try await tap("game.back", .title)
        PadDiagnostics.event("settingsPassed")
    }

    private func checkExtras() async throws {
        try await tap("game.album", .extras)
        try await tap("game.back", .title)
        for page in [PadPage.album, .replay, .music] {
            try await tap("game.album", .extras)
            try await tap("extras." + page.rawValue, page)
            if page == .music {
                guard frame?.sliders.count == 2 else { throw ResourceError.rejected("music_sliders") }
                try await tap("music.sound.0", .music)
                if let seek = frame?.sliders.first(where: { frame?.sliderNames[$0.handle] == "seek" && !$0.locked }) {
                    commitSlider(seek, value: seek.maximum / 8)
                    try await ready(.music)
                } else { throw ResourceError.rejected("music_locked_seek") }
                try await tap("music.loop", .music)
                try await tap("music.next", .music)
                try await tap("music.prev", .music)
                try await tap("music.playpause", .music)
                try await Task.sleep(for: .milliseconds(600))
                try await ready(.music)
                try await tap("music.playpause", .music)
            }
            try await tap("game.back", .title)
        }
        PadDiagnostics.event("extrasPassed")
    }

    private func writeSlot(_ number: Int) async throws {
        try await tap("game.save", .save)
        try await pageOfSlot(number, in: .save)
        let replacing = frame?.actions.contains { $0.identifier == "delete.\(number)" } == true
        try await tap("slot.\(number)", .save, confirm: replacing)
        if replacing { try await tap("dialog.yes", .save) }
        _ = try control("delete.\(number)")
        try await tap("game.back", .story)
        guard let runtime = checkRuntime, let size = try await runtime.checkedSlot(number) else {
            throw ResourceError.rejected("save_receipt")
        }
        PadDiagnostics.event("saveThumbnail", ["width": Int(size.width), "height": Int(size.height)])
    }

    private func openSlot(_ number: Int) async throws {
        try await tap("game.resume", .load)
        try await pageOfSlot(number, in: .load)
        let messages = frame?.messages.map { $0.layer.text } ?? []
        try await tap("slot.\(number)", .load, confirm: true)
        let dialog = frame?.messages.map { $0.layer.text } ?? []
        guard !messages.isEmpty, messages.allSatisfy(dialog.contains) else {
            throw ResourceError.rejected("load_changed_background")
        }
        try await tap("dialog.no", .load)
        try await tap("slot.\(number)", .load, confirm: true)
        try await tap("dialog.yes", .story)
        guard frame?.messages.isEmpty == false else { throw ResourceError.rejected("load_empty") }
        PadDiagnostics.event("slotCheckPassed")
    }

    private func checkStory() async throws {
        for _ in 0..<8 {
            emptyTap()
            try await ready(.story)
        }
        let line = frame?.messages.map { $0.layer.text }
        try await writeSlot(9)
        try await writeSlot(10)
        try await tap("game.resume", .load)
        try await pageOfSlot(10, in: .load)
        try await tap("delete.10", .load, confirm: true)
        try await tap("dialog.no", .load)
        try await tap("delete.10", .load, confirm: true)
        try await tap("dialog.yes", .load)
        guard frame?.actions.contains(where: { $0.identifier == "delete.10" }) == false else {
            throw ResourceError.rejected("delete_visible")
        }
        try await tap("game.back", .story)
        guard let runtime = checkRuntime, try await runtime.checkedSlot(10) == nil,
              try await runtime.checkedSlot(9) != nil else { throw ResourceError.rejected("delete_receipt") }
        PadDiagnostics.event("deletePassed")
        try await tap("game.settings", .config)
        try await tap("game.back", .story)
        showLog()
        try await ready(.log)
        scrollLog(older: true)
        try await ready(.log)
        try await tap("game.back", .story)
        guard frame?.messages.map({ $0.layer.text }) == line else { throw ResourceError.rejected("log_return") }
        PadDiagnostics.event("historyPassed")
        emptyTap()
        try await ready(.story)
        try await openSlot(9)
        guard frame?.messages.map({ $0.layer.text }) == line else { throw ResourceError.rejected("load_wrong_line") }
        toggleUpper()
        try await tap("upper.reset", .prompt, confirm: true)
        try await tap("dialog.no", .story)
        toggleUpper()
        try await tap("upper.reset", .prompt, confirm: true)
        try await tap("dialog.yes", .title)
        PadDiagnostics.event("titleResetPassed")
    }
}

extension FirstPadRuntime {
    func checkedSlot(_ number: Int) throws -> CGSize? {
        guard PadDiagnostics.enabled else { throw ResourceError.rejected("diagnostics_disabled") }
        let name = "SaveData\(number - 1).svd"
        guard try bank.entries().contains(where: { $0.name.lowercased() == name.lowercased() }) else {
            guard vm.registeredSaveSlotSHA256(named: name) == nil else { throw ResourceError.rejected("delete_stale") }
            return nil
        }
        let data = try bank.read(name, limit: SaveEnvelope.maxFileBytes)
        guard vm.registeredSaveSlotSHA256(named: name) == data.sha256Hex,
              let slot = try SaveEnvelope(data).slot, slot.thumbnail.length > 0 else {
            throw ResourceError.rejected("slot_receipt")
        }
        let photo = slot.thumbnail
        let image = try ResourceImage.decode(data.subdata(in: photo.offset..<(photo.offset + photo.length))).image
        return CGSize(width: image.width, height: image.height)
    }
}
#endif
