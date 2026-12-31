import Foundation

package enum QlieTitleIdentity: String, Sendable {
    case title01
    case title02
    case title05
    case generic

    package static let title01ConfigSHA256 = "7b4c68ccc67cbb52f93f45c0bffa7b6f10d3642a9e5977ce785c14b97c3919ad"
    package static let title01StartupSHA256 = "754a343bd5dd17442d38ad8d5ad358af026eceb87d0d8205e825834edfa55c7c"
    package static let title02ConfigSHA256 = "5f1ba4cb1642dd21fb25b67bb42518318a0110d40b17284a100d035e124bc3f3"
    package static let title02StartupSHA256 = "7b718e29b2000a658fb66c93b7d48ad366e3625ba01a0ad9c6f34af54b94137e"
    package static let title05ConfigSHA256 = "8600dcf2ace873d943153354f127d97d7c3a219e8d5a5bc581ad6324a5dfb203"
    package static let title05StartupSHA256 = "793c5f20ea7b732168e3211642853e19c4a4be969f2aab84f660616f3c7294d1"

    package static func detect(configSHA256: String, startupSHA256: String) -> Self {
        if configSHA256 == title01ConfigSHA256 && startupSHA256 == title01StartupSHA256 {
            return .title01
        }
        if configSHA256 == title02ConfigSHA256 && startupSHA256 == title02StartupSHA256 {
            return .title02
        }
        if configSHA256 == title05ConfigSHA256 && startupSHA256 == title05StartupSHA256 {
            return .title05
        }
        return .generic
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

    static func selectWinningSource(entries: [QliePackSet.PackEntry],
                                    title: QlieTitleIdentity,
                                    simplifiedChinese: Bool) -> QliePackSet.PackEntry {
        guard let first = entries.first else {
            preconditionFailure("selectWinningSource requires non-empty entries")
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

        var catalog = try ScriptModuleCatalog(
            entries: eagerReferences,
            indexedResourceNames: indexedNames
        )
        for sourceFile in conflictSelections {
            try catalog.select(sourceFile: sourceFile)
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
            let data = try packs.read(entry.sourceFile, limit: QliePackArchive.maxEntryBytes)
            return ScriptModuleReference(
                logicalPath: entry.logicalPath,
                sourceFile: entry.sourceFile,
                sourceSHA256: data.sha256Hex
            )
        }
    }
}
