import Foundation

extension ScriptMachine {
    // A finite translation can settle only when every contributing generator
    // has a known zero-output endpoint and the camera target is integral.
    package var finiteCameraTranslationWaitTicks: Int32? {
        let easing = storage.cameraEasingState, target = easing.target
        guard easing.elapsed >= 0, easing.duration >= easing.elapsed, target.count == 9,
              target.allSatisfy(\.isFinite), target[0].rounded() == target[0], target[1].rounded() == target[1],
              target[2] == 0, target[3] == 1, target[4] == 1, target[5] == 1,
              target[6] == 0, target[7] == 0, target[8] == 0,
              storage.cameraGeneratorFilterRequests.count == storage.cameraGeneratorFilterStates.count,
              storage.cameraGeneratorFilterStates.allSatisfy({ $0 != nil }) else { return nil }
        var remaining = Int64(easing.duration - easing.elapsed)
        let generators = Array(storage.cameraGeneratorRequests.values) + storage.cameraGeneratorFilterStates.compactMap { $0 }
        for request in generators {
            let args = request.arguments
            if args.first == 0 { continue }
            guard args.count == 8, args[0] == 1, args[1] > 0, args[2] > 0, args[6] == 0, args[7] == 2,
                  !request.active, request.startOffset >= 0,
                  Int64(request.currentTime) >= Int64(request.startOffset) else { return nil }
            let elapsed = Int64(request.currentTime) - Int64(request.startOffset)
            let left = max(0, Int64(request.nativeDuration) - elapsed)
            guard Int64(request.currentTime) + left < 0x1000_0000 else { return nil }
            if left == 0, request.nativeOutputValues != [0, 0, 0] { return nil }
            remaining = max(remaining, left)
        }
        return remaining <= 5000 ? Int32(remaining) : nil
    }
}

private struct CameraObservationDialogueLogEntry: Encodable {
    let location: ScriptLocation
    let speaker: String
    let text: String
    let voice: String
    let extra: String
    let integerFields: [Int32]

    init(_ entry: ScriptStorage.DialogueLogEntry) {
        location = entry.location
        speaker = entry.speaker
        text = entry.text
        voice = entry.voice
        extra = entry.extra
        integerFields = entry.integerFields
    }
}

private func cameraObservationDialogueLogDigest(_ entries: [ScriptStorage.DialogueLogEntry]) -> String? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try? encoder.encode(entries.map(CameraObservationDialogueLogEntry.init)).sha256Hex
}

extension ScriptMachine {
    package struct CameraObservation: Encodable {
        package let cameraGeneratorFilterRequestCount: Int
        package let cameraGeneratorFilterClockSamples: [UInt32?]
        package let cameraGeneratorFilterActiveSamples: [Bool?]
        package let cameraMotionRawMode: Int32?
        package let cameraEasingSelector: UInt8
        package let cameraEasingElapsed: Int32
        package let cameraEasingDuration: Int32
        package let cameraEasingCurrentKnown: Bool
        package let cameraEasingCurrentComponents: [Float]
        package let cameraEasingStartComponents: [Float]
        package let cameraEasingTargetComponents: [Float]
        package let cameraEasingCurrentComponentCount: Int
        package let cameraEasingTargetComponentCount: Int
        package let cameraEasingTargetEqualsCurrent: Bool
        package let cameraPlacementRequestSelector: UInt8?
        package let cameraPlacementRequestDuration: Int32?
        package let cameraPlacementTargetEqualsEasingTarget: Bool?
        package let cameraPlacementRequestLocation: ScriptLocation?
        package let cameraInitialized: Bool
        package let cameraPriorityLower: Int32?
        package let cameraPriorityUpper: Int32?
        package let cameraGeneratorRequestCount: Int
        package let cameraGeneratorRequestSlotSamples: [Int32]
        package let cameraGeneratorRequestClockSamples: [UInt32]
        package let cameraGeneratorRequestActiveSamples: [Bool]
        package let cameraGeneratorRequestOutputKnownSamples: [Bool]
        package let cameraGeneratorFilterStateCount: Int
        package let dialogueLogEntryCount: Int
        package let dialogueLogByteCount: Int
        package let dialogueLogSHA256: String?
        package let firstRequestStep: Int?
        package let firstRequestLocation: ScriptLocation?
        package let firstRequestDescriptorSHA256: String?
        package let firstRequestArguments: [Int32]?
        package let firstRequestStartOffset: Int32?
        package let firstRequestActive: Bool?
        package let firstActiveStep: Int?
        package let firstActiveLocation: ScriptLocation?
        package let firstClockAdvanceObservedStep: Int?
        package let firstClockAdvanceObservedLocation: ScriptLocation?
        package let firstClockAdvanceFrom: UInt32?
        package let firstClockAdvanceTo: UInt32?
        package let requestEpisodeCount: Int
        package let clearCount: Int
        package let clearedStep: Int?
        package let clearedLocation: ScriptLocation?
        package let clearedByAction: String?
    }

    struct CameraMonitor: Sendable {
        private var firstCameraFilterRequest: (step: Int, location: ScriptLocation)?
        private var firstCameraFilterParameters: (descriptorSHA256: String, arguments: [Int32], startOffset: Int32, active: Bool)?
        private var firstActiveCameraFilter: (step: Int, location: ScriptLocation)?
        private var lastCameraFilterClock: UInt32?
        private var firstCameraFilterClockAdvance: (step: Int, location: ScriptLocation, from: UInt32, to: UInt32)?
        private var cameraFilterRequestEpisodeCount = 0
        private var cameraFilterClearCount = 0
        private var lastObservedCameraFilterRequestCount = 0
        private var cameraFilterClear: (step: Int, location: ScriptLocation, action: String)?

        mutating func observe(_ item: ScriptTrace, storage: ScriptStorage) {
            let count = storage.cameraGeneratorFilterRequests.count
            if lastObservedCameraFilterRequestCount == 0, count > 0 {
                cameraFilterRequestEpisodeCount += 1
            } else if lastObservedCameraFilterRequestCount > 0, count == 0 {
                cameraFilterClearCount += 1
                if cameraFilterClear == nil {
                    cameraFilterClear = (item.sequence, item.location, item.action)
                }
            }
            if count > 0 {
                if firstCameraFilterRequest == nil {
                    firstCameraFilterRequest = (item.sequence, item.location)
                    if let descriptor = storage.cameraGeneratorFilterRequests.first,
                       let state = storage.cameraGeneratorFilterStates.first ?? nil {
                        firstCameraFilterParameters = (Data(descriptor.utf8).sha256Hex,
                            state.arguments, state.startOffset, state.active)
                    }
                }
                for case let state? in storage.cameraGeneratorFilterStates {
                    if state.active, firstActiveCameraFilter == nil {
                        firstActiveCameraFilter = (item.sequence, item.location)
                    }
                    let clock = state.currentTime
                    if let previous = lastCameraFilterClock, clock != previous,
                       firstCameraFilterClockAdvance == nil {
                        firstCameraFilterClockAdvance = (item.sequence, item.location, previous, clock)
                    }
                    lastCameraFilterClock = clock
                }
            }
            lastObservedCameraFilterRequestCount = count
        }

        func observation(from storage: ScriptStorage) -> CameraObservation {
            let easing = storage.cameraEasingState
            let placement = storage.cameraPlacementRequest
            return .init(cameraGeneratorFilterRequestCount: storage.cameraGeneratorFilterRequests.count,
                  cameraGeneratorFilterClockSamples: storage.cameraGeneratorFilterStates.map { $0?.currentTime },
                  cameraGeneratorFilterActiveSamples: storage.cameraGeneratorFilterStates.map { $0?.active },
                  cameraMotionRawMode: storage.cameraMotion?.mode,
                  cameraEasingSelector: easing.selector,
                  cameraEasingElapsed: easing.elapsed,
                  cameraEasingDuration: easing.duration,
                  cameraEasingCurrentKnown: easing.currentIsKnown,
                  cameraEasingCurrentComponents: easing.current,
                  cameraEasingStartComponents: easing.start,
                  cameraEasingTargetComponents: easing.target,
                  cameraEasingCurrentComponentCount: easing.current.count,
                  cameraEasingTargetComponentCount: easing.target.count,
                  cameraEasingTargetEqualsCurrent: easing.target == easing.current,
                  cameraPlacementRequestSelector: placement?.easingMode,
                  cameraPlacementRequestDuration: placement?.duration,
                  cameraPlacementTargetEqualsEasingTarget: placement.map { $0.targetComponents == easing.target },
                  cameraPlacementRequestLocation: placement?.location,
                  cameraInitialized: storage.cameraInitialized,
                  cameraPriorityLower: storage.cameraPriorities?.lower,
                  cameraPriorityUpper: storage.cameraPriorities?.upper,
                  cameraGeneratorRequestCount: storage.cameraGeneratorRequests.count,
                  cameraGeneratorRequestSlotSamples: storage.cameraGeneratorRequests.keys.sorted(),
                  cameraGeneratorRequestClockSamples: storage.cameraGeneratorRequests.sorted { $0.key < $1.key }.map { $0.value.currentTime },
                  cameraGeneratorRequestActiveSamples: storage.cameraGeneratorRequests.sorted { $0.key < $1.key }.map { $0.value.active },
                  cameraGeneratorRequestOutputKnownSamples: storage.cameraGeneratorRequests.sorted { $0.key < $1.key }.map { $0.value.nativeOutputValues != nil },
                  cameraGeneratorFilterStateCount: storage.cameraGeneratorFilterStates.count,
                  dialogueLogEntryCount: storage.dialogueLogEntries.count,
                  dialogueLogByteCount: storage.dialogueLogBytes,
                  dialogueLogSHA256: cameraObservationDialogueLogDigest(storage.dialogueLogEntries),
                  firstRequestStep: firstCameraFilterRequest?.step,
                  firstRequestLocation: firstCameraFilterRequest?.location,
                  firstRequestDescriptorSHA256: firstCameraFilterParameters?.descriptorSHA256,
                  firstRequestArguments: firstCameraFilterParameters?.arguments,
                  firstRequestStartOffset: firstCameraFilterParameters?.startOffset,
                  firstRequestActive: firstCameraFilterParameters?.active,
                  firstActiveStep: firstActiveCameraFilter?.step,
                  firstActiveLocation: firstActiveCameraFilter?.location,
                  firstClockAdvanceObservedStep: firstCameraFilterClockAdvance?.step,
                  firstClockAdvanceObservedLocation: firstCameraFilterClockAdvance?.location,
                  firstClockAdvanceFrom: firstCameraFilterClockAdvance?.from,
                  firstClockAdvanceTo: firstCameraFilterClockAdvance?.to,
                  requestEpisodeCount: cameraFilterRequestEpisodeCount,
                  clearCount: cameraFilterClearCount,
                  clearedStep: cameraFilterClear?.step,
                  clearedLocation: cameraFilterClear?.location,
                  clearedByAction: cameraFilterClear?.action)
        }
    }
}
