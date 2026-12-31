// swift-tools-version: 6.0
import PackageDescription
import Foundation

let environment = ProcessInfo.processInfo.environment
let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let title03 = "Sources/Titles/Title03"
let title05 = "Sources/Titles/Title05"
let runtime = environment["MANGEKYOU_RUNTIME"] ?? (environment["MANGEKYOU_GUI03"] == "1" || environment["MANGEKYOU_FAST03"] == "1" ? "v5" : "v11")
precondition(["v5", "v11"].contains(runtime), "Unknown runtime")
let third = runtime == "v5"
let titles = third ? [title03] : ["Sources/Titles/Title01", "Sources/Titles/Title02", title05]

// The V5 and V11 interpreters have different state and save layouts.
// Both build into the same three modules. Only the explicitly shared files
// cross the runtime boundary, so a new V11 file cannot enter V5 by accident.
let shared: [String] = third ? (try! String(contentsOf: packageRoot.appendingPathComponent(
    "\(title03)/SharedSources.txt"), encoding: .utf8)).split(separator: "\n").map(String.init) : []
func inputs(_ directory: String, _ part: String) -> [String] {
    let base = third ? shared.filter { $0.hasPrefix(directory + "/") } : [directory]
    return base + titles.map { "\($0)/\(part)" }
}
func children(_ directory: String) -> [String] {
    (try! FileManager.default.contentsOfDirectory(atPath: packageRoot.appendingPathComponent(directory).path))
        .filter { !$0.hasPrefix(".") }.sorted().map { directory + "/" + $0 }
}
let core = inputs("Sources/MangekyouCore", "Core")
let media = inputs("Sources/MangekyouMedia", "Media")
let desktop = inputs("macOS", "macOS")
let localTools = ["Sources/MangekyouScript", "Sources/MangekyouInspect", "ResearchTools", "Artwork", "private"].filter {
    FileManager.default.fileExists(atPath: packageRoot.appendingPathComponent($0).path)
}
let inactive = third
    ? (["Sources/MangekyouCore", "Sources/MangekyouMedia", "macOS"].flatMap(children)
        .filter { !shared.contains($0) } + ["Sources/Titles/Title01", "Sources/Titles/Title02", title05, "\(title03)/SharedSources.txt"])
    : [title03, "\(title05)/Desktop", "\(title05)/Tools"]
let extras = ["Tests", "iPad"] + inactive + titles.map { "\($0)/README.md" } + localTools
let testsPath = "Tests/MangekyouCoreTests"
let testExclusions = third ? children(testsPath).filter { !shared.contains($0) && $0 != testsPath + "/Title03" }
    .map { String($0.dropFirst(testsPath.count + 1)) } : ["Title03"]
let libraries: [Target.Dependency] = ["MangekyouCore", "MangekyouMedia"]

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
        .executableTarget(name: "macOS", dependencies: libraries, path: ".",
                          exclude: extras + core + media, sources: desktop,
                          swiftSettings: third ? [.define("TITLE03_DESKTOP")] : []),
        .testTarget(name: "MangekyouCoreTests", dependencies: libraries, exclude: testExclusions)
    ]
)

// Developer-only tools are never a dependency of the application.
if environment["MANGEKYOU_LOCAL_CLI"] == "1" {
    let path = "Sources/MangekyouScript"
    if third && environment["MANGEKYOU_FAST03"] == "1" {
        let fast = ["Fast03", "HeadlessMovieHost.swift", "HeadlessSystemCapture.swift",
                    "LoadThumbnailPass.swift", "ThumbnailCompositor.swift", "ThumbnailDrawing.swift",
                    "ThumbnailMotion.swift", "ThumbnailRaster.swift", "ThumbnailText.swift", "ScriptInputs.swift"]
        let others = children(path).map { String($0.dropFirst(path.count + 1)) }.filter { !fast.contains($0) }
        package.products.append(.executable(name: "fast03", targets: ["Fast03"]))
        package.targets.append(.executableTarget(name: "Fast03", dependencies: libraries,
                                                 path: path, exclude: others, sources: fast))
    } else {
        let excluded = FileManager.default.fileExists(atPath: packageRoot.appendingPathComponent("\(path)/Fast03").path) ? ["Fast03"] : []
        package.products.append(.executable(name: "mangekyou-script", targets: ["MangekyouScript"]))
        package.targets.append(.executableTarget(name: "MangekyouScript", dependencies: libraries, exclude: excluded))
    }
}
