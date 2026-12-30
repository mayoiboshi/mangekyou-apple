import CoreGraphics
import Foundation
import MangekyouCore
import MangekyouMedia

/// The local bundle is a launcher for this Orchard task. Its resources contain
/// paths only. Save data, source game and verified playback copies stay apart.
enum SecondLocalLaunch {
    static let caution = "b214644ca77b96630888fe89b3cdbd1d13ae0d7b8ae11dcac6ab7fc7384a0d8d"
    static let cautionScript = "259076c3394f44e29f88d23a98e2f1efb512a45b8ac39548e214ffb416fdcf6b"
    static let titleButton = "558f0734ff5ef5672058deafec76d8d0ec128446bfb9ad57b81307efe691a8e4"
    static let titleFrame = "557864bfb5f82d8a63156542bd6697c89b79cac00032b4eb9df56439c2285895"
    static let dialogText = SecondTitleProfile.dialogSurfaceSHA
    static let dialogButtons: Set<String> = [
        "5d3dd3a776f72bd36c6d27fa87a3d255c17e9cfcfabb4ccaeaea9fd55cf3dbe1",
        "33c58beca2899fa597660cab219ffa1fecda5401544f00e954a5a23309cbde3d",
    ]
    static let dialogFrame = "8eebcdec175050a8304d016092815ef3f27da8b7ba572f96b6bdd65ae659b56a"
    static let portrait = ScriptImageRecipe.secondPortrait
    static let windowFrame = "8ad6397cfdb2e0e06235ba2a7540361c33fc87a4efca770d9b7f15ab8bc5c04d"
    static let configButton = "b113d335b3f66e3132fd9ab84cc8ff7083ae79246575ee666368a138c41a5abe"
    static let windowMotion = "49c040e37eebc295e9fc2b8fdf9db40e70cc773dd41ab9ae486e95dd84cdda39"
    static let profile = "mangekyou.title02.orchard.v1"
    static var displayName: String { name(chinese: initialLanguage == .chinese) }
    static func name(chinese: Bool) -> String { chinese ? "美少女万华镜 2 · 勿忘草与永远的少女" : "美少女万華鏡―忘れな草と永遠の少女―" }
    static let executable = "美少女万華鏡２.exe"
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

    static var galleryMode: String? {
        guard checking else { return nil }
        switch checkMode {
        case "cg","cg-motion": return "CG 鉴赏"
        case "memory","memory-choice": return "回想"
        case "music": return "音乐鉴赏"
        default: return nil
        }
    }

    static var fastChoices: [Int32]? {
        guard checking else { return nil }
        switch checkMode {
        case "route-a": return [0,0,0,1]
        case "route-b": return [0,0,0,0,0,0]
        case "route-c": return [0,0,0,0,1]
        case "route-d": return [0,0,0,0,0,1]
        default: return nil
        }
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
            case "automatic", "voice-auto", "history", "story", "interrupt", "read-only", "route-a", "route-b", "route-c", "route-d":
                arguments += ["--advance-to-dialogue"]
            case "cold-a", "cold-b", "cold-c", "cold-d": arguments += ["--check-title-quit=yes"]
            case "manual","option","cg","cg-motion","music","memory","memory-choice": break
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
              try game.read(executable, limit: 4 * 1024 * 1024).sha256Hex == SecondTitleProfile.executableSHA256 else {
            throw ResourceError.rejected("second_player_identity_mismatch")
        }
        try FifthMediaTools.verify(decoder)
    }

    /// BGRA rows in the same top-down order used by the saved-frame renderer.
    static func image(_ canvas: [[SIMD4<UInt8>]]) throws -> CGImage {
        guard let width = canvas.first?.count, width > 0, width <= 1280, canvas.count <= 720,
              canvas.allSatisfy({ $0.count == width }) else { throw ResourceError.rejected("second_canvas_size") }
        let stride = width * 4
        var data = Data(capacity: stride * canvas.count)
        for row in canvas { row.withUnsafeBytes { data.append(contentsOf: $0) } }
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(width: width, height: canvas.count, bitsPerComponent: 8, bitsPerPixel: 32,
                  bytesPerRow: stride, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)],
                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw ResourceError.rejected("second_canvas_image")
        }
        return image
    }
}
