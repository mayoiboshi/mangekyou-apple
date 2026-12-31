import Foundation
import XCTest
@testable import MangekyouCore

final class SaveVisualTextureCacheTests: XCTestCase {
    func testReusedResourceMustStillMatchBeforePublication() throws {
        // Match the other SafeDirectory tests. macOS temporary paths can
        // retain the /var alias even after resolving symlinks.
        let package = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let root = package.appendingPathComponent(".build/owned-fixtures/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let original = Data([1, 2, 3, 4])
        let file = root.appendingPathComponent("texture.bin")
        try original.write(to: file)
        let location = ScriptLocation(sourceFile: "texture.bin", sourceSHA256: original.sha256Hex,
            byteOffset: 0, byteLength: original.count, rangeSHA256: original.sha256Hex, lineNumber: 1)
        let reference = ScriptModuleReference(logicalPath: "fixture.s", sourceFile: "texture.bin",
            sourceSHA256: original.sha256Hex)
        let repository = try ScriptRepository(directory: SafeDirectory(root),
            catalog: ScriptModuleCatalog(entries: [reference]))
        let checks = SaveVisualResourceChecks()

        XCTAssertEqual(try SaveVisualObjectEncoder.serializedResourceName("texture.bin",
            location: location, repository: repository, checks: checks), "texture.bin")
        XCTAssertNoThrow(try checks.verify())
        try Data([4, 3, 2, 1]).write(to: file)
        _ = try SaveVisualObjectEncoder.serializedResourceName("texture.bin",
            location: location, repository: repository, checks: checks)
        XCTAssertThrowsError(try checks.verify())

        try original.write(to: file)
        let wrongRange = ScriptLocation(sourceFile: "texture.bin", sourceSHA256: original.sha256Hex,
            byteOffset: 0, byteLength: original.count, rangeSHA256: Data([0]).sha256Hex, lineNumber: 1)
        XCTAssertThrowsError(try SaveVisualObjectEncoder.readTexture(wrongRange,
            storage: ScriptStorage(), repository: repository))
    }
}
