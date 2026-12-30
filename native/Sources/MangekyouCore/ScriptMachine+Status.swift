import Foundation

extension ScriptMachine {
    package mutating func beginCallDepthProbe() {
        callDepthProbeMinimum = storage.frames.count
    }

    package mutating func takeStreamChannelTransitions() -> ([StreamChannelTransition], Int) {
        let result = (streamChannelTransitions, streamChannelTransitionsOmitted)
        streamChannelTransitions.removeAll(keepingCapacity: true)
        streamChannelTransitionsOmitted = 0
        return result
    }

    public var playbackStatus: (phase: ScriptMachinePhase, steps: Int, stopReason: String?, currentLocation: ScriptLocation?, callDepth: Int, callDepthMinimum: Int) {
        let records = program.document.records
        return (phase, executedSteps, stopReason, pc < records.count ? records[pc].location : nil,
                storage.frames.count, callDepthProbeMinimum ?? storage.frames.count)
    }

    package var labelHistoryProbe: LabelHistoryProbe {
        var contexts: [(Int, ScriptProgram, Int)] = [(storage.frames.count - 1, program, pc)]
        if storage.frames.count > 1 {
            for index in stride(from: storage.frames.count - 1, through: 1, by: -1) {
                let child = storage.frames[index]
                if let caller = child.returnProgram, let next = child.returnIndex, next > 0 {
                    contexts.append((index - 1, caller, next - 1))
                }
            }
        }
        let frames: [LabelHistoryProbe.Frame] = contexts.compactMap { depth, script, position in
            let records = script.document.records
            guard records.indices.contains(position) else { return nil }
            let location = records[position].location
            let anchor = script.labelProgressAnchors[position]
            let anchorLocation = anchor.map { records[$0].location }
            let label = anchor.flatMap { records[$0].identifier }
            let eligible = label.map { !$0.isEmpty && !$0.hasPrefix("!") } ?? false
            let readerEligible = label.map { !$0.isEmpty } ?? false
            let unique = label.flatMap { try? script.label("@@" + $0) } == anchor && anchor != nil
            let reference = anchorLocation.flatMap { repository?.catalog.reference(forPhysical: $0.sourceFile) }
            let path = reference.flatMap { ref -> String? in
                guard let anchorLocation, ref.sourceSHA256 == anchorLocation.sourceSHA256,
                      let resolved = try? repository?.catalog.resolve(ref.logicalPath),
                      resolved.sourceFile == anchorLocation.sourceFile, resolved.sourceSHA256 == anchorLocation.sourceSHA256 else { return nil }
                return ref.logicalPath
            }
            var withMarker: Bool?, withoutMarker: Bool?
            var candidateStatus: Int32?
            var storedLine: Int32?
            var storedLineWithoutMarker: Int32?
            var keyWithMarkerSHA256: String?
            var keyWithoutMarkerSHA256: String?
            let relative = anchor.flatMap { script.candidateLabelRelativeLine(anchor: $0, position: position) }
            if readerEligible, let label, let path {
                let base = asciiLower(path.replacingOccurrences(of: "/", with: "\\"))
                let markedKey = Data(asciiLower(base + "@@" + label).utf8)
                let plainKey = Data(asciiLower(base + label).utf8)
                let value = storage.lineLogValues[markedKey]
                let plainValue = storage.lineLogValues[plainKey]
                storedLine = value
                storedLineWithoutMarker = plainValue
                withMarker = value != nil
                withoutMarker = plainValue != nil
                if researchLabelLogLineageEnabled {
                    keyWithMarkerSHA256 = markedKey.sha256Hex
                    keyWithoutMarkerSHA256 = plainKey.sha256Hex
                }
                if let relative, relative >= 0, let line = Int32(exactly: relative) {
                    candidateStatus = (value ?? -1) > line ? 1 : 0
                }
            }
            return LabelHistoryProbe.Frame(depth: depth,
                programSource: script.document.source.location(0..<0, line: 1), position: location,
                nearestLabel: anchor.map { records[$0].location }, eligibleLabel: eligible,
                readerEligibleLabel: readerEligible, uniqueLabel: unique,
                logicalPathAvailable: path != nil, keyMatchWithMarker: withMarker,
                keyMatchWithoutMarker: withoutMarker, candidateReadStatus: candidateStatus,
                candidateStoredLine: storedLine, candidateStoredLineWithoutMarker: storedLineWithoutMarker,
                keyWithMarkerSHA256: keyWithMarkerSHA256, keyWithoutMarkerSHA256: keyWithoutMarkerSHA256,
                relativeLine: relative)
        }
        return LabelHistoryProbe(frames: frames)
    }

    package var labelHistoryStorageShape: [String: Int] {
        ["storedKeys": storage.lineLogValues.count,
         "storedKeysWithDoubleAt": storage.lineLogValues.keys.reduce(0) { count, key in
             count + (key.range(of: Data("@@".utf8)) == nil ? 0 : 1)
         },
         "importedHistory": storage.importedLabelHistory ? 1 : 0,
         "automaticProgressCandidateEnabled": allowLabelProgressCandidate ? 1 : 0]
    }

    public var summary: ScriptMachineSummary {
        let records = program.document.records
        var result = ScriptMachineSummary(status: phase == .stopped ? .unsupported : .inferred,phase: phase,
            steps: executedSteps,currentLocation: pc < records.count ? records[pc].location : nil,
            stopReason: stopReason,saveWriteIssue: lastSaveWriteIssue,
            unboundScalarNameSHA256: unboundScalarNameSHA256,
            unboundScalarLookupKind: unboundScalarLookupKind,
            unboundScalarLookupIndex: unboundScalarLookupIndex,
            displayConfigurationHostStatus: storage.configDisplayNeedsHostUpdate ? .unsupported :
                (storage.configDisplayHostApplied ? .verified : .notTested),
            displayRefreshRequested: storage.configDisplayRefreshRequested,
            callDepth: storage.frames.count,
            variableCounts: ["system":storage.system.count,"global":storage.global.count,
                "all_local_frames":storage.frames.reduce(0) { $0+$1.locals.count }],
            moduleSnapshotCount: repository?.loadedModuleCount ?? 0,moduleSnapshotBytes: repository?.snapshotBytes ?? 0,
            sourceSnapshotCount: repository?.sourceSnapshotCount ?? 0,tableObjectCount: storage.tables.count,
            tableEntryCount: storage.tables.values.reduce(0) { $0+$1.count },
            tableSnapshots: storage.tables.keys.sorted().compactMap { storage.tables[$0]?.summary },
            listObjectCount: storage.lists.count,listLineCount: storage.lists.values.reduce(0) { $0+($1.summary?.lineCount ?? 0) },
            listSnapshots: storage.lists.keys.sorted().compactMap { storage.lists[$0]?.summary },trace: traces,
            sourceVisits: captureSourceVisits ? sourceVisits.values.sorted { $0.firstStep < $1.firstStep } : nil,
            sourceVisitsTruncated: captureSourceVisits ? sourceVisitsTruncated : nil,
            loadedSourceFiles: captureSourceVisits ? repository?.loadedSourceSnapshots : nil,
            loadedSourceFilesTruncated: captureSourceVisits ? repository?.loadedSourceSnapshotsTruncated : nil,
            sourceCoverage: coverageSourceFile.map { name in
                ScriptSourceCoverage(sourceFile: name,
                    entries: sourceCoverage.values.sorted { $0.firstStep < $1.firstStep },
                    truncated: sourceCoverageTruncated)
            })
        if researchLabelLogLineageEnabled {
            result.researchLabelLogLineageDiagnostics = ResearchLineLogLineageDiagnostics(
                eventLimit: Self.researchLineLogLineageEventLimit,
                events: researchLabelLogLineageEvents, eventsOmitted: researchLabelLogLineageEventsOmitted)
        }
        return result
    }

    package var displayConfigurationHostRequest: DisplayConfigurationHostRequest? {
        guard storage.configDisplayNeedsHostUpdate || storage.configDisplayRefreshRequested else { return nil }
        return DisplayConfigurationHostRequest(revision: storage.configDisplayRevision,
            fullScreen: storage.configDisplayOverrides["FullScreen"],
            interlace: storage.configDisplayOverrides["Interlace"],
            refreshRequested: storage.configDisplayRefreshRequested)
    }

    package mutating func acknowledgeMacDisplayConfigurationHost(revision: UInt64,
        appliedFullScreenValue: Int32?, refreshed: Bool) throws {
        guard let request = displayConfigurationHostRequest, request.revision == revision else {
            throw ResourceError.rejected("display_configuration_host_ack_stale")
        }
        if let appliedFullScreenValue {
            guard (0...1).contains(appliedFullScreenValue),
                  request.fullScreen == appliedFullScreenValue else {
                throw ResourceError.rejected("display_configuration_fullscreen_ack_mismatch")
            }
            storage.configDisplayHostAppliedKeys.insert("FullScreen")
        }
        if request.refreshRequested {
            guard refreshed else { throw ResourceError.rejected("display_configuration_refresh_unconfirmed") }
            storage.configDisplayRefreshRequested = false
        }
        updateDisplayHostStatus()
    }

    // Only the rendering pass can apply the quality setting. Full-screen
    // switches and refreshes still require the window's own acknowledgement.
    package mutating func takeFirstRenderQuality() -> Bool {
        guard usesFirstTitleWindow else { return false }
        let key = "Interlace"
        guard let value = storage.configDisplayOverrides[key] else {
            return (try? storage.configuration?.value(for: key)) == "1"
        }
        if storage.configDisplayNeedsHostUpdate {
            storage.configDisplayHostAppliedKeys.insert(key)
            updateDisplayHostStatus()
        }
        return value != 0
    }

    private mutating func updateDisplayHostStatus() {
        let pendingKeys = storage.configDisplayOverrides.keys.contains {
            !storage.configDisplayHostAppliedKeys.contains($0)
        }
        storage.configDisplayNeedsHostUpdate = pendingKeys || storage.configDisplayRefreshRequested
        if !storage.configDisplayNeedsHostUpdate { storage.configDisplayHostApplied = true }
    }
}
