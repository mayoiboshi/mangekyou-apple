import Foundation

/// Title 3 TImoReader record following the script thread in decoded save data.
package struct SaveLegacyReader: Encodable {
    struct Replacement: Encodable {
        let firstText: SaveReaderCursor.Reference
        let secondText: SaveReaderCursor.Reference
        let rawField: Int32
    }

    package struct SourcePosition: Encodable {
        let anchor: ScriptLocation
        let position: ScriptLocation
    }

    package struct CommandPosition: Encodable {
        let source: SourcePosition
        let instructionIndex: Int
        let command: ScriptLocation
    }

    let decodedOffset: Int
    let scriptPath: SaveReaderCursor.Reference
    let label: SaveReaderCursor.Reference
    let relativeLine: Int32
    let bufferBytePosition: Int32
    let lineBuffer: SaveReaderCursor.Reference
    let opaqueFixedFields: SaveReaderCursor.Reference
    let replacements: [Replacement]
    let nextDecodedOffset: Int

    static func encodeRecord(scriptPath: String, label: String, relativeLine: Int32,
                             lineBuffer: Data, bytePosition: Int, opaqueFields: Data,
                             replacements: [(String, String, Int32)]) throws -> Data {
        guard lineBuffer.count <= Int(UInt16.max), (0...lineBuffer.count).contains(bytePosition),
              String(data: lineBuffer, encoding: scriptCP932Encoding) != nil,
              String(data: lineBuffer.prefix(bytePosition), encoding: scriptCP932Encoding) != nil,
              opaqueFields.count == 257, replacements.count <= 4096 else {
            throw ResourceError.rejected("legacy_reader_write_bounds")
        }
        var record = Data()
        func appendInteger<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { record.append(contentsOf: $0) }
        }
        func appendANSI(_ bytes: Data) throws {
            guard let length = UInt16(exactly: bytes.count),
                  record.count + 2 + bytes.count <= SaveEnvelope.maxFileBytes - 4 else {
                throw ResourceError.rejected("legacy_reader_write_string_bounds")
            }
            appendInteger(length)
            record.append(bytes)
        }
        for text in [scriptPath, label] {
            let bytes = try encodeScriptCP932(text)
            guard bytes.count <= 127 else { throw ResourceError.rejected("legacy_reader_short_string_bounds") }
            record.append(UInt8(bytes.count))
            record.append(bytes)
            record.append(Data(repeating: 0, count: 127 - bytes.count))
        }
        appendInteger(relativeLine)
        appendInteger(Int32(bytePosition))
        record.append(opaqueFields)
        try appendANSI(lineBuffer)
        appendInteger(Int32(replacements.count))
        for (first, second, field) in replacements {
            try appendANSI(encodeScriptCP932(first))
            try appendANSI(encodeScriptCP932(second))
            appendInteger(field)
        }
        return record
    }

    package init(state: Data, decodedOffset: Int) throws {
        guard (0...state.count).contains(decodedOffset), state.count <= SaveEnvelope.maxFileBytes else {
            throw ResourceError.rejected("legacy_reader_offset_bounds")
        }
        self.decodedOffset = decodedOffset
        (scriptPath, label, relativeLine, bufferBytePosition, lineBuffer, opaqueFixedFields,
         replacements, nextDecodedOffset) =
            try state.withUnsafeBytes { bytes in
                var offset = decodedOffset
                func take(_ length: Int) throws -> Int {
                    guard length <= bytes.count - offset else {
                        throw ResourceError.rejected("truncated_legacy_reader_record")
                    }
                    defer { offset += length }
                    return offset
                }
                func integer() throws -> Int32 {
                    Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: try take(4), as: Int32.self))
                }
                func reference(start: Int, length: Int) -> SaveReaderCursor.Reference {
                    .init(decodedOffset: start, length: length, sha256: Data(bytes[start..<(start + length)]).sha256Hex)
                }
                func shortString() throws -> SaveReaderCursor.Reference {
                    let start = try take(128)
                    let length = Int(bytes[start])
                    guard length <= 127 else { throw ResourceError.rejected("legacy_reader_short_string_bounds") }
                    return reference(start: start + 1, length: length)
                }
                func ansiString() throws -> SaveReaderCursor.Reference {
                    let length = Int(UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: try take(2), as: UInt16.self)))
                    return reference(start: try take(length), length: length)
                }
                // 0x52c77d reads a 521-byte fixed record. The path and label occupy its first two shortstrings.
                let path = try shortString()
                let label = try shortString()
                let line = try integer()
                let position = try integer()
                let opaqueStart = try take(257)
                let opaque = reference(start: opaqueStart, length: 257)
                let buffer = try ansiString()
                let count = Int(try integer())
                guard (0...4096).contains(count), count <= (bytes.count - offset) / 8 else {
                    throw ResourceError.rejected("legacy_reader_replacement_count")
                }
                var rules: [Replacement] = []
                rules.reserveCapacity(count)
                for _ in 0..<count {
                    rules.append(try .init(firstText: ansiString(), secondText: ansiString(), rawField: integer()))
                }
                return (path, label, line, position, buffer, opaque, rules, offset)
            }
    }

    func hasZeroedOpaqueFixedFields(in state: Data) throws -> Bool {
        try opaqueFixedFields.verifiedBytes(in: state).allSatisfy { $0 == 0 }
    }

    static func encodeRuntimeConfiguration(textPrefix: String?, emptyLinePrefix: String?,
                                           replacementsEnabled: Bool) throws -> Data {
        // GameThread's rep setters write the two ShortString[127] fields at
        // TImoReader +0x149 and +0x1c9, following the replace byte at +0x148.
        var fields = Data([replacementsEnabled ? 1 : 0])
        for text in [textPrefix ?? "", emptyLinePrefix ?? ""] {
            let bytes = try encodeScriptCP932(text)
            guard bytes.count <= 127 else {
                throw ResourceError.rejected("legacy_reader_prefix_write_bounds")
            }
            fields.append(UInt8(bytes.count))
            fields.append(bytes)
            fields.append(contentsOf: repeatElement(UInt8(0), count: 127 - bytes.count))
        }
        return fields
    }

    func restoreRuntimeConfiguration(in state: Data, storage: inout ScriptStorage) throws {
        let fields = try opaqueFixedFields.verifiedBytes(in: state)
        guard fields[0] <= 1, replacements.count <= 512,
              fields[0] == 1 || replacements.isEmpty else {
            throw ResourceError.rejected("legacy_reader_replacements_outside_profile")
        }
        func prefix(at offset: Int) throws -> String? {
            let length = Int(fields[offset])
            guard length <= 127,
                  let text = String(data: fields.subdata(in: (offset + 1)..<(offset + 1 + length)),
                                    encoding: scriptCP932Encoding),
                  !text.unicodeScalars.contains(where: { $0.value < 32 }) else {
                throw ResourceError.rejected("legacy_reader_prefix_outside_profile")
            }
            return text.isEmpty ? nil : text
        }
        storage.exceptTextPrefix = try prefix(at: 1)
        storage.noWordLineText = try prefix(at: 129)
        for item in replacements {
            let key = try item.firstText.cp932Text(in: state)
            guard item.rawField == 0, key.hasPrefix("^"),
                  storage.replacementRules[Data(asciiLower(key).utf8)] == nil else {
                throw ResourceError.rejected("legacy_reader_replacement_entry_outside_profile")
            }
            try storage.registerReplacement(key: key, value: item.secondText.cp932Text(in: state))
        }
    }

    private struct PhysicalLine: Hashable {
        let file: Data
        let line: Int

        init(file: Data, line: Int) {
            self.file = file
            self.line = line
        }

        init(_ location: ScriptLocation) {
            self.init(file: Data(location.sourceFile.utf8), line: location.lineNumber)
        }
    }

    /// Confirm the saved buffer before mapping the native byte cursor into a pinned source.
    package func resolveSourcePosition(in state: Data, repository: inout ScriptRepository) throws -> SourcePosition {
        let resolved = try SaveReaderCursor.resolveLabel(path: scriptPath.cp932Text(in: state),
                                                        name: label.cp932Text(in: state), repository: &repository)
        return try resolveSourcePosition(in: state, resolved: resolved)
    }

    /// Confirm a compiled command at the exact pinned cursor boundary.
    package func resolveCommandPosition(in state: Data, repository: inout ScriptRepository) throws -> CommandPosition {
        try resolveCommandContext(in: state, repository: &repository).position
    }

    func resolveCommandContext(in state: Data, repository: inout ScriptRepository) throws
        -> (position: CommandPosition, program: ScriptProgram) {
        let resolved = try SaveReaderCursor.resolveLabel(path: scriptPath.cp932Text(in: state),
                                                        name: label.cp932Text(in: state), repository: &repository)
        let sourcePosition = try resolveSourcePosition(in: state, resolved: resolved)
        let index = try resolved.program.saveCommandIndex(sourcePosition.position)
        let position = CommandPosition(source: sourcePosition, instructionIndex: index,
                                       command: resolved.program.document.records[index].location)
        return (position, resolved.program)
    }

    func resolveSuspendedContext(in state: Data, repository: inout ScriptRepository, command: String) throws
        -> (position: SourcePosition, program: ScriptProgram, successorIndex: Int) {
        let resolved = try SaveReaderCursor.resolveLabel(path: scriptPath.cp932Text(in: state),
                                                        name: label.cp932Text(in: state), repository: &repository)
        let position = try resolveSourcePosition(in: state, resolved: resolved)
        let successor = try resolved.program.savedWaitSuccessor(position.position, command: command)
        return (position, resolved.program, successor)
    }

    private func resolveSourcePosition(in state: Data, resolved: (location: ScriptLocation,
                                                                program: ScriptProgram)) throws -> SourcePosition {
        let anchor = resolved.location
        guard bufferBytePosition >= 0 else {
            throw ResourceError.rejected("legacy_reader_cursor_bounds")
        }
        let buffer = try lineBuffer.verifiedBytes(in: state)
        let target = try readerLine(in: resolved.program, at: anchor, buffer: buffer)
        var cooked = Data()
        for index in target.retained {
            cooked.append(contentsOf: target.source.data[target.source.scalars[index].bytes])
        }
        guard buffer == cooked else {
            throw ResourceError.rejected("legacy_reader_line_buffer_differs")
        }
        var remaining = Int(bufferBytePosition)
        for index in target.retained {
            let bytes = target.source.scalars[index].bytes
            if remaining == 0 {
                return .init(anchor: anchor, position: target.source.location(bytes.lowerBound..<bytes.lowerBound,
                                                                             line: target.line))
            }
            guard remaining >= bytes.count else {
                throw ResourceError.rejected("legacy_reader_cursor_not_scalar_boundary")
            }
            remaining -= bytes.count
        }
        guard remaining == 0 else { throw ResourceError.rejected("legacy_reader_cursor_beyond_line") }
        let end = target.retained.last.map { target.source.scalars[$0].bytes.upperBound } ??
            (target.range.lowerBound < target.source.scalars.count
                ? target.source.scalars[target.range.lowerBound].bytes.lowerBound : target.source.data.count)
        return .init(anchor: anchor, position: target.source.location(end..<end, line: target.line))
    }

    private func readerLine(in program: ScriptProgram, at anchor: ScriptLocation, buffer: Data) throws
        -> (source: ScriptSource, line: Int, range: Range<Int>, retained: [Int]) {
        guard let source = program.sources[Data(anchor.sourceFile.utf8)],
              source.sha256 == anchor.sourceSHA256, source.encoding == "cp932" else {
            throw ResourceError.rejected("legacy_reader_source_encoding")
        }
        let (number, overflow) = anchor.lineNumber.addingReportingOverflow(Int(relativeLine))
        if !program.includesExpanded {
            guard !overflow, number > 0 else { throw ResourceError.rejected("legacy_reader_cursor_bounds") }
            let line = try SaveReaderCursor.lineRange(number, in: source)
            return (source, number, line, Array(line))
        }
        if !overflow, number > 0, let line = try? SaveReaderCursor.lineRange(number, in: source) {
            let between = min(anchor.lineNumber, number)...max(anchor.lineNumber, number)
            let crossesInclude = program.document.records.contains {
                $0.kind == .include && $0.location.sourceSHA256 == source.sha256 &&
                    $0.location.sourceFile.utf8.elementsEqual(source.relativePath.utf8) &&
                    between.contains($0.location.lineNumber)
            }
            if !crossesInclude {
                let physical = line.flatMap { source.data[source.scalars[$0].bytes] }
                if buffer.elementsEqual(physical) {
                    return (source, number, line, Array(line))
                }
            }
        }
        return try expandedLine(in: program, at: anchor)
    }

    private func expandedLine(in program: ScriptProgram, at anchor: ScriptLocation) throws
        -> (source: ScriptSource, line: Int, range: Range<Int>, retained: [Int]) {
        var ordinal: Int?
        var lines: [PhysicalLine] = []
        var previous: PhysicalLine?
        var markers: [PhysicalLine: String] = [:]
        for record in program.document.records where record.kind != .layout && record.kind != .bom {
            let physical = PhysicalLine(record.location)
            if record.kind == .include || record.kind == .label {
                let prefix = record.kind == .include ? "@@@" : "@@"
                markers[physical] = prefix + (record.identifier ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            }
            if record.kind == .include {
                // 0x52c2cb/0x52c321 replace the directive with the included lines.
                // Keep separate occurrences even when consecutive includes share a file.
                previous = nil
                continue
            }
            if physical != previous {
                lines.append(physical)
                previous = physical
            }
            if record.kind == .label, record.location == anchor { ordinal = lines.count - 1 }
        }
        guard let ordinal else { throw ResourceError.rejected("legacy_reader_anchor_unavailable") }
        let (offset, overflow) = ordinal.addingReportingOverflow(Int(relativeLine))
        guard !overflow, lines.indices.contains(offset) else {
            throw ResourceError.rejected("legacy_reader_cursor_bounds")
        }
        let target = lines[offset]
        var resolved: (source: ScriptSource, line: Int, range: Range<Int>, retained: [Int])?
        // Validate the native directive preprocessing against the pinned expansion.
        // Comments can change which physical lines register labels or expand includes.
        for (file, source) in program.sources {
            guard source.encoding == "cp932" else { throw ResourceError.rejected("legacy_reader_source_encoding") }
            let scalars = source.scalars
            var insideBlockComment = false
            var start = 0
            var number = 1
            while start < scalars.count {
                var end = start
                while end < scalars.count, scalars[end].value != "\r", scalars[end].value != "\n" { end += 1 }
                let range = start..<end
                let retained = Self.retainedScalars(in: range, source: source, insideBlockComment: &insideBlockComment)
                let physical = PhysicalLine(file: file, line: number)
                let visible = retained.drop(while: { scalars[$0].value.value <= 32 })
                if scalarsAtMarker(visible, in: source) || markers[physical] != nil {
                    let text = String(String.UnicodeScalarView(visible.map { scalars[$0].value }))
                        .trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
                    guard text == markers[physical] else {
                        throw ResourceError.rejected("legacy_reader_native_directive_differs")
                    }
                }
                if file == target.file, number == target.line { resolved = (source, number, range, retained) }
                guard end < scalars.count else { break }
                if scalars[end].value == "\r" {
                    end += 1
                    guard end < scalars.count, scalars[end].value == "\n" else {
                        throw ResourceError.rejected("legacy_reader_include_line_endings")
                    }
                }
                start = end + 1
                number += 1
            }
        }
        guard let resolved else { throw ResourceError.rejected("legacy_reader_line_unavailable") }
        return resolved
    }

    private func scalarsAtMarker(_ indices: ArraySlice<Int>, in source: ScriptSource) -> Bool {
        indices.count >= 2 && source.scalars[indices[indices.startIndex]].value == "@" &&
            source.scalars[indices[indices.startIndex + 1]].value == "@"
    }

    /// Convert a physical cursor into the bytes consumed from its preprocessed line.
    static func consumedLineBytes(at position: ScriptLocation, in source: ScriptSource) throws -> Data {
        guard source.encoding == "cp932", position.sourceFile == source.relativePath,
              position.sourceSHA256 == source.sha256 else {
            throw ResourceError.rejected("legacy_return_source_mismatch")
        }
        let line = try SaveReaderCursor.lineRange(position.lineNumber, in: source)
        let scalars = source.scalars
        let start = line.lowerBound < scalars.count ? scalars[line.lowerBound].bytes.lowerBound : source.data.count
        let end = line.last.map { scalars[$0].bytes.upperBound } ?? start
        let cursor = position.byteOffset
        guard (start...end).contains(cursor), cursor == end || line.contains(where: { scalars[$0].bytes.lowerBound == cursor }) else {
            throw ResourceError.rejected("legacy_return_cursor_not_scalar_boundary")
        }
        var insideComment = false
        var first = 0
        while first < line.lowerBound {
            var last = first
            while last < line.lowerBound, scalars[last].value != "\r", scalars[last].value != "\n" { last += 1 }
            _ = retainedScalars(in: first..<last, source: source, insideBlockComment: &insideComment)
            first = last
            while first < line.lowerBound, scalars[first].value == "\r" || scalars[first].value == "\n" { first += 1 }
        }
        var bytes = Data()
        for index in retainedScalars(in: line, source: source, insideBlockComment: &insideComment) {
            let span = scalars[index].bytes
            guard span.upperBound <= cursor else { break }
            bytes.append(source.data[span])
        }
        return bytes
    }

    /// The reader cooks one ANSI line per physical line at 0x52be68. Preserve
    /// the scalars' original byte positions while removing tabs and comments.
    private static func retainedScalars(in range: Range<Int>, source: ScriptSource,
                                 insideBlockComment: inout Bool) -> [Int] {
        let scalars = source.scalars
        var retained: [Int] = []
        var quoted = false
        var index = range.lowerBound
        while index < range.upperBound {
            let value = scalars[index].value
            if value == "\"" { quoted.toggle() }
            if !quoted, index + 1 < range.upperBound {
                let next = scalars[index + 1].value
                if value == "/", next == "/" { break }
                if (value == "/" && next == "*") || (value == "*" && next == "/") {
                    insideBlockComment = value == "/"
                    index += 2
                    continue
                }
            }
            if value != "\t" && !insideBlockComment { retained.append(index) }
            index += 1
        }
        return retained
    }
}
