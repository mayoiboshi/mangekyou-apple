import Foundation

package struct ResearchDialogueSkipClockState: Encodable, Sendable {
    let usesLiveDialogueSkipClock: Bool
    let liveDialogueSkipIsActive: Bool
    let systemPlayMode: Int32
    let linkedPrimaryPlayMode: Int32?
    package let engineField98: Int32?
    package let pendingSkipTicks: Int32
    package let zeroWaitClockPending: Bool
    package let zeroClockHistoryUncertain: Bool
    let waitZeroClockFrames: Int
    let skipTimeConsumed: Int64
}

extension ScriptMachine {
    package var researchDialogueSkipClockState: ResearchDialogueSkipClockState {
        .init(usesLiveDialogueSkipClock: usesLiveDialogueSkipClock,
              liveDialogueSkipIsActive: liveDialogueSkipIsActive,
              systemPlayMode: storage.systemPlayMode,
              linkedPrimaryPlayMode: storage.linkedPrimaryPlayMode,
              engineField98: storage.engineField98,
              pendingSkipTicks: storage.researchSkipTime,
              zeroWaitClockPending: researchZeroWaitClockPending,
              zeroClockHistoryUncertain: storage.researchZeroClockHistoryUncertain,
              waitZeroClockFrames: researchWaitZeroClockFrames,
              skipTimeConsumed: researchSkipTimeConsumed)
    }
    public mutating func advanceDialoguePlaybackClock(ticks: Int32) throws {
        if canResumeAutoVoiceWait {
            try dispatchStopCallback()
            return
        }
        guard dialoguePlaybackClockActive else { return }
        let elapsed = try sampleLiveDialogueSkipClock(ticks: ticks)
        try dispatchStopCallback(elapsedTicks: elapsed)
    }

    public mutating func stopDialoguePlaybackMode() {
        restoreDialogueWindow()
        cancelDialogueAuto()
        cancelLiveDialogueSkip()
    }

    public var isDialogueAutoActive: Bool { storage.systemPlayMode == 2 }

    package mutating func cancelDialogueAuto() {
        if isDialogueAutoActive { storage.systemPlayMode = 0 }
    }

    public var hidesUnreadDialogueSkipButton: Bool {
        isResearchMessageAutoWait && (try? storage.read("#SkipMode").integer) == 1 &&
            !allowsDialogueSkipAtCurrentWait
    }

    var allowsDialogueSkipAtCurrentWait: Bool {
        guard let mode = try? storage.read("#SkipMode").integer else { return false }
        if mode == 0 { return true }
        guard mode == 1, isResearchMessageAutoWait else { return false }
        if currentStoryDialogueWasRead {
            return true
        }
        let line = labelHistoryProbe.frames.first {
            $0.readerEligibleLabel && $0.nearestLabel?.sourceFile == program.document.source.relativePath &&
                $0.nearestLabel?.sourceSHA256 == program.document.source.sha256
        }
        return line?.uniqueLabel == true && line?.logicalPathAvailable == true && line?.candidateReadStatus == 1
    }

    var currentStoryDialogueWasRead: Bool {
        guard !observedReadDialogueKeys.isEmpty, let position = currentStoryDialoguePosition else { return false }
        return observedReadDialogueKeys.contains(ObservedDialogueReadHistory.key(for: position))
    }

    package var researchDialogueSkipSnapshot: ResearchDialogueSkipSnapshot {
        let selected = labelHistoryProbe.frames.first {
            $0.readerEligibleLabel && $0.nearestLabel?.sourceFile == program.document.source.relativePath &&
                $0.nearestLabel?.sourceSHA256 == program.document.source.sha256
        }
        let mode = try? storage.read("#SkipMode").integer
        let storyRead = currentStoryDialogueWasRead
        let skipAllowed = allowsDialogueSkipAtCurrentWait
        let baseButtonAvailable = researchWindowSkipButton != nil
        let callbackButtonAvailable = stopCallbackButtons.values.contains {
            $0.array == "sysbutton" && $0.index == windowSkipIndex
        }
        let decisionSource: String
        if mode == 0 {
            decisionSource = "skip_mode_all"
        } else if mode == 1 && storyRead {
            decisionSource = "observed_dialogue_history"
        } else if mode == 1 && selected?.uniqueLabel == true && selected?.logicalPathAvailable == true &&
                    selected?.candidateReadStatus == 1 {
            decisionSource = "label_log_candidate"
        } else if mode == 1 {
            decisionSource = "unread_or_label_context_unsupported"
        } else {
            decisionSource = "skip_mode_missing_or_unknown"
        }
        return ResearchDialogueSkipSnapshot(
            location: playbackStatus.currentLocation,
            callbackLocation: researchStopCallbackLocation,
            phase: phase.rawValue,
            playMode: researchMessageWaitPlayMode,
            hasScopedStop: hasScopedStop,
            isAutoWait: isResearchMessageAutoWait,
            isTextWait: isResearchMessageTextWait,
            isStoryChoiceWait: isWaitingForStoryChoice,
            skipMode: mode,
            observedDialogueHistoryCount: observedReadDialogueKeys.count,
            currentStoryDialogueWasRead: storyRead,
            selectedLabelFrame: selected?.position,
            selectedLabelKeySHA256: selected?.keyWithMarkerSHA256,
            selectedLabelRelativeLine: selected?.relativeLine,
            selectedLabelStoredValue: selected?.candidateStoredLine,
            selectedLabelCandidateReadStatus: selected?.candidateReadStatus,
            selectedLabelUnique: selected?.uniqueLabel,
            selectedLabelLogicalPathAvailable: selected?.logicalPathAvailable,
            skipAllowed: skipAllowed,
            hidesUnreadSkipButton: hidesUnreadDialogueSkipButton,
            skipButtonStorageEligible: baseButtonAvailable,
            skipButtonCallbackAvailable: callbackButtonAvailable,
            skipUnavailableReason: researchWindowSkipUnavailableReason,
            decisionSource: decisionSource)
    }

    public mutating func loadLocalDialogueHistory(from directory: SafeDirectory) throws {
        mergeObservedDialogueReadHistory(try ObservedDialogueReadHistory.load(from: directory))
    }

    public mutating func recordLocalDialogueRead(in directory: SafeDirectory) throws {
        guard let key = acknowledgeVisibleDialogueForReadHistory() else { return }
        mergeObservedDialogueReadHistory(try ObservedDialogueReadHistory.record(key, in: directory))
    }

    package mutating func mergeObservedDialogueReadHistory(_ keys: Set<String>) {
        for key in keys.sorted() {
            guard observedReadDialogueKeys.count < ObservedDialogueReadHistory.maximumCount else { return }
            observedReadDialogueKeys.insert(key)
        }
    }

    private var currentStoryDialoguePosition: ScriptLocation? {
        for frame in storage.frames.reversed() {
            guard let caller = frame.returnProgram, let index = frame.returnIndex, index > 0,
                  caller.document.records.indices.contains(index - 1) else { continue }
            let position = caller.document.records[index - 1].location
            let source = position.sourceFile.lowercased()
            if source.contains("/scenario/本編/") || source.hasPrefix("data0.pack/scenario/ks_01/kk_") {
                return position
            }
        }
        return nil
    }

    package var researchCurrentStoryDialoguePosition: ScriptLocation? { currentStoryDialoguePosition }

    package var visibleStoryDialogueBody: String? {
        guard let body = recentDialogueHistory.last?.text,
              !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let visible = messageTextLayers.filter(\.isVisible)
        if visible.contains(where: { $0.text.contains(body) }) { return body }
        // The log retains script markup while the message surface contains
        // ruby base text. Resolve only a fully parsed, observed ruby string.
        guard let output = try? ScriptStorage.MessageObject.parseOutput(body),
              output.contains(where: { if case .ruby = $0 { return true }; return false }) else { return nil }
        var plain = ""
        for item in output {
            switch item {
            case .text(let text): plain += text
            case .ruby(let base, _): plain += base
            case .directive("n", let operands) where operands.isEmpty: plain += "\n"
            case .directive(let name, _) where ["f", "rf", "s", "rs", "c", "rc", "pi", "rpi", "rp", "spd"].contains(name):
                continue
            default: return nil
            }
        }
        guard !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              visible.contains(where: { $0.text.contains(plain) }) else { return nil }
        return plain
    }

    package mutating func acknowledgeVisibleDialogueForReadHistory() -> String? {
        guard isResearchMessageAutoWait, storage.systemPlayMode == 0 || isDialogueAutoActive,
              visibleStoryDialogueBody != nil,
              let position = currentStoryDialoguePosition,
              observedReadDialogueKeys.count < ObservedDialogueReadHistory.maximumCount else { return nil }
        let key = ObservedDialogueReadHistory.key(for: position)
        return observedReadDialogueKeys.insert(key).inserted ? key : nil
    }

    package var isResearchMessageClickTimedWait: Bool {
        phase == .waitingForEvent && stopCallbackFrameDepth == nil && timedStopRequest != nil &&
            stopCallback == (try? program.label("@@!Imo_ClickWait")) && !isWaitingForStoryChoice
    }

    /// Host presentation candidate for the audited dialogue text wait. The
    /// interpreter's output remains pending until the host completes the wait.
    package var researchMessageSpeedSetting: Int32 {
        let configured = try? storage.configuration?.value(for: "MessageSpeed")
        return storage.configMessageOverrides["MessageSpeed"] ??
            configured.flatMap(ScriptExpression.integerTextCache) ?? 10
    }

    package var researchMessageAlphaSettings: [String: Int32] {
        storage.configMessageOverrides.filter { $0.key.hasPrefix("MessageAlpha") }
    }

    package var researchMessageAlphaNeedsRendering: Bool { storage.configMessageAlphaNeedsRendering }

    public func pendingDialoguePresentation() throws
        -> (messages: [MessageTextLayer], millisecondsPerStep: Int32, canCompleteWithTap: Bool)? {
        try pendingDialoguePresentation(virtualStepMilliseconds: nil)
    }

    /// A bounded host-clock experiment. The configured message speed and
    /// script state remain unchanged.
    package func researchPendingDialoguePresentation(virtualStepMilliseconds: Int32) throws
        -> (messages: [MessageTextLayer], millisecondsPerStep: Int32, canCompleteWithTap: Bool)? {
        guard (1...100).contains(virtualStepMilliseconds) else {
            throw ResourceError.rejected("text_layout_virtual_interval_outside_profile")
        }
        return try pendingDialoguePresentation(virtualStepMilliseconds: virtualStepMilliseconds)
    }

    // The manual play mode can use the AutoOnStop callback while it is
    // presenting queued text. Keep that case separate from the public probe.
    package func pendingStoryRealtimeDialoguePresentation() throws
        -> (messages: [MessageTextLayer], millisecondsPerStep: Int32, canCompleteWithTap: Bool)? {
        guard isResearchMessageTextWait || (isResearchMessageAutoWait && researchMessageWaitPlayMode == 0) else {
            return nil
        }
        return try projectPendingDialoguePresentation(virtualStepMilliseconds: nil)
    }

    private func pendingDialoguePresentation(virtualStepMilliseconds: Int32?) throws
        -> (messages: [MessageTextLayer], millisecondsPerStep: Int32, canCompleteWithTap: Bool)? {
        guard isResearchMessageTextWait, (0...2).contains(researchMessageWaitPlayMode) else { return nil }
        return try projectPendingDialoguePresentation(virtualStepMilliseconds: virtualStepMilliseconds)
    }

    private func projectPendingDialoguePresentation(virtualStepMilliseconds: Int32?) throws
        -> (messages: [MessageTextLayer], millisecondsPerStep: Int32, canCompleteWithTap: Bool)? {
        let speed = virtualStepMilliseconds ?? researchMessageSpeedSetting
        guard speed > 0 else { return nil }
        let messages = try storage.messages.keys.sorted().compactMap { handle -> MessageTextLayer? in
            guard var message = storage.messages[handle], message.enabled, !message.pendingOutput.isEmpty else { return nil }
            try message.commitOutput()
            return projectedMessageTextLayer(handle: handle, message: message)
        }
        guard !messages.isEmpty else { return nil }
        let canComplete = (try? storage.read("Imo_SentenceClickLock").integer) != 1
        return (messages, min(speed, 100), canComplete)
    }

    /// Consume queued message operations for headless execution.
    public mutating func commitHeadlessMessageOutput() throws -> Bool {
        guard hasScopedStop else { return false }
        let skipHandoffBefore = researchSkipHandoffHostSnapshot()
        var messages = storage.messages
        var committed = false
        for handle in messages.keys {
            guard var message = messages[handle], !message.pendingOutput.isEmpty else { continue }
            try message.commitOutput()
            messages[handle] = message
            committed = true
        }
        if committed { storage.messages = messages }
        if committed, let skipHandoffBefore {
            recordResearchSkipHandoff("host_headless_commit", before: skipHandoffBefore,
                details: ["committed": committed])
        }
        return committed
    }

    /// Present the audited center-text action during its timed wait without dispatching the stop callback.
    public mutating func commitTimedCenterText() throws -> Bool {
        guard timedStopRequest != nil else { return false }
        let handles = storage.messages.keys.filter { handle in
            guard let message = storage.messages[handle] else { return false }
            return message.enabled && !message.pendingOutput.isEmpty && message.usesTimedCenterText
        }
        guard !handles.isEmpty else { return false }
        var messages = storage.messages
        for handle in handles {
            try messages[handle]?.commitOutput()
        }
        storage.messages = messages
        return true
    }

    public var liveDialogueSkipIsActive: Bool {
        usesLiveDialogueSkipClock && storage.systemPlayMode == 3 && storage.linkedPrimaryPlayMode == nil
    }

    package mutating func cancelLiveDialogueSkip() {
        guard liveDialogueSkipIsActive else { return }
        resetDialogueSkip()
    }

    mutating func resetDialogueSkip() {
        storage.systemPlayMode = 0
        storage.researchSystemSkip = false
    }

    package mutating func sampleLiveDialogueSkipClock(ticks: Int32) throws -> Int32 {
        guard usesLiveDialogueSkipClock else { return ticks }
        let elapsed = try consumeResearchWaitZeroClock(hostTicks: ticks, allowObservedStreams: true,
                                                       allowFreshTimedWait: true,
                                                       allowUntimedEventFrame: true)
        storage.researchSystemSkip = (3...5).contains(storage.systemPlayMode)
        return elapsed
    }

    public mutating func advanceLiveDialogueSkipDrawFrame(ticks: Int32) throws {
        guard usesLiveDialogueSkipClock else { throw ResourceError.rejected("dialogue_skip_draw_frame_unavailable") }
        try advanceResearchDrawFrame(ticks: ticks, allowObservedStreams: true,
                                     consumePendingSkipTime: true, allowObservedDirectSounds: true)
    }
}
