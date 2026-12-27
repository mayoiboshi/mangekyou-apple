import Foundation
import MangekyouCore

/// A display projection only. The interpreter owns the pending text and
/// commits it once, even if the player taps to show the entire line early.
struct FifthTextPresentation: Sendable {
    typealias Message = ScriptMachine.MessageTextLayer
    let queued: [Message]
    let existing: [UInt64: Int]
    let interval: Int32
    let duration: Int32
    let canComplete: Bool

    init?(machine: ScriptMachine) throws {
        guard !machine.liveDialogueSkipIsActive, machine.phase == .waitingForEvent,
              let pending = try machine.pendingStoryRealtimeDialoguePresentation(),
              !pending.messages.isEmpty, pending.messages.count <= 16,
              (1...100).contains(pending.millisecondsPerStep) else { return nil }
        let previous = Dictionary(uniqueKeysWithValues: machine.messageTextLayers
            .filter(\.isVisible).map { ($0.id, $0.text) })
        var alreadyShown: [UInt64: Int] = [:]
        var count = 0
        for message in pending.messages {
            let text = previous[message.id] ?? ""
            let prefix = message.text.hasPrefix(text) ? text.count : 0
            alreadyShown[message.id] = prefix
            count += message.text.count - prefix
        }
        let length = Int64(count) * Int64(pending.millisecondsPerStep)
        guard (1...120_000).contains(length) else { return nil }
        queued = pending.messages
        existing = alreadyShown
        interval = pending.millisecondsPerStep
        duration = Int32(length)
        canComplete = pending.canCompleteWithTap
    }

    func display(over committed: [Message], elapsed: Int32) -> [Message] {
        var remaining = max(0, Int(elapsed / interval))
        var result = committed.filter { existing[$0.id] == nil }
        for message in queued {
            let prefix = existing[message.id] ?? 0
            let addition = min(remaining, message.text.count - prefix)
            remaining -= addition
            if message.isVisible && prefix + addition > 0 {
                result.append(message.prefixingCharacters(prefix + addition))
            }
        }
        return result
    }
}
