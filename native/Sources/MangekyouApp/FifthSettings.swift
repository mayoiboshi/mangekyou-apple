import AppKit
import SwiftUI

/// AppKit handles local OS dialogs requested by the verified settings menu.
enum FifthSettingsPanel: String, Identifiable {
    case typeface, system
    var id: String { rawValue }
}

struct FifthSettings: View {
    let panel: FifthSettingsPanel
    private let first: Bool
    private let chinese: Bool
    let apply: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var choice: String
    private let fonts: [String]

    init(panel: FifthSettingsPanel, initial: String?, first: Bool = false, chinese: Bool = false,
         apply: @escaping (String?) -> Void) {
        self.panel = panel
        self.first = first
        self.chinese = chinese
        self.apply = apply
        let families = NSFontManager.shared.availableFontFamilies.filter {
            !$0.hasPrefix(".") && NSFont(name: $0, size: 24) != nil
        }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        fonts = families
        let font = initial.flatMap { NSFont(name: $0, size: 24)?.familyName }
        _choice = .init(initialValue: font.flatMap { families.contains($0) ? $0 : nil } ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch panel {
            case .typeface:
                Text("选择对白字体").font(.headline)
                Picker("字体", selection: $choice) {
                    Text("游戏默认字体").tag("")
                    ForEach(fonts, id: \.self) { name in Text(name).tag(name) }
                }
                Text("「示范文本」  美少女万華鏡")
                    .font(choice.isEmpty ? .system(size: 23) : .custom(choice, size: 23))
                    .frame(maxWidth: .infinity, minHeight: 72)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                HStack {
                    Spacer()
                    Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("设置") {
                        let name = choice.isEmpty ? nil : NSFont(name: choice, size: 24)?.fontName
                        dismiss()
                        apply(name)
                    }.keyboardShortcut(.defaultAction)
                }
            case .system:
                Text("系统信息").font(.headline)
                LabeledContent("游戏", value: SecondLocalLaunch.isBundled ? SecondLocalLaunch.name(chinese: chinese) :
                        first ? (chinese ? FirstLocalLaunch.chineseDisplayName : FirstLocalLaunch.displayName) : FifthTitle.displayName)
                LabeledContent("系统", value: "macOS " + ProcessInfo.processInfo.operatingSystemVersionString)
                LabeledContent("画面尺寸", value: "1280 × 720")
                LabeledContent("存档格式", value: SecondLocalLaunch.isBundled ? "第二作 Mac 存档 · V10" : (first ? "V10" : "V11"))
                HStack {
                    Spacer()
                    Button("关闭") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .frame(width: 386)
        .padding(22)
    }
}
