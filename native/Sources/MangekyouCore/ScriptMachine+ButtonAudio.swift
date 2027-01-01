import Foundation

extension ScriptMachine {
    package struct ResearchButtonSound: Sendable {
        package let source: ScriptLocation
        package let slot: Int32
        package let volumeType: Int32
        package let categoryGain: Int32
    }

    /// Resolve the sound attached to this enabled button. The saved volume
    /// type and the resource binding must both be available.
    package func researchButtonSound(_ handle: UInt64, slot: Int32,
                                     fallbackType: Int32? = nil) throws -> ResearchButtonSound {
        guard (0...1).contains(slot), storage.buttons.contains(handle),
              storage.enabledButtons.contains(handle), storage.buttonIsKnownUnlocked(handle),
              researchSceneOutputVisibility(handle) == true,
              let source = storage.buttonSounds[handle]?[slot],
              source.byteOffset == 0, source.byteLength > 0,
              source.rangeSHA256 == source.sourceSHA256,
              let type = storage.buttonVolumeType[handle] ?? fallbackType, (0..<32).contains(type) else {
            throw ResourceError.rejected("story_button_sound_binding_unavailable")
        }
        let mute = try storage.configAudioSlot(type, volume: false)
        let gain = try storage.configAudioSlot(type, volume: true)
        guard (0...1).contains(mute), (0...256).contains(gain) else {
            throw ResourceError.rejected("story_button_sound_gain_outside_profile")
        }
        return .init(source: source, slot: slot, volumeType: type, categoryGain: mute == 1 ? 0 : gain)
    }
}
