import Foundation
import AVFoundation
import MangekyouCore

extension AVAudioPlayer {
    /// Fades may exceed unity. Clamp only the final output.
    func applyGameVolume(_ source: Float, category: Float, master: Float) {
        let output = min(1, source * category * master)
        if volume != output { volume = output }
    }
}

struct PlayerButtonAudio: Sendable {
    let source: ScriptLocation
    let gain: Float
}

/// Menu audio belongs to the suspended task. Do not replace a story stream or its save cursor.
struct FifthMenuSound {
    let source: ScriptLocation
    let channel: UInt64
    let filter: FifthAudioFilter
    let sourceGain: Float
    let gain: Float
    let pan: Float
    let isVoice: Bool

    init?(_ task: ScriptMachine, entry: String?, secondTitle: Bool = false) throws {
        guard let source = task.soundPlaybackRequest, let channel = task.soundPlaybackChannel else { return nil }
        let stream = ScriptMachine.streamSaveChannelIndex(channel)
        var previewVolume: Int32?
        if secondTitle {
            guard try SecondMenuAudio.accepts(task, source: source, channel: channel, entry: entry) else { return nil }
            isVoice = false
        } else if task.usesFirstTitleWindow {
            guard let cue = try FirstMenuAudio.resolve(task, source: source, channel: channel, entry: entry)
            else { return nil }
            isVoice = cue.isVoice
            previewVolume = cue.previewVolume
        } else {
            guard let index = stream,
                  let voice = try FifthTitle.menuSoundIsVoice(task, source: source, index: index, entry: entry)
            else { return nil }
            isVoice = voice
        }
        self.source = source
        self.channel = channel
        filter = .current(in: task, channel: channel)
        let category = try task.soundCategoryGains(only: [channel])[channel]
        let volume = previewVolume ?? task.soundPlaybackInitialVolume ?? task.immediateSoundVolumes[channel]
        let position = task.immediateSoundPans[channel]
        if secondTitle && (category == nil || volume == nil || position == nil) {
            throw ResourceError.rejected("second_menu_sound_state")
        }
        sourceGain = Float(min(ScriptMachine.maximumNativeStreamVolume, max(0, volume ?? 256))) / 256
        gain = Float(category ?? 256) / 256 * sourceGain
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
