import Foundation

extension ScriptProgram {
    public func sourcePosition(for cursor: SaveReaderCursor, anchor: ScriptLocation) throws -> ScriptLocation {
        try sourcePosition(for: cursor, anchor: anchor, slotHeaderVersion: 10)
    }

    package func sourcePosition(for cursor: SaveReaderCursor, anchor: ScriptLocation,
                                slotHeaderVersion: Int32) throws -> ScriptLocation {
        guard document.records.contains(where: { $0.kind == .label && $0.location == anchor }) else {
            throw ResourceError.rejected("save_reader_anchor_not_label")
        }
        guard let source = sources[Data(anchor.sourceFile.utf8)] else {
            throw ResourceError.rejected("save_reader_source_unavailable")
        }
        return try cursor.resolveSourcePosition(anchor: anchor, source: source, slotHeaderVersion: slotHeaderVersion)
    }

    public func commandAtSavePosition(_ position: ScriptLocation) throws -> ScriptLocation {
        try saveCommandBoundary(position).location
    }

    /// Static nesting at the saved command. Active branch and loop state must be restored separately.
    public func saveCommandBoundary(_ position: ScriptLocation) throws -> (location: ScriptLocation, controlDepth: Int) {
        let index = try saveCommandIndex(position)
        return (document.records[index].location, ancestors[index].count)
    }

    /// Build fields for a dispatched command, including the post-command
    /// position used by a suspended native timed wait.
    func savedReaderFields(commandIndex: Int, anchor: ScriptLocation, afterWaitCommand: String? = nil)
        throws -> (line: Int32, position: Int32, text: String) {
        let records = document.records
        guard records.indices.contains(commandIndex), records[commandIndex].kind == .command else {
            throw ResourceError.rejected("save_reader_command_index_unavailable")
        }
        let location = records[commandIndex].location
        guard let source = sources[Data(location.sourceFile.utf8)] else {
            throw ResourceError.rejected("save_reader_source_mismatch")
        }
        let byte = location.byteOffset + (afterWaitCommand != nil ? location.byteLength : 0)
        let cursor = source.location(byte..<byte, line: location.lineNumber)
        if let afterWaitCommand {
            guard records[commandIndex].command.map(asciiLower) == afterWaitCommand else {
                throw ResourceError.rejected("save_timed_wait_successor_unresolved")
            }
            _ = try savedWaitSuccessor(cursor, command: afterWaitCommand)
        } else if try saveCommandIndex(cursor) != commandIndex {
            throw ResourceError.rejected("save_reader_command_index_unavailable")
        }
        return try SaveReaderCursor.sourceRecordFields(position: cursor, anchor: anchor, source: source)
    }

    package func savedResumeIndex(_ position: ScriptLocation, reader: SaveReaderCursor,
                                  slotHeaderVersion: Int32 = 10) throws -> Int {
        if reader.routines.last?.rawState == 2 {
            return try savedWaitSuccessor(position, command: "stop")
        }
        if reader.routines.last?.rawState == 3 {
            return try savedTimedWaitSuccessor(position)
        }
        if reader.routines.last?.rawState == 4 {
            return try savedWaitSuccessor(position, command: "clk")
        }
        // Inferred from the Snow V11 auto-save: the normalized cursor ends at
        // the final command's end, so resume at the next authored instruction.
        if slotHeaderVersion == 11, position.byteLength == 0,
           reader.lineBuffer.length.isMultiple(of: 2),
           Int32(exactly: reader.lineBuffer.length / 2) == reader.utf16Position,
           let command = document.records.indices.last(where: { index in
               let record = document.records[index]
               return record.kind == .command &&
                   record.location.sourceFile.utf8.elementsEqual(position.sourceFile.utf8) &&
                   record.location.sourceSHA256 == position.sourceSHA256 &&
                   record.location.lineNumber == position.lineNumber &&
                   record.location.byteOffset + record.location.byteLength == position.byteOffset
           }),
           let next = document.records.indices.dropFirst(command + 1).first(where: {
               ![.layout, .comment].contains(document.records[$0].kind)
           }) {
            return next
        }
        return try saveCommandIndex(position)
    }

    /// Accept only a saved one-operand literal callback that matches its source command.
    func validateSavedStop(_ position: ScriptLocation, label: String) throws {
        let matches = document.records.filter { record in
            record.kind == .command && record.command.map(asciiLower) == "stop" &&
            record.location.sourceFile == position.sourceFile &&
            record.location.sourceSHA256 == position.sourceSHA256 &&
            record.location.lineNumber == position.lineNumber &&
            record.location.byteOffset + record.location.byteLength == position.byteOffset
        }
        guard position.byteLength == 0, label.hasPrefix("@@"), matches.count == 1,
              matches[0].fields.count == 1, matches[0].fields[0].key == nil,
              matches[0].fields[0].raw == label else {
            throw ResourceError.rejected("saved_stop_callback_source_mismatch")
        }
        let callback = try self.label(label)
        guard ancestors[callback].isEmpty else {
            throw ResourceError.rejected("saved_stop_callback_inside_control")
        }
    }

    /// Native timed waits leave the reader after the dispatched command.
    func savedTimedWaitSuccessor(_ position: ScriptLocation) throws -> Int {
        try savedWaitSuccessor(position, command: "wait")
    }

    private func savedWaitSuccessor(_ position: ScriptLocation, command: String) throws -> Int {
        let records = document.records
        let waits = records.indices.filter {
            let record = records[$0]
            let location = record.location
            return record.kind == .command && record.command.map(asciiLower) == command &&
                location.sourceFile.utf8.elementsEqual(position.sourceFile.utf8) &&
                location.sourceSHA256 == position.sourceSHA256 && location.lineNumber == position.lineNumber &&
                location.byteOffset + location.byteLength == position.byteOffset
        }
        guard position.byteLength == 0, waits.count == 1,
              let next = records.indices.dropFirst(waits[0] + 1).first(where: {
                  ![.layout, .comment].contains(records[$0].kind)
              }), records[next].location.sourceFile.utf8.elementsEqual(position.sourceFile.utf8) else {
            throw ResourceError.rejected(command == "clk" ? "save_click_wait_successor_unresolved" : "save_timed_wait_successor_unresolved")
        }
        return next
    }

    func saveCommandIndex(_ position: ScriptLocation) throws -> Int {
        guard position.byteLength == 0 else { throw ResourceError.rejected("save_reader_position_not_cursor") }
        let matches = document.records.indices.filter {
            let record = document.records[$0]
            return record.kind == .command && record.location.sourceFile.utf8.elementsEqual(position.sourceFile.utf8)
                && record.location.sourceSHA256 == position.sourceSHA256
                && record.location.byteOffset == position.byteOffset
                && record.location.lineNumber == position.lineNumber
        }
        guard matches.count == 1 else {
            throw ResourceError.rejected(matches.isEmpty ? "save_command_boundary_missing" : "save_command_boundary_ambiguous")
        }
        return matches[0]
    }
}
