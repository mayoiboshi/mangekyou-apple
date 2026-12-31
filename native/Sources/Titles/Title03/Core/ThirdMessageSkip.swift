import Foundation

extension ScriptMachine {
    /// The V5 message and name-text setup routines pass a message object to
    /// the same helper as WindowAnimation. Advance only its background.
    /// A static text layer has no motion clock and keeps all pending glyphs.
    func advanceThirdMessageBackground(_ handle: UInt64, step: inout ScriptStep) throws {
        let location = step.record.location
        guard location.sourceSHA256 == "30cbe3a84c257fed0b80ee64f5bf3b7b33fb8a5060416b5f5cca3a2024bd3384",
              location.lineNumber == 1189,
              let frame = step.storage.frames.last, frame.parameterCount == 3,
              let strings = frame.stringParameters, strings.count >= 3, strings[1] == "message",
              frame.objectParameterNames.values.contains(handle),
              var message = step.storage.messages[handle],
              let values = frame.integerParameters, values.count >= 3, values[2] == (message.enabled ? 1 : 0),
              try step.record.field(0) == "500" else {
            throw ResourceError.rejected("third_message_skip_outside_profile")
        }
        let now = step.storage.visualTicks
        guard let elapsed = message.backgroundMotionElapsed(at: now) else {
            step.action = "third_message_skip_static"
            return
        }
        guard let source = message.background, let action = message.backgroundSelectedMember,
              !message.backgroundIsTheora, message.backgroundPlaybackSpeed == 100 else {
            throw ResourceError.rejected("third_message_skip_motion_unsupported")
        }
        message.backgroundMotionElapsedBeforeSpeedChange = min(Int64(Int32.max) * 100, elapsed + 50_000)
        message.backgroundMotionStartTick = now
        if let original = message.backgroundSavedLayerTimeSnapshot, original.visualTick == now,
           message.backgroundHasExtendedContainerMetadata || message.backgroundMemberCount > 1 {
            var times = original.times, auxiliary = original.auxiliary
            for _ in 0..<10 {
                guard let sample = imageLayerClockAdvance?(source, action, times, auxiliary, 50) else {
                    throw ResourceError.rejected("third_message_skip_layer_clock")
                }
                times = sample.times
                auxiliary = sample.auxiliary
            }
            message.backgroundSavedLayerTimeSnapshot = .init(times: times, auxiliary: auxiliary, visualTick: now)
        }
        step.storage.messages[handle] = message
        step.action = "third_message_skip_clock_candidate"
    }
}
