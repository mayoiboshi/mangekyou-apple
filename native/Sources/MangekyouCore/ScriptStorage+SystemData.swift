import Foundation

package struct FileLogPatternSnapshot: Encodable, Sendable {
    let status: EvidenceStatus = .inferred
    let registeredPaths: Int
    let scannedEntries: Int
    let matchingEntries: Int
    let matchingPatterns: Int
    let truncated: Bool
}

extension ScriptStorage {
    var registeredFileLogPaths: [String] {
        legacyFileLogPathSlots?.filter { !$0.isEmpty } ?? fileLogPaths
    }

    var legacyFileLogRegistration: SaveLegacyEngineState.FileLogRegistration? {
        guard let slots = legacyFileLogPathSlots, let locked = fileLogLocked else { return nil }
        return .init(locked: locked, slots: slots)
    }

    mutating func resetFileLogRegistration(legacySlots: Bool) {
        fileLogPaths.removeAll()
        if legacySlots || legacyFileLogPathSlots != nil {
            legacyFileLogPathSlots = Array(repeating: "", count: SaveLegacyEngineState.FileLogRegistration.slotCount)
        }
        fileLogLocked = false
    }

    mutating func addFileLogPath(_ path: String) throws {
        let normalized = asciiLower(path)
        if let slots = legacyFileLogPathSlots {
            // 0x54e387 finds the first vacant slot, including when the path
            // occurs elsewhere. 0x54e3d4 copies into ShortString[63].
            guard !normalized.isEmpty, let index = slots.firstIndex(of: "") else { return }
            let limit = SaveLegacyEngineState.FileLogRegistration.slotSize - 1
            let bytes = try encodeScriptCP932(normalized).prefix(limit)
            guard let stored = String(data: bytes, encoding: scriptCP932Encoding),
                  try encodeScriptCP932(stored) == bytes else {
                throw ResourceError.rejected("legacy_file_log_path_byte_boundary")
            }
            legacyFileLogPathSlots?[index] = stored
            return
        }
        let key = Data(normalized.utf8)
        guard !fileLogPaths.contains(where: { Data($0.utf8) == key }) else { return }
        guard fileLogPaths.count < 512 else { throw ResourceError.rejected("file_log_path_limit") }
        fileLogPaths.append(normalized)
    }

    mutating func removeFileLogPath(_ path: String) {
        if let slots = legacyFileLogPathSlots {
            // 0x54e419 compares the operand and clears every matching slot.
            let key = Data(path.utf8)
            for index in slots.indices where Data(slots[index].utf8) == key {
                legacyFileLogPathSlots?[index] = ""
            }
            return
        }
        let key = Data(asciiLower(path).utf8)
        if let index = fileLogPaths.firstIndex(where: { Data($0.utf8) == key }) {
            fileLogPaths.remove(at: index)
        }
    }

    /// Research model of the path callback; the complete set of
    /// path-resolver callers and the original resolved spelling are unverified.
    enum ImageFileLogOutcome: String {
        case matched, filtered, noPaths, locked, noMatch
    }

    func fileLogPatternSnapshot() -> FileLogPatternSnapshot {
        let needles = registeredFileLogPaths.map { Array($0.utf16) }
        var matchedPatterns = Set<Int>(), matchedEntries = 0, scanned = 0, comparisons = 0
        var truncated = false
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        for key in fileLogValues.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            guard let name = String(data: key, encoding: .utf8) else { truncated = true; break }
            let haystack = Array(("\\\\" + name).utf16)
            var entryMatched = false
            for (index, needle) in needles.enumerated() {
                comparisons += 1
                if comparisons > 100_000 || ContinuousClock.now >= deadline { truncated = true; break }
                guard !needle.isEmpty, needle.count <= haystack.count else { continue }
                if (0...(haystack.count - needle.count)).contains(where: { offset in
                    haystack[offset..<(offset + needle.count)].elementsEqual(needle)
                }) {
                    entryMatched = true
                    matchedPatterns.insert(index)
                }
            }
            if truncated { break }
            scanned += 1
            if entryMatched { matchedEntries += 1 }
        }
        return FileLogPatternSnapshot(registeredPaths: needles.count, scannedEntries: scanned,
            matchingEntries: matchedEntries, matchingPatterns: matchedPatterns.count, truncated: truncated)
    }

    @discardableResult mutating func recordImageFileLogCandidate(_ logicalPath: String) throws -> ImageFileLogOutcome {
        let name = asciiLower(logicalPath.replacingOccurrences(of: "/", with: "\\"))
        guard !name.isEmpty, !name.hasPrefix("$$$") else { return .filtered }
        let paths = registeredFileLogPaths
        guard !paths.isEmpty else { return .noPaths }
        guard let locked = fileLogLocked else { throw ResourceError.rejected("file_log_lock_unknown") }
        guard !locked else { return .locked }
        // 0x5b1784 contains two UTF-16 backslashes before the path.
        let haystack = Array(("\\\\" + name).utf16)
        let matches = paths.contains { path in
            let needle = Array(path.utf16)
            guard !needle.isEmpty, needle.count <= haystack.count else { return false }
            return (0...(haystack.count - needle.count)).contains { offset in
                haystack[offset..<(offset + needle.count)].elementsEqual(needle)
            }
        }
        guard matches else { return .noMatch }
        let key = Data(name.utf8)
        guard key.count <= 8192, name.utf16.count <= 4096,
              fileLogValues.count < 20_000 || fileLogValues[key] != nil else {
            throw ResourceError.rejected("file_log_write_outside_profile")
        }
        let previous = max(fileLogValues[key] ?? -1, 0)
        let incremented = previous &+ 1
        fileLogValues[key] = incremented > 0x0fffffff ? 0x0fffffff : incremented
        return .matched
    }

    struct TimerObject: Sendable {
        var callback: (program: ScriptProgram, index: Int, label: String)?
        var enabled = false
        var elapsed: Int32 = 0
        var argument = ""
        var interval: Int32 = 0

        var hasSupportedActiveSaveState: Bool {
            guard enabled, interval > 0, elapsed >= 0, elapsed < interval,
                  argument.utf8.count <= 8192, let callback,
                  callback.label.hasPrefix("@@"), callback.program.document.records.indices.contains(callback.index),
                  callback.program.ancestors[callback.index].isEmpty else { return false }
            return (try? callback.program.label(callback.label)) == callback.index
        }
    }

    func serializedMemoryCheckpointIndex(named name: String) -> Int? {
        guard !serializedMemoryCheckpoints.isEmpty else { return nil }
        let key = Array(asciiLower(name).utf16)
        // 0x414b08 folds ASCII letters and compares other UTF-16 code units exactly.
        return serializedMemoryCheckpoints.firstIndex { entry in
            guard entry.nameUTF16.count == key.count * 2 else { return false }
            return entry.nameUTF16.withUnsafeBytes { bytes in
                key.enumerated().allSatisfy { index, expected in
                    let unit = UInt16(littleEndian: bytes.loadUnaligned(fromByteOffset: index * 2, as: UInt16.self))
                    return ((65...90).contains(unit) ? unit + 32 : unit) == expected
                }
            }
        }
    }

    mutating func forgetSessionSaveSlot(_ key: Data) {
        sessionSaveNames.remove(key)
        sessionSaveMetadata.removeValue(forKey: key)
        sessionSaveThumbnails.removeValue(forKey: key)
    }

    mutating func recordSessionSaveSlot(name: String, bytes: Data, legacyHeaderTemplate: Data? = nil) throws {
        guard try SafeDirectory.components(name).count == 1 else {
            throw ResourceError.rejected("saved_session_slot_invalid")
        }
        let metadata: [String]
        let savedLocalTime: DateComponents?
        let thumbnail: SaveEnvelope.SlotSections.Section
        if let legacyHeaderTemplate, legacyHeaderTemplate.count == 32 {
            let slot = try SaveLegacySlot(data: bytes, headerTemplate: legacyHeaderTemplate)
            guard slot.summary.version == 5 else {
                throw ResourceError.rejected("saved_session_legacy_slot_version")
            }
            metadata = slot.metadata + [""]
            savedLocalTime = slot.summary.savedLocalTime
            thumbnail = slot.summary.thumbnail
        } else {
            let envelope = try SaveEnvelope(bytes)
            guard let slot = envelope.slot else {
                throw ResourceError.rejected("saved_session_slot_invalid")
            }
            metadata = try SaveEnvelope.readSlotMetadata(bytes)
            savedLocalTime = slot.savedLocalTime
            thumbnail = slot.thumbnail
        }
        let key = Data(asciiLower(name).utf8)
        sessionSaveNames.insert(key)
        sessionSaveMetadata[key] = (metadata, savedLocalTime)
        guard thumbnail.length > 0, thumbnail.offset >= 0, thumbnail.offset <= bytes.count,
              thumbnail.length <= bytes.count - thumbnail.offset else {
            sessionSaveThumbnails.removeValue(forKey: key)
            return
        }
        let payload = Data(bytes[thumbnail.offset..<(thumbnail.offset + thumbnail.length)])
        guard InventoryScanner.signature(payload) == "JPEG" else {
            sessionSaveThumbnails.removeValue(forKey: key)
            return
        }
        sessionSaveThumbnails[key] = ScriptLocation(sourceFile: "save-slot/" + name,
            sourceSHA256: bytes.sha256Hex, byteOffset: thumbnail.offset, byteLength: thumbnail.length,
            rangeSHA256: payload.sha256Hex, lineNumber: 1)
    }

    func containsSessionSave(_ name: String) throws -> Bool {
        guard name.utf8.count <= 255,
              name.range(of: #"^[A-Za-z0-9_][A-Za-z0-9_.-]*$"#, options: .regularExpression) != nil,
              !name.contains("..") else {
            throw ResourceError.rejected("save_name_outside_profile")
        }
        return sessionSaveNames.contains(Data(asciiLower(name).utf8))
    }

    mutating func copyConfigurationValues(from source: Self) {
        configMessageOverrides = source.configMessageOverrides
        configMessageAlphaNeedsRendering = source.configMessageAlphaNeedsRendering
        configDisplayOverrides = source.configDisplayOverrides
        configDisplayNeedsHostUpdate = source.configDisplayNeedsHostUpdate
        configDisplayRefreshRequested = source.configDisplayRefreshRequested
        configDisplayRevision = source.configDisplayRevision
        configDisplayHostApplied = source.configDisplayHostApplied
        configDisplayHostAppliedKeys = source.configDisplayHostAppliedKeys
        actorVolumeOverrides = source.actorVolumeOverrides
        actorMuteOverrides = source.actorMuteOverrides
        researchExpectedActorAliasSHA256 = source.researchExpectedActorAliasSHA256
        configVoiceValues = source.configVoiceValues
        configVoiceModes = source.configVoiceModes
        fontOverrides = source.fontOverrides
    }

    mutating func stageSavedInactiveTimers(_ arrays: SaveVariableArrays) throws -> Int {
        var staged = self
        var count = 0
        for record in arrays.records {
            guard asciiLower(record.textFields[1]) == "timer",
                  case .objectText(let elements) = record.values, elements.count == 1,
                  elements.allSatisfy({ element in
                      element.reference.isEmpty && element.timerPayload?.isInactiveWithoutCallback == true
                  }) else { continue }
            let name = record.textFields[0]
            guard try staged.declare(name, category: "gvar", type: "timer", count: elements.count),
                  let binding = staged.global[Data(asciiLower(name).utf8)],
                  binding.elements.count == elements.count else {
                throw ResourceError.rejected("save_global_timer_binding_identity")
            }
            for (element, value) in zip(elements, binding.elements) {
                guard case .object(let handle) = value, let timer = element.timerPayload,
                      staged.timers[handle] != nil else {
                    throw ResourceError.rejected("save_global_timer_binding_identity")
                }
                staged.timers[handle]?.interval = timer.interval
                staged.savedObjectBaseWords[handle] = timer.baseRecordWord
            }
            count += 1
        }
        self = staged
        return count
    }

    mutating func stageSavedEnabledCallbackTimers(_ arrays: SaveVariableArrays, state: Data,
                                                  program: ScriptProgram?) throws -> Int {
        var staged = self
        var count = 0
        for record in arrays.records {
            guard asciiLower(record.textFields[1]) == "timer",
                  case .objectText(let elements) = record.values, elements.count == 1,
                  let element = elements.first, element.reference.isEmpty,
                  let timer = element.timerPayload, timer.enabledByte != 0 else { continue }
            guard timer.isSupportedEnabledCallbackTimer, let program,
                  timer.callbackStrings.count == 2 else {
                throw ResourceError.rejected("saved_active_timer_outside_profile")
            }
            let callback = try timer.callbackStrings[0].utf16Text(in: state)
            let argument = try timer.callbackStrings[1].utf16Text(in: state)
            guard callback.utf8.count <= 8192, argument.utf8.count <= 8192,
                  callback.hasPrefix("@@"), let destination = try? program.label(callback),
                  program.ancestors[destination].isEmpty else {
                throw ResourceError.rejected("saved_active_timer_callback_unresolved")
            }
            let name = record.textFields[0]
            guard try staged.declare(name, category: "gvar", type: "timer", count: 1),
                  let binding = staged.global[Data(asciiLower(name).utf8)], binding.elements.count == 1,
                  case .object(let handle) = binding.first, staged.timers[handle] != nil else {
                throw ResourceError.rejected("save_global_timer_binding_identity")
            }
            staged.timers[handle] = .init(callback: (program, destination, callback), enabled: true,
                elapsed: timer.elapsed, argument: argument, interval: timer.interval)
            staged.savedObjectBaseWords[handle] = timer.baseRecordWord
            count += 1
        }
        self = staged
        return count
    }
}
