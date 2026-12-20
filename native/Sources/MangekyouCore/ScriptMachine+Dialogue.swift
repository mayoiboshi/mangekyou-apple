import Foundation

extension ScriptMachine {
    package var dialogueCommitOrigin: (scenario: ScriptLocation?, history: ScriptLocation?, count: Int) {
        let visit = sourceVisits.values.filter { $0.lastLocation.sourceFile.contains("/scenario/本編/") }
            .max { $0.lastStep < $1.lastStep }
        return (visit?.lastLocation, storage.dialogueLogEntries.last?.location, storage.dialogueLogEntries.count)
    }

    package var dialogueStreamIdentities: [Int32: String] {
        var result: [Int32: String] = [:]
        for (handle, snapshot) in activeStreamPlaybackSnapshots {
            if let index = ScriptStorage.streamChannelIndex(handle), let source = snapshot.source {
                result[index] = source.sourceSHA256
            }
        }
        return result
    }

    public mutating func advanceDialoguePlaybackClock(ticks: Int32) throws {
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

    package var currentStoryDialoguePosition: ScriptLocation? {
        for frame in storage.frames.reversed() {
            guard let caller = frame.returnProgram, let index = frame.returnIndex, index > 0,
                  caller.document.records.indices.contains(index - 1) else { continue }
            let position = caller.document.records[index - 1].location
            if position.sourceFile.lowercased().contains("/scenario/本編/") { return position }
        }
        return nil
    }

    package struct LocalSkipReadObservation: Encodable, Sendable {
        package let story: ScriptLocation?
        package let query: ScriptLocation
        package let outcome: Int32
        package let method: String
        package let historyCount: Int
        package let historySHA256: String?
    }

    package mutating func acknowledgeVisibleDialogueForReadHistory() -> String? {
        guard isResearchMessageAutoWait, storage.systemPlayMode == 0 || isDialogueAutoActive,
              hasVisibleMessageSurface,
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
    public func pendingDialoguePresentation() throws
        -> (messages: [MessageTextLayer], millisecondsPerStep: Int32, canCompleteWithTap: Bool)? {
        guard isResearchMessageTextWait, (0...2).contains(researchMessageWaitPlayMode) else { return nil }
        let configured = try storage.configuration?.value(for: "MessageSpeed")
        let speed = storage.configMessageOverrides["MessageSpeed"] ??
            configured.flatMap(ScriptExpression.integerTextCache) ?? 10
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
        var messages = storage.messages
        var committed = false
        for handle in messages.keys {
            guard var message = messages[handle], !message.pendingOutput.isEmpty else { continue }
            try message.commitOutput()
            messages[handle] = message
            committed = true
        }
        if committed { storage.messages = messages }
        return committed
    }

    /// Time required to drain the title-3 message queues at a scoped host stop.
    package func legacyHeadlessMessageRevealTicks(timedCenterText: Bool = false) throws -> Int64? {
        guard timedCenterText ? timedStopRequest != nil : hasScopedStop,
              storage.configuration?.summary?.source.sourceSHA256 == ScriptTable.thirdTitleConfigurationSHA256 else {
            return nil
        }
        let messages = storage.messages.values.filter {
            $0.enabled && !$0.pendingOutput.isEmpty && (!timedCenterText || $0.usesTimedCenterText)
        }
        guard messages.contains(where: { message in
            message.legacyRevealSpeed != nil || message.pendingOutput.contains {
                if case .directive("spd", _) = $0 { return true }
                return false
            }
        }) else { return nil }
        let configured = try storage.configuration?.value(for: "MessageSpeed")
        let speed = storage.configMessageOverrides["MessageSpeed"] ??
            configured.flatMap(ScriptExpression.integerTextCache) ?? 10
        return try messages.map { try $0.legacyRevealTicks(defaultSpeed: max(0, speed)) }.max()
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
