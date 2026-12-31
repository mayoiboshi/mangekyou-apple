import Foundation
import MangekyouCore

/// The local bundle is a launcher for this Orchard task. Its resources contain
/// paths only. Save data, source game and verified playback copies stay apart.
enum SecondLocalLaunch {
    static var displayName: String { name(chinese: initialLanguage == .chinese) }
    static func name(chinese: Bool) -> String { chinese ? "美少女万华镜 2 · 勿忘草与永远的少女" : "美少女万華鏡―忘れな草と永遠の少女―" }
    static let isBundled = Bundle.main.object(forInfoDictionaryKey: "MangekyouSecondPlayer") as? Bool == true
    static let checking = isBundled && CommandLine.arguments.dropFirst().first == "--verify-title02"

    static let checkMode: String = {
        let tag = CommandLine.arguments.last ?? ""
        return tag.hasPrefix("zh-") ? String(tag.dropFirst(3)) : tag
    }()
    static let initialLanguage: PlayerLanguage = {
        guard isBundled else { return .japanese }
        if checking { return CommandLine.arguments.last?.hasPrefix("zh-") == true ? .chinese : .japanese }
        if CommandLine.arguments.contains("--japanese") { return .japanese }
        if CommandLine.arguments.contains("--chinese") { return .chinese }
        return UserDefaults.standard.string(forKey:"orchard.second.language") == "ja" ? .japanese : .chinese
    }()

    // The session and the save bank must agree even after a change at the
    // title screen. Process arguments describe only the initial session.
    static func language(at saves: URL?) throws -> PlayerLanguage {
        guard isBundled else { return .japanese }
        guard let saves else { throw ResourceError.rejected("second_settings_missing_bank") }
        if checking {
            if saves.lastPathComponent == "slots" { return initialLanguage }
            if saves.lastPathComponent == "slots-alternate" {
                return initialLanguage == .chinese ? .japanese : .chinese
            }
        } else if saves.deletingLastPathComponent().lastPathComponent == "title02" {
            if saves.lastPathComponent == "zh-Hans" { return .chinese }
            if saves.lastPathComponent == "slots" { return .japanese }
        }
        throw ResourceError.rejected("second_language_invalid_bank")
    }

    static func remember(_ language: PlayerLanguage) {
        guard !checking else { return }
        UserDefaults.standard.set(language == .chinese ? "zh-Hans" : "ja", forKey: "orchard.second.language")
    }

    private struct Installation: Decodable {
        let workspace: String
        let game: String
    }

    static func load(language requested: PlayerLanguage? = nil) throws -> PlayerLaunch {
        let language = requested ?? initialLanguage
        guard isBundled, let resources = Bundle.main.resourceURL else {
            throw ResourceError.rejected("second_player_not_bundled")
        }
        let bytes = try SafeDirectory(resources).read("Playback02.json", limit: 16 * 1024)
        let paths = try JSONDecoder().decode(Installation.self, from: bytes)
        let work = try SafeDirectory(URL(fileURLWithPath: paths.workspace, isDirectory: true))
        let game = try SafeDirectory(URL(fileURLWithPath: paths.game, isDirectory: true))
        guard paths.workspace == work.root.path, paths.game == game.root.path,
              !work.root.pathComponents.starts(with: game.root.pathComponents),
              !game.root.pathComponents.starts(with: work.root.pathComponents),
              Bundle.main.bundleURL.pathComponents.starts(with: work.root.pathComponents + ["scratch", "title02", "desktop"]) else {
            throw ResourceError.rejected("second_local_roots")
        }
        let root = try SafeDirectory(work.root.appendingPathComponent("repos/Mangekyou/private/title-02"))
        let assets = try SafeDirectory(root.root.appendingPathComponent("matrix-assets"))
        let replay = try SafeDirectory(root.root.appendingPathComponent("playback-r16"))
        let decoder = root.root.appendingPathComponent("tools/r332/media/ffmpeg/9.1/bin/ffmpeg")
        var arguments = ["--assets-dir", assets.root.path, "--replay-dir", replay.root.path,
                         "--game-dir", game.root.path, "--ffmpeg", decoder.path]
        if checking {
            let checks = Array(CommandLine.arguments.dropFirst(2))
            guard checks.count == 2, checks[0].range(of: "^[a-z][a-z0-9-]{0,31}$", options: .regularExpression) != nil else {
                throw ResourceError.rejected("second_window_check_arguments")
            }
            let area = try SafeDirectory(work.root.appendingPathComponent("scratch/title02/windows/\(checks[0])"))
            let bank = try area.ensureSubdirectory(language == initialLanguage ? "slots" : "slots-alternate")
            arguments += ["--save-dir", bank.root.path]
            switch checkMode {
            case "title": arguments += ["--check-title-quit=yes"]
            case "save": arguments += ["--check-dialogue-save-write-clicks=2", "--check-dialogue-save-write=SaveData0.svd"]
            case "load": arguments += ["--check-experimental-save-adoption=SaveData0.svd"]
            case "load-in-game": arguments += ["--continue-after-save-adoption-clicks=3", "--check-dialogue-save-adoption=SaveData0.svd"]
            case "quick-save", "skip-save": arguments += ["--check-quick-save"]
            case "quick-load", "skip-load": arguments += ["--check-quick-load"]
            case "escape": arguments += ["--check-load-escape"]
            case "letterbox", "first-choice", "automatic", "voice-auto", "history", "story", "interrupt", "read-only", "route-a", "route-b", "route-c", "route-d":
                arguments += ["--advance-to-dialogue"]
            case "cold-a", "cold-b", "cold-c", "cold-d": arguments += ["--check-title-quit=yes"]
            case "manual","commands","option","cg","cg-motion","music","memory","memory-choice": break
            default: throw ResourceError.rejected("second_window_check_mode")
            }
        } else {
            let bank = try work.ensureSubdirectory("state").ensureSubdirectory("title02")
                .ensureSubdirectory(language == .chinese ? "zh-Hans" : "slots")
            arguments += ["--save-dir", bank.root.path]
        }
        guard let launch = PlayerLaunch(arguments: arguments) else {
            throw ResourceError.rejected("second_local_launch_invalid")
        }
        return launch
    }

    static func verify(catalog: Data, summary: Data, recipe: Data, game: SafeDirectory,
                       configuration: Data, decoder: URL) throws {
        guard catalog.sha256Hex == "7d0f1cbe1263218abedf8057f678ee730618c68a819c8a13c55cb0674c30dc7e",
              summary.sha256Hex == "7c0cfc6d3d5639e2126563ee8d0130d15ac8df52089b54edfa0d1c415a0cbe3a",
              recipe.sha256Hex == "525c3442f1c426d722f12c620e0d162804f54aaf6d1e99b0d991de2c7aa4dea5",
              configuration.sha256Hex == SecondTitleProfile.configSHA256,
              try game.read(SecondTitleProfile.executable, limit: 4 * 1024 * 1024).sha256Hex == SecondTitleProfile.executableSHA256 else {
            throw ResourceError.rejected("second_player_identity_mismatch")
        }
        try FifthMediaTools.verify(decoder)
    }
}
