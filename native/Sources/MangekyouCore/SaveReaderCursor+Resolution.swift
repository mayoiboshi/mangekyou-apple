import Foundation

extension SaveReaderCursor {
    public func resolveSourcePosition(anchor: ScriptLocation, source: ScriptSource) throws -> ScriptLocation {
        try resolveSourcePosition(anchor: anchor, source: source, slotHeaderVersion: 10)
    }

    package func resolveSourcePosition(anchor: ScriptLocation, source: ScriptSource,
                                       slotHeaderVersion: Int32) throws -> ScriptLocation {
        try Self.resolvePosition(anchor: anchor, source: source, relativeLine: relativeLine,
                                 utf16Position: utf16Position, lineBuffer: lineBuffer,
                                 acceptsIndentedSource: slotHeaderVersion == 11)
    }

    /// Project a known script location into the reader's line and UTF-16 units.
    static func sourceRecordFields(position: ScriptLocation, anchor: ScriptLocation,
                                   source: ScriptSource) throws -> (line: Int32, position: Int32, text: String) {
        guard position.sourceFile.utf8.elementsEqual(source.relativePath.utf8),
              anchor.sourceFile.utf8.elementsEqual(source.relativePath.utf8),
              position.sourceSHA256 == source.sha256, anchor.sourceSHA256 == source.sha256 else {
            throw ResourceError.rejected("save_reader_source_mismatch")
        }
        let (difference, overflow) = position.lineNumber.subtractingReportingOverflow(anchor.lineNumber)
        guard !overflow, let relativeLine = Int32(exactly: difference) else {
            throw ResourceError.rejected("save_reader_cursor_bounds")
        }
        let range = try lineRange(position.lineNumber, in: source)
        let scalars = source.scalars
        let endByte = range.upperBound < scalars.count
            ? scalars[range.upperBound].bytes.lowerBound : source.data.count
        let index = position.byteOffset == endByte ? range.upperBound : range.first {
            scalars[$0].bytes.lowerBound == position.byteOffset
        }
        guard let index, let units = Int32(exactly: source.string(range.lowerBound..<index).utf16.count) else {
            throw ResourceError.rejected("save_reader_cursor_not_scalar_boundary")
        }
        return (relativeLine, units, source.string(range))
    }

    private static func resolvePosition(anchor: ScriptLocation, source: ScriptSource,
                                        relativeLine: Int32, utf16Position: Int32,
                                        lineBuffer: Reference?, acceptsIndentedSource: Bool = false) throws -> ScriptLocation {
        guard anchor.sourceFile.utf8.elementsEqual(source.relativePath.utf8),
              anchor.sourceSHA256 == source.sha256 else {
            throw ResourceError.rejected("save_reader_source_mismatch")
        }
        let (target, overflow) = anchor.lineNumber.addingReportingOverflow(Int(relativeLine))
        guard !overflow, target > 0, utf16Position >= 0 else {
            throw ResourceError.rejected("save_reader_cursor_bounds")
        }
        let range = try lineRange(target, in: source)
        let scalars = source.scalars
        var index = range.lowerBound
        let end = range.upperBound
        if let lineBuffer {
            func matchesBuffer(from start: Int) -> Bool {
                guard let encoded = source.string(start..<end).data(using: .utf16LittleEndian) else { return false }
                return encoded.count == lineBuffer.length && encoded.sha256Hex == lineBuffer.sha256
            }
            if !matchesBuffer(from: index) {
                guard acceptsIndentedSource else {
                    throw ResourceError.rejected("save_reader_line_buffer_differs")
                }
                // The fifth-game saved reader omits leading indentation on observed lines.
                while index < end, scalars[index].value == " " || scalars[index].value == "\t" {
                    index += 1
                }
                guard index > range.lowerBound, matchesBuffer(from: index) else {
                    throw ResourceError.rejected("save_reader_line_buffer_differs")
                }
            }
        }
        var position = Int(utf16Position)
        while index < end, position > 0 {
            position -= scalars[index].value.value > 0xffff ? 2 : 1
            index += 1
        }
        guard position <= 0 else { throw ResourceError.rejected("save_reader_cursor_beyond_line") }
        guard position == 0 else { throw ResourceError.rejected("save_reader_cursor_not_scalar_boundary") }
        let byte = index < scalars.count ? scalars[index].bytes.lowerBound : source.data.count
        return source.location(byte..<byte, line: target)
    }

    private static func lineRange(_ target: Int, in source: ScriptSource) throws -> Range<Int> {
        let scalars = source.scalars
        var index = 0
        var line = 1
        while line < target, index < scalars.count {
            let scalar = scalars[index].value
            index += 1
            if scalar == "\r", index < scalars.count, scalars[index].value == "\n" { index += 1 }
            if scalar == "\r" || scalar == "\n" { line += 1 }
        }
        guard line == target, index < scalars.count else { throw ResourceError.rejected("save_reader_line_unavailable") }
        var end = index
        while end < scalars.count, scalars[end].value != "\r", scalars[end].value != "\n" { end += 1 }
        return index..<end
    }

    static func controlPosition(_ block: ControlBlock, in state: Data,
                                   reader: SaveReaderCursor, anchor: ScriptLocation,
                                   program: ScriptProgram) throws -> ScriptLocation {
        let path = try block.stringReferences[0].utf16Text(in: state)
        let label = try block.stringReferences[1].utf16Text(in: state)
        let readerPath = try reader.scriptPath.utf16Text(in: state)
        let readerLabel = try reader.label.utf16Text(in: state)
        guard try ScriptModuleCatalog.key(path) == ScriptModuleCatalog.key(readerPath),
              Data(asciiLower(label).utf8) == Data(asciiLower(readerLabel).utf8),
              let source = program.sources[Data(anchor.sourceFile.utf8)] else {
            throw ResourceError.rejected("saved_control_anchor_differs_from_reader")
        }
        return try resolvePosition(anchor: anchor, source: source, relativeLine: block.rawValueAt38,
                                   utf16Position: block.rawValueAt3C, lineBuffer: nil)
    }

    static func routineReturnPosition(_ block: ControlBlock, in state: Data,
                                      repository: inout ScriptRepository,
                                      emptyLineText: String? = nil, slotHeaderVersion: Int32 = 10) throws
        -> (position: ScriptLocation, instruction: Int?, program: ScriptProgram,
            anchor: ScriptLocation, status: EvidenceStatus, resolution: String) {
        let path = try block.stringReferences[0].utf16Text(in: state)
        let label = try block.stringReferences[1].utf16Text(in: state)
        let resolved = try resolveLabel(path: path, name: label, repository: &repository)
        guard let source = resolved.program.sources[Data(resolved.location.sourceFile.utf8)] else {
            throw ResourceError.rejected("saved_return_source_unavailable")
        }
        let records = resolved.program.document.records
        let savedReader = try SaveReaderCursor(threadState: state)
        var lineTagExpansions: [Data: [String]] = [:]
        if savedReader.replaceEnableByte != 0 {
            for replacement in savedReader.replacements {
                let key = try replacement.firstText.utf16Text(in: state)
                let value = try replacement.secondText.utf16Text(in: state)
                guard key.hasPrefix("^") else { continue }
                let fields = value.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
                lineTagExpansions[Data(asciiLower(key).utf8)] = fields
            }
        }
        if let prefix = emptyLineText, SaveReaderCursor.blankLinePrefixLabel(prefix) != nil,
           Int(block.rawValueAt3C) == prefix.utf16.count,
           let start = try? resolvePosition(anchor: resolved.location, source: source,
               relativeLine: block.rawValueAt38, utf16Position: 0, lineBuffer: nil) {
            let matches = records.indices.filter { index in
                let record = records[index]
                return record.kind == .empty && record.location.sourceFile == start.sourceFile &&
                    record.location.sourceSHA256 == start.sourceSHA256 &&
                    record.location.byteOffset == start.byteOffset && record.location.lineNumber == start.lineNumber
            }
            if matches.count == 1, matches[0] + 1 < records.count {
                let emptyIndex = matches[0]
                let blankRun = records[emptyIndex]
                let successor = records[emptyIndex + 1]
                if blankRun.lineCount > 0,
                   successor.location.lineNumber == blankRun.location.lineNumber + blankRun.lineCount,
                   successor.location.byteOffset == blankRun.location.byteOffset + blankRun.location.byteLength {
                    // On EXE SHA-256 ad02b1115887b8e5b453d4b5760077e8b63e153bba1161e1704209cf3db5cda5,
                    // FUN_00695a7c refills when
                    // Pos >= the current line length; FUN_00695c24 advances
                    // Line by one and FUN_0069630c resets Pos to zero. Thus a
                    // saved prefix cursor positioned at an empty span resumes
                    // at the first following source record. This verifies the
                    // pinned local source mapping only, not native execution.
                    return (start, emptyIndex + 1, resolved.program, resolved.location,
                            .verified, "verified_blank_line_successor")
                }
            }
        }
        let position: ScriptLocation
        do {
            position = try resolvePosition(anchor: resolved.location, source: source,
                relativeLine: block.rawValueAt38, utf16Position: block.rawValueAt3C, lineBuffer: nil)
        } catch ResourceError.rejected("save_reader_cursor_beyond_line") where slotHeaderVersion == 11 {
            let fields = lineTagExpansions[Data("^select".utf8)]
            guard let index = try fifthSelectionReturnIndex(block, state: state, reader: savedReader,
                caller: resolved.program, anchor: resolved.location, fields: fields, repository: &repository) else {
                throw ResourceError.rejected("save_reader_cursor_beyond_line")
            }
            return (records[index].location, index, resolved.program, resolved.location, .inferred,
                    "inferred_v11_saved_selection_successor")
        }
        if let instruction = try? resolved.program.saveCommandIndex(position) {
            return (position, instruction, resolved.program, resolved.location,
                    .verified, "unique_pinned_source_command_boundary")
        }
        let calls = records.indices.dropLast().filter { index in
            let record = records[index]
            let location = record.location
            let adjacent = location.sourceFile.utf8.elementsEqual(position.sourceFile.utf8) &&
                location.sourceSHA256 == position.sourceSHA256 && location.lineNumber == position.lineNumber &&
                location.byteOffset + location.byteLength == position.byteOffset
            if adjacent, record.kind == .command && record.command.map(asciiLower) == "sub" { return true }
            guard record.kind == .lineTag, let tag = record.command,
                  let fields = lineTagExpansions[Data(asciiLower("^" + tag).utf8)], record.fields.count <= 16 else {
                return false
            }
            // An older Mac snow-scene slot stores the cursor inside this
            // pinned selection line. The callee is checked when staging the
            // saved call, so resume from the following selection-label tag.
            let legacySnowSelection = block.rawState == 1 && block.rawValueAt3C == 15 &&
                position.sourceSHA256 == "5ecaa130e406caa6f90a981a2e2152fce94edbba3350527b34d258d46be0767d" &&
                position.lineNumber == 3161 && position.byteOffset == 25278 &&
                location.sourceFile == position.sourceFile && location.sourceSHA256 == position.sourceSHA256 &&
                location.lineNumber == position.lineNumber && location.byteOffset == 25248 &&
                asciiLower(tag) == "select" && fields == ["\\sub", "@@!Avg_SelectExcute", ""] &&
                records.indices.contains(index + 2) && records[index + 1].kind == .layout &&
                records[index + 1].location.byteOffset == location.byteOffset + location.byteLength &&
                records[index + 2].kind == .lineTag && records[index + 2].command.map(asciiLower) == "selectlabel" &&
                records[index + 2].location.lineNumber == position.lineNumber + 1
            guard adjacent || legacySnowSelection else { return false }
            let packed = fields.count >= 3 && fields[0] == "\\subp" && fields[2].isEmpty
            let ordinary = (2...3).contains(fields.count) && fields[0] == "\\sub" &&
                ((fields.count == 3 && (fields[2].isEmpty || asciiLower(fields[2]) == "self")) ||
                 record.fields.isEmpty)
            return packed || (ordinary && record.fields.allSatisfy { $0.key == nil })
        }
        guard calls.count == 1 else {
            return (position, nil, resolved.program, resolved.location,
                    .unsupported, "no_unique_adjacent_local_call_successor")
        }
        let call = records[calls[0]]
        let isLineTag = call.kind == .lineTag
        // This local cursor mapping recognizes both literal sub calls and a
        // registered line-tag expansion to a local sub call. The latter stays
        // inferred because line-tag dispatch is a candidate host path.
        return (position, calls[0] + 1, resolved.program, resolved.location,
                isLineTag ? .inferred : .verified,
                isLineTag ? "inferred_adjacent_line_tag_successor" : "unique_adjacent_sub_successor")
    }

    /// The v11 selection frame stores the expanded call column. Require the
    /// saved arguments to match before mapping the caller's source candidate.
    private static func fifthSelectionReturnIndex(_ block: ControlBlock, state: Data,
                                                   reader: SaveReaderCursor, caller: ScriptProgram,
                                                   anchor: ScriptLocation, fields: [String]?,
                                                   repository: inout ScriptRepository) throws -> Int? {
        let callback = "@@!Avg_SelectExcute"
        guard block.rawState == 1, reader.routines.count == 2,
              fields == ["\\sub", callback, ""], let callbackIndex = try? caller.label(callback) else {
            return nil
        }
        let active = try reader.resolveLabel(in: state, repository: &repository)
        let records = caller.document.records
        guard records[callbackIndex].location == active.location else { return nil }
        let choiceLine = anchor.lineNumber + Int(block.rawValueAt38) - 4
        let choices = records.indices.dropLast(2).filter { index in
            let record = records[index]
            let next = records[index + 2]
            return record.kind == .lineTag && record.command.map(asciiLower) == "select" &&
                record.location.sourceFile == anchor.sourceFile && record.location.sourceSHA256 == anchor.sourceSHA256 &&
                record.location.lineNumber == choiceLine && record.fields.count == 2 &&
                record.fields.allSatisfy { $0.key == nil } && records[index + 1].kind == .layout &&
                next.kind == .lineTag && next.command.map(asciiLower) == "selectlabel" &&
                next.location.sourceFile == anchor.sourceFile && next.location.lineNumber == choiceLine + 1
        }
        guard choices.count == 1 else { return nil }
        let index = choices[0]
        let arguments = records[index].fields
        let column = ("\\sub," + callback + ",").utf16.count +
            arguments.reduce(0) { $0 + 1 + $1.raw.utf16.count }
        guard column == Int(block.rawValueAt3C) else { return nil }
        let offset = try SaveStatePrefix(state: state, after: reader).locateCalVal(in: state)
        let arrays = try SaveVariableArrays.readCalVal(state: state, at: offset, slotHeaderVersion: 11)
        var savedCount: Int32?
        var savedStrings: [String]?
        let summary = try arrays.summary(in: state, at: offset) { slot, _, group in
            guard slot == 1 else { return }
            for record in group.records {
                switch (asciiLower(record.textFields[0]), record.values) {
                case ("paramcount", .integers(let values)) where values.count == 1: savedCount = values[0]
                case ("paramstr", .strings(let values)) where values.count == 16: savedStrings = values
                default: break
                }
            }
        }
        guard summary.indexed.status == .verified, summary.indexed.groupCount == 2,
              savedCount == Int32(arguments.count), let savedStrings,
              zip(savedStrings, arguments).allSatisfy({ $0.utf8.elementsEqual($1.value.utf8) }) else { return nil }
        return index + 1
    }

    /// Resolve a saved label against the explicitly selected script catalog.
    public func resolveLabel(in state: Data, repository: inout ScriptRepository) throws -> (location: ScriptLocation, program: ScriptProgram) {
        let path = try scriptPath.utf16Text(in: state)
        let name = try label.utf16Text(in: state)
        return try Self.resolveLabel(path: path, name: name, repository: &repository)
    }

    func resolveResumeInstruction(in state: Data, repository: inout ScriptRepository, slotHeaderVersion: Int32 = 10) throws
        -> (location: ScriptLocation, program: ScriptProgram, index: Int) {
        let resolved = try resolveLabel(in: state, repository: &repository)
        let position = try resolved.program.sourcePosition(for: self, anchor: resolved.location,
                                                           slotHeaderVersion: slotHeaderVersion)
        let index = try resolved.program.savedResumeIndex(position, reader: self)
        return (resolved.location, resolved.program, index)
    }

    private static func resolveLabel(path: String, name: String,
                                     repository: inout ScriptRepository) throws -> (location: ScriptLocation, program: ScriptProgram) {
        guard !path.isEmpty, !path.contains("\0"), !name.isEmpty, !name.contains("\0") else {
            throw ResourceError.rejected("invalid_save_reader_reference")
        }
        let program = try repository.load(path)
        let index = try program.label(name.hasPrefix("@@") ? name : "@@" + name)
        return (program.document.records[index].location, program)
    }

    static func blankLinePrefixLabel(_ prefix: String) -> String? {
        let fields = prefix.split(separator: ",", omittingEmptySubsequences: false)
        let validSubp = fields.count == 2 && fields[0] == "\\subp"
        let validSub = fields[0] == "\\sub" &&
            (fields.count == 2 || (fields.count == 3 && (fields[2].isEmpty || asciiLower(String(fields[2])) == "self")))
        guard validSubp || validSub, fields[1].hasPrefix("@@") else { return nil }
        return String(fields[1])
    }
}
