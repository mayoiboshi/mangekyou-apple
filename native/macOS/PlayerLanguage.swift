enum BundledPlayer {
    static let active = FirstLocalLaunch.isBundled || SecondLocalLaunch.isBundled || FifthLocalLaunch.isBundled
}

enum PlayerLanguage: String, CaseIterable, Sendable {
    case chinese = "zh"
    case japanese = "jp"

    var label: String { self == .chinese ? "简体中文" : "日本語" }
}
