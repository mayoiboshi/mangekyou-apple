import Foundation

extension ScriptMachine {
    mutating func inspectLegacySlot(_ step: ScriptStep, bytes: Data, template: Data?,
                                    selectedSlotSource: SaveSlotSource, retainCandidate: Bool) throws -> Never {
        guard selectedSlotSource.legacyStateValidated,
              let directCount = selectedSlotSource.legacyDirectChannelCount,
              let streamCount = selectedSlotSource.legacyStreamChannelCount,
              let template, template.count == 32 else {
            throw ResourceError.rejected("legacy_slot_full_state_validation_required")
        }
        let slot = try SaveLegacySlot(data: bytes, headerTemplate: template)
        let decoded = try SaveLegacyDecodedState(slot: slot,
            directChannelCount: directCount, streamChannelCount: streamCount)
        let savedScriptPath = try decoded.reader.scriptPath.cp932Text(in: decoded.state)
        let savedLabel = try decoded.reader.label.cp932Text(in: decoded.state)
        let routines = decoded.thread.routines
        let root = routines.first
        let resultSnapshotCount = routines.count { $0.resultSnapshot != nil }
        let unresolvedObjects = routines.reduce(0) { count, routine in
            count + (routine.resultSnapshot?.objectReferences.filter { $0.length > 0 }.count ?? 0)
        }
        var boundary = SaveResumeBoundary(routineCount: decoded.thread.totalRoutines,
            resultSnapshotCount: resultSnapshotCount, controlBlockCount: decoded.thread.controlBlockCount,
            unresolvedResultObjectReferenceCount: unresolvedObjects, variableArrays: nil)
        boundary.slotHeaderVerification = .verified
        var position: SaveLegacyDecodedState.ResumePosition?
        var positionIssue: String?
        var cursorRepository: ScriptRepository?
        if var repository = step.repository {
            do {
                guard decoded.statePrefix.rawPathFlag <= 1 else {
                    throw ResourceError.rejected("legacy_resource_path_flag_outside_profile")
                }
                let savedResourcePaths = try decoded.statePrefix.decodedPathReferences(in: decoded.state)
                try repository.setNativeResourceSearchPrefixes(
                    decoded.statePrefix.rawPathFlag == 0 ? [] : savedResourcePaths)
                position = try decoded.resolveResumePosition(repository: &repository)
                cursorRepository = repository
            } catch {
                positionIssue = String(describing: error)
            }
        } else {
            positionIssue = "save_reader_repository_unavailable"
        }
        let positionStatus: EvidenceStatus = position == nil
            ? (step.repository == nil ? .notTested : .unsupported) : .notTested
        let positionIssueForReport = position == nil
            ? positionIssue : "legacy_runtime_resume_not_tested"
        boundary.location = position?.location
        boundary.instructionIndex = position?.index
        boundary.cursorIssue = positionIssueForReport
        boundary.status = positionStatus
        if decoded.thread.controlBlockCount > 0, position == nil {
            boundary.controlBlockCountIssue = positionIssue
        }
        var legacyResume = SaveResumeBoundary.LegacySlotResume(slotVersion: slot.summary.version,
            decodedStateLength: decoded.state.count,
            decodedStateSHA256: decoded.state.sha256Hex,
            decodedEndOffset: decoded.engine.nextDecodedOffset,
            savedScriptPath: savedScriptPath, savedLabel: savedLabel,
            rootRoutineState: root?.rawState,
            remainingWait: position?.remainingWait,
            location: position?.location, instructionIndex: position?.index,
            status: positionStatus, issue: positionIssueForReport)
        legacyResume.savedPathReferenceCount = decoded.statePrefix.pathReferences.count
        legacyResume.savedPathFlag = decoded.statePrefix.rawPathFlag
        legacyResume.readerOpaqueFieldsZero = try? decoded.reader.hasZeroedOpaqueFixedFields(in: decoded.state)
        legacyResume.staticControlDepth = position.flatMap { candidate in
            candidate.program.ancestors.indices.contains(candidate.index)
                ? candidate.program.ancestors[candidate.index].count : nil
        }
        if let root, var cursorRepository {
            var probeRepository = cursorRepository
            if routines.count == 1, root.rawState == 3 {
                do {
                    let probe = try Self.probeLegacySavedTimedWait(state: decoded.state,
                        thread: decoded.thread, reader: decoded.reader,
                        variables: decoded.variables, engine: decoded.engine,
                        repository: &probeRepository)
                    legacyResume.isolatedTimedWaitStatus = .verified
                    legacyResume.timedWaitRemainingAtRestore = probe.remainingAtRestore
                    legacyResume.timedWaitElapsedWhileWaiting = probe.elapsedWhileWaiting
                    legacyResume.timedWaitRemainingAfterAdvance = probe.remainingAfterAdvance
                    legacyResume.timedWaitSuccessor = probe.successor
                    legacyResume.timedWaitPhaseAfterExpiry = probe.phaseAfterExpiry
                } catch {
                    legacyResume.isolatedTimedWaitStatus = .unsupported
                    legacyResume.isolatedTimedWaitIssue = String(describing: error)
                }
            } else if routines.count == 1, root.rawState == 0 {
                do {
                    let probe = try Self.probeLegacySavedCalculation(state: decoded.state,
                        thread: decoded.thread, reader: decoded.reader,
                        variables: decoded.variables, engine: decoded.engine,
                        repository: &probeRepository)
                    legacyResume.isolatedCalculationStatus = .verified
                    legacyResume.isolatedCalculationBefore = probe.before
                    legacyResume.isolatedCalculationAfter = probe.after
                    legacyResume.isolatedCalculationCommand = probe.command.command
                } catch {
                    legacyResume.isolatedCalculationStatus = .unsupported
                    legacyResume.isolatedCalculationIssue = String(describing: error)
                }
            }
            if let position {
                let staged: ScriptStorage?
                var directAudioSummary: LegacyDirectAudioStageSummary?
                do {
                    var directAudioRepository = cursorRepository
                    var streamAudioRepository = cursorRepository
                    staged = try Self.legacyExperimentalCandidateStorage(
                        decoded: decoded, position: position, hostStorage: step.storage,
                        resolveImage: { [imageLoader, imageMotionNames, hasVerifiedUniformABMPCanvas] path in
                            guard let imageLoader else {
                                throw ResourceError.rejected("legacy_image_loader_missing")
                            }
                            let logical = try cursorRepository.catalog.resourcePath(path, currentSourceFile: position.location.sourceFile)
                            let (reference, data) = try cursorRepository.readResource(logical)
                            let location = reference.wholeFileLocation(byteLength: data.count)
                            let abmp = data.starts(with: Data("abmp12".utf8))
                            let isTheoraResource = (try? ScriptMovieHeader.theoraDimensions(data)) != nil
                            let standaloneVideoDuration: Int32?
                            if isTheoraResource {
                                guard logical.lowercased().hasSuffix(".ogv"),
                                      let duration = try? ScriptMovieHeader.standaloneTheoraDuration(data) else {
                                    throw ResourceError.rejected("legacy_image_theora_timing_outside_profile")
                                }
                                standaloneVideoDuration = duration
                            } else {
                                standaloneVideoDuration = nil
                            }
                            let format = InventoryScanner.signature(Data(data.prefix(16)))
                            guard abmp || isTheoraResource || ["PNG", "JPEG", "BMP", "DPNG", "ARGB"].contains(format) else {
                                throw ResourceError.rejected("legacy_image_resource_unrestored")
                            }
                            let (width, height, count) = try imageLoader(data)
                            let titleCover = reference.sourceSHA256 == "674a784f25fbc9a302d04a99aa4c39f9590ce80c0f38f3d72edd36613592d3e6"
                            let motionOnly = abmp && width == 0 && height == 0 && count == 0 &&
                                (titleCover || imageMotionNames?(location)?.isEmpty == false)
                            guard motionOnly || ((1...8192).contains(width) && (1...8192).contains(height)) else {
                                throw ResourceError.rejected("image_object_dimensions")
                            }
                            var image = ScriptStorage.ImageObject()
                            image.resource = location
                            image.resourceName = reference.logicalPath
                            image.resourceLoadLocation = position.location
                            image.hasExtendedContainerMetadata = abmp
                            image.isTheoraResource = isTheoraResource
                            image.standaloneVideoDuration = standaloneVideoDuration
                            image.uniformABMPCanvasSHA256 = abmp && hasVerifiedUniformABMPCanvas?(location) == true
                                ? location.sourceSHA256 : nil
                            image.width = motionOnly ? nil : width
                            image.height = motionOnly ? nil : height
                            image.memberCount = count
                            return image
                        },
                        resolveDirectAudio: { path in
                            let logical = try directAudioRepository.catalog.resourcePath(
                                path, currentSourceFile: position.location.sourceFile)
                            let (reference, data) = try directAudioRepository.readResource(logical)
                            guard data.count >= 12, data.prefix(4) == Data("RIFF".utf8),
                                  data[8..<12] == Data("WAVE".utf8) else {
                                throw ResourceError.rejected("legacy_direct_audio_requires_wave")
                            }
                            let location = ScriptLocation(sourceFile: reference.sourceFile,
                                sourceSHA256: reference.sourceSHA256, byteOffset: 0,
                                byteLength: data.count, rangeSHA256: data.sha256Hex, lineNumber: 1)
                            return (location, reference.logicalPath)
                        },
                        resolveStreamAudio: { path in
                            let logical = try streamAudioRepository.catalog.resourcePath(
                                path, currentSourceFile: position.location.sourceFile)
                            let (reference, data) = try streamAudioRepository.readResource(logical)
                            let format = InventoryScanner.signature(Data(data.prefix(16)))
                            guard format == "Ogg" || format == "WAV" else {
                                throw ResourceError.rejected("legacy_stream_audio_resource_unsupported")
                            }
                            return reference.wholeFileLocation(byteLength: data.count)
                        }, directAudioSummary: &directAudioSummary)
                } catch {
                    staged = nil
                    let issue = String(describing: error)
                    legacyResume.isolatedContinuationStatus = .unsupported
                    legacyResume.isolatedContinuationIssue = issue
                    if retainCandidate {
                        legacyResume.status = .unsupported
                        legacyResume.issue = issue
                        boundary.status = .unsupported
                        boundary.cursorIssue = issue
                    }
                }
                if let directAudioSummary {
                    legacyResume.legacyDirectAudioStatus = directAudioSummary.status
                    legacyResume.stagedDirectAudioChannelCount = directAudioSummary.stagedChannelCount
                    legacyResume.skippedDefaultDirectAudioChannelCount = directAudioSummary.skippedDefaultChannelCount
                    legacyResume.unsupportedDirectAudioChannelCount = directAudioSummary.unsupportedChannelCount
                    legacyResume.scheduledDirectAudioPlaybackCount = directAudioSummary.scheduledPlaybackCount
                    legacyResume.legacyDirectAudioIssueCodes = directAudioSummary.issueCodes.isEmpty
                        ? nil : directAudioSummary.issueCodes
                }
                if let staged {
                    legacyResume.stagedListCount = staged.lists.count
                    legacyResume.stagedTableCount = staged.tables.count
                    legacyResume.stagedAliasBindingCount = staged.globalObjectAliases.count +
                        staged.frames.reduce(0) { $0 + $1.objectAliases.count }
                    legacyResume.stagedScopeCount = staged.frames.reduce(0) { $0 + $1.tableScope.count }
                    if let snapshot = routines.last?.resultSnapshot {
                        legacyResume.stagedResultObjectCount = snapshot.objectReferences.count { $0.length != 0 }
                        boundary.unresolvedResultObjectReferenceCount = 0
                    }
                    if retainCandidate {
                        var stagedCandidate = SavedExecutionCandidate(program: position.program, index: position.index,
                            storage: staged, repository: cursorRepository,
                            wait: position.remainingWait, clickInitial: position.clickInitial,
                            stopLabel: position.stopLabel,
                            legacyV5SourceName: selectedSlotSource.name,
                            streamNames: [:], directNames: [:], streamFilters: [:])
                        stagedCandidate.legacyStreamChannelCount = decoded.audioBanks.streamChannels.count
                        stagedCandidate.legacyDirectAudioPlaybacks = directAudioSummary?.playbackModes.map {
                            .init(recordOffset: $0.recordOffset, channelIndex: $0.channelIndex,
                                loopRequest: $0.loopRequest)
                        } ?? []
                        savedExecutionCandidate = stagedCandidate
                        legacyResume.status = .inferred
                        legacyResume.issue = "legacy_scene_object_audio_state_not_fully_applied"
                        boundary.status = .inferred
                        boundary.cursorIssue = legacyResume.issue
                    }
                    do {
                        guard var continuation = try Self.probeSavedCalculations(
                            program: position.program, index: position.index,
                            storage: staged, repository: cursorRepository,
                            savedWait: position.remainingWait,
                            savedClickInitial: position.clickInitial, savedStopLabel: position.stopLabel,
                            limit: savedReplayStepLimit, compact: compactSavedReplay) else {
                            throw ResourceError.rejected("legacy_continuation_position_unrestored")
                        }
                        if compactSavedReplay { continuation.retainRecentSteps() }
                        legacyResume.isolatedContinuationStatus = .inferred
                        legacyResume.isolatedContinuation = .init(status: .inferred,
                            executedStepCount: continuation.steps.count + (continuation.omittedStepCount ?? 0),
                            omittedStepCount: continuation.omittedStepCount,
                            nextLocation: continuation.nextLocation,
                            stopReason: continuation.stopReason,
                            waitRemaining: continuation.waitRemaining,
                            simulatedSavedWaitTicks: continuation.simulatedSavedWaitTicks)
                    } catch {
                        legacyResume.isolatedContinuationStatus = .unsupported
                        legacyResume.isolatedContinuationIssue = String(describing: error)
                    }
                }
            }
        }
        boundary.legacySlotResume = legacyResume
        saveResumeBoundary = boundary
        if savedExecutionCandidate != nil {
            throw ResourceError.rejected("save_restore_candidate_ready")
        }
        if retainCandidate, legacyResume.status == .unsupported, let issue = legacyResume.issue {
            throw ResourceError.rejected(issue)
        }
        throw ResourceError.rejected("legacy_runtime_resume_not_tested")
    }
}
