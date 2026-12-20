import Foundation

extension ScriptMachine {
    package func encodeTimedWaitStreams(template: Data, positions: [Int32: Int32],
                                        streamPans: [Int32: SavedStreamPanSample] = [:],
                                        streamVolumes: [Int32: SavedDelayedVolumeSample] = [:],
                                        streamRepeats: [Int32: SavedFiniteRepeatSample] = [:],
                                        channelCount: Int? = nil) throws -> Data {
        guard liveSaveWait != nil, let catalog = repositoryForPreparation?.catalog else {
            throw ResourceError.rejected("save_streams_live_wait_outside_profile")
        }
        let reader = try SaveReaderCursor(threadState: template)
        let prefix = try SaveStatePrefix(state: template, after: reader)
        return try prefix.replacingLiveStreams(in: template, storage: storage, catalog: catalog,
                                               positions: positions, streamPans: streamPans, streamVolumes: streamVolumes,
                                               streamRepeats: streamRepeats,
                                               channelCount: channelCount)
    }

    /// Build an experimental slot in memory from a validated timed-wait snapshot.
    package func encodeTimedWaitResearchSlot(template: Data, positions: [Int32: Int32],
                                             streamPans: [Int32: SavedStreamPanSample] = [:],
                                             streamVolumes: [Int32: SavedDelayedVolumeSample] = [:],
                                             streamRepeats: [Int32: SavedFiniteRepeatSample] = [:],
                                             displaySurfaces: [Int: Data] = [:],
                                             metadata: [String], thumbnail: Data, savedDays: Double,
                                             seed: UInt32? = nil, headerVerification: Data? = nil,
                                             packedCodec: UInt32? = nil, clearHeaderTemplate: Data? = nil,
                                             headerSeed: UInt32? = nil,
                                             channelCount: Int? = nil,
                                             slotHeaderVersion: Int32 = 10) throws -> Data {
        let state = try assembleTimedWaitResearchState(template: template, positions: positions, streamPans: streamPans,
                                                      streamVolumes: streamVolumes, streamRepeats: streamRepeats,
                                                      displaySurfaces: displaySurfaces,
                                                      channelCount: channelCount,
                                                      slotHeaderVersion: slotHeaderVersion)
        return try SaveEnvelope.encodeSlot(state: state, metadata: metadata, thumbnail: thumbnail,
                                           savedDays: savedDays, seed: seed, headerVerification: headerVerification,
                                           packedCodec: packedCodec, clearHeaderTemplate: clearHeaderTemplate,
                                           headerSeed: headerSeed, headerVersion: slotHeaderVersion)
    }

    /// Research-only assembly against a parsed donor. Host captures can
    /// replace embedded surfaces. Other image state remains template data.
    package func assembleTimedWaitResearchState(template: Data, positions: [Int32: Int32],
                                                streamPans: [Int32: SavedStreamPanSample] = [:],
                                                streamVolumes: [Int32: SavedDelayedVolumeSample] = [:],
                                                streamRepeats: [Int32: SavedFiniteRepeatSample] = [:],
                                                displaySurfaces: [Int: Data] = [:],
                                                channelCount: Int? = nil,
                                                slotHeaderVersion: Int32 = 10) throws -> Data {
        guard template.count <= SaveEnvelope.maxFileBytes else {
            throw ResourceError.rejected("save_research_template_size_limit")
        }
        let originalReader = try SaveReaderCursor(threadState: template)
        let originalPrefix = try SaveStatePrefix(state: template, after: originalReader)
        let opaqueStart = originalReader.decodedOffset + 13
        let opaqueFields = Data(template[(template.startIndex + opaqueStart)..<(template.startIndex + opaqueStart + 64)])
        let thread = try encodeTimedWaitThread(readerOpaqueFields: opaqueFields, allowsIndexedLocals: true,
                                              slotHeaderVersion: slotHeaderVersion)
        try validateTimedWaitReturnCursors(thread, slotHeaderVersion: slotHeaderVersion)
        let logEntries = storage.dialogueLogEntries.map {
            SaveStatePrefix.DialogueLogEntry(speaker: $0.speaker, text: $0.text, voice: $0.voice,
                                             extra: $0.extra, integerFields: $0.integerFields)
        }
        let logUpdated = try originalPrefix.replacingDialogueLog(in: template, entries: logEntries)
        let logUpdatedPrefix = try SaveStatePrefix(state: logUpdated, after: originalReader)
        if channelCount == nil { try SaveStatePrefix.validateNoLiveDirectSounds(storage) }
        // Check the live call-frame variable representation before audio: an
        // audio mismatch must not hide an independently unsupported frame.
        let originalCalVal = try logUpdatedPrefix.locateCalVal(in: logUpdated)
        let originalGlobalEnd = try SaveVariableArrays.readCalVal(state: logUpdated, at: originalCalVal,
                                                                  slotHeaderVersion: slotHeaderVersion).nextDecodedOffset
        _ = try SaveVariableArrays.encodeIndexedLocals(in: logUpdated, at: originalGlobalEnd,
            frames: storage.frames, liveStorage: storage, slotHeaderVersion: slotHeaderVersion)
        let globalTemplate = Data(logUpdated[(logUpdated.startIndex + originalCalVal)..<(logUpdated.startIndex + originalGlobalEnd)])
        _ = try encodeTimedWaitGlobals(template: globalTemplate, slotHeaderVersion: slotHeaderVersion)
        let directUpdated: Data
        if channelCount != nil {
            guard let repository = repositoryForPreparation else { throw ResourceError.rejected("saved_direct_write_catalog_required") }
            directUpdated = try logUpdatedPrefix.replacingLiveDirectBank(in: logUpdated, storage: storage,
                                                                         catalog: repository.catalog)
        } else {
            directUpdated = logUpdated
        }
        let audio = try encodeTimedWaitStreams(template: directUpdated, positions: positions, streamPans: streamPans,
                                               streamVolumes: streamVolumes, streamRepeats: streamRepeats,
                                               channelCount: channelCount)
        let audioReader = try SaveReaderCursor(threadState: audio)
        guard audioReader.nextDecodedOffset == originalReader.nextDecodedOffset else {
            throw ResourceError.rejected("save_audio_thread_boundary_changed")
        }
        let audioPrefix = try SaveStatePrefix(state: audio, after: audioReader)
        var updated = channelCount == nil ? audioPrefix.bypassingDonorDirectReloads(in: audio) : audio
        for (index, payload) in displaySurfaces.sorted(by: { $0.key < $1.key }) {
            updated = try audioPrefix.replacingDisplaySurface(in: updated, index: index, payload: payload)
        }
        let calVal = try audioPrefix.locateCalVal(in: updated)
        let globalEnd = try SaveVariableArrays.readCalVal(state: updated, at: calVal,
                                                          slotHeaderVersion: slotHeaderVersion).nextDecodedOffset
        let indexed = try SaveVariableArrays.encodeIndexedLocals(in: updated, at: globalEnd,
            frames: storage.frames, liveStorage: storage, slotHeaderVersion: slotHeaderVersion)
        func span(_ start: Int, _ end: Int) -> Data {
            Data(updated[(updated.startIndex + start)..<(updated.startIndex + end)])
        }
        let globals = try encodeTimedWaitGlobals(template: span(calVal, globalEnd),
                                                 slotHeaderVersion: slotHeaderVersion) + indexed.bytes
        let tail = try encodeTimedWaitSystemFields(template: span(indexed.end, updated.count),
                                                    slotHeaderVersion: slotHeaderVersion)
        let middle = span(originalReader.nextDecodedOffset, calVal)
        guard thread.count + middle.count + globals.count + tail.count <= SaveEnvelope.maxFileBytes else {
            throw ResourceError.rejected("save_research_state_size_limit")
        }
        let state = thread + middle + globals + tail
        let reader = try SaveReaderCursor(threadState: state)
        let prefix = try SaveStatePrefix(state: state, after: reader)
        let rebuiltCalVal = try prefix.locateCalVal(in: state)
        let rebuiltArrays = try SaveVariableArrays.inspectCalVal(state: state, at: rebuiltCalVal,
                                                                 slotHeaderVersion: slotHeaderVersion)
        let rebuiltEngine = rebuiltArrays.indexed.nextDecodedOffset ?? rebuiltArrays.nextDecodedOffset
        guard reader.nextDecodedOffset == thread.count, rebuiltCalVal == thread.count + middle.count,
              rebuiltEngine == rebuiltCalVal + globals.count,
              try SaveEngineState(state: state, at: rebuiltEngine, slotHeaderVersion: slotHeaderVersion).status == .verified else {
            throw ResourceError.rejected("save_research_state_section_boundary")
        }
        return state
    }
}
