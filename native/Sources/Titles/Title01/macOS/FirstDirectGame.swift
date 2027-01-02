import Foundation
import MangekyouCore

/// The public player needs only the selected game directory, a decoder and
/// a writable bank. Keep the existing direct Japanese bank at its old path.
struct FirstDirectGame: Sendable {
    static let chineseBank = "Title01-zh-Hans"
    private static let preference = "FirstTitleLanguage.txt"

    let root: URL
    let saves: URL
    let language: PlayerLanguage
    let offersChinese: Bool

    // An optional Finder shortcut stores just the two folders chosen at
    // build time. If either moved, return to the normal folder picker.
    static func shortcut() -> PlayerLaunch? {
        guard let game = Bundle.main.object(forInfoDictionaryKey: "MangekyouFirstDirectory") as? String,
              let saves = Bundle.main.object(forInfoDictionaryKey: "MangekyouFirstSaveRoot") as? String,
              game.hasPrefix("/"), saves.hasPrefix("/"),
              isFirstConfiguration(URL(fileURLWithPath: game)),
              (try? SafeDirectory(URL(fileURLWithPath: saves))) != nil else { return nil }
        return PlayerLaunch(arguments: ["--game-dir", game, "--save-dir", saves])
    }

    static func isFirstConfiguration(_ game: URL) -> Bool {
        guard let bytes = try? SafeDirectory(game).read("GameData/System/config.txt", limit: 1024 * 1024)
        else { return false }
        return bytes.sha256Hex == QlieTitleIdentity.title01ConfigSHA256
    }

    static func matches(_ game: SafeDirectory, assets: SafeDirectory? = nil) throws -> Bool {
        guard isFirstConfiguration(game.root) else { return false }
        guard try QlieTitleIdentity.identify(in: game, assets: assets) == .title01
        else { throw ResourceError.rejected("first_direct_wrong_title") }
        return true
    }

    static func open(game: URL, assets: SafeDirectory, root: URL?, requested: PlayerLanguage?) throws -> Self? {
        let original = try SafeDirectory(game)
        guard assets.isPackBacked, try matches(original, assets: assets) else {
            guard requested == nil else { throw ResourceError.rejected("first_direct_wrong_title") }
            return nil
        }
        let installed = try FirstChinesePatch.isInstalled(in: original)
        if requested == .chinese && !installed {
            throw ResourceError.rejected("first_chinese_patch_identity")
        }
        let folder: SafeDirectory
        if let root {
            folder = try SafeDirectory(root)
        } else {
            let documents = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                         appropriateFor: nil, create: true)
            let bank = documents.appendingPathComponent("Mangekyou", isDirectory: true)
            try checkLocation(bank, inputs: [game, assets.root])
            let parent = try SafeDirectory(documents).ensureSubdirectory("Mangekyou")
            // Earlier direct builds wrote Japanese saves in the library root.
            // A SystemData.dat alone might instead belong to another title.
            let legacy = try parent.entries().contains {
                $0.name == FirstTitleProfile.settingsFolder && $0.kind == .directory
            }
            folder = try legacy ? parent : parent.ensureSubdirectory("Title01")
        }
        try checkLocation(folder.root, inputs: [game, assets.root])
        let preference = (try? folder.read(Self.preference, limit: 8))
            .flatMap { PlayerLanguage(rawValue: String(decoding: $0, as: UTF8.self)) }
        let language: PlayerLanguage
        if let requested { language = requested }
        else if !installed { language = .japanese }
        else if let preference { language = preference }
        else {
            // An upgrade must not make an existing Japanese playthrough appear lost.
            let existing = try folder.entries().contains {
                $0.name == "SystemData.dat" || $0.name == FirstTitleProfile.settingsFolder ||
                    $0.name.lowercased().hasSuffix(".svd")
            }
            language = existing ? .japanese : .chinese
        }
        let saves = try language == .chinese ? folder.ensureSubdirectory(chineseBank) : folder
        return Self(root: folder.root, saves: saves.root, language: language, offersChinese: installed)
    }

    private static func checkLocation(_ root: URL, inputs: [URL]) throws {
        let bank = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents.map { $0.lowercased() }
        for url in inputs {
            let input = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents.map { $0.lowercased() }
            if bank.starts(with: input) || input.starts(with: bank) {
                throw ResourceError.rejected("player_save_directory_overlaps_input")
            }
        }
    }

    func remember() throws {
        guard offersChinese else { return }
        let directory = try SafeDirectory(root)
        let value = Data(language.rawValue.utf8)
        if (try? directory.read(Self.preference, limit: 8)) != value {
            try directory.replaceAtomically(Self.preference, data: value, limit: 8)
        }
    }
}
