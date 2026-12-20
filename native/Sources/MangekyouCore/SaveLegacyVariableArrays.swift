import Foundation

/// The CalVal globals and optional ValIdx groups in a third-title slot.
package struct SaveLegacyVariableArrays: Encodable {
    struct Object: Encodable {
        let name: SaveReaderCursor.Reference
        let payload: ObjectPayload?
    }

    enum ObjectPayload: Encodable {
        case scene(SaveLegacyScenePair.Scene)
        case timer(SaveReaderCursor.Reference)
        case message(Message)
        case button(message: Message, fixedRecord: SaveReaderCursor.Reference)
        case textItems([SaveReaderCursor.Reference])
        case scrollBar(fixedRecord: SaveReaderCursor.Reference, settings: SaveReaderCursor.Reference,
                       scenes: [SaveLegacyScenePair.Scene])
        case theora(SaveReaderCursor.Reference)
        case file(SaveReaderCursor.Reference)
    }

    struct Message: Encodable {
        let scene: SaveLegacyScenePair.Scene
        let fixedRecord: SaveReaderCursor.Reference
        let strings: [SaveReaderCursor.Reference]
    }

    enum Values: Encodable {
        case integers([Int32])
        case strings([SaveReaderCursor.Reference])
        case objects([Object])
        case absent
    }

    struct Record: Encodable {
        let fixedRecord: SaveReaderCursor.Reference
        let kind: UInt8
        let rawObjectFlag: UInt8
        let name: SaveReaderCursor.Reference
        let descriptor: SaveReaderCursor.Reference
        let dimensions: [Int32]
        let values: Values
    }

    struct Group: Encodable {
        let offset: Int
        let records: [Record]
    }

    let globalSectionOffset: Int
    let globals: Group
    let indexedSectionOffset: Int?
    let indexedGroups: [Group]
    package let nextDecodedOffset: Int
    private let parsedStateSHA256: String

    // The original digest stays private. Writers can only verify their input against it.
    func matchesParsedState(_ state: Data) -> Bool {
        state.sha256Hex == parsedStateSHA256
    }

    package func objectDescriptorCounts(in state: Data) throws -> [String: Int] {
        var counts: [String: Int] = [:]
        for record in globals.records {
            guard case .objects = record.values, record.descriptor.length > 0 else { continue }
            let type = asciiLower(try record.descriptor.cp932Text(in: state))
            counts["global.\(type)", default: 0] += 1
        }
        for (groupIndex, group) in indexedGroups.enumerated() {
            for record in group.records {
                guard case .objects = record.values, record.descriptor.length > 0 else { continue }
                let type = asciiLower(try record.descriptor.cp932Text(in: state))
                counts["indexed\(groupIndex).\(type)", default: 0] += 1
            }
        }
        return counts
    }

    private enum CodingKeys: String, CodingKey {
        case globalSectionOffset, globals, indexedSectionOffset, indexedGroups, nextDecodedOffset
    }

    package init(state: Data, after presentation: SaveLegacyPresentationState) throws {
        try self.init(state: state, at: presentation.variableSectionOffset)
    }

    init(state: Data, at start: Int) throws {
        guard (0...state.count).contains(start), state.count <= SaveEnvelope.maxFileBytes else {
            throw ResourceError.rejected("legacy_variable_section_bounds")
        }
        parsedStateSHA256 = state.sha256Hex
        globalSectionOffset = start
        (globals, indexedSectionOffset, indexedGroups, nextDecodedOffset) = try state.withUnsafeBytes { bytes in
            var input = LegacyStateCursor(bytes: bytes, offset: start)
            var budget = Budget()
            let tag = try input.take(8)
            guard bytes[tag..<(tag + 8)].elementsEqual("CalVal\0\0".utf8), try input.integer() == 1 else {
                throw ResourceError.rejected("legacy_calval_header_mismatch")
            }
            _ = try input.take(4)
            let globals = try Self.group(in: &input, budget: &budget, state: state)
            let indexed = input.offset
            // 0x5337e0 rewinds when the older state has no ValIdx tag.
            guard input.remaining >= 8, bytes[indexed..<(indexed + 8)].elementsEqual("ValIdx\0\0".utf8) else {
                return (globals, nil, [], input.offset)
            }
            _ = try input.take(8)
            guard try input.integer() == 0 else { throw ResourceError.rejected("unsupported_legacy_validx_version") }
            let count = Int(try input.integer())
            guard (0...min(4096, input.remaining / 4)).contains(count) else {
                throw ResourceError.rejected("legacy_validx_group_count")
            }
            let groups = try (0..<count).map { _ in try Self.group(in: &input, budget: &budget, state: state) }
            return (globals, indexed, groups, input.offset)
        }
    }

    private struct Budget {
        var records = 65_536
        var elements = 1_000_000
    }

    private static func group(in input: inout LegacyStateCursor, budget: inout Budget, state: Data) throws -> Group {
        let offset = input.offset
        let count = Int(try input.integer())
        guard (0...min(budget.records, input.remaining / 18)).contains(count) else {
            throw ResourceError.rejected("legacy_variable_record_count")
        }
        budget.records -= count
        let records = try (0..<count).map { _ in try record(in: &input, budget: &budget, state: state) }
        return .init(offset: offset, records: records)
    }

    private static func record(in input: inout LegacyStateCursor, budget: inout Budget, state: Data) throws -> Record {
        let fixed = try input.reference(length: 14)
        let kind = input.bytes[fixed.decodedOffset + 8]
        let flag = input.bytes[fixed.decodedOffset + 9]
        let name = try input.ansiString()
        let descriptor = try input.ansiString()
        guard kind <= 3 else { throw ResourceError.rejected("unsupported_legacy_variable_kind") }
        // 0x532498 uses kind 3 for a nil value and emits no dimensions or entries.
        guard kind != 3 else {
            return .init(fixedRecord: fixed, kind: kind, rawObjectFlag: flag,
                         name: name, descriptor: descriptor, dimensions: [], values: .absent)
        }
        let dimensions = try (0..<4).map { _ in try input.integer() }
        let count = Int(try input.integer())
        let minimumWidth = kind == 0 ? 4 : 2
        guard (0...min(budget.elements, input.remaining / minimumWidth)).contains(count) else {
            throw ResourceError.rejected("legacy_variable_element_count")
        }
        budget.elements -= count
        let values: Values
        switch kind {
        case 0:
            values = .integers(try (0..<count).map { _ in try input.integer() })
        case 1:
            values = .strings(try textReferences(count, in: &input, state: state))
        default:
            let objectType = count > 0 && flag == 0 ? asciiLower(try descriptor.cp932Text(in: state)) : nil
            values = .objects(try (0..<count).map { _ in
                try object(in: &input, type: objectType, budget: &budget, state: state)
            })
        }
        return .init(fixedRecord: fixed, kind: kind, rawObjectFlag: flag,
                     name: name, descriptor: descriptor, dimensions: dimensions, values: values)
    }

    private static func object(in input: inout LegacyStateCursor, type: String?,
                               budget: inout Budget, state: Data) throws -> Object {
        let name = try input.ansiString()
        // 0x531e20 leaves a reference-only array at the end of each name.
        guard let type else { return .init(name: name, payload: nil) }
        guard name.length > 0 else { throw ResourceError.rejected("legacy_variable_object_name_missing") }
        let payload: ObjectPayload
        switch type {
        case "img", "simg":
            // 0x524990 writes the scene directly, without a newer objd wrapper.
            payload = .scene(try SaveLegacyScenePair.readScene(in: &input))
        case "timer":
            let fixed = try input.reference(length: 0x39a)
            let version = Int32(littleEndian: input.bytes.loadUnaligned(
                fromByteOffset: fixed.decodedOffset, as: Int32.self))
            guard version == 1 else { throw ResourceError.rejected("unsupported_legacy_variable_timer_version") }
            payload = .timer(fixed)
        case "msg":
            payload = .message(try message(in: &input, state: state))
        case "btn", "sbtn":
            let base = try message(in: &input, state: state)
            payload = .button(message: base,
                fixedRecord: try input.reference(length: ScriptStorage.title03ButtonTailByteCount))
        case "list", "table":
            // Both wrappers call the same counted ANSI list writer at 0x482e20.
            let count = Int(try input.integer())
            guard (0...min(budget.elements, input.remaining / 2)).contains(count) else {
                throw ResourceError.rejected("legacy_variable_text_item_count")
            }
            budget.elements -= count
            payload = .textItems(try textReferences(count, in: &input, state: state))
        case "bar":
            let fixed = try input.reference(length: 0x2c2)
            let version = Int32(littleEndian: input.bytes.loadUnaligned(
                fromByteOffset: fixed.decodedOffset + 0x283, as: Int32.self))
            guard (1...2).contains(version) else { throw ResourceError.rejected("unsupported_legacy_scrollbar_version") }
            // The reader at 0x51c25c reads the settings and the three control scenes.
            let settings = try input.reference(length: 0x181)
            let scenes = try (0..<3).map { _ in try SaveLegacyScenePair.readScene(in: &input) }
            payload = .scrollBar(fixedRecord: fixed, settings: settings, scenes: scenes)
        case "theora":
            payload = .theora(try input.reference(length: 0x141))
        case "file":
            payload = .file(try input.ansiString())
        case "sys", "dat", "sdat", "snd", "dsnd", "eff", "scsr", "csr", "log", "cam",
             "camex", "rep", "path", "show", "flash", "mdat", "tcp", "dlg", "slog", "flog",
             "math", "cfg", "misc", "inp", "skey", "clip", "dlgs", "reg", "ext":
            // These registered classes inherit the empty native save/load pair.
            return .init(name: name, payload: nil)
        default:
            throw ResourceError.rejected("unsupported_legacy_variable_object_payload")
        }
        return .init(name: name, payload: payload)
    }

    private static func message(in input: inout LegacyStateCursor, state: Data) throws -> Message {
        let scene = try SaveLegacyScenePair.readScene(in: &input)
        let fixed = try input.reference(length: 0x29c)
        // 0x5180ee reads the third and fourth names only when this byte is set.
        let count = input.bytes[fixed.decodedOffset + 0x21d] == 0 ? 2 : 4
        return .init(scene: scene, fixedRecord: fixed, strings: try textReferences(count, in: &input, state: state))
    }

    private static func textReferences(_ count: Int, in input: inout LegacyStateCursor,
                                       state: Data) throws -> [SaveReaderCursor.Reference] {
        try (0..<count).map { _ in
            let reference = try input.ansiString()
            _ = try reference.cp932Text(in: state)
            return reference
        }
    }
}
