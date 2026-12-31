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

    func labelReadFrame(in probe: LabelHistoryProbe) -> LabelHistoryProbe.Frame? {
        if let direct = probe.frames.first(where: {
            $0.readerEligibleLabel && $0.nearestLabel?.sourceFile == program.document.source.relativePath &&
                $0.nearestLabel?.sourceSHA256 == program.document.source.sha256
        }) { return direct }
        // A memory re-entry calls @@TOP from a dedicated replay wrapper.
        // Its public label is in header_replay.s, above the three caller
        // frames from the memory room. Match the entire path before using it.
        if storage.isTitle02,
           let replay = probe.frames.first(where: { $0.depth == 3 }),
           replay.programSource.sourceFile == program.document.source.relativePath,
           replay.programSource.sourceSHA256 == program.document.source.sha256,
           replay.programSource.sourceFile.contains("/scenario/本編/"),
           replay.programSource.sourceFile.lowercased().hasSuffix("_replay01.s"),
           replay.eligibleLabel, replay.uniqueLabel, replay.logicalPathAvailable, replay.relativeLine == 1,
           let anchor = replay.nearestLabel, anchor.sourceFile == "data7.pack/avg/header_replay.s",
           anchor.sourceSHA256 == "147ebee4d550a4b7b11b6edcb4bb58eaa0a00a6144ca407f64557c1101a37abc",
           anchor.lineNumber == 6, replay.position.sourceSHA256 == anchor.sourceSHA256,
           replay.position.sourceFile == anchor.sourceFile, replay.position.lineNumber == 7,
           let caller = probe.frames.first(where: { $0.depth == 2 }),
           caller.programSource.sourceSHA256 == SecondTitleProfile.memorySHA,
           caller.position.sourceSHA256 == "b84abf1e1b14ccc573368a6e8fd32dc125ea36e0fd066cd83b0c17c7cec70359",
           caller.position.lineNumber == 134,
           probe.frames.contains(where: { $0.depth == 1 && $0.position.sourceSHA256 == caller.position.sourceSHA256 &&
               $0.position.lineNumber == 121 }),
           probe.frames.contains(where: { $0.depth == 0 && $0.position.sourceSHA256 == SecondTitleProfile.memorySHA &&
               $0.position.lineNumber == 47 }) {
            return replay
        }
        // On a title 02 branch transfer the public Top entry is in the
        // included AVG header. Its line 7 runs the previously registered
        // blank-line callback before the chapter's own Main label.
        guard storage.isTitle02, let root = probe.frames.last, root.depth == 0,
              root.programSource.sourceFile == program.document.source.relativePath,
              root.programSource.sourceSHA256 == program.document.source.sha256,
              root.programSource.sourceFile.contains("/scenario/本編/"),
              root.eligibleLabel, root.uniqueLabel, root.logicalPathAvailable,
              let anchor = root.nearestLabel, anchor.sourceFile == "data7.pack/avg/header.s",
              anchor.sourceSHA256 == "c80a9f0c6ec79ed0cd27d12a5bbb51c2d82176bab0ed984cbcf5dbde69761a8a",
              anchor.lineNumber == 6, root.position.sourceFile == anchor.sourceFile,
              root.position.sourceSHA256 == anchor.sourceSHA256, root.position.lineNumber == 7,
              root.relativeLine == 1 else { return nil }
        return root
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
