import Foundation

/// Third-title TScriptThread prefix at the start of the decoded slot state.
package struct SaveLegacyThread: Encodable {
    struct ControlBlock: Encodable {
        let firstText: SaveReaderCursor.Reference
        let rawState: UInt8
        let secondText: SaveReaderCursor.Reference
        let firstValue: Int32
        let secondValue: Int32
        let strings: [SaveReaderCursor.Reference]

        // On EXE b79bc6069d20…, FUN_00550d38 maps object +8 runtime states to
        // disk bytes. FUN_00550e30 and FUN_00550ea4 read and write the
        // base fields followed by eight ANSI option strings.
        private static let diskStates: [UInt8] = [0, 11, 2, 5, 9, 1, 3, 4, 6, 7, 8, 10]

        var runtimeState: UInt8? { Self.diskStates.firstIndex(of: rawState).map(UInt8.init) }

        /// 0x547714 captures the caller before sub/subp/subr diverge.
        static func encodeReturn(scriptPath: String, label: String, relativeLine: Int32,
                                 consumedLineBytes: Data) throws -> Data {
            guard consumedLineBytes.count <= Int(UInt16.max),
                  String(data: consumedLineBytes, encoding: scriptCP932Encoding) != nil else {
                throw ResourceError.rejected("legacy_return_block_cursor_bounds")
            }
            return try encode(firstText: scriptPath, runtimeState: 1, secondText: label,
                              firstValue: relativeLine, secondValue: Int32(consumedLineBytes.count),
                              strings: Array(repeating: "", count: 8))
        }

        /// Encode the parsed block shape for structural candidate round trips.
        static func encode(firstText: String, runtimeState: UInt8, secondText: String,
                           firstValue: Int32, secondValue: Int32, strings: [String]) throws -> Data {
            guard diskStates.indices.contains(Int(runtimeState)), strings.count == 8 else {
                throw ResourceError.rejected("legacy_control_block_write_shape")
            }
            var data = Data()
            func appendText(_ text: String) throws {
                let bytes = try encodeScriptCP932(text)
                guard let length = UInt16(exactly: bytes.count) else {
                    throw ResourceError.rejected("legacy_control_block_string_length")
                }
                withUnsafeBytes(of: length.littleEndian) { data.append(contentsOf: $0) }
                data.append(bytes)
            }
            try appendText(firstText)
            data.append(diskStates[Int(runtimeState)])
            try appendText(secondText)
            for value in [firstValue, secondValue] {
                withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
            }
            for text in strings { try appendText(text) }
            return data
        }
    }

    struct Routine: Encodable {
        let decodedOffset: Int
        let headerOffset: Int
        let controlBlocks: [ControlBlock]
        let scope: [SaveReaderCursor.Reference]
        let rawState: UInt8
        // Native object fields +0x50, +0x54, +0x5c and +0x6c in writer order.
        let integerFields: [Int32]
        // Native object fields +0x58, +0x60 and +0x64 in writer order.
        let textFields: [SaveReaderCursor.Reference]
        let resultSnapshot: ResultSnapshot?

        static func encode(controlBlocks: [Data], scope: [String], rawState: UInt8,
                           integerFields: [Int32], textFields: [String], resultSnapshot: Data?) throws -> Data {
            guard controlBlocks.count <= 1024, scope.count == 16, integerFields.count == 4,
                  textFields.count == 3 else { throw ResourceError.rejected("legacy_routine_write_shape") }
            var data = Data()
            func appendWord(_ value: Int32) {
                withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
            }
            func appendText(_ text: String) throws {
                let bytes = try encodeScriptCP932(text)
                guard let length = UInt16(exactly: bytes.count),
                      data.count + 2 + bytes.count <= SaveEnvelope.maxFileBytes else {
                    throw ResourceError.rejected("legacy_routine_write_bounds")
                }
                withUnsafeBytes(of: length.littleEndian) { data.append(contentsOf: $0) }
                data.append(bytes)
            }
            appendWord(Int32(controlBlocks.count))
            for block in controlBlocks {
                guard block.count <= SaveEnvelope.maxFileBytes - data.count else {
                    throw ResourceError.rejected("legacy_routine_write_bounds")
                }
                data.append(block)
            }
            data.append(contentsOf: "ScrRout\0".utf8)
            appendWord(1)
            for entry in scope { try appendText(entry) }
            data.append(rawState)
            appendWord(integerFields[0])
            appendWord(integerFields[1])
            try appendText(textFields[0])
            appendWord(integerFields[2])
            try appendText(textFields[1])
            try appendText(textFields[2])
            appendWord(Int32(bitPattern: 0xe8f68a15))
            appendWord(integerFields[3])
            data.append(resultSnapshot == nil ? 0 : 1)
            if let resultSnapshot {
                guard resultSnapshot.count <= SaveEnvelope.maxFileBytes - data.count else {
                    throw ResourceError.rejected("legacy_routine_write_bounds")
                }
                data.append(resultSnapshot)
            }
            guard data.count <= SaveEnvelope.maxFileBytes - 4 else { throw ResourceError.rejected("legacy_routine_write_bounds") }
            return data
        }
    }

    struct ResultSnapshot: Encodable {
        let offset: Int
        let integers: [Int32]
        let strings: [SaveReaderCursor.Reference]
        let objectReferences: [SaveReaderCursor.Reference]
        let buttonReference: SaveReaderCursor.Reference
        let buttonIntegers: [Int32]
        let buttonStrings: [SaveReaderCursor.Reference]
        let clickAndStopIntegers: [Int32]
        let subIntegers: [Int32]
        let subStrings: [SaveReaderCursor.Reference]

        func scalarValues(in state: Data) throws -> ScriptFrame.SavedResultScalars {
            return .init(integers: integers, strings: try strings.map { try $0.cp932Text(in: state) },
                         click: clickAndStopIntegers[0], stop: clickAndStopIntegers[1],
                         buttonInts: buttonIntegers, buttonStrings: try buttonStrings.map { try $0.cp932Text(in: state) },
                         subInts: subIntegers, subStrings: try subStrings.map { try $0.cp932Text(in: state) })
        }
    }

    let rootRoutines: Int
    let totalRoutines: Int
    let controlBlockCount: Int
    let routines: [Routine]
    package let nextDecodedOffset: Int

    static func encode(routineRecords: [Data]) throws -> Data {
        guard routineRecords.count <= 1024 else { throw ResourceError.rejected("legacy_thread_routine_limit") }
        var data = withUnsafeBytes(of: Int32(routineRecords.count).littleEndian) { Data($0) }
        var offsets: [Int] = []
        for record in routineRecords {
            guard record.count <= SaveEnvelope.maxFileBytes - data.count else {
                throw ResourceError.rejected("legacy_thread_state_limit")
            }
            offsets.append(data.count)
            data.append(record)
        }
        // Validate every supplied boundary before a reader record is appended.
        let decoded = try SaveLegacyThread(state: data)
        guard decoded.nextDecodedOffset == data.count,
              decoded.routines.map(\.decodedOffset) == offsets else {
            throw ResourceError.rejected("legacy_thread_write_boundary")
        }
        return data
    }

    package init(state: Data) throws {
        guard state.count <= SaveEnvelope.maxFileBytes else {
            throw ResourceError.rejected("legacy_thread_state_limit")
        }
        (rootRoutines, routines, totalRoutines, controlBlockCount, nextDecodedOffset) = try state.withUnsafeBytes { bytes in
            var input = LegacyStateCursor(bytes: bytes, offset: 0)
            let count = Int(try input.integer())
            guard (0...1024).contains(count) else { throw ResourceError.rejected("legacy_thread_routine_limit") }
            var blockTotal = 0
            let roots = try (0..<count).map { _ -> Routine in
                let offset = input.offset
                let blockCount = Int(try input.integer())
                guard (0...(1024 - blockTotal)).contains(blockCount), blockCount <= input.remaining / 29 else {
                    throw ResourceError.rejected("legacy_control_block_count")
                }
                blockTotal += blockCount
                let blocks = try (0..<blockCount).map { _ -> ControlBlock in
                    // 0x550ea4 writes the base block followed by eight ANSI strings.
                    let first = try input.ansiString()
                    let mode = bytes[try input.take(1)]
                    return try .init(firstText: first, rawState: mode, secondText: input.ansiString(),
                        firstValue: input.integer(), secondValue: input.integer(),
                        strings: (0..<8).map { _ in try input.ansiString() })
                }
                let tag = try input.take(8)
                guard bytes[tag..<(tag + 8)].elementsEqual("ScrRout\0".utf8), try input.integer() == 1 else {
                    throw ResourceError.rejected("unsupported_legacy_routine_header")
                }
                let scope = try (0..<16).map { _ in try input.ansiString() }
                let state = bytes[try input.take(1)]
                var integers = try (0..<2).map { _ in try input.integer() }
                var texts = [try input.ansiString()]
                integers.append(try input.integer())
                texts += try (0..<2).map { _ in try input.ansiString() }
                guard UInt32(bitPattern: try input.integer()) == 0xe8f68a15 else {
                    throw ResourceError.rejected("legacy_routine_marker")
                }
                integers.append(try input.integer())
                let hasResults = bytes[try input.take(1)] != 0
                let results = hasResults ? try Self.readResults(in: &input) : nil
                return Routine(decodedOffset: offset, headerOffset: tag, controlBlocks: blocks, scope: scope,
                               rawState: state, integerFields: integers, textFields: texts, resultSnapshot: results)
            }
            return (count, roots, count, blockTotal, input.offset)
        }
    }

    private static func readResults(in input: inout LegacyStateCursor) throws -> ResultSnapshot {
        // 0x55162c writes the same result groups that the reader at 0x551386 restores.
        let offset = input.offset
        let ints = try (0..<16).map { _ in try input.integer() }
        let strings = try (0..<16).map { _ in try input.ansiString() }
        let objects = try (0..<16).map { _ in try input.ansiString() }
        let button = try input.ansiString()
        let buttonInts = try (0..<4).map { _ in try input.integer() }
        let buttonStrings = try (0..<4).map { _ in try input.ansiString() }
        let clickAndStop = try (0..<2).map { _ in try input.integer() }
        let subInts = try (0..<4).map { _ in try input.integer() }
        let subStrings = try (0..<4).map { _ in try input.ansiString() }
        return .init(offset: offset, integers: ints, strings: strings, objectReferences: objects,
                     buttonReference: button, buttonIntegers: buttonInts, buttonStrings: buttonStrings,
                     clickAndStopIntegers: clickAndStop, subIntegers: subInts, subStrings: subStrings)
    }
}

extension ScriptFrame {
    /// Use the same instance identities that the v5 variable writer assigns to owned objects.
    func legacyScopeFields(instanceNames: [UInt64: String]) throws -> [String] {
        guard tableScope.count <= 16 else { throw ResourceError.rejected("legacy_scope_write_limit") }
        var fields = try tableScope.map { handle in
            if handle == ScriptStorage.systemHandle { return "0_sys,0" }
            guard let identity = instanceNames[handle], !identity.isEmpty else {
                throw ResourceError.rejected("legacy_scope_write_identity_missing")
            }
            guard Data(asciiLower(identity).utf8) != Data("0_sys,0".utf8) else {
                throw ResourceError.rejected("legacy_saved_object_identity_collision")
            }
            return identity
        }
        fields.append(contentsOf: repeatElement("", count: 16 - fields.count))
        return fields
    }
}

extension ScriptProgram {
    /// Encode a sub-family call using the expanded module's identity
    /// and the physical command's preprocessed CP932 cursor.
    func encodeLegacyCallReturn(at index: Int, catalog: ScriptModuleCatalog, blankLineTarget: String? = nil) throws -> Data {
        let records = document.records
        func contextIssue(_ reason: String) -> ResourceError {
            let location = records.indices.contains(index) ? records[index].location : nil
            let commandSHA256 = records.indices.contains(index)
                ? records[index].command.map { Data($0.utf8).sha256Hex } ?? "none" : "none"
            return .rejected("legacy_return_block_context_unavailable:\(reason)" +
                ":caller=\(document.source.relativePath):caller_sha256=\(document.source.sha256)" +
                ":line=\(location?.lineNumber ?? -1):offset=\(location?.byteOffset ?? -1)" +
                ":length=\(location?.byteLength ?? -1):range_sha256=\(location?.rangeSHA256 ?? "none")" +
                ":command_sha256=\(commandSHA256)")
        }
        guard records.indices.contains(index) else { throw contextIssue("call_index_outside_records") }
        guard let anchor = labelProgressAnchors[index] else { throw contextIssue("label_anchor_missing") }
        guard labelHistorySimpleSpans.indices.contains(index) else {
            throw contextIssue("label_history_span_index_missing")
        }
        guard records.indices.contains(anchor), let label = records[anchor].identifier else {
            throw contextIssue("label_anchor_record_invalid")
        }
        let anchorIndex: Int
        do { anchorIndex = try self.label("@@" + label) }
        catch { throw contextIssue("label_anchor_lookup_failed") }
        guard anchorIndex == anchor else { throw contextIssue("label_anchor_mismatch") }
        let candidateRelativeLine = candidateLabelRelativeLine(anchor: anchor, position: index)
        guard let candidateRelativeLine, let relative = Int32(exactly: candidateRelativeLine) else {
            throw contextIssue(labelHistorySimpleSpans[index]
                ? "relative_line_outside_profile" : "expanded_label_span_unverified")
        }
        guard let owner = catalog.reference(forPhysical: document.source.relativePath) else {
            throw contextIssue("caller_catalog_identity_missing")
        }
        guard owner.sourceSHA256 == document.source.sha256 else {
            throw contextIssue("caller_catalog_hash_mismatch")
        }
        let resolved: ScriptModuleReference
        do { resolved = try catalog.resolve(owner.logicalPath) }
        catch { throw contextIssue("caller_module_resolution_failed") }
        let call = records[index].location
        guard resolved.sourceFile == owner.sourceFile, resolved.sourceSHA256 == owner.sourceSHA256,
              let physical = sources[Data(call.sourceFile.utf8)], physical.sha256 == call.sourceSHA256 else {
            throw ResourceError.rejected("legacy_return_source_mismatch")
        }
        let consumed: Data
        if records[index].kind == .empty, let blankLineTarget {
            // Empty-line dispatch accepts exactly one subp target and saves that label in the callee.
            consumed = try encodeScriptCP932("\\subp," + blankLineTarget)
        } else if let command = records[index].command, ["sub", "subp", "subr"].contains(asciiLower(command)) {
            let end = call.byteOffset + call.byteLength
            let cursor = physical.location(end..<end, line: call.lineNumber)
            consumed = try SaveLegacyReader.consumedLineBytes(at: cursor, in: physical)
        } else {
            throw contextIssue("return_command_outside_profile")
        }
        return try SaveLegacyThread.ControlBlock.encodeReturn(
            scriptPath: owner.logicalPath.replacingOccurrences(of: "/", with: "\\"),
            label: label, relativeLine: relative, consumedLineBytes: consumed)
    }
}
