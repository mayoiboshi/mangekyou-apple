import AppKit
import MangekyouCore
import SwiftUI

struct SeriesLibraryView: View {
    @ObservedObject var library: GameLibrary
    @Environment(\.openWindow) private var openWindow
    @State private var targeted = false
    private let accent = Color(red: 0.70, green: 0.17, blue: 0.31)

    var body: some View {
        VStack(spacing: 0) {
            header
            if library.games.isEmpty {
                empty
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(library.games) { game in
                            if game.id != library.games.first?.id { Divider().padding(.leading, 92) }
                            row(game)
                        }
                    }
                    .background(.background, in: RoundedRectangle(cornerRadius: 18))
                    .overlay { RoundedRectangle(cornerRadius: 18).stroke(.quaternary) }
                    .padding(1)
                }
                .scrollBounceBehavior(.basedOnSize)
                .padding(.horizontal, 28)
            }
            footer
        }
        .frame(minWidth: 698, minHeight: 440)
        .background { Color(nsColor: .windowBackgroundColor).ignoresSafeArea() }
        .overlay {
            if targeted {
                RoundedRectangle(cornerRadius: 18)
                    .fill(accent.opacity(0.06))
                    .strokeBorder(accent, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !library.validating, !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
            Task { await library.add(urls) }
            return true
        } isTargeted: { targeted = $0 && !library.validating }
        .task { await library.restore() }
        .alert("游戏库", isPresented: Binding(get: { library.issue != nil }, set: { if !$0 { library.issue = nil } })) {
            Button("好", role: .cancel) { library.issue = nil }
        } message: { Text(library.issue ?? "") }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().interpolation(.high).frame(width: 72, height: 72)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("万華鏡").font(.custom("HiraginoMinchoProN-W6", size: 30)).tracking(2)
                Text(library.games.isEmpty ? "游戏库" : "游戏库  ·  已导入 \(library.games.count) 作")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if library.validating {
                ProgressView().controlSize(.small).accessibilityLabel("正在核对游戏目录")
            } else if !library.games.isEmpty {
                Button { Task { await library.refresh() } } label: {
                    Image(systemName: "arrow.clockwise").font(.body.weight(.medium))
                }
                .buttonStyle(.borderless)
                .help("重新检查游戏目录").accessibilityLabel("重新检查游戏目录")
                .padding(.trailing, 4)
            }
            Button { library.importGame() } label: {
                Label("导入游戏", systemImage: "plus").fontWeight(.medium)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).tint(accent)
            .disabled(library.validating)
        }
        .padding(.leading, 24).padding(.trailing, 30).padding(.top, 14).padding(.bottom, 20)
    }

    private var empty: some View {
        VStack(spacing: 16) {
            Image(systemName: "folder.badge.plus").font(.system(size: 44, weight: .light)).foregroundStyle(.secondary)
            Text(library.validating ? "正在识别游戏…" : "将游戏文件夹拖到这里").font(.title2.weight(.semibold))
            Text("选择包含 GameData 的原版文件夹，也可以一次导入整个合集。")
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background, in: RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(.secondary.opacity(0.3),
                      style: StrokeStyle(lineWidth: 1, dash: [5, 4])) }
        .padding(.horizontal, 28)
    }

    private func row(_ game: SeriesInstallation) -> some View {
        let running = library.launch?.libraryTitle == game.id
        let missing = library.unavailable.contains(game.id)
        let third = game.title == .title03
        let needsPlayer = third && !library.hasThirdPlayer
        let action = running ? "返回游戏" : missing ? "重新定位…" :
            needsPlayer ? "关联播放器…" : !third && !library.hasDecoder ? "选择解码器…" : "开始游戏"
        return HStack(spacing: 18) {
            VolumeMark(title: game.title)
            VStack(alignment: .leading, spacing: 6) {
                Text(game.title.subtitle).font(.system(size: 17, weight: .semibold))
                Text(game.title.originalSubtitle).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail)
            }
            .help(game.folder.path)
            Spacer(minLength: 4)
            Text(missing ? "目录不可用" : needsPlayer ? "需要 V5" :
                 third ? "V5 播放器" : game.firstChinese ? "简体中文 · 日文" : "日文")
                .font(.callout).foregroundStyle(missing ? Color.orange : Color.secondary)
            Button {
                if missing && !running { library.importGame(replacing: game.id) }
                else { Task { await library.play(game) { openWindow(id: "player") } } }
            } label: {
                HStack(spacing: 6) {
                    if action == "开始游戏" { Image(systemName: "play.fill").font(.caption) }
                    Text(action).fontWeight(.medium)
                }
                .frame(minWidth: 83)
            }
            .controlSize(.large)
            .accessibilityLabel("\(action) · \(game.title.subtitle)")
            .disabled(library.validating || (!running && library.launch != nil))
            Menu {
                Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([game.folder]) }
                    .disabled(missing)
                Button("重新定位…") { library.importGame(replacing: game.id) }.disabled(running)
                if third { Button("关联 V5 播放器…") { library.linkThirdPlayer(game) }.disabled(missing) }
                Divider()
                Button("从游戏库移除") { library.remove(game) }.disabled(running)
            } label: { Image(systemName: "ellipsis.circle").font(.title3) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .fixedSize().disabled(library.validating)
            .accessibilityLabel("\(game.title.subtitle)的更多操作")
        }
        .padding(.horizontal, 20).padding(.vertical, 18)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Text(library.note ?? (library.games.isEmpty ? "支持第 01 至 05 作的已验证版本" : "可直接拖入游戏文件夹或合集目录"))
                .font(.callout).foregroundStyle(.secondary)
                .lineLimit(2).help(library.note ?? "")
            Spacer()
            Button { library.chooseDecoder() } label: {
                HStack(spacing: 6) {
                    Image(systemName: library.hasDecoder ? "waveform" : "exclamationmark.triangle")
                    Text(library.hasDecoder ? "FFmpeg 已就绪" : "选择 FFmpeg…")
                    Image(systemName: "chevron.right").font(.caption2)
                }.foregroundStyle(library.hasDecoder ? Color.secondary : Color.orange)
            }
            .buttonStyle(.plain).font(.callout)
            .help("更换本机媒体解码器").disabled(library.validating)
        }.padding(.horizontal, 32).padding(.vertical, 19)
    }
}

private extension QlieTitleIdentity {
    var originalSubtitle: String {
        switch self {
        case .title01: "呪われし伝説の少女"
        case .title02: "忘れな草と永遠の少女"
        case .title03: "神が造りたもうた少女たち"
        case .title04: "罪と罰の少女"
        case .title05: "理と迷宮の少女"
        case .generic: ""
        }
    }

    var ink: Color {
        switch self {
        case .title01: Color(red: 0.62, green: 0.13, blue: 0.28)
        case .title02: Color(red: 0.16, green: 0.36, blue: 0.58)
        case .title03: Color(red: 0.16, green: 0.41, blue: 0.41)
        case .title04: Color(red: 0.48, green: 0.26, blue: 0.46)
        case .title05: Color(red: 0.39, green: 0.31, blue: 0.57)
        case .generic: .gray
        }
    }
}

private struct VolumeMark: View {
    let title: QlieTitleIdentity
    var body: some View {
        ZStack {
            LinearGradient(colors: [title.ink, title.ink.opacity(0.78)], startPoint: .topLeading, endPoint: .bottomTrailing).background(.black)
            ForEach(0..<8) { n in
                Ellipse().stroke(.white.opacity(0.22), lineWidth: 0.7)
                    .frame(width: 40, height: 72).rotationEffect(.degrees(Double(n) * 22.5))
            }
            Text(title.number).font(.system(size: 24, weight: .medium, design: .serif)).foregroundStyle(.white)
                .accessibilityLabel("第 \(title.number) 作")
        }.frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 13))
    }
}
