import XCTest
import Foundation
@testable import MangekyouCore

final class ModuleTests: XCTestCase {
    func testParentRelativeIncludeStaysInCatalogAndUsesLookupOrder() throws {
        try temporary { root in
            let main = try write(root, "dir/deep/root.s", "\\gvar,int,#sum\n@@@..\\child.s\n\\cal,#sum=#sum+1")
            let child = try write(root, "dir/child.s", "\\cal,#sum=7")
            let fallback = try write(root, "common/target.s", "@@Work\n\\ret")
            let catalog = try ScriptModuleCatalog(entries: [main, child, fallback],
                indexedResourceNames: ["dir/child.s", "common/target.s", "dir/deep/common/target.s"])
            XCTAssertEqual(try catalog.resourcePath("..\\child.s", currentSourceFile: main.sourceFile), "dir/child.s")
            XCTAssertEqual(try catalog.resourcePath("unused/../common/target.s", currentSourceFile: main.sourceFile),
                           "dir/deep/common/target.s")
            let noNearIndex = try ScriptModuleCatalog(entries: [main, child, fallback])
            XCTAssertEqual(try noNearIndex.resourcePath("unused/../common/target.s", currentSourceFile: main.sourceFile),
                           "common/target.s")
            XCTAssertThrowsError(try catalog.resourcePath("../../../outside.s", currentSourceFile: main.sourceFile))
            XCTAssertThrowsError(try catalog.resourcePath("../child.s/", currentSourceFile: main.sourceFile))
            let result = try machine(root, [main, child, fallback])
            XCTAssertEqual(result.phase, .finished)
            XCTAssertEqual(try result.value(named: "#sum"), .integer(8))
        }
    }
    func testOptInSummaryListsLoadedScriptsAndIncludedSources() throws {
        try temporary { root in
            let main = try write(root, "root.s", "@@@child.s\n@@Start\n\\wait,1")
            let child = try write(root, "child.s", "@@!IncludedOnly\n\\ret")
            let directory = try SafeDirectory(root)
            let catalog = try ScriptModuleCatalog(entries: [main, child])
            var machine = try ScriptMachine(
                program: ScriptProgram(ScriptDocument(data: directory.read(main.sourceFile),
                                                       relativePath: main.sourceFile)),
                allowExperimental: true,
                entryLabel: "@@Start",
                repository: ScriptRepository(directory: directory, catalog: catalog))
            machine.captureSourceVisits = true
            try machine.run()

            XCTAssertEqual(machine.phase, .waiting)
            let loaded = try XCTUnwrap(machine.summary.loadedSourceFiles)
            XCTAssertEqual(Set(loaded.map(\.sourceFile)), Set(["root.s", "child.s"]))
            XCTAssertEqual(loaded.first { $0.sourceFile == "child.s" }?.sourceSHA256, child.sourceSHA256)
            XCTAssertEqual(machine.summary.loadedSourceFilesTruncated, false)
            XCTAssertFalse(machine.summary.sourceVisits?.contains { $0.firstLocation.sourceFile == "child.s" } ?? true)
        }
    }

    func testFileExistenceRejectsDirectoryTraversalAndTreatsSafeDirectoryAsAbsent() throws {
        let ref = ScriptModuleReference(logicalPath: "root.s", sourceFile: "root.s",
                                        sourceSHA256: Data("root".utf8).sha256Hex)
        let indexed = try ScriptModuleCatalog(entries: [ref], indexedResourceNames: ["images/example.png"])
        XCTAssertFalse(try indexed.resourceExists("images\\", currentSourceFile: "root.s"))
        XCTAssertThrowsError(try indexed.resourceExists("images\\..\\", currentSourceFile: "root.s"))
        XCTAssertThrowsError(try indexed.resourceExists("/", currentSourceFile: "root.s"))
        let unindexed = try ScriptModuleCatalog(entries: [ref])
        XCTAssertThrowsError(try unindexed.resourceExists("images/", currentSourceFile: "root.s"))
    }
    func temporary(_ body: (URL) throws -> Void) throws {
        let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = base.appendingPathComponent(".build/owned-modules/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url,withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        try body(url)
    }
    @discardableResult func write(_ root: URL, _ relative: String, _ text: String, logical: String? = nil) throws -> ScriptModuleReference {
        let url = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),withIntermediateDirectories: true)
        let data = Data([0xef,0xbb,0xbf]) + Data(text.utf8); try data.write(to: url)
        return ScriptModuleReference(logicalPath: logical ?? relative,sourceFile: relative,sourceSHA256: data.sha256Hex)
    }
    func machine(_ root: URL, _ references: [ScriptModuleReference], selected: [String] = []) throws -> ScriptMachine {
        let directory = try SafeDirectory(root)
        var catalog = try ScriptModuleCatalog(entries: references)
        for name in selected { try catalog.select(sourceFile: name) }
        let first = references[0]
        let program = try ScriptProgram(ScriptDocument(data: directory.read(first.sourceFile),relativePath: first.sourceFile))
        var machine = try ScriptMachine(program: program,allowExperimental: true,repository: ScriptRepository(directory: directory,catalog: catalog))
        try machine.run(); return machine
    }
    func testCrossFileCallAndReturnRestoreTheSourceSnapshotAndCallerLocals() throws {
        try temporary { root in
            let main = try write(root,"root.s","\\gvar,int,#sum\n\\var,int,#local\n\\cal,#local=42\n\\sub,@@Work,\"lib\\worker.s\"\n\\cal,#sum=#sum+10")
            let work = try write(root,"copy/worker.s","@@Work\n\\var,int,#local\n\\cal,#local=7\n\\cal,#sum=#sum+2\n\\ret",logical: "lib/worker.s")
            let m = try machine(root,[main,work])
            XCTAssertEqual(m.phase,.finished); XCTAssertEqual(try m.value(named: "#sum"),.integer(12))
            XCTAssertEqual(try m.value(named: "#local"),.integer(42)); XCTAssertEqual(m.summary.callDepth,1)
            XCTAssertEqual(m.program.document.source.relativePath,"root.s")
            XCTAssertEqual(m.traces.first { $0.action == "module_call" }?.target?.sourceFile,"copy/worker.s")
            XCTAssertEqual(m.traces.first { $0.action == "module_return" }?.target?.sourceFile,"root.s")
            XCTAssertEqual(m.summary.moduleSnapshotCount,2)
        }
    }

    func testSingleOperandSubResolvesOnlyAnUnambiguousActiveCallerLabel() throws {
        try temporary { root in
            let parent = try write(root, "root.s", #"""
            @@!ParentHide
            \cal,#hideCount=#hideCount+1
            \ret
            @@!Start
            \gvar,int,#hideCount
            \sub,@@!SceneSkipStart,"avg/avgsystem_sceneskip.s"
            \wait,1
            """#)
            let child = try write(root, "avg/avgsystem_sceneskip.s", #"""
            @@!SceneSkipStart
            \sub,@@!ParentHide
            \ret
            """#, logical: "avg/avgsystem_sceneskip.s")
            let catalog = try ScriptModuleCatalog(entries: [parent, child])
            let directory = try SafeDirectory(root)
            var machine = try ScriptMachine(
                program: ScriptProgram(ScriptDocument(data: directory.read(parent.sourceFile),
                                                       relativePath: parent.sourceFile)),
                allowExperimental: true, entryLabel: "@@!Start",
                repository: ScriptRepository(directory: directory, catalog: catalog))
            try machine.run()
            XCTAssertEqual(machine.phase, .waiting)
            XCTAssertEqual(try machine.value(named: "#hideCount"), .integer(1))
            XCTAssertTrue(machine.traces.contains { $0.action == "ancestor_module_call_candidate" })
            XCTAssertEqual(machine.program.document.source.relativePath, "root.s")

            let missingParent = try write(root, "missing-root.s", "\\sub,@@!Child,\"child.s\"\n\\wait,1")
            let isolatedChild = try write(root, "child.s", "@@!Child\n\\sub,@@!CatalogOnly\n\\ret")
            let catalogOnly = try write(root, "unrelated.s", "@@!CatalogOnly\n\\ret")
            let missingCatalog = try ScriptModuleCatalog(entries: [missingParent, isolatedChild, catalogOnly])
            var missing = try ScriptMachine(
                program: ScriptProgram(ScriptDocument(data: directory.read(missingParent.sourceFile),
                                                       relativePath: missingParent.sourceFile)),
                allowExperimental: true,
                repository: ScriptRepository(directory: directory, catalog: missingCatalog))
            try missing.run()
            XCTAssertEqual(missing.stopReason, "unresolved_same_file_target")

            let ambiguousRoot = try write(root, "ambiguous-root.s", #"""
            @@!SharedHide
            \cal,#hideCount=#hideCount+1
            \ret
            @@!Start
            \gvar,int,#hideCount
            \sub,@@!Middle,"middle.s"
            \wait,1
            """#)
            let middle = try write(root, "middle.s", #"""
            @@!SharedHide
            \cal,#hideCount=#hideCount+10
            \ret
            @@!Middle
            \sub,@@!Child,"child.s"
            \ret
            """#, logical: "middle.s")
            let ambiguousChild = try write(root, "child.s", "@@!Child\n\\sub,@@!SharedHide\n\\ret", logical: "child.s")
            let ambiguousCatalog = try ScriptModuleCatalog(entries: [ambiguousRoot, middle, ambiguousChild])
            var ambiguous = try ScriptMachine(
                program: ScriptProgram(ScriptDocument(data: directory.read(ambiguousRoot.sourceFile),
                                                       relativePath: ambiguousRoot.sourceFile)),
                allowExperimental: true, entryLabel: "@@!Start",
                repository: ScriptRepository(directory: directory, catalog: ambiguousCatalog))
            try ambiguous.run()
            XCTAssertEqual(ambiguous.stopReason, "active_caller_label_ambiguous")
            XCTAssertEqual(try ambiguous.value(named: "#hideCount"), .integer(0))
        }
    }

    func testStaticallyEmptyDebugCommandsAdvanceWithoutChangingState() throws {
        try temporary { root in
            let main = try write(root, "root.s", #"""
            \gvar,int,#count
            \dbrk
            \ddlg,1
            \dthm,1
            \cal,#count=#count+1
            \wait,1
            """#)
            let machine = try machine(root, [main])
            XCTAssertEqual(machine.phase, .waiting)
            XCTAssertEqual(try machine.value(named: "#count"), .integer(1))
            XCTAssertTrue(machine.traces.contains { $0.action == "debug_break_noop_candidate" })
            XCTAssertTrue(machine.traces.contains { $0.action == "debug_dialog_noop_candidate" })
            XCTAssertTrue(machine.traces.contains { $0.action == "debug_theme_noop_candidate" })
        }
    }

    func testVgetVsetCopyTypedScalarsAndListContents() throws {
        try temporary { root in
            let main = try write(root, "root.s", #"""
            \gvar,int,#sourceValue
            \gvar,int,#targetValue
            \gvar,int,#publishedValue
            \cal,#sourceValue=4
            \vget,#targetValue,#sourceValue
            \vset,#publishedValue,#targetValue+3
            \gvar,list,SourceList
            \gvar,list,BackupList
            \gvar,list,PublishedList
            \gvar,int,#backupCount
            \gvar,int,#publishedCount
            \scp,SourceList
            \a,"first"
            \vget,BackupList,SourceList
            \scp,SourceList
            \a,"second"
            \scp,BackupList
            \?c
            \cal,#backupCount=ResultInt[0]
            \vset,PublishedList,BackupList
            \scp,PublishedList
            \?c
            \cal,#publishedCount=ResultInt[0]
            \wait,1
            """#)
            let result = try machine(root, [main])
            XCTAssertEqual(result.phase, .waiting)
            XCTAssertEqual(try result.value(named: "#targetValue"), .integer(4))
            XCTAssertEqual(try result.value(named: "#publishedValue"), .integer(7))
            XCTAssertEqual(try result.value(named: "#backupCount"), .integer(1))
            XCTAssertEqual(try result.value(named: "#publishedCount"), .integer(1))
            XCTAssertGreaterThanOrEqual(result.traces.filter { $0.action == "variable_get_candidate" }.count, 2)
            XCTAssertGreaterThanOrEqual(result.traces.filter { $0.action == "variable_set_candidate" }.count, 2)
        }
    }

    func testDifferentVariantsStopBeforeCallingAndRequireAnExplicitSelection() throws {
        try temporary { root in
            let main = try write(root,"root.s","\\gvar,int,#sum\n\\sub,@@Work,\"work.s\"")
            let a = try write(root,"data7.pack/work.s","@@Work\n\\cal,#sum=7\n\\ret",logical: "work.s")
            let b = try write(root,"data8.pack/work.s","@@Work\n\\cal,#sum=8\n\\ret",logical: "work.s")
            let stopped = try machine(root,[main,a,b])
            XCTAssertEqual(stopped.stopReason,"ambiguous_module_variants"); XCTAssertEqual(stopped.summary.callDepth,1)
            XCTAssertEqual(stopped.pendingModuleCandidates.count,2); XCTAssertEqual(try stopped.value(named: "#sum"),.integer(0))
            for (chosen,value) in [(a,7),(b,8)] {
                let run = try machine(root,[main,a,b],selected: [chosen.sourceFile])
                XCTAssertEqual(run.phase,.finished); XCTAssertEqual(try run.value(named: "#sum"),.integer(Int32(value)))
            }
        }
    }
    func testData8ResearchReplaySelectionRequiresCompleteUniqueConflictCoverage() throws {
        let data7 = ScriptModuleReference(logicalPath: "work.s", sourceFile: "data7.pack/work.s",
                                          sourceSHA256: Data("seven".utf8).sha256Hex)
        let data8 = ScriptModuleReference(logicalPath: "work.s", sourceFile: "data8.pack/work.s",
                                          sourceSHA256: Data("eight".utf8).sha256Hex)
        let unique = ScriptModuleReference(logicalPath: "unique.s", sourceFile: "data7.pack/unique.s",
                                           sourceSHA256: Data("unique".utf8).sha256Hex)
        var catalog = try ScriptModuleCatalog(entries: [data7, data8, unique])
        try catalog.selectData8CandidatesForResearchReplay(expectedConflictCount: 1)
        XCTAssertEqual(try catalog.resolve("work.s").sourceFile, data8.sourceFile)
        XCTAssertEqual(try catalog.resolve("unique.s").sourceFile, unique.sourceFile)

        var incomplete = try ScriptModuleCatalog(entries: [data7, data8, unique])
        XCTAssertThrowsError(try incomplete.selectData8CandidatesForResearchReplay(expectedConflictCount: 2))

        let other = ScriptModuleReference(logicalPath: "other.s", sourceFile: "data7.pack/other.s",
                                          sourceSHA256: Data("other-seven".utf8).sha256Hex)
        let local = ScriptModuleReference(logicalPath: "other.s", sourceFile: "local-cn.pack/other.s",
                                          sourceSHA256: Data("other-local".utf8).sha256Hex)
        var noUniqueData8 = try ScriptModuleCatalog(entries: [other, local])
        XCTAssertThrowsError(try noUniqueData8.selectData8CandidatesForResearchReplay(expectedConflictCount: 1))
    }
    func testSelectionManifestBindsCatalogDigestAndExactSourceVariant() throws {
        let data7 = ScriptModuleReference(logicalPath: "script/title/start_off.png",
            sourceFile: "data7.pack/script/title/start_off.png", sourceSHA256: Data("data7".utf8).sha256Hex)
        let data9 = ScriptModuleReference(logicalPath: "script/title/start_off.png",
            sourceFile: "data9.pack/script/title/start_off.png", sourceSHA256: Data("data9".utf8).sha256Hex)
        let catalogData = Data("pinned catalog".utf8)
        let manifest = ScriptCatalogSelectionManifest(status: .inferred,
            catalog: .init(path: "catalog.json", sha256: catalogData.sha256Hex, entryCount: 2),
            selections: [.init(logicalPath: "script/title/start_off.png",
                               sourceFile: data9.sourceFile, sourceSHA256: data9.sourceSHA256)])
        let manifestData = try JSONEncoder().encode(manifest)
        var catalog = try ScriptModuleCatalog(entries: [data7, data9])
        let summary = try catalog.applySelectionManifest(manifestData, catalogData: catalogData)
        XCTAssertEqual(summary.status, .inferred)
        XCTAssertEqual(summary.selectionCount, 1)
        XCTAssertEqual(summary.catalogSHA256, catalogData.sha256Hex)
        XCTAssertEqual(try catalog.resolve("SCRIPT/TITLE/START_OFF.PNG"), data9)

        var mismatchedCatalog = try ScriptModuleCatalog(entries: [data7, data9])
        XCTAssertThrowsError(try mismatchedCatalog.applySelectionManifest(manifestData,
            catalogData: Data("different catalog".utf8)))
        XCTAssertThrowsError(try mismatchedCatalog.resolve("script/title/start_off.png"))

        let wrongSource = ScriptCatalogSelectionManifest(status: .inferred,
            catalog: manifest.catalog,
            selections: [.init(logicalPath: "script/title/start_off.png",
                               sourceFile: data9.sourceFile, sourceSHA256: data7.sourceSHA256)])
        var mismatchedSource = try ScriptModuleCatalog(entries: [data7, data9])
        XCTAssertThrowsError(try mismatchedSource.applySelectionManifest(
            JSONEncoder().encode(wrongSource), catalogData: catalogData))
        XCTAssertThrowsError(try mismatchedSource.resolve("script/title/start_off.png"))
    }

    func testIdenticalAliasesResolveDeterministicallyWithoutMountPriority() throws {
        let text = Data("owned".utf8).sha256Hex
        let a = ScriptModuleReference(logicalPath: "work.s",sourceFile: "data7.pack/work.s",sourceSHA256: text)
        let b = ScriptModuleReference(logicalPath: "work.s",sourceFile: "data8.pack/work.s",sourceSHA256: text)
        let catalog = try ScriptModuleCatalog(entries: [b,a])
        XCTAssertEqual(try catalog.resolve("WORK.s").sourceFile,a.sourceFile)
        XCTAssertEqual(try catalog.variants(for: "work.s").count,2)
    }
    func testPathTraversalAbsolutePathsAndInvalidReferencesAreRejected() throws {
        for path in ["../work.s","/work.s","C:\\work.s","a//work.s","a/./work.s"] {
            XCTAssertThrowsError(try ScriptModuleCatalog.key(path))
        }
        let bad = ScriptModuleReference(logicalPath: "work.s",sourceFile: "work.s",sourceSHA256: "wrong")
        XCTAssertThrowsError(try ScriptModuleCatalog(entries: [bad]))
        let good = ScriptModuleReference(logicalPath: "work.s",sourceFile: "work.s",sourceSHA256: Data().sha256Hex)
        XCTAssertThrowsError(try ScriptModuleCatalog(entries: [good,good]))
    }
    func testUnicodeCanonicalEquivalenceIsNotAnImplicitLabelOrModuleAlias() throws {
        let a = "\u{00e9}.s", b = "e\u{301}.s"
        XCTAssertNotEqual(try ScriptModuleCatalog.key(a),try ScriptModuleCatalog.key(b))
        let program = try ScriptProgram(ScriptDocument(data: Data([0xef,0xbb,0xbf])+Data("@@\u{00e9}".utf8),relativePath: "root.s"))
        XCTAssertThrowsError(try program.label("@@e\u{301}"))
    }
    func testSelfDefaultAndQuotedSelfStayInTheCurrentModule() throws {
        for file in [""," ,SELF",",\"self\""] {
            let suffix = file == " ,SELF" ? ",SELF" : file
            let text = "\\sub,@@Work\(suffix)\n\\jmp,@@Done\n@@Work\n\\ret\n@@Done"
            var m = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: Data(text.utf8),relativePath: "root.s")),allowExperimental: true)
            try m.run(); XCTAssertEqual(m.phase,.finished)
        }
    }
    func testHashMismatchSymlinkAndMissingIncludesRemainTerminal() throws {
        try temporary { root in
            let main = try write(root,"root.s","\\sub,@@Work,\"work.s\"")
            let target = try write(root,"work.s","@@Work\n\\ret")
            try Data("changed".utf8).write(to: root.appendingPathComponent("work.s"))
            XCTAssertEqual(try machine(root,[main,target]).stopReason,"module_source_identity")
            let current = try write(root,"work.s","@@@included.s\n@@Work\n\\ret")
            XCTAssertEqual(try machine(root,[main,current]).stopReason,"module_not_in_catalog")
            try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("alias.s"),withDestinationURL: root.appendingPathComponent("work.s"))
            let alias = ScriptModuleReference(logicalPath: "work.s",sourceFile: "alias.s",sourceSHA256: current.sourceSHA256)
            XCTAssertEqual(try machine(root,[main,alias]).phase,.stopped)
        }
    }
    func testMissingCatalogUnsupportedSelectorAndRawEmptyAreNotDefaulted() throws {
        for (tail,reason) in [("\"elsewhere.s\"","module_catalog_required"),("1","non_string_module_selector"),("","empty_module_field_mapping_not_verified")] {
            var m = try ScriptMachine(program: ScriptProgram(ScriptDocument(data: Data("\\sub,@@Work,\(tail)".utf8),relativePath: "root.s")),allowExperimental: true)
            try m.run(); XCTAssertEqual(m.stopReason,reason)
        }
    }
    func testSnapshotAndModuleCountLimitsAreAppliedBeforeAnotherFileIsExecuted() throws {
        try temporary { root in
            let main = try write(root,"root.s","\\sub,@@Work,\"work.s\"")
            let target = try write(root,"work.s","@@Work\n\\ret")
            let directory = try SafeDirectory(root), catalog = try ScriptModuleCatalog(entries: [main,target])
            let program = try ScriptProgram(ScriptDocument(data: directory.read("root.s"),relativePath: "root.s"))
            var m = try ScriptMachine(program: program,allowExperimental: true,
                repository: ScriptRepository(directory: directory,catalog: catalog,maximumModules: 1))
            try m.run(); XCTAssertEqual(m.stopReason,"module_snapshot_budget"); XCTAssertEqual(m.summary.callDepth,1)
            XCTAssertThrowsError(try ScriptMachine(program: program,allowExperimental: true,
                repository: ScriptRepository(directory: directory,catalog: catalog,maximumBytes: 1)))
        }
    }
    func testResearchCopyLayoutPreservesEveryVariantAndPinsFileBytes() throws {
        try temporary { root in
            let first = try write(root,"data7.pack/avg/owned.s","@@Own")
            _ = try write(root,"data8.pack/avg/owned.s","@@Other")
            let directory = try SafeDirectory(root), inventory = try InventoryScanner().scan(directory)
            let catalog = try ScriptModuleCatalog.researchCopies(directory: directory,inventory: inventory)
            XCTAssertEqual(try catalog.variants(for: "avg/owned.s").count,2)
            XCTAssertEqual(catalog.reference(forPhysical: first.sourceFile)?.sourceSHA256,first.sourceSHA256)
            XCTAssertThrowsError(try catalog.resolve("avg/owned.s"))
        }
    }
}
