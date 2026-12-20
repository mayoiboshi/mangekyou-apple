import Foundation

extension SaveVariableArrays {
    package struct IntegerAuditRecord: Encodable, Sendable {
        package let nameSHA256: String
        package let recordOffset: Int
        package let recordLength: Int
        package let recordSHA256: String
        package let valueOffset: Int
        package let values: [Int32]
    }

    /// Inspect only named integer records from the parsed V11 CalVal bank.
    /// Duplicate bindings remain separate records for the caller to assess.
    package static func inspectIntegerAuditRecords(state: Data, calValOffset: Int,
        nameSHA256s: Set<String>) throws -> [IntegerAuditRecord] {
        guard !nameSHA256s.isEmpty, nameSHA256s.count <= 16,
              nameSHA256s.allSatisfy({ $0.utf8.count == 64 }) else {
            throw ResourceError.rejected("integer_audit_names_outside_profile")
        }
        let arrays = try readCalVal(state: state, at: calValOffset, slotHeaderVersion: 11)
        return try arrays.records.compactMap { record in
            let name = Data(asciiLower(record.textFields[0]).utf8).sha256Hex
            guard nameSHA256s.contains(name) else { return nil }
            guard case .integers(let values) = record.values, values.count <= 32,
                  let valueOffset = record.valueOffset, record.decodedOffset >= 0,
                  record.nextDecodedOffset <= state.count, record.nextDecodedOffset >= record.decodedOffset else {
                throw ResourceError.rejected("integer_audit_record_outside_profile")
            }
            let bytes = state.subdata(in: record.decodedOffset..<record.nextDecodedOffset)
            return IntegerAuditRecord(nameSHA256: name, recordOffset: record.decodedOffset,
                recordLength: bytes.count, recordSHA256: bytes.sha256Hex, valueOffset: valueOffset, values: values)
        }
    }
}
