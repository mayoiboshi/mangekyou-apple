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
        // The next window must apply stored display overrides even when this window already did.
        let hasDisplayOverrides = !storage.configDisplayOverrides.isEmpty
        let needsDisplayHostUpdate = hasDisplayOverrides || storage.configDisplayRefreshRequested
        let overlay = ResearchConfigurationOverlay(schemaVersion: 1, baseConfigurationSHA256: sha,
            messageValues: storage.configMessageOverrides, messageAlphaNeedsRendering: storage.configMessageAlphaNeedsRendering,
            displayValues: hasDisplayOverrides ? storage.configDisplayOverrides : nil,
            displayNeedsHostUpdate: needsDisplayHostUpdate ? true : nil,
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
        try restoreDesktopConfiguration(from: directory)
    }

    package mutating func restoreDesktopConfiguration(from directory: SafeDirectory) throws -> String? {
        guard let bytes = try directory.readIfPresent("Configuration.json", limit: 64 * 1024) else { return nil }
        try applyResearchConfigurationOverlay(bytes)
        return bytes.sha256Hex
    }

    public mutating func finishFourthTitleConfiguration(_ task: ScriptMachine, in directory: SafeDirectory,
                                                        expectedSHA256: String?) throws -> String {
        try finishDesktopConfiguration(task, in: directory, expectedSHA256: expectedSHA256)
    }

    package mutating func finishDesktopConfiguration(_ task: ScriptMachine, in directory: SafeDirectory,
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

    func makeV11TimedWaitSaveTemplate() throws -> Data {
        let camera = try storage.v11Camera.encoded(at: storage.visualTicks, priorities: storage.cameraPriorities,
            movement: storage.cameraMotion, textureFilter: storage.cameraTextureFilter,
            blend: storage.cameraBlendMode, usesDefaultRandomTable: usesDefaultCameraRandomTable)
        let thread = try encodeTimedWaitThread(readerOpaqueFields: Data(repeating: 0, count: 64),
                                               allowsIndexedLocals: true, slotHeaderVersion: 11)
        return try TimedWaitSaveTemplate.emptyState(thread: thread, v11Camera: camera)
    }

    mutating func prepareTimedWaitSlotCandidate(_ name: String, metadata: [String],
                                                        streamPositions: [Int32: Int32],
                                                        streamSeeks: [Int32: SavedStreamSeekSample] = [:],
                                                        streamPans: [Int32: SavedStreamPanSample],
                                                        streamVolumes: [Int32: SavedDelayedVolumeSample],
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
        recordK07ChromaBoundary("save")
        guard let directory = saveDirectory else { throw ResourceError.rejected("save_write_directory_unavailable") }
        if systemTaskEntryLabel.map(asciiLower) == "@@!save" {
            recordResearchGeneratorSaveBoundary()
        }
        if let saveImageFilterValidator {
            _ = try storage.validateSavedImageFilters(saveImageFilterValidator,
                videoProfiles: researchVideoSaveProfiles, resourceIdentity: saveImageResourceIdentityValidator)
        } else if storage.images.values.contains(where: { !$0.filterOverrides.isEmpty }) {
            throw ResourceError.rejected("save_image_filter_rendering_unverified")
        }
        guard metadata.count == 8, metadata[7].isEmpty else {
            throw ResourceError.rejected("save_write_metadata_outside_profile")
        }
        guard let clearHeaderTemplate = saveHeaderTemplate else {
            throw ResourceError.rejected("save_write_header_template_unavailable")
        }
        let v11Template = try saveWriteHeaderVersion == 11 ? makeV11TimedWaitSaveTemplate() : nil
        let entry = try directory.entries().first { $0.name == name }
        let stateTemplate: Data
        let thumbnail: Data
        let expectedDestination: SafeDirectory.AtomicDestinationExpectation
        let indexedSource = saveSources[Data(asciiLower(name).utf8)]
        if let entry {
            guard case .regular = entry.kind else {
                throw ResourceError.rejected("save_slot_target_not_regular")
            }
            let existing = try directory.read(name, limit: SaveEnvelope.maxFileBytes)
            let envelope = try SaveEnvelope(existing)
            guard let slot = envelope.slot else {
                throw ResourceError.rejected("save_slot_required")
            }
            guard v11Template == nil ? slot.headerVersion <= 10 : slot.headerVersion == 11 else {
                throw ResourceError.rejected("save_slot_overwrite_version_unsupported")
            }
            guard let indexedSource, indexedSource.name == name,
                  indexedSource.sha256 == existing.sha256Hex else {
                throw ResourceError.rejected("save_slot_changed_since_inventory")
            }
            expectedDestination = .sha256(indexedSource.sha256)
            let existingSeed = indexedSource.verifyHeader
                ? try SaveEnvelope.validatedSlotSeed(existing, clearTemplate: clearHeaderTemplate)
                : nil
            if let v11Template {
                guard existingSeed != nil else { throw ResourceError.rejected("save_v11_overwrite_unverified_header") }
                stateTemplate = v11Template
            } else {
                stateTemplate = try SaveEnvelope.decodeSlotState(existing, seed: existingSeed)
            }
            let thumbStart = slot.thumbnail.offset
            thumbnail = suppliedThumbnail ?? Data(existing[thumbStart..<(thumbStart + slot.thumbnail.length)])
        } else {
            guard indexedSource == nil, try !storage.containsSessionSave(name) else {
                throw ResourceError.rejected("save_slot_changed_since_inventory")
            }
            expectedDestination = .absent
            if let v11Template {
                stateTemplate = v11Template
            } else {
                let thread = try encodeTimedWaitThread(readerOpaqueFields: Data(repeating: 0, count: 64),
                                                       allowsIndexedLocals: true)
                stateTemplate = try TimedWaitSaveTemplate.emptyState(thread: thread)
            }
            thumbnail = suppliedThumbnail ?? Data()
        }
        guard thumbnail.count <= 1024 * 1024,
              thumbnail.isEmpty || InventoryScanner.signature(thumbnail) == "JPEG" else {
            throw ResourceError.rejected("save_thumbnail_requires_bounded_jpeg")
        }
        storage.systemNameSlots = Array(metadata.prefix(7))

        let timing = try Self.currentSaveTiming()
        let seed = timing.seed
        let data = try encodeTimedWaitResearchSlot(template: stateTemplate,
            positions: streamPositions, streamSeeks: streamSeeks, streamPans: streamPans, streamVolumes: streamVolumes,
            streamRepeats: streamRepeats,
            displaySurfaces: displaySurfaces,
            metadata: metadata, thumbnail: thumbnail, savedDays: timing.days,
            seed: seed, packedCodec: 1, clearHeaderTemplate: clearHeaderTemplate,
            headerSeed: seed, channelCount: Self.streamSaveChannelCount,
            slotHeaderVersion: saveWriteHeaderVersion)
        try SaveEnvelope.verifySlotHeader(data, clearTemplate: clearHeaderTemplate, seed: seed)
        _ = try SaveEnvelope.decodeSlotState(data, seed: seed)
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
