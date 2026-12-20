import Foundation

extension SaveVariableArrays {
    /// Replace only a message's primary buffer and its UTF-16 cursor. This is
    /// a bounded building block; it does not serialize the other message state.
    static func replacingMessagePrimaryCandidate(in state: Data, decodedOffset: Int,
                                                 recordIndex: Int, elementIndex: Int,
                                                 displayed: String, pending: String) throws -> Data {
        let original = try Self(state: state, decodedOffset: decodedOffset)
        guard original.records.indices.contains(recordIndex),
              asciiLower(original.records[recordIndex].textFields[1]) == "msg",
              case .objectText(let elements) = original.records[recordIndex].values,
              elements.indices.contains(elementIndex), let payload = elements[elementIndex].messagePayload,
              let primary = payload.textStrings.first, payload.stringOffsets.first == primary.decodedOffset - 2,
              primary.decodedOffset >= 2, primary.length >= 0,
              primary.decodedOffset <= state.count, primary.length <= state.count - primary.decodedOffset,
              payload.fixedRecordOffset >= 0, payload.fixedRecordOffset + 0x48 <= primary.decodedOffset - 2 else {
            throw ResourceError.rejected("saved_message_write_template_outside_profile")
        }
        let raw = Data(state[(state.startIndex + primary.decodedOffset)..<(state.startIndex + primary.decodedOffset + primary.length)])
        guard raw.sha256Hex == primary.sha256 else { throw ResourceError.rejected("saved_message_write_template_identity") }
        let text = displayed + pending
        guard text.utf8.count <= 8192, !text.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }),
              let count = Int16(exactly: text.utf16.count),
              let cursor = Int32(exactly: displayed.utf16.count),
              let bytes = text.data(using: .utf16LittleEndian) else {
            throw ResourceError.rejected("saved_message_write_text_outside_profile")
        }
        let displayedOutput = try ScriptStorage.MessageObject.parseOutput(displayed)
        let pendingOutput = try ScriptStorage.MessageObject.parseOutput(pending)
        guard displayedOutput.count + pendingOutput.count <= 128,
              state.count - primary.length + bytes.count <= SaveEnvelope.maxFileBytes else {
            throw ResourceError.rejected("saved_message_write_limit")
        }
        var replacement = Data()
        withUnsafeBytes(of: count.littleEndian) { replacement.append(contentsOf: $0) }
        replacement.append(bytes)
        var result = state
        withUnsafeBytes(of: cursor.littleEndian) {
            result.replaceSubrange((result.startIndex + payload.fixedRecordOffset + 0x44)..<(result.startIndex + payload.fixedRecordOffset + 0x48), with: $0)
        }
        result.replaceSubrange((result.startIndex + primary.decodedOffset - 2)..<(result.startIndex + primary.decodedOffset + primary.length), with: replacement)
        let checked = try Self(state: result, decodedOffset: decodedOffset)
        guard checked.records.indices.contains(recordIndex),
              case .objectText(let checkedElements) = checked.records[recordIndex].values,
              checkedElements.indices.contains(elementIndex), let written = checkedElements[elementIndex].messagePayload else {
            throw ResourceError.rejected("saved_message_write_roundtrip_shape")
        }
        let parsed = try written.primaryText(in: result)
        guard parsed.displayed == displayed, parsed.pending == pending,
              checked.nextDecodedOffset == original.nextDecodedOffset + bytes.count - primary.length else {
            throw ResourceError.rejected("saved_message_write_roundtrip_mismatch")
        }
        return result
    }

    static func replacingMessagePrimaryCandidate(in state: Data, decodedOffset: Int,
                                                 recordIndex: Int, elementIndex: Int,
                                                 message: ScriptStorage.MessageObject) throws -> Data {
        guard let text = message.primaryTextWriteCandidate() else {
            throw ResourceError.rejected("saved_message_write_source_unavailable")
        }
        return try replacingMessagePrimaryCandidate(in: state, decodedOffset: decodedOffset,
            recordIndex: recordIndex, elementIndex: elementIndex, displayed: text.displayed, pending: text.pending)
    }

    /// Replace the audited message layout fields in an
    /// existing template. The rest of the message object remains unverified.
    static func replacingMessageLayoutCandidate(in state: Data, decodedOffset: Int,
                                                recordIndex: Int, elementIndex: Int,
                                                message: ScriptStorage.MessageObject) throws -> Data {
        let original = try Self(state: state, decodedOffset: decodedOffset)
        guard original.records.indices.contains(recordIndex),
              asciiLower(original.records[recordIndex].textFields[1]) == "msg",
              case .objectText(let elements) = original.records[recordIndex].values,
              elements.indices.contains(elementIndex), let payload = elements[elementIndex].messagePayload,
              payload.textStrings.count == 5, payload.stringOffsets.count == 5,
              payload.fixedRecordOffset >= 0, payload.fixedRecordOffset <= state.count - 189,
              let reserve = message.kinsokuWordLength else {
            throw ResourceError.rejected("saved_message_layout_write_template_outside_profile")
        }
        if let bounds = message.textBounds {
            guard bounds.count == 4, bounds[2] >= bounds[0], bounds[3] >= bounds[1],
                  Int64(bounds[2]) - Int64(bounds[0]) <= 4096,
                  Int64(bounds[3]) - Int64(bounds[1]) <= 4096 else {
                throw ResourceError.rejected("saved_message_layout_write_bounds_outside_profile")
            }
        }
        if let margins = message.textMargins, margins.count != 2 {
            throw ResourceError.rejected("saved_message_layout_write_margins_outside_profile")
        }
        let values = [message.prohibitedLineStart, message.prohibitedLineEnd, message.ignoredReturnWords]
        var replacements: [(range: Range<Int>, bytes: Data)] = []
        for (index, value) in values.enumerated() {
            let reference = payload.textStrings[index + 2]
            guard reference.decodedOffset >= 2, reference.length >= 0,
                  reference.decodedOffset <= state.count, reference.length <= state.count - reference.decodedOffset,
                  payload.stringOffsets[index + 2] == reference.decodedOffset - 2,
                  value.utf8.count <= 8192, let length = Int16(exactly: value.utf16.count),
                  let encoded = value.data(using: .utf16LittleEndian),
                  Data(state[(state.startIndex + reference.decodedOffset)..<(state.startIndex + reference.decodedOffset + reference.length)]).sha256Hex == reference.sha256 else {
                throw ResourceError.rejected("saved_message_layout_write_string_outside_profile")
            }
            var bytes = Data()
            withUnsafeBytes(of: length.littleEndian) { bytes.append(contentsOf: $0) }
            bytes.append(encoded)
            replacements.append(((reference.decodedOffset - 2)..<(reference.decodedOffset + reference.length), bytes))
        }
        let delta = replacements.reduce(0) { $0 + $1.bytes.count - $1.range.count }
        guard delta <= SaveEnvelope.maxFileBytes - state.count else {
            throw ResourceError.rejected("saved_message_layout_write_limit")
        }
        var result = state
        func store(_ value: Int32, at offset: Int) {
            withUnsafeBytes(of: value.littleEndian) {
                result.replaceSubrange((result.startIndex + payload.fixedRecordOffset + offset)..<(result.startIndex + payload.fixedRecordOffset + offset + 4), with: $0)
            }
        }
        if let bounds = message.textBounds {
            for (index, value) in bounds.enumerated() { store(value, at: 0x0c + index * 4) }
        }
        if let margins = message.textMargins {
            for (index, value) in margins.enumerated() { store(value, at: 0x90 + index * 4) }
        }
        store(reserve, at: 0x8c)
        result[result.startIndex + payload.fixedRecordOffset + 0x9a] = message.asEnabled ? 1 : 0
        result[result.startIndex + payload.fixedRecordOffset + 0x9b] = message.apEnabled ? 1 : 0
        for replacement in replacements.reversed() {
            result.replaceSubrange((result.startIndex + replacement.range.lowerBound)..<(result.startIndex + replacement.range.upperBound), with: replacement.bytes)
        }
        let checked = try Self(state: result, decodedOffset: decodedOffset)
        guard checked.records.indices.contains(recordIndex),
              case .objectText(let checkedElements) = checked.records[recordIndex].values,
              checkedElements.indices.contains(elementIndex), let written = checkedElements[elementIndex].messagePayload,
              written.textStrings.count == 5, written.rawKinsokuWordLength == reserve,
              written.rawAsEnabled == (message.asEnabled ? 1 : 0), written.rawApEnabled == (message.apEnabled ? 1 : 0),
              (message.textBounds == nil || written.drawableRectangle == message.textBounds),
              (message.textMargins == nil || written.rawTextMargins == message.textMargins),
              checked.nextDecodedOffset == original.nextDecodedOffset + delta else {
            throw ResourceError.rejected("saved_message_layout_write_roundtrip_shape")
        }
        for (reference, value) in zip(written.textStrings[2...4], values) {
            guard try reference.utf16Text(in: result).utf16.elementsEqual(value.utf16) else {
                throw ResourceError.rejected("saved_message_layout_write_roundtrip_mismatch")
            }
        }
        return result
    }

    /// Update only the first four user integers in an existing image template.
    /// All other image state remains opaque and must not be treated as current.
    static func replacingImageUserIntegersCandidate(in state: Data, decodedOffset: Int,
                                                    recordIndex: Int, elementIndex: Int,
                                                    values: [Int32]) throws -> Data {
        let original = try Self(state: state, decodedOffset: decodedOffset)
        guard values.count == 4, original.records.indices.contains(recordIndex),
              ["img", "simg"].contains(asciiLower(original.records[recordIndex].textFields[1])),
              case .objectText(let elements) = original.records[recordIndex].values,
              elements.indices.contains(elementIndex), let payload = elements[elementIndex].imagePayload,
              payload.userIntegerReferences.count == 8, payload.userIntegerWords.count == 8 else {
            throw ResourceError.rejected("saved_image_user_integer_write_outside_profile")
        }
        var result = state
        for (reference, value) in zip(payload.userIntegerReferences.prefix(4), values) {
            let start = reference.decodedOffset
            guard start >= 0, reference.length == 4, start <= state.count - 4,
                  Data(state[(state.startIndex + start)..<(state.startIndex + start + 4)]).sha256Hex == reference.sha256 else {
                throw ResourceError.rejected("saved_image_user_integer_template_identity")
            }
            withUnsafeBytes(of: value.littleEndian) {
                result.replaceSubrange((result.startIndex + start)..<(result.startIndex + start + 4), with: $0)
            }
        }
        let checked = try Self(state: result, decodedOffset: decodedOffset)
        guard checked.records.indices.contains(recordIndex),
              case .objectText(let writtenElements) = checked.records[recordIndex].values,
              writtenElements.indices.contains(elementIndex), let written = writtenElements[elementIndex].imagePayload,
              Array(written.userIntegerWords.prefix(4)) == values,
              written.userIntegerWords.dropFirst(4).elementsEqual(payload.userIntegerWords.dropFirst(4)),
              checked.nextDecodedOffset == original.nextDecodedOffset else {
            throw ResourceError.rejected("saved_image_user_integer_write_roundtrip_mismatch")
        }
        return result
    }

    /// Candidate for an immediate, axis-aligned image placement on an existing
    /// template. Resource identity and the rest of the object remain unverified.
    static func replacingImagePlacementCandidate(in state: Data, decodedOffset: Int,
                                                  recordIndex: Int, elementIndex: Int,
                                                  placement: SIMD3<Int32>, scale: SIMD3<Int32>) throws -> Data {
        let original = try Self(state: state, decodedOffset: decodedOffset)
        guard original.records.indices.contains(recordIndex),
              ["img", "simg"].contains(asciiLower(original.records[recordIndex].textFields[1])),
              case .objectText(let elements) = original.records[recordIndex].values,
              elements.indices.contains(elementIndex), let payload = elements[elementIndex].imagePayload,
              payload.fixedRecord.length == 0xa5e, payload.fixedRecord.decodedOffset >= 0,
              payload.fixedRecord.decodedOffset <= state.count,
              payload.fixedRecord.length <= state.count - payload.fixedRecord.decodedOffset,
              scale.z == 100,
              (0..<3).allSatisfy({ (-16_777_216...16_777_216).contains(placement[$0]) &&
                  (-16_777_216...16_777_216).contains(scale[$0]) }) else {
            throw ResourceError.rejected("saved_image_placement_write_outside_profile")
        }
        let start = payload.fixedRecord.decodedOffset
        let fixed = Data(state[(state.startIndex + start)..<(state.startIndex + start + payload.fixedRecord.length)])
        guard fixed.sha256Hex == payload.fixedRecord.sha256 else {
            throw ResourceError.rejected("saved_image_placement_template_identity")
        }
        var result = state
        func store(_ value: Int32, at offsets: [Int]) {
            for offset in offsets {
                withUnsafeBytes(of: value.littleEndian) {
                    result.replaceSubrange((result.startIndex + start + offset)..<(result.startIndex + start + offset + 4), with: $0)
                }
            }
        }
        // Immediate path 0x5ac85c–0x5ac9aa copies each target into both
        // current and origin fields. Four rotation/depth-angle values are zero.
        for (value, offsets) in [
            (placement.x, [0x8fd, 0x909, 0x915]), (placement.y, [0x901, 0x90d, 0x919]),
            (placement.z, [0x905, 0x911, 0x91d]),
            (Int32(0), [0x921, 0x925, 0x929, 0x92d, 0x931, 0x935, 0x939, 0x93d, 0x941, 0x945, 0x949, 0x94d]),
            (scale.x, [0x951, 0x955, 0x959]), (scale.y, [0x95d, 0x961, 0x965]),
            (scale.z, [0x969, 0x96d, 0x971]), (Int32(0), [0x9e9, 0x9ed, 0xa3e])
        ] { store(value, at: offsets) }
        let checked = try Self(state: result, decodedOffset: decodedOffset)
        guard checked.records.indices.contains(recordIndex),
              case .objectText(let checkedElements) = checked.records[recordIndex].values,
              checkedElements.indices.contains(elementIndex), let written = checkedElements[elementIndex].imagePayload,
              written.staticPlacement == placement, written.staticScale == scale,
              written.drawGate == payload.drawGate, written.enableFlag == payload.enableFlag,
              checked.nextDecodedOffset == original.nextDecodedOffset else {
            throw ResourceError.rejected("saved_image_placement_write_roundtrip_mismatch")
        }
        return result
    }
}
