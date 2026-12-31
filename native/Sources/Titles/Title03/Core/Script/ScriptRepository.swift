import Foundation
import Darwin

public struct ScriptModuleReference: Codable, Sendable, Equatable {
    public let logicalPath: String
    public let sourceFile: String
    public let sourceSHA256: String
    enum CodingKeys: String, CodingKey {
        case logicalPath = "logical_path", sourceFile = "source_file", sourceSHA256 = "sha256"
    }
    public init(logicalPath: String, sourceFile: String, sourceSHA256: String) {
        self.logicalPath = logicalPath; self.sourceFile = sourceFile; self.sourceSHA256 = sourceSHA256
    }

    public func wholeFileLocation(byteLength: Int) -> ScriptLocation {
        ScriptLocation(sourceFile: sourceFile, sourceSHA256: sourceSHA256, byteOffset: 0,
                       byteLength: byteLength, rangeSHA256: sourceSHA256, lineNumber: 1)
    }
}

public struct ScriptCatalogFile: Codable, Sendable {
    public let items: [ScriptModuleReference]
    public var indexedResourceNames: [String]?
    public init(items: [ScriptModuleReference]) { self.items = items }
}

/// Explicit, digest-bound per-logical-path selections for one exact catalog.
/// This records a source choice; it does not establish original mount precedence.
public struct ScriptCatalogSelectionManifest: Codable, Sendable {
    public struct CatalogIdentity: Codable, Sendable {
        public let path: String?
        public let sha256: String
        public let entryCount: Int?
        public init(path: String? = nil, sha256: String, entryCount: Int? = nil) {
            self.path = path; self.sha256 = sha256; self.entryCount = entryCount
        }
    }

    public struct Selection: Codable, Sendable {
        public let logicalPath: String
        public let sourceFile: String
        public let sourceSHA256: String
        public init(logicalPath: String, sourceFile: String, sourceSHA256: String) {
            self.logicalPath = logicalPath; self.sourceFile = sourceFile; self.sourceSHA256 = sourceSHA256
        }
    }

    public let schemaVersion: Int
    public let status: EvidenceStatus
    public let catalog: CatalogIdentity
    public let selections: [Selection]
    public init(schemaVersion: Int = 1, status: EvidenceStatus, catalog: CatalogIdentity,
                selections: [Selection]) {
        self.schemaVersion = schemaVersion; self.status = status
        self.catalog = catalog; self.selections = selections
    }
}

public struct ScriptCatalogSelectionManifestSummary: Encodable, Sendable {
    public let status: EvidenceStatus
    public let manifestSHA256: String
    public let catalogSHA256: String
    public let selectionCount: Int
}

/// Host-supplied mapping. No PACK mount precedence is inferred from directory or filename order.
public struct ScriptModuleCatalog: Sendable {
    private static let maximumResourceReferences = 50_000
    public let entries: [ScriptModuleReference]
    private var indexedResourceKeys: Set<Data>?
    private var groups: [Data: [ScriptModuleReference]] = [:]
    private var physical: [Data: ScriptModuleReference] = [:]
    private var selections: [Data: Data] = [:]
    private var nativeResourceSearchPrefixes: [String] = []
    package var nativeResourceSearchPrefixCount: Int { nativeResourceSearchPrefixes.count }

    public init(entries: [ScriptModuleReference], indexedResourceNames: [String]? = nil) throws {
        // A materialized catalogue includes media as well as script modules.
        // ScriptRepository separately limits the number of loaded modules.
        guard (1...Self.maximumResourceReferences).contains(entries.count) else {
            throw ResourceError.rejected("module_catalog_count_limit")
        }
        self.entries = entries
        if let indexedResourceNames {
            guard (1...Self.maximumResourceReferences).contains(indexedResourceNames.count) else {
                throw ResourceError.rejected("resource_index_count_limit")
            }
            indexedResourceKeys = Set(try indexedResourceNames.map(Self.key))
        }
        for entry in entries {
            _ = try SafeDirectory.components(entry.sourceFile)
            guard entry.sourceFile.utf8.count <= 4096,
                  entry.sourceSHA256.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil
            else { throw ResourceError.rejected("invalid_module_reference") }
            let key = try Self.key(entry.logicalPath), file = Data(entry.sourceFile.utf8)
            guard physical[file] == nil else { throw ResourceError.rejected("duplicate_physical_module_reference") }
            physical[file] = entry; groups[key,default: []].append(entry)
        }
    }

    /// Explicit research-copy layout adapter. The first dataN.pack DIRECTORY is a provenance
    /// component, not a mounted archive. This does not read archives or choose patch precedence.
    public static func researchCopies(directory: SafeDirectory, inventory: Inventory) throws -> Self {
        let files = inventory.files.filter { $0.relativePath.lowercased().hasSuffix(".s") || $0.relativePath.lowercased().hasSuffix(".txt") }
        guard (1...2000).contains(files.count) else { throw ResourceError.rejected("research_copy_catalog_count") }
        var entries: [ScriptModuleReference] = [], total = 0
        let clock = ContinuousClock(), started = ContinuousClock.now
        for file in files {
            guard !Task.isCancelled, clock.now - started < .seconds(15) else { throw ResourceError.rejected("research_copy_catalog_time_or_cancel_limit") }
            let data = try directory.read(file.relativePath); total += data.count
            guard total <= 128*1024*1024 else { throw ResourceError.rejected("research_copy_catalog_byte_limit") }
            let parts = try SafeDirectory.components(file.relativePath)
            let wrapped = parts.count > 1 && parts[0].range(of: #"^data([0-9]|[12][0-9]|3[01])\.pack$"#, options: .regularExpression) != nil
            let logical = (wrapped ? Array(parts.dropFirst()) : parts).joined(separator: "/")
            entries.append(ScriptModuleReference(logicalPath: logical,sourceFile: file.relativePath,sourceSHA256: data.sha256Hex))
        }
        return try Self(entries: entries)
    }

    public static func key(_ raw: String) throws -> Data {
        let logical = raw.replacingOccurrences(of: "\\",with: "/")
        guard logical.utf8.count <= 4096 else { throw ResourceError.rejected("module_path_limit") }
        _ = try SafeDirectory.components(logical)
        // Data keys avoid Swift String's implicit canonical Unicode equivalence.
        return Data(asciiLower(logical).utf8)
    }

    public func variants(for logical: String) throws -> [ScriptModuleReference] {
        (groups[try Self.key(logical)] ?? []).sorted { Data($0.sourceFile.utf8).lexicographicallyPrecedes(Data($1.sourceFile.utf8)) }
    }

    func resourceExists(_ raw: String, currentSourceFile: String) throws -> Bool {
        let normalized = raw.replacingOccurrences(of: "\\", with: "/")
        if normalized.hasSuffix("/") {
            // A file query for a directory spelling cannot match this catalog's
            // file-only index. Validate the prefix without opening the path.
            _ = try Self.key(String(normalized.dropLast()))
            guard reference(forPhysical: currentSourceFile) != nil else {
                throw ResourceError.rejected("resource_current_module_not_in_catalog")
            }
            guard indexedResourceKeys != nil else {
                throw ResourceError.rejected("resource_existence_index_required")
            }
            return false
        }
        let logical = try resourcePath(raw,currentSourceFile: currentSourceFile)
        if !(try variants(for: logical)).isEmpty { return true }
        guard let indexedResourceKeys else { throw ResourceError.rejected("resource_existence_index_required") }
        return indexedResourceKeys.contains(try Self.key(logical))
    }

    func requireResourceCopyIfIndexed(_ logical: String) throws {
        let key = try Self.key(logical)
        if indexedResourceKeys?.contains(key) == true {
            FileHandle.standardError.write(Data("indexed_resource_key_sha256=\(key.sha256Hex)\n".utf8))
            throw ResourceError.rejected("indexed_resource_copy_required")
        }
    }

    func isIndexed(_ logical: String) throws -> Bool {
        indexedResourceKeys?.contains(try Self.key(logical)) == true
    }

    package var hasResourceIndex: Bool { indexedResourceKeys != nil }

    public func reference(forPhysical relative: String) -> ScriptModuleReference? { physical[Data(relative.utf8)] }

    package mutating func setNativeResourceSearchPrefixes(_ rawPrefixes: [String]) throws {
        guard rawPrefixes.count <= 64 else { throw ResourceError.rejected("native_resource_search_path_count") }
        var prefixes: [String] = []
        var seen = Set<Data>()
        for raw in rawPrefixes {
            guard raw.utf8.count <= 4096, !raw.contains("\0") else {
                throw ResourceError.rejected("native_resource_search_path_bounds")
            }
            let path = raw.replacingOccurrences(of: "\\", with: "/")
            let normalized = path.hasSuffix("/") ? String(path.dropLast()) : path
            guard !normalized.isEmpty, !path.hasPrefix("/") else {
                throw ResourceError.rejected("native_resource_search_path_outside_profile")
            }
            let key = try Self.key(normalized)
            guard seen.insert(key).inserted else {
                throw ResourceError.rejected("duplicate_native_resource_search_path")
            }
            prefixes.append(normalized + "/")
        }
        nativeResourceSearchPrefixes = prefixes
    }

    /// Resolve the script directory or literal path. Restored prefixes are checked
    /// against both and require a unique path in the catalog.
    public func resourcePath(_ raw: String, currentSourceFile: String) throws -> String {
        let path = raw.replacingOccurrences(of: "\\", with: "/")
        if path.split(separator: "/", omittingEmptySubsequences: false).contains("..") {
            // Normalize within the catalog before any filesystem access.
            let relative = try relativeResourcePath(raw, currentSourceFile: currentSourceFile)
            let key = try Self.key(relative)
            if indexedResourceKeys?.contains(key) == true || groups[key] != nil { return relative }
            do {
                return try Self.normalizedRelativePath(raw, startingAt: [])
            } catch ResourceError.rejected("resource_path_escapes_catalog") {
                // The validated source-relative path is the only catalog candidate.
                return relative
            }
        }
        _ = try Self.key(raw)
        guard let source = reference(forPhysical: currentSourceFile) else { throw ResourceError.rejected("resource_current_module_not_in_catalog") }
        let parts = source.logicalPath.replacingOccurrences(of: "\\",with: "/").split(separator: "/")
        if !nativeResourceSearchPrefixes.isEmpty {
            var candidates: [String] = []
            if parts.count > 1 {
                let relative = parts.dropLast().joined(separator: "/") + "/" + path
                if try Self.hasCataloguedResource(relative, groups: groups, indexedKeys: indexedResourceKeys) {
                    candidates.append(relative)
                }
            }
            for prefix in nativeResourceSearchPrefixes {
                let candidate = prefix + path
                if try Self.hasCataloguedResource(candidate, groups: groups, indexedKeys: indexedResourceKeys) {
                    candidates.append(candidate)
                }
            }
            if try Self.hasCataloguedResource(path, groups: groups, indexedKeys: indexedResourceKeys) {
                candidates.append(path)
            }
            let unique = Dictionary(candidates.map { (Data(asciiLower($0).utf8), $0) }, uniquingKeysWith: { first, _ in first })
            guard unique.count <= 1 else {
                throw ResourceError.rejected("native_resource_search_path_ambiguity")
            }
            return unique.values.first ?? raw
        }
        if parts.count > 1 {
            let relative = parts.dropLast().joined(separator: "/")+"/"+raw.replacingOccurrences(of: "\\",with: "/")
            let key = try Self.key(relative)
            if indexedResourceKeys?.contains(key) == true || groups[key] != nil { return relative }
        }
        return raw
    }

    private static func hasCataloguedResource(_ raw: String, groups: [Data: [ScriptModuleReference]],
                                               indexedKeys: Set<Data>?) throws -> Bool {
        let key = try Self.key(raw)
        return groups[key] != nil || indexedKeys?.contains(key) == true
    }

    func relativeResourcePath(_ raw: String, currentSourceFile: String) throws -> String {
        guard let source = reference(forPhysical: currentSourceFile) else {
            throw ResourceError.rejected("resource_current_module_not_in_catalog")
        }
        let base = source.logicalPath.replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/").dropLast().map(String.init)
        return try Self.normalizedRelativePath(raw, startingAt: base)
    }

    private static func normalizedRelativePath(_ raw: String, startingAt base: [String]) throws -> String {
        let path = raw.replacingOccurrences(of: "\\",with: "/")
        guard !path.hasPrefix("/"), !path.contains(":"), path.utf8.count <= 4096 else {
            throw ResourceError.rejected("invalid_relative_resource")
        }
        var parts = base
        for part in path.split(separator: "/",omittingEmptySubsequences: false) {
            if part == ".." {
                guard !parts.isEmpty else { throw ResourceError.rejected("resource_path_escapes_catalog") }
                parts.removeLast()
            } else {
                guard !part.isEmpty, part != "." else { throw ResourceError.rejected("invalid_relative_resource") }
                parts.append(String(part))
            }
        }
        let logical = parts.joined(separator: "/")
        _ = try Self.key(logical)
        return logical
    }

    public mutating func select(sourceFile: String) throws {
        guard let reference = reference(forPhysical: sourceFile) else { throw ResourceError.rejected("selected_module_not_in_catalog") }
        selections[try Self.key(reference.logicalPath)] = Data(reference.sourceFile.utf8)
    }

    /// Apply exact source selections only when both the manifest and every
    /// source reference match the catalog bytes supplied by the host.
    public mutating func applySelectionManifest(_ manifestData: Data, catalogData: Data) throws
        -> ScriptCatalogSelectionManifestSummary {
        let manifest = try JSONDecoder().decode(ScriptCatalogSelectionManifest.self, from: manifestData)
        let catalogSHA256 = catalogData.sha256Hex
        guard manifest.schemaVersion == 1,
              manifest.catalog.sha256 == catalogSHA256,
              manifest.catalog.sha256.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil,
              manifest.catalog.entryCount == nil || manifest.catalog.entryCount == entries.count,
              (1...512).contains(manifest.selections.count) else {
            throw ResourceError.rejected("invalid_catalog_selection_manifest")
        }
        var seen = Set<Data>()
        var selectedSources: [String] = []
        selectedSources.reserveCapacity(manifest.selections.count)
        for selection in manifest.selections {
            let logicalKey = try Self.key(selection.logicalPath)
            guard seen.insert(logicalKey).inserted,
                  let reference = reference(forPhysical: selection.sourceFile),
                  try Self.key(reference.logicalPath) == logicalKey,
                  reference.sourceSHA256 == selection.sourceSHA256 else {
                throw ResourceError.rejected("catalog_selection_reference_mismatch")
            }
            selectedSources.append(selection.sourceFile)
        }
        for sourceFile in selectedSources { try select(sourceFile: sourceFile) }
        return ScriptCatalogSelectionManifestSummary(status: manifest.status,
            manifestSHA256: manifestData.sha256Hex, catalogSHA256: catalogSHA256,
            selectionCount: selectedSources.count)
    }

    /// Apply the scoped Mac replay policy recorded in its manifest. This is a
    /// candidate source selection for this catalog only; it is not PACK mount
    /// precedence or an original-engine equivalence claim.
    public mutating func selectData8CandidatesForResearchReplay(expectedConflictCount: Int) throws {
        guard (0...2000).contains(expectedConflictCount) else {
            throw ResourceError.rejected("data8_replay_conflict_count_outside_profile")
        }
        var candidates: [Data: Data] = [:]
        for (key, variants) in groups {
            guard Set(variants.map(\.sourceSHA256)).count > 1 else { continue }
            let data8 = variants.filter { $0.sourceFile.lowercased().hasPrefix("data8.pack/") }
            guard data8.count == 1 else {
                throw ResourceError.rejected("data8_replay_conflict_candidate_not_unique")
            }
            candidates[key] = Data(data8[0].sourceFile.utf8)
        }
        guard candidates.count == expectedConflictCount else {
            throw ResourceError.rejected("data8_replay_conflict_count_mismatch")
        }
        selections.merge(candidates, uniquingKeysWith: { _, candidate in candidate })
    }

    public func resolve(_ logical: String) throws -> ScriptModuleReference {
        let variants = try variants(for: logical), key = try Self.key(logical)
        guard !variants.isEmpty else { throw ResourceError.rejected("module_not_in_catalog") }
        if let selected = selections[key], let found = variants.first(where: { Data($0.sourceFile.utf8) == selected }) { return found }
        guard Set(variants.map(\.sourceSHA256)).count == 1 else { throw ResourceError.rejected("ambiguous_module_variants") }
        // Byte-identical aliases only. This is deterministic provenance selection, not mount precedence.
        return variants[0]
    }
}

private struct ScriptIncludeState {
    let started = ContinuousClock.now
    let initialProviderWait: Duration
    var visits = 0
    var records = 0
    var seen = Set<Data>()
    var active = Set<Data>()
    var sources: [Data: ScriptSource] = [:]

    func checkBudget(providerWait: Duration) throws {
        guard !Task.isCancelled else { throw ResourceError.rejected("include_expansion_cancelled") }
        let waiting = max(.zero, providerWait - initialProviderWait)
        // Provider calls are independently bounded. Keep their wait separate
        // from the ten seconds available for parsing and expanding records.
        guard waiting < .seconds(180) else { throw ResourceError.rejected("include_expansion_provider_wait_limit") }
        guard started.duration(to: .now) - waiting < .seconds(10) else {
            throw ResourceError.rejected("include_expansion_time_limit")
        }
    }
}

public struct ScriptRepository: Sendable {
    public var reportsMissingLocalResources = false
    public let directory: SafeDirectory
    public private(set) var catalog: ScriptModuleCatalog
    private var cache: [Data: ScriptProgram] = [:]
    private var cacheOrder: [Data] = []
    private static let maximumLoadedSourceSnapshots = 1024
    private var loadedSourceSnapshotKeys = Set<ScriptSourceSnapshot>()
    private var loadedSourceSnapshotStorage: [ScriptSourceSnapshot] = []
    private var cachedInstructionCount = 0
    private var dataCache: [Data: Data] = [:]
    private var memoryBackedSources = Set<Data>()
    private var suppliedResources: [Data: ScriptModuleReference] = [:]
    private let supplyResource: (@Sendable (String) throws -> ScriptModuleReference)?
    private let materializePinnedResource: (@Sendable (ScriptModuleReference) throws -> Void)?
    private let loadPinnedResourceData: (@Sendable (ScriptModuleReference) throws -> Data)?
    package private(set) var resourceProviderWait: Duration = .zero
    public private(set) var snapshotBytes = 0
    public var loadedModuleCount: Int { cache.count }
    public var sourceSnapshotCount: Int { dataCache.count }
    public var loadedSourceSnapshots: [ScriptSourceSnapshot] {
        loadedSourceSnapshotStorage.sorted { left, right in
            if left.sourceFile != right.sourceFile { return left.sourceFile < right.sourceFile }
            return left.sourceSHA256 < right.sourceSHA256
        }
    }
    public private(set) var loadedSourceSnapshotsTruncated = false
    public let maximumModules: Int
    public let maximumBytes: Int
    public private(set) var pendingVariants: [ScriptModuleReference] = []

    package mutating func setNativeResourceSearchPrefixes(_ prefixes: [String]) throws {
        var updated = catalog
        try updated.setNativeResourceSearchPrefixes(prefixes)
        catalog = updated
    }

    public init(directory: SafeDirectory, catalog: ScriptModuleCatalog, maximumModules: Int = 512,
                maximumBytes: Int = 128*1024*1024,
                supplyResource: (@Sendable (String) throws -> ScriptModuleReference)? = nil) throws {
        try self.init(directory: directory, catalog: catalog, maximumModules: maximumModules,
                      maximumBytes: maximumBytes, materializePinnedResource: nil,
                      loadPinnedResourceData: nil, supplyResource: supplyResource)
    }

    package init(directory: SafeDirectory, catalog: ScriptModuleCatalog, maximumModules: Int = 512,
                 maximumBytes: Int = 128*1024*1024,
                 materializePinnedResource: (@Sendable (ScriptModuleReference) throws -> Void)?,
                 loadPinnedResourceData: (@Sendable (ScriptModuleReference) throws -> Data)? = nil,
                 supplyResource: (@Sendable (String) throws -> ScriptModuleReference)?) throws {
        guard (1...512).contains(maximumModules), (1...128*1024*1024).contains(maximumBytes)
        else { throw ResourceError.rejected("module_repository_limits") }
        self.directory = directory; self.catalog = catalog; self.maximumModules = maximumModules; self.maximumBytes = maximumBytes
        self.supplyResource = supplyResource
        self.materializePinnedResource = materializePinnedResource
        self.loadPinnedResourceData = loadPinnedResourceData
    }

    mutating func attachRoot(_ program: ScriptProgram) throws -> ScriptProgram {
        let source = program.document.source
        guard let entry = catalog.reference(forPhysical: source.relativePath), entry.sourceSHA256 == source.sha256
        else { throw ResourceError.rejected("root_program_not_pinned_in_catalog") }
        if program.document.records.contains(where: { $0.kind == .include }) { return try load(entry.logicalPath) }
        try store(program); return program
    }

    package mutating func cachePreparedModule(_ program: ScriptProgram, logical: String) throws {
        let reference = try catalog.resolve(logical)
        let source = program.document.source
        guard reference.sourceFile == source.relativePath, reference.sourceSHA256 == source.sha256 else {
            throw ResourceError.rejected("prepared_module_identity_mismatch")
        }
        try store(program)
    }

    private mutating func store(_ program: ScriptProgram) throws {
        let key = Data(program.document.source.relativePath.utf8)
        if cache[key] != nil { return }
        let instructionCount = program.document.records.count
        guard instructionCount <= 400_000
        else { throw ResourceError.rejected("module_instruction_cache_limit") }
        if dataCache[key] == nil {
            guard dataCache.count < maximumModules, program.document.source.data.count <= maximumBytes - snapshotBytes
            else { throw ResourceError.rejected("module_snapshot_budget") }
            snapshotBytes += program.document.source.data.count; dataCache[key] = program.document.source.data
        }
        // Active calls keep their program values in frames. Eviction only drops
        // reusable parsed entries and preserves the pinned source snapshots.
        while instructionCount > 400_000 - cachedInstructionCount {
            let evicted = cacheOrder.removeFirst()
            if let previous = cache.removeValue(forKey: evicted) {
                cachedInstructionCount -= previous.document.records.count
            }
        }
        cache[key] = program
        cacheOrder.append(key)
        cachedInstructionCount += instructionCount
        recordLoadedSourceSnapshots(from: program)
    }

    private mutating func recordLoadedSourceSnapshots(from program: ScriptProgram) {
        var sources: [ScriptSourceSnapshot] = []
        sources.reserveCapacity(program.sources.count)
        for source in program.sources.values {
            sources.append(ScriptSourceSnapshot(sourceFile: source.relativePath, sourceSHA256: source.sha256))
        }
        sources.sort { left, right in
            if left.sourceFile != right.sourceFile { return left.sourceFile < right.sourceFile }
            return left.sourceSHA256 < right.sourceSHA256
        }
        for source in sources where !loadedSourceSnapshotKeys.contains(source) {
            guard loadedSourceSnapshotStorage.count < Self.maximumLoadedSourceSnapshots else {
                loadedSourceSnapshotsTruncated = true
                continue
            }
            loadedSourceSnapshotKeys.insert(source)
            loadedSourceSnapshotStorage.append(source)
        }
    }

    static func vorbisLocation(_ reference: ScriptModuleReference, data: Data) throws -> ScriptLocation {
        try ScriptMovieHeader.validateVorbis(data)
        return ScriptLocation(sourceFile: reference.sourceFile, sourceSHA256: reference.sourceSHA256,
                              byteOffset: 0, byteLength: data.count, rangeSHA256: reference.sourceSHA256, lineNumber: 1)
    }

    private mutating func resolveResource(_ logical: String) throws -> ScriptModuleReference {
        pendingVariants = try catalog.variants(for: logical)
        let logicalKey = try ScriptModuleCatalog.key(logical)
        let entry: ScriptModuleReference
        if let supplied = suppliedResources[logicalKey] {
            entry = supplied
        } else if pendingVariants.isEmpty, try catalog.isIndexed(logical), let supplyResource {
            guard suppliedResources.count < 50_000 else { throw ResourceError.rejected("supplied_resource_count_limit") }
            let started = ContinuousClock.now
            do {
                defer { resourceProviderWait += started.duration(to: .now) }
                entry = try supplyResource(logical)
            }
            guard try ScriptModuleCatalog.key(entry.logicalPath) == logicalKey,
                  catalog.reference(forPhysical: entry.sourceFile).map({ $0 == entry }) ?? true else {
                throw ResourceError.rejected("supplied_resource_identity")
            }
            suppliedResources[logicalKey] = entry
        } else {
            if pendingVariants.isEmpty { try catalog.requireResourceCopyIfIndexed(logical) }
            entry = try catalog.resolve(logical)
        }
        return entry
    }

    /// Return only a resource identity supplied and byte-verified by this
    /// repository during the current run. Indexed media can be absent from the
    /// script catalog while still having a pinned provider receipt.
    package func verifiedSuppliedResourceReference(for logical: String,
                                                   sourceFile: String,
                                                   sourceSHA256: String) throws -> ScriptModuleReference? {
        let logicalKey = try ScriptModuleCatalog.key(logical)
        guard try catalog.isIndexed(logical),
              let reference = suppliedResources[logicalKey],
              try ScriptModuleCatalog.key(reference.logicalPath) == logicalKey,
              reference.sourceFile == sourceFile,
              reference.sourceSHA256 == sourceSHA256 else {
            return nil
        }
        return reference
    }

    package func verifiedSuppliedResourceReference(sourceFile: String,
                                                   sourceSHA256: String) -> ScriptModuleReference? {
        var matches: [Data: ScriptModuleReference] = [:]
        for reference in suppliedResources.values where reference.sourceFile == sourceFile &&
            reference.sourceSHA256 == sourceSHA256 {
            guard let key = try? ScriptModuleCatalog.key(reference.logicalPath),
                  (try? catalog.isIndexed(reference.logicalPath)) == true else { continue }
            matches[key] = reference
        }
        guard matches.count == 1 else { return nil }
        return matches.values.first
    }

    private mutating func materializeIfPinned(_ reference: ScriptModuleReference) throws {
        guard let materializePinnedResource,
              catalog.reference(forPhysical: reference.sourceFile) == reference else { return }
        let started = ContinuousClock.now
        defer { resourceProviderWait += started.duration(to: .now) }
        try materializePinnedResource(reference)
    }

    private func localResource<T>(_ entry: ScriptModuleReference, read: () throws -> T) throws -> T {
        do {
            return try read()
        } catch ResourceError.system(_, ENOENT) where reportsMissingLocalResources {
            throw ResourceError.missingLocalResource(relativePath: "assets/" + entry.sourceFile,
                                                     expectedSHA256: entry.sourceSHA256)
        }
    }

    private func mismatchedResource(_ entry: ScriptModuleReference, fallback: String) -> ResourceError {
        guard reportsMissingLocalResources else { return .rejected(fallback) }
        return .localResourceDigestMismatch(relativePath: "assets/" + entry.sourceFile,
                                            expectedSHA256: entry.sourceSHA256)
    }

    private func contextualizeBadFileDescriptor(_ error: Error, operation: String) -> Error {
        let underlying = error as NSError
        guard underlying.domain == NSPOSIXErrorDomain, underlying.code == EBADF else { return error }
        return ResourceError.rejected("\(operation):bad_file_descriptor")
    }

    private mutating func loadPinnedPayload(_ entry: ScriptModuleReference, logicalKey: Data) throws -> Data? {
        guard let loadPinnedResourceData,
              catalog.reference(forPhysical: entry.sourceFile) == entry || suppliedResources[logicalKey] == entry else {
            return nil
        }
        let started = ContinuousClock.now
        defer { resourceProviderWait += started.duration(to: .now) }
        do {
            return try loadPinnedResourceData(entry)
        } catch {
            throw contextualizeBadFileDescriptor(error, operation: "resource_provider_payload")
        }
    }

    public mutating func readResource(_ logical: String, byteLimit: Int = 64 * 1024 * 1024) throws -> (ScriptModuleReference, Data) {
        let entry: ScriptModuleReference
        do {
            entry = try resolveResource(logical)
        } catch {
            throw contextualizeBadFileDescriptor(error, operation: "resource_resolve")
        }
        let logicalKey = try ScriptModuleCatalog.key(logical)
        let key = Data(entry.sourceFile.utf8)
        if let data = dataCache[key] {
            guard data.count <= byteLimit else { throw ResourceError.rejected("resource_read_byte_limit") }
            return (entry, data)
        }
        let foldedPath = asciiLower(entry.sourceFile)
        let resourceLimit: Int
        if foldedPath.hasSuffix(".b") {
            resourceLimit = 32 * 1024 * 1024
        } else if foldedPath.hasSuffix(".ogv") {
            resourceLimit = ScriptMovieHeader.standaloneVideoByteLimit
        } else {
            resourceLimit = 16 * 1024 * 1024
        }
        do {
            try materializeIfPinned(entry)
        } catch {
            throw contextualizeBadFileDescriptor(error, operation: "resource_materialize")
        }
        let data: Data
        var loadedFromPinnedPayload = false
        do {
            data = try localResource(entry) {
                try directory.read(entry.sourceFile, limit: min(byteLimit, resourceLimit))
            }
        } catch ResourceError.missingLocalResource(let path, let digest) {
            guard let payload = try loadPinnedPayload(entry, logicalKey: logicalKey) else {
                throw ResourceError.missingLocalResource(relativePath: path, expectedSHA256: digest)
            }
            data = payload
            loadedFromPinnedPayload = true
        } catch ResourceError.system("open_component", ENOENT) {
            // Match movieLocation: when a catalog-bound source is supplied by
            // the pinned provider, an absent local materialization is a
            // provider fallback, not a terminal filesystem error.
            guard let payload = try loadPinnedPayload(entry, logicalKey: logicalKey) else {
                throw ResourceError.system("open_component", ENOENT)
            }
            data = payload
            loadedFromPinnedPayload = true
        } catch {
            throw contextualizeBadFileDescriptor(error, operation: "resource_local_read")
        }
        guard data.count <= min(byteLimit, resourceLimit) else {
            throw ResourceError.rejected("resource_read_byte_limit")
        }
        guard data.sha256Hex == entry.sourceSHA256 else {
            throw mismatchedResource(entry, fallback: "module_source_identity")
        }
        if loadedFromPinnedPayload { memoryBackedSources.insert(key) }
        if pendingVariants.isEmpty { suppliedResources[logicalKey] = entry }
        let media = [".png", ".jpg", ".jpeg", ".ogg", ".ogv", ".wav", ".b"].contains {
            foldedPath.hasSuffix($0)
        }
        if media { return (entry,data) }
        guard dataCache.count < maximumModules else { throw ResourceError.rejected("module_snapshot_budget") }
        guard data.count <= maximumBytes - snapshotBytes else { throw ResourceError.rejected("module_snapshot_budget") }
        snapshotBytes += data.count; dataCache[key] = data
        return (entry,data)
    }

    mutating func movieLocation(_ logical: String) throws -> (location: ScriptLocation, size: (Int32, Int32)) {
        let reference = try resolveResource(logical)
        let logicalKey = try ScriptModuleCatalog.key(logical)
        try materializeIfPinned(reference)
        let headerLimit = 1024 * 1024
        let input: (header: Data, length: Int)
        do {
            input = try localResource(reference) {
                try directory.withFile(reference.sourceFile) { fd, size in
                    guard try SafeDirectory.movieSHA256(fd: fd, size: size) == reference.sourceSHA256 else {
                        throw mismatchedResource(reference, fallback: "movie_source_identity")
                    }
                    let header = try SafeDirectory.read(fd: fd, offset: 0, count: Int(min(size, Int64(headerLimit))))
                    return (header, Int(size))
                }
            }
        } catch let error as ResourceError {
            switch error {
            case .missingLocalResource, .system("open_component", ENOENT):
                guard let payload = try loadPinnedPayload(reference, logicalKey: logicalKey) else { throw error }
                guard (1...ScriptMovieHeader.standaloneVideoByteLimit).contains(payload.count) else {
                    throw ResourceError.rejected("movie_size_limit")
                }
                guard payload.sha256Hex == reference.sourceSHA256 else {
                    throw mismatchedResource(reference, fallback: "movie_source_identity")
                }
                input = (payload.prefix(headerLimit), payload.count)
            default:
                throw error
            }
        }
        let (width, height) = try ScriptMovieHeader.theoraDimensions(input.header)
        guard (1...8192).contains(width), (1...8192).contains(height) else {
            throw ResourceError.rejected("theora_movie_dimensions")
        }
        if pendingVariants.isEmpty { suppliedResources[logicalKey] = reference }
        return (reference.wholeFileLocation(byteLength: input.length), (Int32(width), Int32(height)))
    }

    public mutating func load(_ logical: String) throws -> ScriptProgram {
        pendingVariants = try catalog.variants(for: logical)
        let entry = try catalog.resolve(logical), key = Data(entry.sourceFile.utf8)
        if let snapshot = cache[key] {
            cacheOrder.removeAll { $0 == key }
            cacheOrder.append(key)
            return snapshot
        }
        let (_, data) = try ScriptModuleWorkTrace.measure("script_module_read", source: entry.sourceSHA256) {
            try readResource(logical)
        }
        let document = try ScriptModuleWorkTrace.measure("script_module_parse", source: entry.sourceSHA256) {
            try ScriptDocument(data: data, relativePath: entry.sourceFile)
        }
        let program: ScriptProgram
        if document.records.contains(where: { $0.kind == .include }) {
            var state = ScriptIncludeState(initialProviderWait: resourceProviderWait)
            let records = try ScriptModuleWorkTrace.measure("script_module_expand", source: entry.sourceSHA256) {
                try expand(entry, document: document, state: &state, depth: 0)
            }
            program = try ScriptModuleWorkTrace.measure("script_module_index", source: entry.sourceSHA256) {
                try ScriptProgram(ScriptDocument(expandedSource: document.source, records: records),
                    sources: state.sources, includesExpanded: true)
            }
        } else {
            program = try ScriptModuleWorkTrace.measure("script_module_index", source: entry.sourceSHA256) {
                try ScriptProgram(document)
            }
        }
        guard data.sha256Hex == entry.sourceSHA256 else { throw ResourceError.rejected("module_source_changed_during_load") }
        // Preserve the disk re-read race check. Only an exact source previously
        // supplied as a digest-checked pinned payload has no local file to re-open.
        if !memoryBackedSources.contains(key) {
            guard try directory.read(entry.sourceFile).sha256Hex == entry.sourceSHA256 else {
                throw ResourceError.rejected("module_source_changed_during_load")
            }
        }
        try store(program); pendingVariants = []; return program
    }

    private mutating func expand(_ entry: ScriptModuleReference, document preparedDocument: ScriptDocument? = nil,
                                 state: inout ScriptIncludeState, depth: Int) throws -> [ScriptRecord] {
        guard depth < 16, state.visits < 100 else { throw ResourceError.rejected("include_depth_or_file_limit") }
        try state.checkBudget(providerWait: resourceProviderWait)
        let key = try ScriptModuleCatalog.key(entry.logicalPath)
        guard !state.active.contains(key) else { throw ResourceError.rejected("include_cycle_outside_profile") }
        state.visits += 1; state.seen.insert(key); state.active.insert(key)
        defer { state.active.remove(key) }
        let document: ScriptDocument
        if let preparedDocument {
            document = preparedDocument
        } else {
            let (_,data) = try readResource(entry.logicalPath)
            document = try ScriptDocument(data: data,relativePath: entry.sourceFile)
        }
        state.sources[Data(entry.sourceFile.utf8)] = document.source
        var output: [ScriptRecord] = []
        for record in document.records {
            try state.checkBudget(providerWait: resourceProviderWait)
            state.records += 1
            guard state.records <= 200_000 else { throw ResourceError.rejected("include_expanded_record_limit") }
            output.append(record)
            guard record.kind == .include else { continue }
            var path = (record.identifier ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            let once = path.hasPrefix("!")
            if once { path.removeFirst() }
            guard !path.isEmpty, !path.contains("//"), !path.contains("\"") else { throw ResourceError.rejected("include_path_shape_outside_profile") }
            let logical = try catalog.resourcePath(path,currentSourceFile: entry.sourceFile)
            pendingVariants = try catalog.variants(for: logical)
            let child = try catalog.resolve(logical), childKey = try ScriptModuleCatalog.key(child.logicalPath)
            guard childKey != key else { throw ResourceError.rejected("direct_self_include") }
            if once, state.seen.contains(childKey) { continue }
            output += try expand(child,state: &state,depth: depth+1)
        }
        return output
    }
}

// Opt-in timing of cache misses. Parsing, expansion and source revalidation
// remain in their original order.
private enum ScriptModuleWorkTrace {
    static let enabled = ProcessInfo.processInfo.environment["MANGEKYOU_MODULE_WORK_TRACE"] == "1"

    static func measure<T>(_ stage: String, source: String, _ action: () throws -> T) rethrows -> T {
        guard enabled else { return try action() }
        let start = DispatchTime.now().uptimeNanoseconds
        var succeeded = false
        defer {
            let end = DispatchTime.now().uptimeNanoseconds
            let row: [String: Any] = ["stage": stage, "sourceSHA256": source,
                "startNs": start, "endNs": end, "succeeded": succeeded]
            if let data = try? JSONSerialization.data(withJSONObject: row, options: [.sortedKeys]) {
                FileHandle.standardError.write(Data("story_work_trace=".utf8) + data + Data([10]))
            }
        }
        let result = try action()
        succeeded = true
        return result
    }
}
