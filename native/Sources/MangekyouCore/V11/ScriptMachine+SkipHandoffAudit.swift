import Foundation

// This audit only observes the selected source ranges. It does not drive the
// script, publish text, change input policy, or infer an unread boundary.
private struct SkipHandoffAuditTarget {
    let storySHA256: String
    let storyLine: Int
    let scriptSHA256: String
    let forceHostStop: Bool
    static let current: Self? = {
        let env = ProcessInfo.processInfo.environment
        func digest(_ value: String?) -> String? {
            guard let value, value.utf8.count == 64,
                  value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
            return value
        }
        guard let story = digest(env["MANGEKYOU_SKIP_HANDOFF_STORY_SHA256"]),
              let script = digest(env["MANGEKYOU_SKIP_HANDOFF_SCRIPT_SHA256"]),
              let line = Int(env["MANGEKYOU_SKIP_HANDOFF_STORY_LINE"] ?? ""), (3...10_000_000).contains(line) else {
            return nil
        }
        return Self(storySHA256: story, storyLine: line, scriptSHA256: script,
                    forceHostStop: env["MANGEKYOU_SKIP_HANDOFF_FORCE_STOP"] == "1")
    }()
}

extension ScriptMachine {
    private func skipAuditLocation(_ loc: ScriptLocation?) -> Any {
        guard let loc else { return NSNull() }
        return ["sourceFile": loc.sourceFile, "sourceSHA256": loc.sourceSHA256,
                "lineNumber": loc.lineNumber, "byteOffset": loc.byteOffset,
                "byteLength": loc.byteLength, "rangeSHA256": loc.rangeSHA256] as [String: Any]
    }

    func researchSkipHandoffShouldTraceRecord(_ record: ScriptRecord) -> Bool {
        guard let target = SkipHandoffAuditTarget.current else { return false }
        let loc = record.location
        if loc.sourceSHA256 == target.scriptSHA256 && loc.lineNumber == 523 { return true }
        if loc.sourceSHA256 == target.storySHA256 &&
            (target.storyLine - 2...target.storyLine + 1).contains(loc.lineNumber) {
            return record.kind == .text || record.kind == .sound || record.kind == .command
        }
        if researchSkipHandoffArmed && loc.sourceSHA256 == target.storySHA256 &&
            (target.storyLine - 2...target.storyLine + 32).contains(loc.lineNumber) {
            return record.kind == .text || record.kind == .sound || record.kind == .command
        }
        return record.command.map { asciiLower($0) == "mc" } == true &&
            (researchSkipHandoffArmed || researchSkipHandoffStoryMatches())
    }

    private func researchSkipHandoffStoryMatches() -> Bool {
        guard let target = SkipHandoffAuditTarget.current, let story = researchCurrentStoryDialoguePosition else { return false }
        return story.sourceSHA256 == target.storySHA256 && story.lineNumber == target.storyLine
    }

    private func skipHandoffSnapshot() -> [String: Any] {
        func hash(_ value: String?) -> Any {
            value.map { Data($0.utf8).sha256Hex as Any } ?? NSNull()
        }
        let layers = Dictionary(uniqueKeysWithValues: messageTextLayers.map { ($0.id, $0) })
        let handles = storage.messages.keys.sorted()
        let messages: [[String: Any]] = handles.prefix(32).compactMap { id in
            guard let m = storage.messages[id] else { return nil }
            let layer = layers[id]
            return ["id": id, "enabled": m.enabled, "visible": layer?.isVisible ?? false,
                    "pendingOperations": m.pendingOutput.count, "committedOperations": m.committedOutput.count,
                    "pendingRawSHA256": hash(m.pendingRawOutput), "committedRawSHA256": hash(m.committedRawOutput),
                    "visibleTextSHA256": hash(layer?.text), "visibleUTF8Bytes": layer?.text.utf8.count ?? 0]
        }
        let history = storage.dialogueLogEntries.last
        return ["steps": executedSteps, "phase": phase.rawValue, "visualTick": storage.visualTicks,
                "story": skipAuditLocation(researchCurrentStoryDialoguePosition),
                "location": skipAuditLocation(playbackStatus.currentLocation),
                "callback": skipAuditLocation(researchStopCallbackLocation),
                "historyLocation": skipAuditLocation(history?.location), "historyBodySHA256": hash(history?.text),
                "visibleBodySHA256": hash(visibleStoryDialogueBody),
                "systemPlayMode": storage.systemPlayMode,
                "linkedPrimaryPlayMode": storage.linkedPrimaryPlayMode.map { $0 as Any } ?? NSNull(),
                "liveSkip": liveDialogueSkipIsActive, "autoWait": isResearchMessageAutoWait,
                "textWait": isResearchMessageTextWait, "scopedStop": hasScopedStop,
                "messageCount": handles.count, "messagesTruncated": handles.count > 32, "messages": messages]
    }

    // An explicit, separate host-stop control can be run at a selected live
    // Skip boundary. The ordinary audit never requests a stop.
    package var researchSkipHandoffRequestsHostStop: Bool {
        SkipHandoffAuditTarget.current?.forceHostStop == true && phase == .waitingForEvent &&
            liveDialogueSkipIsActive && researchSkipHandoffStoryMatches()
    }

    // Callers take a snapshot only at the configured story boundary.
    package func researchSkipHandoffHostSnapshot() -> [String: Any]? {
        (researchSkipHandoffArmed || researchSkipHandoffStoryMatches()) ? skipHandoffSnapshot() : nil
    }

    func researchSkipHandoffRecordSnapshot() -> [String: Any] { skipHandoffSnapshot() }

    package mutating func recordResearchSkipHandoff(_ event: String, before: [String: Any],
                                                    details: [String: Any] = [:]) {
        guard SkipHandoffAuditTarget.current != nil, researchSkipHandoffAuditCount <= 96 else { return }
        if researchSkipHandoffAuditCount == 96 {
            researchSkipHandoffAuditCount += 1
            FileHandle.standardError.write(Data("research_skip_handoff={\"event\":\"truncated\",\"limit\":96}\n".utf8))
            return
        }
        researchSkipHandoffAuditCount += 1
        let after = skipHandoffSnapshot()
        if event == "script_step_committed", details["action"] as? String == "system_play_mode_write_candidate",
           before["liveSkip"] as? Bool == true, after["liveSkip"] as? Bool == false {
            researchSkipHandoffArmed = true
        }
        if event == "host_forced_skip_stop" { researchSkipHandoffArmed = true }
        let receipt: [String: Any] = ["event": event, "ordinal": researchSkipHandoffAuditCount,
            "before": before, "after": after, "details": details, "auditWindowArmed": researchSkipHandoffArmed]
        if event == "callback_dispatch_return", details["click"] as? Bool == true,
           details["buttonIndex"] is NSNull { researchSkipHandoffArmed = false }
        if event == "host_stop" { researchSkipHandoffArmed = false }
        guard let data = try? JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys]) else { return }
        FileHandle.standardError.write(Data("research_skip_handoff=".utf8) + data + Data([10]))
    }

    func researchSkipHandoffLocation(_ loc: ScriptLocation) -> [String: Any] {
        ["sourceFile": loc.sourceFile, "sourceSHA256": loc.sourceSHA256, "lineNumber": loc.lineNumber,
         "byteOffset": loc.byteOffset, "byteLength": loc.byteLength, "rangeSHA256": loc.rangeSHA256]
    }
}
