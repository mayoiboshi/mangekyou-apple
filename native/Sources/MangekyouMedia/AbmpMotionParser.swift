import Foundation
import MangekyouCore

struct AbmpMotionMetadata: Sendable {
    var memoLines: [String]?
    var extendedKeyMarkersAbsent: Bool?
    var extendedScalarValues: [Int: Int32]?
    var motionNameCandidates: [String]?
    var motionCanvasInputs: ImageMemberRecipe.MotionCanvasInputs?
    var motionDurationInputs: ImageMemberRecipe.MotionDurationInputs?
    var motionUpdateThreshold: ImageMemberRecipe.MotionUpdateThreshold?
    var wideCanvasInputs: ImageMemberRecipe.MotionCanvasInputs?
    var wideDurationInputs: ImageMemberRecipe.MotionDurationInputs?
    var narrowMotions: [NarrowMotion]?
    var wideMotions: [WideMotion]?
    var fifthMotions: [WideMotion]?
}

struct NarrowMotion: Sendable {
    let index: Int
    let layers: [NarrowLayer]
}

struct NarrowLayer: Sendable {
    let rawLayerFlag: UInt8?
    let keyTimeValues: [Int32]?
    let keys: [NarrowKey]
}

struct NarrowKey: Sendable {
    let version: String
    let offset: Int
    let type: Int32
    let blend: Int32
    let sampling: UInt8
    let numbers: [Int32]
    let sourceAreas: [[Int32]]
    let transformFields: [String: Int32]
    let anchorRatioInputs: [Int32]
    let dualTextureRawInputs: ScriptImageRecipe.MotionKey.DualTextureRawInputs
    let type1ColorInputs: [UInt32]?
    let type4ColorInputs: [UInt32]?
    let type11ColorInputs: [Int32]?
    let literalOpacityInput: UInt8?
    let opacityModeInput: UInt8
    let sourceAreaModeInput: UInt8
    let sourceAreaInterpolationFlag: Bool
    let sourceAreaStrengthInput: Int32
    let positionModeInput: UInt8
    let positionStrengthInput: Int32
    let timeControlInputs: [Int32]
    let type20Input: Type20Motion.Input?
    let particleRasterMode: Type20Motion.RasterMode?
    let nestedColorCurve: ScriptImageRecipe.MotionKey.NestedColorCurve?
}

struct WideMotion: Sendable {
    let index: Int
    let layers: [WideLayer]?
}

struct WideLayer: Sendable {
    let rawLayerFlag: UInt8
    let keys: [WideKey]
}

struct WideKey: Sendable {
    let offset: Int
    let time: Int32
    let rawType: Int32
    let sha256: String
    let blend: Int32?
    let sampling: UInt8?
    let textureMode: UInt8?
    let textureNumber: Int32?
    let textureAction: Int32?
    let secondTextureNumber: Int32?
    let childTimeMode: UInt8?
    let childTimeValue: Int32?
    let sourceAreas: [[Int32]]?
    let anchorRatioInputs: [Int32]?
    let transformFields: [String: Int32]?
    let opacityModeInput: UInt8
    let literalOpacityInput: UInt8?
    let timeControlInputs: [Int32]
    let fillColorMode: UInt8?
    let fillCurveStrength: Int32?
    let fillColorFlags: UInt8?
    let fillBlend: UInt8?
    let fillSampling: UInt8?
    let fillTransformWords: [Int32]?
    let fillAdditive: UInt32?
    let fillMultiplier: UInt32?
    let curveMode: UInt8?
    let curveStrength: Int32?
    let positionInterpolationEnabled: Bool
    let literalDrawState: Bool
    let literalDrawStateAtKey: Bool
    let nestedColorCurve: ScriptImageRecipe.MotionKey.NestedColorCurve?
    let nestedMaskMode: UInt32?
    let type20Input: Type20Motion.Input?
    let particleRasterMode: Type20Motion.RasterMode?
}

enum AbmpMotionParser {
    private static let narrowNoNamePrefix = Data([0x06, 0x00]) + Data("NoName".utf8)
    private static let wideNoNamePrefix = Data([0x06, 0x00]) + ("NoName".data(using: .utf16LittleEndian) ?? Data())
    private static let abMotion10Tag = Data("abmotion10".utf8) + Data(repeating: 0, count: 6)
    private static let abMotion11Tag = Data("abmotion11".utf8) + Data(repeating: 0, count: 6)
    private static let abMotion12Tag = Data("abmotion12".utf8) + Data(repeating: 0, count: 6)
    private static let narrowLayers: [Data: (version: String, stride: Int)] = [
        Data("ablayer16".utf8) + Data(repeating: 0, count: 7): ("ablayer16", 145),
        Data("ablayer18".utf8) + Data(repeating: 0, count: 7): ("ablayer18", 162),
        Data("ablayer21".utf8) + Data(repeating: 0, count: 7): ("ablayer21", 440),
    ]
    private static let abLayer22Tag = Data("ablayer22".utf8) + Data(repeating: 0, count: 7)
    private static let abLayer25Tag = Data("ablayer25".utf8) + Data(repeating: 0, count: 7)

    private static let positionCurveKeySHA256: Set<String> = [
        "fe8ac11accd7ea357a773f43ca212d6d4cb7a8cfdb34408d19675df15a5e8bab",
        "8da28900e7ef93a0fa15cbd614922226947e691866dd38ba1e173f261e33fed7",
        "4eeb08c9f90143dd6b435f680c85797271676ee36b0f3606a80cecbd8f8f6190",
        "6a8e2c4c09c237e276491bc04638b38f21c5fa2351e139cb317ab43f0e6efd03",
    ]

    private static let titleMaskScaleKeySHA = "8da28900e7ef93a0fa15cbd614922226947e691866dd38ba1e173f261e33fed7"
    private static let titleLampScaleKeySHAs: Set<String> = [
        "4eeb08c9f90143dd6b435f680c85797271676ee36b0f3606a80cecbd8f8f6190",
        "6a8e2c4c09c237e276491bc04638b38f21c5fa2351e139cb317ab43f0e6efd03",
    ]

    static func parseMetadata(tag: String, decoded: Data, containerSHA: String) -> AbmpMotionMetadata? {
        let narrowHeader = decoded.starts(with: narrowNoNamePrefix)
        let wideHeader = decoded.starts(with: wideNoNamePrefix)
        guard narrowHeader || wideHeader || tag == "abdata15" else { return nil }

        var meta = AbmpMotionMetadata()

        if tag == "abdata15" {
            if let fifth = try? parseFifthMotionLayout(decoded) {
                meta.motionNameCandidates = fifth.names
                meta.fifthMotions = fifth.motions
                meta.motionCanvasInputs = fifth.canvas
            }
        }

        if narrowHeader && tag == "abdata13" && decoded.count >= 34 {
            let version = AbmpBytes.i32(decoded, 8)
            if version == 1 {
                let width = Int(AbmpBytes.i32(decoded, 12))
                let height = Int(AbmpBytes.i32(decoded, 16))
                let duration = AbmpBytes.i32(decoded, 20)
                let loopStart = AbmpBytes.i32(decoded, 24)
                let rawThreshold = AbmpBytes.i32(decoded, 28)
                meta.motionCanvasInputs = ImageMemberRecipe.MotionCanvasInputs(width: width, height: height)
                meta.motionDurationInputs = ImageMemberRecipe.MotionDurationInputs(
                    duration: duration,
                    loopStart: loopStart
                )
                meta.motionUpdateThreshold = ImageMemberRecipe.MotionUpdateThreshold(
                    effectiveValue: max(1, rawThreshold)
                )
            }
        }

        if narrowHeader || wideHeader {
            let hasMarkers = containsExtendedMarkers(decoded)
            meta.extendedKeyMarkersAbsent = !hasMarkers

            if narrowHeader && hasMarkers && decoded.count >= 34 {
                let textSize = Int(AbmpBytes.u16(decoded, 32))
                if 34 + textSize <= decoded.count {
                    let textData = decoded.subdata(in: (decoded.startIndex + 34)..<(decoded.startIndex + 34 + textSize))
                    if let values = parseNarrowExtendedScalars(textData, fullDecoded: decoded) {
                        meta.extendedScalarValues = values
                    }
                }
            }

            if wideHeader && meta.motionNameCandidates != nil && hasMarkers && decoded.count >= 32 {
                let units = Int(AbmpBytes.u16(decoded, 30))
                let textEnd = 32 + units * 2
                if textEnd <= decoded.count {
                    let textData = decoded.subdata(in: (decoded.startIndex + 32)..<(decoded.startIndex + textEnd))
                    if let text = String(data: textData, encoding: .utf16LittleEndian),
                       let values = parseWideExtendedScalars(text, fullDecoded: decoded) {
                        meta.extendedScalarValues = values
                    }
                }
            }

            let memoOffset = tag == "abdata12" ? 24 : 32
            if narrowHeader && decoded.count >= memoOffset + 2 {
                let memoSize = Int(AbmpBytes.u16(decoded, memoOffset))
                let start = memoOffset + 2 + memoSize
                if start + 17 <= decoded.count,
                   decoded.subdata(in: (decoded.startIndex + start + 1)..<(decoded.startIndex + start + 17))
                    == abMotion10Tag {
                    // An empty memo is a valid list. Leave missing, oversized or
                    // undecodable metadata absent so the VM can reject it.
                    if (tag == "abdata12" || tag == "abdata13") && memoSize <= 8192 {
                        let begin = decoded.startIndex + memoOffset + 2
                        var end = begin + memoSize
                        while end > begin && decoded[end - 1] == 0 { end -= 1 }
                        if let memo = String(data: decoded[begin..<end], encoding: AbmpContainerParser.cp932) {
                            var lines = memo.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
                            if lines.last?.isEmpty == true { lines.removeLast() }
                            meta.memoLines = lines.map(String.init)
                        }
                    }
                    if let narrow = parseNarrowMotions(decoded, start: start, containerSHA: containerSHA) {
                        meta.motionNameCandidates = narrow.names
                        meta.narrowMotions = narrow.motions
                    }
                }
            }

            if wideHeader && decoded.count >= 40 {
                var countOffset = 40
                if tag == "abdata14" {
                    let version = AbmpBytes.i32(decoded, 14)
                    if version == 1 {
                        let width = Int(AbmpBytes.i32(decoded, 18))
                        let height = Int(AbmpBytes.i32(decoded, 22))
                        let loopStart = AbmpBytes.i32(decoded, 26)
                        let duration = AbmpBytes.i32(decoded, 30)
                        meta.wideDurationInputs = ImageMemberRecipe.MotionDurationInputs(
                            duration: duration,
                            loopStart: loopStart
                        )
                        meta.wideCanvasInputs = ImageMemberRecipe.MotionCanvasInputs(width: width, height: height)
                    }
                    countOffset += 2 * Int(AbmpBytes.u16(decoded, 38))
                }
                let firstMotion = countOffset + 1
                if firstMotion + 16 <= decoded.count,
                   decoded.subdata(in: (decoded.startIndex + firstMotion)..<(decoded.startIndex + firstMotion + 16))
                    == abMotion11Tag {
                    let count = Int(decoded[decoded.startIndex + countOffset])
                    let matches = AbmpBytes.findAll(decoded, abMotion11Tag, from: firstMotion)
                    var names: [String] = []
                    var boundaries: [(start: Int, headerEnd: Int)] = []
                    for start in matches {
                        let offset = start + 16
                        guard offset + 6 <= decoded.count,
                              AbmpBytes.u32(decoded, offset) == 1 else { break }
                        let size = Int(AbmpBytes.u16(decoded, offset + 4)) * 2
                        guard size > 0, size <= 512, offset + 6 + size < decoded.count else { break }
                        let nameBytes = decoded.subdata(
                            in: (decoded.startIndex + offset + 6)..<(decoded.startIndex + offset + 6 + size)
                        )
                        guard let name = String(data: nameBytes, encoding: .utf16LittleEndian) else { break }
                        names.append(name)
                        boundaries.append((start, offset + 6 + size))
                    }
                    if (1...128).contains(count) && names.count == count {
                        meta.motionNameCandidates = names
                        if tag == "abdata14" {
                            var motions: [WideMotion] = []
                            for (index, boundary) in boundaries.enumerated() {
                                let end = index + 1 < count ? boundaries[index + 1].start : decoded.count
                                let layers = parseWideMotionLayers(decoded, headerEnd: boundary.headerEnd, end: end)
                                motions.append(WideMotion(index: index, layers: layers))
                            }
                            meta.wideMotions = motions
                        }
                    }
                }
            }
        }

        return meta
    }

    private static func containsExtendedMarkers(_ data: Data) -> Bool {
        let lowerASCII = data.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 }
        let lower = Data(lowerASCII)
        let prefixes = ["*rep[", "*value["]
        for prefix in prefixes {
            if lower.range(of: Data(prefix.utf8)) != nil { return true }
            if let wide = prefix.data(using: .utf16LittleEndian), lower.range(of: wide) != nil { return true }
        }
        return false
    }

    private static func parseNarrowExtendedScalars(_ textData: Data, fullDecoded: Data) -> [Int: Int32]? {
        let lowerASCII = Data(fullDecoded.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 })
        for prefix in ["*rep[", "*value["] {
            if let wide = prefix.data(using: .utf16LittleEndian), lowerASCII.range(of: wide) != nil {
                return nil
            }
        }
        guard let text = String(data: textData, encoding: .ascii)
                ?? String(data: textData, encoding: AbmpContainerParser.cp932) else {
            return nil
        }
        let markerCount = countRegexMatches(
            in: String(decoding: fullDecoded.map { $0 < 0x80 ? $0 : 0x20 }, as: UTF8.self),
            pattern: #"(?i)\*(?:rep|value)\["#
        )
        guard let regex = try? NSRegularExpression(
            pattern: #"(?i)(?:^|\n)\*value\[(\d{1,2})\]=(-?\d{1,10})(?=\r?\n|\x00|$)"#
        ) else { return nil }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty, matches.count == markerCount else { return nil }
        var values: [Int: Int32] = [:]
        for match in matches {
            guard let slot = Int(ns.substring(with: match.range(at: 1))),
                  let val = Int32(ns.substring(with: match.range(at: 2))),
                  (0..<32).contains(slot) else { return nil }
            values[slot] = val
        }
        return values.count == matches.count ? values : nil
    }

    private static func parseWideExtendedScalars(_ text: String, fullDecoded: Data) -> [Int: Int32]? {
        let lowerASCII = Data(fullDecoded.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 })
        var wideMarkers = 0
        for prefix in ["*rep[", "*value["] {
            if lowerASCII.range(of: Data(prefix.utf8)) != nil { return nil }
            if let wide = prefix.data(using: .utf16LittleEndian) {
                wideMarkers += AbmpBytes.findAll(lowerASCII, wide).count
            }
        }
        guard let regex = try? NSRegularExpression(
            pattern: #"(?i)(?:^|\n)\*value\[([0-9]{1,2})\]=(-?[0-9]{1,10})(?=\r?\n|\x00|$)"#
        ) else { return nil }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty, matches.count == wideMarkers else { return nil }
        var values: [Int: Int32] = [:]
        for match in matches {
            guard let slot = Int(ns.substring(with: match.range(at: 1))),
                  let val = Int32(ns.substring(with: match.range(at: 2))),
                  (0..<32).contains(slot) else { return nil }
            values[slot] = val
        }
        return values.count == matches.count ? values : nil
    }

    private static func countRegexMatches(in text: String, pattern: String) -> Int {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return -1 }
        return regex.numberOfMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    private static func legacyTransformValue(_ value: Int32) -> Int32 {
        if (0x7FBC..<0x7FCC).contains(value) { return 0x1000_0000 + value - 0x7FBC }
        if (0x7FD0..<0x7FE0).contains(value) { return 0x1000_0100 + value - 0x7FD0 }
        return value
    }

    private static func describeType20Key(_ data: Data, offset: Int) -> (
        input: Type20Motion.Input?,
        rasterMode: Type20Motion.RasterMode?,
        nestedColorCurve: ScriptImageRecipe.MotionKey.NestedColorCurve?
    ) {
        let base = data.startIndex + offset
        guard offset + 0x180 <= data.count else { return (nil, nil, nil) }
        let blend = data[base + 8]
        let zeroOffsets = [12, 0x10, 0x14, 0x1C, 0x7C, 0xB4]
        var type20: Type20Motion.Input?
        var colorCurve: ScriptImageRecipe.MotionKey.NestedColorCurve?
        if (blend == 0 || blend == 7) && zeroOffsets.allSatisfy({ data[base + $0] == 0 }) {
            let additive = AbmpBytes.u32(data, offset + 0xBC)
            let multiplier = AbmpBytes.u32(data, offset + 0xC0)
            let texSel = AbmpBytes.u32(data, offset + 0x18)
            let areaMode = data[base + 0x48]
            let clockMode = data[base + 0x2C]
            if texSel == 0 && additive == 0 && multiplier <= 0x00FF_FFFF
                && (blend == 7 || multiplier == 0x00FF_FFFF)
                && (areaMode == 0 || areaMode == 1)
                && (clockMode == 0 || clockMode == 1) {
                if multiplier != 0x00FF_FFFF {
                    colorCurve = ScriptImageRecipe.MotionKey.NestedColorCurve(
                        mode: 0,
                        strength: 0,
                        additive: 0,
                        multiplier: multiplier
                    )
                }
                let firstArea = (0..<4).map { Float(AbmpBytes.i32(data, offset + 0x50 + $0 * 4)) }
                let secondArea = (0..<4).map { Float(AbmpBytes.i32(data, offset + 0x60 + $0 * 4)) }
                let interpFlags = data[base + 0x178]
                let volume = (0..<3).map { Float(AbmpBytes.i32(data, offset + 0x90 + $0 * 4)) }
                let seed = AbmpBytes.u32(data, offset + 0xCC)
                let clockRange = (0..<2).map { Float(AbmpBytes.i32(data, offset + 0x34 + $0 * 4)) }
                type20 = Type20Motion.Input(
                    first_area: firstArea,
                    second_area: secondArea,
                    first_area_interpolates: areaMode != 0 && (interpFlags & 2) != 0,
                    second_area_interpolates: areaMode != 0 && (interpFlags & 4) != 0,
                    volume: volume,
                    seed: seed,
                    clock_interpolates: clockMode != 0,
                    clock_range: clockRange
                )
            }
        }
        var rasterMode: Type20Motion.RasterMode?
        if type20 != nil && blend == 7 && data[base + 0x2C] == 0
            && AbmpBytes.i32(data, offset + 0xAC) == 100
            && AbmpBytes.i32(data, offset + 0xB0) == 0 {
            rasterMode = Type20Motion.RasterMode(mode: 0, flags: data[base + 0x17C], rotation_order: 0)
        }
        return (type20, rasterMode, colorCurve)
    }

    private static func parseNarrowMotions(
        _ data: Data,
        start: Int,
        containerSHA: String
    ) -> (names: [String], motions: [NarrowMotion])? {
        let count = Int(data[data.startIndex + start])
        let motionOffsets = AbmpBytes.findAll(data, abMotion10Tag, from: start + 1)
        var names: [String] = []
        for motionStart in motionOffsets {
            let off = motionStart + 16
            guard off + 2 <= data.count else { break }
            let size = Int(AbmpBytes.u16(data, off))
            guard size <= 256, off + 2 + size < data.count else { break }
            let nameBytes = data.subdata(in: (data.startIndex + off + 2)..<(data.startIndex + off + 2 + size))
            guard let name = String(data: nameBytes, encoding: AbmpContainerParser.cp932) else { break }
            names.append(name)
        }
        guard (1...128).contains(count), names.count == count else { return nil }

        var motions: [NarrowMotion] = []
        for (motionIndex, motionStart) in motionOffsets.enumerated() {
            let nameLen = Int(AbmpBytes.u16(data, motionStart + 16))
            let countOffset = motionStart + 16 + 2 + nameLen
            let end = motionIndex + 1 < count ? motionOffsets[motionIndex + 1] : data.count
            guard countOffset < end else { continue }
            let expectedLayers = Int(data[data.startIndex + countOffset])
            var layerMatches: [(offset: Int, version: String, stride: Int)] = []
            var scan = countOffset + 1
            while scan + 16 <= end && layerMatches.count <= expectedLayers {
                let slice = data.subdata(in: (data.startIndex + scan)..<(data.startIndex + scan + 16))
                if let layout = narrowLayers[slice] {
                    layerMatches.append((scan, layout.version, layout.stride))
                    scan += 16
                } else {
                    scan += 1
                }
            }
            guard !layerMatches.isEmpty,
                  layerMatches.count == expectedLayers,
                  layerMatches[0].offset == countOffset + 1 else { continue }

            var layers: [NarrowLayer] = []
            for (layerIdx, layerInfo) in layerMatches.enumerated() {
                let layerEnd = layerIdx + 1 < layerMatches.count ? layerMatches[layerIdx + 1].offset : end
                let afterTag = layerInfo.offset + 16
                guard afterTag + 2 <= layerEnd else {
                    layers.append(NarrowLayer(rawLayerFlag: nil, keyTimeValues: nil, keys: []))
                    continue
                }
                let nameSize = Int(AbmpBytes.u16(data, afterTag))
                let body = afterTag + 2 + nameSize
                let unit = layerInfo.stride
                guard body + 3 <= layerEnd else {
                    layers.append(NarrowLayer(rawLayerFlag: nil, keyTimeValues: nil, keys: []))
                    continue
                }
                let rawFlag = data[data.startIndex + body]
                let blockCount = Int(data[data.startIndex + body + 1])
                guard blockCount > 0, body + 3 + blockCount * unit == layerEnd else {
                    layers.append(NarrowLayer(rawLayerFlag: rawFlag, keyTimeValues: nil, keys: []))
                    continue
                }
                let ticks = (0..<blockCount).map { AbmpBytes.i32(data, body + 3 + $0 * unit) }
                let validTicks: [Int32]? = ticks.count > 1
                    && zip(ticks, ticks.dropFirst()).allSatisfy({ $0 < $1 }) ? ticks : nil
                var keys: [NarrowKey] = []
                keys.reserveCapacity(blockCount)
                for keyIndex in 0..<blockCount {
                    let keyOff = body + 3 + keyIndex * unit
                    keys.append(parseNarrowKey(
                        data,
                        offset: keyOff,
                        version: layerInfo.version,
                        containerSHA: containerSHA
                    ))
                }
                layers.append(NarrowLayer(rawLayerFlag: rawFlag, keyTimeValues: validTicks, keys: keys))
            }
            motions.append(NarrowMotion(index: motionIndex, layers: layers))
        }
        return (names, motions)
    }

    private static func parseNarrowKey(
        _ source: Data,
        offset sourceOffset: Int,
        version: String,
        containerSHA: String
    ) -> NarrowKey {
        let data: Data
        let key: Int
        if version == "ablayer16" {
            // 0x4f223c grows the 145-byte record to the ablayer18 layout.
            // Widen the two byte fields without reading into the next key.
            let start = source.startIndex + sourceOffset
            var frame = source.subdata(in: start..<(start + 145))
            frame.append(Data(repeating: 0, count: 17))
            frame[0x96] = 100
            frame.replaceSubrange(0x98..<0xa0, with: repeatElement(UInt8.max, count: 8))
            frame[0x35] = frame[0x2c]
            frame[0x36] = 0
            frame[0x37] = frame[0x39]
            frame[0x38] = 0
            data = frame
            key = 0
        } else {
            data = source
            key = sourceOffset
        }
        let base = data.startIndex + key
        let is21 = version == "ablayer21"
        let rawNumbers: [Int32]
        if is21 {
            rawNumbers = [AbmpBytes.i32(data, key + 0x24), AbmpBytes.i32(data, key + 0x28)]
        } else {
            rawNumbers = [Int32(data[base + 6]), Int32(data[base + 7])].map { n in
                (0xC8..<0xD8).contains(n) ? 0x1000_0000 + n - 0xC8 : n
            }
        }
        let typeVal: Int32 = is21 ? AbmpBytes.i32(data, key + 4) : Int32(data[base + 4])
        let blendVal: Int32 = is21 ? AbmpBytes.i32(data, key + 8) : Int32(data[base + 5])
        let samplingVal: UInt8 = is21 ? data[base + 12] : data[base + 0x91]

        let sourceAreas: [[Int32]]
        let transformFields: [String: Int32]
        if is21 {
            sourceAreas = [
                (0..<4).map { AbmpBytes.i32(data, key + 0x50 + $0 * 4) },
                (0..<4).map { AbmpBytes.i32(data, key + 0x60 + $0 * 4) },
            ]
            var fields: [String: Int32] = [:]
            for fieldOff in stride(from: 0x84, to: 0xAC, by: 4) {
                fields[String(format: "0x%x", fieldOff)] = AbmpBytes.i32(data, key + fieldOff)
            }
            transformFields = fields
        } else {
            sourceAreas = [
                (0..<4).map { legacyTransformValue(Int32(AbmpBytes.i16(data, key + 0x08 + $0 * 2))) },
                (0..<4).map { legacyTransformValue(Int32(AbmpBytes.i16(data, key + 0x40 + $0 * 2))) },
            ]
            let oldOffsets = [0x18, 0x1A, 0x4D, 0x1C, 0x1E, 0x96, 0x48, 0x4A, 0x22, 0x20]
            var fields: [String: Int32] = [:]
            for (idx, oldOff) in oldOffsets.enumerated() {
                let newOff = 0x84 + idx * 4
                let rawVal: Int32 = oldOff == 0x4D
                    ? AbmpBytes.i32(data, key + oldOff)
                    : Int32(AbmpBytes.i16(data, key + oldOff))
                fields[String(format: "0x%x", newOff)] = legacyTransformValue(rawVal)
            }
            transformFields = fields
        }

        let alpha: Int32 = is21 ? AbmpBytes.i32(data, key + 0xC4) : Int32(AbmpBytes.i16(data, key + 0x35))
        let dual: ScriptImageRecipe.MotionKey.DualTextureRawInputs
        if is21 {
            dual = ScriptImageRecipe.MotionKey.DualTextureRawInputs(
                layout: version,
                outputB1: AbmpBytes.i32(data, key + 0x10),
                outputAC: AbmpBytes.i32(data, key + 0x14),
                outputB2: AbmpBytes.i32(data, key + 0x18),
                keyC8: AbmpBytes.i32(data, key + 0xC8),
                keyCC: AbmpBytes.i32(data, key + 0xCC)
            )
        } else {
            dual = ScriptImageRecipe.MotionKey.DualTextureRawInputs(
                layout: version,
                outputB1: Int32(data[base + 0x94]),
                outputAC: Int32(data[base + 0x92]),
                outputB2: Int32(data[base + 0x95]),
                keyC8: Int32(AbmpBytes.i16(data, key + 0x37)),
                keyCC: Int32(data[base + 0x3A])
            )
        }

        let colors: [UInt32]?
        if typeVal == 1 || typeVal == 4 {
            let offset = key + (is21 ? 0xBC : 0x24)
            let additive = AbmpBytes.u32(data, offset)
            let multiplier = AbmpBytes.u32(data, offset + 4)
            // Like the indexed recipe, omit neutral texture colors. Their presence
            // selects the straight-pixel path for bound PNGs.
            colors = typeVal == 4 && additive == 0 && multiplier == 0xffffff
                ? nil : [additive, multiplier]
        } else {
            colors = nil
        }
        let type11Colors: [Int32]? = typeVal == 11
            ? (is21
                ? [
                    AbmpBytes.i32(data, key + 0xBC),
                    AbmpBytes.i32(data, key + 0xC0),
                    AbmpBytes.i32(data, key + 0xC8),
                ]
                : [
                    Int32(bitPattern: AbmpBytes.u32(data, key + 0x24)),
                    Int32(bitPattern: AbmpBytes.u32(data, key + 0x28)),
                    Int32(AbmpBytes.i16(data, key + 0x37)),
                ])
            : nil
        let literalOpacity: UInt8? = (0...255).contains(alpha) ? UInt8(alpha) : nil
        let alphaEnabled = !is21 || (data[base + 0x180] & 1) != 0
        let opacityMode: UInt8 = alphaEnabled ? data[base + (is21 ? 0xB4 : 0x33)] : 0
        let areaMode: UInt8 = data[base + (is21 ? 0x48 : 0x2D)]
        let areaInterp = !is21 || (data[base + 0x178] & 2) != 0
        let areaStrength: Int32 = is21 ? AbmpBytes.i32(data, key + 0x4C) : Int32(data[base + 0x2E])
        let posEnabled = !is21 || (data[base + 0x17C] & 2) != 0
        let posMode: UInt8 = posEnabled ? data[base + (is21 ? 0x7C : 0x30)] : 0
        let posStrength: Int32 = is21 ? AbmpBytes.i32(data, key + 0x80) : Int32(data[base + 0x31])
        let timeControl: [Int32] = is21
            ? [Int32(data[base + 0xD0]), AbmpBytes.i32(data, key + 0xD4),
               AbmpBytes.i32(data, key + 0xD8), AbmpBytes.i32(data, key + 0xDC)]
            : [Int32(data[base + 0x34]), Int32(AbmpBytes.i16(data, key + 0x89)),
               Int32(AbmpBytes.i16(data, key + 0x8B)), Int32(AbmpBytes.i16(data, key + 0x8D))]
        let anchorRatio: [Int32] = is21
            ? [AbmpBytes.i32(data, key + 0x70), AbmpBytes.i32(data, key + 0x74)]
            : [Int32(AbmpBytes.i16(data, key + 0x85)), Int32(AbmpBytes.i16(data, key + 0x87))]

        var type20: Type20Motion.Input?
        var rasterMode: Type20Motion.RasterMode?
        var colorCurve: ScriptImageRecipe.MotionKey.NestedColorCurve?

        if is21 && typeVal == 20 {
            let desc = describeType20Key(data, offset: key)
            type20 = desc.input
            rasterMode = desc.rasterMode
            colorCurve = desc.nestedColorCurve
        }

        if !is21
            && containerSHA == "03128957ebe27935b7189549f42e8300e4184c8bb72ee38b0bf948b5c80c3bbc"
            && typeVal == 20 && key == 916
            && data[base + 0x2D] == 0 && data[base + 0x3C] == 0 {
            let vol = [transformFields["0x90"] ?? 0, transformFields["0x94"] ?? 0, transformFields["0x98"] ?? 0]
            type20 = Type20Motion.Input(
                first_area: sourceAreas[0].map(Float.init),
                second_area: sourceAreas[1].map(Float.init),
                first_area_interpolates: false,
                second_area_interpolates: false,
                volume: vol.map(Float.init),
                seed: UInt32(data[base + 0x3A]),
                clock_interpolates: false,
                clock_range: [Float(AbmpBytes.i32(data, key + 0x10)), Float(AbmpBytes.i32(data, key + 0x14))]
            )
            rasterMode = Type20Motion.RasterMode(mode: 0, flags: 0x3E, rotation_order: nil)
        }

        if !is21
            && containerSHA == "72a5a31367f6dc79502788d5137b9910f0b17dbdd4d47411b2d9f0090f5b102b"
            && typeVal == 4 && rawNumbers[0] == 0
            && (data[base + 0x30] == 0 || data[base + 0x30] == 1) {
            rasterMode = Type20Motion.RasterMode(mode: data[base + 0x30], flags: 0x3E, rotation_order: nil)
        }

        if is21
            && containerSHA == "e06429d83f0dd72c7c1d1df3d1b928cae2ef6b9a83020a77f9f69b1d60a54616"
            && typeVal == 4 && blendVal == 2 && samplingVal == 0 && rawNumbers[0] == 0
            && sourceAreas == [[0, 0, 0, 0], [0, 0, 0, 0]]
            && (data[base + 0x7C] == 0 || data[base + 0x7C] == 1) {
            rasterMode = Type20Motion.RasterMode(
                mode: data[base + 0x7C],
                flags: data[base + 0x17C],
                rotation_order: nil
            )
        }

        return NarrowKey(
            version: version,
            offset: sourceOffset,
            type: typeVal,
            blend: blendVal,
            sampling: samplingVal,
            numbers: rawNumbers,
            sourceAreas: sourceAreas,
            transformFields: transformFields,
            anchorRatioInputs: anchorRatio,
            dualTextureRawInputs: dual,
            type1ColorInputs: typeVal == 1 ? colors : nil,
            type4ColorInputs: typeVal == 4 ? colors : nil,
            type11ColorInputs: type11Colors,
            literalOpacityInput: literalOpacity,
            opacityModeInput: opacityMode,
            sourceAreaModeInput: areaMode,
            sourceAreaInterpolationFlag: areaInterp,
            sourceAreaStrengthInput: areaStrength,
            positionModeInput: posMode,
            positionStrengthInput: posStrength,
            timeControlInputs: timeControl,
            type20Input: type20,
            particleRasterMode: rasterMode,
            nestedColorCurve: colorCurve
        )
    }

    private static func parseWideMotionLayers(_ data: Data, headerEnd: Int, end: Int) -> [WideLayer]? {
        guard headerEnd + 9 <= end else { return nil }
        let zeros = data.subdata(in: (data.startIndex + headerEnd)..<(data.startIndex + headerEnd + 8))
        guard zeros.allSatisfy({ $0 == 0 }) else { return nil }
        let count = Int(data[data.startIndex + headerEnd + 8])
        var cursor = headerEnd + 9
        var layers: [WideLayer] = []
        for _ in 0..<count {
            guard cursor + 18 <= end else { return nil }
            let tagSlice = data.subdata(in: (data.startIndex + cursor)..<(data.startIndex + cursor + 16))
            guard tagSlice == abLayer22Tag else { return nil }
            let nameUnits = Int(AbmpBytes.u16(data, cursor + 16))
            let body = cursor + 18 + 2 * nameUnits
            guard body + 3 <= end, data[data.startIndex + body] == 1 else { return nil }
            let rawFlag = data[data.startIndex + body]
            let keyCount = Int(data[data.startIndex + body + 1])
            let firstKey = body + 3
            let strideSize = 0x1B8
            let nextLayer = firstKey + keyCount * strideSize
            guard keyCount > 0, nextLayer <= end else { return nil }
            var keys: [WideKey] = []
            keys.reserveCapacity(keyCount)
            for offset in stride(from: firstKey, to: nextLayer, by: strideSize) {
                keys.append(parseWideKey(data, offset: offset, strideSize: strideSize, isFifth: false))
            }
            layers.append(WideLayer(rawLayerFlag: rawFlag, keys: keys))
            cursor = nextLayer
        }
        return !layers.isEmpty && cursor == end ? layers : nil
    }

    private static func parseWideKey(
        _ data: Data,
        offset: Int,
        strideSize: Int,
        isFifth: Bool
    ) -> WideKey {
        let base = data.startIndex + offset
        let time = AbmpBytes.i32(data, offset)
        let rawType = Int32(data[base + 4])
        let keyBytes = data.subdata(in: base..<(base + strideSize))
        let sha = ImageMemberRecipe.digest(keyBytes)
        let timeControl: [Int32] = [
            Int32(data[base + 0xD0]),
            AbmpBytes.i32(data, offset + 0xD4),
            AbmpBytes.i32(data, offset + 0xD8),
            AbmpBytes.i32(data, offset + 0xDC),
        ]

        var fillBlend: UInt8?
        var fillSampling: UInt8?
        var fillAdditive: UInt32?
        var fillMultiplier: UInt32?
        var fillTransformWords: [Int32]?
        var fillCurveStrength: Int32?
        var fillColorMode: UInt8?
        var fillColorFlags: UInt8?
        if rawType == 1 {
            fillBlend = data[base + 8]
            fillSampling = data[base + 12]
            fillAdditive = AbmpBytes.u32(data, offset + 0xBC)
            fillMultiplier = AbmpBytes.u32(data, offset + 0xC0)
            fillTransformWords = (0..<10).map { AbmpBytes.i32(data, offset + 0x84 + $0 * 4) }
            fillCurveStrength = AbmpBytes.i32(data, offset + 0xB8)
            fillColorMode = data[base + 0xB4]
            fillColorFlags = data[base + 0x180]
        }

        var blendVal: Int32?
        var samplingVal: UInt8?
        var sourceAreas: [[Int32]]?
        var anchorRatio: [Int32]?
        var transformFields: [String: Int32]?
        var textureMode: UInt8?
        var textureNumber: Int32?
        var textureAction: Int32?
        var secondTextureNumber: Int32?
        var childTimeMode: UInt8?
        var childTimeValue: Int32?
        var curveMode: UInt8?
        var curveStrength: Int32?
        var posInterpEnabled = false
        var literalDrawState = false
        var literalDrawStateAtKey = false
        var nestedColorCurve: ScriptImageRecipe.MotionKey.NestedColorCurve?
        var nestedMaskMode: UInt32?

        if rawType == 4 || rawType == 10 {
            blendVal = Int32(data[base + 8])
            samplingVal = data[base + 12]
            let areas = [
                (0..<4).map { AbmpBytes.i32(data, offset + 0x50 + $0 * 4) },
                (0..<4).map { AbmpBytes.i32(data, offset + 0x60 + $0 * 4) },
            ]
            sourceAreas = areas
            anchorRatio = [AbmpBytes.i32(data, offset + 0x70), AbmpBytes.i32(data, offset + 0x74)]
            var fields: [String: Int32] = [:]
            for fieldOff in stride(from: 0x84, to: 0xAC, by: 4) {
                fields[String(format: "0x%x", fieldOff)] = AbmpBytes.i32(data, offset + fieldOff)
            }
            transformFields = fields
            textureMode = data[base + 0x1C]
            textureNumber = AbmpBytes.i32(data, offset + 0x24)
            if rawType == 4 {
                textureAction = AbmpBytes.i32(data, offset + 0x28)
                childTimeMode = data[base + 0x2C]
                childTimeValue = AbmpBytes.i32(data, offset + 0x34)
            } else {
                secondTextureNumber = AbmpBytes.i32(data, offset + 0x28)
            }

            let transformMode = data[base + 0x7C]
            let colorMode = data[base + 0xB4]
            curveMode = transformMode
            curveStrength = AbmpBytes.i32(data, offset + 0x80)
            posInterpEnabled = (data[base + 0x17C] & 2) != 0

            if !isFifth {
                let additive = AbmpBytes.u32(data, offset + 0xBC)
                let multiplier = AbmpBytes.u32(data, offset + 0xC0)
                let transfer = AbmpBytes.u32(data, offset + 0xC8)
                let command = AbmpBytes.u32(data, offset + 0xCC)
                let basicDrawState = data[base + 0x14] == 0 && data[base + 0x48] == 0 && data[base + 0xB0] == 0
                let ordinaryTexture = rawType == 4 && transfer == 255 && command == 0
                let maskTexture = rawType == 10 && transfer <= 255 && command <= 7
                    && data[base + 0x10] == 0
                    && AbmpBytes.u32(data, offset + 0x18) == 0
                    && AbmpBytes.i32(data, offset + 0x3C) == 0
                    && AbmpBytes.i32(data, offset + 0x40) == 0
                    && areas == [[0, 0, 0, 0], [0, 0, 0, 0]]
                let neutralDrawState = basicDrawState && ordinaryTexture && additive == 0 && multiplier == 0x00FF_FFFF
                literalDrawState = neutralDrawState && transformMode == 0 && colorMode == 0
                literalDrawStateAtKey = neutralDrawState
                    && [0, 1, 3, 4].contains(transformMode)
                    && [0, 1, 3, 4].contains(colorMode)
                let titleMaskScale = maskTexture && transformMode == 8 && sha == titleMaskScaleKeySHA
                let titleLampScale = ordinaryTexture
                    && (transformMode == 3 || transformMode == 4)
                    && titleLampScaleKeySHAs.contains(sha)
                if basicDrawState && (ordinaryTexture || maskTexture)
                    && (transformMode == 0 || titleMaskScale || titleLampScale)
                    && max(additive, multiplier) <= 0x00FF_FFFF {
                    nestedColorCurve = ScriptImageRecipe.MotionKey.NestedColorCurve(
                        mode: (data[base + 0x180] & 2) != 0 ? colorMode : 0,
                        strength: AbmpBytes.i32(data, offset + 0xB8),
                        additive: additive,
                        multiplier: multiplier,
                        transfer: Int32(bitPattern: transfer)
                    )
                    if maskTexture {
                        nestedMaskMode = command
                    }
                }
            }
        }

        var type20: Type20Motion.Input?
        var rasterMode: Type20Motion.RasterMode?
        if rawType == 20 {
            let desc = describeType20Key(data, offset: offset)
            type20 = desc.input
            rasterMode = desc.rasterMode
            if desc.nestedColorCurve != nil {
                nestedColorCurve = desc.nestedColorCurve
            }
        }

        let rasterZeroOffsets = [8, 12, 0x10, 0x14, 0x1C, 0xB0, 0xB4]
        if (rawType == 4 || rawType == 20)
            && rasterZeroOffsets.allSatisfy({ data[base + $0] == 0 })
            && AbmpBytes.u32(data, offset + 0x18) == 0
            && AbmpBytes.u32(data, offset + 0xBC) == 0
            && AbmpBytes.u32(data, offset + 0xC0) == 0x00FF_FFFF
            && AbmpBytes.i32(data, offset + 0x9C) == 0
            && AbmpBytes.i32(data, offset + 0xA0) == 0
            && ((rawType == 20 && type20 != nil)
                || (rawType == 4 && data[base + 0x48] == 0 && sourceAreas == [[0, 0, 0, 0], [0, 0, 0, 0]]))
            && (data[base + 0x7C] == 0 || data[base + 0x7C] == 1) {
            rasterMode = Type20Motion.RasterMode(
                mode: data[base + 0x7C],
                flags: data[base + 0x17C],
                rotation_order: nil
            )
        }

        let alphaRaw = AbmpBytes.i32(data, offset + 0xC4)
        let opacityMode: UInt8 = (data[base + 0x180] & 1) != 0 ? data[base + 0xB4] : 0
        let literalOpacity: UInt8? = (0...255).contains(alphaRaw) ? UInt8(alphaRaw) : nil

        return WideKey(
            offset: offset,
            time: time,
            rawType: rawType,
            sha256: sha,
            blend: blendVal,
            sampling: samplingVal,
            textureMode: textureMode,
            textureNumber: textureNumber,
            textureAction: textureAction,
            secondTextureNumber: secondTextureNumber,
            childTimeMode: childTimeMode,
            childTimeValue: childTimeValue,
            sourceAreas: sourceAreas,
            anchorRatioInputs: anchorRatio,
            transformFields: transformFields,
            opacityModeInput: opacityMode,
            literalOpacityInput: literalOpacity,
            timeControlInputs: timeControl,
            fillColorMode: fillColorMode,
            fillCurveStrength: fillCurveStrength,
            fillColorFlags: fillColorFlags,
            fillBlend: fillBlend,
            fillSampling: fillSampling,
            fillTransformWords: fillTransformWords,
            fillAdditive: fillAdditive,
            fillMultiplier: fillMultiplier,
            curveMode: curveMode,
            curveStrength: curveStrength,
            positionInterpolationEnabled: posInterpEnabled,
            literalDrawState: literalDrawState,
            literalDrawStateAtKey: literalDrawStateAtKey,
            nestedColorCurve: nestedColorCurve,
            nestedMaskMode: nestedMaskMode,
            type20Input: type20,
            particleRasterMode: rasterMode
        )
    }

    private static func parseFifthMotionLayout(_ data: Data) throws -> (
        names: [String],
        motions: [WideMotion],
        canvas: ImageMemberRecipe.MotionCanvasInputs?
    ) {
        var cursor = 0
        var totalKeys = 0
        var totalLayers = 0

        func take(_ size: Int) throws -> Data {
            guard size >= 0, size <= data.count - cursor else {
                throw ResourceError.rejected("abdata15_truncated_motion_directory")
            }
            let start = data.startIndex + cursor
            cursor += size
            return data.subdata(in: start..<(start + size))
        }

        func readName(limit: Int) throws -> String {
            let unitsData = try take(2)
            let units = Int(AbmpBytes.u16(unitsData, 0))
            guard units <= limit else { throw ResourceError.rejected("abdata15_name_length") }
            let raw = try take(units * 2)
            guard let name = String(data: raw, encoding: .utf16LittleEndian) else {
                throw ResourceError.rejected("abdata15_name_utf16")
            }
            return name
        }

        _ = try readName(limit: 256)
        let header = try take(16)
        let version = AbmpBytes.i32(header, 0)
        let width = Int(AbmpBytes.i32(header, 4))
        let height = Int(AbmpBytes.i32(header, 8))
        guard version == 2 else { throw ResourceError.rejected("abdata15_motion_version") }
        _ = try readName(limit: 8192)
        let motionCount = Int(try take(1)[0])
        guard motionCount <= 128 else { throw ResourceError.rejected("abdata15_motion_count_limit") }

        var names: [String] = []
        var motions: [WideMotion] = []
        for motionIndex in 0..<motionCount {
            let mTag = try take(16)
            guard mTag == abMotion12Tag else { throw ResourceError.rejected("abdata15_motion_tag") }
            _ = try take(4)
            names.append(try readName(limit: 256))
            _ = try take(12)
            let layerCount = Int(try take(1)[0])
            totalLayers += layerCount
            guard totalLayers <= 4096 else { throw ResourceError.rejected("abdata15_total_layer_limit") }
            var layers: [WideLayer] = []
            for _ in 0..<layerCount {
                let lTag = try take(16)
                guard lTag == abLayer25Tag else { throw ResourceError.rejected("abdata15_layer_tag") }
                _ = try readName(limit: 256)
                let meta = try take(10)
                let flag = meta[meta.startIndex]
                let count = Int(AbmpBytes.u32(meta, 1))
                let strideSize = Int(AbmpBytes.u32(meta, 6))
                guard strideSize == 0x1CC, count <= 4096 else {
                    throw ResourceError.rejected("abdata15_key_layout")
                }
                totalKeys += count
                guard totalKeys <= 4096 else { throw ResourceError.rejected("abdata15_total_key_limit") }
                let keyStart = cursor
                _ = try take(count * strideSize)
                let keys = (0..<count).map { idx in
                    parseWideKey(data, offset: keyStart + idx * strideSize, strideSize: strideSize, isFifth: true)
                }
                layers.append(WideLayer(rawLayerFlag: flag, keys: keys))
            }
            motions.append(WideMotion(index: motionIndex, layers: layers))
        }
        guard cursor == data.count else { throw ResourceError.rejected("abdata15_motion_directory_tail") }
        let canvas: ImageMemberRecipe.MotionCanvasInputs? = (1...8192).contains(width) && (1...8192).contains(height)
            ? ImageMemberRecipe.MotionCanvasInputs(width: width, height: height)
            : nil
        return (names, motions, canvas)
    }

    static let positionCurveKeySet: Set<String> = positionCurveKeySHA256
}

enum AbmpRecipeBuilder {
    static let maxRecipeEntries = 512

    private struct MutableRecipe {
        let containerSHA256: String
        let offset: Int
        let length: Int
        let sha256: String
        let format: String?
        let name: String?
        var width: Int?
        var height: Int?
        var imageSlot: Int?
        var imageAnchorWords: [UInt32]?
        var imoaviFrameReferences: [ImageMemberRecipe.FrameReference]?
        var motionCanvasInputs: ImageMemberRecipe.MotionCanvasInputs?
        var motionDurationInputs: ImageMemberRecipe.MotionDurationInputs?
        var motionUpdateThreshold: ImageMemberRecipe.MotionUpdateThreshold?
        var motionNameCandidates: [String]?
        var nonDrawingMotionIndices: [Int32]?
        var motionKeyTypes: [Int: [Int32]]?
        var motionLayerFlags: [Int: [UInt8]]?
        var motionClockTimelines: [Int: [[ImageLayerClockKey]]]?
        var motionTimelines: [Int: [[ScriptImageRecipe.MotionKey]]]?
        var partialMotionTimelines: [Int: [[ScriptImageRecipe.MotionKey]]]?
        var directNestedMotionSlots: [Int: ImageMemberRecipe.DirectNestedMotion]?
        var extendedScalarValues: [Int: Int32]?
        var memoLines: [String]?
        var secondTitleScene: SecondTitleScene?

        func freeze() -> ImageMemberRecipe {
            ImageMemberRecipe(
                containerSHA256: containerSHA256,
                offset: offset,
                length: length,
                sha256: sha256,
                format: format,
                name: name,
                width: width,
                height: height,
                imageSlot: imageSlot,
                imageAnchorWords: imageAnchorWords,
                imoaviFrameReferences: imoaviFrameReferences,
                motionCanvasInputs: motionCanvasInputs,
                motionDurationInputs: motionDurationInputs,
                motionUpdateThreshold: motionUpdateThreshold,
                motionNameCandidates: motionNameCandidates,
                nonDrawingMotionIndices: nonDrawingMotionIndices,
                motionKeyTypes: motionKeyTypes,
                motionLayerFlags: motionLayerFlags,
                motionClockTimelines: motionClockTimelines,
                motionTimelines: motionTimelines,
                partialMotionTimelines: partialMotionTimelines,
                directNestedMotionSlots: directNestedMotionSlots,
                extendedScalarValues: extendedScalarValues,
                memoLines: memoLines,
                secondTitleScene: secondTitleScene
            )
        }
    }

    static func buildRecipes(from content: Data) throws -> [ImageMemberRecipe] {
        guard AbmpContainerParser.isAbmp(content) else { return [] }
        let audit = try AbmpContainerParser.parse(content)
        let rootSHA = audit.containerSHA256
        var recipes: [MutableRecipe] = []

        if audit.hasErrors {
            for member in audit.members {
                guard !member.compressed,
                      ["PNG", "JPEG", "BMP"].contains(member.format),
                      member.contentVerified,
                      let width = member.width, let height = member.height,
                      (1...8192).contains(width), (1...8192).contains(height) else { continue }
                recipes.append(MutableRecipe(
                    containerSHA256: rootSHA,
                    offset: member.rawOffset,
                    length: member.rawLength,
                    sha256: member.rawSHA256,
                    format: member.format,
                    name: member.name,
                    width: width,
                    height: height
                ))
            }
            return recipes.map { $0.freeze() }
        }

        var scopedRasters: [String: [MutableRecipe]] = [:]

        func collect(_ node: AbmpContainerParser.ParsedContainer,
                     base: Int,
                     span: Int,
                     depth: Int,
                     directScope: Bool) throws {
            guard depth <= AbmpContainerParser.maxDepth else { return }
            for member in node.members where !member.compressed {
                let offset = member.rawOffset
                let length = member.rawLength
                guard offset >= 0, length > 0, length <= span - offset else { continue }
                let start = base + offset
                if let nested = member.nested {
                    let isDirect = (depth == 0 || directScope)
                        && (member.anchorInfo?.nestedSurfaceFlag == 0
                            || AbmpContainerParser.isLegacyParticleChild(
                                parentSHA: node.containerSHA256,
                                imageSlot: member.imageSlot,
                                typeCode: member.anchorInfo?.originalTypeCode,
                                childSHA: member.rawSHA256
                            ))
                    try collect(nested, base: start, span: length, depth: depth + 1, directScope: isDirect)
                } else if member.imoaviVerified {
                    var item = MutableRecipe(
                        containerSHA256: rootSHA,
                        offset: start,
                        length: length,
                        sha256: member.rawSHA256,
                        format: "IMOAVI",
                        name: member.name,
                        width: member.width,
                        height: member.height
                    )
                    if depth == 0, let slot = member.imageSlot {
                        item.imageSlot = slot
                        item.imageAnchorWords = member.anchorInfo?.rawWords
                    }
                    if let frames = member.imoaviFrames, (1...255).contains(frames.count) {
                        item.imoaviFrameReferences = frames
                    }
                    recipes.append(item)
                } else if (["PNG", "JPEG", "BMP"].contains(member.format) && member.contentVerified)
                    || (member.format == "DPNG" && member.dpngVerified)
                    || (member.format == "Ogg" && member.name.lowercased().hasSuffix(".ogv")) {
                    let item = MutableRecipe(
                        containerSHA256: rootSHA,
                        offset: start,
                        length: length,
                        sha256: member.rawSHA256,
                        format: member.format,
                        name: member.name
                    )
                    if (depth == 0 || directScope), let slot = member.imageSlot {
                        if directScope {
                            var scoped = MutableRecipe(
                                containerSHA256: node.containerSHA256,
                                offset: offset,
                                length: length,
                                sha256: member.rawSHA256,
                                format: member.format,
                                name: member.name,
                                width: member.width,
                                height: member.height,
                                imageSlot: slot,
                                imageAnchorWords: member.anchorInfo?.rawWords
                            )
                            if scoped.width == 0 || scoped.height == 0 {
                                scoped.width = nil
                                scoped.height = nil
                            }
                            scopedRasters[node.containerSHA256, default: []].append(scoped)
                            recipes.append(item)
                        } else {
                            var topItem = item
                            topItem.imageSlot = slot
                            if let w = member.width, let h = member.height, w > 0, h > 0 {
                                topItem.width = w
                                topItem.height = h
                            }
                            topItem.imageAnchorWords = member.anchorInfo?.rawWords
                            recipes.append(topItem)
                        }
                    } else {
                        recipes.append(item)
                    }
                    if recipes.count > maxRecipeEntries {
                        throw ResourceError.rejected("abmp_image_recipe_limit")
                    }
                }
            }
        }

        var scopedDigests = Set<String>()

        func readNestedSlots(
            _ node: AbmpContainerParser.ParsedContainer
        ) -> [Int: ImageMemberRecipe.DirectNestedMotion] {
            var slots: [Int: ImageMemberRecipe.DirectNestedMotion] = [:]
            for member in node.members {
                guard !member.compressed, let child = member.nested, let imageSlot = member.imageSlot else { continue }
                let legacyParticle = AbmpContainerParser.isLegacyParticleChild(
                    parentSHA: node.containerSHA256,
                    imageSlot: imageSlot,
                    typeCode: member.anchorInfo?.originalTypeCode,
                    childSHA: member.rawSHA256
                )
                if !legacyParticle && member.anchorInfo?.nestedSurfaceFlag != 0 { continue }
                guard let childMeta = child.members.first(where: { $0.name == "data_000.bin" })?.metadata else {
                    continue
                }
                let duration = legacyParticle ? childMeta.motionDurationInputs : childMeta.wideDurationInputs
                let timelines = legacyParticle
                    ? buildNarrowTimelines(childMeta)
                    : buildWideTimelines(childMeta.wideMotions ?? [], clockInputs: true, nestedInputs: true)
                if let duration, !timelines.isEmpty {
                    let children = readNestedSlots(child)
                    let slot = ImageMemberRecipe.DirectNestedMotion(
                        containerSHA256: node.containerSHA256,
                        offset: member.rawOffset,
                        length: member.rawLength,
                        sha256: member.rawSHA256,
                        duration: duration.duration,
                        loopStart: duration.loop_start,
                        timelines: timelines,
                        canvas: legacyParticle ? childMeta.motionCanvasInputs : childMeta.wideCanvasInputs,
                        imageAnchorWords: member.anchorInfo?.rawWords,
                        nestedSlots: children.isEmpty ? nil : children
                    )
                    slots[imageSlot] = slot
                    scopedDigests.insert(slot.sha256)
                }
            }
            return slots
        }

        try collect(audit, base: 0, span: content.count, depth: 0, directScope: false)
        if !recipes.isEmpty && (rootSHA == SecondTitleScene.curved || rootSHA == SecondTitleScene.flat) {
            recipes[0].secondTitleScene = try SecondTitleScene.direct(audit)
        }

        let dataMembers = audit.members.filter { $0.name == "data_000.bin" }
        if dataMembers.count == 1, let dataMember = dataMembers.first, let meta = dataMember.metadata {
            let hasAnyMeta = meta.extendedKeyMarkersAbsent == true
                || meta.extendedScalarValues != nil
                || meta.memoLines != nil
                || meta.motionNameCandidates != nil
                || meta.narrowMotions != nil
                || meta.wideMotions != nil
                || meta.fifthMotions != nil
            if hasAnyMeta {
                if recipes.isEmpty && audit.members.count == 1 &&
                    (meta.motionNameCandidates != nil || meta.memoLines != nil) {
                    recipes.append(MutableRecipe(
                        containerSHA256: rootSHA,
                        offset: dataMember.rawOffset,
                        length: dataMember.rawLength,
                        sha256: dataMember.rawSHA256,
                        format: "MotionOnly",
                        name: nil
                    ))
                }
                if !recipes.isEmpty {
                    recipes[0].memoLines = meta.memoLines
                    if meta.extendedKeyMarkersAbsent == true || meta.extendedScalarValues != nil {
                        recipes[0].extendedScalarValues = meta.extendedScalarValues ?? [:]
                    }
                    if meta.motionNameCandidates != nil || meta.narrowMotions != nil
                        || meta.wideMotions != nil || meta.fifthMotions != nil {
                        recipes[0].motionNameCandidates = meta.motionNameCandidates
                        recipes[0].motionCanvasInputs = meta.motionCanvasInputs
                        recipes[0].motionDurationInputs = meta.motionDurationInputs
                        recipes[0].motionUpdateThreshold = meta.motionUpdateThreshold

                        var motionTypes: [Int: [Int32]] = [:]
                        for motion in meta.narrowMotions ?? [] {
                            if !motion.layers.isEmpty && motion.layers.allSatisfy({ !$0.keys.isEmpty }) {
                                motionTypes[motion.index] = Set(motion.layers.flatMap { $0.keys.map(\.type) }).sorted()
                            }
                        }
                        for motion in meta.fifthMotions ?? [] {
                            if let layers = motion.layers, !layers.isEmpty && layers.allSatisfy({ !$0.keys.isEmpty }) {
                                motionTypes[motion.index] = Set(layers.flatMap { $0.keys.map(\.rawType) }).sorted()
                            }
                        }
                        if !motionTypes.isEmpty {
                            recipes[0].motionKeyTypes = motionTypes
                        }

                        var timelines = buildNarrowTimelines(meta)
                        if let fifth = meta.fifthMotions {
                            for (k, v) in buildWideTimelines(fifth, clockInputs: true) {
                                timelines[k] = v
                            }
                        }
                        if timelines.isEmpty, let wide = meta.wideMotions {
                            for (k, v) in buildWideTimelines(wide) {
                                timelines[k] = v
                            }
                        }

                        let wideDialog = rootSHA == "7c0cb9495c6a551403d42832ee067caa42d31677cfcbbb4ef0f4e3489ab70c55"
                        let wideImageFlash = rootSHA
                            == "a677eaa00faf27dabf3b442d26f25200f03684cfe3772e53ba68e5d79dfe307d"
                        let wideTitleControl = [
                            "0f49b2d5f24def184da0c66b5facc9c4ee743e284fb4ef616d2fee6083ebdc77",
                            "f27fe5e672a0e94c68bf0f43c33e60657570e89795e251b310706f11db7c8bc6",
                        ].contains(rootSHA)
                        let wideVoiceCheck = rootSHA
                            == "db4cda561f0d14d721ee33960eda53b9c1840fb91cbfee8059a2ad88442edda5"
                        let nestedSlots = readNestedSlots(audit)

                        if wideDialog || wideTitleControl || wideVoiceCheck || wideImageFlash || !nestedSlots.isEmpty {
                            var partial = buildWideTimelines(
                                meta.wideMotions ?? [],
                                actionZeroOnly: wideTitleControl || wideImageFlash,
                                clockInputs: wideTitleControl || wideImageFlash || !nestedSlots.isEmpty,
                                nestedInputs: !nestedSlots.isEmpty
                            )
                            let hasLegacyParticle = audit.members.contains { member in
                                member.nested != nil && AbmpContainerParser.isLegacyParticleChild(
                                    parentSHA: audit.containerSHA256,
                                    imageSlot: member.imageSlot,
                                    typeCode: member.anchorInfo?.originalTypeCode,
                                    childSHA: member.rawSHA256
                                )
                            }
                            if partial.isEmpty && hasLegacyParticle {
                                partial = timelines
                            }
                            if !partial.isEmpty {
                                recipes[0].partialMotionTimelines = partial
                                if !nestedSlots.isEmpty {
                                    recipes[0].directNestedMotionSlots = nestedSlots
                                    if let wideCanvas = meta.wideCanvasInputs {
                                        recipes[0].motionCanvasInputs = wideCanvas
                                    }
                                    for digest in scopedDigests.sorted() {
                                        recipes.append(contentsOf: scopedRasters[digest] ?? [])
                                    }
                                    if recipes.count > maxRecipeEntries {
                                        throw ResourceError.rejected("abmp_image_recipe_limit")
                                    }
                                }
                            }
                        }

                        if !timelines.isEmpty {
                            recipes[0].motionTimelines = timelines
                        }

                        var layerFlags: [Int: [UInt8]] = [:]
                        for motion in meta.narrowMotions ?? [] {
                            if !motion.layers.isEmpty && motion.layers.allSatisfy({ $0.rawLayerFlag != nil }) {
                                layerFlags[motion.index] = motion.layers.compactMap(\.rawLayerFlag)
                            }
                        }
                        for motion in meta.wideMotions ?? [] {
                            if let layers = motion.layers, !layers.isEmpty {
                                layerFlags[motion.index] = layers.map(\.rawLayerFlag)
                            }
                        }
                        for motion in meta.fifthMotions ?? [] {
                            if let layers = motion.layers, !layers.isEmpty {
                                layerFlags[motion.index] = layers.map(\.rawLayerFlag)
                            }
                        }
                        if !layerFlags.isEmpty {
                            recipes[0].motionLayerFlags = layerFlags
                        }

                        var clockTimelines: [Int: [[ImageLayerClockKey]]] = [:]
                        for motion in meta.narrowMotions ?? [] {
                            var clockLayers: [[ImageLayerClockKey]] = []
                            var valid = !motion.layers.isEmpty
                            for layer in motion.layers {
                                guard let times = layer.keyTimeValues, times.count == layer.keys.count, !times.isEmpty,
                                      layer.keys.allSatisfy({ $0.timeControlInputs.count == 4 }) else {
                                    valid = false
                                    break
                                }
                                clockLayers.append(zip(times, layer.keys).map { time, key in
                                    ImageLayerClockKey(time: time, timeControlInputs: key.timeControlInputs)
                                })
                            }
                            if valid { clockTimelines[motion.index] = clockLayers }
                        }
                        for group in [meta.wideMotions ?? [], meta.fifthMotions ?? []] {
                            for motion in group {
                                guard let layers = motion.layers, !layers.isEmpty else { continue }
                                var clockLayers: [[ImageLayerClockKey]] = []
                                var valid = true
                                for layer in layers {
                                    guard !layer.keys.isEmpty,
                                          layer.keys.allSatisfy({ $0.timeControlInputs.count == 4 }) else {
                                        valid = false
                                        break
                                    }
                                    clockLayers.append(layer.keys.map { key in
                                        ImageLayerClockKey(time: key.time, timeControlInputs: key.timeControlInputs)
                                    })
                                }
                                if valid { clockTimelines[motion.index] = clockLayers }
                            }
                        }
                        if !clockTimelines.isEmpty {
                            recipes[0].motionClockTimelines = clockTimelines
                        }

                        let nonDrawing = motionTypes.compactMap { index, types in
                            types == [0] ? Int32(index) : nil
                        }.sorted()
                        if !nonDrawing.isEmpty {
                            recipes[0].nonDrawingMotionIndices = nonDrawing
                        }
                    }
                }
            }
        }

        return recipes.map { $0.freeze() }
    }

    private static func buildNarrowTimelines(_ meta: AbmpMotionMetadata) -> [Int: [[ScriptImageRecipe.MotionKey]]] {
        var timelines: [Int: [[ScriptImageRecipe.MotionKey]]] = [:]
        for motion in meta.narrowMotions ?? [] {
            guard !motion.layers.isEmpty,
                  motion.layers.allSatisfy({ layer in
                      guard let times = layer.keyTimeValues else { return false }
                      return !times.isEmpty && times.count == layer.keys.count
                  }) else { continue }
            timelines[motion.index] = motion.layers.map { layer in
                zip(layer.keyTimeValues ?? [], layer.keys).map { time, key in
                    ScriptImageRecipe.MotionKey(
                        time: time,
                        type: key.type,
                        offset: key.offset,
                        dualTextureRawInputs: key.dualTextureRawInputs,
                        blend: key.blend,
                        sampling: key.sampling,
                        type1ColorInputs: key.type1ColorInputs,
                        type4ColorInputs: key.type4ColorInputs,
                        type11ColorInputs: key.type11ColorInputs,
                        textureNumbers: key.numbers,
                        sourceAreas: key.sourceAreas,
                        transformFields: key.transformFields,
                        anchorRatioInputs: key.anchorRatioInputs,
                        literalOpacityInput: key.literalOpacityInput,
                        opacityModeInput: key.opacityModeInput,
                        sourceAreaModeInput: key.sourceAreaModeInput,
                        sourceAreaInterpolationFlag: key.sourceAreaInterpolationFlag,
                        sourceAreaStrengthInput: key.sourceAreaStrengthInput,
                        positionModeInput: key.positionModeInput,
                        positionStrengthInput: key.positionStrengthInput,
                        timeControlInputs: key.timeControlInputs,
                        nestedColorCurve: key.nestedColorCurve,
                        type20Input: key.type20Input,
                        particleRasterMode: key.particleRasterMode
                    )
                }
            }
        }
        return timelines
    }

    private static func buildWideTimelines(_ motions: [WideMotion],
                                           actionZeroOnly: Bool = false,
                                           clockInputs: Bool = false,
                                           nestedInputs: Bool = false) -> [Int: [[ScriptImageRecipe.MotionKey]]] {
        var timelines: [Int: [[ScriptImageRecipe.MotionKey]]] = [:]
        for motion in motions {
            if actionZeroOnly && motion.index != 0 { continue }
            guard let layers = motion.layers, !layers.isEmpty,
                  layers.allSatisfy({ !$0.keys.isEmpty }) else { continue }
            timelines[motion.index] = layers.map { layer in
                layer.keys.map { key in
                    var texNumbers: [Int32]? = key.textureMode == 0
                        ? key.textureNumber.map { [$0] }
                        : nil
                    var nestedMotion: ScriptImageRecipe.MotionKey.NestedMotionInput?
                    var nestedLiteral: Bool?
                    var nestedLiteralAtKey: Bool?
                    var colorCurve: ScriptImageRecipe.MotionKey.NestedColorCurve?
                    var maskMode: UInt32?
                    var type20: Type20Motion.Input?
                    var rasterMode: Type20Motion.RasterMode?
                    var posMode: UInt8?
                    var posStrength: Int32?

                    if nestedInputs && key.rawType == 1
                        && key.fillBlend == 0 && key.fillSampling == 0
                        && key.fillTransformWords == [0, 0, 0, 1280, 720, 100, 0, 0, 0, 20]
                        && (key.offset == 403 || key.offset == 843)
                        && (key.time == 0 || key.time == 5000)
                        && key.fillColorFlags == 3,
                       let mode = key.fillColorMode,
                       let strength = key.fillCurveStrength,
                       let additive = key.fillAdditive,
                       let multiplier = key.fillMultiplier {
                        colorCurve = ScriptImageRecipe.MotionKey.NestedColorCurve(
                            mode: mode,
                            strength: strength,
                            additive: additive,
                            multiplier: multiplier
                        )
                    }

                    if key.positionInterpolationEnabled
                        && AbmpMotionParser.positionCurveKeySet.contains(key.sha256) {
                        posMode = key.curveMode
                        posStrength = key.curveStrength
                    }

                    if nestedInputs && key.textureMode == 0 {
                        if let action = key.textureAction,
                           let cMode = key.childTimeMode,
                           let cValue = key.childTimeValue {
                            nestedMotion = ScriptImageRecipe.MotionKey.NestedMotionInput(
                                action: action,
                                mode: cMode,
                                value: cValue
                            )
                            nestedLiteral = key.literalDrawState
                        }
                        if key.literalDrawStateAtKey {
                            nestedLiteralAtKey = true
                        }
                        if let curve = key.nestedColorCurve {
                            colorCurve = curve
                        }
                        if let mMode = key.nestedMaskMode, let second = key.secondTextureNumber {
                            if texNumbers != nil {
                                texNumbers?.append(second)
                            }
                            maskMode = mMode
                        }
                        type20 = key.type20Input
                        rasterMode = key.particleRasterMode
                    }

                    return ScriptImageRecipe.MotionKey(
                        time: key.time,
                        type: key.rawType,
                        offset: key.offset,
                        blend: key.blend,
                        sampling: key.sampling,
                        textureNumbers: texNumbers,
                        sourceAreas: key.sourceAreas,
                        transformFields: key.transformFields,
                        anchorRatioInputs: key.anchorRatioInputs,
                        literalOpacityInput: key.literalOpacityInput,
                        opacityModeInput: key.opacityModeInput,
                        positionModeInput: posMode,
                        positionStrengthInput: posStrength,
                        timeControlInputs: clockInputs ? key.timeControlInputs : nil,
                        nestedMotionInput: nestedMotion,
                        nestedLiteralDrawState: nestedLiteral,
                        nestedLiteralDrawStateAtKey: nestedLiteralAtKey,
                        nestedColorCurve: colorCurve,
                        nestedMaskMode: maskMode,
                        type20Input: type20,
                        particleRasterMode: rasterMode
                    )
                }
            }
        }
        return timelines
    }
}
