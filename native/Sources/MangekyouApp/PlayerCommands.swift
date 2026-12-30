import SwiftUI

struct PlayerMenuItem: Identifiable {
    let id: String
    let title: String
    let enabled: Bool
    var isSelected = false
    let perform: @MainActor () -> Void
}

struct PlayerMenuContext {
    let titleItems: [PlayerMenuItem]
    let playbackItems: [PlayerMenuItem]
    let loadPages: [PlayerMenuItem]
}

private struct PlayerMenuContextKey: FocusedValueKey {
    typealias Value = PlayerMenuContext
}

extension FocusedValues {
    var playerMenu: PlayerMenuContext? {
        get { self[PlayerMenuContextKey.self] }
        set { self[PlayerMenuContextKey.self] = newValue }
    }
}

struct PlayerCommands: Commands {
    @FocusedValue(\.playerMenu) private var menu
    @AppStorage("player.masterVolume") private var masterVolume: Double = 1
    @AppStorage("player.isMuted") private var isMuted = false

    @AppStorage("orchard.second.language") private var secondLanguage = "zh-Hans"

    var body: some Commands {
        CommandMenu("游戏") {
            if SecondLocalLaunch.isBundled && !SecondLocalLaunch.checking {
                Menu("游戏语言") {
                    Picker("下次启动时使用", selection: $secondLanguage) {
                        Text("简体中文 · 1.03").tag("zh-Hans")
                        Text("日本語").tag("ja")
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Text("重启后生效，两种语言分别存档")
                }
                Divider()
            }
            if let menu {
                ForEach(menu.titleItems) { item in
                    menuButton(item)
                }
                if !menu.titleItems.isEmpty, !menu.playbackItems.isEmpty { Divider() }
                ForEach(menu.playbackItems) { item in
                    menuButton(item)
                }
                if !menu.loadPages.isEmpty {
                    Menu("读档页码") {
                        ForEach(menu.loadPages) { item in menuButton(item) }
                    }
                }
            } else {
                Button("请先打开游戏窗口") { }.disabled(true)
            }
        }
        CommandMenu("音频") {
            Toggle("静音", isOn: $isMuted)
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Divider()
            Text("总音量 \(masterVolume.formatted(.percent.precision(.fractionLength(0))))")
            Button("提高音量") { adjustVolume(by: 0.1) }
                .disabled(masterVolume >= 1)
            Button("降低音量") { adjustVolume(by: -0.1) }
                .disabled(masterVolume <= 0)
            Divider()
            ForEach([0, 25, 50, 75, 100], id: \.self) { percent in
                Button {
                    masterVolume = Double(percent) / 100
                } label: {
                    if abs(masterVolume - Double(percent) / 100) < 0.005 {
                        Label("\(percent)%", systemImage: "checkmark")
                    } else {
                        Text("\(percent)%")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func menuButton(_ item: PlayerMenuItem) -> some View {
        switch FifthLocalLaunch.isBundled || SecondLocalLaunch.isBundled ? item.id : "" {
        case "player.second.auto":
            menuAction(item).keyboardShortcut("a",modifiers:[.command,.shift])
        case "player.forward.all","player.forward.stop":
            menuAction(item).keyboardShortcut(.rightArrow, modifiers:.command)
        case "player.forward.read":
            menuAction(item).keyboardShortcut(.rightArrow, modifiers:[.command,.shift])
        case "player.history" where SecondLocalLaunch.isBundled:
            menuAction(item).keyboardShortcut("h",modifiers:[.command,.shift])
        case "player.windowSaveButton":
            menuAction(item).keyboardShortcut("s", modifiers: .command)
        case "player.windowLoadButton":
            menuAction(item).keyboardShortcut("l", modifiers: .command)
        case "player.quickSave":
            menuAction(item).keyboardShortcut("s", modifiers: [.command, .shift])
        case "player.quickLoad":
            menuAction(item).keyboardShortcut("l", modifiers: [.command, .shift])
        default:
            menuAction(item)
        }
    }

    private func menuAction(_ item: PlayerMenuItem) -> some View {
        Button(action: item.perform) {
            if item.isSelected { Label(item.title, systemImage: "checkmark") }
            else { Text(item.title) }
        }
            .accessibilityIdentifier(item.id)
            .accessibilityAddTraits(item.isSelected ? .isSelected : [])
            .disabled(!item.enabled)
    }

    private func adjustVolume(by amount: Double) {
        let rounded = ((masterVolume + amount) * 100).rounded() / 100
        masterVolume = min(1, max(0, rounded))
    }
}
