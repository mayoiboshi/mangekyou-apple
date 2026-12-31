import Foundation

// Capture exactly the mix of the current script task. A channel's own
// envelope lives separately so a slider change never restarts a fade.
extension ScriptMachine {
    package func desktopAudioBuses(for buttons: Set<UInt64>) throws ->
        (levels: [Int32: Int32], channels: [UInt64: Int32], buttonLevels: [UInt64: Int32]) {
        guard nativeCommandProfile == .title03 else { throw ResourceError.rejected("third_audio_profile") }
        let channels = storage.soundChannels.compactMapValues { sound -> Int32? in
            sound.playing ? (sound.appliedVolumeType ?? sound.volumeType ?? 0) : nil
        }
        let buttonTypes = buttons.reduce(into: [UInt64: Int32]()) { result, handle in
            result[handle] = storage.buttonVolumeType[handle] ?? 0
        }
        let types = Set<Int32>([0, 1, 2, 3, 4]).union(channels.values).union(buttonTypes.values)
        var levels: [Int32: Int32] = [:]
        for type in types {
            let mute = try storage.configAudioSlot(type, volume: false)
            let value = try storage.configAudioSlot(type, volume: true)
            guard (0...256).contains(value) else { throw ResourceError.rejected("third_audio_bus_level") }
            levels[type] = mute == 1 ? 0 : value
        }
        // Keep this adapter tied to the same calculation as the live CLI.
        guard try soundCategoryGains() == channels.mapValues({ levels[$0] ?? -1 }) else {
            throw ResourceError.rejected("third_audio_bus_mismatch")
        }
        return (levels, channels, buttonTypes.mapValues { levels[$0] ?? 0 })
    }
}
