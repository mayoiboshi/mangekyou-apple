import Foundation

/// Window fast-forward follows the live VM. Only the clock is virtual:
/// commands, labels, media duration, choices and system data remain native.
package struct SecondForward: Sendable {
    package enum Boundary: String, Sendable {
        case choice, title, unread, stopped, textInput, menu, save, finished, sample
    }
    private struct Playback: Sendable {
        var start: Int64
        let duration: Int32
        let source: ScriptLocation
        let step: Int
        let loops: Int32

        func position(_ tick: Int64) -> Int32? {
            let elapsed = max(0,tick-start)
            let count = elapsed / Int64(duration)
            if loops >= 0 && count > loops { return nil }
            return Int32(elapsed % Int64(duration))
        }
    }
    private var tracks: [UInt64:Playback] = [:]
    private var durations = [String:Int32]()
    private let directory: SafeDirectory
    private let chinese: Bool
    private let onlyRead: Bool
    package private(set) var messages = 0
    package private(set) var starts = 0
    package private(set) var transitions = 0
    private var lastTransitionStep = -1
    package private(set) var movies: [String] = []
    package private(set) var commands = 0
    package private(set) var visits = Set<String>()
    package private(set) var readKeys = Set<String>()
    private var sampledStep = -1
    private var iterations = 0
    private var firstStep = 0

    package init(machine: inout ScriptMachine, directory: SafeDirectory,
                 onlyRead: Bool, positions: [UInt64:Double]) throws {
        guard machine.storage.isTitle02, machine.isResearchMessageAutoWait,
              !machine.isWaitingForStoryChoice, !machine.isDialogueWindowHidden,
              machine.phaseAfterSavedAudioStarts == nil else {
            throw ResourceError.rejected("second_fast_requires_dialogue")
        }
        self.directory = directory
        self.onlyRead = onlyRead
        chinese = machine.repository?.secondLocalization != nil
        firstStep = machine.playbackStatus.steps
        machine.stopDialoguePlaybackMode()
        for (handle,object) in machine.storage.soundChannels where object.playing {
            guard let source = object.resource, let step = object.playbackStartStep else {
                throw ResourceError.rejected("second_fast_running_source")
            }
            let duration = try length(source)
            let position = min(Double(duration-1), max(0,(positions[handle] ?? 0)*1000))
            tracks[handle] = Playback(start:machine.researchVisualTicks-Int64(position),
                                     duration:duration, source:source, step:step, loops:object.loopRequest ?? 0)
        }
    }

    private mutating func length(_ source: ScriptLocation) throws -> Int32 {
        if let value = durations[source.sourceSHA256] { return value }
        guard source.byteOffset == 0, source.rangeSHA256 == source.sourceSHA256,
              (1...64*1024*1024).contains(source.byteLength), durations.count < 16_000 else {
            throw ResourceError.rejected("second_forward_media_bound")
        }
        let data = try directory.read(source.sourceFile,limit:64*1024*1024)
        guard data.count == source.byteLength, data.sha256Hex == source.sourceSHA256 else {
            throw ResourceError.rejected("second_forward_media_identity")
        }
        let result: Int32
        switch source.sourceSHA256 {
        case "625776718ddb6f924876016ca263485f4681036df38703fc5e8120ec2dab17e7": result = 7041
        case SecondLocalization.originalMovie: result = chinese ? 84375 : 85183
        case "8e5b4fd237334e4e97d911db6534809e6cac09bff847e2f13addf2fbb8f02ca5": result = 888
        case "b73e95fd922799e66dd3cfc48b25a3a0f6a92180668e14a47e57b74da746bf29": result = 290
        case "cf8371aa6e3a0bbd8d89f81513324fe9ca71746c69107e3f269c4df2f6015111": result = 1996
        default:
            let extent = try ScriptMovieHeader.vorbisFrameExtent(data)
            guard let value = Int32(exactly:(Double(Float(extent.seconds))*1000).rounded(.toNearestOrEven)),
                  (1...600_000).contains(value) else { throw ResourceError.rejected("second_forward_duration") }
            result = value
        }
        durations[source.sourceSHA256] = result
        return result
    }

    private mutating func media(_ machine: inout ScriptMachine) throws {
        if let request = machine.moviePlaybackRequest {
            let duration = try length(request.resource)
            movies.append(chinese && request.resource.sourceSHA256 == SecondLocalization.originalMovie
                          ? SecondLocalization.movieSHA : request.resource.sourceSHA256)
            try machine.acknowledgeMoviePlayback(durationTicks:duration)
        } else if let source = machine.soundPlaybackRequest, let channel = machine.soundPlaybackChannel,
                  let step = machine.pendingSoundPlaybackStartStep {
            let duration = try length(source)
            let now = machine.researchVisualTicks
            let offset: Int32
            if let seconds = machine.takePendingPlaybackSeekSeconds() {
                guard let seek = Int32(exactly:(seconds*1000).rounded(.down)) else {
                    throw ResourceError.rejected("second_forward_seek")
                }
                offset = seek
            } else if let seek = machine.takePendingPlaybackSeek() {
                offset = seek
            } else if machine.soundPlaybackPreservesPosition {
                guard let track = tracks[channel], track.source == source, let at = track.position(now) else {
                    throw ResourceError.rejected("second_forward_position")
                }
                offset = at
            } else { offset = 0 }
            guard (0..<duration).contains(offset) else { throw ResourceError.rejected("second_forward_outside_media") }
            tracks[channel] = Playback(start:now-Int64(offset),duration:duration,source:source,
                                       step:step,loops:machine.soundPlaybackRepeatCount)
            try machine.acknowledgeSoundPlayback(durationMilliseconds:machine.soundPlaybackIsStream ? duration : nil)
            starts += 1
        } else { throw ResourceError.rejected("second_forward_media") }
    }

    private mutating func wait(_ machine: inout ScriptMachine, stop: Bool, preview: Bool) throws -> Boundary? {
        if let remaining = machine.movieStopRemaining {
            if remaining > 0 { try machine.advancePlacementClock(ticks:min(remaining,machine.ticksUntilTimer ?? remaining)) }
            else { try machine.dispatchStopCallback() }
        } else if machine.isWaitingForStoryChoice { return .choice }
        else if machine.canStartFromTitle { return .title }
        else if machine.playbackStatus.currentLocation?.sourceSHA256 == SecondTitleProfile.memorySHA &&
            machine.playbackStatus.currentLocation?.lineNumber == 16 { return .menu }
        else if let timed = machine.timedStopRequest, timed.duration >= 0 {
            let delta = min(timed.duration,machine.ticksUntilTimer ?? timed.duration)
            try machine.advanceTimedStop(ticks:delta)
            try machine.advancePlacementClock(ticks:delta)
        } else if let voice = machine.dialogueVoiceWaitChannel {
            if let handle = machine.activeStreamPlaybackSnapshots.keys.first(where:{ ScriptMachine.streamSaveChannelIndex($0)==voice }) {
                guard let track = tracks[handle], track.loops == 0, let live = machine.storage.soundChannels[handle],
                      live.resource == track.source, live.playbackStartStep == track.step else {
                    throw ResourceError.rejected("second_forward_voice")
                }
                let time = max(0,track.start+Int64(track.duration)-machine.researchVisualTicks)
                let delta = min(Int32(clamping:time),machine.ticksUntilTimer ?? .max)
                try machine.advancePlacementClock(ticks:delta)
                if delta < time { return nil }
                machine.acknowledgeSoundCompletion(channel:handle,playbackStartStep:track.step)
            }
            try machine.dispatchStopCallback()
        } else if try machine.commitHeadlessMessageOutput() {
            try machine.dispatchStopCallback()
        } else if machine.hasScopedStop {
            if machine.isResearchMessageAutoWait {
                if stop { return .stopped }
                if onlyRead && !machine.currentStoryDialogueWasRead { return .unread }
                if preview && sampledStep != machine.playbackStatus.steps {
                    sampledStep = machine.playbackStatus.steps
                    return .sample
                }
                if let location = machine.researchCurrentStoryDialoguePosition {
                    visits.insert(location.sourceFile)
                    let key = ObservedDialogueReadHistory.key(for:location)
                    if !machine.observedReadDialogueKeys.contains(key) { readKeys.insert(key) }
                }
                messages += 1
            }
            try machine.dispatchStopCallback(click:true)
        } else { throw ResourceError.rejected("second_forward_unhandled_stop") }
        return nil
    }

    package mutating func advance(_ machine: inout ScriptMachine, stop: Bool, preview: Bool) throws -> Boundary? {
        iterations += 1
        commands = machine.playbackStatus.steps-firstStep
        guard iterations < 1_000_000, commands <= 32_000_000 else {
            throw ResourceError.rejected("second_forward_budget")
        }
        if try machine.dispatchDueTimer() { return nil }
        switch machine.phase {
        case .ready:
            try machine.run(stepQuota:2_048)
            // Normal playback drains the 256-entry queue at every host
            // handoff. Fast-forward keeps the VM for many handoffs, so
            // audit each batch before the next VM slice can fill it.
            if !machine.streamChannelTransitions.isEmpty {
                let (batch,omitted) = machine.takeStreamChannelTransitions()
                guard omitted == 0 else { throw ResourceError.rejected("second_fast_stream_queue") }
                for item in batch {
                    guard item.step > lastTransitionStep, item.step <= machine.executedSteps else {
                        throw ResourceError.rejected("second_fast_stream_transition_order")
                    }
                    lastTransitionStep = item.step
                }
                transitions += batch.count
            }
        case .waiting:
            guard let remaining = machine.clickWaitRemaining else { throw ResourceError.rejected("second_forward_wait") }
            if remaining == -1 {
                if stop { return .stopped }
                try machine.completeIndefiniteClickWait()
            } else {
                let ticks = min(remaining,machine.ticksUntilTimer ?? remaining)
                try machine.advanceClickWait(ticks:ticks)
                try machine.advancePlacementClock(ticks:ticks)
            }
        case .waitingForEvent: return try wait(&machine,stop:stop,preview:preview)
        case .waitingForMedia: try media(&machine)
        case .waitingForSoundPosition:
            guard let r=machine.soundPositionRequest,let track=tracks[r.channel],
                  track.source==r.source,track.step==r.playbackStep else {
                throw ResourceError.rejected("second_fast_position_identity")
            }
            try machine.acknowledgeSoundPosition(track.position(machine.researchVisualTicks) ?? track.duration,for:r)
        case .waitingForSoundSeek:
            guard let r=machine.soundSeekRequest,var track=tracks[r.channel],track.source==r.source,
                  track.step==r.playbackStep,(0..<track.duration).contains(r.milliseconds) else {
                throw ResourceError.rejected("second_fast_seek_identity")
            }
            track.start=machine.researchVisualTicks-Int64(r.milliseconds)
            tracks[r.channel]=track
            try machine.acknowledgeSoundSeek(r)
        case .waitingForSoundSwap:
            guard let r=machine.soundSwapRequest else { throw ResourceError.rejected("second_fast_swap") }
            let a=tracks[r.first]
            tracks[r.first]=tracks[r.second]
            tracks[r.second]=a
            try machine.acknowledgeSoundSwap(r)
        case .waitingForSoundFilter:
            guard let r=machine.soundFilterRequest else { throw ResourceError.rejected("second_fast_filter") }
            try machine.acknowledgeSoundFilter(r)
        case .waitingForTextInput: return .textInput
        case .waitingForPrimarySave: return .save
        case .waitingForSystemTask: return .menu
        case .finished: return .finished
        case .stopped: throw ResourceError.rejected(machine.stopReason ?? "second_forward_script_stopped")
        default: throw ResourceError.rejected("second_forward_unsupported_"+machine.phase.rawValue)
        }
        return nil
    }

    /// Resume only instances still live at the final simulated time. A
    /// previous voice must not restart after advancing past its natural end.
    package func handoff(_ machine: inout ScriptMachine) throws {
        guard machine.savedAudioStarts.isEmpty, machine.phaseAfterSavedAudioStarts==nil,
              machine.soundPlaybackRequest==nil else { throw ResourceError.rejected("second_forward_busy_audio") }
        let tick=machine.researchVisualTicks
        for handle in machine.activeSoundChannels.sorted() {
            guard var sound=machine.storage.soundChannels[handle],let playback=sound.playbackStartStep,
                  let track=tracks[handle],track.source==sound.resource,track.step==playback else {
                throw ResourceError.rejected("second_forward_active_identity")
            }
            guard let current=track.position(tick) else {
                machine.acknowledgeSoundCompletion(channel:handle,playbackStartStep:playback)
                continue
            }
            sound.volumeChangePending=false
            sound.volumeControlToken=nil
            sound.volumeControlPlaybackStep=nil
            sound.volumeDuration=0
            sound.volumeDelay=0
            sound.stoppedStreamVolumeBaseline=nil
            sound.stoppedStreamVolumeDelayFrames=nil
            sound.savedVolumeRampTarget=nil
            sound.panChangePending=false
            sound.panControlToken=nil
            sound.panControlPlaybackStep=nil
            sound.savedPanBaseline=nil
            sound.savedPanDelayOperands=nil
            if let pan=sound.panRequest { sound.panRequest=(pan.position,0,0) }
            if track.loops>0 { sound.loopRequest=track.loops-Int32((tick-track.start)/Int64(track.duration)) }
            sound.seekSecondsRequest=nil
            sound.seekRequest=current
            machine.storage.soundChannels[handle]=sound
            machine.savedAudioStarts.append(handle)
        }
        if !machine.savedAudioStarts.isEmpty {
            machine.phaseAfterSavedAudioStarts=machine.phase
            machine.startNextSavedAudio()
        }
    }
}
