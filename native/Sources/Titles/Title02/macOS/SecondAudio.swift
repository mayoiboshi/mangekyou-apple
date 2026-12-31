import MangekyouCore

/// Only two menu sound sources belong to this edition. Playback, filtering
/// and channel mixing are shared across titles.
enum SecondMenuAudio {
    static func accepts(
        _ task: ScriptMachine, source: ScriptLocation,
        channel: UInt64, entry: String?
    ) throws -> Bool {
        let stream = ScriptMachine.streamSaveChannelIndex(channel)
        guard task.phase == .waitingForMedia else { return false }
        if ScriptMachine.directSoundChannelIndex(channel) == 12 {
            guard source.sourceFile == "data7.pack/misc/sys_cancel.wav",
                source.sourceSHA256 == "8e5b4fd237334e4e97d911db6534809e6cac09bff847e2f13addf2fbb8f02ca5",
                task.activeDirectPlaybackSnapshots[channel]?.source == source
            else {
                throw ResourceError.rejected("second_menu_cancel_identity")
            }
        } else if entry?.lowercased() == "@@!config", stream == 14 {
            guard source.sourceFile == "data7.pack/script/config/soundtest.ogg",
                source.sourceSHA256 == "e2b894389ffa44c1acc6a0ea17299a4eb20b48c5d73916e6d57c08e53fbee183"
            else {
                throw ResourceError.rejected("second_menu_preview_identity")
            }
        } else {
            return false
        }
        guard task.soundPlaybackRepeatCount == 0, !task.soundPlaybackPreservesPosition,
            source.sourceSHA256 == source.rangeSHA256
        else {
            throw ResourceError.rejected("second_menu_sound_state")
        }
        return true
    }
}
