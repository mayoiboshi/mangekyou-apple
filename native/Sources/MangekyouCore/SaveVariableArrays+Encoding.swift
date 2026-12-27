import Foundation

extension SaveVariableArrays {
    /// Rebuild a standalone CalVal section with live scalars and inline text objects.
    /// Keep opaque fields from the supplied template. Refuse unsupported live objects.
    package static let visualPayloadTypes: Set<String> = ["img", "simg", "btn", "sbtn", "msg", "theora"]

    static func generatedBindingType(_ key: Data, in storage: ScriptStorage,
                                    objectPayloads: [UInt64: Data] = [:]) -> (kind: UInt8, objectType: String)? {
        guard let elements = storage.global[key]?.elements, !elements.isEmpty else { return nil }
        if elements.allSatisfy({ $0.integer != nil }) { return (0, "") }
        if elements.allSatisfy({ $0.typeName == "string" }) { return (1, "") }
        if storage.globalObjectAliases.contains(key) {
            return storage.savedObjectAliasTexts(key) == nil ? nil : (2, "obj")
        }
        let handles = elements.compactMap { value -> UInt64? in
            guard case .object(let handle) = value else { return nil }
            return handle
        }
        guard handles.count == elements.count else { return nil }
        if handles.allSatisfy({ storage.lists[$0] != nil }) { return (2, "list") }
        if handles.allSatisfy({ storage.tables[$0] != nil }) { return (2, "table") }
        if handles.count == 1, let handle = handles.first,
           storage.timers[handle]?.hasSupportedActiveSaveState == true { return (2, "timer") }
        guard handles.allSatisfy({ objectPayloads[$0] != nil }) else { return nil }
        if handles.allSatisfy({ storage.messages[$0] != nil }) { return (2, "msg") }
        if handles.allSatisfy({ storage.buttons.contains($0) }),
           let first = storage.visualObjectTypes[handles[0]], ["btn", "sbtn"].contains(first),
           handles.allSatisfy({ storage.visualObjectTypes[$0] == first }) { return (2, first) }
        if handles.allSatisfy({ storage.images[$0] != nil }),
           let first = storage.visualObjectTypes[handles[0]], ["img", "simg"].contains(first),
           handles.allSatisfy({ storage.visualObjectTypes[$0] == first }) { return (2, first) }
        if handles.count == 1, storage.movies[handles[0]] != nil { return (2, "theora") }
        return nil
    }

    static func encodeCalValValues(template: Data, storage: ScriptStorage,
                                   newBindingKeys: Set<Data> = [],
                                   objectPayloads: [UInt64: Data] = [:],
                                   slotHeaderVersion: Int32 = 10) throws -> Data {
        let arrays = try readCalVal(state: template, at: 0, slotHeaderVersion: slotHeaderVersion)
        guard arrays.nextDecodedOffset == template.count, template.count <= SaveEnvelope.maxFileBytes else {
            throw ResourceError.rejected("save_scalar_template_boundary")
        }
        var output = Data(template.prefix(20))
        func append(_ bytes: Data) throws {
            guard bytes.count <= SaveEnvelope.maxFileBytes - output.count else {
                throw ResourceError.rejected("save_scalar_encoding_limit")
            }
            output.append(bytes)
        }
        func span(_ start: Int, _ end: Int) -> Data {
            Data(template[(template.startIndex + start)..<(template.startIndex + end)])
        }
        func appendText(_ string: String) throws {
            guard let count = Int16(exactly: string.utf16.count),
                  let bytes = string.data(using: .utf16LittleEndian) else {
                throw ResourceError.rejected("save_scalar_replacement_length")
            }
            try append(withUnsafeBytes(of: count.littleEndian) { Data($0) })
            try append(bytes)
        }
        var names: Set<Data> = []
        func appendVisualPayload(_ payload: Data) throws {
            guard payload.count >= 12, payload.prefix(4).elementsEqual("objd".utf8),
                  payload.withUnsafeBytes({ Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: Int32.self)) }) == 1,
                  payload.count <= SaveEnvelope.maxFileBytes - output.count else {
                throw ResourceError.rejected("save_visual_object_payload_header_or_limit")
            }
            try appendText("")
            try append(payload)
        }
        func newActiveTimerPayload(_ handle: UInt64) throws -> Data {
            guard let timer = storage.timers[handle], timer.hasSupportedActiveSaveState,
                  storage.savedObjectBaseWords[handle] == 0,
                  let callback = timer.callback else {
                throw ResourceError.rejected("save_new_active_timer_state_outside_profile")
            }
            var payload = Data("objd".utf8)
            func word(_ value: Int32) {
                withUnsafeBytes(of: value.littleEndian) { payload.append(contentsOf: $0) }
            }
            word(1)
            // TImoDataTimer's constructor sets its +0x14 serialized base word to zero.
            word(0)
            var fixed = Data(repeating: 0, count: 89)
            func store(_ value: Int32, at offset: Int) {
                withUnsafeBytes(of: value.littleEndian) {
                    fixed.replaceSubrange(offset..<(offset + 4), with: $0)
                }
            }
            store(10, at: 0)
            store(timer.interval, at: 4)
            store(timer.elapsed, at: 8)
            fixed[12] = 1
            store(0xff, at: 13)
            store(0xff, at: 17)
            store(0, at: 21)
            payload.append(fixed)
            func text(_ value: String) throws {
                guard value.utf8.count <= 8192, let count = Int16(exactly: value.utf16.count),
                      let bytes = value.data(using: .utf16LittleEndian) else {
                    throw ResourceError.rejected("save_new_active_timer_string_limit")
                }
                withUnsafeBytes(of: count.littleEndian) { payload.append(contentsOf: $0) }
                payload.append(bytes)
            }
            try text(callback.label)
            try text(timer.argument)
            return payload
        }
        var removedBindingCount = 0
        for record in arrays.records {
            let deletedKey = Data(asciiLower(record.textFields[0]).utf8)
            if storage.global[deletedKey] == nil, storage.deletedGlobalBindings.contains(deletedKey) {
                let supported: Bool
                switch record.values {
                case .integers, .strings: supported = true
                case .objectText(let elements):
                    let objectType = asciiLower(record.textFields[1])
                    supported = !elements.isEmpty && elements.allSatisfy {
                        (objectType == "timer" && $0.timerPayload != nil) ||
                        (objectType == "theora" && $0.reference.isEmpty && $0.theoraPayload != nil) ||
                        ((objectType == "list" || objectType == "table") && $0.reference.isEmpty && $0.payload != nil)
                    }
                default: supported = false
                }
                let flags = record.header.withUnsafeBytes {
                    UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
                }
                let unique = names.insert(deletedKey).inserted
                guard supported, flags & 4 != 0, unique else {
                    throw ResourceError.rejected("save_deleted_binding_outside_profile:key_sha256=\(deletedKey.sha256Hex):supported=\(supported ? 1 : 0):deletable=\(flags & 4 != 0 ? 1 : 0):unique=\(unique ? 1 : 0)")
                }
                removedBindingCount += 1
                continue
            }
            let objectType = asciiLower(record.textFields[1])
            if objectType == "obj", record.header[record.header.startIndex + 13] == 1,
               case .objectText(let elements) = record.values, !elements.isEmpty {
                let key = Data(asciiLower(record.textFields[0]).utf8)
                guard names.insert(key).inserted, let valueOffset = record.valueOffset,
                      let references = storage.savedObjectAliasTexts(key), references.count == elements.count else {
                    throw ResourceError.rejected("save_sound_alias_reference_outside_profile")
                }
                try append(span(record.decodedOffset, valueOffset))
                for reference in references { try appendText(reference) }
                continue
            }
            if Self.visualPayloadTypes.contains(objectType), case .objectText(let elements) = record.values,
               record.header[record.header.startIndex + 13] == 0,
               !elements.isEmpty, elements.allSatisfy({ $0.reference.isEmpty }) {
                let key = Data(asciiLower(record.textFields[0]).utf8)
                guard names.insert(key).inserted else {
                    throw ResourceError.rejected("save_global_visual_object_duplicate_name")
                }
                guard let binding = storage.global[key] else {
                    throw ResourceError.rejected("save_global_visual_object_binding_missing:elements=\(elements.count)")
                }
                guard binding.elements.count == elements.count else {
                    throw ResourceError.rejected("save_global_visual_object_count_mismatch:template=\(elements.count):live=\(binding.elements.count)")
                }
                guard let valueOffset = record.valueOffset else {
                    throw ResourceError.rejected("save_global_visual_object_value_offset_missing")
                }
                let handles = binding.elements.compactMap { value -> UInt64? in
                    guard case .object(let handle) = value else { return nil }; return handle
                }
                guard handles.count == elements.count else {
                    throw ResourceError.rejected("save_global_visual_object_non_object_binding")
                }
                guard handles.allSatisfy({ handle in
                          if objectType == "msg" { return storage.messages[handle] != nil }
                          if objectType == "theora" { return elements.count == 1 && storage.movies[handle] != nil }
                          if objectType == "btn" || objectType == "sbtn" {
                              return storage.buttons.contains(handle) && storage.visualObjectTypes[handle] == objectType
                          }
                          return storage.images[handle] != nil && storage.visualObjectTypes[handle] == objectType
                      }) else {
                    throw ResourceError.rejected("save_global_visual_object_type_mismatch:template=\(objectType)")
                }
                guard handles.allSatisfy({ objectPayloads[$0] != nil }) else {
                    throw ResourceError.rejected("save_global_visual_object_payload_missing")
                }
                try append(span(record.decodedOffset, valueOffset))
                for handle in handles { try appendVisualPayload(objectPayloads[handle]!) }
                continue
            }
            if objectType == "timer", case .objectText(let elements) = record.values,
               elements.count == 1, let element = elements.first, element.reference.isEmpty,
               let payload = element.timerPayload, payload.isInactiveWithoutCallback {
                let key = Data(asciiLower(record.textFields[0]).utf8)
                guard names.insert(key).inserted, let binding = storage.global[key],
                      binding.elements.count == 1, case .object(let handle) = binding.first,
                      let timer = storage.timers[handle], !timer.enabled, timer.elapsed == 0,
                      timer.interval >= 0, timer.callback == nil, timer.argument.isEmpty else {
                    throw ResourceError.rejected("save_global_timer_write_outside_profile")
                }
                let intervalOffset = payload.fixedRecord.decodedOffset + 4
                try append(span(record.decodedOffset, intervalOffset))
                try append(withUnsafeBytes(of: timer.interval.littleEndian) { Data($0) })
                try append(span(intervalOffset + 4, record.nextDecodedOffset))
                continue
            }
            if objectType == "timer", case .objectText(let elements) = record.values,
               elements.count == 1, let element = elements.first, element.reference.isEmpty,
               let payload = element.timerPayload, payload.isSupportedEnabledCallbackTimer {
                let key = Data(asciiLower(record.textFields[0]).utf8)
                guard names.insert(key).inserted, let binding = storage.global[key],
                      binding.elements.count == 1, case .object(let handle) = binding.first,
                      let timer = storage.timers[handle] else {
                    throw ResourceError.rejected("save_global_active_timer_binding_identity")
                }
                guard timer.enabled, timer.interval > 0, timer.elapsed >= 0, timer.elapsed < timer.interval,
                      timer.argument.utf8.count <= 8192 else {
                    throw ResourceError.rejected("save_global_active_timer_runtime_state")
                }
                guard let callback = timer.callback, callback.label.hasPrefix("@@"),
                      callback.program.document.records.indices.contains(callback.index),
                      callback.program.ancestors[callback.index].isEmpty,
                      (try? callback.program.label(callback.label)) == callback.index else {
                    throw ResourceError.rejected("save_global_active_timer_callback_identity")
                }
                guard payload.fixedRecord.length == 89 else {
                    throw ResourceError.rejected("save_global_active_timer_fixed_record_shape")
                }
                let fixedOffset = payload.fixedRecord.decodedOffset
                let fixedEnd = fixedOffset + payload.fixedRecord.length
                guard fixedOffset >= payload.decodedOffset, fixedEnd <= payload.nextDecodedOffset,
                      payload.callbackStrings.count == 2,
                      payload.callbackStrings[0].decodedOffset == fixedEnd + 2,
                      payload.callbackStrings[1].decodedOffset > payload.callbackStrings[0].decodedOffset,
                      payload.callbackStrings[1].decodedOffset + payload.callbackStrings[1].length == payload.nextDecodedOffset else {
                    throw ResourceError.rejected("save_global_active_timer_payload_boundary")
                }
                let objectPrefix = span(record.decodedOffset, fixedOffset)
                try append(objectPrefix)
                var fixed = span(fixedOffset, fixedEnd)
                func storeTimerWord(_ value: Int32, at offset: Int) {
                    withUnsafeBytes(of: value.littleEndian) {
                        fixed.replaceSubrange((fixed.startIndex + offset)..<(fixed.startIndex + offset + 4), with: $0)
                    }
                }
                storeTimerWord(timer.interval, at: 4)
                storeTimerWord(timer.elapsed, at: 8)
                fixed[fixed.startIndex + 12] = 1
                try append(fixed)
                try appendText(callback.label)
                try appendText(timer.argument)
                continue
            }
            if case .objectText(let elements) = record.values, !elements.isEmpty,
               objectType == "list" || objectType == "table",
               elements.allSatisfy({ $0.reference.isEmpty && ($0.payload?.declaredLineCount ?? -1) >= 0 }) {
                let key = Data(asciiLower(record.textFields[0]).utf8)
                guard names.insert(key).inserted, let binding = storage.global[key],
                      binding.elements.count == elements.count, let valueOffset = record.valueOffset else {
                    throw ResourceError.rejected("save_global_text_object_binding_identity")
                }
                var offset = valueOffset
                for (value, element) in zip(binding.elements, elements) {
                    guard case .object(let handle) = value, let payload = element.payload else {
                        throw ResourceError.rejected("save_global_text_object_binding_identity")
                    }
                    let lines = objectType == "list" ? storage.lists[handle]?.rawLines
                        : try storage.tables[handle]?.savedTextLines()
                    guard let lines else {
                        throw ResourceError.rejected("save_global_text_object_binding_identity")
                    }
                    try append(span(offset == valueOffset ? record.decodedOffset : offset, payload.decodedOffset + 12))
                    try append(withUnsafeBytes(of: Int32(lines.count).littleEndian) { Data($0) })
                    for line in lines { try appendText(line) }
                    offset = payload.decodedOffset + 16 + payload.lines.reduce(0) { $0 + 2 + $1.utf16.count * 2 }
                }
                guard offset == record.nextDecodedOffset else {
                    throw ResourceError.rejected("save_scalar_encoding_boundary")
                }
                continue
            }
            let isInteger: Bool
            let oldCount: Int
            switch record.values {
            case .integers(let values): isInteger = true; oldCount = values.count
            case .strings(let values): isInteger = false; oldCount = values.count
            case .objectText:
                throw ResourceError.rejected("save_global_object_write_outside_profile")
            case .absent:
                let key = Data(asciiLower(record.textFields[0]).utf8)
                guard names.insert(key).inserted, storage.global[key] == nil else {
                    throw ResourceError.rejected("save_scalar_replacement_identity:absent:key_sha256=\(key.sha256Hex):live=\(storage.global[key] == nil ? 0 : 1)")
                }
                try append(span(record.decodedOffset, record.nextDecodedOffset))
                continue
            }
            let key = Data(asciiLower(record.textFields[0]).utf8)
            guard names.insert(key).inserted, let valueOffset = record.valueOffset,
                  let binding = storage.global[key], binding.elements.count <= 1_000_000 else {
                throw ResourceError.rejected("save_scalar_replacement_identity:value:key_sha256=\(key.sha256Hex):live=\(storage.global[key] == nil ? 0 : 1):offset=\(record.valueOffset == nil ? 0 : 1)")
            }
            let newCount = Int32(binding.elements.count)
            if binding.elements.count == oldCount {
                try append(span(record.decodedOffset, valueOffset - 4))
            } else {
                let shapeOffset = valueOffset - 20
                let shape = span(shapeOffset, valueOffset - 4).withUnsafeBytes { bytes in
                    (0..<4).map { Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: $0 * 4, as: Int32.self)) }
                }
                guard shape == [Int32(oldCount), 1, 1, 1] else {
                    throw ResourceError.rejected("save_scalar_resize_requires_linear_shape")
                }
                try append(span(record.decodedOffset, shapeOffset))
                try append(withUnsafeBytes(of: newCount.littleEndian) { Data($0) })
                try append(span(shapeOffset + 4, valueOffset - 4))
            }
            try append(withUnsafeBytes(of: newCount.littleEndian) { Data($0) })
            for value in binding.elements {
                switch value {
                case .integer(let number) where isInteger:
                    try append(withUnsafeBytes(of: number.littleEndian) { Data($0) })
                case .string(let string) where !isInteger:
                    try appendText(string)
                default: throw ResourceError.rejected("save_scalar_replacement_type_or_count")
                }
            }
        }
        guard arrays.records.count + newBindingKeys.count <= 65_536 else {
            throw ResourceError.rejected("save_scalar_record_count_limit")
        }
        for key in newBindingKeys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            guard !names.contains(key), let binding = storage.global[key], !binding.elements.isEmpty,
                  binding.elements.count <= 4096,
                  let name = String(data: key, encoding: .utf8),
                  name.range(of: #"^(?:#[a-z_0-9]+|[a-z_][a-z_0-9]*)$"#, options: .regularExpression) != nil else {
                throw ResourceError.rejected("save_new_scalar_declaration_outside_profile")
            }
            guard let (kind, objectType) = generatedBindingType(key, in: storage, objectPayloads: objectPayloads) else {
                throw ResourceError.rejected("save_new_binding_type_outside_profile")
            }
            func appendWord(_ word: UInt32) throws {
                try append(withUnsafeBytes(of: word.littleEndian) { Data($0) })
            }
            let hash = name.utf16.enumerated().reduce(UInt32(0)) { hash, item in
                (hash &+ (UInt32(item.element) << ((item.offset + 1) & 7))) & 0x3fff_ffff
            }
            try appendWord(0)
            try appendWord(0xff)
            try appendWord(hash)
            try append(Data([kind, objectType == "obj" ? 1 : 0]))
            try appendWord(0)
            try appendText(name)
            try appendText(objectType)
            let count = UInt32(binding.elements.count)
            for word in [count, 1, 1, 1, count] { try appendWord(word) }
            if objectType == "obj" {
                guard let references = storage.savedObjectAliasTexts(key), references.count == binding.elements.count else {
                    throw ResourceError.rejected("save_sound_alias_reference_outside_profile")
                }
                for reference in references { try appendText(reference) }
                continue
            }
            if objectType == "timer" {
                guard kind == 2, binding.elements.count == 1,
                      case .object(let handle) = binding.first else {
                    throw ResourceError.rejected("save_new_active_timer_binding_shape")
                }
                try appendVisualPayload(newActiveTimerPayload(handle))
                continue
            }
            if Self.visualPayloadTypes.contains(objectType) {
                let handles = binding.elements.compactMap { value -> UInt64? in
                    guard case .object(let handle) = value else { return nil }; return handle
                }
                guard handles.count == binding.elements.count,
                      handles.allSatisfy({ objectPayloads[$0] != nil }) else {
                    throw ResourceError.rejected("save_new_visual_object_payload_missing")
                }
                for handle in handles { try appendVisualPayload(objectPayloads[handle]!) }
                continue
            }
            for element in binding.elements {
                switch element {
                case .integer(let value): try appendWord(UInt32(bitPattern: value))
                case .string(let value): try appendText(value)
                case .object(let handle):
                    let lines = objectType == "list" ? storage.lists[handle]?.rawLines
                        : try storage.tables[handle]?.savedTextLines()
                    guard let lines, lines.count <= 65_535 else {
                        throw ResourceError.rejected("save_new_text_object_outside_profile")
                    }
                    try appendText("")
                    try append(Data("objd".utf8))
                    try appendWord(1)
                    try appendWord(0)
                    try appendWord(UInt32(lines.count))
                    for line in lines { try appendText(line) }
                }
            }
        }
        if !newBindingKeys.isEmpty || removedBindingCount != 0 {
            let count = UInt32(arrays.records.count + newBindingKeys.count - removedBindingCount)
            withUnsafeBytes(of: count.littleEndian) { output.replaceSubrange(16..<20, with: $0) }
        }
        let decoded = try readCalVal(state: output, at: 0, slotHeaderVersion: slotHeaderVersion)
        guard decoded.nextDecodedOffset == output.count else {
            throw ResourceError.rejected("save_scalar_encoding_boundary")
        }
        for key in newBindingKeys {
            guard let (kind, objectType) = generatedBindingType(key, in: storage, objectPayloads: objectPayloads),
                  kind == 2 else { continue }
            let name = String(decoding: key, as: UTF8.self)
            guard let record = decoded.records.first(where: { asciiLower($0.textFields[0]) == name }),
                  asciiLower(record.textFields[1]) == objectType,
                  case .objectText(let elements) = record.values,
                  elements.count == (storage.global[key]?.elements.count ?? -1) else {
                throw ResourceError.rejected("save_new_object_roundtrip_shape")
            }
            if objectType == "timer" {
                guard elements.count == 1, let element = elements.first, element.reference.isEmpty,
                      let timer = element.timerPayload, timer.isSupportedEnabledCallbackTimer,
                      timer.baseRecordWord == 0, let live = storage.global[key]?.first,
                      case .object(let handle) = live, let timerState = storage.timers[handle],
                      let callback = timerState.callback,
                      try timer.callbackStrings[0].utf16Text(in: output) == callback.label,
                      try timer.callbackStrings[1].utf16Text(in: output) == timerState.argument else {
                    throw ResourceError.rejected("save_new_active_timer_roundtrip_mismatch")
                }
            } else if Self.visualPayloadTypes.contains(objectType) {
                guard elements.allSatisfy({ element in
                    guard element.reference.isEmpty else { return false }
                    switch objectType {
                    case "msg": return element.messagePayload != nil
                    case "theora": return elements.count == 1 && element.theoraPayload != nil
                    case "btn", "sbtn": return element.buttonPayload != nil
                    default: return element.imagePayload != nil
                    }
                }) else {
                    throw ResourceError.rejected("save_new_visual_object_roundtrip_mismatch")
                }
            }
        }
        return output
    }

    /// Replace one scalar array without rewriting any unknown header fields.
    /// Require the existing byte length so later state sections stay at the same offsets.
    static func replacingCalValScalar(in state: Data, at offset: Int, name: String,
                                     with replacement: Values) throws -> Data {
        let arrays = try readCalVal(state: state, at: offset)
        let matches = arrays.records.filter { asciiLower($0.textFields[0]) == asciiLower(name) }
        guard matches.count == 1, let record = matches.first, let start = record.valueOffset else {
            throw ResourceError.rejected("save_scalar_replacement_identity")
        }
        var bytes = Data()
        switch (record.values, replacement) {
        case (.integers(let old), .integers(let values)) where old.count == values.count:
            for value in values {
                withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
            }
        case (.strings(let old), .strings(let values)) where old.count == values.count:
            for value in values {
                guard let units = Int16(exactly: value.utf16.count),
                      let text = value.data(using: .utf16LittleEndian),
                      bytes.count + 2 + text.count <= record.nextDecodedOffset - start else {
                    throw ResourceError.rejected("save_scalar_replacement_length")
                }
                withUnsafeBytes(of: units.littleEndian) { bytes.append(contentsOf: $0) }
                bytes.append(text)
            }
        default:
            throw ResourceError.rejected("save_scalar_replacement_type_or_count")
        }
        guard bytes.count == record.nextDecodedOffset - start else {
            throw ResourceError.rejected("save_scalar_replacement_length")
        }
        var result = state
        result.replaceSubrange((state.startIndex + start)..<(state.startIndex + record.nextDecodedOffset), with: bytes)
        return result
    }
}
