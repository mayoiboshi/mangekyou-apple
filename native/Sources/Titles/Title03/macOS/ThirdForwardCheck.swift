import Foundation
import MangekyouCore

/// Exercise the same script button and clock that the window uses. After
/// activation no dialogue click or choice is supplied to advance the script.
struct ThirdForwardCheck {
    enum Action {
        case run(PlayerSession.Input)
        case release
        case finish
    }

    private var callbacks = 0
    private var pressed = false
    private var released: Int?
    private var resumed = false
    private var awaitingBranch = false
    private var pulses = 0

    mutating func observe(_ frame: PlayerState, button: PlayerSession.Input?,
                          history: [ScriptMachine.DialogueHistoryLine]) throws -> Action {
        callbacks += 1
        guard callbacks <= 12_000, !frame.canStartFromTitle, !frame.isSystemLoadFrame else {
            throw ResourceError.rejected("third_forward_unexpected_state")
        }
        let size = history.count
        let key = history.last.map { Data($0.text.utf8).sha256Hex } ?? "-"
        func emit(_ event: String, _ fields: String = "") {
            let log = "third_forward=\(event) history=\(size) last=\(key) active=\(frame.dialogueFastForwardActive) readOnly=\(frame.dialogueSkipReadOnly) \(fields)\n"
            FileHandle.standardError.write(Data(log.utf8))
        }
        if !pressed {
            guard !frame.waitingForChoice, size <= 16, !frame.dialogueFastForwardActive else {
                throw ResourceError.rejected("third_forward_missing_button")
            }
            if size < 2 || button == nil {
                emit("before")
                return .run(.canvasClick(x: 640, y: 640, titleButton: nil))
            }
            guard let button, case .scriptButtonClick(_, _, "sysbutton", 3) = button else {
                throw ResourceError.rejected("third_forward_wrong_control")
            }
            pressed = true
            emit("press")
            return .run(button)
        }
        if released == nil {
            guard frame.dialogueFastForwardActive else {
                emit("notStarted")
                throw ResourceError.rejected("third_forward_not_active")
            }
            released = size
            emit("release")
            return .release
        }
        if !resumed {
            guard !frame.dialogueFastForwardActive, size == released, let button else {
                emit("notStopped")
                throw ResourceError.rejected("third_forward_not_stopped")
            }
            resumed = true
            emit("resume")
            return .run(button)
        }
        if awaitingBranch {
            guard !frame.waitingForChoice, !frame.dialogueFastForwardActive, !frame.messages.isEmpty else {
                throw ResourceError.rejected("third_forward_continued_past_choice")
            }
            emit("branch")
            return .finish
        }
        if frame.waitingForChoice {
            emit("choice", "options=\(frame.choices.count) pulses=\(pulses)")
            guard !frame.dialogueFastForwardActive, button == nil, frame.choices.count >= 2,
                  frame.visibleChoiceButtons.count == frame.choices.count, frame.choices.contains(0) else {
                throw ResourceError.rejected("third_forward_crossed_choice")
            }
            awaitingBranch = true
            return .run(.choice(0))
        }
        if frame.dialogueFastForwardActive {
            pulses += 1
            if pulses == 1 { emit("clock") }
            return .run(.dialogueClock(50))
        }
        emit("boundary", "selectable=\(button != nil) pulses=\(pulses)")
        guard frame.dialogueSkipReadOnly, button == nil, !frame.messages.isEmpty, size > (released ?? 0) else {
            throw ResourceError.rejected("third_forward_not_unread")
        }
        return .finish
    }
}
