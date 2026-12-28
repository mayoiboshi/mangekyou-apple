// swift-tools-version: 6.0
import PackageDescription
import Foundation

// The legacy V5 interpreter and the V11 interpreter have incompatible save
// layouts and dispatch semantics. A single binary must select exactly one.
let localCLI = ProcessInfo.processInfo.environment["MANGEKYOU_LOCAL_CLI"] == "1"
let runtime = ProcessInfo.processInfo.environment["MANGEKYOU_RUNTIME"] ?? (localCLI ? "v5" : "v11")
precondition(runtime == "v5" || runtime == "v11", "Unknown Mangekyou runtime")
let useV11 = runtime == "v11"
// Preserve the third-title source paths used by the local instruction index.
// V11 replaces matching units as a whole. Sources without a counterpart
// either belong in a version folder or are shared by both builds.
func exclusions(_ relativePath: String) -> [String] {
    let target = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(relativePath)
    if !useV11 { return ["V11"] }
    let files = FileManager.default
    let overrides = try! files.contentsOfDirectory(atPath: target.appendingPathComponent("V11").path)
    var excluded = overrides.filter { $0.hasSuffix(".swift") && files.fileExists(atPath: target.appendingPathComponent($0).path) }
    if files.fileExists(atPath: target.appendingPathComponent("V5").path) { excluded.append("V5") }
    return excluded.sorted()
}

let package = Package(
    name: "Mangekyou",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "MangekyouCore", targets: ["MangekyouCore"]),
        .library(name: "MangekyouMedia", targets: ["MangekyouMedia"]),
        .executable(name: "Mangekyou", targets: ["MangekyouApp"]),
    ],
    targets: [
        .target(name: "MangekyouCore", exclude: exclusions("Sources/MangekyouCore")),
        .target(name: "MangekyouMedia", dependencies: ["MangekyouCore"], exclude: exclusions("Sources/MangekyouMedia")),
        .executableTarget(name: "MangekyouApp", dependencies: ["MangekyouCore", "MangekyouMedia"], exclude: exclusions("Sources/MangekyouApp")),
        .testTarget(name: "MangekyouCoreTests", dependencies: ["MangekyouCore", "MangekyouMedia"], exclude: exclusions("Tests/MangekyouCoreTests"))
    ]
)

// Developer checkouts provide these hosts locally alongside the shared sources.
if localCLI && !useV11 {
    let path = "Sources/MangekyouScript"
    let dependencies: [Target.Dependency] = ["MangekyouCore", "MangekyouMedia"]
    if ProcessInfo.processInfo.environment["MANGEKYOU_FAST03"] == "1" {
        // Use the same renderer and receipt decoder as the full CLI.
        let shared = ["Fast03", "HeadlessMovieHost.swift", "HeadlessSystemCapture.swift",
                      "LoadThumbnailPass.swift", "ThumbnailCompositor.swift", "ThumbnailDrawing.swift",
                      "ThumbnailMotion.swift", "ThumbnailRaster.swift", "ThumbnailText.swift", "ScriptInputs.swift"]
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(path)
        let files = try! FileManager.default.contentsOfDirectory(atPath: folder.path)
        package.products.append(.executable(name: "fast03", targets: ["Fast03"]))
        package.targets.append(.executableTarget(name: "Fast03", dependencies: dependencies, path: path,
            exclude: files.filter { !shared.contains($0) }.sorted(), sources: shared))
    } else {
        package.products.append(.executable(name: "mangekyou-script", targets: ["MangekyouScript"]))
        package.targets.append(.executableTarget(name: "MangekyouScript", dependencies: dependencies, exclude: ["Fast03"]))
    }
}
