import Foundation
import MangekyouCore

private extension PlayerLanguage {
    var firstBank: String { self == .chinese ? "player-zh-Hans" : "player" }
}

/// An Orchard development bundle points at its original task. Copying the
/// application alone never transfers game files, tools or player progress.
struct FirstLocalLaunch: Decodable {
    static let isBundled = Bundle.main.object(forInfoDictionaryKey: "MangekyouFirstPlayer") as? Bool == true
    static let isChecking = (isBundled || ProcessInfo.processInfo.environment["MANGEKYOU_FIRST_DIRECT_CHECK"] == "1") &&
        ProcessInfo.processInfo.environment["MANGEKYOU_FIRST_CHECK"] == "1"
    static let startupCheck = isChecking && ProcessInfo.processInfo.environment["MANGEKYOU_FIRST_STARTUP"] == "1"
    static let checkSettings = isChecking && ProcessInfo.processInfo.environment["MANGEKYOU_FIRST_SETTINGS"] == "1"
    static let fastPreview = isChecking && ProcessInfo.processInfo.environment["MANGEKYOU_FIRST_PREVIEW"] == "1"
    static let stopAtOptions = isChecking && ProcessInfo.processInfo.environment["MANGEKYOU_FIRST_OPTIONS"] == "1"
    static let offersChinese = Bundle.main.object(forInfoDictionaryKey: "MangekyouFirstChinese") as? Bool == true
    static let displayName = "美少女万華鏡―呪われし伝説の少女―"
    static let chineseDisplayName = "美少女万华镜 01 · 简体中文"
    let workspace: String
    let root: String
    let game: String
    let mount: String
    let manifest: [String:String]
    let chineseManifest: [String:String]?

    static func loadTranslation(digest: String?, game: SafeDirectory, catalog: Data,
                                readReplay: (String, Int) throws -> Data) throws -> FirstChinesePatch {
        guard digest == FirstChinesePatch.mapDigest else {
            throw ResourceError.rejected("first_chinese_profile_required")
        }
        return try FirstChinesePatch(
            index: readReplay("first-zh.json", 2 * 1024 * 1024),
            archive: game.read("GameData/data8.pack", limit: 16 * 1024 * 1024),
            catalogSHA256: catalog.sha256Hex)
    }

    // Finder and CLI launches share a preference outside both save banks.
    // Test windows never write this file.
    static func remember(_ language: PlayerLanguage, slots: URL) throws {
        let bank = slots.deletingLastPathComponent()
        guard !isChecking, slots.lastPathComponent == "slots", bank.lastPathComponent == language.firstBank,
              bank.deletingLastPathComponent().lastPathComponent == "title01" else {
            throw ResourceError.rejected("first_language_invalid_bank")
        }
        let settings = try SafeDirectory(bank.deletingLastPathComponent().appendingPathComponent("desktop"))
        let value = Data(language.rawValue.utf8)
        if (try? settings.read("language.txt", limit: 8)) != value {
            try settings.replaceAtomically("language.txt", data: value, limit: 8)
        }
    }

    static func traceStartup(_ event: String) {
        guard startupCheck else { return }
        let time = DispatchTime.now().uptimeNanoseconds
        FileHandle.standardError.write(Data("player_start01 event=\(event) uptime_ns=\(time)\n".utf8))
    }

    static func prepare(_ arguments: [String]) throws -> PlayerLaunch {
        traceStartup("begin")
        let slots = startupCheck ? PlayerLaunch(arguments: arguments)?.saveURL : nil
        return try load(testSlots: slots, starting: true)
    }

    static func load(language requested: PlayerLanguage? = nil, testSlots: URL? = nil,
                     starting: Bool = false) throws -> PlayerLaunch {
        guard isBundled, let resources = Bundle.main.resourceURL else {
            throw ResourceError.rejected("first_player_not_bundled")
        }
        let candidate = isChecking && FileManager.default.fileExists(atPath: resources.appendingPathComponent("Check01.json").path)
        let json = try SafeDirectory(resources).read(candidate ? "Check01.json" : "Playback01.json", limit: 16384)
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
        let explicit = ProcessInfo.processInfo.environment["MANGEKYOU_FIRST_LANGUAGE"].flatMap(PlayerLanguage.init(rawValue:))
        let settings = try SafeDirectory(base.appendingPathComponent("state/title01/desktop"))
        let saved = (try? settings.read("language.txt", limit: 8))
            .flatMap { PlayerLanguage(rawValue: String(decoding: $0, as: UTF8.self)) }
        let language = requested ?? explicit ?? (profile.chineseManifest == nil ? .japanese : saved ?? .chinese)
        let chinese = language == .chinese
        let path = chinese ? "repos/Mangekyou/private/title-01/desktop-zh-Hans/profile" :
            (candidate ? "scratch/gui01/candidate" : "state/title01/desktop/profile")
        let replay = try SafeDirectory(base.appendingPathComponent(path))
        let expected = chinese ? profile.chineseManifest : profile.manifest
        let names = ["combined-catalog.json", "image-recipe.json", "summary.json"] + (chinese ? ["first-zh.json"] : [])
        for name in names {
            guard try replay.read(name, limit:32*1024*1024).sha256Hex == expected?[name] else {
                throw ResourceError.rejected("first_replay_profile_changed")
            }
        }
        let decoder = data.appendingPathComponent("strict-host/r332/media/ffmpeg/9.1/bin/ffmpeg")
        // On startup the window can initialize in parallel with the media
        // check. A language change still verifies before leaving the old bank.
        if !starting { try FifthMediaTools.verify(decoder) }
        let saves: SafeDirectory
        if isChecking {
            // A language switch in a window probe stays in that probe's bank.
            guard let testSlots, testSlots.lastPathComponent == "slots",
                  testSlots.deletingLastPathComponent().lastPathComponent.count == 19,
                  testSlots.deletingLastPathComponent().lastPathComponent.allSatisfy(\.isNumber),
                  testSlots.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path ==
                    base.appendingPathComponent("state/title01/gui-checks").standardizedFileURL.path else {
                throw ResourceError.rejected("first_test_slots_required")
            }
            let test = try SafeDirectory(testSlots.deletingLastPathComponent())
            let original = ProcessInfo.processInfo.environment["MANGEKYOU_FIRST_LANGUAGE"] ?? "jp"
            saves = try test.ensureSubdirectory(original == language.rawValue ? "slots" : "slots-" + language.rawValue)
        } else {
            let parent = try SafeDirectory(base.appendingPathComponent("state/title01"))
            saves = try parent.ensureSubdirectory(language.firstBank).ensureSubdirectory("slots")
        }
        guard var launch = PlayerLaunch(arguments:[
            "--game-dir",game.path,"--assets-dir",data.appendingPathComponent("desktop/assets").path,
            "--replay-dir",replay.root.path,"--ffmpeg",decoder.path,"--save-dir",saves.root.path
        ] + (startupCheck ? ["--check-title-quit=yes"] : [])) else {
            throw ResourceError.rejected("first_launch_arguments")
        }
        if starting {
            launch.firstMediaVerification = Task.detached(priority: .userInitiated) {
                try FifthMediaTools.verify(decoder)
                traceStartup("verified")
            }
        }
        return launch
    }
}
