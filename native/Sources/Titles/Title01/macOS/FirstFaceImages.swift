import Foundation
import MangekyouCore
import os

/// The desktop replay indexes the face names, but usually has no local
/// copy. Open the original game only when the script actually requests one.
final class FirstFaceImages: Sendable {
    private struct State: Sendable {
        var source: SafeDirectory?
        var last: (path: String, bytes: Data)?
    }

    private let game: SafeDirectory
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(game: SafeDirectory) { self.game = game }

    // ScriptRepository calls the supplier only for an indexed, unbound name.
    func resolve(_ logical: String) throws -> ScriptModuleReference? {
        let name = String(decoding: try ScriptModuleCatalog.key(logical), as: UTF8.self)
        let path = "data1.pack/" + name
        guard FirstTitleProfile.faceName(path) != nil else { return nil }
        return try ScriptModuleReference(logicalPath: name, sourceFile: path, sourceSHA256: read(path).sha256Hex)
    }

    func read(_ path: String) throws -> Data {
        guard FirstTitleProfile.faceName(path) != nil else { throw ResourceError.rejected("first_face_path") }
        try Task.checkCancellation()
        return try state.withLock { cache in
            if let last = cache.last, last.path.utf8.elementsEqual(path.utf8) { return last.bytes }
            if cache.source == nil {
                cache.source = try QliePackSet.open(gameRoot: game, preferredExecutable: FirstTitleProfile.executable)
            }
            guard let source = cache.source else { throw ResourceError.rejected("first_face_source_missing") }
            let data = try source.read(path, limit: FirstTitleProfile.faceByteLimit)
            cache.last = (path, data)
            return data
        }
    }
}
