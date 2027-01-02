import Foundation

/// A platform-neutral result. A match identifies the data edition, not
/// whether a host has its media decoder, language overlay or runtime.
public struct SeriesInstallation: Codable, Equatable, Identifiable, Sendable {
    public var id: QlieTitleIdentity { title }
    public let title: QlieTitleIdentity
    public let folder: URL
    public let firstChinese: Bool

    public init(in root: SafeDirectory) throws {
        let title = try QlieTitleIdentity.identify(in: root)
        guard title != .generic else { throw ResourceError.rejected("series_unknown_edition") }
        self.title = title
        // Foundation may rewrite /private/var as the symlink /var. Keep
        // the physical path already checked by SafeDirectory.
        folder = root.root
        firstChinese = try title == .title01 && FirstChinesePatch.isInstalled(in: root)
    }
}

public struct SeriesFolderScan: Sendable {
    public private(set) var installations: [SeriesInstallation] = []
    public private(set) var unmatched: [URL] = []
    public private(set) var truncated = false

    public init() {}

    /// Accept a game folder or its parent. Do not recurse through a user's
    /// whole drive or follow aliases discovered inside an imported folder.
    public mutating func add(_ root: SafeDirectory) throws {
        try Task.checkCancellation()
        let entries = try root.entries()
        if entries.contains(where: { $0.name == "GameData" }) {
            try consider(root)
            return
        }
        var examined = 0
        for entry in entries where entry.kind == .directory && !entry.name.hasPrefix(".") &&
                !entry.name.lowercased().hasSuffix(".app") {
            try Task.checkCancellation()
            guard examined < 256 else { truncated = true; break }
            examined += 1
            guard let child = try? root.subdirectory(entry.name),
                  (try? child.subdirectory("GameData")) != nil else { continue }
            try consider(child)
        }
    }

    private mutating func consider(_ directory: SafeDirectory) throws {
        let path = directory.root.path
        guard !installations.contains(where: { $0.folder.path == path }),
              !unmatched.contains(where: { $0.path == path }) else { return }
        do {
            installations.append(try SeriesInstallation(in: directory))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            unmatched.append(directory.root)
        }
    }
}
