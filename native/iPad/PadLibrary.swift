import Foundation
import MangekyouCore
import SwiftUI
import UniformTypeIdentifiers

/// Keep the Files security scope alive for exactly as long as an imported
/// directory can be used by a session, including the final playback callback.
final class PadFolder: Sendable {
    let url: URL
    private let scoped: Bool

    init(_ url: URL, external: Bool) {
        self.url = url
        scoped = external && url.startAccessingSecurityScopedResource()
    }

    deinit {
        if scoped { url.stopAccessingSecurityScopedResource() }
    }
}

struct PadGame: Identifiable, Sendable {
    let folder: PadFolder
    let installation: SeriesInstallation
    let directory: SafeDirectory
    let external: Bool

    var id: QlieTitleIdentity { installation.title }
    var number: String { String(id.rawValue.suffix(2)) }
    var name: String {
        switch id {
        case .title01: "被诅咒之传说少女"
        case .title02: "勿忘草与永远的少女"
        case .title03: "神所创造的少女们"
        case .title04: "罪与罚的少女"
        case .title05: "理与迷宫的少女"
        case .generic: "未知版本"
        }
    }

    var language: String { installation.firstChinese ? "简体中文 · 日文" : "日文" }
}

private struct PadSelection: Identifiable {
    let id = UUID()
    let game: PadGame
    let chinese: Bool
}

@MainActor private final class PadLibrary: ObservableObject {
    private static let key = "ipad.library.originals.v1"
    @Published private(set) var games: [PadGame] = []
    @Published private(set) var busy = false
    @Published var issue: String?
    @Published var note: String?
    @Published var playing: PadSelection?
    @Published var fourth = false
    private var started = false

    nonisolated private static func scan(_ location: PadFolder, external: Bool) throws -> [PadGame] {
        let base = try SafeDirectory.selectedFilesDirectory(location.url)
        var scanner = SeriesFolderScan()
        try scanner.add(base)
        if scanner.truncated && scanner.installations.isEmpty {
            throw ResourceError.rejected("ipad_choose_direct_folder")
        }
        return try scanner.installations.map { game in
            let selected = game.folder.path == base.root.path ? base : try base.subdirectory(game.folder.lastPathComponent)
            return PadGame(folder: location, installation: game, directory: selected, external: external)
        }
    }

    func restore(force: Bool = false) async {
        guard !busy, !started || force else { return }
        started = true
        busy = true
        defer { busy = false }
        var restored: [QlieTitleIdentity: PadGame] = [:]
        var offline = false
        note = nil
        do {
            let local = try SafeDirectory.appDocuments().ensureSubdirectory("Originals")
            var localURL = local.root
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try localURL.setResourceValues(flags)
            let available = try? localURL.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
            PadDiagnostics.event("libraryReady", ["freeMB": (available ?? 0) / (1024 * 1024)])
            let folder = PadFolder(localURL, external: false)
            let localGames = try await Task.detached(priority: .userInitiated) { try Self.scan(folder, external: false) }.value
            for game in localGames where restored[game.id] == nil { restored[game.id] = game }
        } catch {
            offline = true
            PadDiagnostics.event("localFolderError")
        }
        var bookmarks = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: Data] ?? [:]
        for (key, data) in bookmarks where !PadDiagnostics.enabled {
            do {
                var stale = false
                let resolved = try URL(resolvingBookmarkData: data, options: [.withoutUI],
                                       relativeTo: nil, bookmarkDataIsStale: &stale)
                let folder = PadFolder(resolved, external: true)
                let matches = try await Task.detached(priority: .userInitiated) { try Self.scan(folder, external: true) }.value
                guard let game = matches.first(where: { $0.id.rawValue == key }) else {
                    offline = true
                    continue
                }
                restored[game.id] = game
                if stale { bookmarks[key] = try resolved.bookmarkData(options: .minimalBookmark) }
            } catch { offline = true }
        }
        if !PadDiagnostics.enabled { UserDefaults.standard.set(bookmarks, forKey: Self.key) }
        games = restored.values.sorted { $0.number < $1.number }
        if offline { note = "有目录无法重新打开。请确认文件已下载到本机，或重新选择文件夹。" }
        PadDiagnostics.event("library", ["count": games.count])
        #if DEBUG
        if PadDiagnostics.enabled, let game = games.first(where: { $0.id == .title01 }) {
            playing = PadSelection(game: game, chinese: game.installation.firstChinese &&
                !CommandLine.arguments.contains("--pad-japanese"))
        }
        #endif
    }

    func add(_ url: URL) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let folder = PadFolder(url, external: true)
        do {
            let found = try await Task.detached(priority: .userInitiated) { try Self.scan(folder, external: true) }.value
            guard !found.isEmpty else {
                issue = "没有识别到完整的原版。请选择直接包含 GameData 的游戏文件夹，或它的上一级目录。"
                return
            }
            var seen = Set<QlieTitleIdentity>()
            var bookmarks = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: Data] ?? [:]
            let bookmark = try? url.bookmarkData(options: .minimalBookmark)
            for game in found where seen.insert(game.id).inserted {
                games.removeAll { $0.id == game.id }
                games.append(game)
                bookmarks[game.id.rawValue] = bookmark
            }
            games.sort { $0.number < $1.number }
            UserDefaults.standard.set(bookmarks, forKey: Self.key)
            note = bookmark == nil ? "这次可以打开，重新启动后需再次选择该目录。" : nil
        } catch {
            issue = "无法读取原版目录。请保留完整的游戏文件，并允许“文件”访问所选目录。"
        }
    }

    func forget(_ game: PadGame) {
        guard game.external else { return }
        var saved = UserDefaults.standard.dictionary(forKey: Self.key) as? [String: Data] ?? [:]
        saved.removeValue(forKey: game.id.rawValue)
        UserDefaults.standard.set(saved, forKey: Self.key)
        games.removeAll { $0.id == game.id }
        note = "已移除目录记录，原文件和进度均保留。"
    }
}

struct PadLibraryView: View {
    @StateObject private var library = PadLibrary()
    @State private var importing = false
    @AppStorage("ipad.title01.jp") private var japanese = false
    @Environment(\.scenePhase) private var phase
    private let accent = Color("AccentColor")

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack(spacing: 16) {
                        Image("PadMark").resizable().frame(width: 68, height: 68)
                            .clipShape(RoundedRectangle(cornerRadius: 16)).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("万華鏡").font(.custom("HiraginoMinchoProN-W6", size: 32)).tracking(3)
                            Text("游戏库").font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if library.busy { ProgressView() }
                    }
                    if library.games.isEmpty && !library.busy {
                        VStack(spacing: 18) {
                            Image(systemName: "folder.badge.plus").font(.system(size: 40, weight: .light))
                            Text("选择原版游戏文件夹").font(.title2.bold())
                            Text("选择包含 GameData 的完整目录，或把原版文件夹放入“我的 iPad”中本应用的 Originals 目录。")
                                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 430)
                            Button("导入游戏") { importing = true }.buttonStyle(.borderedProminent).controlSize(.large)
                        }
                        .padding(38).frame(maxWidth: .infinity, minHeight: 260)
                        .background(.background, in: RoundedRectangle(cornerRadius: 22))
                    }
                    ForEach(library.games) { game in gameRow(game) }
                    if let note = library.note { Text(note).font(.callout).foregroundStyle(.secondary) }
                    Button { library.fourth = true } label: {
                        Label("打开第四作已准备的资料", systemImage: "folder.badge.gearshape")
                    }.buttonStyle(.borderless).frame(minHeight: 44)
                }
                .frame(maxWidth: 830)
                .padding(.horizontal, 26).padding(.vertical, 18).frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { Task { await library.restore(force: true) } } label: {
                        Label("重新检查目录", systemImage: "arrow.clockwise")
                    }
                    Button { importing = true } label: { Label("导入游戏", systemImage: "plus") }
                }
            }
            .disabled(library.busy)
        }
        .tint(accent)
        .task { await library.restore() }
        .onChange(of: phase) { _, p in
            if p == .active, library.playing == nil, !importing, !library.fourth, !library.busy, library.games.isEmpty {
                Task { await library.restore(force: true) }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url): Task { await library.add(url) }
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { library.issue = "无法打开所选文件夹。" }
            }
        }
        .alert("游戏库", isPresented: Binding(get: { library.issue != nil }, set: { if !$0 { library.issue = nil } })) {
            Button("好") { library.issue = nil }
        } message: { Text(library.issue ?? "") }
        .fullScreenCover(item: $library.playing) { selected in
            FirstPadPlayer(game: selected.game, chinese: selected.chinese, leave: { library.playing = nil })
        }
        .fullScreenCover(isPresented: $library.fourth) {
            FourthTitle().overlay(alignment: .topLeading) {
                Button { library.fourth = false } label: {
                    Image(systemName: "books.vertical").frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
                }.accessibilityLabel("返回游戏库").padding(10)
            }
        }
    }

    @ViewBuilder private func gameRow(_ game: PadGame) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 16) {
                Text(game.number).font(.system(size: 27, weight: .medium, design: .serif)).foregroundStyle(.white)
                    .frame(width: 62, height: 62).background(accent.gradient, in: RoundedRectangle(cornerRadius: 15))
                VStack(alignment: .leading, spacing: 6) {
                    Text(game.name).font(.title3.bold())
                    Text(game.language).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if game.external {
                    Menu {
                        Button("重新选择目录") { importing = true }
                        Button("移除目录记录", role: .destructive) { library.forget(game) }
                    } label: { Image(systemName: "ellipsis.circle").frame(width: 44, height: 44) }
                }
            }
            if game.id == .title01 {
                ViewThatFits {
                    HStack(spacing: 16) { languageSelector(game); Spacer(); playButton(game) }
                    VStack(alignment: .leading, spacing: 14) { languageSelector(game); playButton(game) }
                }
            } else {
                Text(game.id == .title04 ? "使用下方入口打开第四作预处理资料。" : "已识别原版，iPad 播放功能尚未开放。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(24)
        .background(.background, in: RoundedRectangle(cornerRadius: 22))
    }

    @ViewBuilder private func languageSelector(_ game: PadGame) -> some View {
        if game.installation.firstChinese {
            Picker("游戏语言", selection: $japanese) {
                Text("简体中文").tag(false)
                Text("日本語").tag(true)
            }.pickerStyle(.segmented).frame(width: 214)
        }
    }

    private func playButton(_ game: PadGame) -> some View {
        Button {
            library.playing = PadSelection(game: game, chinese: game.installation.firstChinese && !japanese)
        } label: {
            Label("进入游戏", systemImage: "play.fill").frame(minWidth: 116)
        }
        .buttonStyle(.borderedProminent).controlSize(.large)
        .accessibilityIdentifier("library.play01")
    }
}
