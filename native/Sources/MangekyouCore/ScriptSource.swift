import Foundation
import CoreFoundation
import CryptoKit

private enum LowercaseHex {
    static let digits = Array("0123456789abcdef".utf8)
}

public extension Data {
    var sha256Hex: String {
        var output = [UInt8]()
        output.reserveCapacity(64)
        for byte in SHA256.hash(data: self) {
            output.append(LowercaseHex.digits[Int(byte >> 4)])
            output.append(LowercaseHex.digits[Int(byte & 15)])
        }
        return String(decoding: output, as: UTF8.self)
    }
}

public struct ScriptLocation: Encodable, Sendable, Hashable {
    public let sourceFile: String
    public let sourceSHA256: String
    public let byteOffset: Int
    public let byteLength: Int
    public let rangeSHA256: String
    public let lineNumber: Int

    package init(sourceFile: String, sourceSHA256: String, byteOffset: Int, byteLength: Int,
                 rangeSHA256: String, lineNumber: Int) {
        self.sourceFile = sourceFile
        self.sourceSHA256 = sourceSHA256
        self.byteOffset = byteOffset
        self.byteLength = byteLength
        self.rangeSHA256 = rangeSHA256
        self.lineNumber = lineNumber
    }
}

public struct ScriptScalar: Sendable {
    public let value: Unicode.Scalar
    public let bytes: Range<Int>
}

/// Original scalar-to-byte boundaries, never obtained by re-encoding CP932 text.
public struct ScriptSource: Sendable {
    public let relativePath: String
    public let data: Data
    public let sha256: String
    public let encoding: String
    public let encodingStatus: EvidenceStatus
    public let bomBytes: Int
    public let scalars: [ScriptScalar]
    public var decodedText: String { String(String.UnicodeScalarView(scalars.map(\.value))) }

    public init(data: Data, relativePath: String) throws {
        _ = try SafeDirectory.components(relativePath)
        guard data.count <= 16 * 1024 * 1024 else { throw ResourceError.rejected("script_source_byte_limit") }
        // Scalar and location ranges use zero-based offsets within the script.
        self.data = data.startIndex == 0 ? data : Data(data)
        self.relativePath = relativePath
        sha256 = data.sha256Hex
        let bytes = Array(data)
        // This edition replaces seven font values with a GBK name in an
        // otherwise CP932 file. The longer slots retain bytes after a NUL.
        let patchedFonts = relativePath == "GameData/System/config.txt"
            && sha256 == SecondTitleProfile.configSHA256
        if data.starts(with: [0xff,0xfe]) { encoding = "utf-16-le"; bomBytes = 2 }
        else if data.starts(with: [0xfe,0xff]) { encoding = "utf-16-be"; bomBytes = 2 }
        else if data.starts(with: [0xef,0xbb,0xbf]) { encoding = "utf-8"; bomBytes = 3 }
        else { encoding = patchedFonts ? "cp932+gbk-fonts" : "cp932"; bomBytes = 0 }
        encodingStatus = bomBytes == 0 ? .inferred : .verified
        scalars = try Self.decodeScalars(bytes: bytes, encoding: encoding, bomBytes: bomBytes,
                                         allowGB18030Fallback: relativePath == "GameData/System/config.txt")
    }

    private static func decodeScalars(bytes: [UInt8], encoding: String, bomBytes: Int,
                                      allowGB18030Fallback: Bool) throws -> [ScriptScalar] {
        var output: [ScriptScalar] = [], offset = bomBytes
        var lineStartIndex = 0, lineStartOffset = bomBytes
        let clock = ContinuousClock(), started = ContinuousClock.now
        let dosJapanese = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(0x0420))
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        let littleEndian = bytes.starts(with: [0xff, 0xfe])
        var cache: [UInt16: Unicode.Scalar] = [:]
        let patchedFonts = encoding == "cp932+gbk-fonts"
        var usingGB18030Line = false
        while offset < bytes.count {
            if output.count % 4096 == 0 {
                guard !Task.isCancelled else { throw ResourceError.rejected("script_decode_cancelled") }
                guard clock.now - started < .seconds(10) else { throw ResourceError.rejected("script_decode_time_limit") }
            }
            let start = offset
            let scalar: Unicode.Scalar
            if patchedFonts, bytes[offset...].starts(with: [0xba, 0xda, 0xcc, 0xe5]) {
                output.append(ScriptScalar(value: "黑", bytes: offset..<offset+2))
                output.append(ScriptScalar(value: "体", bytes: offset+2..<offset+4))
                offset += 4
                if offset < bytes.count, bytes[offset] == 0 {
                    while offset < bytes.count, bytes[offset] != 13, bytes[offset] != 10 { offset += 1 }
                }
                continue
            }
            if encoding.hasPrefix("utf-16") {
                func unit(_ at: Int) throws -> UInt16 {
                    guard at < bytes.count - 1 else { throw ResourceError.rejected("odd_utf16_length") }
                    return littleEndian ? UInt16(bytes[at]) | UInt16(bytes[at+1]) << 8 : UInt16(bytes[at]) << 8 | UInt16(bytes[at+1])
                }
                let first = try unit(offset); offset += 2
                var value = UInt32(first)
                if (0xd800...0xdbff).contains(first) {
                    let second = try unit(offset)
                    guard (0xdc00...0xdfff).contains(second) else { throw ResourceError.rejected("invalid_utf16_surrogate") }
                    value = 0x10000 + (UInt32(first) - 0xd800) * 1024 + UInt32(second) - 0xdc00; offset += 2
                } else if (0xdc00...0xdfff).contains(first) { throw ResourceError.rejected("unpaired_utf16_surrogate") }
                guard let converted = Unicode.Scalar(value) else { throw ResourceError.rejected("invalid_unicode_scalar") }
                scalar = converted
            } else if encoding == "utf-8" {
                let first = bytes[offset]
                let length = first < 0x80 ? 1 : (0xc2...0xdf).contains(first) ? 2 : (0xe0...0xef).contains(first) ? 3 : (0xf0...0xf4).contains(first) ? 4 : 0
                guard length > 0, length <= bytes.count - offset,
                      let string = String(data: Data(bytes[offset..<offset+length]), encoding: .utf8), string.unicodeScalars.count == 1,
                      let converted = string.unicodeScalars.first else { throw ResourceError.rejected("invalid_utf8_sequence") }
                scalar = converted; offset += length
            } else if usingGB18030Line {
                let first = bytes[offset]
                let length: Int
                if first < 0x80 { length = 1 }
                else if offset + 1 < bytes.count, (0x81...0xfe).contains(first),
                        (0x30...0x39).contains(bytes[offset + 1]), offset + 3 < bytes.count,
                        (0x81...0xfe).contains(bytes[offset + 2]), (0x30...0x39).contains(bytes[offset + 3]) {
                    length = 4
                } else if (0x81...0xfe).contains(first), offset + 1 < bytes.count,
                          (0x40...0xfe).contains(bytes[offset + 1]), bytes[offset + 1] != 0x7f {
                    length = 2
                } else {
                    throw ResourceError.rejected("invalid_gb18030_config_sequence")
                }
                guard let string = String(data: Data(bytes[offset..<offset + length]), encoding: gb18030),
                      string.unicodeScalars.count == 1, let converted = string.unicodeScalars.first else {
                    throw ResourceError.rejected("undecodable_gb18030_config_character")
                }
                scalar = converted; offset += length
            } else {
                let first = bytes[offset]
                let length = (0x81...0x9f).contains(first) || (0xe0...0xfc).contains(first) ? 2 : 1
                var cp932Error: String?
                if length > bytes.count - offset { cp932Error = "incomplete_cp932_character" }
                else if length == 2 {
                    let last = bytes[offset+1]
                    if !((0x40...0x7e).contains(last) || (0x80...0xfc).contains(last)) {
                        cp932Error = "invalid_cp932_trail_byte"
                    }
                }
                if let cp932Error {
                    if allowGB18030Fallback {
                        output.removeSubrange(lineStartIndex...)
                        offset = lineStartOffset
                        usingGB18030Line = true
                        continue
                    }
                    throw ResourceError.rejected(cp932Error)
                }
                let key = length == 1 ? UInt16(first) : UInt16(first) << 8 | UInt16(bytes[offset+1])
                if let known = cache[key] { scalar = known }
                else {
                    let value: Unicode.Scalar
                    // CP932's five single-byte extensions are absent from Apple's converter.
                    // They are byte-decoding mappings only, not QLIE execution semantics.
                    if length == 1, first == 0x80 { value = Unicode.Scalar(0x80)! }
                    else if length == 1, first == 0xa0 { value = Unicode.Scalar(0xf8f0)! }
                    else if length == 1, first >= 0xfd { value = Unicode.Scalar(0xf8f1 + UInt32(first - 0xfd))! }
                    else {
                        if let string = String(data: Data(bytes[offset..<offset+length]), encoding: dosJapanese),
                           string.unicodeScalars.count == 1, let converted = string.unicodeScalars.first {
                            value = converted
                        } else if allowGB18030Fallback {
                            output.removeSubrange(lineStartIndex...)
                            offset = lineStartOffset
                            usingGB18030Line = true
                            continue
                        } else {
                            throw ResourceError.rejected("undecodable_cp932_character")
                        }
                    }
                    cache[key] = value; scalar = value
                }
                offset += length
            }
            guard scalar.value >= 32 || [9,10,13].contains(scalar.value) else { throw ResourceError.rejected("binary_control_in_script") }
            output.append(ScriptScalar(value: scalar, bytes: start..<offset))
            if scalar == "\n" {
                lineStartIndex = output.count
                lineStartOffset = offset
                usingGB18030Line = false
            }
            guard output.count <= 4_000_000 else { throw ResourceError.rejected("script_scalar_limit") }
        }
        return output
    }

    public func location(_ bytes: Range<Int>, line: Int) -> ScriptLocation {
        ScriptLocation(sourceFile: relativePath, sourceSHA256: sha256, byteOffset: bytes.lowerBound,
            byteLength: bytes.count, rangeSHA256: data.subdata(in: bytes).sha256Hex, lineNumber: line)
    }

    public func string(_ range: Range<Int>) -> String {
        String(String.UnicodeScalarView(scalars[range].map(\.value)))
    }
}

public func asciiLower(_ text: String) -> String {
    let bytes = text.utf8
    guard bytes.contains(where: { (65...90).contains($0) }) else { return text }
    // ASCII bytes cannot occur inside a multibyte UTF-8 scalar.
    return String(decoding: bytes.map { (65...90).contains($0) ? $0 + 32 : $0 }, as: UTF8.self)
}
