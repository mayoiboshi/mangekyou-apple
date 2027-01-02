import Foundation
import CoreFoundation

public enum QlieTitleIdentity: String, Codable, Sendable, CaseIterable {
    case title01
    case title02
    case title03
    case title04
    case title05
    case generic

    package static let title01ConfigSHA256 = "7b4c68ccc67cbb52f93f45c0bffa7b6f10d3642a9e5977ce785c14b97c3919ad"
    package static let title01StartupSHA256 = "754a343bd5dd17442d38ad8d5ad358af026eceb87d0d8205e825834edfa55c7c"
    package static let title02ConfigSHA256 = "5f1ba4cb1642dd21fb25b67bb42518318a0110d40b17284a100d035e124bc3f3"
    package static let title02StartupSHA256 = "7b718e29b2000a658fb66c93b7d48ad366e3625ba01a0ad9c6f34af54b94137e"
    package static let title03ConfigSHA256 = "aa3afec4bb5c8624065ac597231feeb6d21513de918e3b4d5854d309ccb16c04"
    package static let title04ConfigSHA256 = "5aa7b865e283b615fea65866381595edbfc28d63eb1b466371e4a1cd1436b0df"
    package static let title05ConfigSHA256 = "8600dcf2ace873d943153354f127d97d7c3a219e8d5a5bc581ad6324a5dfb203"
    package static let title05StartupSHA256 = "793c5f20ea7b732168e3211642853e19c4a4be969f2aab84f660616f3c7294d1"

    package static func detect(configSHA256: String, startupSHA256: String) -> Self {
        if configSHA256 == title01ConfigSHA256 && startupSHA256 == title01StartupSHA256 {
            return .title01
        }
        if configSHA256 == title02ConfigSHA256 && startupSHA256 == title02StartupSHA256 {
            return .title02
        }
        // The verified editions of 02/03 and 04/05 share startup scripts.
        // Neither the startup script nor the archive count identifies a title.
        if configSHA256 == title03ConfigSHA256 && startupSHA256 == title02StartupSHA256 {
            return .title03
        }
        if configSHA256 == title04ConfigSHA256 && startupSHA256 == title05StartupSHA256 {
            return .title04
        }
        if configSHA256 == title05ConfigSHA256 && startupSHA256 == title05StartupSHA256 {
            return .title05
        }
        return .generic
    }

    /// Identify a selected installation without loading the story or opening saves.
    public static func identify(in game: SafeDirectory, assets: SafeDirectory? = nil) throws -> Self {
        let config = try game.read("GameData/System/config.txt", limit: 1024 * 1024)
        let digest = config.sha256Hex
        guard [title01ConfigSHA256, title02ConfigSHA256, title03ConfigSHA256,
               title04ConfigSHA256, title05ConfigSHA256].contains(digest) else { return .generic }
        try Task.checkCancellation()
        guard let packed = try assets ?? QliePackSet.open(gameRoot: game), packed.isPackBacked else {
            throw ResourceError.rejected("qlie_pack_set_required")
        }
        let startup = try packed.read("data0.pack/startup.s", limit: 16 * 1024 * 1024)
        return detect(configSHA256: digest, startupSHA256: startup.sha256Hex)
    }
}

package struct QlieRuntimeCatalog: Sendable {
    package struct LazyResource: Sendable {
        package let logicalPath: String
        package let sourceFile: String
    }

    private static let configPath = "GameData/System/config.txt"
    private static let startupPath = "data0.pack/startup.s"
    private static let maxConfigBytes = 1024 * 1024
    private static let maxEagerEntryBytes = 16 * 1024 * 1024
    private static let maxTotalEagerBytes = 128 * 1024 * 1024
    private static let eagerExtensions: Set<String> = [".s", ".txt", ".dat"]

    package let title: QlieTitleIdentity
    package let configurationData: Data
    package let catalog: ScriptModuleCatalog
    package let resourceIndex: [Data: LazyResource]
    package let eagerEntryCount: Int
    package let lazyResourceCount: Int

    private static func isEagerScript(_ logicalPath: String) -> Bool {
        let lower = asciiLower(logicalPath)
        return eagerExtensions.contains { lower.hasSuffix($0) }
    }

    private static func isPackFilename(_ name: String) -> Bool {
        let lower = name.lowercased()
        guard lower.hasPrefix("data"), lower.hasSuffix(".pack") else { return false }
        let digits = lower.dropFirst(4).dropLast(5)
        return !digits.isEmpty && digits.allSatisfy { $0.isASCII && $0.isNumber }
    }

    private static func collectLooseFiles(in root: SafeDirectory,
                                          prefix: String = "",
                                          depth: Int = 0) throws -> [String] {
        guard depth <= 4 else { return [] }
        var result: [String] = []
        let entries = try root.entries().sorted { $0.name < $1.name }
        for item in entries {
            if item.name.hasPrefix(".") { continue }
            let relative = prefix.isEmpty ? item.name : "\(prefix)/\(item.name)"
            switch item.kind {
            case .regular:
                if depth == 0 && isPackFilename(item.name) { continue }
                result.append(relative)
            case .directory:
                if depth == 0 && item.name.lowercased() == "system" { continue }
                let sub = try root.subdirectory(item.name)
                result.append(contentsOf: try collectLooseFiles(in: sub, prefix: relative, depth: depth + 1))
            default:
                continue
            }
        }
        return result
    }

    private static func recoverCP932FromMojibake(_ path: String) -> String? {
        guard path.unicodeScalars.contains(where: { !$0.isASCII }) else { return nil }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(0x0632))
        let cp932 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(0x0420))
        guard let bytes = path.data(using: gb18030, allowLossyConversion: false),
              let recovered = String(data: bytes, encoding: cp932),
              !recovered.isEmpty, recovered != path,
              (try? SafeDirectory.components(recovered)) != nil else {
            return nil
        }
        return recovered
    }

    static func selectWinningSource(entries: [QliePackSet.PackEntry],
                                    title: QlieTitleIdentity,
                                    simplifiedChinese: Bool) -> QliePackSet.PackEntry {
        guard let first = entries.first else {
            preconditionFailure("selectWinningSource requires non-empty entries")
        }
        if title == .title01 {
            if let base = entries.filter({ $0.packIndex < 8 }).max(by: { $0.packIndex < $1.packIndex }) {
                return base
            }
            return first
        }
        if title == .title05 && !simplifiedChinese {
            let lower = asciiLower(first.logicalPath)
            let isMainStory = lower.hasPrefix("scenario/本編/") && lower.hasSuffix(".s")
            if isMainStory,
               let japanese = entries.first(where: { $0.packIndex == 8 }),
               entries.contains(where: { $0.packIndex == 9 }) {
                return japanese
            }
        }
        var best = first
        for candidate in entries.dropFirst() where candidate.packIndex > best.packIndex {
            best = candidate
        }
        return best
    }

    package static func build(game: SafeDirectory,
                              assets: SafeDirectory,
                              simplifiedChinese: Bool = false) throws -> Self {
        guard let packs = assets.qliePacks else {
            throw ResourceError.rejected("qlie_pack_set_required")
        }
        let configurationData = try game.read(configPath, limit: maxConfigBytes)
        let startupData: Data
        do {
            startupData = try packs.read(startupPath, limit: maxEagerEntryBytes)
        } catch ResourceError.system("open_component", ENOENT) {
            throw ResourceError.rejected("player_startup_reference_required")
        }
        let title = QlieTitleIdentity.detect(
            configSHA256: configurationData.sha256Hex,
            startupSHA256: startupData.sha256Hex
        )

        var seenIndexedKeys = Set<Data>()
        var indexedNames: [String] = []
        var eagerGroups: [Data: [QliePackSet.PackEntry]] = [:]
        var eagerKeyOrder: [Data] = []
        var lazyGroups: [Data: [QliePackSet.PackEntry]] = [:]
        var lazyKeyOrder: [Data] = []

        for entry in packs.allEntries() {
            let key = try ScriptModuleCatalog.key(entry.logicalPath)
            if seenIndexedKeys.insert(key).inserted {
                indexedNames.append(entry.logicalPath)
            }
            if isEagerScript(entry.logicalPath) {
                if eagerGroups[key] == nil {
                    eagerKeyOrder.append(key)
                }
                eagerGroups[key, default: []].append(entry)
            } else {
                if lazyGroups[key] == nil {
                    lazyKeyOrder.append(key)
                }
                lazyGroups[key, default: []].append(entry)
            }
        }

        var totalEagerBytes = 0
        var eagerReferences: [ScriptModuleReference] = []
        var conflictSelections: [String] = []

        for key in eagerKeyOrder {
            guard let group = eagerGroups[key], !group.isEmpty else { continue }
            var digests = Set<String>()
            for entry in group {
                try Task.checkCancellation()
                let data: Data
                if entry.sourceFile == startupPath {
                    data = startupData
                } else {
                    data = try packs.read(entry.sourceFile, limit: maxEagerEntryBytes)
                }
                guard totalEagerBytes <= maxTotalEagerBytes - data.count else {
                    throw ResourceError.rejected("qlie_runtime_catalog_byte_limit")
                }
                totalEagerBytes += data.count
                let digest = data.sha256Hex
                digests.insert(digest)
                eagerReferences.append(ScriptModuleReference(
                    logicalPath: entry.logicalPath,
                    sourceFile: entry.sourceFile,
                    sourceSHA256: digest
                ))
            }
            if digests.count > 1 {
                let winner = selectWinningSource(
                    entries: group,
                    title: title,
                    simplifiedChinese: simplifiedChinese
                )
                conflictSelections.append(winner.sourceFile)
            }
        }

        var resourceIndex: [Data: LazyResource] = [:]
        resourceIndex.reserveCapacity(lazyKeyOrder.count)
        for key in lazyKeyOrder {
            guard let group = lazyGroups[key], !group.isEmpty else { continue }
            let winner = selectWinningSource(
                entries: group,
                title: title,
                simplifiedChinese: simplifiedChinese
            )
            resourceIndex[key] = LazyResource(
                logicalPath: winner.logicalPath,
                sourceFile: winner.sourceFile
            )
        }

        func registerLoose(logical: String, sourceFile: String) throws {
            let key = try ScriptModuleCatalog.key(logical)
            guard resourceIndex[key] == nil else { return }
            if seenIndexedKeys.insert(key).inserted {
                indexedNames.append(logical)
            }
            resourceIndex[key] = LazyResource(logicalPath: logical, sourceFile: sourceFile)
        }

        let looseFiles = (try? collectLooseFiles(in: assets)) ?? []
        for relPath in looseFiles where !isEagerScript(relPath) {
            try registerLoose(logical: relPath, sourceFile: relPath)
            if let recovered = recoverCP932FromMojibake(relPath) {
                try registerLoose(logical: recovered, sourceFile: relPath)
            }
            if relPath.lowercased().hasPrefix("movie/") {
                let base = String(relPath.dropFirst(6))
                if !base.isEmpty && !base.contains("/") {
                    try registerLoose(logical: base, sourceFile: relPath)
                    if let recoveredBase = recoverCP932FromMojibake(base) {
                        try registerLoose(logical: recoveredBase, sourceFile: relPath)
                    }
                }
            }
        }

        var catalog = try ScriptModuleCatalog(
            entries: eagerReferences,
            indexedResourceNames: indexedNames
        )
        for sourceFile in conflictSelections {
            try catalog.select(sourceFile: sourceFile)
        }

        return QlieRuntimeCatalog(
            title: title,
            configurationData: configurationData,
            catalog: catalog,
            resourceIndex: resourceIndex,
            eagerEntryCount: eagerReferences.count,
            lazyResourceCount: resourceIndex.count
        )
    }

    package func makeResourceSupplier(
        assets: SafeDirectory
    ) -> @Sendable (String) throws -> ScriptModuleReference {
        let index = resourceIndex
        let packs = assets.qliePacks
        return { logical in
            guard let packs else {
                throw ResourceError.rejected("qlie_pack_set_required")
            }
            let key = try ScriptModuleCatalog.key(logical)
            guard let entry = index[key] else {
                throw ResourceError.rejected("player_resource_not_in_pack_index: \(logical)")
            }
            let data: Data
            if packs.handlesPath(entry.sourceFile) {
                data = try packs.read(entry.sourceFile, limit: QliePackArchive.maxEntryBytes)
            } else {
                data = try assets.read(entry.sourceFile, limit: 64 * 1024 * 1024)
            }
            return ScriptModuleReference(
                logicalPath: entry.logicalPath,
                sourceFile: entry.sourceFile,
                sourceSHA256: data.sha256Hex
            )
        }
    }
}
