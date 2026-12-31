import Foundation
import AppKit
import MangekyouCore
import MangekyouMedia

/// Orchard-local launcher for the verified V5 loose edition. A catalog and
/// recipe are read directly from the immutable preparation profile.
enum ThirdDesktop {
    static let title = "美少女万華鏡―神が造りたもうた少女たち―"
    static let endingMovie = "9414d8ba1d587abba6661f5d3dbdc455c20cd9d8585739ebb8583236d5a54dbf"
    static let titleButton = "2fd8312ab60b139666aa35446036f4d61f6b4286ceba61c18d541ee5431af8da"
    static let menuEffects: Set<String> = [
        "aec28f026750b619ade2c5f40ab7566ee57e6c940e8abaa4a30d5cd61c8cd3ab",
        "c394dcbbaa8f37514ceef8268f5678fe4562fa5d17c6d1ab55621a9b8b1b012c",
        "906c7dff09398f13ca9eac3d64f6aa19b9a2f54b1b05cdf4f9cf93a17f071134"
    ]
    static let extraButton = "131b45530422551b2566ad5df5877998d1ef52c6b8e559b749be4ec993f568dd"
    static let extraChecks = ["album": "CG 鉴赏", "memory": "回想", "sound": "音乐鉴赏"]
    static let configButton = "b113d335b3f66e3132fd9ab84cc8ff7083ae79246575ee666368a138c41a5abe"
    static let titlePanel = "5e471af7d0b8b9071ee27b96f998ef9d797e2e94d2199f872a195c391416e1ce"
    static let dialogFrame = "8eebcdec175050a8304d016092815ef3f27da8b7ba572f96b6bdd65ae659b56a"
    static let dialogSurface = "e9e051914a635c38f06a211b0c1bc9789a0e373ce6ac3218657c6bb2b5863014"
    static let choicePlate = "7cbf1ca856c1e8718daed56cebd044adf3e3b132b440130a638462565510d401"
    static let titleBackgrounds: Set<String> = [
        "7156cb718e6377d36dcab1f6d60917c6f55863496d529a23b88af516faaa3631",
        "f97f2a1fd646cb345654048c0b6e8af4975488c72308ea2d78b331b4e938a996"
    ]
    static let executable = "美少女万華鏡３.exe"
    static let bundled = Bundle.main.object(forInfoDictionaryKey: "MangekyouThirdPlayer") as? Bool == true
    static let check = bundled ? ProcessInfo.processInfo.environment["MANGEKYOU_THIRD_CHECK"] : nil
    static let timedJourney = check == "journey" && ProcessInfo.processInfo.environment["MANGEKYOU_THIRD_CLOCK"] == "live"
    @MainActor private static var presented = 0
    @MainActor private static var logged = 0
    @MainActor private static var lastStep: Int?

    /// Long normal-clock runs produce many frames for a single line.
    /// Count every presentation, keeping new stops and every issue in the log.
    @MainActor static func shouldLog(step: Int, issue: Bool) -> Bool {
        guard timedJourney else { return true }
        presented += 1
        if !issue && lastStep == step { return false }
        lastStep = step
        logged += 1
        return true
    }
    static let journeyLimit: Int = {
        guard check == "journey", let input = ProcessInfo.processInfo.environment["MANGEKYOU_THIRD_LINES"],
              let limit = Int(input), (1...16000).contains(limit) else { return 0 }
        return limit
    }()
    static let journeyChoices: [Int32] = {
        guard check == "journey" || check == "skip", let input = ProcessInfo.processInfo.environment["MANGEKYOU_THIRD_CHOICES"],
              input.count <= 32, input.allSatisfy({ "01".contains($0) }) else { return [] }
        return input.compactMap { Int32(String($0)) }
    }()
    static let logoX = 337
    static let logoY = 159
    static let manifestSHA = "21213a0bda947212d340201353db328330df623957ca22461cd9d529df3c4b2e"
    static let configSHA = "aa3afec4bb5c8624065ac597231feeb6d21513de918e3b4d5854d309ccb16c04"
    static let exeSHA = "b79bc6069d2021c1fcfbcf649bd0b4cc9bbbfafae6ba13af9b7e057f0f6d1f37"
    static let decoderSHA = "7283bdb248f1665e216d483667405b916a0eb67e798198d3b8b9c3920f364f24"

    struct Launch: Decodable {
        let assets, game, replay, saves, decoder: String
    }

    @MainActor
    static func inspectWindow(_ stage: String) {
        let main = NSApp.windows.first { $0.isVisible && $0.contentView != nil && $0.frame.width > 500 && $0.sheetParent == nil }
        guard bundled, check == stage,
              let window = main,
              let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            FileHandle.standardError.write(Data("third_window_missing=1\n".utf8))
            NSApp.terminate(nil)
            return
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            let line = "third_window=\(stage) width=\(rep.pixelsWide) height=\(rep.pixelsHigh) sha256=\(png.sha256Hex)\n"
            FileHandle.standardError.write(Data(line.utf8))
            if ProcessInfo.processInfo.environment["MANGEKYOU_THIRD_TEST_SAVES"] != nil {
                let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
                try? png.write(to: root.appendingPathComponent(stage + ".png"), options: .withoutOverwriting)
            }
        }
        if !["shelf","config","journey"].contains(stage) { NSApp.terminate(nil) }
    }

    static func arguments() throws -> [String] {
        let profile = try JSONDecoder().decode(Launch.self, from: Data(
            contentsOf: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Third.json")))
        let probe = ProcessInfo.processInfo.environment["MANGEKYOU_THIRD_TEST_SAVES"]
        let folder = URL(fileURLWithPath: probe ?? profile.saves, isDirectory: true)
        guard (check == nil) == (probe == nil),
              folder.standardizedFileURL.resolvingSymlinksInPath().path == folder.path,
              URL(fileURLWithPath: profile.game).path != folder.path else {
            throw ResourceError.rejected("third_save_root_invalid")
        }
        if !FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
        }
        _ = try SafeDirectory(folder)
        var args = ["--game-dir", profile.game, "--assets-dir", profile.assets, "--replay-dir",profile.replay,
                    "--ffmpeg",profile.decoder, "--save-dir",folder.path]
        switch check {
        case nil: break
        case "quit": args.append("--check-title-quit=yes")
        case "story", "save", "walk", "live", "shelf", "reveal", "controls", "history", "forward":
            args.append("--advance-to-dialogue")
        case "skip":
            guard !journeyChoices.isEmpty else { throw ResourceError.rejected("third_skip_missing_choices") }
        case "journey":
            guard journeyLimit > 0, !journeyChoices.isEmpty else {
                throw ResourceError.rejected("third_journey_parameters")
            }
            args.append("--advance-to-dialogue")
        case "restore": break
        case "title", "config", "album", "memory", "sound": break
        default: throw ResourceError.rejected("third_unknown_check")
        }
        return args
    }

    // The first logo is a centered, zero-canvas child whose parent has a
    // zero translation in the static recipe. Align to Manual/html/02.jpg.
    // This is a host placement choice. The engine always sees the original.
    static func titleDisplayRecipe(_ data: Data) throws -> ScriptImageRecipe {
        let id = mainTitle
        guard let list = try JSONSerialization.jsonObject(with: data, options: [.mutableContainers]) as? NSArray else {
            throw ResourceError.rejected("third_invalid_display_recipe")
        }
        let rows = list.compactMap { $0 as? NSMutableDictionary }.filter { $0["container_sha256"] as? String == id }
        var count = 0
        for row in rows {
            guard let actions = row["partial_motion_timelines"] as? NSDictionary, let layers = actions["0"] as? NSArray else { continue }
            for case let layer as NSArray in layers {
                for case let key as NSDictionary in layer {
                    guard let offset = key["offset"] as? Int, [20331, 20771].contains(offset),
                          (key["texture_numbers"] as? [Int])?.first == 2, key["type"] as? Int == 4,
                          let fields = key["transform_fields"] as? NSMutableDictionary,
                          fields["0x84"] as? Int == 0, fields["0x88"] as? Int == 0 else { continue }
                    fields["0x84"] = logoX
                    fields["0x88"] = logoY
                    count += 1
                }
            }
        }
        guard count == 2 else { throw ResourceError.rejected("third_logo_layout_profile") }
        let encoded = try JSONSerialization.data(withJSONObject: list)
        return try JSONDecoder().decode(ScriptImageRecipe.self, from: encoded)
    }

    struct Manifest: Decodable {
        let files: [String:String]
    }

    static func checkedInputs(_ directory: SafeDirectory, game: URL, ffmpeg: URL) throws -> [String:Data] {
        let data = try directory.read("manifest.json", limit: 65536)
        let original = try SafeDirectory(game)
        guard data.sha256Hex == manifestSHA,
              try original.read(executable, limit: 32 * 1024 * 1024).sha256Hex == exeSHA,
              try SafeDirectory(ffmpeg.deletingLastPathComponent()).read("ffmpeg").sha256Hex == decoderSHA else {
            throw ResourceError.rejected("third_profile_identity")
        }
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        var result: [String:Data] = [:]
        for name in ["catalog.json","receipts.json","recipe.json","selection.json"] {
            let contents = try directory.read(name, limit: 4 * 1024 * 1024)
            guard manifest.files[name] == contents.sha256Hex else {
                throw ResourceError.rejected("third_profile_table_mismatch")
            }
            result[name] = contents
        }
        return result
    }
}

extension ThirdDesktop {
    @MainActor
    static func finishJourney(count: Int, choices: Int, returned: Bool) {
        if timedJourney {
            FileHandle.standardError.write(Data("third_clock=live presented=\(presented) logged=\(logged)\n".utf8))
        }
        let shown = NSApp.windows.contains { $0.isVisible && $0.contentView != nil && $0.frame.width > 500 }
        let line = "third_journey=\(count) choices=\(choices) returned=\(returned) visible=\(shown)\n"
        FileHandle.standardError.write(Data(line.utf8))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) }
    }
}
