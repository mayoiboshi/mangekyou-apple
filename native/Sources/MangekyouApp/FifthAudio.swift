import Foundation
import MangekyouCore

struct PlayerButtonAudio: Sendable {
    let source: ScriptLocation
    let gain: Float
}

/// Menu audio belongs to the suspended task. Do not replace a story stream or its save cursor.
struct FifthMenuSound {
    let source: ScriptLocation
    let channel: UInt64
    let filter: FifthAudioFilter
    let gain: Float
    let pan: Float
    let isVoice: Bool

    init?(secondTask task: ScriptMachine, entry: String?) throws {
        guard task.phase == .waitingForMedia, let source = task.soundPlaybackRequest,
              let channel = task.soundPlaybackChannel else { return nil }
        if ScriptMachine.directSoundChannelIndex(channel) == 12 {
            guard source.sourceFile == "data7.pack/misc/sys_cancel.wav",
                  source.sourceSHA256 == "8e5b4fd237334e4e97d911db6534809e6cac09bff847e2f13addf2fbb8f02ca5",
                  task.activeDirectPlaybackSnapshots[channel]?.source == source else {
                throw ResourceError.rejected("second_menu_cancel_identity")
            }
        } else if entry?.lowercased() == "@@!config", ScriptMachine.streamSaveChannelIndex(channel) == 14 {
            guard source.sourceFile == "data7.pack/script/config/soundtest.ogg",
                  source.sourceSHA256 == "e2b894389ffa44c1acc6a0ea17299a4eb20b48c5d73916e6d57c08e53fbee183" else {
                throw ResourceError.rejected("second_menu_preview_identity")
            }
        } else { return nil }
        guard task.soundPlaybackRepeatCount == 0, !task.soundPlaybackPreservesPosition,
              let category = try task.soundCategoryGains(only:[channel])[channel],
              let volume = task.soundPlaybackInitialVolume ?? task.immediateSoundVolumes[channel],
              let position = task.immediateSoundPans[channel] else {
            throw ResourceError.rejected("second_menu_sound_state")
        }
        self.source = source
        self.channel = channel
        filter = .current(in:task,channel:channel)
        isVoice = false
        gain = Float(category) / 256 * Float(max(0, volume)) / 256
        pan = Float(min(256, max(-256,position))) / 256
    }

    init?(_ task: ScriptMachine, entry: String?) throws {
        guard let source = task.soundPlaybackRequest, let channel = task.soundPlaybackChannel,
              let index = ScriptMachine.streamSaveChannelIndex(channel) else { return nil }
        switch entry?.lowercased() {
        case "@@!config" where index == 14 && source.sourceSHA256 == FifthTitle.testSoundSHA:
            isVoice = false
        case "@@!log" where task.isLinkedLogTask:
            guard task.playbackStatus.currentLocation?.sourceSHA256 ==
                    "c987b389b77b6931152bebd17b5d4ad5c9f43c3bfaa2fee04068a7d024c999b3",
                  try task.value(named: "#VoicePlaySoundChannel").integer == index,
                  task.soundPlaybackRepeatCount == 0, !task.soundPlaybackPreservesPosition,
                  !task.researchSoundPlaybackHasPendingSeek else {
                throw ResourceError.rejected("fifth_log_voice_outside_profile")
            }
            isVoice = true
        default: return nil
        }
        self.source = source
        self.channel = channel
        filter = .current(in: task, channel: channel)
        let category = try task.soundCategoryGains(only: [channel])[channel] ?? 256
        let volume = task.soundPlaybackInitialVolume ?? task.immediateSoundVolumes[channel] ?? 256
        gain = Float(category) / 256 * Float(min(ScriptMachine.maximumNativeStreamVolume, max(0, volume))) / 256
        pan = Float(min(256, max(-256, task.immediateSoundPans[channel] ?? 0))) / 256
    }
}

/// Effects on existing game recordings, using the same PCM representation
/// and bounded implementations as the fifth-title command-line host.
struct FifthAudioFilter: Sendable, Equatable {
    var volume: StreamVolumeFilterCandidate?
    var chain: String?

    static let dry = Self()
    var active: Bool { volume != nil || chain != nil }

    static func current(in machine: ScriptMachine, channel: UInt64?) -> Self {
        guard let channel else { return .dry }
        return Self(volume: machine.researchActiveStreamVolumeFilters[channel],
                    chain: machine.researchActiveStreamFilterChains[channel])
    }

    func apply(to raw: Data) throws -> Data {
        guard active, volume == nil || chain == nil, raw.count > 0,
              raw.count.isMultiple(of: 4), raw.count <= 44_100 * 4 * 600 else {
            throw ResourceError.rejected("player_pcm_outside_profile")
        }
        let samples: Data
        if let chain, let pitch = try? StreamTimeScaleCandidate.pitch(researchFilterText: chain) {
            guard raw.count <= 4_000_000 else { throw ResourceError.rejected("player_pitch_input_limit") }
            samples = try StreamTimeScaleCandidate.interpolateStream(raw, pitch: pitch,
                maximumOutputBytes: 8_000_000).pcm
        } else {
            var filters = try chain.map { try StreamFilterChainCandidate(researchFilterText: $0) }
            var data = Data(capacity: raw.count)
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(120))
            for offset in stride(from: 0, to: raw.count, by: 262_144) {
                try Task.checkCancellation()
                guard clock.now < deadline else { throw ResourceError.rejected("player_audio_filter_timeout") }
                var block = raw.subdata(in: offset..<min(raw.count, offset + 262_144))
                if filters != nil {
                    try filters?.applyPCM16LittleEndian(to: &block)
                } else if let volume {
                    try volume.applyPCM16LittleEndian(to: &block)
                }
                data.append(block)
            }
            samples = data
        }
        // A self-contained PCM header allows AVAudioPlayer to preserve
        // the input sample boundaries when exchanging a filtered stream.
        var wav = Data(capacity: samples.count + 44)
        func append<T: FixedWidthInteger>(_ val: T) {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { wav.append(contentsOf: $0) }
        }
        wav.append(Data("RIFF".utf8))
        append(UInt32(samples.count + 36))
        wav.append(Data("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(2))
        append(UInt32(44_100))
        append(UInt32(176_400))
        append(UInt16(4))
        append(UInt16(16))
        wav.append(Data("data".utf8))
        append(UInt32(samples.count))
        wav.append(samples)
        return wav
    }
}
