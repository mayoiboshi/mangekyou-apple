import SwiftUI

@main
struct MangekyouPad: App {
    var body: some Scene {
        WindowGroup {
            if CommandLine.arguments.contains(where: { $0.hasPrefix("--ipad-") }) {
                FourthTitle()
            } else {
                PadLibraryView()
            }
        }
    }
}
