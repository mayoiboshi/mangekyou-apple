import Foundation
import MangekyouCore

/// Only the active first-title menu may use these single-shot sounds.
/// Returning nil leaves unsupported requests outside the menu mixer.
enum FirstMenuAudio {
    private static let effects = [
        "data7.pack/misc/sys_cancel.ogg": "2ce3aefdd9590bbd35f54299f7f4ade84e2625a76e835bbf9fccc52320433ed7",
        "data7.pack/misc/sys_onclick.ogg": "4a3d64c2e15d3b1ccb797b5d0868d0f481895d32d825355151f1bcfea5040dda",
        "data7.pack/misc/sys_onmouse.ogg": "93ba2d39db12dde7adf8e42f59976e2797ebb75d37d821a658dabeed953a3e21"
    ]

    // The title's buttons bind the same system cues as the dialogue
    // toolbar, but omit its explicit vtn,3. Always prefer an explicit type.
    static func fallbackType(for source: ScriptLocation) -> Int32? {
        effects[source.sourceFile] == source.sourceSHA256 ? 3 : nil
    }

    static func resolve(_ task: ScriptMachine, source: ScriptLocation, channel: UInt64,
                        entry: String?) throws -> (isVoice: Bool, previewVolume: Int32?)? {
        guard let entry = entry?.lowercased(),
              task.soundPlaybackRepeatCount == 0, !task.soundPlaybackPreservesPosition,
              source.sourceSHA256 == source.rangeSHA256 else { return nil }
        let stream = ScriptMachine.streamSaveChannelIndex(channel)
        if entry == "@@!config", stream == 14,
           task.playbackStatus.currentLocation?.sourceSHA256 == ScriptMachine.firstConfigurationPage,
           source.sourceSHA256 == "4442ed46fc425db55ec727322b1db28b95cb011e0c48f94d719428fa6cd94366" {
            // Layout.s snapshots the per-button volume when the page opens.
            // Resolve the same parameter at playback so reopening a muted
            // category and raising it cannot leave its test sound silent.
            let fields = ["#BGMVolume", "#VoiceVolume", "#SEVolume", "#SysSEVolume", "#MovieVolume"]
            guard let active = task.researchActiveAudioSnapshots.first(where: {
                      $0.kind == "stream" && $0.index == stream
                  }), let index = active.appliedVolumeType ?? active.volumeType,
                  fields.indices.contains(Int(index)),
                  let level = try task.value(named: fields[Int(index)]).integer, (0...100).contains(level) else {
                throw ResourceError.rejected("first_audio_preview_level")
            }
            return (false, level)
        }
        if entry == "@@!log", task.isLinkedLogTask, stream == 14,
           task.playbackStatus.currentLocation?.sourceSHA256 == ScriptMachine.firstLogScript,
           source.sourceFile.hasPrefix("data1.pack/voice/"), source.sourceFile.hasSuffix(".ogg") {
            return (true, nil)
        }
        guard ["@@!load", "@@!save", "@@!config", "@@!reset", "@@!log", "@@!quit"].contains(entry),
              stream != nil || ScriptMachine.directSoundChannelIndex(channel) != nil,
              effects[source.sourceFile] == source.sourceSHA256 else { return nil }
        return (false, nil)
    }
}

struct FirstSceneAudio: Sendable {
    static let sourceDigest = "0e88d40fe266f04f24ec401dd8b2b91306b0d2b22bb7e822503e5ef7a8e3447b"
    let id: UUID
    let handle: UInt64
    let bytes: Data
    let volume: Int32

    static func resolve(_ request: ScriptMachine.MoviePlaybackRequest,
                        objects: [ScriptMachine.TheoraObjectSnapshot],
                        audio: (ScriptLocation) throws -> Data) throws -> FirstSceneAudio? {
        let source = request.resource
        let owners = objects.filter { $0.playing && $0.sourceFile == source.sourceFile }
        guard owners.count == 1, let object = owners.first, object.loop != (source.sourceSHA256 == sourceDigest) else {
            throw ResourceError.rejected("first_scene_video_instance")
        }
        guard !object.loop else { return nil }
        guard let volume = request.volume, (0...256).contains(volume) else {
            throw ResourceError.rejected("first_scene_video_volume")
        }
        return try FirstSceneAudio(id: UUID(), handle: object.id, bytes: audio(source), volume: volume)
    }
}
