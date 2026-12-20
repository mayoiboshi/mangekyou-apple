import Foundation

extension ScriptStorage {
    /// Stage the category-2 scalar bindings independently of object reconstruction.
    static func stageSavedGlobalScalars(_ arrays: SaveVariableArrays) throws -> ScriptStorage {
        var staged = ScriptStorage()
        for record in arrays.records {
            let name = record.textFields[0]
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
            try staged.stageSavedGlobalScalar(name, type: type, values: values)
        }
        try staged.validate()
        return staged
    }

    mutating func stageSavedGlobalScalar(_ name: String, type: String, values: [ScriptValue]) throws {
        let key = Data(asciiLower(name).utf8)
        guard global[key] == nil,
              try declare(name, category: "gvar", type: type, count: values.count, validateAfter: false),
              global[key] != nil else {
            throw ResourceError.rejected("save_global_binding_identity")
        }
        global[key] = ScriptBinding(elements: values)
    }

    /// Rebuild standalone text objects in the isolated restore candidate.
    /// Reference-only entries need the original alias mapping.
    mutating func stageSavedGlobalTextObjects(_ arrays: SaveVariableArrays,
                                             captureLocalCheckpointPreviews: Bool = false) throws -> (lists: Int, tables: Int) {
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
                try staged.restoreSavedTextObject(handle, lines: payload.lines, remainingBytes: &remainingTextBytes,
                    captureLocalCheckpointPreview: captureLocalCheckpointPreviews)
            }
            if type == "list" { counts.lists += 1 } else { counts.tables += 1 }
        }
        try staged.validate()
        self = staged
        return counts
    }

    mutating func restoreSavedTextObject(_ handle: UInt64, lines: [String], remainingBytes: inout Int,
                                         captureLocalCheckpointPreview: Bool = false) throws {
        guard lines.count <= 10_000 else {
            throw ResourceError.rejected("saved_text_object_line_limit")
        }
        let byteCount = lines.reduce(3) { $0 + $1.utf8.count + 1 }
        guard byteCount <= 1024 * 1024, byteCount <= remainingBytes else {
            throw ResourceError.rejected("saved_text_object_size_limit")
        }
        var text = Data([0xef, 0xbb, 0xbf])
        text.reserveCapacity(byteCount)
        for line in lines {
            guard !line.unicodeScalars.contains(where: { $0.value == 0 || $0 == "\r" || $0 == "\n" }) else {
                throw ResourceError.rejected("saved_text_object_line_outside_profile")
            }
            text.append(contentsOf: line.utf8)
            text.append(10)
        }
        let handleHex = String(handle, radix: 16)
        let paddedHandle = String(repeating: "0", count: max(0, 16 - handleHex.count)) + handleHex
        if lists[handle] != nil {
            let previewName = captureLocalCheckpointPreview
                ? "save-list-preview-\(paddedHandle).txt" : "save-list-preview.txt"
            lists[handle] = try ScriptStringList(data: text, relativePath: previewName)
            if captureLocalCheckpointPreview { localRestoreTextObjectPreviewSources[previewName] = text }
        } else if tables[handle] != nil {
            let previewName = captureLocalCheckpointPreview
                ? "save-table-preview-\(paddedHandle).txt" : "save-table-preview.txt"
            tables[handle] = try ScriptTable(data: text, relativePath: previewName, allowWideKeys: true)
            if captureLocalCheckpointPreview { localRestoreTextObjectPreviewSources[previewName] = text }
        } else {
            throw ResourceError.rejected("save_global_text_object_binding_identity")
        }
        remainingBytes -= byteCount
    }
}
