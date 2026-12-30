import Foundation

package enum ObservedDialogueReadHistory {
    private static let name = "MacDialogueReadHistory-v1.json"
    package static let maximumCount = 32_768
    private static let maximumBytes = maximumCount * 68 + 2

    package static func key(for position: ScriptLocation) -> String {
        Data("\(position.sourceFile)\n\(position.sourceSHA256)\n\(position.byteOffset)\n\(position.byteLength)".utf8).sha256Hex
    }

    package static func load(from directory: SafeDirectory) throws -> Set<String> {
        try decode(directory.readIfPresent(name, limit: maximumBytes))
    }

    package static func record(_ key: String, in directory: SafeDirectory) throws -> Set<String> {
        try recordBatch([key], in: directory)
    }

    package static func recordBatch(_ additions: Set<String>, in directory: SafeDirectory) throws -> Set<String> {
        guard additions.count <= maximumCount, additions.allSatisfy({ $0.utf8.count == 64 &&
              $0.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } })
        else { throw ResourceError.rejected("mac_dialogue_read_history_invalid") }
        return try directory.withExclusiveSaveAccess {
            let previous = try directory.readIfPresent(name, limit: maximumBytes)
            let saved = try decode(previous)
            let keys = saved.union(additions)
            guard keys.count <= maximumCount, keys.count > saved.count else { return saved }
            let data = try JSONEncoder().encode(keys.sorted())
            try directory.replaceAtomically(name, data: data, limit: maximumBytes,
                                            expectedDestination: previous.map { .sha256($0.sha256Hex) } ?? .absent)
            return keys
        }
    }

    private static func decode(_ data: Data?) throws -> Set<String> {
        guard let data else { return [] }
        let keys = try JSONDecoder().decode([String].self, from: data)
        guard keys.count <= maximumCount, keys.allSatisfy({ key in
            key.utf8.count == 64 && key.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }) else { throw ResourceError.rejected("mac_dialogue_read_history_invalid") }
        return Set(keys)
    }
}
