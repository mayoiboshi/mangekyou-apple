import Foundation
import MangekyouCore

/// Paths are written into the local bundle at installation. Neither the
/// game nor its media are embedded in the application.
struct FifthLocalLaunch: Decodable, Sendable {
    let game: String
    let assets: String
    let profile: String
    let decoder: String
    let saves: String
    let simplifiedChineseSaves: String?

    static var isBundled: Bool {
        Bundle.main.object(forInfoDictionaryKey: "MangekyouFifthPlayer") as? Bool == true
    }

    static let selfCheck = isBundled && Array(CommandLine.arguments.dropFirst()) == ["--verify-title05"]

    static func load() throws -> PlayerLaunch {
        guard let resources = Bundle.main.resourceURL, isBundled else {
            throw ResourceError.rejected("fifth_local_player_missing")
        }
        let bytes = try SafeDirectory(resources).read("Playback05.json", limit: 32 * 1024)
        let selected = try JSONDecoder().decode(Self.self, from: bytes)
        var arguments = ["--assets-dir", selected.assets, "--replay-dir", selected.profile,
                         "--game-dir", selected.game, "--ffmpeg", selected.decoder]
        if let route = FifthRoute.selected {
            arguments += try route.arguments(for: selected)
        } else if selfCheck {
            let location = ProcessInfo.processInfo.environment["TMPDIR"] ?? FileManager.default.temporaryDirectory.path
            guard let canonical = location.withCString({ realpath($0, nil) }) else {
                throw ResourceError.system("player_verification_temporary_root", errno)
            }
            let root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            free(canonical)
            var protectedPaths = [selected.game, selected.assets, selected.profile, selected.saves]
            if let chinese = selected.simplifiedChineseSaves { protectedPaths.append(chinese) }
            for readOnly in protectedPaths {
                let protected = URL(fileURLWithPath: readOnly).resolvingSymlinksInPath().standardizedFileURL
                guard !root.pathComponents.starts(with: protected.pathComponents) else {
                    throw ResourceError.rejected("fifth_player_verification_root")
                }
            }
            let scratch = try SafeDirectory(root).ensureSubdirectory("title05-check-\(UUID().uuidString)")
            arguments += ["--save-dir", scratch.root.path, "--check-title-quit=yes"]
        } else {
            arguments += ["--save-dir", selected.saves]
        }
        guard var launch = PlayerLaunch(arguments: arguments) else {
            throw ResourceError.rejected("fifth_local_paths_unavailable")
        }
        if let chinese = selected.simplifiedChineseSaves {
            guard FifthRoute.selected == nil, let local = launch.saveURL else {
                throw ResourceError.rejected("fifth_chinese_story_profile")
            }
            if selfCheck {
                // Self-check only uses its temporary bank.
                launch.simplifiedChineseSaves = local
            } else {
                let sibling = local.deletingLastPathComponent().appendingPathComponent("SimplifiedChinese", isDirectory: true)
                guard local.lastPathComponent == "SaveData", sibling.path == chinese else {
                    throw ResourceError.rejected("fifth_chinese_bank_invalid")
                }
                launch.simplifiedChineseSaves = try SafeDirectory(sibling).root
            }
        }
        return launch
    }
}
