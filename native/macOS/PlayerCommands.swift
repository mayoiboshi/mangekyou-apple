import SwiftUI

#if !TITLE03_DESKTOP
extension View {
    @ViewBuilder func playerTitle(chinese: Bool, first: Bool = false, libraryTitle: String? = nil) -> some View {
        if first || FirstLocalLaunch.isBundled {
            navigationTitle(chinese ? FirstLocalLaunch.chineseDisplayName : FirstLocalLaunch.displayName)
        } else if SecondLocalLaunch.isBundled {
            navigationTitle(SecondLocalLaunch.name(chinese: chinese))
        } else if let libraryTitle {
            navigationTitle(libraryTitle)
        } else {
            self
        }
    }
}
#endif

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
    var languages: [PlayerMenuItem] = []
    var firstTitle = false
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

    var body: some Commands {
        CommandMenu("游戏") {
            if let menu {
                if !menu.languages.isEmpty {
                    Menu("语言（独立存档）") {
                        ForEach(menu.languages) { item in menuButton(item) }
                    }
                    Divider()
                }
                ForEach(menu.titleItems) { item in
                    menuButton(item)
                }
                if !menu.titleItems.isEmpty, !menu.playbackItems.isEmpty { Divider() }
                ForEach(menu.playbackItems) { item in
                    menuButton(item)
                }
                if !menu.loadPages.isEmpty {
                    Menu(menu.firstTitle ? "存读档页码" : BundledPlayer.saveMenuTitle) {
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
        switch (BundledPlayer.active || menu?.firstTitle == true) ? item.id : "" {
        case "player.second.auto":
            menuAction(item).keyboardShortcut("a",modifiers:[.command,.shift])
        case "player.forward.all","player.forward.stop":
            menuAction(item).keyboardShortcut(.rightArrow, modifiers:.command)
        case "player.forward.read":
            menuAction(item).keyboardShortcut(.rightArrow, modifiers:[.command,.shift])
        case "player.history" where BundledPlayer.historyShortcut:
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
