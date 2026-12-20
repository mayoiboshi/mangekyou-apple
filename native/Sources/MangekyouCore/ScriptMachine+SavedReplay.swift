import Foundation

extension ScriptMachine {
    static func makeSavedExecutionMachine(
        program: ScriptProgram, index: Int, storage: ScriptStorage,
        repository: ScriptRepository?, wait: Int32?, clickInitial: Int32? = nil, stopLabel: String? = nil, maximumSteps: Int, maximumFrames: Int = 64, retainFullTrace: Bool,
        imageLoader: (@Sendable (Data) throws -> (Int, Int, Int))?,
        imageMemberLookup: (@Sendable (ScriptLocation, String) throws -> (offset: Int, length: Int, sha256: String)?)?,
        imageExtendedValues: (@Sendable (ScriptLocation) -> [Int: Int32]?)?,
        imageMotionNames: (@Sendable (ScriptLocation) -> [String]?)?,
        imageMemoLines: (@Sendable (ScriptLocation) -> [String]?)? = nil,
        imageLayerFlags: (@Sendable (ScriptLocation, Int32) -> [UInt8]?)? = nil,
        imageLayerClockAdvance: (@Sendable (ScriptLocation, Int32, [Int32], [Int32], Float)
            -> (times: [Int32], auxiliary: [Int32])?)? = nil,
        saveTextureJPEGEncoder: (@Sendable (Data) throws -> Data)? = nil
    ) throws -> ScriptMachine? {
        let records = program.document.records
        guard records.indices.contains(index), let frame = storage.frames.last,
              program.ancestors[index] == frame.controls,
              [.command, .lineTag].contains(records[index].kind) || wait != nil || stopLabel != nil else { return nil }
        if let wait, wait < -1 { throw ResourceError.rejected("invalid_saved_wait") }
        guard wait == nil || stopLabel == nil else { throw ResourceError.rejected("saved_wait_state_conflict") }
        try storage.validate()
        var machine = try ScriptMachine(program: program, allowExperimental: true, maximumSteps: maximumSteps,
                                        maximumFrames: maximumFrames, repository: repository, imageLoader: imageLoader,
                                        imageMemberLookup: imageMemberLookup, imageExtendedValues: imageExtendedValues,
                                        imageMotionNames: imageMotionNames, imageMemoLines: imageMemoLines,
                                        imageLayerFlags: imageLayerFlags,
                                        imageLayerClockAdvance: imageLayerClockAdvance,
                                        saveTextureJPEGEncoder: saveTextureJPEGEncoder,
                                        retainFullTrace: retainFullTrace)
        let prepared = machine.program
        guard prepared.document.records.indices.contains(index),
              prepared.document.records[index].location == records[index].location,
              prepared.ancestors[index] == frame.controls else {
            throw ResourceError.rejected("saved_resume_position_changed_during_preparation")
        }
        machine.storage = storage
        machine.transferControl(to: prepared, at: index)
        if let wait {
            machine.phase = .waiting
            machine.clickWaitRemaining = wait
            machine.clickWaitInitial = clickInitial
        } else if let stopLabel {
            let callback = try prepared.label(stopLabel)
            guard prepared.ancestors[callback].isEmpty else {
                throw ResourceError.rejected("saved_stop_callback_inside_control")
            }
            machine.stopCallback = callback
            machine.phase = .waitingForEvent
        }
        return machine
    }

    static func probeSavedCalculations(program: ScriptProgram, index: Int,
                                       storage: ScriptStorage, repository: ScriptRepository? = nil,
                                       savedWait: Int32? = nil, savedStopLabel: String? = nil, drawPreview: (() throws -> SavedDisplayDraw)? = nil,
                                       drawScene: ((ScriptMachine, SavedScenePass) throws -> (SavedDisplayDraw, Data?))? = nil,
                                       frozenLayerPreview: Bool = false,
                                       eventSampleTicks: Int32? = nil,
                                       decodeMovie: ((MoviePlaybackRequest) throws -> Int32)? = nil,
                                       decodeSound: ((ScriptLocation, Int32?) throws -> Void)? = nil,
                                       clickAfterMovie: Bool = false, dialogueClicks: Int = 0, autoWaitClicks: Int = 0, limit: Int = 512, compact: Bool = false,
                                       imageLoader: (@Sendable (Data) throws -> (Int, Int, Int))? = nil,
                                       imageMemberLookup: (@Sendable (ScriptLocation, String) throws -> (offset: Int, length: Int, sha256: String)?)? = nil,
                                       imageExtendedValues: (@Sendable (ScriptLocation) -> [Int: Int32]?)? = nil,
                                       imageMotionNames: (@Sendable (ScriptLocation) -> [String]?)? = nil,
                                       imageMemoLines: (@Sendable (ScriptLocation) -> [String]?)? = nil,
                                       imageLayerFlags: (@Sendable (ScriptLocation, Int32) -> [UInt8]?)? = nil,
                                       imageLayerClockAdvance: (@Sendable (ScriptLocation, Int32, [Int32], [Int32], Float)
                                           -> (times: [Int32], auxiliary: [Int32])?)? = nil) throws -> SavedCalculationContinuation? {
        let maximumReplaySteps = compact ? maximumCompactSavedReplaySteps : maximumFullSavedReplaySteps
        guard (1...maximumReplaySteps).contains(limit) else { throw ResourceError.rejected("saved_replay_step_limit") }
        guard let probe = try makeSavedExecutionMachine(
            program: program, index: index, storage: storage, repository: repository,
            wait: savedWait, stopLabel: savedStopLabel, maximumSteps: limit, retainFullTrace: !compact,
            imageLoader: imageLoader, imageMemberLookup: imageMemberLookup,
            imageExtendedValues: imageExtendedValues, imageMotionNames: imageMotionNames,
            imageMemoLines: imageMemoLines,
            imageLayerFlags: imageLayerFlags, imageLayerClockAdvance: imageLayerClockAdvance
        ) else { return nil }

        let profile = SavedReplayProfile(
            initialStorage: storage, savedStopLabel: savedStopLabel,
            hasImageLoader: imageLoader != nil, canDrawScene: drawScene != nil
        )
        var replay = SavedReplay(
            probe: probe, profile: profile, savedWait: savedWait,
            drawPreview: drawPreview, drawScene: drawScene, eventSampleTicks: eventSampleTicks,
            decodeMovie: decodeMovie, decodeSound: decodeSound,
            dialogueClicks: dialogueClicks, autoWaitClicks: autoWaitClicks, clickAfterMovie: clickAfterMovie,
            dialogueClicksRemaining: dialogueClicks, autoWaitClicksRemaining: autoWaitClicks,
            clickPending: clickAfterMovie, restoringWait: savedWait != nil
        )
        return try replay.run(limit: limit, compact: compact, frozenLayerPreview: frozenLayerPreview)
    }

    /// The loaded candidate and the observations made during this replay never mutate the live host.
    private struct SavedReplay {
        var probe: ScriptMachine
        let profile: SavedReplayProfile
        let savedWait: Int32?
        let drawPreview: (() throws -> SavedDisplayDraw)?
        let drawScene: ((ScriptMachine, SavedScenePass) throws -> (SavedDisplayDraw, Data?))?
        let eventSampleTicks: Int32?
        let decodeMovie: ((MoviePlaybackRequest) throws -> Int32)?
        let decodeSound: ((ScriptLocation, Int32?) throws -> Void)?
        let dialogueClicks: Int
        let autoWaitClicks: Int
        let clickAfterMovie: Bool
        var dialogueClicksRemaining: Int
        var autoWaitClicksRemaining: Int
        var clickPending: Bool
        var restoringWait: Bool
        var advancingMovieWait = false
        var advancedSavedWait: Int32 = 0
        var steps: [ScriptTrace] = []
        var droppedSteps = 0
        var previewDraw: SavedDisplayDraw?
        var sceneDraw: SavedDisplayDraw?
        var frozenSceneDraw: SavedDisplayDraw?
        var acknowledgedSceneDraws = 0
        var captureDraw: SavedDisplayDraw?
        var textDraw: SavedDisplayDraw?
        var decodedSounds = 0

        var movieDecoded = false

        var consumedInput: SavedCalculationContinuation.InputCounts? {
            guard dialogueClicks > 0 || autoWaitClicks > 0 || clickAfterMovie else { return nil }
            return .init(dialogueClicks: dialogueClicks - dialogueClicksRemaining,
                         autoWaitClicks: autoWaitClicks - autoWaitClicksRemaining,
                         movieClick: clickAfterMovie && !clickPending)
        }

        mutating func run(limit: Int, compact: Bool, frozenLayerPreview: Bool) throws -> SavedCalculationContinuation? {
            if frozenLayerPreview, let drawScene {
                do { frozenSceneDraw = try drawScene(probe, .frozenLayerScene).0 }
                catch { frozenSceneDraw = .init(status: .unsupported, issue: String(describing: error)) }
            }

            while steps.count + droppedSteps < limit {
                if try advanceWait() { continue }
                let records = probe.program.document.records
                guard probe.phase == .ready, records.indices.contains(probe.pc) else { break }
                let record = records[probe.pc]
                switch profile.admission(of: record, in: probe, movieDecoded: movieDecoded,
                                         scenePresented: sceneDraw?.status == .inferred) {
                case .accepted:
                    break
                case .stop(let reason):
                    return finish(reason)
                case .outsideProfile:
                    guard !steps.isEmpty || savedWait != nil else { return nil }
                    var result = finish("next_record_outside_calculation_profile")
                    result.nextTableScope = probe.storage.frames.last?.tableScope
                    result.nextStopCallbackFrameDepth = probe.stopCallbackFrameDepth
                    result.nextPendingClick = probe.pendingClick
                    result.savedStopCallbackLabel = profile.savedStopLabel
                    return result
                }
                guard let trace = probe.step() else { continue }
                steps.append(trace)
                if compact, steps.count == 513 {
                    // Preserve the first record for isolatedCalculation.
                    steps.removeSubrange(1...256)
                    droppedSteps += 256
                }
                if let issue = serviceMedia() { return finish(issue) }
                try dispatchInput(trace, record: record)
                if let result = observeDrawing(trace) { return result }
            }
            return terminalResult(limit: limit)
        }

        /// True when a wait or callback consumed this turn without reading an instruction.
        private mutating func advanceWait() throws -> Bool {
            if profile.savedStopLabel == "@@!Imo_MesWaitAutoOnStop", autoWaitClicksRemaining > 0,
               probe.phase == .waitingForEvent, probe.stopCallbackFrameDepth == nil,
               probe.stopCallback == (try? probe.program.label("@@!Imo_MesWaitAutoOnStop")) {
                try probe.dispatchStopCallback(click: true)
                autoWaitClicksRemaining -= 1
                return true
            }
            if (restoringWait || advancingMovieWait), probe.timerReturn == nil,
               try !probe.dispatchDueTimer() {
                if probe.phase == .waiting, let remaining = probe.clickWaitRemaining, remaining >= 0 {
                    let ticks = min(remaining, max(0, probe.ticksUntilTimer ?? remaining))
                    try probe.advanceClickWait(ticks: ticks)
                    try probe.advancePlacementClock(ticks: ticks)
                    if restoringWait { advancedSavedWait += ticks }
                    return true
                }
                restoringWait = false
                advancingMovieWait = false
            }
            if movieDecoded, let remaining = probe.movieStopRemaining, probe.timerReturn == nil {
                if try probe.dispatchDueTimer() {
                    return true
                }
                if remaining > 0 {
                    let ticks = min(remaining, probe.ticksUntilTimer ?? remaining)
                    try probe.advancePlacementClock(ticks: ticks)
                } else {
                    try probe.dispatchStopCallback()
                }
                return true
            }
            return false
        }

        private mutating func serviceMedia() -> String? {
            if let request = probe.soundPlaybackRequest, let decodeSound {
                do {
                    try decodeSound(request, probe.takePendingPlaybackSeek())
                    try probe.acknowledgeSoundPlayback()
                    decodedSounds += 1
                } catch {
                    return "saved_sound_host: \(error)"
                }
            }
            if let request = probe.moviePlaybackRequest, let decodeMovie {
                do {
                    try probe.acknowledgeMoviePlayback(durationTicks: decodeMovie(request))
                    movieDecoded = true
                } catch {
                    return "saved_movie_host: \(error)"
                }
            }
            return nil
        }

        private mutating func dispatchInput(_ trace: ScriptTrace, record: ScriptRecord) throws {
            if movieDecoded, trace.command == "wait", probe.phase == .waiting,
               let ticks = probe.clickWaitRemaining, (0...600_000).contains(ticks) {
                advancingMovieWait = true
            }
            if trace.action == "stop_callback_wait_candidate",
               record.fields.first?.raw == "@@!Imo_MesWaitTextOnStop", let drawScene {
                var presented = probe
                if try presented.commitHeadlessMessageOutput() {
                    do {
                        textDraw = try drawScene(presented, .scene).0
                        if textDraw?.status == .inferred {
                            try presented.dispatchStopCallback()
                            probe = presented
                        }
                    } catch {
                        textDraw = .init(status: .unsupported, issue: String(describing: error))
                    }
                } else if probe.storage.messages.values.allSatisfy({ $0.pendingOutput.isEmpty }) {
                    // Let the script's EOT query observe the already drained queues.
                    try probe.dispatchStopCallback()
                }
            }
            if autoWaitClicksRemaining > 0, trace.action == "stop_callback_wait_candidate",
               record.fields.first?.raw == "@@!Imo_MesWaitAutoOnStop" {
                try probe.dispatchStopCallback(click: true)
                autoWaitClicksRemaining -= 1
            }
            if dialogueClicksRemaining > 0, trace.action == "timed_stop_callback_wait_candidate",
               record.fields.first?.raw == "@@!Imo_ClickWait" {
                try probe.advanceTimedStop(ticks: 0)
                if probe.phase == .waitingForEvent {
                    try probe.dispatchStopCallback(click: true)
                    dialogueClicksRemaining -= 1
                }
            }
            if clickPending, movieDecoded, trace.command == "clk", probe.phase == .waiting {
                try probe.completeClickWait()
                clickPending = false
            }
        }

        private mutating func observeDrawing(_ trace: ScriptTrace) -> SavedCalculationContinuation? {
            switch trace.action {
            case "effect_fade_in_request_candidate":
                sampleTransition()
            case "effect_capture_request_candidate":
                guard let drawScene, let priority = probe.storage.effectCapturePriority else { return nil }
                do {
                    let (receipt, surface) = try drawScene(probe, .capture(priority))
                    captureDraw = receipt
                    if receipt.status == .inferred, let surface, !surface.isEmpty,
                       surface.count <= 16 * 1024 * 1024 {
                        probe.bindReplayEffectSurface(surface)
                        return nil
                    }
                } catch {
                    captureDraw = .init(status: .unsupported, issue: String(describing: error))
                }
                return finish("saved_effect_capture_requires_surface_binding")
            case "draw_request_candidate":
                if probe.storage.drawRequestCount == 1, previewDraw == nil, let drawPreview {
                    do {
                        previewDraw = try drawPreview()
                        if previewDraw?.status == .inferred {
                            probe.consumeReplayDrawRequest()
                            return nil
                        }
                    } catch {
                        previewDraw = .init(status: .unsupported, issue: String(describing: error))
                    }
                }
                if previewDraw?.status == .inferred, acknowledgedSceneDraws < 32,
                   probe.storage.drawRequestCount == 1, let drawScene {
                    do { sceneDraw = try drawScene(probe, .scene).0 }
                    catch { sceneDraw = .init(status: .unsupported, issue: String(describing: error)) }
                    if sceneDraw?.status == .inferred {
                        acknowledgedSceneDraws += 1
                        probe.consumeReplayDrawRequest()
                        return nil
                    }
                }
                var result = finish("saved_draw_requires_restored_scene")
                result.pendingDrawCount = probe.storage.drawRequestCount
                return result
            default:
                break
            }
            return nil
        }

        private mutating func sampleTransition() {
            guard probe.savedOverlapPreviewSurface != nil,
                  let priority = probe.storage.effectCapturePriority,
                  let duration = probe.storage.fadeInDuration, let drawScene else { return }
            captureDraw?.transitionMidpointSHA256 = nil
            captureDraw?.transitionEndpointSHA256 = nil
            captureDraw?.issueForTransitionPreview = nil
            let matchingPriorities = probe.storage.fadeInPriority == priority
            // The shipped move-mode table maps "linear" to 1.
            // Treat 100-power linear timing as a candidate mapping only.
            let linear = probe.storage.fadeTiming?.mode == 1 && probe.storage.fadeTiming?.power == 100
            let midpoint = duration / 2
            let sampleDuration = linear ? UInt32(duration) : 2
            let sampleMidpoint = linear ? UInt32(midpoint) : 1
            captureDraw?.transitionTiming = .init(duration: duration,
                mode: probe.storage.fadeTiming?.mode, power: probe.storage.fadeTiming?.power,
                capturePriority: priority, fadePriority: probe.storage.fadeInPriority,
                sampleTicks: linear && matchingPriorities ? [0, midpoint, duration] : nil,
                sampleTimingStatus: linear && matchingPriorities ? .inferred : .notTested)
            guard matchingPriorities else {
                captureDraw?.issueForTransitionPreview = "saved_overlap_priority_mismatch"
                return
            }
            do {
                let preview = try drawScene(probe, .overlapSample(priority, elapsed: sampleMidpoint, duration: sampleDuration)).0
                if preview.status == .inferred {
                    captureDraw?.transitionMidpointSHA256 = preview.transitionMidpointSHA256
                    let endpoints = try [UInt32(0), sampleDuration].map {
                        try drawScene(probe, .overlapSample(priority, elapsed: $0, duration: sampleDuration)).0
                    }
                    if endpoints.allSatisfy({ $0.status == .inferred }),
                       let start = endpoints[0].transitionMidpointSHA256,
                       let end = endpoints[1].transitionMidpointSHA256 {
                        captureDraw?.transitionEndpointSHA256 = [start, end]
                    } else {
                        captureDraw?.issueForTransitionPreview = "saved_overlap_endpoint_incomplete"
                    }
                } else {
                    captureDraw?.issueForTransitionPreview = preview.issue ?? "saved_overlap_preview_incomplete"
                }
            } catch {
                captureDraw?.issueForTransitionPreview = String(describing: error)
            }
        }

        private func finish(_ reason: String, waitRemaining: Int32? = nil) -> SavedCalculationContinuation {
            let records = probe.program.document.records
            let next = records.indices.contains(probe.pc) ? records[probe.pc].location : nil
            return .init(
                steps: steps, nextLocation: next, stopReason: reason, waitRemaining: waitRemaining,
                simulatedSavedWaitTicks: savedWait.map { _ in advancedSavedWait },
                previewDraw: previewDraw, sceneDraw: sceneDraw, frozenSceneDraw: frozenSceneDraw,
                captureDraw: captureDraw, textDraw: textDraw,
                omittedStepCount: droppedSteps == 0 ? nil : droppedSteps, consumedInput: consumedInput,
                decodedSoundRequestCount: decodeSound.map { _ in decodedSounds }
            )
        }

        private func terminalResult(limit: Int) -> SavedCalculationContinuation {
            if probe.phase == .waitingForMedia, probe.soundPlaybackRequest != nil {
                return finish("saved_sound_requires_media_host")
            }
            if probe.phase == .waitingForMedia, probe.moviePlaybackRequest != nil {
                return finish("saved_movie_requires_media_host")
            }
            if probe.phase == .waitingForEvent { return eventResult() }
            if probe.phase == .waiting {
                return finish("waiting_for_input_or_timer", waitRemaining: probe.clickWaitRemaining)
            }
            return finish(probe.stopReason ?? (steps.count + droppedSteps == limit ? "calculation_probe_step_limit" : "script_end"))
        }

        private func eventResult() -> SavedCalculationContinuation {
            let finalRecords = probe.program.document.records
            let callback = probe.stopCallback
            let kind: String
            let remainingClicks: Int?
            if let callback, callback == (try? probe.program.label("@@!Imo_ClickWait")) {
                kind = "dialogue_click"
                remainingClicks = dialogueClicksRemaining
            } else if let callback, callback == (try? probe.program.label("@@!Imo_MesWaitAutoOnStop")) {
                kind = "message_auto_wait"
                remainingClicks = autoWaitClicksRemaining
            } else if let callback, callback == (try? probe.program.label("@@!Imo_MesWaitTextOnStop")) {
                kind = "message_output_wait"
                remainingClicks = nil
            } else {
                kind = "unclassified_callback"
                remainingClicks = nil
            }
            let callbackLocation = callback.flatMap { finalRecords.indices.contains($0) ? finalRecords[$0].location : nil }
            var eventFrame: SavedDisplayDraw?
            var advancedEventFrame: SavedDisplayDraw?
            if let drawScene, let eventSampleTicks {
                func sample(_ machine: ScriptMachine) -> SavedDisplayDraw {
                    do { return try drawScene(machine, .scene).0 }
                    catch { return .init(status: .unsupported, issue: String(describing: error)) }
                }
                eventFrame = sample(probe)
                var advanced = probe
                advanced.advanceVisualClock(ticks: eventSampleTicks)
                advancedEventFrame = sample(advanced)
            }
            var result = finish("waiting_for_script_event", waitRemaining: probe.timedStopRequest?.duration)
            result.eventWait = .init(kind: kind, callbackLocation: callbackLocation, remainingReplayClicks: remainingClicks)
            result.eventFrame = eventFrame
            result.advancedEventFrame = advancedEventFrame
            result.eventSampleTicks = eventSampleTicks
            return result
        }
    }
}
