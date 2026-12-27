import Foundation

enum SaveImageGenerators {
    struct Record: Encodable, Sendable {
        let decodedOffset: Int
        let version: Int32
        let rawFlagsAt1C: [UInt8]
        let rawWordsAt04: [UInt32]
        let rawWordsAt24: [UInt32]
        let rawByteAt1F: UInt8?
        let rawWordAt20: UInt32?
        let generatorInputsAt10: [Float?]
        let generatorOutputsAt24: [Float?]
    }

    static func skip(_ bytes: UnsafeRawBufferPointer, take: (Int) throws -> Int,
                     visit: ((Record) -> Void)? = nil) throws {
        let start = try take(8)
        guard bytes[start..<(start + 8)].elementsEqual("vgene\0\0\0".utf8) else {
            throw ResourceError.rejected("invalid_image_generator_tag")
        }
        let version = Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: try take(4), as: Int32.self))
        guard (1...3).contains(version) else { throw ResourceError.rejected("unsupported_image_generator_version") }
        let body = try take(version == 3 ? 44 : version == 2 ? 40 : 39)
        if let visit {
            func word(_ offset: Int) -> UInt32 {
                UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: body + offset, as: UInt32.self))
            }
            func finiteFloat(_ offset: Int) -> Float? {
                let value = Float(bitPattern: word(offset))
                return value.isFinite ? value : nil
            }
            // 0x5a6118 reads +0x10…+0x18 as Single and writes results to +0x24…+0x2c.
            visit(.init(decodedOffset: start, version: version,
                        rawFlagsAt1C: Array(bytes[body..<(body + 3)]),
                        rawWordsAt04: (0..<6).map { word(3 + $0 * 4) },
                        rawWordsAt24: (0..<3).map { word(27 + $0 * 4) },
                        rawByteAt1F: version >= 2 ? bytes[body + 39] : nil,
                        rawWordAt20: version >= 3 ? word(40) : nil,
                        generatorInputsAt10: (0..<3).map { finiteFloat(15 + $0 * 4) },
                        generatorOutputsAt24: (0..<3).map { finiteFloat(27 + $0 * 4) }))
        }
    }

    static func skipGroup(_ bytes: UnsafeRawBufferPointer, take: (Int) throws -> Int,
                          visit: ((Record) -> Void)? = nil,
                          visitGroup: ((Range<Int>, [Record]) -> Void)? = nil) throws {
        let length = Int(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: try take(2), as: Int16.self))) * 2
        let start = try take(length)
        guard let descriptor = String(data: Data(bytes[start..<(start + length)]), encoding: .utf16LittleEndian) else {
            throw ResourceError.rejected("invalid_generator_group_encoding")
        }
        if descriptor.isEmpty { visitGroup?(start..<start, []); return }
        let delimiters = Set("()[]{}\"/".utf8)
        var records: [Record] = []
        for field in descriptor.split(separator: "\\", omittingEmptySubsequences: false) {
            guard !field.isEmpty, field.utf8.allSatisfy({ (33...126).contains($0) && !delimiters.contains($0) }) else {
                throw ResourceError.rejected("generator_group_descriptor_unparsed")
            }
            try skip(bytes, take: take, visit: { record in
                visit?(record)
                if visitGroup != nil { records.append(record) }
            })
        }
        visitGroup?(start..<(start + length), records)
    }
}
