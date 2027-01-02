import AppKit
import Foundation
import MangekyouCore
import SwiftUI
import UniformTypeIdentifiers

extension QlieTitleIdentity {
    var number: String { String(rawValue.suffix(2)) }

    var subtitle: String {
        switch self {
        case .title01: "被诅咒之传说少女"
        case .title02: "勿忘草与永远的少女"
        case .title03: "神所创造的少女们"
        case .title04: "罪与罚的少女"
        case .title05: "理与迷宫的少女"
        case .generic: "未识别的版本"
        }
    }

    var windowTitle: String { "美少女万华镜 \(number) · \(subtitle)" }
}

/// The V5 host keeps its own verified profile and save layout. Never discover
/// executables inside imported directories or pass the third title to V11.
private struct ThirdPlayerLink: Decodable {
    let game: String
    let replay: String

    static func validate(_ app: URL, for folder: URL) throws {
        guard app.pathExtension.lowercased() == "app",
              Bundle(url: app)?.object(forInfoDictionaryKey: "MangekyouThirdPlayer") as? Bool == true
        else { throw LibraryError.profileUnavailable }
        let resources = try SafeDirectory(app).subdirectory("Contents").subdirectory("Resources")
        let profile = try JSONDecoder().decode(Self.self, from: resources.read("Third.json", limit: 16384))
        guard profile.game.hasPrefix("/"), profile.replay.hasPrefix("/"),
              URL(fileURLWithPath: profile.game).resolvingSymlinksInPath().standardizedFileURL.path == folder.path,
              try resources.read("ThirdMovies.json", limit: 16384).sha256Hex ==
                "8312f6c9a16f9be03e2971f805a78f964db613f1778a91d083c84854a863fe89",
              try SafeDirectory(URL(fileURLWithPath: profile.replay)).read("manifest.json", limit: 65536).sha256Hex ==
                "21213a0bda947212d340201353db328330df623957ca22461cd9d529df3c4b2e"
        else { throw LibraryError.gameMismatch }
    }
}

@MainActor final class GameLibrary: ObservableObject {
    typealias Game = SeriesInstallation
    private struct Records: Codable {
        var games: [Game] = []
        var thirdPlayer: URL?
        var legacyBank: QlieTitleIdentity?
    }

    private let preferences: UserDefaults?
    private let folders: [URL]
    private let recordsKey: String
    private var restored = false
    @Published private var records = Records()
    @Published private(set) var unavailable: Set<QlieTitleIdentity> = []
    @Published private(set) var decoder: URL
    @Published private(set) var launch: PlayerLaunch?
    @Published private(set) var validating = false
    @Published var issue: String?
    @Published private(set) var note: String?

    var games: [Game] { records.games }
    var hasDecoder: Bool { PlayerLaunch.isDecoder(decoder) }
    var hasThirdPlayer: Bool { records.thirdPlayer != nil }

    init(preferences: UserDefaults? = FirstLocalLaunch.isChecking ? nil : .standard,
         folders: [String] = Bundle.main.object(forInfoDictionaryKey: "MangekyouLibraryFolders") as? [String] ?? []) {
        self.preferences = preferences
        self.folders = folders.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0, isDirectory: true) }
        // A locally prefilled build must not replace the public library.
        recordsKey = "library.series.v1" + (folders.isEmpty ? "" : "." + Data(folders.joined(separator: "\0").utf8).sha256Hex)
        decoder = preferences?.url(forKey: "library.ffmpeg") ?? PlayerLaunch.homebrewDecoder
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(records) { preferences?.set(data, forKey: recordsKey) }
    }

    func restore() async {
        guard !restored else { return }
        restored = true
        if let data = preferences?.data(forKey: recordsKey) {
            guard let saved = try? JSONDecoder().decode(Records.self, from: data),
                  Set(saved.games.map(\.id)).count == saved.games.count,
                  saved.games.allSatisfy({ $0.folder.isFileURL && $0.title != .generic })
            else { issue = "无法读取游戏库记录，请重新导入原版目录。存档仍在原位置。"; return }
            records = saved
            await refresh()
        } else if !folders.isEmpty {
            await add(folders)
        } else if let old = preferences?.url(forKey: "library.importedGame") {
            await add([old], migrating: true)
        }
    }

    func refresh() async {
        guard !validating, !games.isEmpty else { return }
        validating = true
        defer { validating = false }
        let current = games
        let updated = await Task.detached(priority: .userInitiated) {
            current.compactMap { game -> Game? in
                guard let match = try? Game(in: SafeDirectory(game.folder)), match.id == game.id else { return nil }
                return match
            }
        }.value
        unavailable = Set(current.map(\.id)).subtracting(updated.map(\.id))
        for game in updated { replace(game) }
        if current != games { persist() }
        note = unavailable.isEmpty ? nil : "有目录已移动或版本不匹配，请重新定位。"
    }

    private func replace(_ game: Game) {
        records.games.removeAll { $0.id == game.id }
        records.games.append(game)
        records.games.sort { $0.title.rawValue < $1.title.rawValue }
        unavailable.remove(game.id)
    }

    // Resolve the user's explicit selection once. A discovered child must
    // still pass SafeDirectory's no-follow checks for every component.
    nonisolated static func selectedFolder(_ url: URL) throws -> SafeDirectory {
        guard url.isFileURL, let path = url.path.withCString({ realpath($0, nil) }) else {
            throw LibraryError.invalidGameRoot
        }
        defer { free(path) }
        return try SafeDirectory(URL(fileURLWithPath: String(cString: path), isDirectory: true))
    }

    func importGame(replacing title: QlieTitleIdentity? = nil) {
        guard !validating else { return }
        let panel = NSOpenPanel()
        panel.title = title == nil ? "选择原版游戏文件夹或合集目录" : "重新定位 · \(title?.subtitle ?? "")"
        panel.prompt = title == nil ? "导入" : "选择"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = title == nil
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { await add(urls, replacing: title) }
    }

    func add(_ urls: [URL], replacing title: QlieTitleIdentity? = nil, migrating: Bool = false) async {
        guard !validating, !urls.isEmpty else { return }
        validating = true
        defer { validating = false }
        let (scan, failed) = await Task.detached(priority: .userInitiated) {
            var result = SeriesFolderScan()
            var failed = 0
            for url in urls {
                guard url.isFileURL else { failed += 1; continue }
                do { try result.add(Self.selectedFolder(url)) }
                catch { failed += 1 }
            }
            return (result, failed)
        }.value
        let found = scan.installations
        if let title {
            guard launch?.libraryTitle != title, found.count == 1, let game = found.first, game.id == title
            else { issue = "请选择第 \(title.number) 作的原版目录。当前记录已保留。"; return }
            if title == .title03 { records.thirdPlayer = nil }
            replace(game)
            note = "已更新第 \(title.number) 作的目录。"
        } else {
            guard !found.isEmpty else {
                issue = scan.truncated ? "只检查了前 256 个子目录。请直接选择游戏目录。" :
                    "未找到支持的版本。请选择包含 GameData 的完整原版目录，或它的上一级目录。"
                return
            }
            var duplicates = 0
            var added = 0
            for game in found {
                let existing = games.first(where: { $0.id == game.id })
                if let existing, existing.folder.path != game.folder.path {
                    duplicates += 1
                    continue
                }
                if existing == nil { added += 1 }
                replace(game)
            }
            if migrating, found.count == 1, let game = found.first, game.id != .title01, game.id != .title03 {
                records.legacyBank = game.id
            }
            var messages: [String] = []
            if duplicates > 0 { messages.append("已保留同一作的原目录，可用“重新定位”更换。") }
            let skipped = failed + scan.unmatched.count
            if skipped > 0 { messages.append("\(skipped) 个目录无法识别。") }
            if scan.truncated { messages.append("每个合集最多检查 256 个子目录。") }
            if messages.isEmpty && added == 0 { messages.append("所选游戏已在库中。") }
            note = messages.isEmpty ? nil : messages.joined(separator: " ")
        }
        persist()
    }

    func remove(_ game: Game) {
        guard !validating, launch?.libraryTitle != game.id else { return }
        records.games.removeAll { $0.id == game.id }
        if game.id == .title03 { records.thirdPlayer = nil }
        unavailable.remove(game.id)
        persist()
        note = "已从游戏库移除，原版目录和存档已保留。"
    }

    func chooseDecoder() {
        let panel = NSOpenPanel()
        panel.title = "选择本机已安装的 ffmpeg"
        panel.prompt = "选择"
        panel.directoryURL = decoder.deletingLastPathComponent()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard PlayerLaunch.isDecoder(url) else { issue = "请选择名称为 ffmpeg 的可执行文件。"; return }
        decoder = url
        preferences?.set(url, forKey: "library.ffmpeg")
    }

    func linkThirdPlayer(_ game: Game) {
        guard game.title == .title03 else { return }
        let panel = NSOpenPanel()
        panel.title = "关联为这份第三作配置的 V5 播放器"
        panel.message = "请选择你信任的本机第三作 .app。它将继续使用原有的存档和媒体配置。"
        panel.prompt = "关联"
        panel.allowedContentTypes = [.applicationBundle]
        guard panel.runModal() == .OK, let url = panel.url?.resolvingSymlinksInPath() else { return }
        do {
            try ThirdPlayerLink.validate(url, for: game.folder)
            records.thirdPlayer = url
            persist()
            note = "已关联第三作 V5 播放器。"
        } catch { issue = "未找到与该原版目录匹配的第三作 V5 播放配置。" }
    }

    func play(_ game: Game, open: () -> Void) async {
        guard !validating, games.contains(game) else { return }
        if let launch {
            if launch.libraryTitle == game.id { open() }
            else { issue = "请先关闭正在运行的游戏窗口。" }
            return
        }
        validating = true
        defer { validating = false }
        let decoder = decoder, legacy = records.legacyBank == game.id
        do {
            let actual = try await Task.detached(priority: .userInitiated) {
                try Game(in: SafeDirectory(game.folder))
            }.value
            guard actual.id == game.id else { throw LibraryError.gameMismatch }
            if game != actual { replace(actual); persist() }
        } catch {
            unavailable.insert(game.id)
            issue = "无法重新验证第 \(game.title.number) 作。请检查磁盘或重新定位原版目录。"
            return
        }
        if game.title == .title03 {
            guard let player = records.thirdPlayer else { linkThirdPlayer(game); return }
            do {
                try ThirdPlayerLink.validate(player, for: game.folder)
                _ = try await NSWorkspace.shared.openApplication(at: player, configuration: .init())
            } catch { issue = "第三作播放器不可用，请重新关联对应的 V5 应用。" }
            return
        }
        guard hasDecoder else { chooseDecoder(); return }
        do {
            launch = try await Task.detached(priority: .userInitiated) {
                try Self.player(for: game, decoder: decoder, legacy: legacy)
            }.value
            open()
        } catch let error as LibraryError { issue = error.localizedDescription }
        catch { issue = "无法启动。请检查游戏目录和文稿中的存档目录权限。" }
    }

    nonisolated static func player(for game: Game, decoder: URL, legacy: Bool) throws -> PlayerLaunch {
        guard game.title != .generic, game.title != .title03 else { throw LibraryError.gameMismatch }
        var args = ["--game-dir", game.folder.path, "--ffmpeg", decoder.path]
        if game.title != .title01 {
            let documents = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask,
                                                       appropriateFor: nil, create: true)
            let parent = documents.appendingPathComponent("Mangekyou", isDirectory: true)
            let bank = parent.resolvingSymlinksInPath().standardizedFileURL.pathComponents.map { $0.lowercased() }
            let input = game.folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents.map { $0.lowercased() }
            guard !bank.starts(with: input), !input.starts(with: bank) else {
                throw LibraryError.saveDirectoryOverlapsInput
            }
            let root = try SafeDirectory(documents).ensureSubdirectory("Mangekyou")
            let firstBank = try root.entries().contains { $0.name == FirstTitleProfile.settingsFolder }
            let saves = try legacy && !firstBank ? root : root.ensureSubdirectory("Title" + game.title.number)
            if game.title == .title04, let profile = try? LocalPlaybackProfile.load(),
               (try? profile.validateGame(game.folder, verifyContents: false)) != nil {
                var playback = try profile.launch(game: game.folder, saveDirectory: saves.root, decoder: decoder)
                playback.libraryTitle = game.id
                return playback
            }
            args += ["--save-dir", saves.root.path]
        }
        guard var playback = PlayerLaunch(arguments: args) else { throw LibraryError.decoderUnavailable }
        guard playback.firstDirectory == (game.title == .title01) else { throw LibraryError.gameMismatch }
        playback.libraryTitle = game.id
        return playback
    }

    // A late window notification must not clear a newly reopened copy of the same game.
    func closed(_ sessionID: UUID) {
        if launch?.sessionID == sessionID { launch = nil }
    }
}
