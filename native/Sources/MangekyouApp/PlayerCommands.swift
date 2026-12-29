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

    var body: some Commands {
        CommandMenu("游戏") {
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
        let action = Button(action: item.perform) {
            if item.isSelected { Label(item.title, systemImage: "checkmark") }
            else { Text(item.title) }
        }
            .accessibilityIdentifier(item.id)
            .accessibilityAddTraits(item.isSelected ? .isSelected : [])
            .disabled(!item.enabled)
        if ThirdDesktop.bundled && item.id == "player.windowSaveButton" {
            action.keyboardShortcut("s", modifiers: .command)
        } else if ThirdDesktop.bundled && (item.id == "player.windowLoadButton" ||
                   item.id.hasPrefix("player.titleMenu.item.") && item.title == "读取存档") {
            action.keyboardShortcut("l", modifiers: .command)
        } else {
            action
        }
    }

    private func adjustVolume(by amount: Double) {
        let rounded = ((masterVolume + amount) * 100).rounded() / 100
        masterVolume = min(1, max(0, rounded))
    }
}
