import Foundation
import CoreFoundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Pure-Swift read-only reader for QLIE `FilePackVer3.0` and `FilePackVer3.1` archives.
/// Format reference: morkt/GARbro (`ArcFormats/Qlie`, MIT License).
struct QlieMersenneTwister {
    private static let stateLength = 64
    private static let stateM = 39
    private static let matrixA: UInt32 = 0x9908_B0DF
    private static let signMask: UInt32 = 0x8000_0000
    private static let lowerMask: UInt32 = 0x7FFF_FFFF
    private static let temperingMaskB: UInt32 = 0x9C4F_88E3
    private static let temperingMaskC: UInt32 = 0xE7F7_0000

    private var state: [UInt32]
    private var index: Int

    init(seed: UInt32) {
        var initial = [UInt32](repeating: 0, count: Self.stateLength)
        initial[0] = seed
        for i in 1..<Self.stateLength {
            initial[i] = 0x6611_BC19 &* (initial[i - 1] ^ (initial[i - 1] >> 30)) &+ UInt32(i)
        }
        self.state = initial
        self.index = Self.stateLength
    }

    mutating func xorState(_ data: Data) {
        let count = min(data.count / 4, Self.stateLength)
        guard count > 0 else { return }
        data.withUnsafeBytes { raw in
            for i in 0..<count {
                state[i] ^= QlieV31Crypto.loadLE32(raw, i * 4)
            }
        }
    }

    mutating func rand() -> UInt32 {
        if index >= Self.stateLength {
            let split = Self.stateLength - Self.stateM
            for k in 0..<split {
                let y = (state[k] & Self.signMask) | ((state[k + 1] & Self.lowerMask) >> 1)
                state[k] = state[k + Self.stateM] ^ y ^ ((state[k + 1] & 1) != 0 ? Self.matrixA : 0)
            }
            for k in split..<(Self.stateLength - 1) {
                let y = (state[k] & Self.signMask) | ((state[k + 1] & Self.lowerMask) >> 1)
                state[k] = state[k + Self.stateM - Self.stateLength] ^ y ^ ((state[k + 1] & 1) != 0 ? Self.matrixA : 0)
            }
            let last = Self.stateLength - 1
            let y = (state[last] & Self.signMask) | ((state[0] & Self.lowerMask) >> 1)
            state[last] = state[Self.stateM - 1] ^ y ^ ((state[last - 1] & 1) != 0 ? Self.matrixA : 0)
            index = 0
        }
        var value = state[index]
        index += 1
        value ^= value >> 11
        value ^= (value << 7) & Self.temperingMaskB
        value ^= (value << 15) & Self.temperingMaskC
        value ^= value >> 18
        return value
    }

    mutating func rand64() -> UInt64 {
        let low = UInt64(rand())
        let high = UInt64(rand())
        return low | (high << 32)
    }
}

enum QlieV30Crypto {
    static let hashTrailerSizes: [String: Int] = [
        "HashVer1.0": 36,
        "HashVer1.1": 36,
        "HashVer1.2": 36,
        "HashVer1.3": 36,
        "HashVer1.4": 72,
    ]

    private static let cp932Encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(0x0420))

    static func deriveSeed(_ block256: Data) throws -> UInt32 {
        guard block256.count == 256 else {
            throw ResourceError.rejected("qlie_v30_invalid_hash_table_size")
        }
        let acc: UInt64 = block256.withUnsafeBytes { raw in
            var key: UInt64 = 0
            var result: UInt64 = 0
            for offset in stride(from: 0, to: 256, by: 8) {
                key = QlieV31Crypto.paddw(key, 0x0307_0307_0307_0307)
                let block = QlieV31Crypto.loadLE64(raw, offset)
                result = QlieV31Crypto.paddw(result, block ^ key)
            }
            return result
        }
        return UInt32(truncatingIfNeeded: acc ^ (acc >> 32)) & 0x0FFF_FFFF
    }

    static func decryptNameBytes(_ raw: Data, seed: UInt32) -> Data {
        var result = raw
        let key = (seed ^ 0x3E) &+ UInt32(truncatingIfNeeded: result.count)
        result.withUnsafeMutableBytes { buf in
            for i in 0..<buf.count {
                let position = UInt32(truncatingIfNeeded: i + 1)
                buf[i] ^= UInt8(truncatingIfNeeded: ((position ^ key) & 0xFF) &+ position)
            }
        }
        return result
    }

    static func decodeCP932(_ bytes: Data) throws -> String {
        guard let name = String(data: bytes, encoding: cp932Encoding),
              !name.isEmpty, !name.contains("\0") else {
            throw ResourceError.rejected("qlie_v30_invalid_entry_name")
        }
        return name
    }

    static func decryptBasic(_ data: inout Data, seed: UInt32) {
        guard data.count >= 8 else { return }
        var hash: UInt64 = 0xA73C_5F9D_A73C_5F9D
        let seedWord = UInt64((UInt32(truncatingIfNeeded: data.count) &+ seed) ^ 0xFEC9_753E)
        var xor = seedWord | (seedWord << 32)
        let qwordCount = data.count / 8
        data.withUnsafeMutableBytes { raw in
            for i in 0..<qwordCount {
                let offset = i * 8
                hash = QlieV31Crypto.paddd(hash, 0xCE24_F523_CE24_F523) ^ xor
                let cipher = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                xor = cipher ^ hash
                QlieV31Crypto.storeLE64(raw, offset, xor)
            }
        }
    }

    /// Decrypts FilePackVer3.0 external-key entry. `rawName` must be the
    /// decrypted raw CP932 filename bytes (not UTF-8 or UTF-16).
    static func decryptExternal(_ data: inout Data, seed: UInt32, rawName: Data,
                                keyFile: Data?, gameKey: Data?) {
        guard data.count >= 8 else { return }
        var hash: UInt32 = 0x85F532
        var mtSeed: UInt32 = 0x33F641
        for (i, byte) in rawName.enumerated() {
            hash = hash &+ UInt32(i & 0xFF) &* UInt32(byte)
            mtSeed ^= hash
        }
        let length = UInt32(truncatingIfNeeded: data.count)
        let mixed = 7 &* (length & 0xFF_FFFF) &+ length &+ hash &+ (hash ^ length ^ 0x8F32DC)
        mtSeed = mtSeed &+ (seed ^ mixed)
        mtSeed = 9 &* (mtSeed & 0xFF_FFFF)
        if let gameKey, !gameKey.isEmpty {
            mtSeed ^= 0x453A
        }
        var mt = QlieMersenneTwister(seed: mtSeed)
        if let keyFile, !keyFile.isEmpty {
            mt.xorState(keyFile)
        }
        if let gameKey, !gameKey.isEmpty {
            mt.xorState(gameKey)
        }
        let table = (0..<16).map { _ in mt.rand64() }
        for _ in 0..<9 {
            _ = mt.rand()
        }
        var hash64 = mt.rand64()
        var tableIndex = Int(mt.rand() & 0xF)
        let qwordCount = data.count / 8
        data.withUnsafeMutableBytes { raw in
            for i in 0..<qwordCount {
                let offset = i * 8
                let entry = table[tableIndex]
                hash64 = QlieV31Crypto.paddd(hash64 ^ entry, entry)
                let cipher = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                let plain = cipher ^ hash64
                QlieV31Crypto.storeLE64(raw, offset, plain)
                hash64 = QlieV31Crypto.paddb(hash64, plain) ^ plain
                hash64 = QlieV31Crypto.paddw(QlieV31Crypto.pslld(hash64, 1), plain)
                tableIndex = (tableIndex + 1) & 0xF
            }
        }
    }
}

enum QlieV31Crypto {
    static func loadLE16(_ raw: UnsafeRawBufferPointer, _ offset: Int) -> UInt16 {
        UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
    }

    static func loadLE32(_ raw: UnsafeRawBufferPointer, _ offset: Int) -> UInt32 {
        UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
    }

    static func loadLE64(_ raw: UnsafeRawBufferPointer, _ offset: Int) -> UInt64 {
        UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
    }

    static func storeLE64(_ raw: UnsafeMutableRawBufferPointer, _ offset: Int, _ value: UInt64) {
        var encoded = value.littleEndian
        withUnsafeBytes(of: &encoded) { bytes in
            for index in 0..<8 {
                raw[offset + index] = bytes[index]
            }
        }
    }

    static func paddd(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
        let low = UInt64(UInt32(truncatingIfNeeded: lhs) &+ UInt32(truncatingIfNeeded: rhs))
        let high = UInt64(UInt32(truncatingIfNeeded: lhs >> 32) &+ UInt32(truncatingIfNeeded: rhs >> 32))
        return low | (high << 32)
    }

    static func paddw(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
        var result: UInt64 = 0
        for lane in 0..<4 {
            let shift = lane * 16
            let a = UInt16(truncatingIfNeeded: lhs >> shift)
            let b = UInt16(truncatingIfNeeded: rhs >> shift)
            result |= UInt64(a &+ b) << shift
        }
        return result
    }

    static func paddb(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
        var result: UInt64 = 0
        for lane in 0..<8 {
            let shift = lane * 8
            let a = UInt8(truncatingIfNeeded: lhs >> shift)
            let b = UInt8(truncatingIfNeeded: rhs >> shift)
            result |= UInt64(a &+ b) << shift
        }
        return result
    }

    static func pslld(_ value: UInt64, _ shift: UInt64) -> UInt64 {
        let low = UInt64(UInt32(truncatingIfNeeded: value) << shift)
        let high = UInt64(UInt32(truncatingIfNeeded: value >> 32) << shift)
        return low | (high << 32)
    }

    static func psrld(_ value: UInt64, _ shift: UInt64) -> UInt64 {
        let low = UInt64(UInt32(truncatingIfNeeded: value) >> shift)
        let high = UInt64(UInt32(truncatingIfNeeded: value >> 32) >> shift)
        return low | (high << 32)
    }

    static func deriveArchiveKey(_ block256: Data) throws -> UInt32 {
        guard block256.count == 256 else {
            throw ResourceError.rejected("qlie_invalid_key_table_size")
        }
        let key: UInt64 = block256.withUnsafeBytes { raw in
            var accumulator: UInt64 = 0
            var state: UInt64 = 0
            for offset in stride(from: 0, to: 256, by: 8) {
                state = paddw(state, 0xA357_93A7_A357_93A7)
                let block = loadLE64(raw, offset)
                accumulator = paddw(accumulator, block ^ state)
                accumulator = pslld(accumulator, 3) | psrld(accumulator, 29)
            }
            return accumulator
        }
        let w0 = Int32(Int16(bitPattern: UInt16(truncatingIfNeeded: key)))
        let w1 = Int32(Int16(bitPattern: UInt16(truncatingIfNeeded: key >> 16)))
        let w2 = Int32(Int16(bitPattern: UInt16(truncatingIfNeeded: key >> 32)))
        let w3 = Int32(Int16(bitPattern: UInt16(truncatingIfNeeded: key >> 48)))
        return UInt32(bitPattern: (w0 &* w2) &+ (w1 &* w3)) & 0x0FFF_FFFF
    }

    static func decryptName(_ rawUTF16LE: Data, archiveKey: UInt32) throws -> String {
        guard rawUTF16LE.count % 2 == 0, rawUTF16LE.count / 2 <= 0x10000 else {
            throw ResourceError.rejected("qlie_invalid_entry_name_length")
        }
        var decoded = rawUTF16LE
        let count = decoded.count / 2
        let countWord = UInt32(truncatingIfNeeded: count)
        let magic = ((countWord &* countWord) ^ countWord ^ 0x3E13 ^ (archiveKey >> 16) ^ archiveKey) & 0xFFFF
        var state = magic
        decoded.withUnsafeMutableBytes { raw in
            for index in 0..<count {
                state = 8 &* state &+ magic &+ UInt32(truncatingIfNeeded: index)
                raw[index * 2] ^= UInt8(truncatingIfNeeded: state)
                raw[index * 2 + 1] ^= UInt8(truncatingIfNeeded: state >> 8)
            }
        }
        guard let name = String(data: decoded, encoding: .utf16LittleEndian),
              !name.isEmpty, !name.contains("\0") else {
            throw ResourceError.rejected("qlie_invalid_entry_name")
        }
        return name
    }

    static func generateTable(count: Int, seed: UInt32, key: UInt32) -> [UInt32] {
        var result: [UInt32] = []
        result.reserveCapacity(count)
        var current = seed
        for _ in 0..<count {
            let product = UInt64(key) &* UInt64(current ^ key)
            current = UInt32(truncatingIfNeeded: (product >> 32) &+ product)
            result.append(current)
        }
        return result
    }

    static func generateKeyData(keyFile: Data?) -> [UInt64] {
        var buffer = [UInt8](repeating: 0, count: 0x400)
        for index in 0..<256 {
            let factor = Int32(index + 3)
            let value = Int32(index + 7) &* (index % 3 != 0 ? -factor : factor)
            let encoded = UInt32(bitPattern: value).littleEndian
            withUnsafeBytes(of: encoded) { bytes in
                for offset in 0..<4 {
                    buffer[index * 4 + offset] = bytes[offset]
                }
            }
        }
        if let keyFile, keyFile.count >= 128 {
            keyFile.withUnsafeBytes { keyBytes in
                var cursor = Int(keyBytes[49] % 73) + 128
                let step = Int(keyBytes[79] % 7) + 7
                for index in 0..<buffer.count {
                    cursor = (cursor + step) % keyBytes.count
                    buffer[index] ^= keyBytes[cursor]
                }
            }
        }
        return buffer.withUnsafeBytes { raw in
            (0..<128).map { loadLE64(raw, $0 * 8) }
        }
    }

    /// Decrypts method-1 payload. `originalName` must be the verbatim archive
    /// member name (including Windows backslashes), not a normalized path.
    static func decryptMethod1(_ data: inout Data, originalName: String, archiveKey: UInt32) {
        guard data.count >= 8 else { return }
        var hash: UInt32 = 0x85F532
        var seed: UInt32 = 0x33F641
        for (index, unit) in originalName.utf16.enumerated() {
            hash = hash &+ (UInt32(unit) << (index & 7))
            seed ^= hash
        }
        let length = UInt32(truncatingIfNeeded: data.count)
        let mixed = 7 &* (length & 0xFF_FFFF) &+ length &+ hash &+ (hash ^ length ^ 0x8F32DC)
        seed = seed &+ (archiveKey ^ mixed)
        seed = 9 &* (seed & 0xFF_FFFF)
        let table = generateTable(count: 0x20, seed: seed, key: 0x8DF2_1431)
        let qwordCount = data.count / 8
        var k = Int(2 * (table[0xD] & 0xF))
        var state = UInt64(table[6]) | (UInt64(table[7]) << 32)
        data.withUnsafeMutableBytes { raw in
            for index in 0..<qwordCount {
                let offset = index * 8
                let entry = UInt64(table[k]) | (UInt64(table[k + 1]) << 32)
                state = paddd(state ^ entry, entry)
                let cipher = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                let plain = cipher ^ state
                storeLE64(raw, offset, plain)
                state = paddb(state, plain) ^ plain
                state = paddw(pslld(state, 1), plain)
                k = (k + 2) & 0x1F
            }
        }
    }

    /// Decrypts method-2 payload. `originalName` must be the verbatim archive
    /// member name (including Windows backslashes), not a normalized path.
    static func decryptMethod2(_ data: inout Data, originalName: String, archiveKey: UInt32, keyData64: [UInt64]) {
        guard data.count >= 8 else { return }
        var hash: UInt32 = 0x86F7E2
        var seed: UInt32 = 0x4437F1
        for (index, unit) in originalName.utf16.enumerated() {
            hash = hash &+ (UInt32(unit) << (index & 7))
            seed ^= hash
        }
        let length = UInt32(truncatingIfNeeded: data.count)
        let mixed = 13 &* (length & 0xFF_FFFF) &+ length &+ hash &+ (hash ^ length ^ 0x56E213)
        seed = seed &+ (archiveKey ^ mixed)
        seed = 13 &* (seed & 0xFF_FFFF)
        let table = generateTable(count: 0x20, seed: seed, key: 0x8A77_F473)
        let qwordCount = data.count / 8
        var k = Int((8 * (table[8] & 0xD)) & 0x7F)
        var state = UInt64(table[6]) | (UInt64(table[7]) << 32)
        data.withUnsafeMutableBytes { raw in
            for index in 0..<qwordCount {
                let offset = index * 8
                let tableIndex = 2 * (k & 0xF)
                let tableValue = UInt64(table[tableIndex]) | (UInt64(table[tableIndex + 1]) << 32)
                let entry = tableValue ^ keyData64[k]
                state = paddd(state ^ entry, entry)
                let cipher = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                let plain = cipher ^ state
                storeLE64(raw, offset, plain)
                state = paddb(state, plain) ^ plain
                state = paddw(pslld(state, 1), plain)
                k = (k + 1) & 0x7F
            }
        }
    }
}

package struct QliePackArchive: Sendable {
    package enum Version: Sendable {
        case v10
        case v30
        case v31
    }

    package struct Entry: Sendable {
        let originalName: String
        let rawNameBytes: Data
        let offset: Int64
        let compressedSize: Int
        let originalSize: Int
        let isCompressed: Bool
        let encryptionMethod: UInt32
    }

    static let maxEntryBytes = 192 * 1024 * 1024
    private static let keyTableOffsetFromEnd: Int64 = 0x41C
    private static let readChunkLimit = 16 * 1024 * 1024

    let version: Version
    let directory: SafeDirectory
    let archiveName: String
    let fileSize: Int64
    let archiveKey: UInt32
    let keyData64: [UInt64]
    let v30KeyFile: Data?
    let v30GameKey: Data?
    let entries: [String: Entry]

    package init(directory: SafeDirectory, archiveName: String,
                 gameKey: Data? = nil, keyFile: Data? = nil) throws {
        guard try SafeDirectory.components(archiveName).count == 1 else {
            throw ResourceError.rejected("qlie_invalid_archive_name")
        }
        let parsed = try directory.withFile(archiveName) {
            fd, size -> (Version, Int64, UInt32, [String: Entry], Entry?) in
            guard size >= 28 else {
                throw ResourceError.rejected("qlie_archive_too_small")
            }
            let tail = try SafeDirectory.read(fd: fd, offset: size - 28, count: 28)
            let footer = try PackFooter.probe(tail, fileSize: size)
            let tableLength = Int(size - 28 - Int64(footer.tableOffset))
            let tableData = try SafeDirectory.read(fd: fd, offset: Int64(footer.tableOffset), count: tableLength)
            switch footer.version {
            case "FilePackVer1.0", "FilePackVer2.0":
                let (seed, index, keyEntry) = try Self.parseV30Table(
                    tableData, footer: footer, hasHashTable: false
                )
                return (.v10, size, seed, index, keyEntry)
            case "FilePackVer3.0":
                let (seed, index, keyEntry) = try Self.parseV30Table(tableData, footer: footer)
                return (.v30, size, seed, index, keyEntry)
            case "FilePackVer3.1":
                guard size >= Self.keyTableOffsetFromEnd else {
                    throw ResourceError.rejected("qlie_archive_too_small")
                }
                let keyBlock = try SafeDirectory.read(fd: fd, offset: size - Self.keyTableOffsetFromEnd, count: 256)
                let (key, index, keyEntry) = try Self.parseV31Table(
                    tableData, keyBlock: keyBlock, footer: footer, fileSize: size
                )
                return (.v31, size, key, index, keyEntry)
            default:
                throw ResourceError.rejected("qlie_unsupported_pack_version")
            }
        }
        self.version = parsed.0
        self.directory = directory
        self.archiveName = archiveName
        self.fileSize = parsed.1
        self.archiveKey = parsed.2
        self.entries = parsed.3
        switch parsed.0 {
        case .v10:
            self.keyData64 = []
            self.v30KeyFile = nil
            self.v30GameKey = nil
        case .v30:
            self.keyData64 = []
            self.v30GameKey = gameKey
            if let keyFile {
                self.v30KeyFile = keyFile
            } else if let keyEntry = parsed.4, keyEntry.encryptionMethod == 0 {
                var rawKey = try directory.withFile(archiveName) { fd, size in
                    guard size == parsed.1 else { throw ResourceError.rejected("qlie_archive_changed") }
                    return try Self.readRaw(fd: fd, offset: keyEntry.offset, count: keyEntry.compressedSize)
                }
                if keyEntry.isCompressed {
                    rawKey = try Self.decompress(rawKey, expectedSize: keyEntry.originalSize)
                }
                self.v30KeyFile = rawKey
            } else {
                self.v30KeyFile = nil
            }
        case .v31:
            self.v30KeyFile = nil
            self.v30GameKey = nil
            if let keyEntry = parsed.4 {
                guard keyEntry.encryptionMethod <= 1 else {
                    throw ResourceError.rejected("qlie_unsupported_keyfile_encryption")
                }
                var rawKey = try directory.withFile(archiveName) { fd, size in
                    guard size == parsed.1 else {
                        throw ResourceError.rejected("qlie_archive_changed")
                    }
                    return try Self.readRaw(fd: fd, offset: keyEntry.offset, count: keyEntry.compressedSize)
                }
                if keyEntry.encryptionMethod == 1 {
                    QlieV31Crypto.decryptMethod1(&rawKey, originalName: keyEntry.originalName, archiveKey: parsed.2)
                }
                if keyEntry.isCompressed {
                    rawKey = try Self.decompress(rawKey, expectedSize: keyEntry.originalSize)
                }
                self.keyData64 = QlieV31Crypto.generateKeyData(keyFile: rawKey)
            } else {
                self.keyData64 = QlieV31Crypto.generateKeyData(keyFile: nil)
            }
        }
    }

    private static func parseV30Table(_ tableData: Data,
                                      footer: PackFooter,
                                      hasHashTable: Bool = true) throws -> (UInt32, [String: Entry], Entry?) {
        var positions: [(Data, Int64, Int, Int, Bool, UInt32)] = []
        positions.reserveCapacity(Int(footer.declaredEntries))
        let seed: UInt32 = try tableData.withUnsafeBytes { raw in
            var cursor = 0
            for _ in 0..<footer.declaredEntries {
                guard cursor + 2 <= raw.count else {
                    throw ResourceError.rejected("qlie_truncated_index")
                }
                let nameLength = Int(QlieV31Crypto.loadLE16(raw, cursor))
                cursor += 2
                guard nameLength <= 0x1000 else {
                    throw ResourceError.rejected("qlie_invalid_entry_name_length")
                }
                guard nameLength <= raw.count - cursor else {
                    throw ResourceError.rejected("qlie_truncated_index_name")
                }
                let rawName = tableData.subdata(in: cursor..<(cursor + nameLength))
                cursor += nameLength
                guard cursor + 28 <= raw.count else {
                    throw ResourceError.rejected("qlie_truncated_index_entry")
                }
                let offsetValue = QlieV31Crypto.loadLE64(raw, cursor)
                let compressedSizeValue = QlieV31Crypto.loadLE32(raw, cursor + 8)
                let originalSizeValue = QlieV31Crypto.loadLE32(raw, cursor + 12)
                let compressedFlag = QlieV31Crypto.loadLE32(raw, cursor + 16)
                let encryptionMethod = QlieV31Crypto.loadLE32(raw, cursor + 20)
                cursor += 28
                guard offsetValue <= UInt64(Int64.max),
                      compressedSizeValue <= UInt32(Self.maxEntryBytes),
                      originalSizeValue <= UInt32(Self.maxEntryBytes) else {
                    throw ResourceError.rejected("qlie_invalid_index_entry")
                }
                let entryOffset = Int64(offsetValue)
                let compressedSize = Int(compressedSizeValue)
                let originalSize = Int(originalSizeValue)
                guard entryOffset >= 0,
                      Int64(compressedSize) <= Int64(footer.tableOffset) - entryOffset else {
                    throw ResourceError.rejected("qlie_entry_out_of_bounds")
                }
                positions.append((rawName, entryOffset, compressedSize, originalSize,
                                  compressedFlag != 0, encryptionMethod))
            }
            guard hasHashTable else {
                guard cursor == raw.count else {
                    throw ResourceError.rejected("qlie_invalid_index_length")
                }
                return 0xC4
            }
            guard cursor + 16 <= raw.count else {
                throw ResourceError.rejected("qlie_v30_truncated_hash_header")
            }
            let hashHeader = tableData.subdata(in: cursor..<(cursor + 16))
            let trimmed = hashHeader.prefix(while: { $0 != 0 })
            guard let hashVersion = String(data: trimmed, encoding: .ascii),
                  let trailerSize = QlieV30Crypto.hashTrailerSizes[hashVersion] else {
                throw ResourceError.rejected("qlie_v30_unsupported_hash_format")
            }
            cursor += 16
            guard cursor + 16 <= raw.count else {
                throw ResourceError.rejected("qlie_v30_truncated_hash_header")
            }
            cursor += 12
            let hashSize = Int64(QlieV31Crypto.loadLE32(raw, cursor))
            cursor += 4
            let remaining = Int64(raw.count - cursor)
            guard hashSize >= 0, hashSize + Int64(trailerSize) + 256 <= remaining else {
                throw ResourceError.rejected("qlie_v30_truncated_hash_table")
            }
            cursor += Int(hashSize) + trailerSize
            let hashData = tableData.subdata(in: cursor..<(cursor + 256))
            return try QlieV30Crypto.deriveSeed(hashData)
        }
        var index: [String: Entry] = [:]
        index.reserveCapacity(positions.count)
        var seenLower: Set<String> = []
        seenLower.reserveCapacity(positions.count)
        var keyEntry: Entry?
        for (encryptedName, offset, compressedSize, originalSize, isCompressed, encryptionMethod) in positions {
            let decryptedBytes = QlieV30Crypto.decryptNameBytes(encryptedName, seed: seed)
            let originalName = try QlieV30Crypto.decodeCP932(decryptedBytes)
            let normalized = originalName.replacingOccurrences(of: "\\", with: "/")
            _ = try SafeDirectory.components(normalized)
            let lower = normalized.lowercased()
            guard seenLower.insert(lower).inserted else {
                throw ResourceError.rejected("qlie_duplicate_entry")
            }
            let entry = Entry(
                originalName: originalName,
                rawNameBytes: decryptedBytes,
                offset: offset,
                compressedSize: compressedSize,
                originalSize: originalSize,
                isCompressed: isCompressed,
                encryptionMethod: encryptionMethod
            )
            index[normalized] = entry
            if keyEntry == nil && lower.contains("pack_keyfile") {
                keyEntry = entry
            }
        }
        return (seed, index, keyEntry)
    }

    private static func parseV31Table(_ tableData: Data, keyBlock: Data, footer: PackFooter,
                                      fileSize: Int64) throws -> (UInt32, [String: Entry], Entry?) {
        let key = try QlieV31Crypto.deriveArchiveKey(keyBlock)
        var index: [String: Entry] = [:]
        index.reserveCapacity(Int(footer.declaredEntries))
        var seenLower: Set<String> = []
        seenLower.reserveCapacity(Int(footer.declaredEntries))
        var keyEntry: Entry?
        try tableData.withUnsafeBytes { raw in
            var cursor = 0
            for _ in 0..<footer.declaredEntries {
                guard cursor + 2 <= raw.count else {
                    throw ResourceError.rejected("qlie_truncated_index")
                }
                let charCount = Int(QlieV31Crypto.loadLE16(raw, cursor))
                cursor += 2
                let nameLength = charCount * 2
                guard nameLength <= raw.count - cursor else {
                    throw ResourceError.rejected("qlie_truncated_index_name")
                }
                let rawName = tableData.subdata(in: cursor..<(cursor + nameLength))
                cursor += nameLength
                guard cursor + 28 <= raw.count else {
                    throw ResourceError.rejected("qlie_truncated_index_entry")
                }
                let offsetValue = QlieV31Crypto.loadLE64(raw, cursor)
                let compressedSizeValue = QlieV31Crypto.loadLE32(raw, cursor + 8)
                let originalSizeValue = QlieV31Crypto.loadLE32(raw, cursor + 12)
                let compressedFlag = QlieV31Crypto.loadLE32(raw, cursor + 16)
                let encryptionMethod = QlieV31Crypto.loadLE32(raw, cursor + 20)
                cursor += 28
                guard offsetValue <= UInt64(Int64.max),
                      compressedSizeValue <= UInt32(Self.maxEntryBytes),
                      originalSizeValue <= UInt32(Self.maxEntryBytes),
                      encryptionMethod <= 2 else {
                    throw ResourceError.rejected("qlie_invalid_index_entry")
                }
                let entryOffset = Int64(offsetValue)
                let compressedSize = Int(compressedSizeValue)
                let originalSize = Int(originalSizeValue)
                guard entryOffset >= 0,
                      Int64(compressedSize) <= Int64(footer.tableOffset) - entryOffset else {
                    throw ResourceError.rejected("qlie_entry_out_of_bounds")
                }
                let originalName = try QlieV31Crypto.decryptName(rawName, archiveKey: key)
                let normalized = originalName.replacingOccurrences(of: "\\", with: "/")
                _ = try SafeDirectory.components(normalized)
                let lower = normalized.lowercased()
                guard seenLower.insert(lower).inserted else {
                    throw ResourceError.rejected("qlie_duplicate_entry")
                }
                let entry = Entry(
                    originalName: originalName,
                    rawNameBytes: Data(),
                    offset: entryOffset,
                    compressedSize: compressedSize,
                    originalSize: originalSize,
                    isCompressed: compressedFlag != 0,
                    encryptionMethod: encryptionMethod
                )
                index[normalized] = entry
                if keyEntry == nil && lower.contains("pack_keyfile") {
                    keyEntry = entry
                }
            }
            guard Int64(footer.tableOffset) + Int64(cursor) <= fileSize - Self.keyTableOffsetFromEnd else {
                throw ResourceError.rejected("qlie_index_overlaps_key_table")
            }
        }
        return (key, index, keyEntry)
    }

    package var entryPaths: [String] { entries.keys.sorted() }

    package func contains(_ relativePath: String) -> Bool {
        entries[relativePath] != nil
    }

    package func readEntry(_ relativePath: String, limit: Int) throws -> Data {
        guard let entry = entries[relativePath] else {
            throw ResourceError.system("open_component", ENOENT)
        }
        guard limit >= 0, entry.originalSize <= limit else {
            throw ResourceError.rejected("file_size_limit")
        }
        var payload = try directory.withFile(archiveName) { fd, size in
            guard size == fileSize else {
                throw ResourceError.rejected("qlie_archive_changed")
            }
            return try Self.readRaw(fd: fd, offset: entry.offset, count: entry.compressedSize)
        }
        switch version {
        case .v10:
            if entry.encryptionMethod != 0 {
                QlieV30Crypto.decryptBasic(&payload, seed: archiveKey)
            }
        case .v30:
            if entry.encryptionMethod != 0 {
                if v30KeyFile != nil || v30GameKey != nil {
                    QlieV30Crypto.decryptExternal(
                        &payload,
                        seed: archiveKey,
                        rawName: entry.rawNameBytes,
                        keyFile: v30KeyFile,
                        gameKey: v30GameKey
                    )
                } else {
                    QlieV30Crypto.decryptBasic(&payload, seed: archiveKey)
                }
            }
        case .v31:
            switch entry.encryptionMethod {
            case 0:
                break
            case 1:
                QlieV31Crypto.decryptMethod1(&payload, originalName: entry.originalName, archiveKey: archiveKey)
            case 2:
                QlieV31Crypto.decryptMethod2(
                    &payload,
                    originalName: entry.originalName,
                    archiveKey: archiveKey,
                    keyData64: keyData64
                )
            default:
                throw ResourceError.rejected("qlie_unsupported_encryption")
            }
        }
        if entry.isCompressed {
            payload = try Self.decompress(payload, expectedSize: entry.originalSize)
        } else if payload.count != entry.originalSize {
            throw ResourceError.rejected("qlie_entry_size_mismatch")
        }
        return payload
    }

    private static func readRaw(fd: Int32, offset: Int64, count: Int) throws -> Data {
        if count <= readChunkLimit {
            return try SafeDirectory.read(fd: fd, offset: offset, count: count)
        }
        var result = Data()
        result.reserveCapacity(count)
        var position = offset
        var remaining = count
        while remaining > 0 {
            let chunk = min(remaining, readChunkLimit)
            result.append(try SafeDirectory.read(fd: fd, offset: position, count: chunk))
            position += Int64(chunk)
            remaining -= chunk
        }
        return result
    }

    private static func decompress(_ data: Data, expectedSize: Int) throws -> Data {
        guard data.starts(with: [0x31, 0x50, 0x43, 0xFF]), data.count >= 12 else {
            throw ResourceError.rejected("qlie_invalid_1pc_signature")
        }
        if expectedSize == 0 {
            let flags = data.withUnsafeBytes { QlieV31Crypto.loadLE32($0, 4) }
            let declared = data.withUnsafeBytes { QlieV31Crypto.loadLE32($0, 8) }
            guard declared == 0 else {
                throw ResourceError.rejected("qlie_decompressed_size_mismatch")
            }
            var cursor = 12
            let lengthSize = (flags & 1) != 0 ? 2 : 4
            while cursor < data.count {
                var symbol = 0
                while symbol < 256 {
                    guard cursor < data.count else { throw ResourceError.rejected("qlie_invalid_1pc_empty") }
                    var count = Int(data[data.startIndex + cursor])
                    cursor += 1
                    if count > 127 {
                        symbol += count - 127
                        if symbol >= 256 { break }
                        count = 0
                    }
                    guard count + 1 <= 256 - symbol else {
                        throw ResourceError.rejected("qlie_invalid_1pc_empty")
                    }
                    for _ in 0...count {
                        guard cursor < data.count else { throw ResourceError.rejected("qlie_invalid_1pc_empty") }
                        let left = Int(data[data.startIndex + cursor])
                        cursor += 1
                        if left != symbol {
                            guard cursor < data.count else { throw ResourceError.rejected("qlie_invalid_1pc_empty") }
                            cursor += 1
                        }
                        symbol += 1
                    }
                }
                guard lengthSize <= data.count - cursor else {
                    throw ResourceError.rejected("qlie_invalid_1pc_empty")
                }
                var blockLen = 0
                for shift in 0..<lengthSize {
                    blockLen |= Int(data[data.startIndex + cursor + shift]) << (8 * shift)
                }
                cursor += lengthSize
                guard blockLen == 0 else {
                    throw ResourceError.rejected("qlie_decompressed_size_mismatch")
                }
            }
            return Data()
        }
        let decoded = try SaveBPE.decode(data)
        guard decoded.count == expectedSize else {
            throw ResourceError.rejected("qlie_decompressed_size_mismatch")
        }
        return decoded
    }
}

package struct QliePackSet: Sendable {
    let archives: [String: QliePackArchive]

    package init(archives: [String: QliePackArchive]) {
        self.archives = archives
    }

    /// Opens an ascending set of `data<N>.pack` archives (starting at
    /// `data0.pack`, sparse indices allowed) under `directory/GameData` or
    /// `directory`. Supports `FilePackVer1.0` / `2.0` / `3.0` (locating
    /// `key.fkey` and the PE `TFORM1` key across `.exe` files under `keyRoot`
    /// or the inferred game root) and `FilePackVer3.1`. Returns `nil` when no
    /// regular `data*.pack` files exist so unpacked folders stay readable.
    package static func open(directory: SafeDirectory,
                             keyRoot: SafeDirectory? = nil,
                             preferredExecutable: String? = nil) throws -> SafeDirectory? {
        func packEntries(in dir: SafeDirectory) throws -> [(Int, String)] {
            var found: [Int: String] = [:]
            for item in try dir.entries() where item.kind == .regular {
                let lower = item.name.lowercased()
                guard lower.hasPrefix("data"), lower.hasSuffix(".pack") else { continue }
                let digits = lower.dropFirst(4).dropLast(5)
                guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
                      let index = Int(digits) else { continue }
                guard found[index] == nil else {
                    throw ResourceError.rejected("qlie_duplicate_pack_index")
                }
                found[index] = item.name
            }
            guard !found.isEmpty else { return [] }
            guard found[0] != nil else {
                throw ResourceError.rejected("qlie_missing_pack_data0")
            }
            return found.keys.sorted().compactMap { index in found[index].map { (index, $0) } }
        }
        let gameData: SafeDirectory
        let effectiveKeyRoot: SafeDirectory?
        let list: [(Int, String)]
        let nestedList: [(Int, String)]
        if let nested = try? directory.subdirectory("GameData") {
            nestedList = try packEntries(in: nested)
            if !nestedList.isEmpty {
                gameData = nested
                effectiveKeyRoot = keyRoot ?? directory
                list = nestedList
            } else {
                let directList = try packEntries(in: directory)
                guard !directList.isEmpty else { return nil }
                gameData = directory
                if let keyRoot {
                    effectiveKeyRoot = keyRoot
                } else if directory.root.lastPathComponent.caseInsensitiveCompare("GameData") == .orderedSame {
                    effectiveKeyRoot = try? SafeDirectory(directory.root.deletingLastPathComponent())
                } else {
                    effectiveKeyRoot = directory
                }
                list = directList
            }
        } else {
            let directList = try packEntries(in: directory)
            guard !directList.isEmpty else { return nil }
            gameData = directory
            if let keyRoot {
                effectiveKeyRoot = keyRoot
            } else if directory.root.lastPathComponent.caseInsensitiveCompare("GameData") == .orderedSame {
                effectiveKeyRoot = try? SafeDirectory(directory.root.deletingLastPathComponent())
            } else {
                effectiveKeyRoot = directory
            }
            list = directList
        }
        let hasV30 = try list.contains { _, name in
            try gameData.withFile(name) { fd, size -> Bool in
                let tail = try SafeDirectory.read(fd: fd, offset: max(0, size - 28), count: Int(min(size, 28)))
                let ver = try PackFooter.probe(tail, fileSize: size).version
                guard ["FilePackVer1.0", "FilePackVer2.0", "FilePackVer3.0", "FilePackVer3.1"].contains(ver) else {
                    throw ResourceError.rejected("qlie_unsupported_pack_version")
                }
                return ver == "FilePackVer3.0"
            }
        }
        let keyFile: Data?
        let gameKey: Data?
        if hasV30 {
            keyFile = QlieExecutableKey.findKeyFile(gameData: gameData, gameRoot: effectiveKeyRoot)
            gameKey = try effectiveKeyRoot.flatMap {
                try QlieExecutableKey.find(in: $0, preferredExecutable: preferredExecutable)
            }
        } else {
            keyFile = nil
            gameKey = nil
        }
        var archives: [String: QliePackArchive] = [:]
        archives.reserveCapacity(list.count)
        for (index, actualName) in list {
            let canonical = "data\(index).pack"
            archives[canonical] = try QliePackArchive(
                directory: gameData,
                archiveName: actualName,
                gameKey: gameKey,
                keyFile: keyFile
            )
        }
        return gameData.readingQliePacks(QliePackSet(archives: archives))
    }

    package static func open(gameRoot: SafeDirectory,
                             preferredExecutable: String? = nil) throws -> SafeDirectory? {
        try open(directory: gameRoot, keyRoot: gameRoot, preferredExecutable: preferredExecutable)
    }

    package struct PackEntry: Sendable {
        package let packIndex: Int
        package let packName: String
        package let logicalPath: String
        package let sourceFile: String
    }

    package var orderedArchives: [(index: Int, name: String, archive: QliePackArchive)] {
        archives.compactMap { name, archive -> (Int, String, QliePackArchive)? in
            guard name.hasPrefix("data"), name.hasSuffix(".pack"),
                  let index = Int(name.dropFirst(4).dropLast(5)) else { return nil }
            return (index, name, archive)
        }.sorted { $0.0 < $1.0 }
    }

    package func allEntries() -> [PackEntry] {
        var result: [PackEntry] = []
        for (index, name, archive) in orderedArchives {
            for logical in archive.entryPaths {
                result.append(PackEntry(
                    packIndex: index,
                    packName: name,
                    logicalPath: logical,
                    sourceFile: "\(name)/\(logical)"
                ))
            }
        }
        return result
    }

    private func split(_ relative: String) throws -> (QliePackArchive, String) {
        let parts = try SafeDirectory.components(relative)
        guard parts.count >= 2, let archive = archives[parts[0]] else {
            throw ResourceError.system("open_component", ENOENT)
        }
        return (archive, parts.dropFirst().joined(separator: "/"))
    }

    package func handlesPath(_ relative: String) -> Bool {
        guard let parts = try? SafeDirectory.components(relative), parts.count >= 2 else {
            return false
        }
        return archives[parts[0]] != nil
    }

    package func contains(_ relative: String) throws -> Bool {
        let parts = try SafeDirectory.components(relative)
        guard parts.count >= 2, let archive = archives[parts[0]] else { return false }
        return archive.contains(parts.dropFirst().joined(separator: "/"))
    }

    package func read(_ relative: String, limit: Int) throws -> Data {
        let (archive, inner) = try split(relative)
        return try archive.readEntry(inner, limit: limit)
    }
}
