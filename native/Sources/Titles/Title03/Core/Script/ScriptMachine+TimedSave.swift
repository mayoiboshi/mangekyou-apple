import Foundation

extension ScriptMachine {
    /// Experimental local overlay, bound to the exact input configuration.
    /// It does not write or claim compatibility with the original config file.
    package func encodeResearchConfigurationOverlay() throws -> Data {
        guard let sha = storage.configuration?.summary?.source.sourceSHA256 else {
            throw ResourceError.rejected("research_config_overlay_requires_base_configuration")
        }
        var fonts: [String: ResearchConfigurationOverlay.FontValue] = [:]
        for (key, value) in storage.fontOverrides {
            switch value {
            case .integer(let integer): fonts[key] = .init(text: nil, integer: integer)
            case .string(let text): fonts[key] = .init(text: text, integer: nil)
            case .object: throw ResourceError.rejected("research_config_overlay_font_outside_profile")
            }
        }
        let hasActors = !storage.actorVolumeOverrides.isEmpty || !storage.actorMuteOverrides.isEmpty
        let actorHash: String?
        if hasActors, let aliases = storage.voiceActorAliases {
            actorHash = try JSONEncoder().encode(aliases).sha256Hex
        } else { actorHash = hasActors ? storage.researchExpectedActorAliasSHA256 : nil }
        let overlay = ResearchConfigurationOverlay(schemaVersion: 1, baseConfigurationSHA256: sha,
            messageValues: storage.configMessageOverrides, messageAlphaNeedsRendering: storage.configMessageAlphaNeedsRendering,
            displayValues: storage.configDisplayOverrides.isEmpty ? nil : storage.configDisplayOverrides,
            displayNeedsHostUpdate: storage.configDisplayNeedsHostUpdate ? true : nil,
            displayRefreshRequested: storage.configDisplayRefreshRequested ? true : nil,
            actorVolumes: storage.actorVolumeOverrides, actorMutes: storage.actorMuteOverrides, actorAliasSHA256: actorHash,
            audioVolumes: storage.configVoiceValues, audioMutes: storage.configVoiceModes, fonts: fonts)
        try overlay.validate(baseSHA256: sha)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(overlay)
        guard data.count <= 64 * 1024 else { throw ResourceError.rejected("research_config_overlay_size_limit") }
        return data
    }

    public mutating func restoreFourthTitleConfiguration(from directory: SafeDirectory) throws -> String? {
        guard let bytes = try directory.readIfPresent("Configuration.json", limit: 64 * 1024) else { return nil }
        try applyResearchConfigurationOverlay(bytes)
        return bytes.sha256Hex
    }

    public mutating func finishFourthTitleConfiguration(_ task: ScriptMachine, in directory: SafeDirectory,
                                                        expectedSHA256: String?) throws -> String {
        guard systemTaskEntryLabel.map(asciiLower) == "@@!config" else {
            throw ResourceError.rejected("configuration_system_task_required")
        }
        var updated = self
        try updated.finishSystemLoadTask(task)
        let bytes = try updated.encodeResearchConfigurationOverlay()
        let digest = bytes.sha256Hex
        if digest != expectedSHA256 {
            let expectation = expectedSHA256.map(SafeDirectory.AtomicDestinationExpectation.sha256) ?? .absent
            let receipt = try directory.replaceAtomically("Configuration.json", data: bytes, limit: 64 * 1024,
                                                          expectedDestination: expectation)
            updated.lastSaveWriteIssue = receipt.directorySyncError.map {
                "configuration_committed_directory_sync_unconfirmed_errno_\($0)"
            }
        }
        self = updated
        return digest
    }

    package mutating func applyResearchConfigurationOverlay(_ data: Data) throws {
        guard data.count <= 64 * 1024, executedSteps == 0,
              let sha = storage.configuration?.summary?.source.sourceSHA256 else {
            throw ResourceError.rejected("research_config_overlay_requires_fresh_configured_session")
        }
        let allowed: Set<String> = ["schemaVersion", "baseConfigurationSHA256", "messageValues", "messageAlphaNeedsRendering", "displayValues", "displayNeedsHostUpdate", "displayRefreshRequested",
            "actorVolumes", "actorMutes", "actorAliasSHA256", "audioVolumes", "audioMutes", "fonts"]
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys).isSubset(of: allowed), let fonts = object["fonts"] as? [String: Any],
              fonts.values.allSatisfy({ value in
                  guard let fields = value as? [String: Any] else { return false }
                  return Set(fields.keys).isSubset(of: ["text", "integer"])
              }) else { throw ResourceError.rejected("research_config_overlay_unknown_field") }
        let overlay = try JSONDecoder().decode(ResearchConfigurationOverlay.self, from: data)
        try overlay.validate(baseSHA256: sha)
        var staged = storage
        staged.configMessageOverrides = overlay.messageValues
        staged.configMessageAlphaNeedsRendering = overlay.messageAlphaNeedsRendering
        staged.configDisplayOverrides = overlay.displayValues ?? [:]
        staged.configDisplayNeedsHostUpdate = overlay.displayNeedsHostUpdate ?? false
        staged.configDisplayRefreshRequested = overlay.displayRefreshRequested ?? false
        staged.configDisplayRevision &+= 1
        staged.configDisplayHostApplied = false
        staged.configDisplayHostAppliedKeys.removeAll()
        staged.actorVolumeOverrides = overlay.actorVolumes
        staged.actorMuteOverrides = overlay.actorMutes
        staged.researchExpectedActorAliasSHA256 = overlay.actorAliasSHA256
        staged.configVoiceValues = overlay.audioVolumes
        staged.configVoiceModes = overlay.audioMutes
        staged.fontOverrides = try overlay.fonts.mapValues { value in
            if let integer = value.integer { return .integer(integer) }
            guard let text = value.text else { throw ResourceError.rejected("research_config_overlay_font_outside_profile") }
            return .string(text)
        }
        try staged.validate()
        storage = staged
    }

    mutating func prepareTimedWaitSlotCandidate(_ name: String, metadata: [String],
                                                        streamPositions: [Int32: Int32],
                                                        streamPans: [Int32: SavedStreamPanSample],
                                                        streamVolumes: [Int32: SavedDelayedVolumeSample],
                                                        streamCurrentVolumes: [Int32: Int32],
                                                        streamRepeats: [Int32: SavedFiniteRepeatSample],
                                                        displaySurfaces: [Int: Data],
                                                        thumbnail suppliedThumbnail: Data?)
        throws -> (data: Data, seed: UInt32, expectedDestination: SafeDirectory.AtomicDestinationExpectation) {
        guard liveSaveWait != nil else {
            let previous = program.document.records.indices.contains(pc - 1)
                ? program.document.records[pc - 1] : nil
            let stopTargetMatches: Bool
            if let previous, previous.command.map(asciiLower) == "stop",
               previous.fields.count == 1, previous.fields[0].key == nil,
               previous.fields[0].raw.hasPrefix("@@"), let stopCallback {
                stopTargetMatches = (try? program.label(previous.fields[0].raw)) == stopCallback
            } else {
                stopTargetMatches = false
            }
            throw ResourceError.rejected(
                "save_write_live_wait_unsupported:phase=\(phase.rawValue):resume_phase=\(systemTaskResumeState?.phase.rawValue ?? "none"):entry=\(systemTaskEntryLabel ?? "none"):previous_command=\(previous?.command ?? "none"):stop_callback=\(stopCallback == nil ? 0 : 1):stop_callback_frame=\(stopCallbackFrameDepth.map(String.init) ?? "none"):stop_target_match=\(stopTargetMatches ? 1 : 0):frames=\(storage.frames.count)")
        }
        guard let directory = saveDirectory else { throw ResourceError.rejected("save_write_directory_unavailable") }
        if let saveImageFilterValidator {
            let isolatedLocal = nativeCommandProfile == .title03 && !localPortraitProofs.isEmpty &&
                saveHeaderTemplate?.count == 32 && activeLegacyV5DonorSourceName == nil &&
                saveSources.isEmpty && systemDataSaveTarget == nil && !storage.localResearchCheckpointMenuSlots.isEmpty
            _ = try storage.validateSavedImageFilters(saveImageFilterValidator,
                videoProfiles: researchVideoSaveProfiles, localPortraits: isolatedLocal ? localPortraitProofs : [:])
        } else if storage.images.values.contains(where: { !$0.filterOverrides.isEmpty }) {
            throw ResourceError.rejected("save_image_filter_rendering_unverified")
        }
        guard metadata.count == 8, metadata[7].isEmpty else {
            throw ResourceError.rejected("save_write_metadata_outside_profile")
        }
        guard let clearHeaderTemplate = saveHeaderTemplate else {
            throw ResourceError.rejected("save_write_header_template_unavailable")
        }
        let targetEntries = try directory.entries().filter { asciiLower($0.name) == asciiLower(name) }
        guard targetEntries.count <= 1 else { throw ResourceError.rejected("ambiguous_save_slot_name") }
        let entry = targetEntries.first
        let stateTemplate: Data
        let thumbnail: Data
        let expectedDestination: SafeDirectory.AtomicDestinationExpectation
        let indexedSource = saveSources[Data(asciiLower(name).utf8)]
        let legacyDonorSource: SaveSlotSource?
        if clearHeaderTemplate.count == 32, indexedSource?.legacyV5 != true {
            var donorlessPrefixDiagnostic: String?
            var liveDirectBank: Data?
            var liveStreamBank: Data?
            var liveDirectCount: Int?
            var liveStreamCount: Int?
            var liveThreadReaderCandidate: (thread: Data, reader: Data)?
            if entry == nil, activeLegacyV5DonorSourceName == nil {
                do {
                    let prefix = try encodeLiveLegacyV5ThreadAndReaderCandidate()
                    liveThreadReaderCandidate = prefix
                    let observation =
                        "verified:thread_bytes=\(prefix.thread.count):reader_bytes=\(prefix.reader.count):" +
                        "prefix_sha256=\((prefix.thread + prefix.reader).sha256Hex):source=live_state"
                    legacyV5LivePrefixCandidateObservation = observation
                    let contiguous = probeLiveLegacyV5ContinuousPrefix(thread: prefix.thread, reader: prefix.reader)
                    donorlessPrefixDiagnostic = "live_prefix_candidate=\(observation);" +
                        "live_contiguous_candidate=\(contiguous)"
                } catch {
                    legacyV5LivePrefixCandidateObservation = "unsupported"
                    donorlessPrefixDiagnostic = "live_prefix_candidate=unsupported;" +
                        "live_contiguous_candidate=unsupported:code=thread_reader_candidate"
                }
                do {
                    let streamCount = legacyStreamBankOutputChannelCount ?? Int(ScriptStorage.streamChannelCount)
                    let bank = try SaveLegacyAudioBank.encodeLiveStreamBankCandidate(
                        count: streamCount, storage: storage, positions: streamPositions,
                        panSamples: streamPans, currentVolumeSamples: streamCurrentVolumes,
                        repeatSamples: streamRepeats)
                    liveStreamBank = bank
                    liveStreamCount = streamCount
                    let observation = "verified:channels=\(streamCount):bytes=\(bank.count):" +
                        "sha256=\(bank.sha256Hex):source=live_state"
                    donorlessPrefixDiagnostic = [donorlessPrefixDiagnostic, "live_stream_bank_candidate=\(observation)"]
                        .compactMap { $0 }.joined(separator: ";")
                } catch {
                    let code = String(describing: error).split(separator: ":", maxSplits: 1).first.map(String.init) ??
                        "unsupported"
                    donorlessPrefixDiagnostic = [donorlessPrefixDiagnostic,
                        "live_stream_bank_candidate=unsupported:code=\(code)"]
                        .compactMap { $0 }.joined(separator: ";")
                }
                do {
                    let directCount = Int(storage.directSoundChannelCount)
                    let bank = try SaveLegacyAudioBank.encodeInactiveDirectBankCandidate(
                        count: directCount, storage: storage)
                    liveDirectBank = bank
                    liveDirectCount = directCount
                    let observation = "verified:channels=\(directCount):bytes=\(bank.count):" +
                        "sha256=\(bank.sha256Hex):source=live_state"
                    donorlessPrefixDiagnostic = [donorlessPrefixDiagnostic,
                        "live_direct_bank_candidate=\(observation)"].compactMap { $0 }.joined(separator: ";")
                } catch {
                    let code = String(describing: error).split(separator: ":", maxSplits: 1).first.map(String.init) ??
                        "unsupported"
                    donorlessPrefixDiagnostic = [donorlessPrefixDiagnostic,
                        "live_direct_bank_candidate=unsupported:code=\(code)"]
                        .compactMap { $0 }.joined(separator: ";")
                }
                if let cursor = storage.title03InitialCursor {
                    let scene = cursor.encoded()
                    let pair = scene + scene
                    let observation = "verified:scene_records=2:bytes=\(pair.count):sha256=\(pair.sha256Hex)"
                    donorlessPrefixDiagnostic = [donorlessPrefixDiagnostic,
                        "live_initial_cursor_pair_candidate=\(observation)"]
                        .compactMap { $0 }.joined(separator: ";")
                } else {
                    donorlessPrefixDiagnostic = [donorlessPrefixDiagnostic,
                        "live_initial_cursor_pair_candidate=unsupported:reason=no_cursor_profile"]
                        .compactMap { $0 }.joined(separator: ";")
                }
                do {
                    if let keys = try SaveLegacyGraphicAndKeyState.title03SystemKeyRecord(storage: storage) {
                        let observation = "verified:bytes=\(keys.count):sha256=\(keys.sha256Hex)"
                        donorlessPrefixDiagnostic = [donorlessPrefixDiagnostic,
                            "live_system_key_candidate=\(observation)"].compactMap { $0 }.joined(separator: ";")
                    } else {
                        donorlessPrefixDiagnostic = [donorlessPrefixDiagnostic,
                            "live_system_key_candidate=unsupported:reason=no_order"]
                            .compactMap { $0 }.joined(separator: ";")
                    }
                } catch {
                    let code = String(describing: error).split(separator: ":", maxSplits: 1).first.map(String.init) ??
                        "unsupported"
                    donorlessPrefixDiagnostic = [donorlessPrefixDiagnostic,
                        "live_system_key_candidate=unsupported:code=\(code)"]
                        .compactMap { $0 }.joined(separator: ";")
                }
                if storage.title03PresentationAtRest {
                    do {
                        let presentation = try SaveLegacyPresentationState.title03AtRestRecord()
                        let observation = "verified:bytes=\(presentation.count):sha256=\(presentation.sha256Hex)"
                        donorlessPrefixDiagnostic = [donorlessPrefixDiagnostic,
                            "live_presentation_candidate=\(observation)"].compactMap { $0 }.joined(separator: ";")
                    } catch {
                        donorlessPrefixDiagnostic = [donorlessPrefixDiagnostic,
                            "live_presentation_candidate=unsupported"].compactMap { $0 }.joined(separator: ";")
                    }
                } else {
                    donorlessPrefixDiagnostic = [donorlessPrefixDiagnostic,
                        "live_presentation_candidate=unsupported:reason=not_at_rest"]
                        .compactMap { $0 }.joined(separator: ";")
                }
                let (v5Probe, v5Candidate) = captureLiveLegacyV5GlobalCalValCandidate()
                let v5Group = v5Probe.combinedGlobalGroup
                if let v5Candidate {
                    do {
                        let decoded = try SaveLegacyVariableArrays(state: v5Candidate, at: 0)
                        let types = try decoded.objectDescriptorCounts(in: v5Candidate)
                            .sorted { $0.key < $1.key }
                            .map { "\($0.key)=\($0.value)" }.joined(separator: ",")
                        donorlessPrefixDiagnostic = [donorlessPrefixDiagnostic,
                            "live_v5_combined_global=inferred:records=\(decoded.globals.records.count):" +
                            "bytes=\(v5Candidate.count):object_types=\(types):" +
                            "reader_consumed=\(decoded.nextDecodedOffset == v5Candidate.count ? 1 : 0):" +
                            "scalar_header_opaque=12:publishable=0"]
                            .compactMap { $0 }.joined(separator: ";")
                    } catch {
                        let code = String(describing: error).split(separator: ":", maxSplits: 1).first.map(String.init) ??
                            "unsupported"
                        donorlessPrefixDiagnostic = [donorlessPrefixDiagnostic,
                            "live_v5_combined_global=unsupported:code=\(code)"]
                            .compactMap { $0 }.joined(separator: ";")
                    }
                } else {
                    donorlessPrefixDiagnostic = [donorlessPrefixDiagnostic,
                        "live_v5_combined_global=unsupported:code=\(v5Group.issueCode ?? "combined_candidate_unavailable"):" +
                        "expected_keys=\(v5Group.expectedCalValKeyCount):object_candidates=\(v5Group.objectCandidateRecordCount)"]
                        .compactMap { $0 }.joined(separator: ";")
                }
                if let liveThreadReaderCandidate, let liveDirectBank, let liveStreamBank,
                   let liveDirectCount, let liveStreamCount {
                    let observation = probeLiveLegacyV5StartToValIdxCandidate(
                        thread: liveThreadReaderCandidate.thread, reader: liveThreadReaderCandidate.reader,
                        directBank: liveDirectBank, streamBank: liveStreamBank,
                        directCount: liveDirectCount, streamCount: liveStreamCount,
                        globalProbe: v5Probe, combinedCalVal: v5Candidate)
                    donorlessPrefixDiagnostic = [donorlessPrefixDiagnostic,
                        "live_unified_v5_candidate=\(observation)"]
                        .compactMap { $0 }.joined(separator: ";")
                } else {
                    donorlessPrefixDiagnostic = [donorlessPrefixDiagnostic,
                        "live_unified_v5_candidate=unsupported:code=live_candidate_segment_missing"]
                        .compactMap { $0 }.joined(separator: ";")
                }
                if let liveThreadReaderCandidate {
                    let streamCount = legacyStreamBankOutputChannelCount ?? Int(ScriptStorage.streamChannelCount)
                    let partial = probeLiveLegacyV5CombinedObjectRestore(
                        thread: liveThreadReaderCandidate.thread, reader: liveThreadReaderCandidate.reader,
                        globalProbe: v5Probe, combinedCalVal: v5Candidate,
                        directBank: liveDirectBank, streamBank: liveStreamBank, streamCount: streamCount)
                    donorlessPrefixDiagnostic = [donorlessPrefixDiagnostic, partial]
                        .compactMap { $0 }.joined(separator: ";")
                } else {
                    donorlessPrefixDiagnostic = [donorlessPrefixDiagnostic,
                        "partial_restore=unsupported:code=partial_candidate_segment_missing"]
                        .compactMap { $0 }.joined(separator: ";")
                }
                var engineObservations = [donorlessPrefixDiagnostic].compactMap { $0 }
                engineObservations.append(contentsOf: liveLegacyV5EngineSubsegmentObservations())
                donorlessPrefixDiagnostic = engineObservations.joined(separator: ";")
            }
            guard entry == nil, let donorName = activeLegacyV5DonorSourceName,
                  asciiLower(donorName) != asciiLower(name),
                  let donor = saveSources[Data(asciiLower(donorName).utf8)],
                  asciiLower(donor.name) == asciiLower(donorName), donor.legacyV5,
                  donor.legacyStateValidated, donor.legacyDirectChannelCount != nil,
                  donor.legacyStreamChannelCount != nil else {
                let diagnostic = donorlessPrefixDiagnostic.map { ":\($0)" } ?? ""
                throw ResourceError.rejected("legacy_v5_save_requires_validated_donor_slot\(diagnostic)")
            }
            legacyDonorSource = donor
        } else {
            legacyDonorSource = nil
        }
        if let entry {
            guard case .regular = entry.kind else {
                throw ResourceError.rejected("save_slot_target_not_regular")
            }
            let existing = try directory.read(name, limit: SaveEnvelope.maxFileBytes)
            guard let indexedSource, indexedSource.name == name,
                  indexedSource.sha256 == existing.sha256Hex else {
                throw ResourceError.rejected("save_slot_changed_since_inventory")
            }
            expectedDestination = .sha256(indexedSource.sha256)
            if indexedSource.legacyV5 {
                guard indexedSource.legacyStateValidated, clearHeaderTemplate.count == 32 else {
                    throw ResourceError.rejected("legacy_slot_full_state_validation_required")
                }
                let slot = try SaveLegacySlot(data: existing, headerTemplate: clearHeaderTemplate)
                guard slot.summary.version == 5 else {
                    throw ResourceError.rejected("unsupported_legacy_slot_write_version")
                }
                stateTemplate = try slot.decodeState()
                let section = slot.summary.thumbnail
                thumbnail = suppliedThumbnail ?? Data(existing[section.offset..<(section.offset + section.length)])
            } else {
                let envelope = try SaveEnvelope(existing)
                guard let slot = envelope.slot else {
                    throw ResourceError.rejected("save_slot_required")
                }
                let existingSeed = indexedSource.verifyHeader
                    ? try SaveEnvelope.validatedSlotSeed(existing, clearTemplate: clearHeaderTemplate)
                    : nil
                stateTemplate = try SaveEnvelope.decodeSlotState(existing, seed: existingSeed)
                let thumbStart = slot.thumbnail.offset
                thumbnail = suppliedThumbnail ?? Data(existing[thumbStart..<(thumbStart + slot.thumbnail.length)])
            }
        } else {
            guard indexedSource == nil, try !storage.containsSessionSave(name) else {
                throw ResourceError.rejected("save_slot_changed_since_inventory")
            }
            expectedDestination = .absent
            if let donor = legacyDonorSource {
                let donorBytes = try directory.read(donor.name, limit: SaveEnvelope.maxFileBytes)
                guard donorBytes.sha256Hex == donor.sha256 else {
                    throw ResourceError.rejected("legacy_v5_donor_changed_since_inventory")
                }
                let slot = try SaveLegacySlot(data: donorBytes, headerTemplate: clearHeaderTemplate)
                guard slot.summary.version == 5 else {
                    throw ResourceError.rejected("unsupported_legacy_slot_write_version")
                }
                stateTemplate = try slot.decodeState()
                guard let suppliedThumbnail else {
                    throw ResourceError.rejected("legacy_v5_new_slot_capture_required")
                }
                thumbnail = suppliedThumbnail
            } else {
                let thread = try encodeTimedWaitThread(readerOpaqueFields: Data(repeating: 0, count: 64),
                                                       allowsIndexedLocals: true)
                stateTemplate = try TimedWaitSaveTemplate.emptyState(thread: thread)
                thumbnail = suppliedThumbnail ?? Data()
            }
        }
        guard thumbnail.count <= 1024 * 1024,
              thumbnail.isEmpty || InventoryScanner.signature(thumbnail) == "JPEG" else {
            throw ResourceError.rejected("save_thumbnail_requires_bounded_jpeg")
        }
        storage.systemNameSlots = Array(metadata.prefix(7))

        let timing = try Self.currentSaveTiming()
        let seed = timing.seed
        let writerSource = indexedSource ?? legacyDonorSource
        let outputStreamCount = legacyStreamBankOutputChannelCount ?? writerSource?.legacyStreamChannelCount
        legacyStreamBankOutputChannelCount = outputStreamCount
        let data = try encodeTimedWaitResearchSlot(template: stateTemplate,
            positions: streamPositions, streamPans: streamPans, streamVolumes: streamVolumes,
            streamCurrentVolumes: streamCurrentVolumes,
            streamRepeats: streamRepeats,
            displaySurfaces: displaySurfaces,
            metadata: metadata, thumbnail: thumbnail, savedDays: timing.days,
            seed: seed, packedCodec: 1, clearHeaderTemplate: clearHeaderTemplate,
            headerSeed: seed, channelCount: Self.streamSaveChannelCount,
            legacyDirectChannelCount: writerSource?.legacyDirectChannelCount,
            legacyStreamChannelCount: writerSource?.legacyStreamChannelCount,
            legacyOutputStreamChannelCount: outputStreamCount)
        if clearHeaderTemplate.count == 32 {
            let slot = try SaveLegacySlot(data: data, headerTemplate: clearHeaderTemplate)
            guard slot.summary.version == 5, slot.metadata == Array(metadata.prefix(7)) else {
                throw ResourceError.rejected("legacy_slot_write_roundtrip_mismatch")
            }
            _ = try slot.decodeState()
        } else {
            try SaveEnvelope.verifySlotHeader(data, clearTemplate: clearHeaderTemplate, seed: seed)
            _ = try SaveEnvelope.decodeSlotState(data, seed: seed)
        }
        return (data, seed, expectedDestination)
    }

    static func currentSaveTiming() throws -> (days: Double, seed: UInt32) {
        let now = Date()
        let localSeconds = now.timeIntervalSince1970 + Double(TimeZone.current.secondsFromGMT(for: now))
        guard localSeconds.isFinite, localSeconds >= 0 else {
            throw ResourceError.rejected("save_local_time_outside_profile")
        }
        return (localSeconds / 86_400 + 25_569, UInt32(truncatingIfNeeded: Int64((localSeconds * 1000).rounded())))
    }
}
