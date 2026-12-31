import Foundation
import CoreGraphics
import MangekyouCore

/// A fresh test profile chooses Skip All in the game's settings. Clicks are
/// allowed only while the script hides the Skip button. Each branch requires
/// explicit input and can only start a new skip from an available button.
struct ThirdSkipRun {
    var configured = false
    private var pendingBranch = false
    private var starts = 0
    private var clocks = 0
    private var clicks = 0
    private var inputs = 0
    private var lastStep: Int?

    private func record(_ event: String, _ frame: PlayerState, text: String?, more: String = "") {
        let digest = text.map { Data($0.utf8).sha256Hex } ?? "-"
        let row = "third_skip=\(event) steps=\(frame.status.steps) last=\(digest) active=\(frame.dialogueFastForwardActive) \(more)\n"
        FileHandle.standardError.write(Data(row.utf8))
    }

    mutating func advance(_ frame: PlayerState, button: PlayerSession.Input?, last: String?) throws -> PlayerSession.Input {
        inputs += 1
        guard configured, inputs <= 16_000, lastStep != frame.status.steps,
              !frame.dialogueSkipReadOnly, !frame.waitingForChoice, !frame.canStartFromTitle else {
            throw ResourceError.rejected("third_skip_run_state")
        }
        lastStep = frame.status.steps
        if pendingBranch {
            guard !frame.dialogueFastForwardActive, !frame.messages.isEmpty else {
                throw ResourceError.rejected("third_skip_run_branch_not_stopped")
            }
            record("branch", frame, text: last)
            pendingBranch = false
        }
        if frame.dialogueFastForwardActive {
            clocks += 1
            record("clock", frame, text: last)
            return .dialogueClock(50)
        }
        if let button {
            guard case .scriptButtonClick(_, _, "sysbutton", 3) = button else {
                throw ResourceError.rejected("third_skip_run_wrong_target")
            }
            starts += 1
            record("press", frame, text: last)
            return button
        }
        guard !frame.messages.isEmpty, clicks < 128 else {
            throw ResourceError.rejected("third_skip_run_button_missing")
        }
        clicks += 1
        record("hidden", frame, text: last)
        return .canvasClick(x: 640, y: 640, titleButton: nil)
    }

    mutating func atChoice(_ frame: PlayerState, index: Int, last: String?) throws {
        guard !pendingBranch, !frame.dialogueFastForwardActive else {
            throw ResourceError.rejected("third_skip_run_choice_active")
        }
        record("choice", frame, text: last, more: "index=\(index)")
        pendingBranch = true
    }

    func finish(frame: PlayerState, choices: Int) throws {
        guard configured, !frame.dialogueFastForwardActive, starts > 0, clocks > 0,
              choices == ThirdDesktop.journeyChoices.count else {
            throw ResourceError.rejected("third_skip_run_incomplete")
        }
        record("title", frame, text: nil, more: "starts=\(starts) pulses=\(clocks) hidden=\(clicks)")
    }
}

extension PlayerWindow {
    func configureThirdSkip(_ frame: PlayerState, session: PlayerSession) async throws {
        thirdCheckFinishing = true
        defer { thirdCheckFinishing = false }
        guard !skipRun.configured, let target = frame.stopCallbackButtons.first(where: {
            $0.value.array == "textskipbutton" && $0.value.index == 0
        }), let button = frame.layers.first(where: { $0.id == target.key && $0.opacity > 0 }),
           CGRect(x: 0, y: 0, width: 1280, height: 720).contains(button.hitArea) else {
            throw ResourceError.rejected("third_skip_setting_unavailable")
        }
        try await drive(session, input: .scriptButtonClick(x: Int32(button.bounds.midX), y: Int32(button.bounds.midY),
                                                          array: target.value.array, index: target.value.index))
        let back = CGPoint(x: 1210, y: 695)
        guard let current = state, let layer = current.layers.last(where: {
            current.stopCallbackButtons[$0.id] != nil && $0.containsInteractivePoint(back)
        }), let entry = current.stopCallbackButtons[layer.id] else {
            throw ResourceError.rejected("third_skip_settings_back")
        }
        try await drive(session, input: .scriptButtonClick(x: Int32(layer.bounds.midX), y: Int32(layer.bounds.midY),
                                                          array: entry.array, index: entry.index))
        guard let title = state, !title.isSystemLoadFrame, title.canStartFromTitle, !title.dialogueSkipReadOnly else {
            throw ResourceError.rejected("third_skip_setting_not_applied")
        }
        skipRun.configured = true
        FileHandle.standardError.write(Data("third_skip_setting=all selected=0 returned=true\n".utf8))
    }
}
