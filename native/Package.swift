// swift-tools-version: 6.0
import PackageDescription
import Foundation

let package = Package(
    name: "Mangekyou",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "MangekyouCore", targets: ["MangekyouCore"]),
        .library(name: "MangekyouMedia", targets: ["MangekyouMedia"]),
        .executable(name: "Mangekyou", targets: ["MangekyouApp"]),
    ],
    targets: [
        // The interpreter's dispatch frame exceeds the Swift worker-thread stack
        // under -Onone. Keep debug symbols and optimize the core; the app stays unoptimized.
        .target(name: "MangekyouCore", swiftSettings: [
            .unsafeFlags(["-O"], .when(configuration: .debug))
        ]),
        .target(name: "MangekyouMedia", dependencies: ["MangekyouCore"]),
        .executableTarget(name: "MangekyouApp", dependencies: ["MangekyouCore", "MangekyouMedia"]),
        .testTarget(name: "MangekyouCoreTests", dependencies: ["MangekyouCore", "MangekyouMedia"])
    ]
)

// Developer checkouts provide this host locally alongside the shared sources.
if ProcessInfo.processInfo.environment["MANGEKYOU_LOCAL_CLI"] == "1" {
    package.products.append(.executable(name: "mangekyou-script", targets: ["MangekyouScript"]))
    package.targets.append(.executableTarget(name: "MangekyouScript", dependencies: ["MangekyouCore", "MangekyouMedia"]))
}
