import Foundation

extension SaveLegacyAudioBank {
    func replacingLiveStreamBank(in state: Data, storage: ScriptStorage,
                                 positions: [Int32: Int32],
                                 panSamples: [Int32: ScriptMachine.SavedStreamPanSample],
                                 currentVolumeSamples: [Int32: Int32],
                                 repeatSamples: [Int32: ScriptMachine.SavedFiniteRepeatSample]) throws -> Data {
        let count = streamChannels.count
        guard count <= Int(ScriptStorage.streamChannelCount), streamOffset >= 0,
              nextDecodedOffset >= streamOffset, nextDecodedOffset <= state.count,
              state.count <= SaveEnvelope.maxFileBytes,
              !storage.unknownStreamFieldsOnRestore,
              !storage.activeStreamFilterApplicationUnverified else {
            throw ResourceError.rejected("legacy_stream_bank_live_state_unavailable")
        }
        let bank = try Self.encodeLiveStreamBankCandidate(count: count, storage: storage, positions: positions,
            panSamples: panSamples, currentVolumeSamples: currentVolumeSamples, repeatSamples: repeatSamples)
        let oldBankLength = nextDecodedOffset - streamOffset
        guard bank.count <= SaveEnvelope.maxFileBytes - (state.count - oldBankLength) else {
            throw ResourceError.rejected("legacy_stream_bank_rebuild_size_limit")
        }
        var result = Data(state.prefix(streamOffset))
        result.append(bank)
        result.append(state.suffix(from: nextDecodedOffset))
        let reparsed = try SaveLegacyDecodedState(state: result,
            directChannelCount: directChannels.count, streamChannelCount: count)
        guard reparsed.audioBanks.streamChannels.count == count else {
            throw ResourceError.rejected("legacy_stream_bank_rebuild_channel_count_mismatch")
        }
        let parsedBankStart = reparsed.audioBanks.streamOffset
        let parsedBankEnd = reparsed.audioBanks.nextDecodedOffset
        guard Data(result[parsedBankStart..<parsedBankEnd]) == bank else {
            throw ResourceError.rejected("legacy_stream_bank_rebuild_record_roundtrip_mismatch")
        }
        return result
    }

    /// Encode the complete V5 stream bank from live channels without using a save slot as its template.
    /// The caller still validates the bank inside a fully parsed state before publication.
    static func encodeLiveStreamBankCandidate(
        count: Int, storage: ScriptStorage, positions: [Int32: Int32],
        panSamples: [Int32: ScriptMachine.SavedStreamPanSample],
        currentVolumeSamples: [Int32: Int32], repeatSamples: [Int32: ScriptMachine.SavedFiniteRepeatSample]
    ) throws -> Data {
        guard count >= 0, count <= Int(ScriptStorage.streamChannelCount),
              !storage.unknownStreamFieldsOnRestore, !storage.activeStreamFilterApplicationUnverified else {
            throw ResourceError.rejected("legacy_stream_bank_live_state_unavailable")
        }
        var models: [Int32: ScriptStorage.SoundChannel] = [:]
        for (handle, channel) in storage.soundChannels {
            guard let index = ScriptStorage.streamChannelIndex(handle) else { continue }
            guard index >= 0, Int(index) < count, models[index] == nil else {
                throw ResourceError.rejected("legacy_stream_bank_handle_outside_output_bank")
            }
            models[index] = channel
        }
        guard panSamples.keys.allSatisfy({ $0 >= 0 && Int($0) < count }),
              repeatSamples.keys.allSatisfy({ $0 >= 0 && Int($0) < count }),
              currentVolumeSamples.keys.allSatisfy({
                  $0 >= 0 && Int($0) < count && models[$0]?.playing == true
              }) else {
            throw ResourceError.rejected("legacy_stream_bank_sample_outside_output_bank")
        }

        var samplesByRecord: [[Float]] = []
        var volumeArguments: [Int32] = []
        var panArguments: [Int32] = []
        var currentVolumes: [Int32] = []
        var currentPans: [Int32] = []
        var controlTails: [StreamControlTail] = []
        var fourControlValues: [StreamFourControlValues] = []
        var playerFlag500: [UInt8] = []
        var playerFlag501: [UInt8] = []
        var playOption491: [UInt8] = []
        var playOption495: [UInt8] = []
        var modes: [UInt8] = []
        var loopCounters: [Int32] = []
        var timeTellSeconds: [Float] = []
        var resourceNames: [String] = []
        var filterNames: [String] = []
        for index in 0..<count {
            let model = models[Int32(index)]
            if let model {
                guard model.v5PlayerFlagsKnown, model.v5PlayOptionsKnown,
                      model.v5VolumeControlTailKnown, model.v5PanControlTailKnown,
                      model.v5FourControlFieldsKnown,
                      model.streamSampleValuesKnown, model.streamSampleValues.count == 256,
                      model.streamSampleValues.allSatisfy(\.isFinite),
                      model.requestedSourceNameKnown, model.filterRequestKnown,
                      model.volumeFilterCandidate == nil, model.filterChainCandidateText == nil else {
                    throw ResourceError.rejected("legacy_stream_bank_channel_fields_unavailable:channel=\(index)")
                }
                guard model.volumeLastDuration >= 0, model.panLastDuration >= 0 else {
                    throw ResourceError.rejected("legacy_stream_bank_setter_argument_outside_profile:channel=\(index)")
                }
                samplesByRecord.append(model.streamSampleValues)
                volumeArguments.append(model.volumeLastDuration)
                panArguments.append(model.panLastDuration)
                playerFlag500.append(model.v5PlayerFlag500)
                playerFlag501.append(model.v5PlayerFlag501)
                playOption491.append(model.v5PlayOption491)
                playOption495.append(model.v5PlayOption495)
                controlTails.append(.init(volumeDelaySecondsBits: model.v5VolumeDelaySecondsBits,
                    volumeDurationSecondsBits: model.v5VolumeDurationSecondsBits,
                    volumeTargetGain: model.v5VolumeTargetGain,
                    panTargetBits: model.v5PanTargetBits,
                    panDurationSecondsBits: model.v5PanDurationSecondsBits,
                    panThirdValue: model.v5PanThirdValue))
                fourControlValues.append(.init(value499: model.v5Control499,
                    value4a1: model.v5Control4a1, value4a5: model.v5Control4a5,
                    value4a9: model.v5Control4a9))

                let volume: Int32
                if let sample = currentVolumeSamples[Int32(index)] {
                    volume = sample
                } else if model.playing && (model.volumeChangePending || model.volumeControlToken != nil ||
                           (model.volumeDuration ?? 0) != 0 || (model.volumeDelay ?? 0) != 0) {
                    throw ResourceError.rejected("legacy_stream_current_volume_sample_missing:channel=\(index)")
                } else {
                    // The native getter observes current volume; the model target
                    // is equivalent once its transition has completed.
                    volume = model.stoppedStreamVolumeBaseline ?? model.volume ?? 256
                }
                let pan: Int32
                if let sample = panSamples[Int32(index)] {
                    guard model.playing, model.playbackStartStep == sample.playbackStep,
                          model.panControlToken == sample.controlToken else {
                        throw ResourceError.rejected("legacy_stream_current_pan_sample_identity_mismatch:channel=\(index)")
                    }
                    pan = sample.position
                } else if model.playing &&
                            (model.panChangePending || model.panControlToken != nil || model.panInvariantDiagnostic != nil) {
                    throw ResourceError.rejected("legacy_stream_current_pan_sample_missing:channel=\(index)")
                } else {
                    pan = max(-256, min(256, model.savedPanBaseline ?? model.panRequest?.position ?? 0))
                }
                guard (0...256).contains(volume), (-256...256).contains(pan) else {
                    throw ResourceError.rejected("legacy_stream_current_control_outside_profile:channel=\(index)")
                }
                currentVolumes.append(volume)
                currentPans.append(pan)

                let loop = model.loopRequest ?? 0
                let mode: UInt8
                let savedLoop: Int32
                if model.playing {
                    switch loop {
                    case -1:
                        mode = 3
                        savedLoop = -1
                    case 0:
                        mode = 1
                        savedLoop = 0
                    case let requested where requested > 0:
                        guard let sample = repeatSamples[Int32(index)],
                              sample.playbackStep == model.playbackStartStep,
                              sample.requested == requested else {
                            throw ResourceError.rejected("legacy_stream_finite_repeat_sample_missing:channel=\(index)")
                        }
                        savedLoop = sample.remaining
                        mode = sample.remaining > 0 ? 2 : 1
                    default:
                        throw ResourceError.rejected("legacy_stream_repeat_counter_outside_profile:channel=\(index)")
                    }
                } else {
                    mode = 0
                    savedLoop = loop
                }
                if model.playing, model.resource == nil || model.playbackStartStep == nil {
                    throw ResourceError.rejected("legacy_stream_playback_identity_unavailable:channel=\(index)")
                }
                modes.append(mode)
                loopCounters.append(savedLoop)

                let milliseconds: Int32
                if let sampledPosition = positions[Int32(index)] {
                    milliseconds = sampledPosition
                } else if Self.hasRewoundAtStreamEnd(model) {
                    milliseconds = 0
                } else if model.playing {
                    throw ResourceError.rejected("legacy_stream_time_tell_sample_missing:channel=\(index)")
                } else if let seek = model.seekRequest {
                    milliseconds = seek
                } else if let seconds = model.seekSecondsRequest, seconds.isFinite,
                          seconds >= 0, seconds <= Double(Int32.max) / 1_000 {
                    milliseconds = Int32((seconds * 1_000).rounded(.down))
                } else {
                    milliseconds = 0
                }
                let seconds = Float(Double(milliseconds) / 1_000)
                guard seconds.isFinite, seconds >= 0 else {
                    throw ResourceError.rejected("legacy_stream_time_tell_outside_profile:channel=\(index)")
                }
                timeTellSeconds.append(seconds)

                let resourceName = model.requestedSourceName ?? ""
                if (model.resource != nil || model.playing) && resourceName.isEmpty {
                    throw ResourceError.rejected("legacy_stream_resource_name_missing:channel=\(index)")
                }
                resourceNames.append(resourceName)
                filterNames.append(model.filterRequest ?? "")
            } else {
                samplesByRecord.append([Float](repeating: 1, count: 256))
                volumeArguments.append(0)
                panArguments.append(0)
                currentVolumes.append(256)
                currentPans.append(0)
                controlTails.append(.init(volumeDelaySecondsBits: 0, volumeDurationSecondsBits: 0,
                    volumeTargetGain: 0, panTargetBits: 0, panDurationSecondsBits: 0, panThirdValue: 0))
                fourControlValues.append(.init(value499: 0, value4a1: 0, value4a5: 0, value4a9: 0))
                playerFlag500.append(1)
                playerFlag501.append(1)
                playOption491.append(0)
                playOption495.append(0)
                modes.append(0)
                loopCounters.append(0)
                timeTellSeconds.append(0)
                resourceNames.append("")
                filterNames.append("")
            }
        }

        var fixedBank = Data()
        var recordOffsets: [Int] = []
        fixedBank.reserveCapacity(count * 0x521)
        for _ in 0..<count {
            recordOffsets.append(fixedBank.count)
            fixedBank.append(Self.initializedStreamRecord())
        }
        fixedBank = try Self.replacingSampleValues(samplesByRecord, in: fixedBank, recordOffsets: recordOffsets)
        fixedBank = try Self.replacingVolumeAndPanSetterArguments(volumeArguments,
            panArguments: panArguments, in: fixedBank, recordOffsets: recordOffsets)
        fixedBank = try Self.replacingFourControlValues(fourControlValues, in: fixedBank,
            recordOffsets: recordOffsets)
        fixedBank = try Self.replacingCurrentVolumeAndPan(currentVolumes, pans: currentPans,
            in: fixedBank, recordOffsets: recordOffsets)
        fixedBank = try Self.replacingControlTails(controlTails, in: fixedBank, recordOffsets: recordOffsets)
        fixedBank = try Self.replacingPlayerFlags(playerFlag500, flag501: playerFlag501,
            in: fixedBank, recordOffsets: recordOffsets)
        fixedBank = try Self.replacingPlayOptions(playOption491, option495: playOption495,
            in: fixedBank, recordOffsets: recordOffsets)
        fixedBank = try Self.replacingTimeTellSeconds(timeTellSeconds, in: fixedBank,
            recordOffsets: recordOffsets)
        fixedBank = try Self.replacingModeAndLoopCounters(modes, loopCounters: loopCounters,
            in: fixedBank, recordOffsets: recordOffsets)

        var bank = Data()
        func appendANSI(_ text: String) throws {
            let bytes = try encodeScriptCP932(text)
            guard let byteCount = UInt16(exactly: bytes.count),
                  bank.count <= SaveEnvelope.maxFileBytes - 2 - bytes.count else {
                throw ResourceError.rejected("legacy_stream_bank_string_bounds")
            }
            var length = byteCount.littleEndian
            withUnsafeBytes(of: &length) { bank.append(contentsOf: $0) }
            bank.append(bytes)
        }
        for index in 0..<count {
            let offset = recordOffsets[index]
            bank.append(fixedBank.subdata(in: offset..<(offset + 0x521)))
            try appendANSI(resourceNames[index])
            try appendANSI(filterNames[index])
        }
        return bank
    }

    func stageStreamChannels(in state: Data, storage: inout ScriptStorage,
                             resolve: ((String) throws -> ScriptLocation)?) throws {
        guard streamChannels.count <= Int(ScriptStorage.streamChannelCount) else {
            throw ResourceError.rejected("legacy_stream_restore_channel_count")
        }
        let initialized = Self.initializedStreamRecord()
        // The fixed-record tail also contains native fields that have no
        // established script or host representation.
        let mappedRanges = [0x80..<0x88, 0x90..<0x492, 0x495..<0x496, 0x499..<0x4b5, 0x4b9..<0x4d7]
        for (index, record) in streamChannels.enumerated() {
            guard case .object(let handle) = try storage.readIndexed("snd", Int32(index)) else {
                throw ResourceError.rejected("legacy_stream_restore_handle_unavailable")
            }
            let bytes = try record.fixedRecord.verifiedBytes(in: state)
            if record.rawVersion != 3 {
                var normalized = bytes
                Self.store(3, at: 0x4b5, in: &normalized)
                guard (0...2).contains(record.rawVersion), record.strings.isEmpty,
                      normalized == initialized || bytes.allSatisfy({ $0 == 0 }) else {
                    throw ResourceError.rejected("legacy_stream_restore_version_unsupported:channel=\(index)")
                }
                storage.soundChannels[handle] = .init()
                continue
            }
            var expected = initialized
            for range in mappedRanges {
                expected.replaceSubrange(range, with: bytes[range])
            }
            guard record.strings.count == 2, bytes == expected else {
                throw ResourceError.rejected("legacy_stream_restore_fixed_fields_unmapped:channel=\(index)")
            }

            func word(at offset: Int) -> Int32 {
                bytes.withUnsafeBytes {
                    Int32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: Int32.self))
                }
            }
            func float(at offset: Int) -> Float { Float(bitPattern: UInt32(bitPattern: word(at: offset))) }
            let mode = bytes[0x90]
            let volume = word(at: 0x80)
            let pan = word(at: 0x4ad)
            let loop = word(at: 0x4bb)
            let seconds = float(at: 0x49d)
            let volumeDelay = float(at: 0x4bf)
            let volumeDuration = float(at: 0x4c3)
            let panTarget = float(at: 0x4cb)
            let panDuration = float(at: 0x4cf)
            let samples = (0..<256).map { float(at: 0x91 + $0 * 4) }
            guard mode <= 3, (0...256).contains(volume), (-256...256).contains(pan),
                  loop >= -1, seconds.isFinite, seconds >= 0,
                  Double(seconds) * 1_000 <= Double(Int32.max),
                  bytes[0x4b9] <= 1, bytes[0x4ba] <= 1,
                  word(at: 0x84) >= 0, word(at: 0x4b1) >= 0,
                  volumeDelay.isFinite, volumeDelay >= 0, volumeDuration.isFinite, volumeDuration >= 0,
                  panTarget.isFinite, (-1...1).contains(panTarget), panDuration.isFinite, panDuration >= 0,
                  word(at: 0x4d3) == 0, samples.allSatisfy(\.isFinite) else {
                throw ResourceError.rejected("legacy_stream_restore_controls_outside_profile:channel=\(index)")
            }
            let name = try record.strings[0].cp932Text(in: state)
            let filter = try record.strings[1].cp932Text(in: state)
            let active = mode != 0
            guard !active || (!name.isEmpty && filter.isEmpty && word(at: 0x4c7) == 0 &&
                              samples.allSatisfy({ $0 == 1 })) else {
                throw ResourceError.rejected("legacy_stream_restore_active_effect_unmapped:channel=\(index)")
            }
            var channel = ScriptStorage.SoundChannel()
            if !name.isEmpty {
                guard let resolve else {
                    throw ResourceError.rejected("legacy_stream_restore_resource_resolver_missing")
                }
                channel.resource = try resolve(name)
                channel.requestedSourceName = name
            }
            channel.playing = active
            channel.filterRequest = filter.isEmpty ? nil : filter
            channel.volume = volume
            channel.panRequest = (pan, 0, 0)
            channel.loopRequest = mode == 1 ? 0 : loop
            if active || seconds != 0 { channel.seekSecondsRequest = Double(seconds) }
            channel.volumeLastDuration = word(at: 0x84)
            channel.panLastDuration = word(at: 0x4b1)
            channel.v5PlayerFlag500 = bytes[0x4b9]
            channel.v5PlayerFlag501 = bytes[0x4ba]
            channel.v5PlayOption491 = bytes[0x491]
            // FUN_0050acc4 passes zero for +0x495 when reopening playback.
            channel.v5PlayOption495 = active ? 0 : bytes[0x495]
            channel.v5Control499 = word(at: 0x499)
            channel.v5Control4a1 = word(at: 0x4a1)
            channel.v5Control4a5 = word(at: 0x4a5)
            channel.v5Control4a9 = word(at: 0x4a9)
            channel.v5VolumeDelaySecondsBits = volumeDelay.bitPattern
            channel.v5VolumeDurationSecondsBits = volumeDuration.bitPattern
            channel.v5VolumeTargetGain = word(at: 0x4c7)
            channel.v5PanTargetBits = panTarget.bitPattern
            channel.v5PanDurationSecondsBits = panDuration.bitPattern
            channel.streamSampleValues = samples
            storage.soundChannels[handle] = channel
        }
    }
}
