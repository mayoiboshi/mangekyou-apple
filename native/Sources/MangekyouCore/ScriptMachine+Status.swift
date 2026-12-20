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
            let relative = anchor.flatMap { script.candidateLabelRelativeLine(anchor: $0, position: position) }
            if readerEligible, let label, let path {
                let base = asciiLower(path.replacingOccurrences(of: "/", with: "\\"))
                let value = storage.lineLogValues[Data(asciiLower(base + "@@" + label).utf8)]
                storedLine = value
                withMarker = value != nil
                withoutMarker = storage.lineLogValues[Data(asciiLower(base + label).utf8)] != nil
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
                candidateStoredLine: storedLine, relativeLine: relative)
        }
        return LabelHistoryProbe(frames: frames)
    }

    func thirdTitleCallerLabelStatus(_ probe: LabelHistoryProbe) -> (value: Int32, action: String)? {
        // 0x550968 excludes internal @@! labels. At 0x550a71–0x550b18,
        // TImoReader checks caller labels belonging to the current reader file.
        // Here the lexical caller anchor is in the reader's root, before the
        // caller's position in the expanded stream. Counting the exact lines
        // contributed by includes is unnecessary when the key is absent:
        // the native -1 lookup cannot be greater than that nonnegative offset.
        guard probe.frames.count == storage.frames.count, let current = probe.frames.first,
              !current.eligibleLabel, probe.frames.allSatisfy({ $0.programSource == current.programSource }),
              let caller = probe.frames.dropFirst().first(where: \.eligibleLabel),
              let label = caller.nearestLabel, label.sourceFile == current.programSource.sourceFile,
              label.sourceSHA256 == current.programSource.sourceSHA256,
              caller.uniqueLabel, caller.logicalPathAvailable else { return nil }
        guard caller.keyMatchWithoutMarker == false else { return nil }
        if caller.keyMatchWithMarker == false { return (0, "label_read_status_legacy_caller_missing_key") }
        // The blank-line callback runs after the reader selects its caller's
        // line. Compare the saved value in that reader's expanded coordinates.
        guard let stored = caller.candidateStoredLine, storage.frames.indices.contains(caller.depth + 1),
              let line = caller.relativeLine, line >= 0 else { return nil }
        let child = storage.frames[caller.depth + 1]
        guard child.completedLineReturnCandidate, let script = child.returnProgram,
              let next = child.returnIndex, next > 0, script.document.records.indices.contains(next - 1),
              script.document.records[next - 1].kind == .empty,
              script.document.records[next - 1].lineCount == 1 else { return nil }
        let simple = script.labelHistorySimpleSpans[next - 1]
        if simple {
            guard caller.position.sourceSHA256 == label.sourceSHA256,
                  caller.position.sourceFile.utf8.elementsEqual(label.sourceFile.utf8),
                  line == caller.position.lineNumber - label.lineNumber else { return nil }
        } else {
            guard allowLabelHistoryCandidate, script.includesExpanded else { return nil }
        }
        return (Int(stored) > line ? 1 : 0, simple ? "label_read_status_legacy_blank_line" :
                "label_read_status_legacy_expanded_blank_line")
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
        return ScriptMachineSummary(status: phase == .stopped ? .unsupported : .inferred,phase: phase,
            steps: executedSteps,currentLocation: pc < records.count ? records[pc].location : nil,
            stopReason: stopReason,saveWriteIssue: lastSaveWriteIssue,
            legacyV5LivePrefixCandidateObservation: legacyV5LivePrefixCandidateObservation,
            unboundScalarNameSHA256: unboundScalarNameSHA256,
            displayConfigurationHostStatus: storage.configDisplayNeedsHostUpdate ? .unsupported :
                (storage.configDisplayHostApplied ? .verified : .notTested),
            displayRefreshRequested: storage.configDisplayRefreshRequested,
            callDepth: storage.frames.count,
            variableCounts: ["system":storage.system.count,"global":storage.global.count,
                "all_local_frames":storage.frames.reduce(0) { $0+$1.locals.count }],
            moduleSnapshotCount: repository?.loadedModuleCount ?? 0,moduleSnapshotBytes: repository?.snapshotBytes ?? 0,
            sourceSnapshotCount: repository?.sourceSnapshotCount ?? 0,
            nativeCommandProfile: nativeCommandProfile == .title03 ? "title03_exe_sha256_match" : "shared_series_default",
            nativeCommandCandidateCounts: nativeCommandCandidateCounts,
            tableObjectCount: storage.tables.count,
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
                    truncated: sourceCoverageTruncated,
                    commandHitProbes: sourceCoverageCommandHitProbes,
                    commandHitProbesTruncated: sourceCoverageCommandHitProbesTruncated,
                    executedMutationTokenCounts: sourceCoverageExecutedMutationTokenCounts,
                    executedMutationTokenCountsBySource: sourceCoverageExecutedMutationTokenCountsBySource,
                    executedMutationTokenCountsBySourceTruncated: sourceCoverageExecutedMutationTokenCountsBySourceTruncated,
                    mutationActionScopeCounts: sourceCoverageMutationActionScopeCounts.map { key, count in
                        ScriptSourceCoverageMutationCount(sourceFile: key.sourceFile, sourceSHA256: key.sourceSHA256,
                            command: key.command,
                            action: key.action, scopeKinds: key.scopeKinds, executions: count)
                    }.sorted { left, right in
                        if left.sourceFile != right.sourceFile { return left.sourceFile < right.sourceFile }
                        if left.command != right.command { return left.command < right.command }
                        if left.action != right.action { return left.action < right.action }
                        return left.scopeKinds.joined(separator: "+") < right.scopeKinds.joined(separator: "+")
                    },
                    mutationActionScopeCountsTruncated: sourceCoverageMutationActionScopeCountsTruncated,
                    focusedCommandAttempts: sourceCoverageFocusedCommandSummaries(),
                    primarySnapshotAtSaveStart: sourceCoveragePrimarySnapshotAtSaveStart)
            })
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
        let pendingKeys = storage.configDisplayOverrides.keys.contains {
            !storage.configDisplayHostAppliedKeys.contains($0)
        }
        storage.configDisplayNeedsHostUpdate = pendingKeys || storage.configDisplayRefreshRequested
        if !storage.configDisplayNeedsHostUpdate { storage.configDisplayHostApplied = true }
    }
}
