import Foundation

extension SaveVariableArrays {
    private static func generatedIndexedLocals(_ frames: [ScriptFrame], liveStorage: ScriptStorage?) throws -> Data {
        guard frames.count <= 64 else { throw ResourceError.rejected("save_indexed_locals_frame_count") }
        var output = Data("ValIdx\0\0".utf8) + Data(repeating: 0, count: 4)
        let count = UInt32(frames.count)
        withUnsafeBytes(of: count.littleEndian) { output.append(contentsOf: $0) }
        let emptyCalVal = Data("CalVal\0\0".utf8) + Data([1, 0, 0, 0]) + Data(repeating: 0, count: 8)
        for (frameIndex, frame) in frames.enumerated() {
            var values = liveStorage ?? ScriptStorage()
            values.global.merge(frame.locals, uniquingKeysWith: { _, local in local })
            values.system.removeAll()
            values.frames = [frame]
            values.globalObjectAliases.formUnion(frame.objectAliases)
            values.globalAliasReferences.merge(frame.objectAliasReferences, uniquingKeysWith: { _, local in local })
            var newBindingKeys = Set(frame.locals.keys)
            let parameterKeys = ["paramcount", "paramint", "paramstr"].map { Data($0.utf8) }
            if (frame.parameterCount ?? 0) != 0 {
                guard frame.returnIndex != nil, let count = frame.parameterCount, (0...16).contains(count),
                      let integers = frame.integerParameters, integers.count == 16,
                      let strings = frame.stringParameters, strings.count == 16,
                      parameterKeys.allSatisfy({ !frame.locals.keys.contains($0) && liveStorage?.global[$0] == nil }) else {
                    throw ResourceError.rejected("save_indexed_call_parameter_shape")
                }
                values.global[parameterKeys[0]] = .init(elements: [.integer(count)])
                values.global[parameterKeys[1]] = .init(elements: integers.map(ScriptValue.integer))
                values.global[parameterKeys[2]] = .init(elements: strings.map(ScriptValue.string))
                newBindingKeys.formUnion(parameterKeys)
            }
            let unsupported = newBindingKeys.filter { generatedBindingType($0, in: values) == nil }
            guard unsupported.isEmpty else {
                let details = unsupported.sorted { $0.lexicographicallyPrecedes($1) }.prefix(8).map { key in
                    let kinds = values.global[key]?.elements.map { value -> String in
                        switch value {
                        case .integer: return "int"
                        case .string: return "str"
                        case .object(let handle):
                            let matches = [
                                values.tables[handle] != nil ? "table" : nil,
                                values.lists[handle] != nil ? "list" : nil,
                                values.images[handle] != nil ? "image" : nil,
                                values.messages[handle] != nil ? "message" : nil,
                                values.buttons.contains(handle) ? "button" : nil,
                                values.timers[handle] != nil ? "timer" : nil,
                                values.movies[handle] != nil ? "movie" : nil
                            ].compactMap { $0 }.joined(separator: ",")
                            return matches.isEmpty ? "object_unknown" : matches
                        }
                    }.joined(separator: ",") ?? "missing"
                    return "\(key.sha256Hex):alias=\(values.globalObjectAliases.contains(key) ? 1 : 0):kind=\(kinds)"
                }.joined(separator: ";")
                throw ResourceError.rejected(
                    "save_indexed_new_binding_type_outside_profile:frame=\(frameIndex):bindings=\(unsupported.count):\(details)")
            }
            let generated = try encodeCalValValues(template: emptyCalVal, storage: values,
                                                   newBindingKeys: newBindingKeys)
            guard generated.count - 16 <= SaveEnvelope.maxFileBytes - output.count else {
                throw ResourceError.rejected("save_indexed_locals_size_limit")
            }
            output.append(contentsOf: generated.dropFirst(16))
        }
        let checked = try inspectValIdx(state: output, at: 0, visit: nil)
        guard checked.status == .verified, checked.groupCount == frames.count,
              checked.nextDecodedOffset == output.count else {
            throw ResourceError.rejected("save_indexed_generated_boundary")
        }
        return output
    }

    static func encodeIndexedLocals(in state: Data, at offset: Int, frames: [ScriptFrame],
                                   liveStorage: ScriptStorage? = nil, slotHeaderVersion: Int32 = 10) throws
        -> (bytes: Data, end: Int) {
        let indexed = try inspectValIdx(state: state, at: offset, inspectVersion11: slotHeaderVersion == 11, visit: nil)
        let needsGroups = frames.contains { !$0.locals.isEmpty || ($0.parameterCount ?? 0) != 0 }
        if indexed.issue == "validx_tag_absent", needsGroups {
            return (try generatedIndexedLocals(frames, liveStorage: liveStorage), offset)
        }
        guard let groups = indexed.groupSpans, let end = indexed.nextDecodedOffset else {
            guard indexed.issue == "validx_tag_absent", !needsGroups else {
                throw ResourceError.rejected("save_indexed_locals_template_required")
            }
            return (Data(), offset)
        }
        guard groups.count == frames.count || (groups.isEmpty && !needsGroups) else {
            // A real running call stack can differ from the donor save's
            // indexed-local frame count. Rebuild only from the current live
            // frame bindings and parameter arrays, then validate the emitted
            // ValIdx structure before using it.
            return (try generatedIndexedLocals(frames, liveStorage: liveStorage), end)
        }
        var output = Data(state.dropFirst(offset).prefix(16))
        for (span, frame) in zip(groups, frames) {
            let group = try Self(state: state, decodedOffset: span.decodedOffset,
                                 inspectVersion11: slotHeaderVersion == 11)
            var template = try ScriptStorage.stageSavedGlobalScalars(group, slotHeaderVersion: slotHeaderVersion)
            _ = try template.stageSavedSoundAliases(group, slotHeaderVersion: slotHeaderVersion)
            var values = ScriptStorage()
            values.global = frame.locals
            values.globalObjectAliases = frame.objectAliases
            values.globalAliasReferences = frame.objectAliasReferences
            let parameterKeys = ["paramcount", "paramint", "paramstr"].map { Data($0.utf8) }
            if (frame.parameterCount ?? 0) != 0 || parameterKeys.contains(where: { template.global[$0] != nil }) {
                guard frame.returnIndex != nil, let count = frame.parameterCount, (0...16).contains(count),
                      let integers = frame.integerParameters, integers.count == 16,
                      let strings = frame.stringParameters, strings.count == 16,
                      parameterKeys.allSatisfy({ values.global[$0] == nil }) else {
                    throw ResourceError.rejected("save_indexed_call_parameter_shape")
                }
                values.global[parameterKeys[0]] = .init(elements: [.integer(count)])
                values.global[parameterKeys[1]] = .init(elements: integers.map(ScriptValue.integer))
                values.global[parameterKeys[2]] = .init(elements: strings.map(ScriptValue.string))
            }
            guard template.global.count == group.records.count,
                  Set(template.global.keys) == Set(values.global.keys) else {
                // Donor frames can have the same depth but different locals.
                // Rebuild the entire group list from the live frames and keep
                // the original donor boundary for the following engine tail.
                return (try generatedIndexedLocals(frames, liveStorage: liveStorage), end)
            }
            let header = Data("CalVal\0\0".utf8) + Data([1, 0, 0, 0, 0, 0, 0, 0])
            let source = Data(state.dropFirst(span.decodedOffset).prefix(span.byteLength))
            let encoded = try encodeCalValValues(template: header + source, storage: values,
                                                 slotHeaderVersion: slotHeaderVersion)
            guard encoded.count - header.count <= SaveEnvelope.maxFileBytes - output.count else {
                throw ResourceError.rejected("save_indexed_locals_size_limit")
            }
            output.append(contentsOf: encoded.dropFirst(header.count))
        }
        return (output, end)
    }
}
