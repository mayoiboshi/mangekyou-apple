import Foundation

extension SaveLegacyVariableArrays {
    /// Build a V5-shaped scalar-only CalVal reader candidate. Its opaque
    /// section and scalar headers are zero placeholders for local readback only;
    /// this byte buffer is never accepted for slot publication.
    static func liveV5ScalarSubsetCandidate(storage: ScriptStorage) throws -> Data {
        let keys = Set(storage.global.keys.filter { key in
            guard !SaveVariableArrays.routineResultBindingKeys.contains(key),
                  let type = SaveVariableArrays.generatedBindingType(key, in: storage) else { return false }
            return type.kind <= 1
        })
        guard keys.count <= 65_536 else {
            throw ResourceError.rejected("legacy_v5_scalar_subset_record_limit")
        }
        let empty = Data("CalVal\0\0".utf8) + Data([1, 0, 0, 0]) + Data(repeating: 0, count: 8)
        let header = try SaveLegacyVariableArrays(state: empty, at: 0)
        let sourceBytes = try SaveVariableArrays.encodeCalValValues(
            template: empty, storage: storage, newBindingKeys: keys)
        let source = try SaveVariableArrays.readCalVal(state: sourceBytes, at: 0)
        let sourceStorage = try ScriptStorage.stageSavedGlobalScalars(source)
        guard source.nextDecodedOffset == sourceBytes.count, source.records.count == keys.count,
              keys.allSatisfy({ sourceStorage.global[$0]?.elements == storage.global[$0]?.elements }) else {
            throw ResourceError.rejected("legacy_v5_scalar_subset_source_mismatch")
        }

        func appendWord(_ value: Int32, to data: inout Data) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        func appendANSI(_ value: String, to data: inout Data) throws {
            let bytes = try encodeScriptCP932(value)
            guard !bytes.contains(0), let length = UInt16(exactly: bytes.count),
                  data.count <= SaveEnvelope.maxFileBytes - 2 - bytes.count else {
                throw ResourceError.rejected("legacy_v5_scalar_subset_string_bounds")
            }
            withUnsafeBytes(of: length.littleEndian) { data.append(contentsOf: $0) }
            data.append(bytes)
        }
        var records: [(key: Data, bytes: Data)] = []
        for record in source.records.sorted(by: {
            Data(asciiLower($0.textFields[0]).utf8).lexicographicallyPrecedes(
                Data(asciiLower($1.textFields[0]).utf8))
        }) {
            let key = Data(asciiLower(record.textFields[0]).utf8)
            guard keys.contains(key), let binding = storage.global[key],
                  let count = Int32(exactly: binding.elements.count), !binding.elements.isEmpty else {
                throw ResourceError.rejected("legacy_v5_scalar_subset_binding_missing")
            }
            let descriptor: String
            let kind: UInt8
            var values = Data()
            switch record.values {
            case .integers(let integers):
                guard integers == binding.elements.compactMap(\.integer),
                      integers.count == binding.elements.count else {
                    throw ResourceError.rejected("legacy_v5_scalar_subset_integer_mismatch")
                }
                kind = 0
                descriptor = "int"
                for value in integers { appendWord(value, to: &values) }
            case .strings(let strings):
                let liveStrings = binding.elements.compactMap { value -> String? in
                    guard case .string(let text) = value else { return nil }
                    return text
                }
                guard strings == liveStrings,
                      strings.count == binding.elements.count else {
                    throw ResourceError.rejected("legacy_v5_scalar_subset_string_mismatch")
                }
                kind = 1
                descriptor = "str"
                for value in strings { try appendANSI(value, to: &values) }
            case .objectText, .absent:
                throw ResourceError.rejected("legacy_v5_scalar_subset_non_scalar_source")
            }
            var bytes = Data(repeating: 0, count: 14)
            bytes[8] = kind
            bytes[9] = 0
            try appendANSI(record.textFields[0], to: &bytes)
            try appendANSI(descriptor, to: &bytes)
            for dimension in [count, 1, 1, 1] { appendWord(dimension, to: &bytes) }
            appendWord(count, to: &bytes)
            bytes.append(values)
            records.append((key, bytes))
        }

        guard let recordCount = Int32(exactly: records.count) else {
            throw ResourceError.rejected("legacy_v5_scalar_subset_record_count")
        }
        var candidate = Data(empty.prefix(header.globals.offset))
        appendWord(recordCount, to: &candidate)
        for record in records { candidate.append(record.bytes) }
        let decoded = try SaveLegacyVariableArrays(state: candidate, at: 0)
        guard decoded.nextDecodedOffset == candidate.count,
              decoded.globals.records.count == records.count else {
            throw ResourceError.rejected("legacy_v5_scalar_subset_reader_boundary")
        }
        let restored = try decoded.globals.scalarBindings(in: candidate)
        guard keys.allSatisfy({ restored[$0]?.elements == storage.global[$0]?.elements }) else {
            throw ResourceError.rejected("legacy_v5_scalar_subset_reader_values")
        }
        return candidate
    }
}
