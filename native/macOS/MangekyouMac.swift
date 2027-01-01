import AppKit
import CryptoKit
import SwiftUI
import MangekyouCore

private struct LocalPlaybackProfile: Decodable, Sendable {
    struct FileIdentity: Decodable, Sendable {
        let size: Int64
        let sha256: String
    }

    let assets: String?
    let replay: String?
    let files: [String: FileIdentity]

    static func load() throws -> Self {
        let support = try FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: false)
        let folder = support.appendingPathComponent("Mangekyou", isDirectory: true)
        let data: Data
        do {
            data = try SafeDirectory(folder).read("LocalPlayback.json", limit: 16 * 1024)
        } catch {
            throw LibraryError.profileUnavailable
        }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    func validateGame(_ url: URL, verifyContents: Bool) throws {
        let original = try SafeDirectory(url)
        var names = ["GameData/System/config.txt"] + (0...8).map { "GameData/data\($0).pack" }
        if files["GameData/data9.pack"] != nil {
            names.append("GameData/data9.pack")
        }
        for name in names {
            guard let expected = files[name], (1...4_294_967_296).contains(expected.size) else {
                throw LibraryError.profileUnavailable
            }
            try original.withFile(name) { fd, size in
                guard size == expected.size else { throw LibraryError.gameMismatch }
                guard verifyContents || name == names[0] else { return }
                var hash = SHA256()
                var offset: Int64 = 0
                while offset < size {
                    try Task.checkCancellation()
                    let length = Int(min(size - offset, 1024 * 1024))
                    hash.update(data: try SafeDirectory.read(fd: fd, offset: offset, count: length))
                    offset += Int64(length)
                }
                guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == expected.sha256 else {
                    throw LibraryError.gameMismatch
                }
            }
        }
    }

    func launch(game: URL) throws -> PlayerLaunch {
        try validateGame(game, verifyContents: false)
        let assetURL: URL
        if let assets {
            guard assets.hasPrefix("/") else { throw LibraryError.profileUnavailable }
            assetURL = try SafeDirectory(URL(fileURLWithPath: assets, isDirectory: true)).root
        } else {
            assetURL = try SafeDirectory(game).root
        }
        let replayURL: URL?
        if let replay {
            guard replay.hasPrefix("/") else { throw LibraryError.profileUnavailable }
            replayURL = try SafeDirectory(URL(fileURLWithPath: replay, isDirectory: true)).root
        } else {
            replayURL = nil
        }
        let documents = try FileManager.default.url(for: .documentDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)
        let save = documents.appendingPathComponent("Mangekyou", isDirectory: true)
        let savePath = save.resolvingSymlinksInPath().standardizedFileURL.pathComponents.map { $0.lowercased() }
        var inputs = [game, assetURL]
        if let replayURL { inputs.append(replayURL) }
        for input in inputs {
            let path = input.resolvingSymlinksInPath().standardizedFileURL.pathComponents.map { $0.lowercased() }
            guard !savePath.starts(with: path), !path.starts(with: savePath) else {
                throw LibraryError.saveDirectoryOverlapsInput
            }
        }
        if !FileManager.default.fileExists(atPath: save.path) {
            try FileManager.default.createDirectory(at: save, withIntermediateDirectories: false)
        }
        _ = try SafeDirectory(save)
        var arguments = ["--assets-dir", assetURL.path, "--game-dir", game.path, "--save-dir", save.path]
        if let replayURL { arguments += ["--replay-dir", replayURL.path] }
        guard let launch = PlayerLaunch(arguments: arguments) else { throw LibraryError.decoderUnavailable }
        return launch
    }

    #if !TITLE03_DESKTOP
    static func validateDirectGame(_ url: URL) throws {
        let original = try SafeDirectory(url)
        do {
            _ = try original.read("GameData/System/config.txt", limit: 1024 * 1024)
            guard try QliePackSet.open(gameRoot: original) != nil else {
                throw LibraryError.gameMismatch
            }
        } catch let error as LibraryError {
            throw error
        } catch {
            throw LibraryError.gameMismatch
        }
    }

    static func directLaunch(game: URL) throws -> PlayerLaunch {
        try validateDirectGame(game)
        let documents = try FileManager.default.url(for: .documentDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)
        let save = documents.appendingPathComponent("Mangekyou", isDirectory: true)
        let savePath = save.resolvingSymlinksInPath().standardizedFileURL.pathComponents.map { $0.lowercased() }
        let gamePath = game.resolvingSymlinksInPath().standardizedFileURL.pathComponents.map { $0.lowercased() }
        guard !savePath.starts(with: gamePath), !gamePath.starts(with: savePath) else {
            throw LibraryError.saveDirectoryOverlapsInput
        }
        if !FileManager.default.fileExists(atPath: save.path) {
            try FileManager.default.createDirectory(at: save, withIntermediateDirectories: false)
        }
        _ = try SafeDirectory(save)
        guard let launch = PlayerLaunch(arguments: [
            "--game-dir", game.path, "--save-dir", save.path
        ]) else { throw LibraryError.decoderUnavailable }
        return launch
    }
    #endif
}

private enum LibraryError: LocalizedError {
    case profileUnavailable, gameMismatch, saveDirectoryOverlapsInput, decoderUnavailable

    var errorDescription: String? {
        switch self {
        case .profileUnavailable: "本机回放配置尚未准备好。请安装与游戏版本匹配的本机配置后再导入。"
        case .gameMismatch: "这个目录的游戏文件与本机回放配置不匹配。请选择包含 GameData 的原版目录。"
        case .saveDirectoryOverlapsInput: "文稿中的 Mangekyou 存档目录与游戏资料重叠，请调整游戏目录位置。"
        case .decoderUnavailable: "未找到 FFmpeg。请安装 Apple Silicon 版 Homebrew FFmpeg。"
        }
    }
}

@MainActor private final class GameLibrary: ObservableObject {
    @Published private(set) var game = UserDefaults.standard.url(forKey: "library.importedGame")
    @Published private(set) var launch: PlayerLaunch?
    @Published private(set) var validating = false
    @Published var issue: String?

    func importGame() {
        guard !validating else { return }
        let panel = NSOpenPanel()
        panel.title = "选择包含 GameData 的原版游戏文件夹"
        panel.prompt = "导入"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let url = folder.resolvingSymlinksInPath().standardizedFileURL
        validating = true
        Task {
            defer { validating = false }
            do {
                try await Task.detached(priority: .userInitiated) {
                    #if TITLE03_DESKTOP
                    try LocalPlaybackProfile.load().validateGame(url, verifyContents: true)
                    #else
                    do {
                        try LocalPlaybackProfile.load().validateGame(url, verifyContents: true)
                    } catch LibraryError.profileUnavailable {
                        try LocalPlaybackProfile.validateDirectGame(url)
                    }
                    #endif
                }.value
                game = url
                UserDefaults.standard.set(url, forKey: "library.importedGame")
            } catch {
                issue = error.localizedDescription
            }
        }
    }

    func prepareLaunch() -> Bool {
        guard let game, !validating else { return false }
        do {
            #if TITLE03_DESKTOP
            launch = try LocalPlaybackProfile.load().launch(game: game)
            #else
            do {
                launch = try LocalPlaybackProfile.load().launch(game: game)
            } catch LibraryError.profileUnavailable {
                launch = try LocalPlaybackProfile.directLaunch(game: game)
            }
            #endif
            return true
        } catch {
            issue = error.localizedDescription
            return false
        }
    }
}

@main struct MangekyouApplication: App {
    @StateObject private var library = GameLibrary()
    @NSApplicationDelegateAdaptor(PlayerApplicationExit.self) private var applicationExit
    @Environment(\.openWindow) private var openWindow
    private let launch: PlayerLaunch?

    init() {
        #if TITLE03_DESKTOP
        let checking = ThirdDesktop.check != nil
        if checking { NSWindow.allowsAutomaticWindowTabbing = false }
        #else
        #if TITLE05_CHECKS
        let checking = true
        #else
        let checking = SecondLocalLaunch.checking || FifthLocalLaunch.selfCheck || FifthRoute.selected != nil || ProcessInfo.processInfo.environment["MANGEKYOU_FIRST_CHECK"] == "1"
        #endif
        if FifthRoute.selected != nil {
            NSWindow.allowsAutomaticWindowTabbing = false
            FifthRouteActivity.begin()
        }
        #endif
        if checking {
            var options = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
            options["player.isMuted"] = true
            options["player.masterVolume"] = 0.0
            UserDefaults.standard.setVolatileDomain(options, forName: UserDefaults.argumentDomain)
        }
        #if TITLE03_DESKTOP
        let arguments: [String]
        do {
            arguments = try ThirdDesktop.bundled ? ThirdDesktop.arguments() : Array(CommandLine.arguments.dropFirst())
        } catch {
            FileHandle.standardError.write(Data("third_player_setup_error=\(error)\n".utf8))
            exit(64)
        }
        launch = PlayerLaunch(arguments: arguments)
        if ThirdDesktop.bundled && launch == nil { exit(66) }
        #else
        let arguments = Array(CommandLine.arguments.dropFirst())
        if FirstLocalLaunch.isBundled && (!checking || FirstLocalLaunch.startupCheck) {
            do {
                launch = try FirstLocalLaunch.prepare(arguments)
            } catch {
                launch = nil
                FileHandle.standardError.write(Data("player_first_launch_issue=\(error)\n".utf8))
                if FirstLocalLaunch.startupCheck { exit(66) }
            }
        } else if FifthLocalLaunch.isBundled || SecondLocalLaunch.isBundled {
            do {
                launch = try SecondLocalLaunch.isBundled ? SecondLocalLaunch.load() : FifthLocalLaunch.load()
            } catch {
                launch = nil
                FileHandle.standardError.write(Data("player_launch_profile_issue=\(error)\n".utf8))
            }
        } else {
            launch = PlayerLaunch(arguments: arguments)
        }
        if (FifthLocalLaunch.selfCheck || SecondLocalLaunch.checking || FifthRoute.selected != nil) && launch == nil { exit(66) }
        #endif
        if !BundledPlayer.active, launch == nil, arguments.contains(where: { $0.hasPrefix("--") }) {
            let usage = "试玩启动参数无效。请提供绝对路径，并确认 ffmpeg 可执行。\n"
            FileHandle.standardError.write(Data(usage.utf8))
            exit(64)
        }
    }

    private var windowName: String {
        #if TITLE03_DESKTOP
        ThirdDesktop.bundled ? ThirdDesktop.title : (launch == nil ? "游戏库" : "万華鏡")
        #else
        FirstLocalLaunch.isBundled ? FirstLocalLaunch.displayName : SecondLocalLaunch.isBundled ? SecondLocalLaunch.displayName : (FifthLocalLaunch.isBundled ? FifthTitle.displayName : (launch == nil ? "游戏库" : "万華鏡"))
        #endif
    }

    var body: some Scene {
        WindowGroup(windowName) {
            if let launch {
                PlayerWindow(launch: launch, applicationExit: applicationExit)
            } else {
                unavailableOrLibrary
            }
        }
        .defaultSize(width: BundledPlayer.checkingMultipleWindows ? 640 : launch == nil ? 760 : 1280,
                     height: BundledPlayer.checkingMultipleWindows ? 360 : launch == nil ? 480 : (BundledPlayer.active ? 720 : 800))
        .commands {
            PlayerCommands()
            CommandGroup(replacing: .newItem) {
                if launch == nil && !BundledPlayer.active {
                    Button("导入游戏…") { library.importGame() }
                        .keyboardShortcut("o")
                        .disabled(library.validating)
                }
            }
        }
        Window("美少女万華鏡", id: "player") {
            if let player = library.launch {
                PlayerWindow(launch: player, applicationExit: applicationExit)
                    .id(player.game)
            }
        }
        .defaultSize(width: 1280, height: 800)
    }

    @ViewBuilder private var unavailableOrLibrary: some View {
        #if TITLE03_DESKTOP
        libraryView
        #else
        if FirstLocalLaunch.isBundled {
            ContentUnavailableView("无法载入第一作", systemImage: "folder.badge.questionmark",
                description: Text("请检查 Orchard 的原版挂载和播放配置，或在工作区运行 bin/mangekyou gui。"))
        } else if FifthLocalLaunch.isBundled || SecondLocalLaunch.isBundled {
            ContentUnavailableView(SecondLocalLaunch.isBundled ? "无法载入第二作" : "无法载入第五作", systemImage: "folder.badge.questionmark",
                description: Text("找不到本机播放配置或媒体工具。请检查工作目录是否已移动。"))
        } else {
            libraryView
        }
        #endif
    }

    private var libraryView: some View {
        VStack(alignment: .leading, spacing: 26) {
            Text("游戏库").font(.system(size: 31, weight: .semibold))
            if let game = library.game {
                HStack(spacing: 20) {
                    Image(systemName: "gamecontroller.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.tint)
                        .frame(width: 66, height: 66)
                        .background(.tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 15))
                    VStack(alignment: .leading, spacing: 7) {
                        Text("美少女万華鏡").font(.title2.weight(.semibold))
                        Text("罪と罰の少女").foregroundStyle(.secondary)
                        Text(game.lastPathComponent).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button("启动") {
                        if library.prepareLaunch() { openWindow(id: "player") }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(library.validating)
                }
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                Text("存档位置：文稿 / Mangekyou").font(.callout).foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    Image(systemName: "folder.badge.plus").font(.system(size: 34)).foregroundStyle(.tint)
                    Text("导入原版游戏文件夹").font(.title2)
                    Text("选择包含 GameData 的文件夹。").foregroundStyle(.secondary)
                    Button("导入游戏…") { library.importGame() }
                        .buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(library.validating)
                }
                .padding(26)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            }
            if library.validating { ProgressView("正在核对游戏文件…") }
            Spacer()
        }
        .padding(34)
        .frame(minWidth: 570, minHeight: 360)
        .alert("游戏库", isPresented: Binding(get: { library.issue != nil }, set: {
            if !$0 { library.issue = nil }
        })) {
            Button("好", role: .cancel) { library.issue = nil }
        } message: {
            Text(library.issue ?? "")
        }
    }
}
