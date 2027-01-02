import CoreFoundation
import CoreGraphics
import Foundation
import ImageIO
import MangekyouCore

/// Pure-Swift read-only parser for QLIE `abmp10`/`abmp11`/`abmp12` containers.
/// Outer container layout reference: morkt/GARbro (`ArcFormats/Qlie`, MIT License).
enum AbmpContainerParser {
    static let maxContainerBytes = 32 * 1024 * 1024
    static let maxMemberBytes = 32 * 1024 * 1024
    static let maxTotalBytes = 64 * 1024 * 1024
    static let maxMembers = 4096
    static let maxDepth = 4
    static let maxPixels = 64 * 1024 * 1024
    static let maxImoaviPixels = 128_000_000

    static let cp932 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(0x0420))

    struct AnchorInfo: Sendable {
        let originalTypeCode: UInt8
        let rawWords: [UInt32]
        let nestedSurfaceFlag: UInt8?
    }

    struct ParsedMember: Sendable {
        let name: String
        let tag: String
        let typeCode: UInt8?
        let rawOffset: Int
        let rawLength: Int
        let rawSHA256: String
        let compressed: Bool
        let decoded: Data
        let decodedSHA256: String
        let format: String
        let imageSlot: Int?
        let anchorInfo: AnchorInfo?
        let width: Int?
        let height: Int?
        let contentVerified: Bool
        let dpngVerified: Bool
        let imoaviVerified: Bool
        let imoaviFrames: [ImageMemberRecipe.FrameReference]?
        let metadata: AbmpMotionMetadata?
        let nested: ParsedContainer?
    }

    struct ParsedContainer: Sendable {
        let signature: String
        let containerSHA256: String
        let members: [ParsedMember]
        let hasErrors: Bool
    }

    final class Budget {
        var total = 0
        var members = 0

        func claim(_ raw: Data) throws -> Int {
            let expected: Int
            if raw.starts(with: Data([0x31, 0x50, 0x43, 0xFF])) {
                guard raw.count >= 12 else { throw ResourceError.rejected("abmp_short_compressed_member") }
                expected = Int(AbmpBytes.u32(raw, 8))
            } else {
                expected = raw.count
            }
            guard expected <= AbmpContainerParser.maxMemberBytes else {
                throw ResourceError.rejected("abmp_member_size_limit")
            }
            guard total <= AbmpContainerParser.maxTotalBytes - expected else {
                throw ResourceError.rejected("abmp_total_size_limit")
            }
            guard members < AbmpContainerParser.maxMembers else {
                throw ResourceError.rejected("abmp_member_count_limit")
            }
            total += expected
            members += 1
            return expected
        }
    }

    static func isAbmp(_ data: Data) -> Bool {
        guard data.count >= 16 else { return false }
        let tag = AbmpBytes.tagString(data, 0)
        return tag == "abmp10" || tag == "abmp11" || tag == "abmp12"
    }

    private struct Reader {
        let data: Data
        var cursor: Int

        var remaining: Int { data.count - cursor }

        mutating func readTag() throws -> String {
            guard cursor + 16 <= data.count else { throw ResourceError.rejected("abmp_truncated_tag") }
            let value = AbmpBytes.tagString(data, cursor)
            cursor += 16
            return value
        }

        mutating func readBytes(_ count: Int) throws -> Data {
            guard count >= 0, count <= data.count - cursor else {
                throw ResourceError.rejected("abmp_truncated_bytes")
            }
            let start = data.startIndex + cursor
            cursor += count
            return data.subdata(in: start..<(start + count))
        }

        mutating func readU8() throws -> UInt8 {
            guard cursor + 1 <= data.count else { throw ResourceError.rejected("abmp_truncated_u8") }
            let value = data[data.startIndex + cursor]
            cursor += 1
            return value
        }

        mutating func readU16() throws -> Int {
            guard cursor + 2 <= data.count else { throw ResourceError.rejected("abmp_truncated_u16") }
            let value = Int(AbmpBytes.u16(data, cursor))
            cursor += 2
            return value
        }

        mutating func readU32() throws -> UInt32 {
            guard cursor + 4 <= data.count else { throw ResourceError.rejected("abmp_truncated_u32") }
            let value = AbmpBytes.u32(data, cursor)
            cursor += 4
            return value
        }

        mutating func readCP932(_ length: Int) throws -> String {
            let bytes = try readBytes(length)
            return String(data: bytes, encoding: AbmpContainerParser.cp932) ?? ""
        }

        mutating func readUTF16LE(_ units: Int) throws -> String {
            let bytes = try readBytes(units * 2)
            return String(data: bytes, encoding: .utf16LittleEndian) ?? ""
        }
    }

    static func parse(_ data: Data,
                      budget: Budget = Budget(),
                      depth: Int = 0,
                      includeExtendedValues: Bool = true) throws -> ParsedContainer {
        let containerSHA = ImageMemberRecipe.digest(data)
        let signature = data.count >= 16 ? AbmpBytes.tagString(data, 0) : ""
        guard depth < maxDepth else {
            return ParsedContainer(signature: signature, containerSHA256: containerSHA, members: [], hasErrors: true)
        }
        let sizeLimit = depth == 0 ? maxContainerBytes : maxMemberBytes
        guard data.count <= sizeLimit, isAbmp(data) else {
            return ParsedContainer(signature: signature, containerSHA256: containerSHA, members: [], hasErrors: true)
        }

        var reader = Reader(data: data, cursor: 16)
        var members: [ParsedMember] = []
        var hasErrors = false
        var imageIndex = -1
        var dataIndex = 0
        var soundIndex = 0

        func decodeMember(_ raw: Data, expected: Int) throws -> Data {
            if raw.starts(with: Data([0x31, 0x50, 0x43, 0xFF])) {
                if expected == 0 { return Data() }
                let decoded = try SaveBPE.decode(raw)
                guard decoded.count == expected else {
                    throw ResourceError.rejected("abmp_member_decoded_size_mismatch")
                }
                return decoded
            }
            return raw
        }

        func appendMember(rawName: String,
                          fallback: String,
                          tag: String,
                          typeCode: UInt8?,
                          rawOffset: Int,
                          rawLength: Int,
                          imageSlot: Int?,
                          anchorInfo: AnchorInfo?,
                          isSound: Bool) throws {
            guard rawOffset >= 0, rawLength <= data.count - rawOffset else {
                throw ResourceError.rejected("abmp_member_bounds")
            }
            let raw = data.subdata(in: (data.startIndex + rawOffset)..<(data.startIndex + rawOffset + rawLength))
            let expected = try budget.claim(raw)
            let decoded = try decodeMember(raw, expected: expected)
            let compressed = raw.starts(with: Data([0x31, 0x50, 0x43, 0xFF]))
            let format = detectFormat(decoded)
            let name = resolveMemberName(
                rawName: rawName,
                fallback: fallback,
                format: format,
                typeCode: typeCode,
                isSound: isSound
            )
            let rawSHA = ImageMemberRecipe.digest(raw)
            let decodedSHA = ImageMemberRecipe.digest(decoded)

            var width: Int?
            var height: Int?
            var contentVerified = false
            var dpngVerified = false
            var imoaviVerified = false
            var imoaviFrames: [ImageMemberRecipe.FrameReference]?
            var metadata: AbmpMotionMetadata?
            var nested: ParsedContainer?

            if includeExtendedValues && name == "data_000.bin" {
                metadata = AbmpMotionParser.parseMetadata(
                    tag: tag,
                    decoded: decoded,
                    containerSHA: containerSHA
                )
            }

            if format == "DPNG" {
                if let dpng = try? DPNGDescriptor.parse(decoded) {
                    width = dpng.width
                    height = dpng.height
                    dpngVerified = true
                }
            } else if format == "PNG" || format == "JPEG" || format == "BMP" {
                if let dims = verifiedImageDimensions(decoded) {
                    width = dims.width
                    height = dims.height
                    contentVerified = true
                }
            } else if format == "IMOAVI" && includeExtendedValues {
                let titleHolds = containerSHA == FirstTitleIntro.digest && imageSlot == 0
                if let parsed = try? parseImoavi(decoded, allowFrameHolds: titleHolds) {
                    width = parsed.width
                    height = parsed.height
                    imoaviVerified = true
                    imoaviFrames = parsed.frames
                }
            } else if isAbmp(decoded) {
                let directChild = anchorInfo?.nestedSurfaceFlag == 0
                let legacyParticle = isLegacyParticleChild(
                    parentSHA: containerSHA,
                    imageSlot: imageSlot,
                    typeCode: anchorInfo?.originalTypeCode,
                    childSHA: decodedSHA
                )
                let child = try parse(
                    decoded,
                    budget: budget,
                    depth: depth + 1,
                    includeExtendedValues: includeExtendedValues && !compressed && (directChild || legacyParticle)
                )
                nested = child
                if child.hasErrors { hasErrors = true }
            }

            members.append(ParsedMember(
                name: name,
                tag: tag,
                typeCode: typeCode,
                rawOffset: rawOffset,
                rawLength: rawLength,
                rawSHA256: rawSHA,
                compressed: compressed,
                decoded: decoded,
                decodedSHA256: decodedSHA,
                format: format,
                imageSlot: imageSlot,
                anchorInfo: anchorInfo,
                width: width,
                height: height,
                contentVerified: contentVerified,
                dpngVerified: dpngVerified,
                imoaviVerified: imoaviVerified,
                imoaviFrames: imoaviFrames,
                metadata: metadata,
                nested: nested
            ))
        }

        do {
            while reader.cursor < data.count {
                let tag = try reader.readTag()
                if tag.hasPrefix("abdata") {
                    let size = Int(try reader.readU32())
                    let offset = reader.cursor
                    _ = try reader.readBytes(size)
                    let fallback = String(format: "data_%03d.bin", dataIndex)
                    dataIndex += 1
                    try appendMember(
                        rawName: "",
                        fallback: fallback,
                        tag: tag,
                        typeCode: nil,
                        rawOffset: offset,
                        rawLength: size,
                        imageSlot: nil,
                        anchorInfo: nil,
                        isSound: false
                    )
                } else if tag == "abimage10" {
                    let count = Int(try reader.readU8())
                    for _ in 0..<count {
                        let imgTag = try reader.readTag()
                        guard imgTag.hasPrefix("abimgdat") else {
                            throw ResourceError.rejected("abmp_unexpected_image_tag:\(imgTag)")
                        }
                        imageIndex += 1
                        let slot = imageIndex
                        let parsed = try parseResourceEntry(
                            tag: imgTag,
                            reader: &reader,
                            includeExtendedValues: includeExtendedValues
                        )
                        if parsed.hasPayload {
                            let size = Int(try reader.readU32())
                            let offset = reader.cursor
                            _ = try reader.readBytes(size)
                            if size > 0 {
                                let fallback = String(format: "image_%03d", slot)
                                try appendMember(
                                    rawName: parsed.name,
                                    fallback: fallback,
                                    tag: imgTag,
                                    typeCode: parsed.typeCode,
                                    rawOffset: offset,
                                    rawLength: size,
                                    imageSlot: slot,
                                    anchorInfo: parsed.anchorInfo,
                                    isSound: false
                                )
                            }
                        }
                    }
                } else if tag == "absound10" {
                    let count = Int(try reader.readU8())
                    for _ in 0..<count {
                        let sndTag = try reader.readTag()
                        guard sndTag.hasPrefix("absnddat") else {
                            throw ResourceError.rejected("abmp_unexpected_sound_tag:\(sndTag)")
                        }
                        let parsed = try parseSoundEntry(tag: sndTag, reader: &reader)
                        if parsed.hasPayload {
                            let size = Int(try reader.readU32())
                            let offset = reader.cursor
                            _ = try reader.readBytes(size)
                            let fallback = String(format: "sound_%03d", soundIndex)
                            soundIndex += 1
                            if size > 0 {
                                try appendMember(
                                    rawName: parsed.name,
                                    fallback: fallback,
                                    tag: sndTag,
                                    typeCode: parsed.typeCode,
                                    rawOffset: offset,
                                    rawLength: size,
                                    imageSlot: nil,
                                    anchorInfo: nil,
                                    isSound: true
                                )
                            }
                        }
                    }
                } else {
                    throw ResourceError.rejected("abmp_unknown_tag:\(tag)")
                }
            }
        } catch {
            hasErrors = true
        }

        return ParsedContainer(
            signature: signature,
            containerSHA256: containerSHA,
            members: members,
            hasErrors: hasErrors
        )
    }

    private struct EntryHeader {
        let name: String
        let typeCode: UInt8?
        let hasPayload: Bool
        let anchorInfo: AnchorInfo?
    }

    private static func parseResourceEntry(
        tag: String,
        reader: inout Reader,
        includeExtendedValues: Bool
    ) throws -> EntryHeader {
        switch tag {
        case "abimgdat10", "abimgdat11", "abimgdat12":
            let nameLen = try reader.readU16()
            let name = try reader.readCP932(nameLen)
            if tag != "abimgdat10" {
                let secondNameLength = try reader.readU16()
                _ = try reader.readBytes(secondNameLength)
            }
            let typeCode = try reader.readU8()
            // The indexed recipe gives versions 10 and 11 implicit zero offsets.
            // Version 12 has no verified anchor profile.
            let anchor = includeExtendedValues && tag != "abimgdat12"
                ? AnchorInfo(originalTypeCode: typeCode, rawWords: [0, 0, 0], nestedSurfaceFlag: nil)
                : nil
            return EntryHeader(name: name, typeCode: typeCode, hasPayload: true, anchorInfo: anchor)
        case "abimgdat13":
            let name1Len = try reader.readU16()
            let name1 = try reader.readCP932(name1Len)
            let name2Len = try reader.readU16()
            _ = try reader.readBytes(name2Len)
            let fieldsStart = reader.cursor
            let typeCode = try reader.readU8()
            let w0 = try reader.readU32()
            let w1 = try reader.readU32()
            let w2 = try reader.readU32()
            let anchor: AnchorInfo? = includeExtendedValues && reader.cursor == fieldsStart + 13
                ? AnchorInfo(originalTypeCode: typeCode, rawWords: [w0, w1, w2], nestedSurfaceFlag: nil)
                : nil
            return EntryHeader(name: name1, typeCode: typeCode, hasPayload: true, anchorInfo: anchor)
        case "abimgdat14":
            let name1Len = try reader.readU16()
            let name1 = try reader.readCP932(name1Len)
            let name2Len = try reader.readU16()
            _ = try reader.readBytes(name2Len)
            let fieldsStart = reader.cursor
            let typeCode = try reader.readU8()
            let w0 = try reader.readU32()
            let w1 = try reader.readU32()
            let w2 = try reader.readU32()
            _ = try reader.readBytes(64)
            let anchor: AnchorInfo? = includeExtendedValues && reader.cursor == fieldsStart + 77
                ? AnchorInfo(originalTypeCode: typeCode, rawWords: [w0, w1, w2], nestedSurfaceFlag: nil)
                : nil
            return EntryHeader(name: name1, typeCode: typeCode, hasPayload: true, anchorInfo: anchor)
        case "abimgdat15":
            let version = try reader.readU32()
            guard version == 1 || version == 2 else {
                throw ResourceError.rejected("abimgdat15_unsupported_version:\(version)")
            }
            let name1Units = try reader.readU16()
            let name1 = try reader.readUTF16LE(name1Units)
            let name2Len = try reader.readU16()
            _ = try reader.readBytes(name2Len)
            let fieldsStart = reader.cursor
            let typeCode = try reader.readU8()
            let w0 = try reader.readU32()
            let w1 = try reader.readU32()
            let w2 = try reader.readU32()
            let extraZeroBytes: Data
            if version == 2 {
                extraZeroBytes = try reader.readBytes(12)
            } else {
                extraZeroBytes = Data()
            }
            let nestedFlag = try reader.readU8()
            _ = try reader.readU32()
            let extraCount = version == 2 ? 12 : 0
            let zerosOK = version == 1 || extraZeroBytes.allSatisfy { $0 == 0 }
            let anchor: AnchorInfo? = includeExtendedValues && reader.cursor == fieldsStart + 18 + extraCount && zerosOK
                ? AnchorInfo(
                    originalTypeCode: typeCode,
                    rawWords: [w0, w1, w2],
                    nestedSurfaceFlag: typeCode == 6 ? nestedFlag : nil
                )
                : nil
            return EntryHeader(name: name1, typeCode: typeCode, hasPayload: true, anchorInfo: anchor)
        default:
            throw ResourceError.rejected("abmp_unsupported_image_tag:\(tag)")
        }
    }

    private static let emptySoundTail = Data([
        0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x01, 0x00, 0x00, 0x00, 0x00,
    ])
    private static let paddedSoundTag12 = Data("absnddat12".utf8) + Data(repeating: 0, count: 6)

    private static func parseSoundEntry(
        tag: String,
        reader: inout Reader
    ) throws -> EntryHeader {
        if tag == "absnddat12" {
            let remaining = reader.data.subdata(in: (reader.data.startIndex + reader.cursor)..<reader.data.endIndex)
            if remaining.starts(with: emptySoundTail) {
                let rest = remaining.dropFirst(emptySoundTail.count)
                let slot = paddedSoundTag12 + emptySoundTail
                var valid = rest.count.isMultiple(of: slot.count)
                if valid {
                    var idx = rest.startIndex
                    while idx < rest.endIndex {
                        if !rest[idx..<(idx + slot.count)].elementsEqual(slot) {
                            valid = false
                            break
                        }
                        idx += slot.count
                    }
                }
                if valid {
                    reader.cursor += emptySoundTail.count
                    return EntryHeader(name: "", typeCode: nil, hasPayload: false, anchorInfo: nil)
                }
            }
        }
        switch tag {
        case "absnddat10":
            let nameLen = try reader.readU16()
            let name = try reader.readCP932(nameLen)
            let typeCode = try reader.readU8()
            return EntryHeader(name: name, typeCode: typeCode, hasPayload: true, anchorInfo: nil)
        case "absnddat11":
            let name1Len = try reader.readU16()
            let name1 = try reader.readCP932(name1Len)
            let name2Len = try reader.readU16()
            _ = try reader.readBytes(name2Len)
            let typeCode = try reader.readU8()
            return EntryHeader(name: name1, typeCode: typeCode, hasPayload: true, anchorInfo: nil)
        case "absnddat12":
            let version = try reader.readU32()
            guard version == 1 else {
                throw ResourceError.rejected("absnddat12_unsupported_version:\(version)")
            }
            let uniUnits = try reader.readU16()
            let uniName = try reader.readUTF16LE(uniUnits)
            let legacyLen = try reader.readU16()
            let legacyName = try reader.readCP932(legacyLen)
            let typeCode = try reader.readU8()
            return EntryHeader(
                name: uniName.isEmpty ? legacyName : uniName,
                typeCode: typeCode,
                hasPayload: true,
                anchorInfo: nil
            )
        default:
            throw ResourceError.rejected("abmp_unsupported_sound_tag:\(tag)")
        }
    }

    static func isLegacyParticleChild(parentSHA: String,
                                      imageSlot: Int?,
                                      typeCode: UInt8?,
                                      childSHA: String) -> Bool {
        guard imageSlot == 0, typeCode == 6 else { return false }
        let pairA = (
            "a5f0fb4e66b1f91d0c59d19e3117a7b174dd2a51fdcd690038425b544e38367b",
            "e06429d83f0dd72c7c1d1df3d1b928cae2ef6b9a83020a77f9f69b1d60a54616"
        )
        let pairB = (
            "03128957ebe27935b7189549f42e8300e4184c8bb72ee38b0bf948b5c80c3bbc",
            "72a5a31367f6dc79502788d5137b9910f0b17dbdd4d47411b2d9f0090f5b102b"
        )
        return (parentSHA, childSHA) == pairA || (parentSHA, childSHA) == pairB
    }

    static func detectFormat(_ data: Data) -> String {
        if data.starts(with: Data("IMOAVI".utf8)) { return "IMOAVI" }
        if data.starts(with: Data("OggS".utf8)) { return "Ogg" }
        if isAbmp(data) { return "ABMP" }
        return InventoryScanner.signature(data)
    }

    private static func resolveMemberName(rawName: String,
                                          fallback: String,
                                          format: String,
                                          typeCode: UInt8?,
                                          isSound: Bool) -> String {
        if rawName.isEmpty { return fallback }
        let lower = rawName.lowercased()
        let ext: String
        switch format {
        case "PNG": ext = ".png"
        case "JPEG": ext = ".jpg"
        case "BMP": ext = ".bmp"
        case "Ogg": ext = (isSound && typeCode != 7) ? ".ogg" : ".ogv"
        case "IMOAVI": ext = ".imoavi"
        case "DPNG": ext = ".dpng"
        case "ABMP": ext = ".b"
        default: ext = ""
        }
        if ext.isEmpty || lower.hasSuffix(ext) { return rawName }
        if format == "JPEG" && lower.hasSuffix(".jpeg") { return rawName }
        return rawName + ext
    }

    private static func verifiedImageDimensions(_ data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0,
              Int64(width) * Int64(height) <= Int64(maxPixels),
              CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else {
            return nil
        }
        return (width, height)
    }

    static func parseImoavi(_ data: Data, allowFrameHolds: Bool = false) throws -> (
        width: Int,
        height: Int,
        frames: [ImageMemberRecipe.FrameReference]
    ) {
        guard data.count >= 64,
              data.starts(with: Data("IMOAVI".utf8)),
              AbmpBytes.ascii(data, 12, 5) == "SOUND",
              AbmpBytes.ascii(data, 32, 5) == "MOVIE" else {
            throw ResourceError.rejected("imoavi_header_invalid")
        }
        let soundBytes = Int(AbmpBytes.u32(data, 28))
        let frameCount = Int(AbmpBytes.u32(data, 48))
        let headerWidth = Int(AbmpBytes.u32(data, 52))
        let headerHeight = Int(AbmpBytes.u32(data, 56))
        guard (1...255).contains(frameCount),
              soundBytes >= 0,
              64 + soundBytes <= data.count else {
            throw ResourceError.rejected("imoavi_frame_count")
        }
        var cursor = 64 + soundBytes
        var frames: [ImageMemberRecipe.FrameReference] = []
        frames.reserveCapacity(frameCount)
        var totalPixels: Int64 = 0
        var width = 0
        var height = 0

        for frameIndex in 0..<frameCount {
            guard cursor + 28 <= data.count else { throw ResourceError.rejected("imoavi_truncated_frame") }
            let recordSize = Int(AbmpBytes.u32(data, cursor))
            let payloadSize = Int(AbmpBytes.u32(data, cursor + 20))
            let jpegOffset = cursor + 28
            // FirstTitleIntro maps 117 display positions to 112 JPEGs. A
            // hold advances the slot, but contributes no new JPEG range.
            if allowFrameHolds, payloadSize == 0, recordSize == 28, !frames.isEmpty {
                cursor = jpegOffset
                continue
            }
            guard payloadSize > 0,
                  jpegOffset <= data.count,
                  payloadSize <= data.count - jpegOffset else {
                throw ResourceError.rejected("imoavi_frame_bounds")
            }
            if frameIndex + 1 < frameCount {
                guard recordSize >= 28 + payloadSize,
                      recordSize <= data.count - cursor else {
                    throw ResourceError.rejected("imoavi_frame_bounds")
                }
            }
            let jpeg = data.subdata(in: (data.startIndex + jpegOffset)..<(data.startIndex + jpegOffset + payloadSize))
            guard InventoryScanner.signature(jpeg) == "JPEG",
                  let dims = verifiedImageDimensions(jpeg) else {
                throw ResourceError.rejected("imoavi_frame_decode_failed")
            }
            if width == 0 {
                width = dims.width
                height = dims.height
            } else if dims.width != width || dims.height != height {
                throw ResourceError.rejected("imoavi_frame_dimensions_mismatch")
            }
            totalPixels += Int64(dims.width) * Int64(dims.height)
            guard totalPixels <= Int64(maxImoaviPixels) else {
                throw ResourceError.rejected("imoavi_pixel_budget")
            }
            frames.append(ImageMemberRecipe.FrameReference(
                offset: jpegOffset,
                length: payloadSize,
                sha256: ImageMemberRecipe.digest(jpeg)
            ))
            if frameIndex + 1 < frameCount {
                cursor += recordSize
            } else {
                cursor = jpegOffset + payloadSize
            }
        }

        if width == 0 {
            width = headerWidth
            height = headerHeight
        }
        guard (1...8192).contains(width), (1...8192).contains(height) else {
            throw ResourceError.rejected("imoavi_dimensions_invalid")
        }
        return (width, height, frames)
    }
}

enum AbmpBytes {
    static func u16(_ data: Data, _ offset: Int) -> UInt16 {
        let base = data.startIndex + offset
        return UInt16(data[base]) | (UInt16(data[base + 1]) << 8)
    }

    static func i16(_ data: Data, _ offset: Int) -> Int16 {
        Int16(bitPattern: u16(data, offset))
    }

    static func u32(_ data: Data, _ offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return UInt32(data[base])
            | (UInt32(data[base + 1]) << 8)
            | (UInt32(data[base + 2]) << 16)
            | (UInt32(data[base + 3]) << 24)
    }

    static func i32(_ data: Data, _ offset: Int) -> Int32 {
        Int32(bitPattern: u32(data, offset))
    }

    static func tagString(_ data: Data, _ offset: Int) -> String {
        let start = data.startIndex + offset
        let slice = data[start..<(start + 16)]
        let prefix = slice.prefix { $0 != 0 }
        return String(bytes: prefix, encoding: .ascii) ?? ""
    }

    static func ascii(_ data: Data, _ offset: Int, _ length: Int) -> String {
        let start = data.startIndex + offset
        guard offset >= 0, length <= data.count - offset else { return "" }
        return String(bytes: data[start..<(start + length)], encoding: .ascii) ?? ""
    }

    static func containsSubdata(_ data: Data, _ needle: Data) -> Bool {
        data.range(of: needle) != nil
    }

    static func findAll(_ data: Data, _ needle: Data, from start: Int = 0) -> [Int] {
        guard !needle.isEmpty, start >= 0, start < data.count else { return [] }
        var result: [Int] = []
        var pos = data.startIndex + start
        while pos < data.endIndex, let range = data.range(of: needle, in: pos..<data.endIndex) {
            result.append(range.lowerBound - data.startIndex)
            pos = range.upperBound
        }
        return result
    }
}
