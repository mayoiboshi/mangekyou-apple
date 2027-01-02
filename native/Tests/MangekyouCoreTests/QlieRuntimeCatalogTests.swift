#if os(macOS)
import Foundation
import XCTest
@testable import MangekyouCore

final class QlieRuntimeCatalogTests: XCTestCase {
    private struct SyntheticEntry {
        let name: String
        let plain: Data
    }

    private func fixture() throws -> SafeDirectory {
        let fm = FileManager.default
        let rawTemp = fm.temporaryDirectory.path
        guard let canonical = rawTemp.withCString({ realpath($0, nil) }) else {
            throw ResourceError.system("test_temp_root", errno)
        }
        defer { free(canonical) }
        let url = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return try SafeDirectory(url)
    }

    private func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
        var encoded = value.littleEndian
        withUnsafeBytes(of: &encoded) { data.append(contentsOf: $0) }
    }

    private func encryptName(_ name: String, archiveKey: UInt32) throws -> Data {
        guard let raw = name.data(using: .utf16LittleEndian) else {
            throw ResourceError.rejected("test_utf16")
        }
        var encrypted = raw
        let count = encrypted.count / 2
        let countWord = UInt32(truncatingIfNeeded: count)
        let magic = ((countWord &* countWord) ^ countWord ^ 0x3E13 ^ (archiveKey >> 16) ^ archiveKey) & 0xFFFF
        var state = magic
        encrypted.withUnsafeMutableBytes { buf in
            for index in 0..<count {
                state = 8 &* state &+ magic &+ UInt32(truncatingIfNeeded: index)
                buf[index * 2] ^= UInt8(truncatingIfNeeded: state)
                buf[index * 2 + 1] ^= UInt8(truncatingIfNeeded: state >> 8)
            }
        }
        return encrypted
    }

    private func buildV31Archive(entries: [SyntheticEntry], seedByte: UInt8 = 11) throws -> Data {
        let keyBlock = Data((0..<256).map { UInt8(($0 &* 37 &+ Int(seedByte)) & 0xFF) })
        let archiveKey = try QlieV31Crypto.deriveArchiveKey(keyBlock)
        var archive = Data()
        var records: [(Data, UInt64, UInt32, UInt32)] = []
        for entry in entries {
            let offset = UInt64(archive.count)
            archive.append(entry.plain)
            let encName = try encryptName(entry.name, archiveKey: archiveKey)
            records.append((encName, offset, UInt32(entry.plain.count), UInt32(entry.plain.count)))
        }
        let tableOffset = UInt64(archive.count)
        for (encName, offset, compSize, origSize) in records {
            appendLE(&archive, UInt16(encName.count / 2))
            archive.append(encName)
            appendLE(&archive, offset)
            appendLE(&archive, compSize)
            appendLE(&archive, origSize)
            appendLE(&archive, UInt32(0))
            appendLE(&archive, UInt32(0))
            appendLE(&archive, UInt32(0))
        }
        archive.append(keyBlock)
        archive.append(Data(repeating: 0, count: 0x41C - 256 - 28))
        var signature = Data("FilePackVer3.1".utf8)
        signature.append(Data(repeating: 0, count: 16 - signature.count))
        archive.append(signature)
        appendLE(&archive, UInt32(entries.count))
        appendLE(&archive, tableOffset)
        return archive
    }

    private func writeGame(in root: SafeDirectory,
                           configData: Data = Data("TestConfig=1\n".utf8),
                           packs: [[SyntheticEntry]]) throws -> (game: SafeDirectory, packed: SafeDirectory) {
        let fm = FileManager.default
        let gameDataURL = root.root.appendingPathComponent("GameData", isDirectory: true)
        let systemURL = gameDataURL.appendingPathComponent("System", isDirectory: true)
        try fm.createDirectory(at: systemURL, withIntermediateDirectories: true)
        try configData.write(to: systemURL.appendingPathComponent("config.txt"))
        for (index, entries) in packs.enumerated() {
            let archive = try buildV31Archive(entries: entries, seedByte: UInt8(11 + index))
            try archive.write(to: gameDataURL.appendingPathComponent("data\(index).pack"))
        }
        let game = try SafeDirectory(root.root)
        guard let packed = try QliePackSet.open(directory: game) else {
            throw ResourceError.rejected("test_pack_open_failed")
        }
        return (game, packed)
    }

    func testMultiPackPrecedenceAndLazyMedia() throws {
        let root = try fixture()
        let startupText = Data("@@@common/shared.s\n".utf8)
        let sharedV6 = Data("// shared v6\n".utf8)
        let sharedV8 = Data("// shared v8\n".utf8)
        let menuV7 = Data("// menu v7\n".utf8)
        let menuV9 = Data("// menu v9\n".utf8)
        let bgV1 = Data("PNG_OLD".utf8)
        let bgV4 = Data("PNG_NEW".utf8)
        let voiceData = Data("OGG_DATA".utf8)
        let motionData = Data("ABMP_DATA".utf8)

        let (game, packed) = try writeGame(in: root, packs: [
            [SyntheticEntry(name: "startup.s", plain: startupText)],
            [SyntheticEntry(name: "image\\bg.png", plain: bgV1)],
            [SyntheticEntry(name: "voice\\a.ogg", plain: voiceData)],
            [],
            [SyntheticEntry(name: "image\\bg.png", plain: bgV4)],
            [],
            [SyntheticEntry(name: "common\\shared.s", plain: sharedV6)],
            [
                SyntheticEntry(name: "script\\menu.s", plain: menuV7),
                SyntheticEntry(name: "script\\title.b", plain: motionData),
            ],
            [SyntheticEntry(name: "common\\shared.s", plain: sharedV8)],
            [SyntheticEntry(name: "script\\menu.s", plain: menuV9)],
        ])

        let runtime = try QlieRuntimeCatalog.build(game: game, assets: packed)
        XCTAssertEqual(runtime.title, .generic)
        XCTAssertEqual(runtime.eagerEntryCount, 5)
        XCTAssertEqual(runtime.lazyResourceCount, 3)

        // Only eager script/text/dat files enter catalog.entries.
        XCTAssertTrue(runtime.catalog.entries.allSatisfy {
            let lower = $0.logicalPath.lowercased()
            return lower.hasSuffix(".s") || lower.hasSuffix(".txt") || lower.hasSuffix(".dat")
        })

        // Highest-pack precedence for scripts.
        let shared = try runtime.catalog.resolve("common/shared.s")
        XCTAssertEqual(shared.sourceFile, "data8.pack/common/shared.s")
        XCTAssertEqual(shared.sourceSHA256, sharedV8.sha256Hex)

        let menu = try runtime.catalog.resolve("script/menu.s")
        XCTAssertEqual(menu.sourceFile, "data9.pack/script/menu.s")
        XCTAssertEqual(menu.sourceSHA256, menuV9.sha256Hex)

        // Resource index reports media existence and resolves via highest pack lazily.
        XCTAssertTrue(try runtime.catalog.resourceExists("image/bg.png", currentSourceFile: "data0.pack/startup.s"))
        XCTAssertTrue(try runtime.catalog.resourceExists("voice/a.ogg", currentSourceFile: "data0.pack/startup.s"))
        XCTAssertTrue(try runtime.catalog.resourceExists("script/title.b", currentSourceFile: "data0.pack/startup.s"))
        XCTAssertFalse(try runtime.catalog.resourceExists(
            "image/missing.png",
            currentSourceFile: "data0.pack/startup.s"
        ))

        var repository = try ScriptRepository(
            directory: packed,
            catalog: runtime.catalog,
            supplyResource: runtime.makeResourceSupplier(assets: packed)
        )
        let (bgRef, bgBytes) = try repository.readResource("image/bg.png")
        XCTAssertEqual(bgRef.sourceFile, "data4.pack/image/bg.png")
        XCTAssertEqual(bgRef.sourceSHA256, bgV4.sha256Hex)
        XCTAssertEqual(bgBytes, bgV4)

        let (voiceRef, voiceBytes) = try repository.readResource("voice/a.ogg")
        XCTAssertEqual(voiceRef.sourceFile, "data2.pack/voice/a.ogg")
        XCTAssertEqual(voiceBytes, voiceData)

        let (_, loadedShared) = try repository.readResource("common/shared.s")
        XCTAssertEqual(loadedShared, sharedV8)

        // Second load hits suppliedResources cache and returns identical bytes.
        let (cachedRef, cachedBytes) = try repository.readResource("image/bg.png")
        XCTAssertEqual(cachedRef, bgRef)
        XCTAssertEqual(cachedBytes, bgV4)
    }

    func testRepositoryLoadsAndExpandsIncludeFromRuntimeCatalog() throws {
        let root = try fixture()
        let startup = Data("// root\n@@@sub/child.s\n".utf8)
        let child = Data("// child\n@@Child\n\\ret\n".utf8)
        let (game, packed) = try writeGame(in: root, packs: [
            [SyntheticEntry(name: "startup.s", plain: startup)],
            [SyntheticEntry(name: "sub\\child.s", plain: child)],
        ])

        let runtime = try QlieRuntimeCatalog.build(game: game, assets: packed)
        var repository = try ScriptRepository(
            directory: packed,
            catalog: runtime.catalog,
            supplyResource: runtime.makeResourceSupplier(assets: packed)
        )
        let program = try repository.load("startup.s")
        XCTAssertEqual(program.document.source.relativePath, "data0.pack/startup.s")
        XCTAssertTrue(program.sources.keys.contains(Data("data1.pack/sub/child.s".utf8)))
    }

    func testTitle05MainStoryPrecedenceJapaneseVsSimplifiedChinese() throws {
        let entries = [
            QliePackSet.PackEntry(
                packIndex: 6,
                packName: "data6.pack",
                logicalPath: "scenario/本編/k01_01.s",
                sourceFile: "data6.pack/scenario/本編/k01_01.s"
            ),
            QliePackSet.PackEntry(
                packIndex: 8,
                packName: "data8.pack",
                logicalPath: "scenario/本編/k01_01.s",
                sourceFile: "data8.pack/scenario/本編/k01_01.s"
            ),
            QliePackSet.PackEntry(
                packIndex: 9,
                packName: "data9.pack",
                logicalPath: "scenario/本編/k01_01.s",
                sourceFile: "data9.pack/scenario/本編/k01_01.s"
            ),
        ]
        let jp = QlieRuntimeCatalog.selectWinningSource(entries: entries, title: .title05, simplifiedChinese: false)
        XCTAssertEqual(jp.packIndex, 8)
        XCTAssertEqual(jp.sourceFile, "data8.pack/scenario/本編/k01_01.s")

        let sc = QlieRuntimeCatalog.selectWinningSource(entries: entries, title: .title05, simplifiedChinese: true)
        XCTAssertEqual(sc.packIndex, 9)
        XCTAssertEqual(sc.sourceFile, "data9.pack/scenario/本編/k01_01.s")

        // Non-story conflicts on Title 05 still prefer highest pack (data9.pack).
        let uiEntries = [
            QliePackSet.PackEntry(
                packIndex: 7,
                packName: "data7.pack",
                logicalPath: "script/config/main.s",
                sourceFile: "data7.pack/script/config/main.s"
            ),
            QliePackSet.PackEntry(
                packIndex: 9,
                packName: "data9.pack",
                logicalPath: "script/config/main.s",
                sourceFile: "data9.pack/script/config/main.s"
            ),
        ]
        let uiWinner = QlieRuntimeCatalog.selectWinningSource(
            entries: uiEntries,
            title: .title05,
            simplifiedChinese: false
        )
        XCTAssertEqual(uiWinner.packIndex, 9)

        // Title detection checks both config.txt and startup.s SHA-256.
        XCTAssertEqual(
            QlieTitleIdentity.detect(
                configSHA256: QlieTitleIdentity.title01ConfigSHA256,
                startupSHA256: QlieTitleIdentity.title01StartupSHA256
            ),
            .title01
        )
        XCTAssertEqual(
            QlieTitleIdentity.detect(
                configSHA256: QlieTitleIdentity.title02ConfigSHA256,
                startupSHA256: QlieTitleIdentity.title02StartupSHA256
            ),
            .title02
        )
        XCTAssertEqual(
            QlieTitleIdentity.detect(
                configSHA256: QlieTitleIdentity.title05ConfigSHA256,
                startupSHA256: QlieTitleIdentity.title05StartupSHA256
            ),
            .title05
        )
        XCTAssertEqual(
            QlieTitleIdentity.detect(
                configSHA256: QlieTitleIdentity.title05ConfigSHA256,
                startupSHA256: QlieTitleIdentity.title01StartupSHA256
            ),
            .generic
        )
    }

    func testBuildAndSupplierErrorCases() throws {
        let root = try fixture()
        let plainDir = try SafeDirectory(root.root)
        XCTAssertThrowsError(try QlieRuntimeCatalog.build(game: plainDir, assets: plainDir)) { error in
            XCTAssertEqual(String(describing: error), "qlie_pack_set_required")
        }

        // Missing config.txt
        let noConfigRoot = try fixture()
        let noConfigGameData = noConfigRoot.root.appendingPathComponent("GameData", isDirectory: true)
        try FileManager.default.createDirectory(at: noConfigGameData, withIntermediateDirectories: true)
        let startupData = Data("// ok\n".utf8)
        let archive = try buildV31Archive(entries: [SyntheticEntry(name: "startup.s", plain: startupData)])
        try archive.write(to: noConfigGameData.appendingPathComponent("data0.pack"))
        let noConfigGame = try SafeDirectory(noConfigRoot.root)
        guard let noConfigPacked = try QliePackSet.open(directory: noConfigGame) else {
            return XCTFail("expected pack-backed directory")
        }
        XCTAssertThrowsError(try QlieRuntimeCatalog.build(game: noConfigGame, assets: noConfigPacked))

        // Missing data0.pack/startup.s
        let noStartupRoot = try fixture()
        let (noStartupGame, noStartupPacked) = try writeGame(in: noStartupRoot, packs: [
            [SyntheticEntry(name: "other.s", plain: Data("// other\n".utf8))],
        ])
        XCTAssertThrowsError(try QlieRuntimeCatalog.build(game: noStartupGame, assets: noStartupPacked)) { error in
            XCTAssertEqual(String(describing: error), "player_startup_reference_required")
        }

        // Unknown lazy resource via supplier
        let validRoot = try fixture()
        let (validGame, validPacked) = try writeGame(in: validRoot, packs: [
            [SyntheticEntry(name: "startup.s", plain: startupData)],
        ])
        let runtime = try QlieRuntimeCatalog.build(game: validGame, assets: validPacked)
        let supplier = runtime.makeResourceSupplier(assets: validPacked)
        XCTAssertThrowsError(try supplier("image/does_not_exist.png")) { error in
            XCTAssertTrue(String(describing: error).hasPrefix("player_resource_not_in_pack_index:"))
        }
    }

    func testSeriesIdentificationRequiresTheMatchingPair() {
        let profiles: [(QlieTitleIdentity, String, String)] = [
            (.title01, QlieTitleIdentity.title01ConfigSHA256, QlieTitleIdentity.title01StartupSHA256),
            (.title02, QlieTitleIdentity.title02ConfigSHA256, QlieTitleIdentity.title02StartupSHA256),
            (.title03, QlieTitleIdentity.title03ConfigSHA256, QlieTitleIdentity.title02StartupSHA256),
            (.title04, QlieTitleIdentity.title04ConfigSHA256, QlieTitleIdentity.title05StartupSHA256),
            (.title05, QlieTitleIdentity.title05ConfigSHA256, QlieTitleIdentity.title05StartupSHA256)
        ]
        for (expected, config, script) in profiles {
            XCTAssertEqual(QlieTitleIdentity.detect(configSHA256: config, startupSHA256: script), expected)
            XCTAssertEqual(QlieTitleIdentity.detect(configSHA256: config, startupSHA256: "unrelated"), .generic)
            XCTAssertEqual(QlieTitleIdentity.detect(configSHA256: "unrelated", startupSHA256: script), .generic)
        }
    }

    func testFolderScanRejectsNamesAloneAndIgnoresChildSymlinks() throws {
        let root = try fixture()
        let named = try root.ensureSubdirectory("美少女万華鏡４")
        _ = try named.ensureSubdirectory("GameData")
        _ = try root.ensureSubdirectory("Other")
        try FileManager.default.createSymbolicLink(at: root.root.appendingPathComponent("Alias"),
                                                   withDestinationURL: named.root)
        var scan = SeriesFolderScan()
        try scan.add(root)
        try scan.add(named)
        XCTAssertTrue(scan.installations.isEmpty)
        XCTAssertEqual(scan.unmatched.map(\.path), [named.root.path])
    }

    func testFirstTitlePatchIsOptionalAndRequiresExactIdentity() throws {
        let game = try fixture()
        let folder = try game.ensureSubdirectory("GameData")
        XCTAssertFalse(try FirstChinesePatch.isInstalled(in: game))
        let patch = folder.root.appendingPathComponent("data8.pack")
        try Data([0, 1, 2]).write(to: patch)
        XCTAssertFalse(try FirstChinesePatch.isInstalled(in: game))
        try Data(repeating: 0, count: 15_604_052).write(to: patch)
        XCTAssertFalse(try FirstChinesePatch.isInstalled(in: game))
    }

    func testTitle01PrefersOriginalPacksOverData8Patch() {
        let baseEntry = QliePackSet.PackEntry(
            packIndex: 7,
            packName: "data7.pack",
            logicalPath: "script/config/page_config.s",
            sourceFile: "data7.pack/script/config/page_config.s"
        )
        let patchEntry = QliePackSet.PackEntry(
            packIndex: 8,
            packName: "data8.pack",
            logicalPath: "script/config/page_config.s",
            sourceFile: "data8.pack/script/config/page_config.s"
        )
        let onlyPatchEntry = QliePackSet.PackEntry(
            packIndex: 8,
            packName: "data8.pack",
            logicalPath: "image/nop01.png",
            sourceFile: "data8.pack/image/nop01.png"
        )

        let jpWinner = QlieRuntimeCatalog.selectWinningSource(
            entries: [baseEntry, patchEntry],
            title: .title01,
            simplifiedChinese: false
        )
        XCTAssertEqual(jpWinner.sourceFile, baseEntry.sourceFile)

        let scWinner = QlieRuntimeCatalog.selectWinningSource(
            entries: [baseEntry, patchEntry],
            title: .title01,
            simplifiedChinese: true
        )
        XCTAssertEqual(scWinner.sourceFile, baseEntry.sourceFile)

        let patchOnlyWinner = QlieRuntimeCatalog.selectWinningSource(
            entries: [onlyPatchEntry],
            title: .title01,
            simplifiedChinese: false
        )
        XCTAssertEqual(patchOnlyWinner.sourceFile, onlyPatchEntry.sourceFile)
    }

    func testLooseGameDataMovieAndMojibakeRecovery() throws {
        let root = try fixture()
        let (game, packed) = try writeGame(in: root, packs: [
            [SyntheticEntry(name: "startup.s", plain: Data("// ok\n".utf8))],
        ])
        let movieDir = root.root.appendingPathComponent("GameData/Movie", isDirectory: true)
        try FileManager.default.createDirectory(at: movieDir, withIntermediateDirectories: true)
        let payload = Data("synthetic-ogv-bytes".utf8)
        try payload.write(to: movieDir.appendingPathComponent("儘僑.ogv"))

        let runtime = try QlieRuntimeCatalog.build(game: game, assets: packed)
        XCTAssertTrue(try runtime.catalog.isIndexed("Movie/儘僑.ogv"))
        XCTAssertTrue(try runtime.catalog.isIndexed("movie/ロゴ.ogv"))
        XCTAssertTrue(try runtime.catalog.isIndexed("ロゴ.ogv"))
        let supplier = runtime.makeResourceSupplier(assets: packed)
        let resolved = try supplier("movie/ロゴ.ogv")
        XCTAssertEqual(resolved.sourceFile, "Movie/儘僑.ogv")
        XCTAssertEqual(resolved.sourceSHA256, payload.sha256Hex)
        let bareResolved = try supplier("ロゴ.ogv")
        XCTAssertEqual(bareResolved.sourceFile, "Movie/儘僑.ogv")
        XCTAssertEqual(bareResolved.sourceSHA256, payload.sha256Hex)
    }
}
#endif
