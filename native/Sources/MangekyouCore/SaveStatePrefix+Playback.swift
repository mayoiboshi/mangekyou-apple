import Foundation

extension SaveStatePrefix {
    /// Experimental slots have no live direct-buffer snapshot. Set the
    /// reader's reload-bypass byte so the donor cannot start an old sound.
    func bypassingDonorDirectReloads(in state: Data) -> Data {
        var result = state
        for entry in dsndReferences where entry.directReloadRequested == true {
            result[result.startIndex + entry.record.decodedOffset + 0x11] = 1
        }
        return result
    }

    /// The writer has no direct-buffer snapshot; never silently discard one.
    static func validateNoLiveDirectSounds(_ storage: ScriptStorage) throws {
        let activeDirectCount = storage.soundChannels.filter {
            !ScriptStorage.isStreamHandle($0.key) && $0.value.playing
        }.count
        guard activeDirectCount == 0 else {
            throw ResourceError.rejected("saved_direct_sound_live_state_unsupported: count=\(activeDirectCount)")
        }
    }

    func replacingLiveDirectBank(in state: Data, storage: ScriptStorage,
                                 catalog: ScriptModuleCatalog) throws -> Data {
        let count = Int(storage.directSoundChannelCount)
        guard (1...16).contains(count), soundOffset >= 0,
              ssndBankOffset >= soundOffset + 12, ssndBankOffset <= state.count else {
            throw ResourceError.rejected("saved_direct_bank_outside_profile")
        }
        // 0x59feae writes version 10 and separate volume, mode and filename.
        // The native status query at 0x59f6a4 reads the buffer and play flags.
        let active = storage.soundChannels.filter { !ScriptStorage.isStreamHandle($0.key) && $0.value.playing }
        guard active.keys.allSatisfy({ handle in
            guard let index = ScriptStorage.directSoundIndex(handle) else { return false }
            return index < storage.directSoundChannelCount && storage.directSoundChannels[handle]?.resource != nil
        }) else { throw ResourceError.rejected("saved_direct_playback_identity_missing") }

        var bank = Data("dsnd\0\0\0\0".utf8)
        withUnsafeBytes(of: Int32(count).littleEndian) { bank.append(contentsOf: $0) }
        for index in 0..<count {
            let handle = ScriptStorage.directSoundHandle(index)
            let channel = storage.directSoundChannels[handle] ?? .init()
            guard (0...256).contains(channel.volume), (0...31).contains(channel.volumeType) else {
                throw ResourceError.rejected("saved_direct_controls_outside_profile")
            }
            var mode: UInt8 = 0
            var filename = Data()
            if let source = channel.resource {
                guard let name = channel.resourceName, !name.isEmpty, !name.contains("\0"),
                      let bytes = name.data(using: .utf16LittleEndian), bytes.count <= 8192 else {
                    throw ResourceError.rejected("saved_direct_name_unresolved")
                }
                try validateResourceName(name, channel: index, resource: source, catalog: catalog, bank: "direct")
                filename = bytes
                mode = 1
                if let playing = active[handle] {
                    guard source == playing.resource, playing.playbackStartStep != nil,
                          [-1, 0].contains(playing.loopRequest ?? 0) else {
                        throw ResourceError.rejected("saved_direct_playback_state_outside_profile")
                    }
                    mode = playing.loopRequest == -1 ? 3 : 2
                }
            }
            // Channel reset clears the 0x56-byte record. The admitted l
            // profile uses the default load option and bypasses no reloads.
            var record = Data(repeating: 0, count: 86)
            for (offset, value) in [(0, Int32(10)), (4, channel.volume), (9, channel.volumeType)] {
                withUnsafeBytes(of: value.littleEndian) { record.replaceSubrange(offset..<offset + 4, with: $0) }
            }
            record[8] = mode
            bank.append(record)
            withUnsafeBytes(of: Int16(filename.count / 2).littleEndian) { bank.append(contentsOf: $0) }
            bank.append(filename)
        }
        var result = state
        result.replaceSubrange((result.startIndex + soundOffset)..<(result.startIndex + ssndBankOffset), with: bank)
        let reader = try SaveReaderCursor(threadState: result)
        let rebuilt = try SaveStatePrefix(state: result, after: reader)
        guard rebuilt.dsndCount == count, rebuilt.ssndBankOffset == soundOffset + bank.count else {
            throw ResourceError.rejected("saved_direct_bank_roundtrip_shape")
        }
        return result
    }

    /// Only names present in the saved bank are candidates. Missing or invalid
    /// entries remain unknown rather than being synthesized as empty strings.
    func savedStreamNameCandidates(in state: Data) -> [Int32: String] {
        savedStreamStringCandidates(in: state, fieldIndex: 0)
    }

    func savedStreamFilterCandidates(in state: Data) -> [Int32: String] {
        savedStreamStringCandidates(in: state, fieldIndex: 1)
    }

    func savedDirectNameCandidates(in state: Data) -> [Int: String] {
        var names: [Int: String] = [:]
        for (index, entry) in dsndReferences.enumerated() where entry.directReloadRequested == true {
            guard let field = entry.strings.first, (1...8192).contains(field.length),
                  let text = try? field.utf16Text(in: state), !text.contains("\0") else { continue }
            names[index] = text
        }
        return names
    }

    private func savedStreamStringCandidates(in state: Data, fieldIndex: Int) -> [Int32: String] {
        var result: [Int32: String] = [:]
        for (index, entry) in ssndReferences.prefix(32).enumerated() {
            guard let stream = entry.streamChannel, stream.rawMode <= 3,
                  entry.strings.indices.contains(fieldIndex), entry.strings[fieldIndex].length <= 16_384,
                  let text = try? entry.strings[fieldIndex].utf16Text(in: state), text.utf8.count <= 8192 else { continue }
            result[Int32(index)] = text
        }
        return result
    }

    /// Rebuild the stream bank from the live channel table when the host has
    /// supplied the configured channel count. The original writer emits one
    /// 0x83-byte record and two strings per channel index; a donor with a
    /// shorter ssnd bank cannot represent later live channels.
    private func validateResourceName(_ name: String, channel: Int, resource: ScriptLocation,
                                      catalog: ScriptModuleCatalog, bank: String = "stream") throws {
        let resolved: ScriptModuleReference
        do { resolved = try catalog.resolve(name) }
        catch ResourceError.rejected("module_not_in_catalog") {
            if let packRange = resource.sourceFile.range(of: ".pack/"),
               let physicalName = try? ScriptModuleCatalog.key(String(resource.sourceFile[packRange.upperBound...])),
               let requestedName = try? ScriptModuleCatalog.key(name), physicalName == requestedName {
                return
            }
            let sourceSHA256 = resource.sourceSHA256
            let sourceFileSHA256 = Data(resource.sourceFile.utf8).sha256Hex
            let rangeSHA256 = resource.rangeSHA256
            let offset = resource.byteOffset
            let length = resource.byteLength
            throw ResourceError.rejected("saved_\(bank)_name_not_in_catalog:channel=\(channel):name_sha256=\(Data(name.utf8).sha256Hex):source_sha256=\(sourceSHA256):source_file_sha256=\(sourceFileSHA256):range_sha256=\(rangeSHA256):offset=\(offset):length=\(length)")
        }
        guard resolved.sourceFile.utf8.elementsEqual(resource.sourceFile.utf8),
              resolved.sourceSHA256 == resource.sourceSHA256 else {
            throw ResourceError.rejected("saved_\(bank)_write_name_source_mismatch")
        }
    }

    private func replacingLiveStreamBank(in state: Data, storage: ScriptStorage,
                                         catalog: ScriptModuleCatalog, positions: [Int32: Int32],
                                         streamSeeks: [Int32: ScriptMachine.SavedStreamSeekSample],
                                         streamPans: [Int32: ScriptMachine.SavedStreamPanSample],
                                         streamVolumes: [Int32: ScriptMachine.SavedDelayedVolumeSample],
                                         streamRepeats: [Int32: ScriptMachine.SavedFiniteRepeatSample],
                                         channelCount: Int, allowLogReverb: Bool,
                                         allowMenuReverb: Bool) throws -> Data {
        guard channelCount == Int(ScriptStorage.streamChannelCount),
              channelCount > 0, channelCount <= 32,
              ssndBankOffset >= 0, nextDecodedOffset >= ssndBankOffset,
              nextDecodedOffset <= state.count else {
            throw ResourceError.rejected("saved_stream_bank_rebuild_outside_profile")
        }
        guard !storage.unknownStreamFieldsOnRestore else {
            throw ResourceError.rejected("saved_stream_bank_unknown_fields")
        }
        guard !storage.activeStreamFilterApplicationUnverified else {
            throw ResourceError.rejected("saved_stream_filter_application_unverified")
        }

        let activeChannels = Set(storage.soundChannels.compactMap { handle, channel -> Int32? in
            guard channel.playing else { return nil }
            return ScriptStorage.streamChannelIndex(handle)
        })
        guard activeChannels.allSatisfy({ (0..<channelCount).contains(Int($0)) }),
              Set(positions.keys) == activeChannels else {
            throw ResourceError.rejected(
                "saved_stream_write_position_coverage: live=\(activeChannels.sorted()) supplied=\(positions.keys.sorted())")
        }

        func appendInt16(_ value: Int16, to data: inout Data) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        func appendInt32(_ value: Int32, to data: inout Data) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        func replaceInt32(_ value: Int32, at offset: Int, in data: inout Data) {
            let bytes = withUnsafeBytes(of: value.littleEndian) { Data($0) }
            data.replaceSubrange(offset..<(offset + 4), with: bytes)
        }
        func appendText(_ value: String, to data: inout Data) throws {
            guard value.utf8.count <= 8192,
                  let units = Int16(exactly: value.utf16.count),
                  let encoded = value.data(using: .utf16LittleEndian) else {
                throw ResourceError.rejected("saved_stream_write_string_limit")
            }
            appendInt16(units, to: &data)
            data.append(encoded)
        }
        func sourceName(for channel: ScriptStorage.SoundChannel, index: Int) throws -> String {
            let filter = channel.filterRequest ?? ""
            let empty = filter.isEmpty && channel.filterChainCandidateText == nil
            let nonLoopMenu = (channel.loopRequest ?? 0) == 0 &&
                ScriptStorage.matchesMenuReverb(index: index, name: channel.requestedSourceName,
                                                source: channel.resource, filter: filter)
            let loopMenu = channel.loopRequest == -1 &&
                ScriptStorage.matchesMenuLoopReverb(index: index, name: channel.requestedSourceName,
                                                    source: channel.resource, filter: filter)
            let menuReverb = allowMenuReverb && (nonLoopMenu || loopMenu)
            let observedReverb = (allowLogReverb || menuReverb) && channel.resource != nil &&
                channel.filterChainCandidateText?.utf8.elementsEqual(filter.utf8) == true &&
                ScriptStorage.isObservedLogReverb(filter)
            guard channel.requestedSourceNameKnown, channel.filterRequestKnown,
                  channel.volumeFilterCandidate == nil, empty || observedReverb else {
                throw ResourceError.rejected("saved_stream_write_name_or_filter_unobserved")
            }
            guard let resource = channel.resource else {
                if channel.playing { throw ResourceError.rejected("saved_stream_live_channel_outside_profile") }
                guard let name = channel.requestedSourceName, !name.isEmpty else { return "" }
                // An idle stream bank entry retains the last requested spelling
                // even when it has no currently loaded resource. Validate its
                // path shape, but do not require an asset copy merely to preserve
                // this dormant name in the save slot.
                _ = try ScriptModuleCatalog.key(name)
                return name
            }
            guard let name = channel.requestedSourceName, !name.isEmpty else {
                throw ResourceError.rejected("saved_stream_write_name_unobserved")
            }
            try validateResourceName(name, channel: index, resource: resource, catalog: catalog)
            return name
        }
        func liveControlIssue(_ channel: ScriptStorage.SoundChannel, acceptsActivePan: Bool, acceptsDelayedPan: Bool,
                              acceptsDelayedVolume: Bool, acceptsNativeRestartVolume: Bool, preservesStoppedVolume: Bool,
                              preservesStoppedPan: Bool) -> String? {
            var fields: [String] = []
            // Fifth-title 0x583b24 clears +0x518 for a zero-delay ramp.
            // 0x5c3b7f -> 0x5bf9e8 -> 0x583d08 saves the target at +0x4d8.
            // 0x5c39c4..0x5c39e4 starts a new 0 -> target 2000 ms ramp
            // on load. The active ramp's elapsed time is not in the record.
            // Values above unity require the matching measured host sample.
            let activeZeroDelayVolume = channel.playing && channel.resource != nil &&
                channel.playbackStartStep != nil &&
                channel.volumeControlPlaybackStep == channel.playbackStartStep &&
                channel.volumeControlToken != nil && !channel.volumeChangePending &&
                (channel.volumeDelay ?? 0) == 0 && (channel.volumeDuration ?? 0) > 0 &&
                channel.volumeDuration == channel.volumeLastDuration &&
                channel.volume.map { (0...256).contains($0) } == true
            // Also accept a matching observer-confirmed natural completion.
            let completedZeroDelayVolume = !channel.playing && channel.resource != nil &&
                channel.naturalCompletionStep != nil &&
                channel.naturalCompletionStep == channel.playbackStartStep &&
                channel.volumeControlPlaybackStep == channel.playbackStartStep &&
                channel.volumeControlToken != nil && !channel.volumeChangePending &&
                (channel.volumeDelay ?? 0) == 0 && (channel.volumeDuration ?? 0) > 0 &&
                channel.volume.map { (0...256).contains($0) } == true
            // 0x5c3ce4 forwards the volume setter to a loaded player without
            // checking the play flag. A zero-delay setter clears +0x518, so
            // the saved delayed-control gate is zero even if our host has not
            // consumed the request on an already inactive channel.
            let pendingIdleZeroDelayVolume = !channel.playing && channel.resource != nil &&
                channel.volumeChangePending && channel.volumeControlToken == nil &&
                (channel.volumeDelay ?? 0) == 0 && (channel.volumeDuration ?? 0) >= 0 &&
                channel.volume.map { (0...256).contains($0) } == true
            // An immediate pan setter on the loaded player determines the
            // observable pan without requiring an active playback callback.
            let pendingIdleImmediatePan = !channel.playing && channel.resource != nil &&
                channel.panChangePending && channel.panControlToken == nil &&
                channel.panRequest.map { $0.duration == 0 && $0.delay == 0 &&
                    (-256...256).contains($0.position) } == true
            if channel.volumeChangePending && !pendingIdleZeroDelayVolume && !preservesStoppedVolume { fields.append("volume_pending") }
            if channel.panChangePending && !pendingIdleImmediatePan && !preservesStoppedPan { fields.append("pan_pending") }
            let acceptsVolume = completedZeroDelayVolume || activeZeroDelayVolume ||
                acceptsDelayedVolume || acceptsNativeRestartVolume
            if channel.volumeControlToken != nil && !acceptsVolume { fields.append("volume_token") }
            if channel.panControlToken != nil && !acceptsActivePan { fields.append("pan_token") }
            if let duration = channel.volumeDuration, duration != 0 && !pendingIdleZeroDelayVolume && !acceptsVolume { fields.append("volume_duration=\(duration)") }
            if let delay = channel.volumeDelay, delay != 0 && !acceptsDelayedVolume { fields.append("volume_delay=\(delay)") }
            if let request = channel.panRequest {
                if request.duration != 0 && !acceptsActivePan { fields.append("pan_duration=\(request.duration)") }
                if request.delay != 0 && !acceptsDelayedPan { fields.append("pan_delay=\(request.delay)") }
            }
            return fields.isEmpty ? nil : fields.joined(separator: ",")
        }

        var bank = Data("ssnd\0\0\0\0".utf8)
        appendInt32(Int32(channelCount), to: &bank)
        var expectedModes: [Int: UInt8] = [:]
        var expectedNames: [Int: String] = [:]
        var expectedFilters: [Int: String] = [:]
        for index in 0..<channelCount {
            guard case .object(let handle) = try storage.readIndexed("snd", Int32(index)) else {
                throw ResourceError.rejected("saved_stream_channel_handle_unavailable")
            }
            let channel = storage.soundChannels[handle]
            var name = ""
            var filter = ""
            var mode: UInt8 = 0
            var milliseconds: Int32 = 0
            var preciseSeek: Float?
            var repeats: Int32?
            var volume: Int32 = 256
            var volumeControlArgument: Int32 = 0
            var panControlArgument: Int32 = 0
            var selectedVolumeType: Int32 = 0
            var pan: Int32 = 0
            var delayedVolume: (target: Float, duration: Float, frames: Int32)?
            var delayedPan: (targetBits: Int32, durationBits: Int32, frames: Int32)?
            if let channel {
                let activePan = channel.playing && channel.resource != nil &&
                    channel.playbackStartStep != nil && channel.panControlPlaybackStep == channel.playbackStartStep &&
                    channel.panControlToken != nil && !channel.panChangePending
                let activeZeroDelayPan = activePan &&
                    channel.panRequest.map { $0.duration > 0 && $0.delay == 0 &&
                        $0.duration == channel.panLastDuration && (-256...256).contains($0.position) } == true
                let invariantPan = activeZeroDelayPan && channel.panControlIsInvariant &&
                    channel.panInvariantPlaybackStep == channel.playbackStartStep
                // Sample the current pan independently of its delay gate.
                let observedPan = streamPans[Int32(index)].flatMap { sample -> ScriptMachine.SavedStreamPanSample? in
                    guard sample.playbackStep == channel.playbackStartStep,
                          sample.controlToken == channel.panControlToken else { return nil }
                    if sample.remainingFrames != nil {
                        guard activePan, (channel.panRequest?.delay ?? 0) > 0,
                              channel.savedPanDelayOperands != nil else { return nil }
                    } else if !activeZeroDelayPan { return nil }
                    return sample
                }
                let observedVolume = streamVolumes[Int32(index)].flatMap { sample -> ScriptMachine.SavedDelayedVolumeSample? in
                    guard channel.playing, channel.resource != nil, channel.playbackStartStep == sample.playbackStep,
                          channel.volumeControlPlaybackStep == sample.playbackStep, channel.volumeControlToken == sample.controlToken,
                          !channel.volumeChangePending, (channel.volumeDelay ?? 0) > 0,
                          channel.volume.map({ (0...256).contains($0) }) == true else { return nil }
                    return sample
                }
                let nativeRestartVolume = streamVolumes[Int32(index)].map { sample -> Bool in
                    guard let ramp = sample.zeroDelayRestart, channel.playing, channel.resource != nil,
                          let step = channel.playbackStartStep, sample.playbackStep == step,
                          channel.volumeControlPlaybackStep == step, channel.volumeControlToken == sample.controlToken,
                          !channel.volumeChangePending, (channel.volumeDelay ?? 0) == 0,
                          channel.volumeDuration == ramp.duration, channel.volumeLastDuration == ramp.duration,
                          channel.volume == ramp.target,
                          ScriptMachine.SavedDelayedVolumeSample.ZeroDelayRestart.supports(
                              target: ramp.target, duration: ramp.duration),
                          ramp.initialGain == 0, ramp.currentGain.isFinite,
                          (0..<Double(ramp.duration)).contains(ramp.elapsedMilliseconds) else { return false }
                    return true
                } ?? false
                let stoppedVolumeFrames = channel.stoppedStreamVolumeDelayFrames.flatMap { frames -> Int32? in
                    guard !channel.playing, channel.resource != nil, channel.volumeChangePending,
                          channel.volumeControlToken == nil, channel.stoppedStreamVolumeBaseline != nil,
                          (channel.volumeDelay ?? 0) > 0, frames > 0 else { return nil }
                    return frames
                }
                let stoppedPanFrames = channel.stoppedStreamPanDelayFrames.flatMap { frames -> Int32? in
                    guard stoppedVolumeFrames != nil, channel.panChangePending, channel.panControlToken == nil,
                          channel.savedPanBaseline != nil, channel.savedPanDelayOperands != nil,
                          (channel.panRequest?.delay ?? 0) > 0, frames > 0 else { return nil }
                    return frames
                }
                // A fade can issue a pan setter after the same stream has
                // naturally completed. The writer reads current pan at
                // 0x584878, not the target at +0x4f0. They agree for a
                // stationary zero-delay request. Keep its duration at +0x21.
                let stationaryAfterEnd = !channel.playing && channel.resource != nil &&
                    channel.playbackStartStep != nil && channel.naturalCompletionStep == channel.playbackStartStep &&
                    channel.panChangePending && channel.panControlToken == nil &&
                    channel.stoppedStreamPanDelayFrames == nil && channel.savedPanDelayOperands == nil &&
                    channel.panRequest.map {
                        $0.duration > 0 && $0.delay == 0 && $0.duration == channel.panLastDuration &&
                        (-256...256).contains($0.position) && channel.savedPanBaseline == $0.position
                    } == true
                if !channel.playing, channel.panChangePending, let request = channel.panRequest,
                   request.duration > 0, ProcessInfo.processInfo.environment["MANGEKYOU_STOPPED_PAN_AUDIT"] == "1" {
                    let observation = "stopped_pan_sample=\(index) playing=0 start=\(channel.playbackStartStep ?? -1) end=\(channel.naturalCompletionStep ?? -1) source=\(channel.resource?.sourceSHA256 ?? "-") baseline=\(channel.savedPanBaseline ?? -999) target=\(request.position) duration=\(request.duration) delay=\(request.delay) stable=\(stationaryAfterEnd)\n"
                    FileHandle.standardError.write(Data(observation.utf8))
                }
                if (channel.playing || channel.resource != nil),
                   let issue = liveControlIssue(channel,
                                               acceptsActivePan: invariantPan || observedPan != nil || stoppedPanFrames != nil || stationaryAfterEnd,
                                               acceptsDelayedPan: observedPan?.remainingFrames != nil || stoppedPanFrames != nil,
                                               acceptsDelayedVolume: observedVolume != nil || stoppedVolumeFrames != nil,
                                               acceptsNativeRestartVolume: nativeRestartVolume,
                                               preservesStoppedVolume: stoppedVolumeFrames != nil,
                                               preservesStoppedPan: stoppedPanFrames != nil || stationaryAfterEnd) {
                    throw ResourceError.rejected(
                        "saved_stream_live_control_outside_profile: channel=\(index) playing=\(channel.playing) resource=\(channel.resource != nil) \(issue)")
                }
                volume = channel.volume ?? 256
                if let frames = stoppedVolumeFrames ?? observedVolume?.remainingFrames, frames > 0,
                   let baseline = channel.stoppedStreamVolumeBaseline ?? observedVolume?.baselineVolume {
                    let milliseconds = channel.volumeDuration ?? 0
                    let seconds = Float(Double(milliseconds) / 1_000)
                    guard (Double(seconds) * 1_000).rounded(.toNearestOrEven) == Double(milliseconds) else {
                        throw ResourceError.rejected("saved_stream_delayed_volume_duration_precision")
                    }
                    delayedVolume = (Float(volume) / 256, seconds, frames)
                    volume = baseline
                }
                if let frames = stoppedPanFrames ?? observedPan?.remainingFrames, frames > 0,
                   let operands = channel.savedPanDelayOperands {
                    if stoppedPanFrames == nil, delayedVolume != nil,
                       (channel.panRequest?.position != channel.volume || channel.panRequest?.duration != channel.volumeDuration) {
                        throw ResourceError.rejected("saved_stream_delayed_pan_volume_operands_replaced")
                    }
                    delayedPan = (operands.targetBits, operands.durationBits, frames)
                }
                selectedVolumeType = channel.volumeType ?? 0
                guard (0..<32).contains(selectedVolumeType) else {
                    throw ResourceError.rejected("saved_stream_volume_type_outside_profile")
                }
                // FUN_005a0848 stores its duration argument at record +0x08;
                // the selected volume type is a separate manager setting.
                volumeControlArgument = channel.volumeLastDuration
                panControlArgument = channel.panLastDuration
                pan = (stoppedPanFrames == nil ? nil : channel.savedPanBaseline) ??
                    observedPan?.position ?? channel.panRequest?.position ?? 0
                guard (-256...256).contains(pan) else {
                    throw ResourceError.rejected("saved_stream_pan_outside_profile")
                }
                if channel.resource != nil || channel.playing || channel.requestedSourceName != nil {
                    name = try sourceName(for: channel, index: index)
                    filter = channel.filterRequest ?? ""
                } else if !channel.filterRequestKnown || !channel.requestedSourceNameKnown {
                    throw ResourceError.rejected("saved_stream_idle_fields_unobserved")
                }
                if channel.playing {
                    guard let loop = channel.loopRequest, loop >= -1,
                          let position = positions[Int32(index)], position >= 0 else {
                        throw ResourceError.rejected("saved_stream_repeat_count_or_position_unobserved")
                    }
                    let checkpoint = try Self.streamPlaybackCheckpoint(requested: loop,
                        playbackStep: channel.playbackStartStep, position: position, sample: streamRepeats[Int32(index)])
                    if let sample = streamSeeks[Int32(index)] {
                        guard sample.source == channel.resource, sample.playbackStep == channel.playbackStartStep,
                              sample.milliseconds == position,
                              loop <= 0 || streamRepeats[Int32(index)]?.positionMilliseconds ==
                                Int32((Double(sample.seconds) * 1000).rounded(.down)) else {
                            throw ResourceError.rejected("saved_stream_seek_sample_identity_mismatch")
                        }
                        preciseSeek = sample.seconds
                    }
                    repeats = checkpoint.repeats
                    milliseconds = preciseSeek == nil ? checkpoint.position : position
                    mode = loop == -1 ? 3 : 2
                } else if channel.resource != nil {
                    let loop = channel.loopRequest ?? 0
                    guard loop == -1 || loop == 0 else {
                        throw ResourceError.rejected("saved_stream_repeat_count_unobserved")
                    }
                    repeats = loop
                    milliseconds = channel.seekRequest ?? 0
                    mode = 1
                }
            }

            var record = Data(repeating: 0, count: 131)
            replaceInt32(10, at: 0, in: &record)
            replaceInt32(volume, at: 4, in: &record)
            replaceInt32(volumeControlArgument, at: 8, in: &record)
            replaceInt32(panControlArgument, at: 0x21, in: &record)
            record[0x10] = mode
            replaceInt32(selectedVolumeType, at: 0x11, in: &record)
            // The pinned EXE's player constructor sets +0x508/+0x509 to 1;
            // the per-channel initializer clears the record and sets defaults.
            record[0x25] = 1
            record[0x26] = 1
            if mode != 0 {
                record = try StreamChannel.replacingPlayback(
                    in: record, milliseconds: milliseconds, seekSeconds: preciseSeek,
                    repeats: mode >= 2 ? repeats : nil, volume: volume, pan: pan,
                    clearDelayedControls: true)
                if mode == 1, let repeats {
                    replaceInt32(repeats, at: 0x27, in: &record)
                }
            }
            if let delayedVolume {
                replaceInt32(Int32(bitPattern: delayedVolume.target.bitPattern), at: 0x2b, in: &record)
                replaceInt32(Int32(bitPattern: delayedVolume.duration.bitPattern), at: 0x2f, in: &record)
                replaceInt32(delayedVolume.frames, at: 0x33, in: &record)
            }
            if let delayedPan {
                replaceInt32(delayedPan.targetBits, at: 0x37, in: &record)
                replaceInt32(delayedPan.durationBits, at: 0x3b, in: &record)
                replaceInt32(delayedPan.frames, at: 0x3f, in: &record)
            }
            bank.append(record)
            try appendText(name, to: &bank)
            try appendText(filter, to: &bank)
            expectedModes[index] = mode
            expectedNames[index] = name
            expectedFilters[index] = filter
        }

        let oldBankLength = nextDecodedOffset - ssndBankOffset
        guard oldBankLength <= SaveEnvelope.maxFileBytes,
              bank.count <= SaveEnvelope.maxFileBytes - (state.count - oldBankLength) else {
            throw ResourceError.rejected("saved_stream_bank_size_limit")
        }
        var result = state
        result.replaceSubrange((result.startIndex + ssndBankOffset)..<(result.startIndex + nextDecodedOffset),
                               with: bank)
        let reader = try SaveReaderCursor(threadState: result)
        let rebuilt = try SaveStatePrefix(state: result, after: reader)
        guard rebuilt.ssndCount == channelCount,
              rebuilt.nextDecodedOffset == nextDecodedOffset + bank.count - oldBankLength else {
            throw ResourceError.rejected("saved_stream_bank_roundtrip_shape")
        }
        for (index, mode) in expectedModes {
            let entry = rebuilt.ssndReferences[index]
            guard entry.streamChannel?.rawMode == mode, entry.strings.count == 2,
                  try entry.strings[0].utf16Text(in: result)
                    .utf16.elementsEqual(expectedNames[index, default: ""].utf16),
                  try entry.strings[1].utf16Text(in: result)
                    .utf16.elementsEqual(expectedFilters[index, default: ""].utf16) else {
                throw ResourceError.rejected("saved_stream_bank_roundtrip_mismatch")
            }
        }
        return result
    }

    /// Apply host positions for every playing template channel as one update.
    /// Production slot assembly supplies the game's fixed configured channel
    /// count; isolated fixtures can omit it to preserve their short banks.
    func replacingLiveStreams(in state: Data, storage: ScriptStorage, catalog: ScriptModuleCatalog,
                              positions: [Int32: Int32],
                              streamSeeks: [Int32: ScriptMachine.SavedStreamSeekSample] = [:],
                              streamPans: [Int32: ScriptMachine.SavedStreamPanSample] = [:],
                              streamVolumes: [Int32: ScriptMachine.SavedDelayedVolumeSample] = [:],
                              streamRepeats: [Int32: ScriptMachine.SavedFiniteRepeatSample] = [:],
                              channelCount: Int? = nil, allowLogReverb: Bool = false,
                              allowMenuReverb: Bool = false) throws -> Data {
        if let channelCount {
            return try replacingLiveStreamBank(in: state, storage: storage, catalog: catalog,
                                               positions: positions, streamSeeks: streamSeeks, streamPans: streamPans, streamVolumes: streamVolumes,
                                               streamRepeats: streamRepeats,
                                               channelCount: channelCount, allowLogReverb: allowLogReverb,
                                               allowMenuReverb: allowMenuReverb)
        }
        try Self.validateNoLiveDirectSounds(storage)
        guard ssndReferences.allSatisfy({ ($0.streamChannel?.rawMode ?? UInt8.max) <= 3 }) else {
            throw ResourceError.rejected("saved_stream_write_mode_outside_profile")
        }
        let playing = Set(ssndReferences.indices.compactMap { index -> Int32? in
            guard ssndReferences[index].streamChannel?.resumeRepeatCount != nil else { return nil }
            return Int32(index)
        })
        let liveHandles = Set(storage.soundChannels.keys.filter {
            ScriptStorage.isStreamHandle($0) && storage.soundChannels[$0]?.playing == true
        })
        let live = Set(liveHandles.compactMap(ScriptStorage.streamChannelIndex))
        guard Set(positions.keys) == live, live.allSatisfy({ channel in
            ssndReferences.indices.contains(Int(channel)) &&
                (1...3).contains(ssndReferences[Int(channel)].streamChannel?.rawMode ?? 0)
        }) else {
            throw ResourceError.rejected(
                "saved_stream_write_position_coverage: live=\(live.sorted()) template=\(playing.sorted()) supplied=\(positions.keys.sorted())")
        }
        var result = state
        let liveIdle = Set(storage.soundChannels.compactMap { handle, channel -> Int32? in
            guard !channel.playing, channel.resource != nil else { return nil }
            return ScriptStorage.streamChannelIndex(handle)
        })
        var matchedIdle = Set<Int32>()
        for (index, entry) in ssndReferences.enumerated() where entry.streamChannel?.rawMode == 1 {
            let channel = Int32(index)
            if live.contains(channel) { continue }
            if !liveIdle.contains(channel) {
                // Mode zero bypasses the saved stream reload.
                result[result.startIndex + entry.record.decodedOffset + 0x10] = 0
                continue
            }
            guard case .object(let handle) = try storage.readIndexed("snd", channel),
                  let live = storage.soundChannels[handle], let source = live.resource,
                  let name = entry.strings.first, name.length > 0 else {
                throw ResourceError.rejected("saved_idle_stream_write_source_mismatch")
            }
            guard live.filterRequestKnown, (live.filterRequest ?? "").isEmpty else {
                throw ResourceError.rejected("saved_stream_filter_application_unverified")
            }
            try validateResourceName(name.utf16Text(in: state), channel: index, resource: source,
                catalog: catalog)
            guard !live.volumeChangePending, !live.panChangePending,
                  live.volumeControlToken == nil, live.panControlToken == nil,
                  (live.volumeDuration ?? 0) == 0, (live.volumeDelay ?? 0) == 0,
                  (live.panRequest?.duration ?? 0) == 0, (live.panRequest?.delay ?? 0) == 0 else {
                throw ResourceError.rejected("saved_idle_stream_write_state_mismatch")
            }
            let start = result.startIndex + entry.record.decodedOffset
            let range = start..<(start + 131)
            let encoded = try StreamChannel.replacingPlayback(in: Data(result[range]),
                milliseconds: live.seekRequest ?? 0, repeats: nil,
                volume: live.volume ?? 256, pan: live.panRequest?.position ?? 0, clearDelayedControls: true)
            result.replaceSubrange(range, with: encoded)
            matchedIdle.insert(channel)
        }
        guard matchedIdle == liveIdle else {
            throw ResourceError.rejected("saved_idle_stream_write_coverage")
        }
        for channel in playing.subtracting(live) {
            let entry = ssndReferences[Int(channel)]
            // A donor-only stream must not resume in the new state.
            result[result.startIndex + entry.record.decodedOffset + 0x10] = 0
        }
        for channel in live.sorted() {
            guard let milliseconds = positions[channel] else {
                throw ResourceError.rejected("saved_stream_write_position_coverage")
            }
            result = try replacingLiveStreamPlayback(in: result, channel: channel, storage: storage,
                catalog: catalog, milliseconds: milliseconds, normalizeMode: true, repeatSample: streamRepeats[channel],
                seekSample: streamSeeks[channel])
        }
        // The script can compare ?l verbatim. The donor's spelling is not a
        // substitute for the current channel name, even when both resolve to
        // the same resource. Apply string edits from the end so all audited
        // offsets remain valid until the bank is reparsed.
        var replacements: [(index: Int, fieldIndex: Int, range: Range<Int>, data: Data, value: String)] = []
        for (index, entry) in ssndReferences.enumerated() {
            guard let channelIndex = Int32(exactly: index), index < 32,
                  case .object(let handle) = try storage.readIndexed("snd", channelIndex),
                  entry.strings.count == 2 else {
                throw ResourceError.rejected("saved_stream_write_name_outside_profile")
            }
            let channel = storage.soundChannels[handle]
            guard channel != nil || !storage.unknownStreamFieldsOnRestore,
                  channel?.requestedSourceNameKnown != false, channel?.filterRequestKnown != false else {
                throw ResourceError.rejected("saved_stream_write_name_unobserved")
            }
            let name = channel?.requestedSourceName ?? ""
            if let source = channel?.resource {
                guard !name.isEmpty else { throw ResourceError.rejected("saved_stream_write_name_unobserved") }
                try validateResourceName(name, channel: index, resource: source, catalog: catalog)
            }
            for (fieldIndex, value) in [name, channel?.filterRequest ?? ""].enumerated() {
                let reference = entry.strings[fieldIndex]
                guard reference.decodedOffset >= 2, reference.decodedOffset <= state.count,
                      reference.length >= 0, reference.length <= state.count - reference.decodedOffset,
                      value.utf8.count <= 8192, let units = Int16(exactly: value.utf16.count),
                      let encoded = value.data(using: .utf16LittleEndian),
                      let existing = try? reference.utf16Text(in: state) else {
                    throw ResourceError.rejected("saved_stream_write_string_outside_profile")
                }
                if existing.utf16.elementsEqual(value.utf16) { continue }
                var field = Data()
                withUnsafeBytes(of: units.littleEndian) { field.append(contentsOf: $0) }
                field.append(encoded)
                replacements.append((index, fieldIndex, (reference.decodedOffset - 2)..<(reference.decodedOffset + reference.length), field, value))
            }
        }
        let delta = replacements.reduce(0) { $0 + $1.data.count - $1.range.count }
        guard delta <= SaveEnvelope.maxFileBytes - result.count else {
            throw ResourceError.rejected("saved_stream_write_name_limit")
        }
        for replacement in replacements.reversed() {
            result.replaceSubrange((result.startIndex + replacement.range.lowerBound)..<(result.startIndex + replacement.range.upperBound), with: replacement.data)
        }
        if !replacements.isEmpty {
            let reader = try SaveReaderCursor(threadState: result)
            let checked = try SaveStatePrefix(state: result, after: reader)
            guard checked.ssndCount == ssndCount, checked.nextDecodedOffset == nextDecodedOffset + delta else {
                throw ResourceError.rejected("saved_stream_write_name_roundtrip_shape")
            }
            for replacement in replacements {
                guard checked.ssndReferences.indices.contains(replacement.index),
                      checked.ssndReferences[replacement.index].strings.indices.contains(replacement.fieldIndex),
                      try checked.ssndReferences[replacement.index].strings[replacement.fieldIndex].utf16Text(in: result).utf16.elementsEqual(replacement.value.utf16) else {
                    throw ResourceError.rejected("saved_stream_write_name_roundtrip_mismatch")
                }
            }
        }
        return result
    }

    private static func streamPlaybackCheckpoint(requested: Int32, playbackStep: Int?, position: Int32,
        sample: ScriptMachine.SavedFiniteRepeatSample?) throws -> (repeats: Int32, position: Int32) {
        if requested == -1 || requested == 0 { return (requested, position) }
        guard let sample, sample.requested == requested, sample.playbackStep == playbackStep else {
            throw ResourceError.rejected("saved_stream_repeat_count_unobserved")
        }
        return (sample.remaining, sample.positionMilliseconds)
    }

    func replacingLiveStreamPlayback(in state: Data, channel: Int32, storage: ScriptStorage,
                                     catalog: ScriptModuleCatalog, milliseconds: Int32, normalizeMode: Bool = false,
                                     repeatSample: ScriptMachine.SavedFiniteRepeatSample? = nil,
                                     seekSample: ScriptMachine.SavedStreamSeekSample? = nil) throws -> Data {
        guard channel >= 0, case .object(let handle) = try storage.readIndexed("snd", channel),
              let live = storage.soundChannels[handle], live.playing,
              let source = live.resource, let repeats = live.loopRequest,
              !live.volumeChangePending, !live.panChangePending,
              live.volumeControlToken == nil, live.panControlToken == nil,
              (live.volumeDuration ?? 0) == 0, (live.volumeDelay ?? 0) == 0,
              (live.panRequest?.duration ?? 0) == 0, (live.panRequest?.delay ?? 0) == 0 else {
            throw ResourceError.rejected("saved_stream_live_channel_outside_profile")
        }
        guard live.filterRequestKnown, (live.filterRequest ?? "").isEmpty else {
            throw ResourceError.rejected("saved_stream_filter_application_unverified")
        }
        let checkpoint = try Self.streamPlaybackCheckpoint(requested: repeats,
            playbackStep: live.playbackStartStep, position: milliseconds, sample: repeatSample)
        if let seekSample {
            guard seekSample.source == source, seekSample.playbackStep == live.playbackStartStep,
                  seekSample.milliseconds == milliseconds,
                  repeats <= 0 || repeatSample?.positionMilliseconds == Int32((Double(seekSample.seconds) * 1000).rounded(.down)) else {
                throw ResourceError.rejected("saved_stream_seek_sample_identity_mismatch")
            }
        }
        return try replacingStreamPlayback(in: state, channel: Int(channel), source: source,
            catalog: catalog, milliseconds: seekSample?.milliseconds ?? checkpoint.position,
            seekSeconds: seekSample?.seconds, repeats: checkpoint.repeats,
            volume: live.volume ?? 256, pan: live.panRequest?.position ?? 0,
            normalizedMode: normalizeMode ? (repeats == -1 ? 3 : 2) : nil, clearDelayedControls: true)
    }

    func replacingStreamPlayback(in state: Data, channel: Int, source: ScriptLocation,
                                 catalog: ScriptModuleCatalog, milliseconds: Int32, seekSeconds: Float? = nil, repeats: Int32,
                                 volume: Int32, pan: Int32, normalizedMode: UInt8? = nil,
                                 clearDelayedControls: Bool = false) throws -> Data {
        guard ssndReferences.indices.contains(channel) else {
            throw ResourceError.rejected("saved_stream_write_channel_unavailable")
        }
        let entry = ssndReferences[channel]
        let offset = entry.record.decodedOffset
        let length = entry.record.length
        guard length >= 131, offset >= 0, offset <= state.count, length <= state.count - offset else {
            throw ResourceError.rejected("saved_stream_write_record_bounds")
        }
        let start = state.startIndex + offset
        guard Data(state[start..<(start + length)]).sha256Hex == entry.record.sha256,
              let name = entry.strings.first, name.length > 0 else {
            throw ResourceError.rejected("saved_stream_write_record_identity")
        }
        let reference = try catalog.resolve(name.utf16Text(in: state))
        guard reference.sourceFile.utf8.elementsEqual(source.sourceFile.utf8),
              reference.sourceSHA256 == source.sourceSHA256 else {
            throw ResourceError.rejected("saved_stream_write_source_mismatch")
        }
        let range = start..<(start + 131)
        var record = Data(state[range])
        if let normalizedMode {
            guard (2...3).contains(normalizedMode), (1...3).contains(record[record.startIndex + 0x10]) else {
                throw ResourceError.rejected("saved_stream_write_mode_outside_profile")
            }
            record[record.startIndex + 0x10] = normalizedMode
        }
        let encoded = try StreamChannel.replacingPlayback(in: record, milliseconds: milliseconds,
            seekSeconds: seekSeconds, repeats: repeats, volume: volume, pan: pan, clearDelayedControls: clearDelayedControls)
        var result = state
        result.replaceSubrange(range, with: encoded)
        return result
    }
}
