#if os(macOS)
import Foundation
import XCTest
@testable import MangekyouCore

final class QliePackArchiveTests: XCTestCase {
    private struct SyntheticEntry {
        let name: String
        let plain: Data
        let compressed: Bool
        let encryptionMethod: UInt32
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

    private func encryptMethod1(_ plain: Data, originalName: String, archiveKey: UInt32) -> Data {
        guard plain.count >= 8 else { return plain }
        var output = plain
        var hash: UInt32 = 0x85F532
        var seed: UInt32 = 0x33F641
        for (index, unit) in originalName.utf16.enumerated() {
            hash = hash &+ (UInt32(unit) << (index & 7))
            seed ^= hash
        }
        let length = UInt32(truncatingIfNeeded: plain.count)
        let mixed = 7 &* (length & 0xFF_FFFF) &+ length &+ hash &+ (hash ^ length ^ 0x8F32DC)
        seed = seed &+ (archiveKey ^ mixed)
        seed = 9 &* (seed & 0xFF_FFFF)
        let table = QlieV31Crypto.generateTable(count: 0x20, seed: seed, key: 0x8DF2_1431)
        var k = Int(2 * (table[0xD] & 0xF))
        var state = UInt64(table[6]) | (UInt64(table[7]) << 32)
        output.withUnsafeMutableBytes { raw in
            for index in 0..<(plain.count / 8) {
                let offset = index * 8
                let entry = UInt64(table[k]) | (UInt64(table[k + 1]) << 32)
                state = QlieV31Crypto.paddd(state ^ entry, entry)
                let plainWord = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                QlieV31Crypto.storeLE64(raw, offset, plainWord ^ state)
                state = QlieV31Crypto.paddb(state, plainWord) ^ plainWord
                state = QlieV31Crypto.paddw(QlieV31Crypto.pslld(state, 1), plainWord)
                k = (k + 2) & 0x1F
            }
        }
        return output
    }

    private func encryptMethod2(_ plain: Data, originalName: String, archiveKey: UInt32,
                                keyData64: [UInt64]) -> Data {
        guard plain.count >= 8 else { return plain }
        var output = plain
        var hash: UInt32 = 0x86F7E2
        var seed: UInt32 = 0x4437F1
        for (index, unit) in originalName.utf16.enumerated() {
            hash = hash &+ (UInt32(unit) << (index & 7))
            seed ^= hash
        }
        let length = UInt32(truncatingIfNeeded: plain.count)
        let mixed = 13 &* (length & 0xFF_FFFF) &+ length &+ hash &+ (hash ^ length ^ 0x56E213)
        seed = seed &+ (archiveKey ^ mixed)
        seed = 13 &* (seed & 0xFF_FFFF)
        let table = QlieV31Crypto.generateTable(count: 0x20, seed: seed, key: 0x8A77_F473)
        var k = Int((8 * (table[8] & 0xD)) & 0x7F)
        var state = UInt64(table[6]) | (UInt64(table[7]) << 32)
        output.withUnsafeMutableBytes { raw in
            for index in 0..<(plain.count / 8) {
                let offset = index * 8
                let tableIndex = 2 * (k & 0xF)
                let tableValue = UInt64(table[tableIndex]) | (UInt64(table[tableIndex + 1]) << 32)
                let entry = tableValue ^ keyData64[k]
                state = QlieV31Crypto.paddd(state ^ entry, entry)
                let plainWord = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                QlieV31Crypto.storeLE64(raw, offset, plainWord ^ state)
                state = QlieV31Crypto.paddb(state, plainWord) ^ plainWord
                state = QlieV31Crypto.paddw(QlieV31Crypto.pslld(state, 1), plainWord)
                k = (k + 1) & 0x7F
            }
        }
        return output
    }

    private func buildArchive(entries: [SyntheticEntry], seedByte: UInt8 = 17,
                              keyFileData: Data? = nil, forceBadOffset: Bool = false) throws -> Data {
        let keyBlock = Data((0..<256).map { UInt8(($0 &* 37 &+ Int(seedByte)) & 0xFF) })
        let archiveKey = try QlieV31Crypto.deriveArchiveKey(keyBlock)
        let keyData64 = QlieV31Crypto.generateKeyData(keyFile: keyFileData)

        var archive = Data()
        var records: [(Data, UInt64, UInt32, UInt32, UInt32, UInt32)] = []
        for entry in entries {
            let storedPlain = entry.compressed ? try SaveBPE.encodeLiterals(entry.plain) : entry.plain
            let payload: Data
            switch entry.encryptionMethod {
            case 0: payload = storedPlain
            case 1: payload = encryptMethod1(storedPlain, originalName: entry.name, archiveKey: archiveKey)
            case 2:
                payload = encryptMethod2(storedPlain, originalName: entry.name,
                                         archiveKey: archiveKey, keyData64: keyData64)
            default: throw ResourceError.rejected("test_encryption")
            }
            let offset = UInt64(archive.count)
            archive.append(payload)
            let encName = try encryptName(entry.name, archiveKey: archiveKey)
            records.append((encName, forceBadOffset ? offset + 999999 : offset,
                            UInt32(payload.count), UInt32(entry.plain.count),
                            entry.compressed ? 1 : 0, entry.encryptionMethod))
        }

        let tableOffset = UInt64(archive.count)
        for (encName, offset, compSize, origSize, compFlag, encMethod) in records {
            appendLE(&archive, UInt16(encName.count / 2))
            archive.append(encName)
            appendLE(&archive, offset)
            appendLE(&archive, compSize)
            appendLE(&archive, origSize)
            appendLE(&archive, compFlag)
            appendLE(&archive, encMethod)
            appendLE(&archive, UInt32(0))
        }
        // Key block sits at size - 0x41C; footer sits at size - 28 (256 + 768 + 28 = 0x41C).
        archive.append(keyBlock)
        archive.append(Data(repeating: 0, count: 0x41C - 256 - 28))
        var signature = Data("FilePackVer3.1".utf8)
        signature.append(Data(repeating: 0, count: 16 - signature.count))
        archive.append(signature)
        appendLE(&archive, UInt32(entries.count))
        appendLE(&archive, tableOffset)
        return archive
    }

    func testRoundTripMethodsCompressionAndAlignments() throws {
        let dir = try fixture()
        let keyBytes = Data((0..<256).map { UInt8(($0 &* 13 &+ 5) & 0xFF) })
        let sizes = [0, 1, 7, 8, 9, 15, 16, 100]
        var entries: [SyntheticEntry] = [
            SyntheticEntry(name: "pack_keyfile_test.key", plain: keyBytes, compressed: false, encryptionMethod: 1),
            SyntheticEntry(name: "plain\\m1.bin", plain: Data((0..<15).map { UInt8($0) }),
                           compressed: false, encryptionMethod: 1),
            SyntheticEntry(name: "plain\\m1_16.bin", plain: Data((0..<16).map { UInt8($0 &* 3) }),
                           compressed: false, encryptionMethod: 1),
        ]
        for size in sizes {
            let payload = Data((0..<size).map { UInt8(($0 &* 7 &+ size) & 0xFF) })
            entries.append(SyntheticEntry(name: "m0\\s\(size).bin", plain: payload,
                                          compressed: false, encryptionMethod: 0))
            entries.append(SyntheticEntry(name: "画像\\テスト\\s\(size).png", plain: payload,
                                          compressed: false, encryptionMethod: 2))
            entries.append(SyntheticEntry(name: "script\\c\(size).s", plain: payload,
                                          compressed: true, encryptionMethod: 2))
        }
        let archiveData = try buildArchive(entries: entries, keyFileData: keyBytes)
        let url = dir.root.appendingPathComponent("data0.pack")
        try archiveData.write(to: url)

        let archive = try QliePackArchive(directory: dir, archiveName: "data0.pack")
        for entry in entries {
            let normalized = entry.name.replacingOccurrences(of: "\\", with: "/")
            XCTAssertTrue(archive.contains(normalized))
            let actual = try archive.readEntry(normalized, limit: 1024 * 1024)
            XCTAssertEqual(actual, entry.plain, "mismatch for \(normalized)")
        }

        // Verify limit rejection and ENOENT semantics
        XCTAssertThrowsError(try archive.readEntry("m0/s100.bin", limit: 99))
        XCTAssertThrowsError(try archive.readEntry("missing.bin", limit: 1024)) { error in
            if case ResourceError.system("open_component", ENOENT) = error { return }
            XCTFail("expected ENOENT, got \(error)")
        }

        // Verify SafeDirectory.readingQliePacks both read and anonymous-fd withFile
        let backed = dir.readingQliePacks(QliePackSet(archives: ["data0.pack": archive]))
        let target = "data0.pack/画像/テスト/s100.png"
        let expected = Data((0..<100).map { UInt8(($0 &* 7 &+ 100) & 0xFF) })
        XCTAssertEqual(try backed.read(target, limit: 1024), expected)
        let readViaFD = try backed.withFile(target) { fd, size -> Data in
            XCTAssertEqual(size, 100)
            XCTAssertEqual(lseek(fd, 0, SEEK_CUR), 0)
            return try SafeDirectory.read(fd: fd, offset: 0, count: Int(size))
        }
        XCTAssertEqual(readViaFD, expected)
    }

    func testRejectionCases() throws {
        let dir = try fixture()
        let keyBytes = Data((0..<256).map { UInt8($0) })

        // Corrupt footer
        let badFooterURL = dir.root.appendingPathComponent("bad.pack")
        try Data(repeating: 0xAA, count: 0x500).write(to: badFooterURL)
        XCTAssertThrowsError(try QliePackArchive(directory: dir, archiveName: "bad.pack"))

        // Truncated archive (< 0x41C)
        let shortURL = dir.root.appendingPathComponent("short.pack")
        try Data(repeating: 0, count: 64).write(to: shortURL)
        XCTAssertThrowsError(try QliePackArchive(directory: dir, archiveName: "short.pack"))

        // Out-of-bounds entry offset
        let oobData = try buildArchive(
            entries: [SyntheticEntry(name: "a.bin", plain: Data("hello world".utf8),
                                     compressed: false, encryptionMethod: 0)],
            forceBadOffset: true
        )
        try oobData.write(to: dir.root.appendingPathComponent("oob.pack"))
        XCTAssertThrowsError(try QliePackArchive(directory: dir, archiveName: "oob.pack"))

        // Path traversal entry name
        let traversalData = try buildArchive(
            entries: [SyntheticEntry(name: "..\\escape.bin", plain: Data("x".utf8),
                                     compressed: false, encryptionMethod: 0)]
        )
        try traversalData.write(to: dir.root.appendingPathComponent("traversal.pack"))
        XCTAssertThrowsError(try QliePackArchive(directory: dir, archiveName: "traversal.pack"))

        // Case-insensitive duplicate normalized entry
        let dupData = try buildArchive(
            entries: [
                SyntheticEntry(name: "sub\\File.bin", plain: Data("a".utf8), compressed: false, encryptionMethod: 0),
                SyntheticEntry(name: "sub/file.bin", plain: Data("b".utf8), compressed: false, encryptionMethod: 0),
            ]
        )
        try dupData.write(to: dir.root.appendingPathComponent("dup.pack"))
        XCTAssertThrowsError(try QliePackArchive(directory: dir, archiveName: "dup.pack"))

        // Symlinked pack refused
        let validData = try buildArchive(
            entries: [
                SyntheticEntry(name: "pack_keyfile.key", plain: keyBytes, compressed: false, encryptionMethod: 1),
                SyntheticEntry(name: "ok.bin", plain: Data("abcdefgh1234".utf8),
                               compressed: false, encryptionMethod: 2),
            ],
            keyFileData: keyBytes
        )
        try validData.write(to: dir.root.appendingPathComponent("valid.pack"))
        let linkPath = dir.root.appendingPathComponent("link.pack").path
        try FileManager.default.createSymbolicLink(atPath: linkPath, withDestinationPath: "valid.pack")
        XCTAssertThrowsError(try QliePackArchive(directory: dir, archiveName: "link.pack"))

        // File size change after open rejected
        let opened = try QliePackArchive(directory: dir, archiveName: "valid.pack")
        var mutated = validData
        mutated.append(Data([0]))
        try mutated.write(to: dir.root.appendingPathComponent("valid.pack"), options: .atomic)
        XCTAssertThrowsError(try opened.readEntry("ok.bin", limit: 1024))
    }

    func testV31PackSetOpenFromRootGameDataAndUnpackedReturnsNil() throws {
        let root = try fixture()
        let gameData = try root.ensureSubdirectory("GameData")
        let keyBytes = Data((0..<256).map { UInt8(($0 &* 19 &+ 3) & 0xFF) })
        let startup = Data("startup script payload".utf8)
        for index in 0...9 {
            var items = [
                SyntheticEntry(name: "pack_keyfile.key", plain: keyBytes, compressed: false, encryptionMethod: 1),
            ]
            if index == 0 {
                items.append(SyntheticEntry(name: "startup.s", plain: startup,
                                            compressed: false, encryptionMethod: 2))
            }
            items.append(SyntheticEntry(name: "res\\item\(index).bin", plain: Data("item-\(index)".utf8),
                                        compressed: false, encryptionMethod: 2))
            let data = try buildArchive(entries: items, seedByte: UInt8(index + 1), keyFileData: keyBytes)
            try data.write(to: gameData.root.appendingPathComponent("data\(index).pack"))
        }

        for target in [root, gameData] {
            let backed = try XCTUnwrap(QliePackSet.open(directory: target))
            XCTAssertTrue(backed.isPackBacked)
            XCTAssertEqual(backed.root.path, gameData.root.path)
            XCTAssertEqual(try backed.read("data0.pack/startup.s", limit: 1024), startup)
            XCTAssertEqual(try backed.read("data9.pack/res/item9.bin", limit: 1024), Data("item-9".utf8))
            XCTAssertTrue(try backed.containsPackEntry("data0.pack/startup.s"))
            XCTAssertFalse(try backed.containsPackEntry("data0.pack/missing.s"))
        }

        // Unpacked directories with data*.pack subdirectories must return nil.
        let unpacked = try fixture()
        _ = try unpacked.ensureSubdirectory("data0.pack")
        XCTAssertNil(try QliePackSet.open(directory: unpacked))
    }

    // MARK: - FilePackVer3.0 & PE TFORM1/TPF0 Key Tests

    private func encryptV30Name(_ rawBytes: Data, seed: UInt32) -> Data {
        QlieV30Crypto.decryptNameBytes(rawBytes, seed: seed)
    }

    private func encryptV30Basic(_ plain: Data, seed: UInt32) -> Data {
        guard plain.count >= 8 else { return plain }
        var output = plain
        var hash: UInt64 = 0xA73C_5F9D_A73C_5F9D
        let seedWord = UInt64((UInt32(truncatingIfNeeded: plain.count) &+ seed) ^ 0xFEC9_753E)
        var xor = seedWord | (seedWord << 32)
        output.withUnsafeMutableBytes { raw in
            for i in 0..<(plain.count / 8) {
                let offset = i * 8
                hash = QlieV31Crypto.paddd(hash, 0xCE24_F523_CE24_F523) ^ xor
                let plainWord = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                QlieV31Crypto.storeLE64(raw, offset, plainWord ^ hash)
                xor = plainWord
            }
        }
        return output
    }

    private func encryptV30External(_ plain: Data, seed: UInt32, rawName: Data,
                                    keyFile: Data?, gameKey: Data?) -> Data {
        guard plain.count >= 8 else { return plain }
        var output = plain
        var hash: UInt32 = 0x85F532
        var mtSeed: UInt32 = 0x33F641
        for (i, byte) in rawName.enumerated() {
            hash = hash &+ UInt32(i & 0xFF) &* UInt32(byte)
            mtSeed ^= hash
        }
        let length = UInt32(truncatingIfNeeded: plain.count)
        let mixed = 7 &* (length & 0xFF_FFFF) &+ length &+ hash &+ (hash ^ length ^ 0x8F32DC)
        mtSeed = mtSeed &+ (seed ^ mixed)
        mtSeed = 9 &* (mtSeed & 0xFF_FFFF)
        if let gameKey, !gameKey.isEmpty {
            mtSeed ^= 0x453A
        }
        var mt = QlieMersenneTwister(seed: mtSeed)
        if let keyFile, !keyFile.isEmpty { mt.xorState(keyFile) }
        if let gameKey, !gameKey.isEmpty { mt.xorState(gameKey) }
        let table = (0..<16).map { _ in mt.rand64() }
        for _ in 0..<9 { _ = mt.rand() }
        var hash64 = mt.rand64()
        var tableIndex = Int(mt.rand() & 0xF)
        output.withUnsafeMutableBytes { raw in
            for i in 0..<(plain.count / 8) {
                let offset = i * 8
                let entry = table[tableIndex]
                hash64 = QlieV31Crypto.paddd(hash64 ^ entry, entry)
                let plainWord = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                QlieV31Crypto.storeLE64(raw, offset, plainWord ^ hash64)
                hash64 = QlieV31Crypto.paddb(hash64, plainWord) ^ plainWord
                hash64 = QlieV31Crypto.paddw(QlieV31Crypto.pslld(hash64, 1), plainWord)
                tableIndex = (tableIndex + 1) & 0xF
            }
        }
        return output
    }

    private func buildV30Archive(entries: [SyntheticEntry], hashVersion: String = "HashVer1.4",
                                 seedByte: UInt8 = 9, keyFile: Data? = nil, gameKey: Data? = nil,
                                 truncateHash: Bool = false) throws -> Data {
        let cp932 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(0x0420))
        let hashBlock = Data((0..<256).map { UInt8(($0 &* 29 &+ Int(seedByte)) & 0xFF) })
        let seed = try QlieV30Crypto.deriveSeed(hashBlock)
        var archive = Data()
        var records: [(Data, UInt64, UInt32, UInt32, UInt32, UInt32)] = []
        for entry in entries {
            guard let rawName = entry.name.data(using: cp932) else {
                throw ResourceError.rejected("test_cp932")
            }
            let storedPlain = entry.compressed ? try SaveBPE.encodeLiterals(entry.plain) : entry.plain
            let payload: Data
            if entry.encryptionMethod == 0 {
                payload = storedPlain
            } else if keyFile != nil || gameKey != nil {
                payload = encryptV30External(storedPlain, seed: seed, rawName: rawName,
                                             keyFile: keyFile, gameKey: gameKey)
            } else {
                payload = encryptV30Basic(storedPlain, seed: seed)
            }
            let offset = UInt64(archive.count)
            archive.append(payload)
            records.append((encryptV30Name(rawName, seed: seed), offset, UInt32(payload.count),
                            UInt32(entry.plain.count), entry.compressed ? 1 : 0, entry.encryptionMethod))
        }
        let tableOffset = UInt64(archive.count)
        for (encName, offset, compSize, origSize, compFlag, encMethod) in records {
            appendLE(&archive, UInt16(encName.count))
            archive.append(encName)
            appendLE(&archive, offset)
            appendLE(&archive, compSize)
            appendLE(&archive, origSize)
            appendLE(&archive, compFlag)
            appendLE(&archive, encMethod)
            appendLE(&archive, UInt32(0))
        }
        var header = Data(hashVersion.utf8)
        header.append(Data(repeating: 0, count: 16 - header.count))
        archive.append(header)
        archive.append(Data(repeating: 0, count: 12))
        let hashSize: UInt32 = 16
        appendLE(&archive, hashSize)
        let trailerSize = QlieV30Crypto.hashTrailerSizes[hashVersion] ?? 0
        archive.append(Data(repeating: 0, count: Int(hashSize) + trailerSize))
        if !truncateHash {
            archive.append(hashBlock)
        }
        var signature = Data("FilePackVer3.0".utf8)
        signature.append(Data(repeating: 0, count: 16 - signature.count))
        archive.append(signature)
        appendLE(&archive, UInt32(entries.count))
        appendLE(&archive, tableOffset)
        return archive
    }

    private func buildSyntheticPE(withKey key: Data?) -> Data {
        func writeU16(_ buf: inout Data, _ offset: Int, _ value: UInt16) {
            let v = value.littleEndian
            buf[offset] = UInt8(truncatingIfNeeded: v)
            buf[offset + 1] = UInt8(truncatingIfNeeded: v >> 8)
        }
        func writeU32(_ buf: inout Data, _ offset: Int, _ value: UInt32) {
            let v = value.littleEndian
            for i in 0..<4 { buf[offset + i] = UInt8(truncatingIfNeeded: v >> (i * 8)) }
        }
        var pe = Data(repeating: 0, count: 0x1000)
        pe[0] = 0x4D; pe[1] = 0x5A // MZ
        writeU32(&pe, 0x3C, 0x80)
        pe[0x80] = 0x50; pe[0x81] = 0x45 // PE\0\0
        let coff = 0x84
        writeU16(&pe, coff + 2, 1) // 1 section
        writeU16(&pe, coff + 16, 0xE0) // PE32 optional header size
        let opt = coff + 20
        writeU16(&pe, opt, 0x10B) // PE32
        writeU32(&pe, opt + 60, 0x200) // SizeOfHeaders
        writeU32(&pe, opt + 92, 16) // NumberOfRvaAndSizes
        // Resource directory entry (index 2 => offset +96 + 16 = +112)
        writeU32(&pe, opt + 112, 0x1000) // RVA
        writeU32(&pe, opt + 116, 0x600) // Size
        // Section header (.rsrc)
        let sec = opt + 0xE0
        writeU32(&pe, sec + 8, 0x600) // VirtualSize
        writeU32(&pe, sec + 12, 0x1000) // VirtualAddress
        writeU32(&pe, sec + 16, 0x600) // RawSize
        writeU32(&pe, sec + 20, 0x200) // RawPointer
        if let key {
            var tpf = Data("TPF0".utf8)
            func pushStr(_ s: String) {
                let raw = Data(s.utf8)
                tpf.append(UInt8(raw.count))
                tpf.append(raw)
            }
            pushStr("TForm1"); pushStr("Form1")
            // Include an unrelated property to exercise TPF0 skipping
            pushStr("Width"); tpf.append(3); appendLE(&tpf, UInt16(640))
            tpf.append(0) // end Form1 props
            // Child node IconKeyImage
            pushStr("TImage"); pushStr("IconKeyImage")
            pushStr("Picture.Data"); tpf.append(10)
            var icon = Data([0x05, 0x54, 0x49, 0x63, 0x6F, 0x6E]) // \x05TIcon
            icon.append(key)
            appendLE(&tpf, UInt32(icon.count))
            tpf.append(icon)
            tpf.append(0) // end IconKeyImage props
            tpf.append(0) // end IconKeyImage children
            tpf.append(0) // end Form1 children
            tpf.append(0) // root terminator

            let rBase = 0x200
            // Root dir (rel 0): 1 id entry -> RC_DATA (10) -> dir at rel 0x18
            writeU16(&pe, rBase + 14, 1)
            writeU32(&pe, rBase + 16, 10)
            writeU32(&pe, rBase + 20, 0x8000_0018)
            // Level 2 dir (rel 0x18): 1 named entry -> "TFORM1" at rel 0x60 -> dir at rel 0x30
            writeU16(&pe, rBase + 0x18 + 12, 1)
            writeU32(&pe, rBase + 0x18 + 16, 0x8000_0060)
            writeU32(&pe, rBase + 0x18 + 20, 0x8000_0030)
            // Level 3 dir (rel 0x30): 1 id entry (lang 0) -> data entry at rel 0x48
            writeU16(&pe, rBase + 0x30 + 14, 1)
            writeU32(&pe, rBase + 0x30 + 16, 0)
            writeU32(&pe, rBase + 0x30 + 20, 0x48)
            // Data entry (rel 0x48) -> payload at rel 0x80 (RVA 0x1080)
            writeU32(&pe, rBase + 0x48, 0x1080)
            writeU32(&pe, rBase + 0x4C, UInt32(tpf.count))
            // UTF-16LE name "TFORM1" at rel 0x60
            let nameUTF16 = Data("TFORM1".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
            writeU16(&pe, rBase + 0x60, 6)
            pe.replaceSubrange((rBase + 0x62)..<(rBase + 0x62 + nameUTF16.count), with: nameUTF16)
            // Payload at rel 0x80
            pe.replaceSubrange((rBase + 0x80)..<(rBase + 0x80 + tpf.count), with: tpf)
        }
        return pe
    }

    func testExecutableKeyExtractionAndSiblingFallback() throws {
        let dir = try fixture()
        let key = Data((0..<256).map { UInt8(($0 &* 43 &+ 7) & 0xFF) })
        try buildSyntheticPE(withKey: nil).write(to: dir.root.appendingPathComponent("a_main.exe"))
        try buildSyntheticPE(withKey: key).write(to: dir.root.appendingPathComponent("b_helper.exe"))

        XCTAssertThrowsError(try QlieExecutableKey.extract(from: buildSyntheticPE(withKey: nil)))
        XCTAssertEqual(try QlieExecutableKey.extract(from: buildSyntheticPE(withKey: key)), key)
        XCTAssertEqual(try QlieExecutableKey.find(in: dir, preferredExecutable: "a_main.exe"), key)
        XCTAssertThrowsError(try QlieExecutableKey.extract(from: Data("not a pe".utf8)))
    }

    func testV30RoundTripHashVersionsCP932TildeAndBasic() throws {
        let dir = try fixture()
        let keyFile = Data((0..<512).map { UInt8(($0 &* 17 &+ 11) & 0xFF) })
        let gameKey = Data((0..<256).map { UInt8(($0 &* 31 &+ 1) & 0xFF) })
        let sizes = [0, 1, 7, 8, 9, 15, 16, 100]
        var entries: [SyntheticEntry] = [
            SyntheticEntry(name: "face\\アリス_ふ～ん01.png",
                           plain: Data((0..<64).map { UInt8($0 &* 3) }),
                           compressed: false, encryptionMethod: 4),
        ]
        for size in sizes {
            let payload = Data((0..<size).map { UInt8(($0 &* 5 &+ size) & 0xFF) })
            entries.append(SyntheticEntry(name: "raw\\r\(size).bin", plain: payload,
                                          compressed: false, encryptionMethod: 0))
            entries.append(SyntheticEntry(name: "ext\\e\(size).bin", plain: payload,
                                          compressed: false, encryptionMethod: 4))
            entries.append(SyntheticEntry(name: "scr\\c\(size).s", plain: payload,
                                          compressed: true, encryptionMethod: 4))
        }
        for hashVer in ["HashVer1.4", "HashVer1.3"] {
            let name = "v30_\(hashVer).pack"
            let data = try buildV30Archive(entries: entries, hashVersion: hashVer,
                                           keyFile: keyFile, gameKey: gameKey)
            try data.write(to: dir.root.appendingPathComponent(name))
            let archive = try QliePackArchive(directory: dir, archiveName: name,
                                              gameKey: gameKey, keyFile: keyFile)
            for entry in entries {
                let normalized = entry.name.replacingOccurrences(of: "\\", with: "/")
                XCTAssertEqual(try archive.readEntry(normalized, limit: 1024 * 1024), entry.plain,
                               "mismatch for \(hashVer)/\(normalized)")
            }
            XCTAssertTrue(archive.contains("face/アリス_ふ～ん01.png"))
        }

        // Basic V3.0 (no key.fkey / gameKey)
        let basicEntries = [
            SyntheticEntry(name: "basic.bin", plain: Data("basic v30 payload 12345".utf8),
                           compressed: false, encryptionMethod: 1),
        ]
        let basicData = try buildV30Archive(entries: basicEntries, hashVersion: "HashVer1.4")
        try basicData.write(to: dir.root.appendingPathComponent("basic.pack"))
        let basicArc = try QliePackArchive(directory: dir, archiveName: "basic.pack")
        XCTAssertEqual(try basicArc.readEntry("basic.bin", limit: 1024), basicEntries[0].plain)
    }

    func testV30PackSetOpenAndRejections() throws {
        let root = try fixture()
        let gameData = try root.ensureSubdirectory("GameData")
        let dll = try root.ensureSubdirectory("DLL")
        let keyFile = Data((0..<512).map { UInt8(($0 &* 23 &+ 9) & 0xFF) })
        let gameKey = Data((0..<256).map { UInt8(($0 &* 41 &+ 5) & 0xFF) })
        try keyFile.write(to: dll.root.appendingPathComponent("key.fkey"))
        try buildSyntheticPE(withKey: nil).write(to: root.root.appendingPathComponent("main.exe"))
        try buildSyntheticPE(withKey: gameKey).write(to: root.root.appendingPathComponent("helper.exe"))
        for index in 0..<9 {
            let entry = SyntheticEntry(name: "pkg\\item\(index).dat",
                                       plain: Data("v30-entry-\(index)-payload".utf8),
                                       compressed: index.isMultiple(of: 2),
                                       encryptionMethod: 4)
            let data = try buildV30Archive(entries: [entry], seedByte: UInt8(index + 3),
                                           keyFile: keyFile, gameKey: gameKey)
            try data.write(to: gameData.root.appendingPathComponent("data\(index).pack"))
        }
        let backed = try XCTUnwrap(QliePackSet.open(gameRoot: root, preferredExecutable: "main.exe"))
        XCTAssertTrue(backed.isPackBacked)
        let backedFromGameData = try XCTUnwrap(QliePackSet.open(directory: gameData))
        XCTAssertTrue(backedFromGameData.isPackBacked)
        let backedWithKeyRoot = try XCTUnwrap(QliePackSet.open(directory: gameData, keyRoot: root))
        XCTAssertTrue(backedWithKeyRoot.isPackBacked)
        for index in 0..<9 {
            let expected = Data("v30-entry-\(index)-payload".utf8)
            XCTAssertEqual(try backed.read("data\(index).pack/pkg/item\(index).dat", limit: 1024), expected)
            XCTAssertEqual(try backedFromGameData.read("data\(index).pack/pkg/item\(index).dat", limit: 1024), expected)
            XCTAssertEqual(try backedWithKeyRoot.read("data\(index).pack/pkg/item\(index).dat", limit: 1024), expected)
        }
        let viaFD = try backed.withFile("data0.pack/pkg/item0.dat") { fd, size in
            try SafeDirectory.read(fd: fd, offset: 0, count: Int(size))
        }
        XCTAssertEqual(viaFD, Data("v30-entry-0-payload".utf8))

        // Rejections
        let dir = try fixture()
        try buildV30Archive(entries: [], hashVersion: "HashVer9.9")
            .write(to: dir.root.appendingPathComponent("badhash.pack"))
        XCTAssertThrowsError(try QliePackArchive(directory: dir, archiveName: "badhash.pack"))

        try buildV30Archive(entries: [], truncateHash: true)
            .write(to: dir.root.appendingPathComponent("trunchash.pack"))
        XCTAssertThrowsError(try QliePackArchive(directory: dir, archiveName: "trunchash.pack"))

        let traversal = [SyntheticEntry(name: "..\\escape.bin", plain: Data([1]),
                                        compressed: false, encryptionMethod: 0)]
        try buildV30Archive(entries: traversal)
            .write(to: dir.root.appendingPathComponent("trav.pack"))
        XCTAssertThrowsError(try QliePackArchive(directory: dir, archiveName: "trav.pack"))

        let dup = [
            SyntheticEntry(name: "a\\Foo.bin", plain: Data([1]), compressed: false, encryptionMethod: 0),
            SyntheticEntry(name: "a/foo.bin", plain: Data([2]), compressed: false, encryptionMethod: 0),
        ]
        try buildV30Archive(entries: dup)
            .write(to: dir.root.appendingPathComponent("dupv30.pack"))
        XCTAssertThrowsError(try QliePackArchive(directory: dir, archiveName: "dupv30.pack"))
    }

    func testV30Empty1PCBlockAcceptedAndMalformedRejected() throws {
        let dir = try fixture()
        let keyFile = Data((0..<512).map { UInt8(($0 &* 11 &+ 3) & 0xFF) })
        let gameKey = Data((0..<256).map { UInt8(($0 &* 7 &+ 1) & 0xFF) })
        let hashBlock = Data((0..<256).map { UInt8(($0 &* 29 &+ 5) & 0xFF) })
        let seed = try QlieV30Crypto.deriveSeed(hashBlock)
        let cp932 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(0x0420))
        guard let rawName = "empty.txt".data(using: cp932) else {
            XCTFail("cp932"); return
        }
        let empty1PC = Data([0x31, 0x50, 0x43, 0xFF, 1, 0, 0, 0, 0, 0, 0, 0, 0xFE, 0x7F, 0xFE, 0xFF, 0, 0])
        let bad1PC = Data([0x31, 0x50, 0x43, 0xFF, 1, 0, 0, 0, 0, 0, 0, 0, 0xFE, 0x7F, 0xFE, 0xFF, 1, 0])
        func makePack(_ payload: Data) throws -> Data {
            var archive = Data()
            let enc = encryptV30External(payload, seed: seed, rawName: rawName, keyFile: keyFile, gameKey: gameKey)
            archive.append(enc)
            let tableOffset = UInt64(archive.count)
            let encName = encryptV30Name(rawName, seed: seed)
            appendLE(&archive, UInt16(encName.count)); archive.append(encName)
            appendLE(&archive, UInt64(0)); appendLE(&archive, UInt32(enc.count)); appendLE(&archive, UInt32(0))
            appendLE(&archive, UInt32(1)); appendLE(&archive, UInt32(4)); appendLE(&archive, UInt32(0))
            var header = Data("HashVer1.4".utf8); header.append(Data(repeating: 0, count: 6))
            archive.append(header); archive.append(Data(repeating: 0, count: 12))
            appendLE(&archive, UInt32(0)); archive.append(Data(repeating: 0, count: 72))
            archive.append(hashBlock)
            var sig = Data("FilePackVer3.0".utf8); sig.append(Data(repeating: 0, count: 2))
            archive.append(sig); appendLE(&archive, UInt32(1)); appendLE(&archive, tableOffset)
            return archive
        }
        try makePack(empty1PC).write(to: dir.root.appendingPathComponent("ok_empty.pack"))
        let ok = try QliePackArchive(directory: dir, archiveName: "ok_empty.pack",
                                     gameKey: gameKey, keyFile: keyFile)
        XCTAssertEqual(try ok.readEntry("empty.txt", limit: 1024), Data())

        try makePack(bad1PC).write(to: dir.root.appendingPathComponent("bad_empty.pack"))
        let bad = try QliePackArchive(directory: dir, archiveName: "bad_empty.pack",
                                      gameKey: gameKey, keyFile: keyFile)
        XCTAssertThrowsError(try bad.readEntry("empty.txt", limit: 1024))
    }

    func testSparsePackIndicesAndGameDataErrorPropagation() throws {
        let root = try fixture()
        let gameData = try root.ensureSubdirectory("GameData")
        let dll = try root.ensureSubdirectory("DLL")
        let keyFile = Data((0..<512).map { UInt8(($0 &* 19 &+ 7) & 0xFF) })
        let gameKey = Data((0..<256).map { UInt8(($0 &* 37 &+ 11) & 0xFF) })
        try keyFile.write(to: dll.root.appendingPathComponent("key.fkey"))
        try buildSyntheticPE(withKey: gameKey).write(to: root.root.appendingPathComponent("game.exe"))

        let sparseIndices = [0, 1, 7, 8]
        for index in sparseIndices {
            let entry = SyntheticEntry(name: "pkg\\item\(index).dat",
                                       plain: Data("sparse-\(index)".utf8),
                                       compressed: false,
                                       encryptionMethod: 4)
            let data = try buildV30Archive(entries: [entry], seedByte: UInt8(index + 5),
                                           keyFile: keyFile, gameKey: gameKey)
            try data.write(to: gameData.root.appendingPathComponent("data\(index).pack"))
        }

        let fromRoot = try XCTUnwrap(QliePackSet.open(gameRoot: root))
        let fromGameData = try XCTUnwrap(QliePackSet.open(directory: gameData))
        XCTAssertEqual(fromRoot.qliePacks?.orderedArchives.map(\.index), sparseIndices)
        XCTAssertEqual(fromGameData.qliePacks?.orderedArchives.map(\.index), sparseIndices)
        for index in sparseIndices {
            let expected = Data("sparse-\(index)".utf8)
            XCTAssertEqual(try fromRoot.read("data\(index).pack/pkg/item\(index).dat", limit: 1024), expected)
            XCTAssertEqual(try fromGameData.read("data\(index).pack/pkg/item\(index).dat", limit: 1024), expected)
        }

        // GameData/ missing data0.pack must throw instead of falling through to nil
        let missingRoot = try fixture()
        let missingData = try missingRoot.ensureSubdirectory("GameData")
        for index in [1, 7] {
            let data = try buildV30Archive(entries: [], seedByte: UInt8(index + 1))
            try data.write(to: missingData.root.appendingPathComponent("data\(index).pack"))
        }
        XCTAssertThrowsError(try QliePackSet.open(gameRoot: missingRoot)) { error in
            XCTAssertEqual(
                String(describing: error),
                String(describing: ResourceError.rejected("qlie_missing_pack_data0"))
            )
        }

        // GameData/ duplicate pack index must throw instead of falling through to nil
        let dupRoot = try fixture()
        let dupData = try dupRoot.ensureSubdirectory("GameData")
        let emptyPack = try buildV30Archive(entries: [], seedByte: 1)
        try emptyPack.write(to: dupData.root.appendingPathComponent("data0.pack"))
        try emptyPack.write(to: dupData.root.appendingPathComponent("data00.pack"))
        XCTAssertThrowsError(try QliePackSet.open(gameRoot: dupRoot)) { error in
            XCTAssertEqual(
                String(describing: error),
                String(describing: ResourceError.rejected("qlie_duplicate_pack_index"))
            )
        }

        // GameData/ with no .pack files returns nil
        let unpackedRoot = try fixture()
        _ = try unpackedRoot.ensureSubdirectory("GameData")
        XCTAssertNil(try QliePackSet.open(gameRoot: unpackedRoot))
    }

    func testV10ArchiveAndMixedV30V10PackSet() throws {
        let cp932 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(0x0420))
        func buildV10Archive(entries: [SyntheticEntry]) throws -> Data {
            var archive = Data()
            var records: [(Data, UInt64, UInt32, UInt32, UInt32, UInt32)] = []
            for entry in entries {
                guard let rawName = entry.name.data(using: cp932) else {
                    throw ResourceError.rejected("cp932_encode_failed")
                }
                let offset = UInt64(archive.count)
                let body = entry.encryptionMethod != 0 ? encryptV30Basic(entry.plain, seed: 0xC4) : entry.plain
                archive.append(body)
                records.append((
                    encryptV30Name(rawName, seed: 0xC4),
                    offset,
                    UInt32(body.count),
                    UInt32(entry.plain.count),
                    entry.compressed ? 1 : 0,
                    entry.encryptionMethod
                ))
            }
            let tableOffset = UInt64(archive.count)
            for (encName, offset, packed, unpacked, comp, enc) in records {
                appendLE(&archive, UInt16(encName.count))
                archive.append(encName)
                appendLE(&archive, offset)
                appendLE(&archive, packed)
                appendLE(&archive, unpacked)
                appendLE(&archive, comp)
                appendLE(&archive, enc)
                appendLE(&archive, UInt32(0))
            }
            var sig = Data("FilePackVer1.0".utf8)
            sig.append(Data(repeating: 0, count: 2))
            archive.append(sig)
            appendLE(&archive, UInt32(records.count))
            appendLE(&archive, tableOffset)
            return archive
        }

        let root = try fixture()
        let gameData = try root.ensureSubdirectory("GameData")
        let dll = try root.ensureSubdirectory("DLL")
        let keyFile = Data((0..<512).map { UInt8(($0 &* 13 &+ 5) & 0xFF) })
        let gameKey = Data((0..<256).map { UInt8(($0 &* 29 &+ 3) & 0xFF) })
        try keyFile.write(to: dll.root.appendingPathComponent("key.fkey"))
        try buildSyntheticPE(withKey: gameKey).write(to: root.root.appendingPathComponent("game.exe"))

        for index in [0, 1, 7] {
            let entry = SyntheticEntry(
                name: "base\\f\(index).txt",
                plain: Data("v30-\(index)".utf8),
                compressed: false,
                encryptionMethod: 4
            )
            let data = try buildV30Archive(
                entries: [entry], seedByte: UInt8(index + 2), keyFile: keyFile, gameKey: gameKey
            )
            try data.write(to: gameData.root.appendingPathComponent("data\(index).pack"))
        }

        let v10Entries = [
            SyntheticEntry(name: "patch\\plain.txt", plain: Data("v10-plain-text".utf8),
                           compressed: false, encryptionMethod: 0),
            SyntheticEntry(name: "patch\\enc.bin", plain: Data("v10-basic-encrypted-012345".utf8),
                           compressed: false, encryptionMethod: 1),
        ]
        try buildV10Archive(entries: v10Entries)
            .write(to: gameData.root.appendingPathComponent("data8.pack"))

        let backed = try XCTUnwrap(QliePackSet.open(gameRoot: root))
        XCTAssertEqual(backed.qliePacks?.orderedArchives.map(\.index), [0, 1, 7, 8])
        XCTAssertEqual(try backed.read("data0.pack/base/f0.txt", limit: 1024), Data("v30-0".utf8))
        XCTAssertEqual(try backed.read("data7.pack/base/f7.txt", limit: 1024), Data("v30-7".utf8))
        XCTAssertEqual(try backed.read("data8.pack/patch/plain.txt", limit: 1024), Data("v10-plain-text".utf8))
        XCTAssertEqual(
            try backed.read("data8.pack/patch/enc.bin", limit: 1024),
            Data("v10-basic-encrypted-012345".utf8)
        )
    }
}
#endif
