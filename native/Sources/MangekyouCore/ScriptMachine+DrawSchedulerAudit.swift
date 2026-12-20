import Foundation

private let drawAuditSources: Set<String> = {
    let env = ProcessInfo.processInfo.environment
    guard env["MANGEKYOU_DRAW_SCHEDULER_AUDIT"] == "1" else { return [] }
    return Set(["MANGEKYOU_DRAW_AUDIT_SOURCE_SHA256", "MANGEKYOU_DRAW_AUDIT_CLOCK_SHA256"].compactMap { key in
        guard let value = env[key], value.utf8.count == 64,
              value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return value
    })
}()

extension ScriptMachine {
    // Source-limited observation. No clock or input state is changed here.
    mutating func recordDrawSchedulerAudit(_ event: String, location: ScriptLocation?,
                                          owner: String, details: [String: Any]) {
        guard usesLiveDialogueSkipClock, let location, drawAuditSources.contains(location.sourceSHA256),
              researchDrawSchedulerAuditCount < 48 else { return }
        researchDrawSchedulerAuditCount += 1
        func encoded<T: Encodable>(_ value: T?) -> Any {
            guard let value, let bytes = try? JSONEncoder().encode(value),
                  let object = try? JSONSerialization.jsonObject(with: bytes) else { return NSNull() }
            return object
        }
        let receipt: [String: Any] = ["event": event, "ordinal": researchDrawSchedulerAuditCount,
            "owner": owner, "location": encoded(location), "current": encoded(playbackStatus.currentLocation),
            "callback": encoded(researchStopCallbackLocation), "lastClockWrite": encoded(researchLastEngineField98Write),
            "clock": encoded(researchDialogueSkipClockState), "phase": phase.rawValue,
            "steps": executedSteps, "drawCount": storage.drawRequestCount.map { $0 as Any } ?? NSNull(),
            "activeAudio": activeSoundChannels.count, "activeTimers": researchHasActiveTimers, "details": details]
        guard let data = try? JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys]) else { return }
        FileHandle.standardError.write(Data("draw_scheduler_core=".utf8) + data + Data([10]))
    }
}
