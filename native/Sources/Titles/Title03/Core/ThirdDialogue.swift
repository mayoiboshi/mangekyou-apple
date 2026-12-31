import Foundation

/// Pending dialogue lives in the VM until every surface completes. A tap
/// reveals this stop only. It never doubles as the next dialogue input.
extension ScriptMachine {
    package func desktopMessageOpacity() throws -> UInt8 {
        let raw = try storage.configuration?.value(for: "MessageAlpha")
        let value = storage.configMessageOverrides["MessageAlpha"] ?? raw.flatMap(ScriptExpression.integerTextCache)
        guard let value, (0...255).contains(value) else { throw ResourceError.rejected("third_message_opacity") }
        return UInt8(value)
    }

    package struct DesktopDialogue: Sendable {
        fileprivate struct Track: Sendable {
            let layer: MessageTextLayer
            let existing: Int
            let deadlines: [Int32]
        }
        fileprivate let tracks: [Track]
        package let duration: Int32
        package let interval: Int32
        package let canComplete: Bool

        package func display(over committed: [MessageTextLayer], elapsed: Int32) -> [MessageTextLayer] {
            var result = committed.filter { old in !tracks.contains { $0.layer.id == old.id } }
            for item in tracks {
                let addition = item.deadlines.prefix(while: { $0 <= elapsed }).count
                let count = item.existing + addition
                if item.layer.isVisible && count > 0 {
                    result.append(item.layer.prefixingCharacters(count))
                }
            }
            return result
        }
    }

    package func desktopDialogue() throws -> DesktopDialogue? {
        guard nativeCommandProfile == .title03, !liveDialogueSkipIsActive,
              let batch = try pendingDialoguePresentation(), batch.millisecondsPerStep > 0 else { return nil }
        let current = Dictionary(uniqueKeysWithValues: messageTextLayers.map { ($0.id, $0.text) })
        let legacy = try legacyHeadlessMessageRevealTicks()
        var maxTicks: Int64 = 0
        var tracks: [DesktopDialogue.Track] = []
        for layer in batch.messages {
            guard let message = storage.messages[layer.id] else { continue }
            let previous = current[layer.id] ?? ""
            let existing = layer.text.hasPrefix(previous) ? previous.count : 0
            let count = layer.text.count - existing
            guard count >= 0, count <= 8192 else { throw ResourceError.rejected("third_dialogue_length") }
            var times: [Int32] = []
            var ticks: Int64 = 0
            if legacy != nil {
                // The V5 scanner consumes one token per CP932 character and
                // one per instruction. A speed change applies after its token.
                var speed = message.legacyRevealSpeed ?? batch.millisecondsPerStep
                for op in message.pendingOutput {
                    func advance(_ glyphs: Int) throws {
                        ticks += Int64(speed)
                        guard (0...120_000).contains(ticks) else { throw ResourceError.rejected("third_dialogue_time") }
                        for _ in 0..<glyphs { times.append(Int32(ticks)) }
                    }
                    switch op {
                    case .text(let value), .centeredText(let value):
                        if case .centeredText = op { try advance(0) }
                        for _ in try legacyJapaneseCharacters(value) { try advance(1) }
                    case .ruby(let base, _): try advance(base.count)
                    case .directive(let key, let operands):
                        try advance(key == "n" ? 1 : 0)
                        if key == "spd", let value = operands.first {
                            speed = value < 0 ? batch.millisecondsPerStep : value
                        }
                    }
                }
            } else {
                ticks = Int64(count) * Int64(batch.millisecondsPerStep)
            }
            guard (0...120_000).contains(ticks) else { throw ResourceError.rejected("third_dialogue_duration") }
            if times.count != count {
                // Core Text may combine a sequence into one displayed glyph.
                // Keep the verified end time and never split a grapheme.
                times = (0..<count).map { Int32(ticks * Int64($0 + 1) / Int64(count)) }
            }
            maxTicks = max(maxTicks, ticks)
            tracks.append(.init(layer: layer, existing: existing, deadlines: times))
        }
        let duration = legacy ?? maxTicks
        guard duration > 0 else { return nil }
        guard duration <= 120_000 else { throw ResourceError.rejected("third_dialogue_clock_cap") }
        return DesktopDialogue(tracks: tracks, duration: Int32(duration), interval: batch.millisecondsPerStep,
                               canComplete: batch.canCompleteWithTap)
    }
}
