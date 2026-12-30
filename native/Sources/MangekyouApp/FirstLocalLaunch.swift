import Foundation
import MangekyouCore

/// An Orchard development bundle points at its original task. Copying the
/// application alone never transfers game files, tools or player progress.
struct FirstLocalLaunch: Decodable {
    static let isBundled = Bundle.main.object(forInfoDictionaryKey: "MangekyouFirstPlayer") as? Bool == true
    static let isChecking = isBundled && ProcessInfo.processInfo.environment["MANGEKYOU_FIRST_CHECK"] == "1"
    static let checkSettings = isChecking && ProcessInfo.processInfo.environment["MANGEKYOU_FIRST_SETTINGS"] == "1"
    static let displayName = "美少女万華鏡―呪われし伝説の少女―"
    let workspace: String
    let root: String
    let game: String
    let mount: String
    let manifest: [String:String]

    static func load() throws -> PlayerLaunch {
        guard isBundled, let resources = Bundle.main.resourceURL else {
            throw ResourceError.rejected("first_player_not_bundled")
        }
        let json = try SafeDirectory(resources).read("Playback01.json", limit: 16384)
        let profile = try JSONDecoder().decode(Self.self, from: json)
        let base = try SafeDirectory(URL(filePath:profile.root, directoryHint:.isDirectory)).root
        let game = try SafeDirectory(URL(filePath:profile.game, directoryHint:.isDirectory)).root
        let input = base.appendingPathComponent("inputs").appendingPathComponent(profile.mount)
        guard base.lastPathComponent == "work",
              profile.workspace.hasPrefix("ws-"), base.deletingLastPathComponent().lastPathComponent == profile.workspace,
              input.resolvingSymlinksInPath().standardizedFileURL.path == game.path,
              !FileManager.default.isWritableFile(atPath:game.path) else {
            throw ResourceError.rejected("first_mount_changed")
        }
        let data = base.appendingPathComponent("repos/Mangekyou/private/title-01")
        let replay = try SafeDirectory(base.appendingPathComponent("state/title01/desktop/profile"))
        for name in ["combined-catalog.json", "image-recipe.json", "summary.json"] {
            guard try replay.read(name, limit:32*1024*1024).sha256Hex == profile.manifest[name] else {
                throw ResourceError.rejected("first_replay_profile_changed")
            }
        }
        let decoder = data.appendingPathComponent("strict-host/r332/media/ffmpeg/9.1/bin/ffmpeg")
        try FifthMediaTools.verify(decoder)
        let saves = try SafeDirectory(base.appendingPathComponent("state/title01/player/slots"))
        guard let launch = PlayerLaunch(arguments:[
            "--game-dir",game.path,"--assets-dir",data.appendingPathComponent("desktop/assets").path,
            "--replay-dir",replay.root.path,"--ffmpeg",decoder.path,"--save-dir",saves.root.path
        ]) else { throw ResourceError.rejected("first_launch_arguments") }
        return launch
    }
}
