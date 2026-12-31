// swift-tools-version: 6.0
import PackageDescription
import Foundation

// Keep title-specific files in their existing Swift modules. Each target owns
// exactly its shared source directory and its explicitly registered title code.
let title05 = "Sources/Titles/Title05"
let titles = ["Sources/Titles/Title01", "Sources/Titles/Title02", title05]
let core = ["Sources/MangekyouCore"] + titles.map { "\($0)/Core" }
let media = ["Sources/MangekyouMedia"] + titles.map { "\($0)/Media" }
let desktop = ["macOS"] + titles.map { "\($0)/macOS" }
let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let localTools = ["Sources/MangekyouScript", "Sources/MangekyouInspect", "ResearchTools", "Artwork"].filter {
    FileManager.default.fileExists(atPath: packageRoot.appendingPathComponent($0).path)
}
let extras = ["Tests", "iPad", "\(title05)/Desktop", "\(title05)/Tools"]
    + titles.map { "\($0)/README.md" } + localTools

let package = Package(
    name: "Mangekyou",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "MangekyouCore", targets: ["MangekyouCore"]),
        .library(name: "MangekyouMedia", targets: ["MangekyouMedia"]),
        .executable(name: "Mangekyou", targets: ["macOS"]),
    ],
    targets: [
        .target(name: "MangekyouCore", path: ".",
                exclude: extras + media + desktop, sources: core),
        .target(name: "MangekyouMedia", dependencies: ["MangekyouCore"], path: ".",
                exclude: extras + core + desktop, sources: media),
        .executableTarget(name: "macOS", dependencies: ["MangekyouCore", "MangekyouMedia"], path: ".",
                          exclude: extras + core + media, sources: desktop),
        .testTarget(name: "MangekyouCoreTests", dependencies: ["MangekyouCore", "MangekyouMedia"])
    ]
)

// Developer checkouts provide this host locally alongside the shared sources.
if ProcessInfo.processInfo.environment["MANGEKYOU_LOCAL_CLI"] == "1" {
    package.products.append(.executable(name: "mangekyou-script", targets: ["MangekyouScript"]))
    package.targets.append(.executableTarget(name: "MangekyouScript", dependencies: ["MangekyouCore", "MangekyouMedia"]))
}
