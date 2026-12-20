import Foundation

public struct ScriptStringListLine: Encodable, Sendable {
    public let location: ScriptLocation
    public let textSHA256: String
    public let nameSHA256: String?
    public let valueSHA256: String?
    public let comparisonStatus: EvidenceStatus
}

public struct ScriptStringListSummary: Encodable, Sendable {
    public let status: EvidenceStatus = .inferred
    public let source: ScriptLocation
    public let lineCount: Int
    public let nameCount: Int
    public let unresolvedNameCount: Int
    public let lines: [ScriptStringListLine]
    public let scope = "Candidate ASCII-insensitive first-name lookup; Windows locale/codepage equivalence not_tested"
}

/// Distinct from the table component: no comment filter or empty-marker conversion.
struct ScriptStringList: Sendable {
    private static let maximumLineBytes = ScriptTextLimits.maximumValueBytes
    private(set) var rawLines: [String] = []
    private var lineLocations: [ScriptLocation] = []
    private var firstValues: [Data: String] = [:]
    private var entries: [(String,String,ScriptLocation)] = []
    private(set) var summary: ScriptStringListSummary?
    var lineCount: Int { rawLines.count }
    var generatedBytes = 0

    mutating func append(_ text: String, at location: ScriptLocation) throws {
        let bytes = text.utf8.count
        guard rawLines.count < 10_000, bytes <= Self.maximumLineBytes,
              !text.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" || $0.value == 0 }) else {
            throw ResourceError.rejected("list_append_line_outside_profile")
        }
        if let equal = text.firstIndex(of: "=") {
            entries.append((String(text[..<equal]),String(text[text.index(after: equal)...]),location))
        }
        rawLines.append(text)
        lineLocations.append(location)
        generatedBytes += bytes
    }
    mutating func setLine(_ text: String, at index: Int32, location: ScriptLocation) throws {
        guard index >= 0, Int(index) < rawLines.count else {
            throw ResourceError.rejected("list_line_index_out_of_range")
        }
        guard text.utf8.count <= Self.maximumLineBytes,
              !text.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" || $0.value == 0 }) else {
            throw ResourceError.rejected("list_write_line_outside_profile")
        }
        let position = Int(index)
        generatedBytes += max(0, text.utf8.count - rawLines[position].utf8.count)
        rawLines[position] = text
        lineLocations[position] = location
        rebuildEntries()
    }

    mutating func swapLines(_ first: Int32, _ second: Int32) throws {
        let a = Int(first), b = Int(second)
        guard rawLines.indices.contains(a), rawLines.indices.contains(b) else {
            throw ResourceError.rejected("list_line_index_out_of_range")
        }
        guard a != b else { return }
        rawLines.swapAt(a, b)
        lineLocations.swapAt(a, b)
        rebuildEntries()
    }

    private mutating func rebuildEntries() {
        entries = zip(rawLines, lineLocations).compactMap { line, source in
            guard let equal = line.firstIndex(of: "=") else { return nil }
            return (String(line[..<equal]), String(line[line.index(after: equal)...]), source)
        }
    }
    mutating func setValue(_ value: String, for name: String, at location: ScriptLocation,
                           locale: Locale? = nil) throws {
        guard !name.isEmpty, !name.contains("="), locale != nil || name.unicodeScalars.allSatisfy(\.isASCII) else {
            throw ResourceError.rejected("list_write_name_outside_profile")
        }
        let text = name + "=" + value
        guard text.utf8.count <= Self.maximumLineBytes,
              !text.unicodeScalars.contains(where: { $0 == "\r" || $0 == "\n" || $0.value == 0 }) else {
            throw ResourceError.rejected("list_write_line_outside_profile")
        }
        if let index = rawLines.firstIndex(where: { line in
            line.firstIndex(of: "=").map { Self.namesMatch(String(line[..<$0]), name, locale: locale) } ?? false
        }), let entry = entries.firstIndex(where: { Self.namesMatch($0.0, name, locale: locale) }) {
            generatedBytes += max(0, text.utf8.count - rawLines[index].utf8.count)
            rawLines[index] = text
            lineLocations[index] = location
            entries[entry] = (name, value, location)
        } else {
            try append(text, at: location)
        }
    }

    init() {}

    init(data: Data, relativePath: String) throws {
        guard data.count <= 1024*1024 else { throw ResourceError.rejected("list_source_size_limit") }
        let source = try ScriptSource(data: data,relativePath: relativePath)
        var lines: [ScriptStringListLine] = [], cursor = 0, start = 0, number = 0
        let clock = ContinuousClock(), started = ContinuousClock.now
        func checkedTime() throws {
            guard !Task.isCancelled, clock.now - started < .seconds(10) else { throw ResourceError.rejected("list_parse_time_or_cancel_limit") }
        }
        func append(_ end: Int, _ next: Int) throws {
            guard lines.count < 10_000 else { throw ResourceError.rejected("list_line_limit") }
            let text = source.string(start..<end)
            number += 1
            let a = source.scalars[start].bytes.lowerBound
            let b = source.scalars[next-1].bytes.upperBound
            let location = source.location(a..<b,line: number)
            guard text.utf8.count <= Self.maximumLineBytes else { throw ScriptTableFailure(code: "list_line_length_limit",location: location) }
            var nameSHA: String?, valueSHA: String?, comparison: EvidenceStatus = .notTested
            if let equal = text.firstIndex(of: "=") {
                let name = String(text[..<equal]), value = String(text[text.index(after: equal)...])
                nameSHA = Data(name.utf8).sha256Hex; valueSHA = Data(value.utf8).sha256Hex
                comparison = name.unicodeScalars.allSatisfy({ $0.value < 128 }) ? .inferred : .unsupported
                entries.append((name,value,location))
                if comparison == .inferred {
                    let key = Data(asciiLower(name).utf8)
                    if firstValues[key] == nil { firstValues[key] = value }
                }
            }
            rawLines.append(text)
            lineLocations.append(location)
            lines.append(ScriptStringListLine(location: location,textSHA256: Data(text.utf8).sha256Hex,nameSHA256: nameSHA,valueSHA256: valueSHA,comparisonStatus: comparison))
        }
        while cursor < source.scalars.count {
            if cursor % 1024 == 0 { try checkedTime() }
            let scalar = source.scalars[cursor].value
            if scalar == "\r" || scalar == "\n" {
                let end = cursor
                if scalar == "\r", cursor+1 < source.scalars.count, source.scalars[cursor+1].value == "\n" { cursor += 1 }
                cursor += 1; try append(end,cursor); start = cursor
            } else { cursor += 1 }
        }
        if start < cursor { try append(cursor,cursor) }
        try checkedTime()
        summary = ScriptStringListSummary(source: source.location(0..<data.count,line: 1),lineCount: lines.count,nameCount: firstValues.count,
            unresolvedNameCount: lines.filter { $0.comparisonStatus == .unsupported }.count,lines: lines)
    }

    func line(at index: Int32) throws -> String {
        guard index >= 0, Int(index) < rawLines.count else {
            throw ResourceError.rejected("list_line_index_out_of_range")
        }
        return rawLines[Int(index)]
    }

    private static func namesMatch(_ lhs: String, _ rhs: String, locale: Locale?) -> Bool {
        if let locale {
            // Japanese Foundation collation also equates hiragana and katakana.
            // Fold case and width explicitly while retaining the kana distinction.
            let options: String.CompareOptions = [.caseInsensitive, .widthInsensitive]
            return lhs.folding(options: options, locale: locale) == rhs.folding(options: options, locale: locale)
        }
        return asciiLower(lhs).utf8.elementsEqual(asciiLower(rhs).utf8)
    }

    func value(for name: String, locale: Locale? = nil) throws -> String? {
        guard locale != nil || name.unicodeScalars.allSatisfy(\.isASCII) else {
            throw ResourceError.rejected("list_non_ascii_name_comparison_unverified")
        }
        for (candidate,value,location) in entries {
            guard locale != nil || candidate.unicodeScalars.allSatisfy(\.isASCII) else {
                throw ScriptTableFailure(code: "list_name_locale_comparison_required",location: location)
            }
            if Self.namesMatch(candidate, name, locale: locale) { return value.isEmpty ? nil : value }
        }
        return nil
    }

    // The fifth-title splitter at 0x4e65b4 retains quote characters and
    // tests both quote state and bracket depth before accepting a delimiter.
    static func splitUnquoted(_ input: String, separator: Character, stripSpacing: Bool = false,
                              honorQuotes: Bool = false) -> [String] {
        var fields: [String] = []
        var depth = 0
        var quoted = false
        var field = ""
        var lastWasSeparator = false
        let delimiter = separator.unicodeScalars.first
        for scalar in input.unicodeScalars {
            if stripSpacing, scalar == " " || scalar == "\t" || scalar.value == 0xa0 { continue }
            switch scalar {
            case "\"" where honorQuotes: quoted.toggle()
            case "(", "[", "{": depth += 1
            case ")", "]", "}": depth -= 1
            default: break
            }
            if depth == 0, !quoted, scalar == delimiter {
                fields.append(field)
                field = ""
                lastWasSeparator = true
            } else {
                field.unicodeScalars.append(scalar)
                lastWasSeparator = false
            }
        }
        if !field.isEmpty || lastWasSeparator { fields.append(field) }
        return fields
    }

    static func integerCache(_ value: String) throws -> Int32 {
        if let number = ScriptExpression.integerTextCache(value) { return number }
        // 0x408c34 rejects a non-NUL suffix, and 0x415b26 returns the
        // supplied zero default. Successful conversions pass EAX to ResultInt.
        guard !value.contains("\0") else {
            throw ResourceError.rejected("list_integer_cache_outside_reviewed_range")
        }
        let trimmed = value.drop(while: { $0 == " " })
        var digits = trimmed
        let negative = digits.first == "-"
        if negative || digits.first == "+" { digits = digits.dropFirst() }
        if digits.hasPrefix("0x") || digits.hasPrefix("0X") {
            digits = digits.dropFirst(2)
        } else if let first = digits.first, "$xX".contains(first) {
            digits = digits.dropFirst()
        } else {
            return Int64(trimmed).map { Int32(truncatingIfNeeded: $0) } ?? 0
        }
        guard let number = UInt64(digits, radix: 16), digits.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }) else { return 0 }
        return Int32(truncatingIfNeeded: negative ? 0 &- number : number)
    }
}
