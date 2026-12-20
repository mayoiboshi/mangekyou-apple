import Foundation

extension ScriptStorage {
    struct SavedBuiltinIdentityCheck: Encodable, Sendable {
        let name: String
        let objectType: String
        let elementCount: Int
        let expectedCapacity: Int?
        let status: EvidenceStatus
        let issue: String?
    }

    /// Stage the category-2 scalar bindings independently of object reconstruction.
    static func stageSavedGlobalScalars(_ arrays: SaveVariableArrays, slotHeaderVersion: Int32 = 10) throws -> ScriptStorage {
        var staged = ScriptStorage()
        var seenBuiltinScalars: Set<Data> = []
        for record in arrays.records {
            let name = record.textFields[0]
            let key = Data(asciiLower(name).utf8)
            let values: [ScriptValue]
            let type: String
            switch record.values {
            case .integers(let integers):
                values = integers.map(ScriptValue.integer)
                type = "int"
            case .strings(let strings):
                guard strings.allSatisfy({ $0.utf8.count <= 8192 }) else {
                    throw ResourceError.rejected("save_global_string_value_limit")
                }
                values = strings.map(ScriptValue.string)
                type = "str"
            case .objectText, .absent:
                continue
            }
            if slotHeaderVersion == 11, savedBuiltinScalarNames.contains(key) {
                // These names are already supplied by the runtime's system bank.
                guard seenBuiltinScalars.insert(key).inserted, values.count == 1,
                      case .integer(let saved) = values[0], try staged.read(name).integer == saved else {
                    throw ResourceError.rejected("save_builtin_scalar_identity")
                }
                continue
            }
            let dimensions = record.rankedArrayDimensions
            if dimensions != nil, !record.hasValidArrayDimensions(elementCount: values.count) {
                throw ResourceError.rejected("save_global_array_dimensions")
            }
            guard staged.global[key] == nil,
                  try staged.declare(name, category: "gvar", type: type, count: values.count, validateAfter: false,
                                     explicitArray: dimensions != nil, arrayDimensions: dimensions),
                  var binding = staged.global[key] else {
                throw ResourceError.rejected("save_global_binding_identity")
            }
            binding.elements = values
            staged.global[key] = binding
        }
        try staged.validate()
        return staged
    }

    /// Match neutral saved descriptors to objects already installed by the host.
    func stageSavedEmptyImagePool(_ arrays: SaveVariableArrays) throws -> Bool {
        let records = arrays.records.filter { Data(asciiLower($0.textFields[0]).utf8) == Self.imagePoolName }
        guard !records.isEmpty else { return false }
        guard records.count == 1, asciiLower(records[0].textFields[1]) == "ppngpool",
              records[0].header[records[0].header.startIndex + 13] == 0,
              arrays.hasOwnedObjectReferences(records[0]),
              case .objectText(let elements) = records[0].values, elements.count == 1,
              let payload = elements[0].payload, payload.baseField == 0 else {
            throw ResourceError.rejected("saved_image_pool_identity")
        }
        // 0x6b6109 skips preloading for an empty list. This runtime has no
        // resident PPNG entries, so there is no pool state to mutate here.
        guard payload.declaredLineCount == 0, payload.lines.isEmpty else {
            throw ResourceError.rejected("saved_image_pool_preload_unsupported")
        }
        return true
    }

    func savedBuiltinIdentityChecks(_ arrays: SaveVariableArrays,
                                   searchPathPrepared: Bool = false) -> [SavedBuiltinIdentityCheck] {
        var runtime = ScriptStorage()
        runtime.directSoundChannelCount = directSoundChannelCount
        runtime.readOnlySystemBank = readOnlySystemBank
        runtime.allowSavedV11OpaqueBuiltinIdentityCandidates = true
        let named = Dictionary(grouping: arrays.records) { Data(asciiLower($0.textFields[0]).utf8) }
        return arrays.records.compactMap { record in
            let name = asciiLower(record.textFields[0])
            let type = asciiLower(record.textFields[1])
            guard name == type || (name == "llog" && type == "slog") else { return nil }
            let key = Data(name.utf8)
            let elements: [SaveVariableArrays.ObjectElement]
            if case .objectText(let values) = record.values { elements = values }
            else { elements = [] }
            var expectedCapacity: Int?
            var issue: String?
            if named[key]?.count != 1 {
                issue = "saved_builtin_name_not_unique"
            } else if elements.isEmpty {
                issue = "saved_builtin_object_payload_unavailable"
            } else if !elements.allSatisfy({ $0.builtinBaseWord == 0 }) {
                issue = "saved_builtin_base_word_unsupported"
            } else if !arrays.hasOwnedObjectReferences(record) {
                issue = "saved_builtin_reference_ownership_unverified"
            } else if name == "path" && !searchPathPrepared {
                issue = "saved_builtin_search_path_not_staged"
            } else if name == "snd" || name == "dsnd" {
                let capacity = name == "snd" ? Self.streamChannelCount : directSoundChannelCount
                expectedCapacity = Int(capacity)
                if elements.count != Int(capacity) {
                    issue = "saved_builtin_sound_capacity_mismatch"
                } else if !elements.indices.allSatisfy({ index in
                    if case .object? = try? runtime.readIndexed(name, Int32(index)) { return true }
                    return false
                }) {
                    issue = "saved_builtin_runtime_handle_unavailable"
                }
            } else if elements.count != 1 {
                issue = "saved_builtin_singleton_count_mismatch"
            } else if case .object? = try? runtime.read(name) {
                if Self.v11OpaqueBuiltinHandle(for: key) != nil {
                    issue = "opaque_saved_builtin_identity_only_no_methods"
                } else {
                    issue = nil
                }
            } else {
                issue = "saved_builtin_runtime_handle_unavailable"
            }
            let status: EvidenceStatus = issue == nil ? .verified :
                (issue == "opaque_saved_builtin_identity_only_no_methods" ? .inferred : .unsupported)
            return .init(name: record.textFields[0], objectType: record.textFields[1],
                         elementCount: elements.count, expectedCapacity: expectedCapacity,
                         status: status, issue: issue)
        }
    }

    func verifiedSavedBuiltinIdentityCount(_ arrays: SaveVariableArrays, searchPathPrepared: Bool = false) -> Int {
        savedBuiltinIdentityChecks(arrays, searchPathPrepared: searchPathPrepared).count { $0.status == .verified }
    }

    /// Rebuild standalone text objects in the isolated restore candidate.
    /// Reference-only entries need the original alias mapping.
    mutating func stageSavedGlobalTextObjects(_ arrays: SaveVariableArrays) throws -> (lists: Int, tables: Int) {
        var staged = self
        var counts = (lists: 0, tables: 0)
        var remainingTextBytes = 8 * 1024 * 1024
        for record in arrays.records {
            let type = asciiLower(record.textFields[1])
            guard type == "list" || type == "table",
                  case .objectText(let elements) = record.values, !elements.isEmpty else { continue }
            let payloads = elements.compactMap(\.payload)
            guard payloads.count == elements.count,
                  payloads.allSatisfy({ $0.declaredLineCount >= 0 }) else { continue }
            let name = record.textFields[0]
            let key = Data(asciiLower(name).utf8)
            guard try staged.declare(name, category: "gvar", type: type, count: payloads.count),
                  let binding = staged.global[key], binding.elements.count == payloads.count else {
                throw ResourceError.rejected("save_global_text_object_binding_identity")
            }
            for (value, payload) in zip(binding.elements, payloads) {
                guard case .object(let handle) = value else {
                    throw ResourceError.rejected("save_global_text_object_binding_identity")
                }
                guard payload.lines.count <= 10_000 else {
                    throw ResourceError.rejected("saved_text_object_line_limit")
                }
                let byteCount = payload.lines.reduce(3) { $0 + $1.utf8.count + 1 }
                guard byteCount <= 1024 * 1024, byteCount <= remainingTextBytes else {
                    throw ResourceError.rejected("saved_text_object_size_limit")
                }
                remainingTextBytes -= byteCount
                var text = Data([0xef, 0xbb, 0xbf])
                text.reserveCapacity(byteCount)
                for line in payload.lines {
                    guard !line.unicodeScalars.contains(where: { $0.value == 0 || $0 == "\r" || $0 == "\n" }) else {
                        throw ResourceError.rejected("saved_text_object_line_outside_profile")
                    }
                    text.append(contentsOf: line.utf8)
                    text.append(10)
                }
                if type == "list" {
                    staged.lists[handle] = try ScriptStringList(data: text, relativePath: "save-list-preview.txt")
                } else {
                    staged.tables[handle] = try ScriptTable(data: text, relativePath: "save-table-preview.txt",
                                                            allowWideKeys: true)
                }
            }
            if type == "list" { counts.lists += 1 } else { counts.tables += 1 }
        }
        try staged.validate()
        self = staged
        return counts
    }
}
