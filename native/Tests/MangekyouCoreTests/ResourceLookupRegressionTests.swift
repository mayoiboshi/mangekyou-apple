import Foundation
import XCTest
@testable import MangekyouCore

final class ResourceLookupRegressionTests: XCTestCase {
    func testLegalParentRelativeResourceCanBeAbsent() throws {
        let root = reference("dir/deep/root.s", "dir/deep/root.s")
        let catalog = try ScriptModuleCatalog(entries: [root], indexedResourceNames: [
            "dir/present.png", "dir/deep/common/target.png", "common/target.png", "common/root-only.png",
        ])
        XCTAssertTrue(try catalog.resourceExists("..\\present.png", currentSourceFile: root.sourceFile))
        XCTAssertFalse(try catalog.resourceExists("../missing.png", currentSourceFile: root.sourceFile))
        XCTAssertEqual(try catalog.resourcePath("../missing.png", currentSourceFile: root.sourceFile), "dir/missing.png")
        XCTAssertEqual(try catalog.resourcePath("unused/../common/target.png", currentSourceFile: root.sourceFile),
                       "dir/deep/common/target.png")
        XCTAssertEqual(try catalog.resourcePath("unused/../common/root-only.png", currentSourceFile: root.sourceFile),
                       "common/root-only.png")
        XCTAssertThrowsError(try catalog.resourceExists("../../../outside.png", currentSourceFile: root.sourceFile)) {
            XCTAssertEqual(String(describing: $0), "resource_path_escapes_catalog")
        }
    }

    func testResearchReplaySelectionCountsFoldedGroupsAndCommitsOnlyAfterValidation() throws {
        let data7 = reference("a/Work.s", "data7.pack/a/work.s")
        let data8 = reference("A\\work.s", "data8.pack/a/work.s")
        let identical = ScriptModuleReference(logicalPath: "same.s", sourceFile: "data7.pack/same.s",
                                             sourceSHA256: data7.sourceSHA256)
        let identicalAlias = ScriptModuleReference(logicalPath: "SAME.s", sourceFile: "data6.pack/same.s",
                                                  sourceSHA256: data7.sourceSHA256)
        var catalog = try ScriptModuleCatalog(entries: [data7, data8, identical, identicalAlias])
        try catalog.select(sourceFile: data7.sourceFile)
        XCTAssertThrowsError(try catalog.selectData8CandidatesForResearchReplay(expectedConflictCount: 2)) {
            XCTAssertEqual(String(describing: $0), "data8_replay_conflict_count_mismatch")
        }
        XCTAssertEqual(try catalog.resolve("a/work.s"), data7)
        try catalog.selectData8CandidatesForResearchReplay(expectedConflictCount: 1)
        XCTAssertEqual(try catalog.resolve("a/work.s"), data8)

        let uncovered = reference("z.s", "data7.pack/z.s")
        let conflict = reference("Z.s", "data9.pack/z.s")
        var invalid = try ScriptModuleCatalog(entries: [data7, data8, uncovered, conflict])
        try invalid.select(sourceFile: data7.sourceFile)
        XCTAssertThrowsError(try invalid.selectData8CandidatesForResearchReplay(expectedConflictCount: 2)) {
            XCTAssertEqual(String(describing: $0), "data8_replay_conflict_candidate_not_unique")
        }
        XCTAssertEqual(try invalid.resolve("a/work.s"), data7)
    }

    func testSlicedScriptUsesOffsetsFromStartOfScript() throws {
        let bytes = Data([0xef, 0xbb, 0xbf]) + Data("字🌙\nend".utf8)
        let prefixed = Data([0xff, 0xfe]) + bytes + Data([0xff])
        let slice = prefixed[2..<(2 + bytes.count)]
        XCTAssertEqual(slice.startIndex, 2)
        let source = try ScriptSource(data: slice, relativePath: "sliced.s")
        guard source.data.startIndex == 0 else {
            XCTFail("Script source data must use zero-based file offsets")
            return
        }
        XCTAssertEqual(source.sha256, bytes.sha256Hex)
        XCTAssertEqual(source.encoding, "utf-8")
        XCTAssertEqual(source.decodedText, "字🌙\nend")
        let firstScalar = source.location(source.scalars[0].bytes, line: 1)
        XCTAssertEqual(firstScalar.byteOffset, 3)
        XCTAssertEqual(firstScalar.byteLength, 3)
        XCTAssertEqual(firstScalar.rangeSHA256, Data("字".utf8).sha256Hex)
        XCTAssertEqual(source.location(0..<bytes.count, line: 1).rangeSHA256, bytes.sha256Hex)
        XCTAssertEqual(source.location(bytes.count..<bytes.count, line: 2).rangeSHA256, Data().sha256Hex)
    }

    private func reference(_ logicalPath: String, _ sourceFile: String) -> ScriptModuleReference {
        ScriptModuleReference(logicalPath: logicalPath, sourceFile: sourceFile,
                              sourceSHA256: Data(sourceFile.utf8).sha256Hex)
    }
}
