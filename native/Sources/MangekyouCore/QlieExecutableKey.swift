import Foundation

/// Read-only PE resource (`TFORM1`) and Delphi `TPF0` key extractor for QLIE
/// `FilePackVer3.0` archives, plus `key.fkey` lookup helpers.
/// Format reference: morkt/GARbro (`ArcFormats/Qlie`, MIT License).
package enum QlieExecutableKey {
    private static let maxResourceDepth = 32
    private static let maxResourceNodes = 10_000
    private static let maxTpfDepth = 64
    private static let maxTpfNodes = 100_000
    private static let maxTpfBlob = 32 * 1024 * 1024
    private static let iconPrefix = Data([0x05, 0x54, 0x49, 0x63, 0x6F, 0x6E]) // \x05TIcon

    private struct Section {
        let virtualAddress: UInt32
        let virtualSize: UInt32
        let rawPointer: UInt32
        let rawSize: UInt32
    }

    private struct PeImage {
        let bytes: UnsafeRawBufferPointer
        let sections: [Section]
        let resourceRVA: UInt32
        let resourceSize: UInt32
        let sizeOfHeaders: UInt32

        static func loadU16(_ raw: UnsafeRawBufferPointer, _ offset: Int) throws -> UInt16 {
            guard offset >= 0, offset <= raw.count - 2 else {
                throw ResourceError.rejected("qlie_pe_out_of_bounds")
            }
            return UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
        }

        static func loadU32(_ raw: UnsafeRawBufferPointer, _ offset: Int) throws -> UInt32 {
            guard offset >= 0, offset <= raw.count - 4 else {
                throw ResourceError.rejected("qlie_pe_out_of_bounds")
            }
            return UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
        }

        init(_ bytes: UnsafeRawBufferPointer) throws {
            guard bytes.count >= 0x40, bytes[0] == 0x4D, bytes[1] == 0x5A else {
                throw ResourceError.rejected("qlie_pe_invalid_dos_header")
            }
            let peOffset = Int(try Self.loadU32(bytes, 0x3C))
            guard peOffset <= bytes.count - 24,
                  bytes[peOffset] == 0x50, bytes[peOffset + 1] == 0x45,
                  bytes[peOffset + 2] == 0, bytes[peOffset + 3] == 0 else {
                throw ResourceError.rejected("qlie_pe_invalid_header")
            }
            let coffOffset = peOffset + 4
            let sectionCount = Int(try Self.loadU16(bytes, coffOffset + 2))
            let optionalSize = Int(try Self.loadU16(bytes, coffOffset + 16))
            guard (1...96).contains(sectionCount) else {
                throw ResourceError.rejected("qlie_pe_invalid_section_count")
            }
            let optionalOffset = coffOffset + 20
            guard optionalOffset <= bytes.count - optionalSize else {
                throw ResourceError.rejected("qlie_pe_out_of_bounds")
            }
            let magic = try Self.loadU16(bytes, optionalOffset)
            let dirCountOffset: Int
            let dirOffset: Int
            if magic == 0x10B {
                dirCountOffset = optionalOffset + 92
                dirOffset = optionalOffset + 96
            } else if magic == 0x20B {
                dirCountOffset = optionalOffset + 108
                dirOffset = optionalOffset + 112
            } else {
                throw ResourceError.rejected("qlie_pe_unsupported_optional_header")
            }
            let dirCount = try Self.loadU32(bytes, dirCountOffset)
            guard dirCount >= 3, dirOffset + 24 <= optionalOffset + optionalSize else {
                throw ResourceError.rejected("qlie_pe_no_resource_directory")
            }
            let resRVA = try Self.loadU32(bytes, dirOffset + 16)
            let resSize = try Self.loadU32(bytes, dirOffset + 20)
            let headers = try Self.loadU32(bytes, optionalOffset + 60)
            guard resRVA != 0, resSize != 0 else {
                throw ResourceError.rejected("qlie_pe_no_resource_data")
            }
            let sectionTableOffset = optionalOffset + optionalSize
            var parsed: [Section] = []
            parsed.reserveCapacity(sectionCount)
            for index in 0..<sectionCount {
                let offset = sectionTableOffset + index * 40
                let virtualSize = try Self.loadU32(bytes, offset + 8)
                let virtualAddress = try Self.loadU32(bytes, offset + 12)
                let rawSize = try Self.loadU32(bytes, offset + 16)
                let rawPointer = try Self.loadU32(bytes, offset + 20)
                if rawSize != 0 && Int(rawPointer) >= bytes.count {
                    throw ResourceError.rejected("qlie_pe_invalid_section")
                }
                parsed.append(Section(
                    virtualAddress: virtualAddress,
                    virtualSize: virtualSize,
                    rawPointer: rawPointer,
                    rawSize: rawSize
                ))
            }
            self.bytes = bytes
            self.sections = parsed
            self.resourceRVA = resRVA
            self.resourceSize = resSize
            self.sizeOfHeaders = headers
            _ = try rvaToOffset(resRVA)
        }

        func rvaToOffset(_ rva: UInt32) throws -> Int {
            if rva < sizeOfHeaders && Int(rva) < bytes.count {
                return Int(rva)
            }
            for section in sections {
                let span = max(section.virtualSize, section.rawSize)
                if rva >= section.virtualAddress && rva - section.virtualAddress < span {
                    let delta = rva - section.virtualAddress
                    guard delta < section.rawSize else { break }
                    let offset = UInt64(section.rawPointer) + UInt64(delta)
                    guard offset < UInt64(bytes.count) else { break }
                    return Int(offset)
                }
            }
            throw ResourceError.rejected("qlie_pe_unmapped_rva")
        }

        func resourceSlice(relativeOffset: UInt32, size: Int) throws -> Data {
            let maxSize = UInt64(resourceSize)
            guard size >= 0, UInt64(relativeOffset) + UInt64(size) <= maxSize else {
                throw ResourceError.rejected("qlie_pe_resource_bounds")
            }
            let base = try rvaToOffset(resourceRVA)
            let start = base + Int(relativeOffset)
            guard start >= 0, size <= bytes.count - start, let ptr = bytes.baseAddress else {
                throw ResourceError.rejected("qlie_pe_resource_bounds")
            }
            return Data(bytes: ptr.advanced(by: start), count: size)
        }

        func resourceName(_ field: UInt32) throws -> String {
            if field & 0x8000_0000 != 0 {
                let rel = field & 0x7FFF_FFFF
                let lenData = try resourceSlice(relativeOffset: rel, size: 2)
                let charCount = Int(UInt16(lenData[0]) | (UInt16(lenData[1]) << 8))
                guard charCount <= 1024 else {
                    throw ResourceError.rejected("qlie_pe_resource_name_too_long")
                }
                let raw = try resourceSlice(relativeOffset: rel + 2, size: charCount * 2)
                guard let name = String(data: raw, encoding: .utf16LittleEndian) else {
                    throw ResourceError.rejected("qlie_pe_resource_name_invalid")
                }
                return name
            }
            let id = field & 0x7FFF_FFFF
            switch id {
            case 1: return "CURSOR"
            case 2: return "BITMAP"
            case 3: return "ICON"
            case 4: return "MENU"
            case 5: return "DIALOG"
            case 6: return "STRING"
            case 10: return "RC_DATA"
            case 16: return "VERSION"
            default: return String(id)
            }
        }

        func findTFormKey() throws -> Data {
            var seen: Set<UInt32> = []
            var visited = 0
            func walk(relativeOffset: UInt32, pathHasTForm: Bool, depth: Int) throws -> Data? {
                guard depth <= maxResourceDepth else {
                    throw ResourceError.rejected("qlie_pe_resource_depth")
                }
                guard seen.insert(relativeOffset).inserted else { return nil }
                visited += 1
                guard visited <= maxResourceNodes else {
                    throw ResourceError.rejected("qlie_pe_resource_nodes")
                }
                let header = try resourceSlice(relativeOffset: relativeOffset, size: 16)
                let namedCount = Int(header[12]) | (Int(header[13]) << 8)
                let idCount = Int(header[14]) | (Int(header[15]) << 8)
                let entryCount = namedCount + idCount
                guard entryCount <= 4096 else {
                    throw ResourceError.rejected("qlie_pe_resource_children")
                }
                let entriesOffset = relativeOffset + 16
                let base = try rvaToOffset(resourceRVA)
                for index in 0..<entryCount {
                    let itemOffset = entriesOffset + UInt32(index * 8)
                    let absOffset = base + Int(itemOffset)
                    guard UInt64(itemOffset) + 8 <= UInt64(resourceSize),
                          absOffset <= bytes.count - 8 else {
                        throw ResourceError.rejected("qlie_pe_resource_bounds")
                    }
                    let nameField = try Self.loadU32(bytes, absOffset)
                    let targetField = try Self.loadU32(bytes, absOffset + 4)
                    let name = try resourceName(nameField)
                    let matches = pathHasTForm || name.lowercased() == "tform1"
                    let target = targetField & 0x7FFF_FFFF
                    if targetField & 0x8000_0000 != 0 {
                        if let found = try walk(relativeOffset: target, pathHasTForm: matches, depth: depth + 1) {
                            return found
                        }
                    } else if matches {
                        let entry = try resourceSlice(relativeOffset: target, size: 16)
                        let dataRVA = entry.withUnsafeBytes { raw in
                            UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
                        }
                        let dataSize = Int(entry.withUnsafeBytes { raw in
                            UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
                        })
                        let fileOffset = try rvaToOffset(dataRVA)
                        guard dataSize >= 0, dataSize <= bytes.count - fileOffset, let ptr = bytes.baseAddress else {
                            throw ResourceError.rejected("qlie_pe_resource_bounds")
                        }
                        let payload = Data(bytes: ptr.advanced(by: fileOffset), count: dataSize)
                        if let key = try? decodeTFormKey(payload) {
                            return key
                        }
                    }
                }
                return nil
            }
            if let key = try walk(relativeOffset: 0, pathHasTForm: false, depth: 0) {
                return key
            }
            throw ResourceError.rejected("qlie_exe_key_not_found")
        }
    }

    private struct Cursor {
        let data: Data
        var position: Int = 0

        mutating func read(_ count: Int) throws -> Data {
            guard count >= 0, count <= data.count - position else {
                throw ResourceError.rejected("qlie_tpf_truncated")
            }
            let start = data.startIndex + position
            position += count
            return data.subdata(in: start..<(start + count))
        }

        mutating func u8() throws -> UInt8 {
            guard position < data.count else { throw ResourceError.rejected("qlie_tpf_truncated") }
            let value = data[data.startIndex + position]
            position += 1
            return value
        }

        mutating func u16() throws -> UInt16 {
            let bytes = try read(2)
            return UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
        }

        mutating func u32() throws -> UInt32 {
            let bytes = try read(4)
            return bytes.withUnsafeBytes { raw in
                UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self))
            }
        }
    }

    private static func readTpfValue(_ cursor: inout Cursor) throws -> Data? {
        let kind = try cursor.u8()
        switch kind {
        case 2:
            _ = try cursor.u8()
            return nil
        case 3:
            _ = try cursor.u16()
            return nil
        case 4, 15:
            _ = try cursor.u32()
            return nil
        case 5:
            _ = try cursor.read(10)
            return nil
        case 6, 7:
            let len = Int(try cursor.u8())
            _ = try cursor.read(len)
            return nil
        case 8, 9, 13:
            return nil
        case 10, 12, 20:
            let size = try cursor.u32()
            guard size <= UInt32(maxTpfBlob) else { throw ResourceError.rejected("qlie_tpf_blob_limit") }
            return try cursor.read(Int(size))
        case 11:
            while true {
                let len = Int(try cursor.u8())
                if len == 0 { return nil }
                _ = try cursor.read(len)
            }
        case 16, 17, 19:
            _ = try cursor.read(8)
            return nil
        case 18:
            let count = try cursor.u32()
            guard count <= UInt32(maxTpfBlob / 2) else { throw ResourceError.rejected("qlie_tpf_blob_limit") }
            _ = try cursor.read(Int(count) * 2)
            return nil
        default:
            throw ResourceError.rejected("qlie_tpf_unsupported_value_type")
        }
    }

    private static func decodeTFormKey(_ data: Data) throws -> Data {
        guard data.starts(with: Data("TPF0".utf8)) else {
            throw ResourceError.rejected("qlie_tpf_invalid_signature")
        }
        var cursor = Cursor(data: data.subdata(in: 4..<data.count))
        var visited = 0
        func walkNode(depth: Int) throws -> (found: Data?, done: Bool) {
            guard depth <= maxTpfDepth else { throw ResourceError.rejected("qlie_tpf_depth") }
            let typeLen = Int(try cursor.u8())
            if typeLen == 0 { return (nil, true) }
            guard typeLen <= 128 else { throw ResourceError.rejected("qlie_tpf_type_too_long") }
            _ = try cursor.read(typeLen)
            let nameLen = Int(try cursor.u8())
            guard nameLen <= 255 else { throw ResourceError.rejected("qlie_tpf_name_too_long") }
            let nameData = try cursor.read(nameLen)
            let nodeName = String(data: nameData, encoding: .isoLatin1) ?? ""
            let isIconKey = nodeName == "IconKeyImage"
            var candidate: Data?
            while true {
                let keyLen = Int(try cursor.u8())
                if keyLen == 0 { break }
                let keyData = try cursor.read(keyLen)
                let propName = String(data: keyData, encoding: .isoLatin1) ?? ""
                let value = try readTpfValue(&cursor)
                if isIconKey && propName == "Picture.Data" {
                    candidate = value
                }
            }
            if let value = candidate, value.starts(with: iconPrefix), value.count >= 6 + 256 {
                return (value.subdata(in: 6..<(6 + 256)), false)
            }
            while true {
                visited += 1
                guard visited <= maxTpfNodes else { throw ResourceError.rejected("qlie_tpf_nodes") }
                let child = try walkNode(depth: depth + 1)
                if let found = child.found { return (found, false) }
                if child.done { break }
            }
            return (nil, false)
        }
        let root = try walkNode(depth: 0)
        if let found = root.found { return found }
        throw ResourceError.rejected("qlie_exe_key_not_found")
    }

    package static func extract(from data: Data) throws -> Data {
        try data.withUnsafeBytes { raw in
            let image = try PeImage(raw)
            return try image.findTFormKey()
        }
    }

    /// Scans `gameRoot` for an executable carrying `TFORM1/IconKeyImage`.
    /// Tries `preferredExecutable` first when present, then sorted siblings.
    package static func find(in gameRoot: SafeDirectory, preferredExecutable: String? = nil) throws -> Data? {
        let entries = try gameRoot.entries()
        var candidates = entries
            .filter { $0.kind == .regular && $0.name.lowercased().hasSuffix(".exe") }
            .map(\.name)
            .sorted { $0.lowercased() < $1.lowercased() }
        if let preferredExecutable, let index = candidates.firstIndex(of: preferredExecutable) {
            candidates.remove(at: index)
            candidates.insert(preferredExecutable, at: 0)
        }
        for name in candidates {
            guard let data = try? gameRoot.read(name, limit: 32 * 1024 * 1024) else { continue }
            if let key = try? extract(from: data) {
                return key
            }
        }
        return nil
    }

    /// Looks for `key.fkey` under `gameData`, `gameData/DLL`, `gameRoot`, or `gameRoot/DLL`.
    package static func findKeyFile(gameData: SafeDirectory, gameRoot: SafeDirectory? = nil) -> Data? {
        let roots = gameRoot.map { [gameData, $0] } ?? [gameData]
        for root in roots {
            for relative in ["key.fkey", "DLL/key.fkey"] {
                if let data = try? root.read(relative, limit: 1024 * 1024) {
                    return data
                }
            }
        }
        return nil
    }
}
