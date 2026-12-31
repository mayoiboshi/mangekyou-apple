enum BundledPlayer {
    #if TITLE03_DESKTOP
    static let active = ThirdDesktop.bundled
    static let saveMenuTitle = "读档页码"
    static let historyShortcut = true
    static let checkingMultipleWindows = false
    #else
    static let active = FirstLocalLaunch.isBundled || SecondLocalLaunch.isBundled || FifthLocalLaunch.isBundled
    static let saveMenuTitle = FirstLocalLaunch.isBundled ? "存读档页码" : "读档页码"
    static let historyShortcut = SecondLocalLaunch.isBundled
    static var checkingMultipleWindows: Bool { FifthRoute.selected != nil }
    #endif
}

enum PlayerLanguage: String, CaseIterable, Sendable {
    case chinese = "zh"
    case japanese = "jp"

    var label: String { self == .chinese ? "简体中文" : "日本語" }
}
