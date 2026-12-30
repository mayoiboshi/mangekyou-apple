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

    private static let firstEffects = [
        "data7.pack/misc/sys_cancel.ogg": "2ce3aefdd9590bbd35f54299f7f4ade84e2625a76e835bbf9fccc52320433ed7",
        "data7.pack/misc/sys_onclick.ogg": "4a3d64c2e15d3b1ccb797b5d0868d0f481895d32d825355151f1bcfea5040dda",
        "data7.pack/misc/sys_onmouse.ogg": "93ba2d39db12dde7adf8e42f59976e2797ebb75d37d821a658dabeed953a3e21"
    ]

    init?(_ task: ScriptMachine, entry: String?, secondTitle: Bool = false) throws {
        guard let source = task.soundPlaybackRequest, let channel = task.soundPlaybackChannel else { return nil }
        let stream = ScriptMachine.streamSaveChannelIndex(channel)
        if secondTitle {
            guard task.phase == .waitingForMedia else { return nil }
            if ScriptMachine.directSoundChannelIndex(channel) == 12 {
                guard source.sourceFile == "data7.pack/misc/sys_cancel.wav",
                      source.sourceSHA256 == "8e5b4fd237334e4e97d911db6534809e6cac09bff847e2f13addf2fbb8f02ca5",
                      task.activeDirectPlaybackSnapshots[channel]?.source == source else {
                    throw ResourceError.rejected("second_menu_cancel_identity")
                }
            } else if entry?.lowercased() == "@@!config", stream == 14 {
                guard source.sourceFile == "data7.pack/script/config/soundtest.ogg",
                      source.sourceSHA256 == "e2b894389ffa44c1acc6a0ea17299a4eb20b48c5d73916e6d57c08e53fbee183" else {
                    throw ResourceError.rejected("second_menu_preview_identity")
                }
            } else { return nil }
            guard task.soundPlaybackRepeatCount == 0, !task.soundPlaybackPreservesPosition,
                  source.sourceSHA256 == source.rangeSHA256 else {
                throw ResourceError.rejected("second_menu_sound_state")
            }
            isVoice = false
        } else if task.usesFirstTitleWindow {
            // The first title’s system scripts request their own short, single-shot
            // effects. Keep the task channel separate from story playback.
            guard let entry = entry?.lowercased(),
                  task.soundPlaybackRepeatCount == 0, !task.soundPlaybackPreservesPosition,
                  source.sourceSHA256 == source.rangeSHA256 else { return nil }
            if entry == "@@!config", stream == 14,
               task.playbackStatus.currentLocation?.sourceSHA256 == ScriptMachine.firstConfigurationPage,
               source.sourceSHA256 == "4442ed46fc425db55ec727322b1db28b95cb011e0c48f94d719428fa6cd94366" {
                isVoice = false
            } else if entry == "@@!log", task.isLinkedLogTask, stream == 14,
               task.playbackStatus.currentLocation?.sourceSHA256 == ScriptMachine.firstLogScript,
               source.sourceFile.hasPrefix("data1.pack/voice/"), source.sourceFile.hasSuffix(".ogg") {
                isVoice = true
            } else {
                guard ["@@!load", "@@!save", "@@!config", "@@!reset", "@@!log", "@@!quit"].contains(entry),
                      stream != nil || ScriptMachine.directSoundChannelIndex(channel) != nil,
                      Self.firstEffects[source.sourceFile] == source.sourceSHA256 else { return nil }
                isVoice = false
            }
        } else {
            guard let index = stream else { return nil }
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
        }
        self.source = source
        self.channel = channel
        filter = .current(in: task, channel: channel)
        let category = try task.soundCategoryGains(only: [channel])[channel]
        let volume = task.soundPlaybackInitialVolume ?? task.immediateSoundVolumes[channel]
        let position = task.immediateSoundPans[channel]
        if secondTitle && (category == nil || volume == nil || position == nil) {
            throw ResourceError.rejected("second_menu_sound_state")
        }
        gain = Float(category ?? 256) / 256 * Float(min(ScriptMachine.maximumNativeStreamVolume, max(0, volume ?? 256))) / 256
        pan = Float(min(256, max(-256, position ?? 0))) / 256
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
