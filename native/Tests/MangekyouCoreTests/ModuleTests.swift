import XCTest
import Foundation
@testable import MangekyouCore

final class ModuleTests: XCTestCase {
    func testFirstMusicPointerExcludesBitmapPadding() {
        let seek = "dfa258edcb8c202d7f14a42cc68063a8e48e91d23a9acf831b9f65c59ee97103"
        let volume = "2a49af71474099d1ee9174d4f8f93f49d438f44f102b2f5c88ecc39675012357"
        func hit(_ x: Int32, _ y: Int32, seekBar: Bool = false) -> Int32? {
            FirstTitleProfile.musicPointerValue(callback:seekBar ? "@@!Seek" : "@@!Volume",
                digest:seekBar ? seek : volume,bitmap:seekBar ? SIMD2(400,32) : SIMD2(208,32),
                origin:seekBar ? SIMD2(210,94) : SIMD2(700,92),maximum:100,pointer:SIMD2(x,y))
        }
        XCTAssertEqual(hit(700,92),0)
        XCTAssertEqual(hit(798,100),50)
        XCTAssertEqual(hit(895,107),99)
        XCTAssertNil(hit(896,100))
        XCTAssertNil(hit(798,108))
        XCTAssertNil(hit(.min,100))
        XCTAssertEqual(hit(608,113,seekBar:true),100)
        XCTAssertNil(hit(609,113,seekBar:true))
        XCTAssertNil(hit(608,114,seekBar:true))
        XCTAssertNil(FirstTitleProfile.musicRailSize(callback:"@@!Seek",digest:volume,bitmap:SIMD2(208,32)))
    }

    func testNumberedRouteTagsRequireRegisteredCallsAndCarryTheCallerPath() throws {
        try temporary { root in
            let script = try write(root, "chapter.s", #"""
            \gvar,str,Caller
            \gvar,int,Route,Before,After
            \vexs,RouteText[0]
            \cal,Before=ResultInt[0]
            \gvar,str,RouteText[2]
            \vexs,RouteText[0]
            \cal,After=ResultInt[0]
            ^selectset1
            ^selectjmp
            \wait,900
            @@!Avg_SelectSetCommand
            \cal,Caller=ParamStr[0],Route=ParamInt[1]
            \ret
            @@!Avg_SelectFlagJmp
            \wait,23
            """#)
            let dir = try SafeDirectory(root)
            let catalog = try ScriptModuleCatalog(entries: [script])
            let program = try ScriptProgram(ScriptDocument(data: dir.read(script.sourceFile), relativePath: script.sourceFile))
            var base = try ScriptMachine(program: program, allowExperimental: true,
                repository: ScriptRepository(directory: dir, catalog: catalog))
            base.storage.isTitle02 = true
            var missing = base
            try missing.run()
            XCTAssertEqual(missing.stopReason, "route_tag_registration_missing")
            try base.storage.registerReplacement(key: "^selectset", value: #"\sub,@@!Avg_SelectSetCommand,self,SelfFileName,"#)
            try base.storage.registerReplacement(key: "^selectjmp", value: #"\jmp,@@!Avg_SelectFlagJmp,self,"#)
            try base.run()
            XCTAssertNil(base.stopReason)
            XCTAssertEqual(base.clickWaitRemaining, 23)
            XCTAssertEqual(try base.value(named: "Caller"), .string("chapter.s"))
            XCTAssertEqual(try base.value(named: "Route"), .integer(1))
            XCTAssertEqual(try base.value(named: "Before"), .integer(0))
            XCTAssertEqual(try base.value(named: "After"), .integer(2))
        }
    }

    func testFirstSpeakerOutlineFollowsNameTextAndFontSlotOne() throws {
        try temporary { root in
            let script = try write(root, "window.s", "\\gvar,msg,MessageText,NameText\r\n\\wait,1")
            let dir = try SafeDirectory(root)
            let program = try ScriptProgram(ScriptDocument(data: dir.read(script.sourceFile), relativePath: script.sourceFile))
            let config = try ScriptTable(data: Data("Font[0].Style=13\r\nFont[0].StyleColor=$000000\r\nFont[1].Style=5\r\nFont[1].StyleColor=$FFFFFF\r\n".utf8),
                                         relativePath: "config.txt")
            for first in [true, false] {
                let title = ScriptModuleReference(logicalPath: "startup.s", sourceFile: "data0.pack/startup.s",
                    sourceSHA256: first ? FirstTitleProfile.startup : String(repeating: "1", count: 64))
                let catalog = try ScriptModuleCatalog(entries: [script, title])
                var machine = try ScriptMachine(program: program, allowExperimental: true,
                    repository: ScriptRepository(directory: dir, catalog: catalog), configuration: config)
                XCTAssertNil(machine.firstSpeakerOutline)
                XCTAssertNil(machine.firstDialogueOutline)
                try machine.run()
                XCTAssertNil(machine.stopReason)
                guard first else {
                    XCTAssertNil(machine.firstSpeakerOutline)
                    XCTAssertNil(machine.firstDialogueOutline)
                    continue
                }
                let body = try XCTUnwrap(machine.firstDialogueOutline)
                XCTAssertEqual(try machine.value(named: "MessageText"), .object(body.handle))
                XCTAssertEqual(body.argb, 0xff00_0000)
                machine.storage.fontOverrides["Font[0].StyleColor"] = .integer(0x112233)
                XCTAssertEqual(machine.firstDialogueOutline?.argb, 0xff11_2233)
                machine.storage.fontOverrides["Font[0].Style"] = .integer(0)
                XCTAssertNil(machine.firstDialogueOutline)
                let outline = try XCTUnwrap(machine.firstSpeakerOutline)
                XCTAssertEqual(try machine.value(named: "NameText"), .object(outline.handle))
                XCTAssertNotEqual(try machine.value(named: "MessageText"), .object(outline.handle))
                XCTAssertEqual(outline.argb, 0xffff_ffff)
                machine.storage.fontOverrides["Font[1].StyleColor"] = .integer(0xabcdef)
                XCTAssertEqual(machine.firstSpeakerOutline?.argb, 0xffab_cdef)
                machine.storage.fontOverrides["Font[1].Style"] = .integer(0)
                XCTAssertNil(machine.firstSpeakerOutline)
            }
        }
    }

    func testFirstFaceWindowSwitchHonorsPaddingWithoutChangingOtherLineTags() throws {
        try temporary { root in
            let input = [
                #"\gvar,int,Enabled"#, #"\gvar,str,Literal"#,
                "^facewindow,1\t\t\t", #"\wait,1"#,
                "^facewindow,0\t\t\t", #"\wait,2"#,
                "@@!Avg_FaceWindowEnable", #"\cal,Enabled=ParamInt[0],Literal=ParamStr[0]"#, #"\ret"#
            ].joined(separator: "\r\n")
            let script = try write(root, "scene.s", input)
            let dir = try SafeDirectory(root)
            let program = try ScriptProgram(ScriptDocument(data: dir.read(script.sourceFile), relativePath: script.sourceFile))
            for first in [true, false] {
                let title = ScriptModuleReference(logicalPath: "startup.s", sourceFile: "data0.pack/startup.s",
                    sourceSHA256: first ? FirstTitleProfile.startup : String(repeating: "1", count: 64))
                let catalog = try ScriptModuleCatalog(entries: [script, title])
                var machine = try ScriptMachine(program: program, allowExperimental: true,
                    repository: ScriptRepository(directory: dir, catalog: catalog))
                try machine.storage.registerReplacement(key: "^facewindow", value: #"\sub,@@!Avg_FaceWindowEnable,self"#)
                try machine.run()
                XCTAssertNil(machine.stopReason)
                XCTAssertEqual(machine.clickWaitRemaining, 1)
                XCTAssertEqual(try machine.value(named: "Enabled"), .integer(first ? 1 : 0))
                XCTAssertEqual(try machine.value(named: "Literal"), .string("1\t\t\t"))
                try machine.advanceClickWait(ticks: 1)
                try machine.run()
                XCTAssertNil(machine.stopReason)
                XCTAssertEqual(machine.clickWaitRemaining, 2)
                XCTAssertEqual(try machine.value(named: "Enabled"), .integer(0))
            }
        }
    }

    func testFirstFaceSaveReadsTheBoundResourceWithoutALooseCopy() throws {
        try temporary { root in
            let startup = ScriptModuleReference(logicalPath: "startup.s", sourceFile: "data0.pack/startup.s",
                sourceSHA256: FirstTitleProfile.startup)
            let bytes = Data("synthetic binding".utf8)
            let name = "charaface/speaker/expression.png"
            let face = ScriptModuleReference(logicalPath: name, sourceFile: "data1.pack/" + name,
                sourceSHA256: bytes.sha256Hex)
            let catalog = try ScriptModuleCatalog(entries: [startup], indexedResourceNames: [name])
            let repository = try ScriptRepository(directory: SafeDirectory(root), catalog: catalog,
                materializePinnedResource: nil, loadPinnedResourceData: { _ in bytes },
                supplyResource: { _ in face })
            let location = face.wholeFileLocation(byteLength: bytes.count)
            XCTAssertEqual(try SaveVisualObjectEncoder.readTexture(location, storage: ScriptStorage(),
                                                                  repository: repository), bytes)
            XCTAssertThrowsError(try repository.firstFaceData(face.wholeFileLocation(byteLength: bytes.count - 1)))
            XCTAssertNil(try repository.firstFaceData(startup.wholeFileLocation(byteLength: 1)))
            XCTAssertNil(FirstTitleProfile.faceName("data1.pack/charaface/../other.png"))
        }
    }

    func testFirstStartupWaitDistinguishesTheNoticeFromTheMovieAndOtherTitles() {
        let maker = "data7.pack/script/makerlogo/main.s"
        let title = "data7.pack/script/title/main.s"
        let digest = "6bd46e301a95f2498a8b55e36379235397d5f135a7292c936ad96eca3281806d"
        func wait(_ path: String, _ hash: String, _ line: Int) -> FirstTitleProfile.StartupWait? {
            FirstTitleProfile.startupWait(at: ScriptLocation(sourceFile: path, sourceSHA256: hash,
                byteOffset: 0, byteLength: 0, rangeSHA256: hash, lineNumber: line))
        }
        XCTAssertEqual(wait(maker, digest, 27), .notice)
        XCTAssertEqual(wait(maker, digest, 32), .logo)
        XCTAssertEqual(wait(title, FirstTitleProfile.titleScript, 25), .title)
        XCTAssertNil(wait(maker, digest, 31))
        XCTAssertNil(wait(title, digest, 32))
        XCTAssertNil(wait(title, SecondTitleProfile.titleSHA256, 25))
        XCTAssertNil(wait(title, FirstTitleProfile.titleScript, 29))
    }

    func testSecondTitleViewScrollSamplesOnlyItsSingleZeroPeriodTimer() throws {
        let source = Data(#"""
        \gvar,int,Sample
        \gvar,timer,Pan
        \scp,Pan
        \l,@@!ViewScroll
        \t,0
        \e
        \clk,200
        @@!ViewScroll
        \scp,inp
        \mp
        \cal,Sample=ResultInt[0]
        \ret
        """#.utf8)
        let program = try ScriptProgram(ScriptDocument(data:source,relativePath:"test.s"))
        var player = try ScriptMachine(program:program,allowExperimental:true)
        player.storage.isTitle02 = true
        try player.supplyInitialPointerSample((640,360))
        try player.run()
        XCTAssertTrue(player.secondTitleViewTimerActive)
        XCTAssertEqual(player.clickWaitRemaining,200)
        XCTAssertFalse(try player.dispatchDueTimer())
        player.updateSecondTitlePointer(x:1120,y:410)
        player.updateSecondTitlePointer(x:1280,y:410)
        player.updateSecondTitlePointer(x:500,y:-1)
        player.advanceTimerClock(ticks:33)
        XCTAssertTrue(try player.dispatchDueTimer())
        XCTAssertFalse(player.secondTitleViewTimerActive)
        try player.run()
        XCTAssertEqual(try player.value(named:"Sample"),.integer(1120))
        XCTAssertEqual(player.clickWaitRemaining,200)
        XCTAssertFalse(try player.dispatchDueTimer())
        let handle = try XCTUnwrap(player.storage.timers.keys.first)
        player.storage.timers[handle]?.interval = 1
        XCTAssertFalse(player.secondTitleViewTimerActive)
        player.storage.timers[handle]?.interval = 0
        player.storage.isTitle02 = false
        XCTAssertFalse(player.secondTitleViewTimerActive)
    }

    func testLegacySliderCannotLoadFromUnboundScriptAtSameLogicalPath() throws {
        let bytes = Data(#"""
        \gvar,bar,Bar
        \scp,Bar
        \l,"Scroll_Button.b","Scroll_Bar_s.b",0
        """#.utf8)
        let document = try ScriptDocument(data:bytes,relativePath:"data7.pack/script/config/layout.s")
        var player = try ScriptMachine(program:ScriptProgram(document),allowExperimental:true)
        player.storage.isTitle02 = true
        try player.run()
        XCTAssertEqual(player.stopReason,"table_object_scope_required")
        XCTAssertTrue(player.soundmodeBarControls.isEmpty)
    }

    func testSecondTitleRestatedFadeRetainsOnlyUnclaimedInitialLevels() throws {
        try temporary { root in
            let script = try write(root, "audio.s", #"""
            \scp,snd[3]
            \l,"clip.ogg"
            \v,0,0
            \pan,0,1000\v,128,1000\p,1
            \pan,0,1000\v,128,1000\p,1
            \pan,0,1000\v,128,1000\p,1
            """#)
            var ogg = Data("OggS".utf8) + Data(repeating: 0, count: 23)
            ogg[5] = 2; ogg[26] = 1; ogg.append(30)
            ogg.append(Data([1]) + Data("vorbis".utf8) + Data(repeating: 0, count: 23))
            try ogg.write(to: root.appendingPathComponent("clip.ogg"))
            let clip = ScriptModuleReference(logicalPath: "clip.ogg", sourceFile: "clip.ogg", sourceSHA256: ogg.sha256Hex)
            let repo = try ScriptRepository(directory: SafeDirectory(root), catalog: .init(entries: [script,clip]))
            let bytes = try SafeDirectory(root).read(script.sourceFile)
            let program = try ScriptProgram(ScriptDocument(data: bytes, relativePath: script.sourceFile))
            var machine = try ScriptMachine(program: program, allowExperimental: true, repository: repo)
            machine.storage.isTitle02 = true
            let musicRoot = try write(root, "music.s", #"""
            \scp,snd[1]\l,"clip.ogg"
            \v,256,0\pan,0,0\p,1
            \v,256,1500\pan,0,1500\p,1
            """#)
            let music = try SafeDirectory(root).read(musicRoot.sourceFile)
            let musicRepository = try ScriptRepository(directory: SafeDirectory(root), catalog: .init(entries: [musicRoot,clip]))
            let song = try ScriptProgram(ScriptDocument(data: music, relativePath: musicRoot.sourceFile))
            var playback = try ScriptMachine(program: song, allowExperimental: true, repository: musicRepository)
            playback.storage.isTitle02 = true
            try playback.run()
            try playback.acknowledgeSoundPlayback()
            try playback.run()
            let musicChannel = try XCTUnwrap(playback.soundPlaybackChannel)
            XCTAssertEqual(playback.soundPlaybackInitialVolume, 256)
            XCTAssertEqual(playback.immediateSoundPans[musicChannel], 0)
            XCTAssertEqual(playback.takeSoundVolumeChanges()[musicChannel]?.duration, 1500)
            try machine.run()
            let channel = try XCTUnwrap(machine.soundPlaybackChannel)
            XCTAssertEqual(machine.soundPlaybackInitialVolume, 0)
            try machine.acknowledgeSoundPlayback()
            try machine.run()
            XCTAssertEqual(machine.soundPlaybackInitialVolume, 0)
            XCTAssertEqual(machine.immediateSoundPans[channel], 0)
            XCTAssertEqual(machine.takeSoundVolumeChanges()[channel]?.duration, 1000)
            XCTAssertEqual(machine.takeSoundPanChanges()[channel]?.duration, 1000)
            try machine.acknowledgeSoundPlayback()
            try machine.run()
            XCTAssertEqual(machine.phase, .waitingForMedia)
            XCTAssertNil(machine.soundPlaybackInitialVolume)
            XCTAssertNil(machine.immediateSoundPans[channel])
        }
    }

    func testSecondTitleNativeSystemBankIsDistinctFromTheSlotMarker() throws {
        let marker = SecondTitleProfile.systemMarker
        XCTAssertEqual(marker.count, 44)
        XCTAssertEqual(SecondTitleProfile.slotMarker.count, 40)
        let bank = try SaveSystemData.encodeNew(from: ScriptStorage(), headerTemplate: marker, seed: 41)
        XCTAssertNoThrow(try SaveSystemData(data: bank, headerTemplate: marker))
        XCTAssertThrowsError(try SaveSystemData(data: bank,
            headerTemplate: SecondTitleProfile.slotMarker + marker.suffix(4)))
    }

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
    func testTrailingHorizontalLabelPaddingCandidateResolvesDirectSub() throws {
        try temporary { root in
            let script = try write(root, "root.s", "@@!Start\n\\gvar,int,#calls\n\\sub,@@Work\n\\wait,1\n@@Work\t\n\\cal,#calls=#calls+1\n\\ret")
            let result = try machine(root, [script])
            XCTAssertEqual(result.phase, .waiting)
            XCTAssertEqual(try result.value(named: "#calls"), .integer(1))
        }
    }
    func testSatMedianCandidateClampsThreeSignedOperandsAndReplacesResults() throws {
        try temporary { root in
            let script = try write(root, "root.s", #"""
            @@!Start
            \gvar,int,#value
            \gvar,int,#lower
            \gvar,int,#upper
            \gvar,int,#above
            \gvar,int,#below
            \gvar,int,#inside
            \cal,#lower=-10
            \cal,#upper=10
            \cal,#value=25
            \fmt,"stale",0
            \sat,#value,#lower,#upper
            \cal,#above=ResultInt
            \cal,#value=-15
            \sat,#value,#lower,#upper
            \cal,#below=ResultInt
            \cal,#value=3
            \sat,#value,#lower,#upper
            \cal,#inside=ResultInt
            \wait,1
            """#)
            let result = try machine(root, [script])
            XCTAssertEqual(result.phase, .waiting)
            XCTAssertEqual(try result.value(named: "#above"), .integer(10))
            XCTAssertEqual(try result.value(named: "#below"), .integer(-10))
            XCTAssertEqual(try result.value(named: "#inside"), .integer(3))
            XCTAssertEqual(try result.value(named: "ResultInt"), .integer(3))
            XCTAssertThrowsError(try result.value(named: "ResultStr"))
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

    func testSelfSelectorSubCanResolveCallerLabelWithArguments() throws {
        try temporary { root in
            let parent = try write(root, "root.s", #"""
            @@!Start
            \gvar,int,#value
            \sub,@@!Helper,"lib/worker.s"
            \wait,1
            @@!ParentCallback
            \cal,#value=ParamInt[0]
            \ret
            """#)
            let child = try write(root, "copy/worker.s", #"""
            @@!Helper
            \sub,@@!ParentCallback,self,7
            \ret
            """#, logical: "lib/worker.s")
            let catalog = try ScriptModuleCatalog(entries: [parent, child])
            let directory = try SafeDirectory(root)
            var machine = try ScriptMachine(
                program: ScriptProgram(ScriptDocument(data: directory.read(parent.sourceFile),
                                                       relativePath: parent.sourceFile)),
                allowExperimental: true, entryLabel: "@@!Start",
                repository: ScriptRepository(directory: directory, catalog: catalog))
            try machine.run()
            XCTAssertEqual(machine.phase, .waiting)
            XCTAssertEqual(try machine.value(named: "#value"), .integer(7))
            XCTAssertTrue(machine.traces.contains { $0.action == "ancestor_module_call_candidate" })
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
    func testSavedBuiltinIdentityDiagnosticNamesAvailableAndMissingHandles() throws {
        func int32(_ value: Int32) -> Data {
            var little = value.littleEndian
            return withUnsafeBytes(of: &little) { Data($0) }
        }
        func utf16(_ value: String) -> Data {
            var length = Int16(value.utf16.count).littleEndian
            return withUnsafeBytes(of: &length) { Data($0) } + value.data(using: .utf16LittleEndian)!
        }
        func builtin(_ name: String) -> Data {
            var header = Data(repeating: 0, count: 18)
            header[12] = 2
            header[13] = 0
            return header + utf16(name) + utf16(name) + Data(repeating: 0, count: 16) + int32(1)
                + utf16("0_\(name),0") + Data("objd".utf8) + int32(1) + int32(0)
        }
        let state = int32(2) + builtin("sys") + builtin("twitter")
        let arrays = try SaveVariableArrays(state: state, decodedOffset: 0, inspectVersion11: true)
        let checks = ScriptStorage().savedBuiltinIdentityChecks(arrays)
        XCTAssertEqual(checks.map(\.name), ["sys", "twitter"])
        XCTAssertEqual(checks.map(\.status), [.verified, .inferred])
        XCTAssertNil(checks[0].issue)
        XCTAssertNil(checks[0].expectedCapacity)
        XCTAssertEqual(checks[1].issue, "opaque_saved_builtin_identity_only_no_methods")
        XCTAssertNil(checks[1].expectedCapacity)
        XCTAssertEqual(ScriptStorage().verifiedSavedBuiltinIdentityCount(arrays), 1)
        XCTAssertThrowsError(try ScriptStorage().read("twitter"))
        var staged = ScriptStorage()
        staged.allowSavedV11OpaqueBuiltinIdentityCandidates = true
        guard case .object = try staged.read("twitter") else { return XCTFail("Expected an opaque identity candidate") }
    }

    func testSavedDirectSoundIdentityReportsComparedCapacity() throws {
        func int32(_ value: Int32) -> Data {
            var little = value.littleEndian
            return withUnsafeBytes(of: &little) { Data($0) }
        }
        func utf16(_ value: String) -> Data {
            var length = Int16(value.utf16.count).littleEndian
            return withUnsafeBytes(of: &length) { Data($0) } + value.data(using: .utf16LittleEndian)!
        }
        var header = Data(repeating: 0, count: 18)
        header[12] = 2
        var state = int32(1) + header + utf16("dsnd") + utf16("dsnd") + Data(repeating: 0, count: 16) + int32(15)
        for index in 0..<15 {
            state += utf16("0_dsnd,\(index)") + Data("objd".utf8) + int32(1) + int32(0)
        }
        let arrays = try SaveVariableArrays(state: state, decodedOffset: 0, inspectVersion11: true)

        var fifteenChannelStorage = ScriptStorage()
        fifteenChannelStorage.directSoundChannelCount = 15
        let matched = try XCTUnwrap(fifteenChannelStorage.savedBuiltinIdentityChecks(arrays).first)
        XCTAssertEqual(matched.expectedCapacity, 15)
        XCTAssertEqual(matched.elementCount, 15)
        XCTAssertEqual(matched.status, .verified)
        XCTAssertNil(matched.issue)

        let defaultStorage = try XCTUnwrap(ScriptStorage().savedBuiltinIdentityChecks(arrays).first)
        XCTAssertEqual(defaultStorage.expectedCapacity, 16)
        XCTAssertEqual(defaultStorage.status, .unsupported)
        XCTAssertEqual(defaultStorage.issue, "saved_builtin_sound_capacity_mismatch")
    }

    func testV11SelfReferenceScopeMapsOnlyBoundGlobalObjects() throws {
        var storage = ScriptStorage()
        try storage.declare("selectbuttonlist", category: "gvar", type: "list")
        let frame = try XCTUnwrap(storage.frames.first)
        guard case .object(let systemHandle) = try storage.read("sys"),
              case .object(let listHandle) = try storage.read("selectbuttonlist") else {
            return XCTFail("Expected staged global object handles")
        }

        XCTAssertEqual(try ScriptMachine.restoredScope("0_sys,0", storage: storage, frame: frame,
                                                       slotHeaderVersion: 11), [systemHandle])
        XCTAssertEqual(try ScriptMachine.restoredScope("0_selectbuttonlist,0", storage: storage, frame: frame,
                                                       slotHeaderVersion: 11), [listHandle])
        XCTAssertThrowsError(try ScriptMachine.restoredScope("1_selectbuttonlist,0", storage: storage,
                                                             frame: frame, slotHeaderVersion: 11))
        XCTAssertThrowsError(try ScriptMachine.restoredScope("0_selectbuttonlist,0", storage: storage,
                                                             frame: frame, slotHeaderVersion: 10))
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
