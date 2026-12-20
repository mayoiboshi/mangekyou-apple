import Foundation

extension SaveLegacyAudioBank {
    package static func replacingTimeTellSeconds(_ seconds: [Float], in state: Data,
                                                 recordOffsets: [Int]) throws -> Data {
        guard seconds.count == recordOffsets.count, seconds.count <= 1024,
              state.count <= SaveEnvelope.maxFileBytes else {
            throw ResourceError.rejected("legacy_stream_time_tell_shape")
        }
        var result = state
        for (second, offset) in zip(seconds, recordOffsets) {
            guard offset >= 0, offset <= state.count - 0x49d - 4,
                  second.isFinite, second >= 0 else {
                throw ResourceError.rejected("legacy_stream_time_tell_value_outside_profile")
            }
            var bits = second.bitPattern.littleEndian
            withUnsafeBytes(of: &bits) { encoded in
                let start = result.startIndex + offset + 0x49d
                result.replaceSubrange(start..<(start + 4), with: encoded)
            }
            let readback = result.withUnsafeBytes { bytes in
                Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(
                    fromByteOffset: offset + 0x49d, as: UInt32.self)))
            }
            guard readback.bitPattern == second.bitPattern else {
                throw ResourceError.rejected("legacy_stream_time_tell_roundtrip_mismatch")
            }
        }
        return result
    }

    /// Store the raw second operands of the native `v` and `pan` setters at
    /// +0x84 and +0x4b1. Their downstream time units remain separate from this
    /// byte-level mapping.
    package static func replacingVolumeAndPanSetterArguments(_ volumeArguments: [Int32],
                                                              panArguments: [Int32],
                                                              in state: Data,
                                                              recordOffsets: [Int]) throws -> Data {
        guard volumeArguments.count == panArguments.count,
              volumeArguments.count == recordOffsets.count,
              volumeArguments.count <= 1024,
              state.count <= SaveEnvelope.maxFileBytes,
              Set(recordOffsets).count == recordOffsets.count else {
            throw ResourceError.rejected("legacy_stream_setter_argument_shape")
        }
        var result = state
        for (index, offset) in recordOffsets.enumerated() {
            guard offset >= 0, offset <= state.count - 0x521,
                  volumeArguments[index] >= 0, panArguments[index] >= 0 else {
                throw ResourceError.rejected("legacy_stream_setter_argument_outside_profile")
            }
            for (value, fieldOffset) in [(volumeArguments[index], 0x84), (panArguments[index], 0x4b1)] {
                var littleEndian = value.littleEndian
                withUnsafeBytes(of: &littleEndian) { encoded in
                    let start = result.startIndex + offset + fieldOffset
                    result.replaceSubrange(start..<(start + encoded.count), with: encoded)
                }
                let readback = result.withUnsafeBytes { bytes in
                    Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + fieldOffset, as: Int32.self))
                }
                guard readback == value else {
                    throw ResourceError.rejected("legacy_stream_setter_argument_roundtrip_mismatch")
                }
            }
        }
        return result
    }

    package static func replacingPlayerFlags(_ flag500: [UInt8], flag501: [UInt8],
                                             in state: Data, recordOffsets: [Int]) throws -> Data {
        guard flag500.count == flag501.count, flag500.count == recordOffsets.count,
              flag500.count <= 1024, state.count <= SaveEnvelope.maxFileBytes,
              Set(recordOffsets).count == recordOffsets.count else {
            throw ResourceError.rejected("legacy_stream_player_flag_shape")
        }
        var result = state
        for (index, offset) in recordOffsets.enumerated() {
            guard offset >= 0, offset <= state.count - 0x521 else {
                throw ResourceError.rejected("legacy_stream_player_flag_outside_profile")
            }
            result[result.startIndex + offset + 0x4b9] = flag500[index]
            result[result.startIndex + offset + 0x4ba] = flag501[index]
            guard result[result.startIndex + offset + 0x4b9] == flag500[index],
                  result[result.startIndex + offset + 0x4ba] == flag501[index] else {
                throw ResourceError.rejected("legacy_stream_player_flag_roundtrip_mismatch")
            }
        }
        return result
    }

    /// Store the two option bytes passed to FUN_0050b454 at V5 +0x491/+0x495.
    package static func replacingPlayOptions(_ option491: [UInt8], option495: [UInt8],
                                              in state: Data, recordOffsets: [Int]) throws -> Data {
        guard option491.count == option495.count, option491.count == recordOffsets.count,
              option491.count <= 1024, state.count <= SaveEnvelope.maxFileBytes,
              Set(recordOffsets).count == recordOffsets.count else {
            throw ResourceError.rejected("legacy_stream_play_option_shape")
        }
        var result = state
        for (index, offset) in recordOffsets.enumerated() {
            guard offset >= 0, offset <= state.count - 0x521 else {
                throw ResourceError.rejected("legacy_stream_play_option_outside_profile")
            }
            for (value, fieldOffset) in [(option491[index], 0x491), (option495[index], 0x495)] {
                let start = result.startIndex + offset + fieldOffset
                result.replaceSubrange(start..<(start + 4), with: [value, 0, 0, 0])
                let readback = result.withUnsafeBytes { bytes in
                    UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + fieldOffset, as: UInt32.self))
                }
                guard readback == UInt32(value) else {
                    throw ResourceError.rejected("legacy_stream_play_option_roundtrip_mismatch")
                }
            }
        }
        return result
    }

    package static func replacingCurrentVolumeAndPan(_ volumes: [Int32], pans: [Int32],
                                                      in state: Data, recordOffsets: [Int]) throws -> Data {
        guard volumes.count == pans.count, volumes.count == recordOffsets.count,
              volumes.count <= 1024, state.count <= SaveEnvelope.maxFileBytes,
              Set(recordOffsets).count == recordOffsets.count else {
            throw ResourceError.rejected("legacy_stream_current_control_shape")
        }
        var result = state
        for index in recordOffsets.indices {
            let offset = recordOffsets[index]
            guard offset >= 0, offset <= state.count - 0x521,
                  (0...256).contains(volumes[index]), (-256...256).contains(pans[index]) else {
                throw ResourceError.rejected("legacy_stream_current_control_outside_profile")
            }
            for (value, fieldOffset) in [(volumes[index], 0x80), (pans[index], 0x4ad)] {
                let raw = UInt32(bitPattern: value)
                store(raw, at: offset + fieldOffset, in: &result)
                let readback = result.withUnsafeBytes { bytes in
                    Int32(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(
                        fromByteOffset: offset + fieldOffset, as: UInt32.self)))
                }
                guard readback == value else {
                    throw ResourceError.rejected("legacy_stream_current_control_roundtrip_mismatch")
                }
            }
        }
        return result
    }

    package static func replacingControlTails(_ tails: [StreamControlTail],
                                               in state: Data, recordOffsets: [Int]) throws -> Data {
        guard tails.count == recordOffsets.count, tails.count <= 1024,
              state.count <= SaveEnvelope.maxFileBytes,
              Set(recordOffsets).count == recordOffsets.count else {
            throw ResourceError.rejected("legacy_stream_control_tail_shape")
        }
        var result = state
        for (index, offset) in recordOffsets.enumerated() {
            let tail = tails[index]
            let volumeDelay = Float(bitPattern: tail.volumeDelaySecondsBits)
            let volumeDuration = Float(bitPattern: tail.volumeDurationSecondsBits)
            let panTarget = Float(bitPattern: tail.panTargetBits)
            let panDuration = Float(bitPattern: tail.panDurationSecondsBits)
            guard offset >= 0, offset <= state.count - 0x521,
                  volumeDelay.isFinite, volumeDelay >= 0,
                  volumeDuration.isFinite, volumeDuration >= 0,
                  panTarget.isFinite, (-1...1).contains(panTarget),
                  panDuration.isFinite, panDuration >= 0, tail.panThirdValue == 0 else {
                throw ResourceError.rejected("legacy_stream_control_tail_outside_profile")
            }
            let fields: [(UInt32, Int)] = [
                (tail.volumeDelaySecondsBits, 0x4bf),
                (tail.volumeDurationSecondsBits, 0x4c3),
                (UInt32(bitPattern: tail.volumeTargetGain), 0x4c7),
                (tail.panTargetBits, 0x4cb),
                (tail.panDurationSecondsBits, 0x4cf),
                (UInt32(bitPattern: tail.panThirdValue), 0x4d3)
            ]
            for (value, fieldOffset) in fields {
                store(value, at: offset + fieldOffset, in: &result)
                let readback = result.withUnsafeBytes { bytes in
                    UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset + fieldOffset, as: UInt32.self))
                }
                guard readback == value else {
                    throw ResourceError.rejected("legacy_stream_control_tail_roundtrip_mismatch")
                }
            }
        }
        return result
    }

    package static func replacingModeAndLoopCounters(_ modes: [UInt8], loopCounters: [Int32],
                                                      in state: Data, recordOffsets: [Int]) throws -> Data {
        guard modes.count == loopCounters.count, modes.count == recordOffsets.count,
              modes.count <= 1024, state.count <= SaveEnvelope.maxFileBytes,
              Set(recordOffsets).count == recordOffsets.count else {
            throw ResourceError.rejected("legacy_stream_mode_loop_shape")
        }
        var result = state
        for index in modes.indices {
            let offset = recordOffsets[index]
            guard offset >= 0, offset <= state.count - 0x521,
                  modes[index] <= 3, loopCounters[index] >= -1 else {
                throw ResourceError.rejected("legacy_stream_mode_loop_outside_profile")
            }
            result[result.startIndex + offset + 0x90] = modes[index]
            store(UInt32(bitPattern: loopCounters[index]), at: offset + 0x4bb, in: &result)
            let readback = result.withUnsafeBytes { bytes in
                Int32(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(
                    fromByteOffset: offset + 0x4bb, as: UInt32.self)))
            }
            guard result[result.startIndex + offset + 0x90] == modes[index], readback == loopCounters[index] else {
                throw ResourceError.rejected("legacy_stream_mode_loop_roundtrip_mismatch")
            }
        }
        return result
    }

    package static func replacingFourControlValues(_ values: [StreamFourControlValues],
                                                    in state: Data, recordOffsets: [Int]) throws -> Data {
        guard values.count == recordOffsets.count, values.count <= 1024,
              state.count <= SaveEnvelope.maxFileBytes, Set(recordOffsets).count == recordOffsets.count else {
            throw ResourceError.rejected("legacy_stream_four_control_shape")
        }
        var result = state
        let fields = [0x499, 0x4a1, 0x4a5, 0x4a9]
        for (index, offset) in recordOffsets.enumerated() {
            guard offset >= 0, offset <= state.count - 0x521 else {
                throw ResourceError.rejected("legacy_stream_four_control_outside_profile")
            }
            let row = values[index]
            for (value, fieldOffset) in zip([row.value499, row.value4a1, row.value4a5, row.value4a9], fields) {
                store(UInt32(bitPattern: value), at: offset + fieldOffset, in: &result)
                let readback = result.withUnsafeBytes { bytes in
                    Int32(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(
                        fromByteOffset: offset + fieldOffset, as: UInt32.self)))
                }
                guard readback == value else {
                    throw ResourceError.rejected("legacy_stream_four_control_roundtrip_mismatch")
                }
            }
        }
        return result
    }

    static func store(_ value: UInt32, at offset: Int, in data: inout Data) {
        data.replaceSubrange(offset..<(offset + 4), with: [
            UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8),
            UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 24)
        ])
    }

    /// V5 stream records store the first Float32 from each 12-byte player sample
    /// triplet at fixed-record offset +0x91. The fixed record has 256 entries.
    package static func replacingSampleValues(_ samplesByRecord: [[Float]], in state: Data,
                                               recordOffsets: [Int]) throws -> Data {
        guard samplesByRecord.count == recordOffsets.count,
              samplesByRecord.count <= 1024,
              state.count <= SaveEnvelope.maxFileBytes,
              Set(recordOffsets).count == recordOffsets.count else {
            throw ResourceError.rejected("legacy_stream_sample_curve_shape")
        }
        var result = state
        for (samples, offset) in zip(samplesByRecord, recordOffsets) {
            guard samples.count == 256, offset >= 0,
                  offset <= state.count - 0x521,
                  samples.allSatisfy(\.isFinite) else {
                throw ResourceError.rejected("legacy_stream_sample_curve_outside_profile")
            }
            for (index, sample) in samples.enumerated() {
                var bits = sample.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { encoded in
                    let start = result.startIndex + offset + 0x91 + index * 4
                    result.replaceSubrange(start..<(start + 4), with: encoded)
                }
                let readback = result.withUnsafeBytes { bytes in
                    Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(
                        fromByteOffset: offset + 0x91 + index * 4, as: UInt32.self)))
                }
                guard readback.bitPattern == sample.bitPattern else {
                    throw ResourceError.rejected("legacy_stream_sample_curve_roundtrip_mismatch")
                }
            }
        }
        return result
    }

    /// Rebuild the saved sample curve from known live stream models. A player
    /// with no explicit curve change retains the verified 1.0 initialization.
    func replacingLiveStreamSampleValues(in state: Data, storage: ScriptStorage) throws -> Data {
        let count = streamChannels.count
        guard (0...1024).contains(count), streamOffset >= 0,
              nextDecodedOffset >= streamOffset, nextDecodedOffset <= state.count,
              state.count <= SaveEnvelope.maxFileBytes,
              !storage.unknownStreamFieldsOnRestore,
              !storage.activeStreamFilterApplicationUnverified else {
            throw ResourceError.rejected("legacy_stream_sample_curve_profile_unavailable")
        }
        var models: [Int32: ScriptStorage.SoundChannel] = [:]
        for (handle, channel) in storage.soundChannels {
            guard let index = ScriptStorage.streamChannelIndex(handle) else { continue }
            guard index >= 0, models[index] == nil else {
                throw ResourceError.rejected("legacy_stream_sample_curve_duplicate_handle")
            }
            models[index] = channel
        }
        let defaultSamples = [Float](repeating: 1.0, count: 256)
        var samples: [[Float]] = []
        var recordOffsets: [Int] = []
        samples.reserveCapacity(count)
        recordOffsets.reserveCapacity(count)
        for index in 0..<count {
            let model = models[Int32(index)]
            if let model {
                guard model.streamSampleValuesKnown,
                      model.streamSampleValues.count == 256,
                      model.streamSampleValues.allSatisfy(\.isFinite) else {
                    throw ResourceError.rejected("legacy_stream_sample_curve_live_state_unavailable")
                }
                samples.append(model.streamSampleValues)
            } else {
                samples.append(defaultSamples)
            }
            let channel = streamChannels[index]
            let fixed = try channel.fixedRecord.verifiedBytes(in: state)
            guard fixed.count == 0x521, channel.fixedRecord.decodedOffset >= 0,
                  channel.fixedRecord.decodedOffset <= state.count - 0x521 else {
                throw ResourceError.rejected("legacy_stream_sample_curve_record_bounds")
            }
            recordOffsets.append(channel.fixedRecord.decodedOffset)
        }
        return try Self.replacingSampleValues(samples, in: state, recordOffsets: recordOffsets)
    }

    /// Encode the last raw `v` and `pan` second operands retained by live
    /// stream models. Missing models leave their donor or initialized fields
    /// intact rather than replacing unobserved state with zero.
    func replacingLiveStreamSetterArguments(in state: Data, storage: ScriptStorage) throws -> Data {
        let count = streamChannels.count
        guard count <= Int(ScriptStorage.streamChannelCount), streamOffset >= 0,
              nextDecodedOffset >= streamOffset, nextDecodedOffset <= state.count,
              !storage.unknownStreamFieldsOnRestore else {
            throw ResourceError.rejected("legacy_stream_setter_argument_profile_unavailable")
        }
        var models: [Int32: ScriptStorage.SoundChannel] = [:]
        for (handle, channel) in storage.soundChannels {
            guard let index = ScriptStorage.streamChannelIndex(handle) else { continue }
            guard index >= 0, Int(index) < count, models[index] == nil else {
                throw ResourceError.rejected("legacy_stream_setter_argument_handle_outside_bank")
            }
            models[index] = channel
        }
        let updates = streamChannels.enumerated().compactMap { index, channel -> (Int, Int32, Int32)? in
            guard let model = models[Int32(index)] else { return nil }
            return (channel.fixedRecord.decodedOffset, model.volumeLastDuration, model.panLastDuration)
        }
        return try Self.replacingVolumeAndPanSetterArguments(
            updates.map { $0.1 }, panArguments: updates.map { $0.2 }, in: state,
            recordOffsets: updates.map { $0.0 })
    }

    func replacingLiveStreamPlayerFlags(in state: Data, storage: ScriptStorage) throws -> Data {
        let count = streamChannels.count
        guard count <= Int(ScriptStorage.streamChannelCount), streamOffset >= 0,
              nextDecodedOffset >= streamOffset, nextDecodedOffset <= state.count,
              !storage.unknownStreamFieldsOnRestore else {
            throw ResourceError.rejected("legacy_stream_player_flag_profile_unavailable")
        }
        var models: [Int32: ScriptStorage.SoundChannel] = [:]
        for (handle, channel) in storage.soundChannels {
            guard let index = ScriptStorage.streamChannelIndex(handle) else { continue }
            guard index >= 0, Int(index) < count, models[index] == nil else {
                throw ResourceError.rejected("legacy_stream_player_flag_handle_outside_bank")
            }
            models[index] = channel
        }
        let updates = try streamChannels.enumerated().compactMap { index, channel
            -> (Int, UInt8, UInt8)? in
            guard let model = models[Int32(index)] else { return nil }
            guard model.v5PlayerFlagsKnown else {
                throw ResourceError.rejected("legacy_stream_player_flag_live_state_unavailable:channel=\(index)")
            }
            return (channel.fixedRecord.decodedOffset, model.v5PlayerFlag500, model.v5PlayerFlag501)
        }
        return try Self.replacingPlayerFlags(updates.map { $0.1 }, flag501: updates.map { $0.2 },
            in: state, recordOffsets: updates.map { $0.0 })
    }

    func replacingLiveStreamPlayOptions(in state: Data, storage: ScriptStorage) throws -> Data {
        let count = streamChannels.count
        guard count <= Int(ScriptStorage.streamChannelCount), streamOffset >= 0,
              nextDecodedOffset >= streamOffset, nextDecodedOffset <= state.count,
              !storage.unknownStreamFieldsOnRestore else {
            throw ResourceError.rejected("legacy_stream_play_option_profile_unavailable")
        }
        var models: [Int32: ScriptStorage.SoundChannel] = [:]
        for (handle, channel) in storage.soundChannels {
            guard let index = ScriptStorage.streamChannelIndex(handle) else { continue }
            guard index >= 0, Int(index) < count, models[index] == nil else {
                throw ResourceError.rejected("legacy_stream_play_option_handle_outside_bank")
            }
            models[index] = channel
        }
        let updates = try streamChannels.enumerated().compactMap { index, channel
            -> (Int, UInt8, UInt8)? in
            guard let model = models[Int32(index)] else { return nil }
            guard model.v5PlayOptionsKnown else {
                throw ResourceError.rejected("legacy_stream_play_option_live_state_unavailable:channel=\(index)")
            }
            return (channel.fixedRecord.decodedOffset, model.v5PlayOption491, model.v5PlayOption495)
        }
        return try Self.replacingPlayOptions(updates.map { $0.1 }, option495: updates.map { $0.2 },
            in: state, recordOffsets: updates.map { $0.0 })
    }

    func replacingLiveStreamControlFields(
        in state: Data,
        storage: ScriptStorage,
        panSamples: [Int32: ScriptMachine.SavedStreamPanSample],
        currentVolumeSamples: [Int32: Int32]
    ) throws -> Data {
        let count = streamChannels.count
        guard count <= Int(ScriptStorage.streamChannelCount), streamOffset >= 0,
              nextDecodedOffset >= streamOffset, nextDecodedOffset <= state.count,
              !storage.unknownStreamFieldsOnRestore else {
            throw ResourceError.rejected("legacy_stream_control_field_profile_unavailable")
        }
        var models: [Int32: ScriptStorage.SoundChannel] = [:]
        for (handle, channel) in storage.soundChannels {
            guard let index = ScriptStorage.streamChannelIndex(handle) else { continue }
            guard index >= 0, Int(index) < count, models[index] == nil else {
                throw ResourceError.rejected("legacy_stream_control_field_handle_outside_bank")
            }
            models[index] = channel
        }
        guard panSamples.keys.allSatisfy({ $0 >= 0 && Int($0) < count }),
              currentVolumeSamples.keys.allSatisfy({
                  $0 >= 0 && Int($0) < count && models[$0]?.playing == true
              }) else {
            throw ResourceError.rejected("legacy_stream_control_sample_outside_bank")
        }

        var volumes: [Int32] = []
        var pans: [Int32] = []
        var tails: [StreamControlTail] = []
        volumes.reserveCapacity(count)
        pans.reserveCapacity(count)
        tails.reserveCapacity(count)
        for index in 0..<count {
            let model = models[Int32(index)]
            let volumeSample = currentVolumeSamples[Int32(index)]
            let panSample = panSamples[Int32(index)]
            let volume: Int32
            let pan: Int32
            if let model {
                if let volumeSample {
                    volume = volumeSample
                } else if model.playing && (model.volumeChangePending || model.volumeControlToken != nil ||
                           (model.volumeDuration ?? 0) != 0 || (model.volumeDelay ?? 0) != 0) {
                        let samples = currentVolumeSamples.keys.sorted().map(String.init).joined(separator: ",")
                        throw ResourceError.rejected(
                            "legacy_stream_current_volume_sample_missing:channel=\(index):samples=\(samples)")
                } else {
                    // R277 maps the backend getter as current value; the live
                    // target is exact once no volume transition remains active.
                    volume = model.stoppedStreamVolumeBaseline ?? model.volume ?? 256
                }

                if let panSample {
                    guard model.playing, model.playbackStartStep == panSample.playbackStep,
                          model.panControlToken == panSample.controlToken else {
                        throw ResourceError.rejected("legacy_stream_current_pan_sample_identity_mismatch:channel=\(index)")
                    }
                    pan = panSample.position
                } else {
                    guard !(model.playing &&
                            (model.panChangePending || model.panControlToken != nil || model.panInvariantDiagnostic != nil)) else {
                        throw ResourceError.rejected("legacy_stream_current_pan_sample_missing:channel=\(index)")
                    }
                    pan = max(-256, min(256, model.savedPanBaseline ?? model.panRequest?.position ?? 0))
                }
                guard model.v5VolumeControlTailKnown, model.v5PanControlTailKnown else {
                    throw ResourceError.rejected("legacy_stream_control_tail_live_state_unavailable:channel=\(index)")
                }
                tails.append(.init(volumeDelaySecondsBits: model.v5VolumeDelaySecondsBits,
                    volumeDurationSecondsBits: model.v5VolumeDurationSecondsBits,
                    volumeTargetGain: model.v5VolumeTargetGain,
                    panTargetBits: model.v5PanTargetBits,
                    panDurationSecondsBits: model.v5PanDurationSecondsBits,
                    panThirdValue: model.v5PanThirdValue))
            } else {
                volume = 256
                pan = 0
                tails.append(.init(volumeDelaySecondsBits: 0, volumeDurationSecondsBits: 0,
                    volumeTargetGain: 0, panTargetBits: 0, panDurationSecondsBits: 0, panThirdValue: 0))
            }
            guard (0...256).contains(volume), (-256...256).contains(pan) else {
                throw ResourceError.rejected("legacy_stream_current_control_value_outside_profile:channel=\(index)")
            }
            volumes.append(volume)
            pans.append(pan)
        }
        let offsets = streamChannels.map { $0.fixedRecord.decodedOffset }
        let currentValues = try Self.replacingCurrentVolumeAndPan(volumes, pans: pans,
            in: state, recordOffsets: offsets)
        return try Self.replacingControlTails(tails, in: currentValues, recordOffsets: offsets)
    }

    func replacingLiveStreamFourControls(in state: Data, storage: ScriptStorage) throws -> Data {
        let count = streamChannels.count
        guard count <= Int(ScriptStorage.streamChannelCount), streamOffset >= 0,
              nextDecodedOffset >= streamOffset, nextDecodedOffset <= state.count,
              !storage.unknownStreamFieldsOnRestore else {
            throw ResourceError.rejected("legacy_stream_four_control_profile_unavailable")
        }
        var models: [Int32: ScriptStorage.SoundChannel] = [:]
        for (handle, channel) in storage.soundChannels {
            guard let index = ScriptStorage.streamChannelIndex(handle) else { continue }
            guard index >= 0, Int(index) < count, models[index] == nil else {
                throw ResourceError.rejected("legacy_stream_four_control_handle_outside_bank")
            }
            models[index] = channel
        }
        var values: [StreamFourControlValues] = []
        var offsets: [Int] = []
        values.reserveCapacity(count)
        offsets.reserveCapacity(count)
        for (index, channel) in streamChannels.enumerated() {
            if let model = models[Int32(index)] {
                guard model.v5FourControlFieldsKnown else {
                    throw ResourceError.rejected("legacy_stream_four_control_live_state_unavailable:channel=\(index)")
                }
                values.append(.init(value499: model.v5Control499, value4a1: model.v5Control4a1,
                    value4a5: model.v5Control4a5, value4a9: model.v5Control4a9))
            } else {
                // FUN_0050aab8 initializes the four values with zero operands.
                values.append(.init(value499: 0, value4a1: 0, value4a5: 0, value4a9: 0))
            }
            offsets.append(channel.fixedRecord.decodedOffset)
        }
        return try Self.replacingFourControlValues(values, in: state, recordOffsets: offsets)
    }

    /// Store the Ogg `time_tell` sample. The V5 writer stores seconds at record
    /// +0x49d; the reader converts that value back to milliseconds before
    /// forwarding it to the native `time_seek` setter.
    func replacingLiveStreamTimeTell(in state: Data, storage: ScriptStorage,
                                     positions: [Int32: Int32]) throws -> Data {
        let count = streamChannels.count
        guard (0...1024).contains(count), streamOffset >= 0,
              nextDecodedOffset >= streamOffset, nextDecodedOffset <= state.count,
              state.count <= SaveEnvelope.maxFileBytes,
              !storage.unknownStreamFieldsOnRestore else {
            throw ResourceError.rejected("legacy_stream_time_tell_profile_unavailable")
        }
        var models: [Int32: ScriptStorage.SoundChannel] = [:]
        for (handle, channel) in storage.soundChannels {
            guard let index = ScriptStorage.streamChannelIndex(handle) else { continue }
            guard index >= 0, Int(index) < count, models[index] == nil else {
                throw ResourceError.rejected("legacy_stream_time_tell_handle_outside_bank")
            }
            models[index] = channel
        }
        guard positions.allSatisfy({ index, milliseconds in
            index >= 0 && Int(index) < count && milliseconds >= 0 && models[index] != nil
        }) else {
            throw ResourceError.rejected("legacy_stream_time_tell_sample_outside_profile")
        }

        var timeTellSeconds: [Float] = []
        var recordOffsets: [Int] = []
        timeTellSeconds.reserveCapacity(count)
        recordOffsets.reserveCapacity(count)
        for index in 0..<count {
            let sample = positions[Int32(index)]
            let model = models[Int32(index)]
            let channel = streamChannels[index]
            let fixed = try channel.fixedRecord.verifiedBytes(in: state)
            guard fixed.count == 0x521, channel.fixedRecord.decodedOffset >= 0,
                  channel.fixedRecord.decodedOffset <= state.count - 0x49d - 4 else {
                throw ResourceError.rejected("legacy_stream_time_tell_record_bounds")
            }
            let seconds: Float
            if let sample {
                guard sample >= 0 else { throw ResourceError.rejected("legacy_stream_time_tell_value_outside_profile") }
                seconds = Float(Double(sample) / 1_000.0)
            } else if Self.hasRewoundAtStreamEnd(model) {
                seconds = 0
            } else if model == nil || (model?.resource == nil && model?.playing == false) {
                seconds = 0
            } else if let model, !model.playing, model.resource != nil {
                // A stopped restored channel can retain a resource name while
                // the host has no active player to query. Preserve its validated
                // donor time_tell bytes instead of inventing a playback cursor.
                seconds = fixed.withUnsafeBytes { bytes in
                    Float(bitPattern: UInt32(littleEndian: bytes.loadUnaligned(
                        fromByteOffset: 0x49d, as: UInt32.self)))
                }
            } else {
                throw ResourceError.rejected("legacy_stream_time_tell_sample_missing:channel=\(index)")
            }
            guard seconds.isFinite, seconds >= 0 else {
                throw ResourceError.rejected("legacy_stream_time_tell_value_outside_profile")
            }
            if model?.playing == true, (model?.resource == nil || model?.playbackStartStep == nil) {
                throw ResourceError.rejected("legacy_stream_time_tell_identity_unavailable:channel=\(index)")
            }
            timeTellSeconds.append(seconds)
            recordOffsets.append(channel.fixedRecord.decodedOffset)
        }
        return try Self.replacingTimeTellSeconds(timeTellSeconds, in: state, recordOffsets: recordOffsets)
    }

    static func hasRewoundAtStreamEnd(_ channel: ScriptStorage.SoundChannel?) -> Bool {
        // 0x4ef192 handles nonrepeating EOF and seeks the retained decoder to
        // zero. Check that playback has not been replaced or sought again.
        guard let channel, !channel.playing, channel.seekRequest == nil,
              let completed = channel.naturalCompletionStep else { return false }
        return channel.playbackStartStep == completed
    }
}
