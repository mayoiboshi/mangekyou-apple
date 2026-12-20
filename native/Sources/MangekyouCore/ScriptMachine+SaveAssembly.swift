import Foundation

extension ScriptMachine {
    /// Capture the actual V5 GlobalObjectWriter group in memory, independently
    /// of audio/scene suffix availability. The result remains nonpublishable
    /// until the complete ordered V5 state validates.
    package func captureLiveLegacyV5GlobalCalValCandidate() ->
        (probe: LegacyV5GlobalObjectCategoriesProbe, candidate: Data?) {
        var candidate: Data?
        let probe = SaveLegacyVariableArrays.GlobalObjectWriter.probeLiveGlobalObjectCategories(
            storage: storage, catalog: repositoryForPreparation?.catalog,
            repository: repositoryForPreparation, jpegEncoder: saveTextureJPEGEncoder,
            captureCombinedCandidate: { candidate = $0 })
        return (probe, candidate)
    }

    /// Generate and round-trip the V5 script-thread and reader prefix solely
    /// from the current suspended live state. No save slot supplies its bytes.
    package func encodeLiveLegacyV5ThreadAndReaderCandidate() throws -> (thread: Data, reader: Data) {
        let configuration = try SaveLegacyReader.encodeRuntimeConfiguration(
            textPrefix: storage.exceptTextPrefix, emptyLinePrefix: storage.noWordLineText,
            replacementsEnabled: !storage.replacementOrder.isEmpty)
        return try encodeLegacyTimedWaitThreadAndReader(readerOpaqueFields: configuration)
    }

    /// Concatenate only the live thread and reader sections, then continue with
    /// the normal V5 cursor until the first absent following section. This is
    /// diagnostic only and never fills a missing record with a placeholder.
    package func probeLiveLegacyV5ContinuousPrefix(thread: Data, reader: Data) -> String {
        guard thread.count <= SaveEnvelope.maxFileBytes,
              reader.count <= SaveEnvelope.maxFileBytes - thread.count else {
            return "unsupported:code=legacy_v5_contiguous_prefix_size"
        }
        let candidate = thread + reader
        do {
            let parsedThread = try SaveLegacyThread(state: thread)
            guard parsedThread.nextDecodedOffset == thread.count else {
                return "unsupported:code=legacy_v5_contiguous_thread_boundary"
            }
            let parsedReader = try SaveLegacyReader(state: candidate,
                                                    decodedOffset: parsedThread.nextDecodedOffset)
            guard parsedReader.nextDecodedOffset == candidate.count else {
                return "unsupported:code=legacy_v5_contiguous_reader_boundary"
            }
            do {
                let next = try SaveLegacyStatePrefix(state: candidate, after: parsedReader)
                return "verified:thread_bytes=\(thread.count):reader_bytes=\(reader.count):" +
                    "contiguous_bytes=\(candidate.count):reader_end=\(parsedReader.nextDecodedOffset):" +
                    "following_prefix_bytes=\(next.nextDecodedOffset - parsedReader.nextDecodedOffset)"
            } catch ResourceError.rejected(let issue) where issue == "truncated_legacy_state_prefix" {
                return "verified:thread_bytes=\(thread.count):reader_bytes=\(reader.count):" +
                    "contiguous_bytes=\(candidate.count):reader_end=\(parsedReader.nextDecodedOffset):" +
                    "first_missing=legacy_state_prefix.path_count:offset=\(parsedReader.nextDecodedOffset):" +
                    "required_bytes=4:available_bytes=0:issue=\(issue):donor_bytes=0"
            } catch ResourceError.rejected(let issue) {
                return "unsupported:code=\(issue)"
            } catch {
                return "unsupported:code=legacy_v5_contiguous_prefix_reader"
            }
        } catch ResourceError.rejected(let issue) {
            return "unsupported:code=\(issue)"
        } catch {
            return "unsupported:code=legacy_v5_contiguous_prefix_decode"
        }
    }

    /// Round-trip a donor-free Start prefix and its following V5 sections.
    /// The empty TImoPath list/raw flag are an inferred candidate from the
    /// fresh repository state and native GameThread reset, never a write seed.
    package func probeLiveLegacyV5StartToValIdxCandidate(
        thread: Data, reader: Data, directBank: Data, streamBank: Data,
        directCount: Int, streamCount: Int,
        globalProbe combinedProbe: LegacyV5GlobalObjectCategoriesProbe,
        combinedCalVal: Data?
    ) -> String {
        do {
            guard let repository = repositoryForPreparation,
                  repository.catalog.nativeResourceSearchPrefixCount == 0 else {
                throw ResourceError.rejected("legacy_live_path_prefix_source_unavailable")
            }
            // FUN_0053f6d1 dispatches TImoPath slot zero during GameThread reset;
            // FUN_0053a960 clears the list and stores zero at +0x20.
            let pathList = try SaveLegacyStatePrefix.encodePathListCandidate(paths: [], rawPathFlag: 0)
            let liveEntries = storage.dialogueLogEntries.map {
                SaveStatePrefix.DialogueLogEntry(speaker: $0.speaker, text: $0.text, voice: $0.voice,
                    extra: $0.extra, integerFields: $0.integerFields)
            }
            let dialogueRing = try SaveLegacyStatePrefix.encodeDialogueLogRingCandidate(entries: liveEntries)
            let ringReader = try SaveLegacyStatePrefix.readDialogueLogRingCandidate(state: dialogueRing)
            let decodedDialogue = try ringReader.decodedNewestEntries(in: dialogueRing)
            let expectedNewest = Array(liveEntries.suffix(256).reversed())
            let dialogueMatches = decodedDialogue.count == expectedNewest.count &&
                zip(decodedDialogue, expectedNewest).allSatisfy { left, right in
                    left.speaker == right.speaker && left.text == right.text && left.voice == right.voice &&
                        left.extra == right.extra && left.integerFields == right.integerFields
                }
            guard ringReader.nextDecodedOffset == dialogueRing.count, dialogueMatches else {
                throw ResourceError.rejected("legacy_live_dialogue_ring_roundtrip_mismatch")
            }

            var candidate = thread + reader
            let parsedThread = try SaveLegacyThread(state: candidate)
            guard parsedThread.nextDecodedOffset == thread.count else {
                throw ResourceError.rejected("legacy_live_start_thread_boundary")
            }
            let parsedReader = try SaveLegacyReader(state: candidate, decodedOffset: parsedThread.nextDecodedOffset)
            guard parsedReader.nextDecodedOffset == thread.count + reader.count else {
                throw ResourceError.rejected("legacy_live_start_reader_boundary")
            }
            candidate.append(pathList)
            candidate.append(dialogueRing)
            let prefix = try SaveLegacyStatePrefix(state: candidate, after: parsedReader)
            guard prefix.pathReferences.isEmpty, prefix.rawPathFlag == 0,
                  prefix.dialogueLogCount == min(liveEntries.count, 256),
                  prefix.nextDecodedOffset == candidate.count,
                  try prefix.decodedDialogueLog(in: candidate).enumerated().allSatisfy({ index, entry in
                      guard expectedNewest.indices.contains(index) else { return false }
                      let expected = expectedNewest[index]
                      return entry.speaker == expected.speaker && entry.text == expected.text &&
                          entry.voice == expected.voice && entry.extra == expected.extra &&
                          entry.integerFields == expected.integerFields
                  }) else {
                throw ResourceError.rejected("legacy_live_start_path_dialogue_prefix_mismatch")
            }

            candidate.append(directBank)
            candidate.append(streamBank)
            let audio = try SaveLegacyAudioBank(state: candidate, after: prefix,
                                                directCount: directCount, streamCount: streamCount)
            guard audio.directChannels.count == directCount, audio.streamChannels.count == streamCount,
                  audio.nextDecodedOffset == candidate.count else {
                throw ResourceError.rejected("legacy_live_audio_suffix_roundtrip_mismatch")
            }

            guard let cursor = storage.title03InitialCursor else {
                throw ResourceError.rejected("legacy_live_scene_suffix_cursor_missing")
            }
            let scene = cursor.encoded()
            candidate.append(scene)
            candidate.append(scene)
            let scenes = try SaveLegacyScenePair(state: candidate, after: audio)
            guard scenes.scenes.count == 2, scenes.nextDecodedOffset == candidate.count,
                  scenes.matchesInitialCursors(in: candidate, cursor: cursor) else {
                throw ResourceError.rejected("legacy_live_scene_suffix_roundtrip_mismatch")
            }

            let graphics = try SaveLegacyGraphicAndKeyState.title03GraphicsRecord(
                storage: storage, cursor: cursor, streamCount: streamCount,
                encodeCapture: { throw ResourceError.rejected("legacy_live_graphics_capture_not_available") })
            guard let systemKeys = try SaveLegacyGraphicAndKeyState.title03SystemKeyRecord(storage: storage) else {
                throw ResourceError.rejected("legacy_live_system_key_suffix_not_available")
            }
            candidate.append(graphics)
            candidate.append(systemKeys)
            let graphicsKeys = try SaveLegacyGraphicAndKeyState(state: candidate, after: scenes)
            guard graphicsKeys.nextDecodedOffset == candidate.count else {
                throw ResourceError.rejected("legacy_live_graphic_key_suffix_boundary")
            }

            guard storage.title03PresentationAtRest else {
                throw ResourceError.rejected("legacy_live_presentation_not_at_rest")
            }
            let presentation = try SaveLegacyPresentationState.title03AtRestRecord()
            let presentationStart = candidate.count
            candidate.append(presentation)

            guard combinedProbe.combinedGlobalGroup.status == .inferred, let combinedCalVal else {
                let issue = combinedProbe.combinedGlobalGroup.issueCode ?? "v5_global_combined_candidate_unavailable"
                throw ResourceError.rejected(issue)
            }
            let calVal = try SaveLegacyVariableArrays(state: combinedCalVal, at: 0)
            guard calVal.nextDecodedOffset == combinedCalVal.count else {
                throw ResourceError.rejected("legacy_live_calval_candidate_boundary")
            }
            let calValAndValIdx = try calVal.replacingIndexedLocalScalars(
                in: combinedCalVal, frames: storage.frames)
            let checkedVariables = try SaveLegacyVariableArrays(state: calValAndValIdx, at: 0)
            guard checkedVariables.nextDecodedOffset == calValAndValIdx.count,
                  checkedVariables.indexedGroups.count == storage.frames.count else {
                throw ResourceError.rejected("legacy_live_validx_candidate_boundary")
            }
            candidate.append(calValAndValIdx)

            let presentationReader = try SaveLegacyPresentationState(state: candidate, after: graphicsKeys)
            guard presentationReader.variableSectionOffset == presentationStart + presentation.count else {
                throw ResourceError.rejected("legacy_live_presentation_variable_offset_mismatch")
            }
            let variables = try SaveLegacyVariableArrays(state: candidate, at: presentationReader.variableSectionOffset)
            guard variables.nextDecodedOffset == candidate.count,
                  variables.indexedGroups.count == storage.frames.count else {
                throw ResourceError.rejected("legacy_live_variable_suffix_boundary")
            }
            // Re-run each existing reader from the beginning over the final
            // concatenated buffer so every reference is checked in final coordinates.
            let finalThread = try SaveLegacyThread(state: candidate)
            let finalReader = try SaveLegacyReader(state: candidate, decodedOffset: finalThread.nextDecodedOffset)
            let finalPrefix = try SaveLegacyStatePrefix(state: candidate, after: finalReader)
            let finalAudio = try SaveLegacyAudioBank(state: candidate, after: finalPrefix,
                directCount: directCount, streamCount: streamCount)
            let finalScenes = try SaveLegacyScenePair(state: candidate, after: finalAudio)
            let finalGraphicsKeys = try SaveLegacyGraphicAndKeyState(state: candidate, after: finalScenes)
            let finalPresentation = try SaveLegacyPresentationState(state: candidate, after: finalGraphicsKeys)
            let finalVariables = try SaveLegacyVariableArrays(
                state: candidate, at: finalPresentation.variableSectionOffset)
            guard finalThread.nextDecodedOffset == thread.count,
                  finalReader.nextDecodedOffset == thread.count + reader.count,
                  finalPrefix.pathReferences.isEmpty, finalPrefix.rawPathFlag == 0,
                  finalPrefix.dialogueLogCount == min(liveEntries.count, 256),
                  finalAudio.directChannels.count == directCount,
                  finalAudio.streamChannels.count == streamCount,
                  finalScenes.scenes.count == 2,
                  finalScenes.matchesInitialCursors(in: candidate, cursor: cursor),
                  finalGraphicsKeys.nextDecodedOffset == finalPresentation.camera.decodedOffset,
                  finalPresentation.variableSectionOffset == presentationStart + presentation.count,
                  finalVariables.nextDecodedOffset == candidate.count,
                  finalVariables.indexedGroups.count == storage.frames.count else {
                throw ResourceError.rejected("legacy_live_final_sequence_boundary_mismatch")
            }
            return "unified_candidate=inferred:reader_sequence=verified:path_list_count=0:path_flag=0:" +
                "path_prefix_source=static_reset_and_empty_live_repository:" +
                "path_prefix_bytes=\(pathList.count):thread_bytes=\(thread.count):reader_bytes=\(reader.count):" +
                "dialogue_entries=\(liveEntries.count):dialogue_ring_bytes=\(dialogueRing.count):" +
                "audio_direct_channels=\(directCount):" +
                "audio_direct_bytes=\(directBank.count):audio_stream_channels=\(streamCount):" +
                "audio_stream_bytes=\(streamBank.count):scene_records=2:scene_bytes=\(scene.count * 2):" +
                "graphics_key_bytes=\(graphics.count + systemKeys.count):presentation_bytes=\(presentation.count):" +
                "calval_records=\(calVal.globals.records.count):calval_bytes=\(combinedCalVal.count):" +
                "calval_header_opaque_bytes=12:validx_groups=\(variables.indexedGroups.count):" +
                "validx_bytes=\(calValAndValIdx.count - combinedCalVal.count):" +
                "variable_bytes=\(calValAndValIdx.count):candidate_bytes=\(candidate.count):" +
                "candidate_sha256=\(candidate.sha256Hex):next_unwritten=engine_fixed_1199_flash_unsupported"
        } catch ResourceError.rejected(let issue) {
            return "unified_candidate=unsupported:code=\(issue)"
        } catch {
            return "unified_candidate=unsupported:code=legacy_live_candidate_error"
        }
    }

    package func liveLegacyV5EngineSubsegmentObservations() -> [String] {
        var observations: [String] = []
        func record(_ name: String, _ status: String, _ data: Data? = nil) {
            let payload = data.map { ":bytes=\($0.count):sha256=\($0.sha256Hex)" } ?? ""
            observations.append("live_engine_\(name)=\(status)\(payload)")
        }
        func readANSIStrings(_ data: Data, count: Int) -> [String]? {
            var cursor = 0
            var values: [String] = []
            for _ in 0..<count {
                guard cursor <= data.count - 2 else { return nil }
                let length = Int(UInt16(littleEndian: data.withUnsafeBytes {
                    $0.loadUnaligned(fromByteOffset: cursor, as: UInt16.self)
                }))
                cursor += 2
                guard length <= data.count - cursor,
                      let value = String(data: data.subdata(in: cursor..<(cursor + length)), encoding: scriptCP932Encoding) else {
                    return nil
                }
                values.append(value)
                cursor += length
            }
            return cursor == data.count ? values : nil
        }
        let liveFileLogSlots = storage.legacyFileLogPathSlots
        let registeredFileLogPaths = storage.registeredFileLogPaths
        let fileLogLockSummary = storage.fileLogLocked.map { $0 ? "1" : "0" } ?? "unknown"
        let fileLogSlotPositions = liveFileLogSlots.map { slots in
            slots.indices.filter { !slots[$0].isEmpty }.map(String.init).joined(separator: ",")
        } ?? (storage.fileLogPaths.indices.map(String.init).joined(separator: ","))
        let fileLogShapeSummary = "slot_source=\(liveFileLogSlots == nil ? "ordered_path_list" : "legacy_slots"):" +
            "legacy_slot_count=\(liveFileLogSlots?.count ?? -1):dynamic_path_count=\(storage.fileLogPaths.count):" +
            "registered_path_count=\(registeredFileLogPaths.count):slot_positions=\(fileLogSlotPositions):" +
            "lock=\(fileLogLockSummary):history_entries=\(storage.fileLogValues.count)"
        if let fileLog = storage.legacyFileLogRegistration {
            do {
                let encoded = try fileLog.encoded()
                guard encoded.count == 1 + SaveLegacyEngineState.FileLogRegistration.slotCount *
                        SaveLegacyEngineState.FileLogRegistration.slotSize,
                      encoded[0] == (fileLog.locked ? 1 : 0) else {
                    throw ResourceError.rejected("legacy_file_log_candidate_shape")
                }
                guard try SaveLegacyEngineState.FileLogRegistration.decoded(from: encoded) == fileLog else {
                    throw ResourceError.rejected("legacy_file_log_candidate_roundtrip")
                }
                record("file_log_table", "verified:\(fileLogShapeSummary)", encoded)
            } catch {
                record("file_log_table", "unsupported:\(fileLogShapeSummary)")
            }
        } else if storage.registeredFileLogPaths.isEmpty, storage.fileLogLocked != true {
            record("file_log_table", "not_tested:no_live_registration:\(fileLogShapeSummary)")
        } else {
            record("file_log_table", "unsupported:live_registration_shape:\(fileLogShapeSummary)")
        }
        let fileLogCandidate: (registration: SaveLegacyEngineState.FileLogRegistration,
                               status: String, source: String)?
        if let slots = liveFileLogSlots, let locked = storage.fileLogLocked {
            fileLogCandidate = (.init(locked: locked, slots: slots), "verified", "live_legacy_slots")
        } else if liveFileLogSlots == nil, let locked = storage.fileLogLocked,
                  storage.fileLogPaths.count <= SaveLegacyEngineState.FileLogRegistration.slotCount {
            let slots = storage.fileLogPaths + Array(repeating: "",
                count: SaveLegacyEngineState.FileLogRegistration.slotCount - storage.fileLogPaths.count)
            fileLogCandidate = (.init(locked: locked, slots: slots), "inferred", "ordered_live_paths_packed")
        } else {
            fileLogCandidate = nil
        }
        if let fileLogCandidate {
            do {
                let encoded = try fileLogCandidate.registration.encoded()
                let decoded = try SaveLegacyEngineState.FileLogRegistration.decoded(from: encoded)
                guard decoded == fileLogCandidate.registration else {
                    throw ResourceError.rejected("legacy_file_log_candidate_roundtrip")
                }
                record("file_log_table_candidate",
                    "\(fileLogCandidate.status):source=\(fileLogCandidate.source):\(fileLogShapeSummary)", encoded)
            } catch {
                let code = String(describing: error).split(separator: ":", maxSplits: 1).first.map(String.init) ??
                    "legacy_file_log_candidate_error"
                record("file_log_table_candidate", "unsupported:code=\(code):\(fileLogShapeSummary)")
            }
        } else {
            record("file_log_table_candidate", "unsupported:live_state_incomplete:\(fileLogShapeSummary)")
        }
        do {
            guard storage.systemNameSlots.count <= 7 else {
                throw ResourceError.rejected("legacy_system_name_slot_count_outside_profile")
            }
            var names = Array(storage.systemNameSlots.prefix(7))
            if names.count < 7 { names.append(contentsOf: repeatElement("", count: 7 - names.count)) }
            names.append("")
            var encoded = Data()
            for name in names {
                let bytes = try encodeScriptCP932(name)
                guard let length = UInt16(exactly: bytes.count) else {
                    throw ResourceError.rejected("legacy_engine_name_write_bounds")
                }
                var little = length.littleEndian
                withUnsafeBytes(of: &little) { encoded.append(contentsOf: $0) }
                encoded.append(bytes)
            }
            guard readANSIStrings(encoded, count: 8) == names else {
                throw ResourceError.rejected("legacy_engine_name_candidate_roundtrip")
            }
            record("system_names", "verified:count=8", encoded)
        } catch {
            record("system_names", "unsupported:encoding_or_roundtrip")
        }
        if let lineTag = storage.lineLogLockTag {
            record("line_log_lock", "verified", Data([lineTag]))
        } else {
            record("line_log_lock", "unsupported:no_live_value")
        }
        if let frameName = storage.systemFrameEventName {
            var encoded = Data()
            var length = UInt16(frameName.count).littleEndian
            withUnsafeBytes(of: &length) { encoded.append(contentsOf: $0) }
            encoded.append(frameName)
            record("frame_event_name", "verified", encoded)
        } else {
            record("frame_event_name", "not_tested:absent")
        }
        // Native startup maps fixed-record +0x3c5 into its nested audio
        // configuration object (+0x48); the default passed there is 0xac44.
        // Stream-bank count is represented by the bank records, not this fixed
        // field. Keep its old diagnostic key as an explicit unsupported result
        // until the native audio-configuration semantics are fully mapped.
        record("fixed_stream_bank_count", "unsupported:offset_0x3c5_native_audio_config_parameter")
        var cameraFixed = Data()
        func appendWord(_ value: Int32, to data: inout Data) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        let priorities = storage.cameraPriorities ?? (0, 0)
        let motion = storage.cameraMotion ?? (0, 0)
        let textureFilter = storage.cameraTextureFilterKnown ? storage.cameraTextureFilter : 0
        appendWord(2, to: &cameraFixed)
        for value in [priorities.0, priorities.1, motion.0, motion.1] { appendWord(value, to: &cameraFixed) }
        cameraFixed.append(textureFilter)
        guard cameraFixed.count == 21 else {
            record("camera_fixed", "unsupported:shape")
            record("opaque_fixed_record", "unsupported:unmapped_1199_bytes")
            record("flash", "unsupported:no_live_storage_field")
            return observations
        }
        let readWord: (Int) -> Int32 = { offset in
            Int32(littleEndian: cameraFixed.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: offset, as: Int32.self)
            })
        }
        guard readWord(0) == 2, readWord(4) == priorities.0, readWord(8) == priorities.1,
              readWord(12) == motion.0, readWord(16) == motion.1,
              cameraFixed[20] == textureFilter else {
            record("camera_fixed", "unsupported:roundtrip")
            record("opaque_fixed_record", "unsupported:unmapped_1199_bytes")
            record("flash", "unsupported:no_live_storage_field")
            return observations
        }
        record("camera_fixed", "verified", cameraFixed)
        var rawMode = Data()
        appendWord(storage.cameraBlendMode ?? 0, to: &rawMode)
        record("camera_raw_mode", "verified", rawMode)
        let needsCameraState = storage.cameraInitialized || storage.cameraPlacementRequest != nil
        if needsCameraState {
            do {
                let easing = try storage.cameraEasingState.serializedRecord()
                let matrixPayload = try storage.cameraEasingState.serializedMatrixBufferCandidate()
                guard easing.count == 125, matrixPayload.count == 128 else {
                    throw ResourceError.rejected("legacy_camera_engine_candidate_shape")
                }
                record("camera_easing", "verified", easing)
                record("camera_matrix_payload", "verified", matrixPayload)
            } catch {
                record("camera_easing_matrix", "unsupported:live_state_unmapped")
            }
        } else {
            record("camera_easing_matrix", "not_tested:camera_not_initialized")
        }
        do {
            let color = storage.cameraColorState.serializedRecord()
            let restored = try ScriptStorage.CameraColorState.restored(from: color)
            guard restored == storage.cameraColorState else {
                throw ResourceError.rejected("legacy_camera_color_candidate_roundtrip")
            }
            record("camera_color", "verified", color)
        } catch {
            record("camera_color", "unsupported:roundtrip")
        }
        if LegacyV5GeneratorStateCandidate.supportsTGeneratorRequests(storage.cameraGeneratorRequests) {
            do {
                var records = Array(repeating: LegacyV5GeneratorStateCandidate.defaultCameraTGeneratorRecord, count: 4)
                for (index, request) in storage.cameraGeneratorRequests {
                    let bytes = try LegacyV5GeneratorStateCandidate.tGeneratorRecord(request)
                    let restored = try LegacyV5GeneratorStateCandidate.restoredTGeneratorRequest(from: bytes, index: index)
                    var normalizedArguments = request.arguments
                    if normalizedArguments.indices.contains(1) {
                        normalizedArguments[1] = request.nativeDuration
                    }
                    let argumentsMatch = restored?.arguments == normalizedArguments
                    let activeMatch = restored?.active == request.active
                    let clockMatch = restored?.currentTime == request.currentTime
                    let startMatch = restored?.startOffset == request.startOffset
                    guard bytes.count == 48, argumentsMatch, activeMatch, clockMatch, startMatch else {
                        let argumentCount = max(request.arguments.count, restored?.arguments.count ?? 0)
                        let mismatches = (0..<argumentCount).filter { slot in
                            request.arguments.indices.contains(slot) != (restored?.arguments.indices.contains(slot) ?? false) ||
                                (request.arguments.indices.contains(slot) && restored?.arguments.indices.contains(slot) == true &&
                                 request.arguments[slot] != restored?.arguments[slot])
                        }.map(String.init).joined(separator: ",")
                        throw ResourceError.rejected(
                            "legacy_camera_generator_candidate_roundtrip_slot_\(index)_record_bytes_\(bytes.count)_parsed_\(restored == nil ? 0 : 1)_arguments_\(argumentsMatch ? 1 : 0)_arg_indices_\(mismatches)_active_\(activeMatch ? 1 : 0)_clock_\(clockMatch ? 1 : 0)_start_\(startMatch ? 1 : 0)")
                    }
                    records[Int(index)] = bytes
                }
                let bank = records.reduce(into: Data()) { $0.append($1) }
                record("camera_generators", "verified:slots=4", bank)
            } catch {
                let code = String(describing: error).split(separator: ":", maxSplits: 1).first.map(String.init) ??
                    "roundtrip"
                record("camera_generators", "unsupported:code=\(code)")
            }
        } else {
            record("camera_generators", "unsupported:request_shape")
        }
        let filters = zip(storage.cameraGeneratorFilterRequests, storage.cameraGeneratorFilterStates)
            .compactMap { descriptor, state in state.map { (descriptor: descriptor, request: $0) } }
        if storage.cameraGeneratorFilterRequests.isEmpty, needsCameraState {
            record("camera_filter_list", "verified:empty", Data([0, 0]))
        } else if filters.count == storage.cameraGeneratorFilterRequests.count,
                  filters.count == storage.cameraGeneratorFilterStates.count,
                  LegacyV5GeneratorStateCandidate.supportsCameraGeneratorFilters(filters) {
            do {
                let descriptor = filters.map(\.descriptor).joined(separator: "\\")
                let text = try encodeScriptCP932(descriptor)
                guard let length = Int16(exactly: text.count) else {
                    throw ResourceError.rejected("legacy_camera_filter_descriptor_bounds")
                }
                var encoded = Data()
                var little = length.littleEndian
                withUnsafeBytes(of: &little) { encoded.append(contentsOf: $0) }
                encoded.append(text)
                for filter in filters { encoded.append(try LegacyV5GeneratorStateCandidate.tGeneratorRecord(filter.request)) }
                record("camera_filter_list", "verified:count=\(filters.count)", encoded)
            } catch {
                record("camera_filter_list", "unsupported:encoding")
            }
        } else {
            record("camera_filter_list", "unsupported:live_filter_state_unmapped")
        }
        record("opaque_fixed_record", "unsupported:unmapped_1199_bytes")
        record("flash", "unsupported:no_live_storage_field")
        return observations
    }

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

    private func requireLegacyV5TimedWaitWriterTailProfile(_ decoded: SaveLegacyDecodedState,
                                                           donorTemplate: SaveLegacyDecodedState? = nil,
                                                           validateCandidateState: Bool = true) throws {
        // The donor has already been parsed as a complete V5 state. Its live-state
        // coverage is checked only after the in-memory writer has assembled a candidate.
        guard validateCandidateState else { return }
        func allZero(_ reference: SaveReaderCursor.Reference) throws -> Bool {
            try reference.verifiedBytes(in: decoded.state).allSatisfy { $0 == 0 }
        }
        func versionedZero(_ reference: SaveReaderCursor.Reference, version: Int32) throws -> Bool {
            let bytes = try reference.verifiedBytes(in: decoded.state)
            guard bytes.count >= 4 else { return false }
            let observed = Int32(littleEndian: bytes.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: 0, as: Int32.self)
            })
            return observed == version && bytes.dropFirst(4).allSatisfy { $0 == 0 }
        }
        func cameraFixedFieldsMatchLiveState() throws -> Bool {
            let bytes = try decoded.engine.camera.fixedRecord.verifiedBytes(in: decoded.state)
            guard bytes.count == 21 else { return false }
            let version = Int32(littleEndian: bytes.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: 0, as: Int32.self)
            })
            guard version == 2 else { return false }
            func word(_ offset: Int) -> Int32 {
                bytes.withUnsafeBytes {
                    Int32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: Int32.self))
                }
            }
            let priorities = storage.cameraPriorities ?? (0, 0)
            let motion = storage.cameraMotion ?? (0, 0)
            let filter = storage.cameraTextureFilterKnown ? storage.cameraTextureFilter : 0
            return word(4) == priorities.0 && word(8) == priorities.1 &&
                word(12) == motion.0 && word(16) == motion.1 && bytes[20] == filter &&
                decoded.engine.camera.rawMode == (storage.cameraBlendMode ?? 0)
        }
        func cameraEasingRecordMatchesLiveState() throws -> Bool {
            guard storage.cameraInitialized || storage.cameraPlacementRequest != nil else { return true }
            return try decoded.engine.camera.easingRecord.verifiedBytes(in: decoded.state) ==
                storage.cameraEasingState.serializedRecord()
        }
        func cameraMatrixScalarsMatchLiveState() throws -> Bool {
            guard storage.cameraInitialized || storage.cameraPlacementRequest != nil else { return true }
            let bytes = try decoded.engine.camera.matrixRecord.verifiedBytes(in: decoded.state)
            guard bytes.count == 168, storage.cameraEasingState.current.count == 9 else { return false }
            let version = bytes.withUnsafeBytes {
                Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 0, as: Int32.self))
            }
            guard version == 1,
                  bytes.subdata(in: 40..<168) == (try storage.cameraEasingState.serializedMatrixBufferCandidate()) else {
                return false
            }
            return storage.cameraEasingState.current.enumerated().allSatisfy { pair in
                let (index, value) = pair
                return bytes.withUnsafeBytes {
                    UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 4 + index * 4, as: UInt32.self)) ==
                        value.bitPattern
                }
            }
        }
        func cameraColorRecordMatchesLiveState() throws -> Bool {
            try decoded.engine.camera.colorTransitionRecord.verifiedBytes(in: decoded.state) ==
                storage.cameraColorState.serializedRecord()
        }
        func cameraTransitionRecordsMatchLiveState() throws -> Bool {
            guard LegacyV5GeneratorStateCandidate.supportsTGeneratorRequests(storage.cameraGeneratorRequests) else {
                return false
            }
            var expected = Array(repeating: LegacyV5GeneratorStateCandidate.defaultCameraTGeneratorRecord, count: 4)
            for (index, request) in storage.cameraGeneratorRequests {
                expected[Int(index)] = try LegacyV5GeneratorStateCandidate.tGeneratorRecord(request)
            }
            let observed = try decoded.engine.camera.transitions.map { try $0.verifiedBytes(in: decoded.state) }
            return observed == expected
        }
        func cameraFilterListMatchesLiveState() throws -> Bool {
            guard storage.cameraGeneratorFilterRequests.count == storage.cameraGeneratorFilterStates.count else {
                return false
            }
            let filters = zip(storage.cameraGeneratorFilterRequests, storage.cameraGeneratorFilterStates)
                .compactMap { descriptor, state in
                    state.map { (descriptor: descriptor, request: $0) }
                }
            guard filters.count == storage.cameraGeneratorFilterRequests.count,
                  LegacyV5GeneratorStateCandidate.supportsCameraGeneratorFilters(filters),
                  try decoded.engine.camera.transitionList.cp932Text(in: decoded.state) ==
                    filters.map(\.descriptor).joined(separator: "\\"),
                  decoded.engine.camera.listedTransitions.count == filters.count else {
                return false
            }
            return try zip(decoded.engine.camera.listedTransitions, filters).allSatisfy { reference, filter in
                try reference.verifiedBytes(in: decoded.state) ==
                    LegacyV5GeneratorStateCandidate.tGeneratorRecord(filter.request)
            }
        }
        func blankSceneIssue(_ scene: SaveLegacyScenePair.Scene) throws -> String? {
            let fixed = try scene.fixedRecord.verifiedBytes(in: decoded.state)
            var defaultFixed = Data(repeating: 0, count: 0x12a8)
            // FUN_00514e94 clears instance+0x304..<+0x15ac, then stores 0x100
            // at instance+0x306. The serialized 0x12a8-byte fixed record starts at +0x304.
            defaultFixed.replaceSubrange(2..<6, with: [0x00, 0x01, 0x00, 0x00])
            defaultFixed[0xdf2] = 1
            defaultFixed[0xdf3] = 6
            guard fixed == defaultFixed else {
                let differingOffsets = fixed.indices.filter { fixed[$0] != defaultFixed[$0] }
                var offsetBytes = Data()
                for offset in differingOffsets {
                    offsetBytes.append(UInt8(truncatingIfNeeded: offset))
                    offsetBytes.append(UInt8(truncatingIfNeeded: offset >> 8))
                }
                let offsetPreview = differingOffsets.prefix(64).map { String($0, radix: 16) }
                    .joined(separator: ",")
                return "fixed_record:diff_count=\(differingOffsets.count):" +
                    "diff_offsets_hex=\(offsetPreview):" +
                    "diff_offsets_truncated=\(differingOffsets.count > 64 ? 1 : 0):" +
                    "diff_offsets_sha256=\(offsetBytes.sha256Hex)"
            }
            guard scene.drawGate == 0, scene.enableFlag == 0,
                  scene.opacity.current == 0, scene.opacity.start == 0, scene.opacity.target == 0,
                  scene.opacity.remainingTicks == 0, scene.opacity.duration == 0,
                  scene.placement.current.allSatisfy({ $0 == 0 }), scene.placement.start.allSatisfy({ $0 == 0 }),
                  scene.placement.target.allSatisfy({ $0 == 0 }), scene.placement.remainingTicks == 0,
                  scene.placement.duration == 0,
                  scene.inlineInputs.allSatisfy({ $0.length == 0 }), scene.names.allSatisfy({ $0.length == 0 }),
                  scene.capturedImages.allSatisfy({ $0 == nil }),
                  scene.layerImages.allSatisfy({ $0.name.length == 0 && $0.payload.length == 0 }),
                  scene.layerNameGroups.allSatisfy({ $0.allSatisfy({ $0.length == 0 }) }),
                  scene.transitionList.length == 0, scene.listedTransitionRecords.isEmpty else {
                return "scene_payload"
            }
            let flags = try scene.layerFlags.verifiedBytes(in: decoded.state)
            guard flags.allSatisfy({ $0 == 0 }) else { return "layer_flags" }
            for (index, transition) in scene.transitionRecords.enumerated() {
                guard try versionedZero(transition, version: 3) else { return "transition_\(index)" }
            }
            return nil
        }
        func liveTailIssue() -> String? {
            guard !storage.frames.isEmpty else { return "legacy_v5_live_call_stack_unavailable" }
            func hasOnlyDefaultParameters(_ frame: ScriptFrame) -> Bool {
                (frame.parameterCount == nil || frame.parameterCount == 0) &&
                    (frame.integerParameters == nil || frame.integerParameters == Array(repeating: 0, count: 16)) &&
                    (frame.stringParameters == nil || frame.stringParameters == Array(repeating: "", count: 16))
            }
            for frame in storage.frames where !frame.objectAliases.isEmpty || !frame.objectParameterNames.isEmpty ||
                !hasOnlyDefaultParameters(frame) || frame.savedReturnScalars != nil {
                return "legacy_v5_live_indexed_object_or_parameter_state_unwritten"
            }
              var liveSceneObjectHandles = Set(storage.images.keys)
              liveSceneObjectHandles.formUnion(storage.messages.keys)
              liveSceneObjectHandles.formUnion(storage.buttons)
              liveSceneObjectHandles.formUnion(storage.timers.keys)
              liveSceneObjectHandles.formUnion(storage.movies.keys)
              liveSceneObjectHandles.formUnion(storage.bars.keys)
              let globallyBoundObjectHandles = Set(storage.global.values.flatMap { binding in
                  binding.elements.compactMap { value -> UInt64? in
                      guard case .object(let handle) = value, handle != ScriptStorage.nullHandle else {
                          return nil
                      }
                      return handle
                  }
              })
              let unownedLiveSceneObjects = liveSceneObjectHandles.subtracting(globallyBoundObjectHandles)
              if !unownedLiveSceneObjects.isEmpty {
                  return "legacy_v5_live_scene_object_owner_not_global:count=\(unownedLiveSceneObjects.count)"
            }
              // CalVal objects are emitted and reparsed before this profile check.
              // The payload tag below must still match the registered native class.
              let unmappedSoundChannelCount = storage.soundChannels.keys.filter {
                  !ScriptStorage.isDirectSoundHandle($0) && !ScriptStorage.isStreamHandle($0)
              }.count
              if unmappedSoundChannelCount > 0 || storage.activeStreamFilterApplicationUnverified ||
                  storage.unknownStreamFieldsOnRestore {
                  return "legacy_v5_live_stream_audio_state_unwritten:" +
                      "unmapped_channels=\(unmappedSoundChannelCount):" +
                      "filter_application_unverified=\(storage.activeStreamFilterApplicationUnverified ? 1 : 0):" +
                      "unknown_stream_fields=\(storage.unknownStreamFieldsOnRestore ? 1 : 0)"
            }
              let placementUnwritten = storage.cameraPlacementRequest != nil &&
                  !storage.cameraEasingState.currentIsKnown
              let cameraGenerators = storage.cameraGeneratorRequests.values.sorted { $0.index < $1.index }
              let immediateCameraGenerators = cameraGenerators.count {
                  $0.arguments.count > 1 && $0.arguments[1] <= 0
              }
              let timedCameraGenerators = cameraGenerators.count {
                  $0.arguments.count > 1 && $0.arguments[1] > 0
              }
              let activeCameraGenerators = cameraGenerators.count(where: \.active)
              let cameraGeneratorSlots = cameraGenerators.map { String($0.index) }.joined(separator: ",")
              let cameraGeneratorsSupported = LegacyV5GeneratorStateCandidate.supportsTGeneratorRequests(
                  storage.cameraGeneratorRequests)
              let cameraMatrixBuffersSupported = storage.cameraEasingState.currentIsKnown &&
                  (try? storage.cameraEasingState.serializedMatrixBufferCandidate()) != nil
              let cameraMatrixBuffersUnwritten =
                  (storage.cameraInitialized || storage.cameraPlacementRequest != nil) &&
                  !cameraMatrixBuffersSupported
              let cameraGeneratorModes = Set(cameraGenerators.compactMap { $0.arguments.first })
                  .sorted().map(String.init).joined(separator: ",")
              let cameraGeneratorUnits = Set(cameraGenerators.compactMap { $0.arguments.count > 6 ? $0.arguments[6] : nil })
                  .sorted().map(String.init).joined(separator: ",")
              let cameraGeneratorEases = Set(cameraGenerators.compactMap { $0.arguments.count > 7 ? $0.arguments[7] : nil })
                  .sorted().map(String.init).joined(separator: ",")
              let cameraFilterPairs = zip(storage.cameraGeneratorFilterRequests,
                  storage.cameraGeneratorFilterStates).compactMap { descriptor, state in
                      state.map { (descriptor: descriptor, request: $0) }
                  }
              let cameraFiltersSupported =
                  storage.cameraGeneratorFilterRequests.count == storage.cameraGeneratorFilterStates.count &&
                  cameraFilterPairs.count == storage.cameraGeneratorFilterRequests.count &&
                  LegacyV5GeneratorStateCandidate.supportsCameraGeneratorFilters(cameraFilterPairs)
              let cameraFilterStateSummary = cameraFilterPairs.enumerated().map { index, filter in
                  "\(index)=\(Data(filter.descriptor.utf8).sha256Hex),\(filter.request.currentTime),\(filter.request.startOffset)," +
                      "\(filter.request.arguments.map(String.init).joined(separator: ",")),\(filter.request.active ? 1 : 0)"
              }.joined(separator: "|")
              if !cameraFiltersSupported || !cameraGeneratorsSupported ||
                  placementUnwritten ||
                  cameraMatrixBuffersUnwritten ||
                  !storage.serializedMemoryCheckpoints.isEmpty {
                  return "legacy_v5_live_camera_checkpoint_state_unwritten:" +
                      "generator_filters=\(storage.cameraGeneratorFilterRequests.count):" +
                      "generator_filter_states=\(storage.cameraGeneratorFilterStates.count):" +
                      "generator_filter_unmapped=\(cameraFiltersSupported ? 0 : 1):" +
                      "generator_filter_state_sha_clock_args_active=\(cameraFilterStateSummary):" +
                      "generator_requests=\(storage.cameraGeneratorRequests.count):" +
                      "generator_unmapped=\(cameraGeneratorsSupported ? 0 : 1):" +
                      "generator_slots=\(cameraGeneratorSlots):" +
                      "generator_immediate=\(immediateCameraGenerators):" +
                      "generator_timed=\(timedCameraGenerators):" +
                      "generator_active=\(activeCameraGenerators):" +
                      "generator_modes=\(cameraGeneratorModes):" +
                      "generator_units=\(cameraGeneratorUnits):" +
                      "generator_eases=\(cameraGeneratorEases):" +
                      "placement=\(placementUnwritten ? 1 : 0):" +
                      "color_duration=\(storage.cameraColorState.duration):" +
                      "color_elapsed=\(storage.cameraColorState.elapsed):" +
                      "initialized=\(storage.cameraInitialized ? 1 : 0):" +
                      "matrix_buffers_unmapped=\(cameraMatrixBuffersUnwritten ? 1 : 0):" +
                      "memory_checkpoints=\(storage.serializedMemoryCheckpoints.count):" +
                      "easing_selector=\(storage.cameraEasingState.selector):" +
                      "easing_elapsed=\(storage.cameraEasingState.elapsed):" +
                      "easing_duration=\(storage.cameraEasingState.duration):" +
                      "easing_channels=\(storage.cameraEasingState.current.count):" +
                      "easing_current_known=\(storage.cameraEasingState.currentIsKnown ? 1 : 0)"
            }
            return nil
        }

        if let issue = liveTailIssue() { throw ResourceError.rejected(issue) }
        let liveControlCount = storage.frames.reduce(0) { $0 + $1.controls.count }
        let savedActiveIfCount = decoded.thread.routines.reduce(0) { total, routine in
            total + routine.controlBlocks.count(where: { $0.runtimeState == 2 })
        }
        guard liveControlCount == savedActiveIfCount else {
            throw ResourceError.rejected("legacy_v5_active_if_control_candidate_mismatch")
        }
        if let donorTemplate {
            let donorScalarShapes = try donorTemplate.variables.globals.records.compactMap { record
                -> (UInt8, String, [Int32], Data)? in
                guard record.kind <= 1, record.rawObjectFlag == 0 else { return nil }
                return (record.kind, asciiLower(try record.descriptor.cp932Text(in: donorTemplate.state)),
                        record.dimensions, try record.fixedRecord.verifiedBytes(in: donorTemplate.state))
            }
            let donorNames = try Set(donorTemplate.variables.globals.records.map {
                Data(asciiLower(try $0.name.cp932Text(in: donorTemplate.state)).utf8)
            })
            let inferredScalarKeys = try decoded.variables.globals.records.compactMap { record -> Data? in
                guard record.kind <= 1,
                      let name = try? record.name.cp932Text(in: decoded.state) else { return nil }
                let key = Data(asciiLower(name).utf8)
                guard !donorNames.contains(key) else { return nil }
                let descriptor = asciiLower(try record.descriptor.cp932Text(in: decoded.state))
                let matchingHeaders = donorScalarShapes.filter {
                    $0.0 == record.kind && $0.1 == descriptor
                }
                let hasExactHeaderTemplate = matchingHeaders.contains { $0.2 == record.dimensions }
                let hasGenericHeaderTemplate = !matchingHeaders.isEmpty && matchingHeaders.allSatisfy { item in
                    let fixed = item.3
                    return fixed.count == 14 && fixed.prefix(8).allSatisfy({ $0 == 0 }) &&
                        fixed.dropFirst(10).allSatisfy({ $0 == 0 })
                }
                return hasExactHeaderTemplate || hasGenericHeaderTemplate ? nil : key
            }
            if !inferredScalarKeys.isEmpty {
                throw ResourceError.rejected(
                    "legacy_v5_new_global_scalar_shape_template_unverified:count=\(inferredScalarKeys.count):" +
                    "sha256=\(inferredScalarKeys.sorted { $0.lexicographicallyPrecedes($1) }.map(\.sha256Hex).joined(separator: ","))")
            }
        }
        let streamRecords = decoded.audioBanks.streamChannels
        if !streamRecords.isEmpty {
            let invalidRecord = try streamRecords.enumerated().first { _, channel in
                guard channel.rawVersion == 3, channel.strings.count == 2 else { return true }
                let fixed = try channel.fixedRecord.verifiedBytes(in: decoded.state)
                guard fixed.count == 0x521 else { return true }
                let curve = (0..<256).map { slot in
                    Float(bitPattern: UInt32(littleEndian: fixed.withUnsafeBytes {
                        $0.loadUnaligned(fromByteOffset: 0x91 + slot * 4, as: UInt32.self)
                    }))
                }
                return !curve.allSatisfy(\.isFinite)
            }
            if let invalidRecord {
                throw ResourceError.rejected("legacy_v5_stream_bank_candidate_shape_unverified:index=\(invalidRecord.offset)")
            }
            let liveModels = storage.soundChannels.compactMap { handle, channel
                -> (index: Int32, channel: ScriptStorage.SoundChannel)? in
                guard let index = ScriptStorage.streamChannelIndex(handle) else { return nil }
                return (index, channel)
            }
            let outsideBank = liveModels.filter { $0.index < 0 || Int($0.index) >= streamRecords.count }
            guard outsideBank.isEmpty else {
                throw ResourceError.rejected("legacy_v5_stream_bank_live_handle_outside_output_bank:count=\(outsideBank.count)")
            }
            guard !storage.unknownStreamFieldsOnRestore,
                  !storage.activeStreamFilterApplicationUnverified,
                  liveModels.allSatisfy({ $0.channel.requestedSourceNameKnown && $0.channel.filterRequestKnown &&
                      $0.channel.volumeFilterCandidate == nil && $0.channel.filterChainCandidateText == nil &&
                      $0.channel.v5PlayerFlagsKnown && $0.channel.v5PlayOptionsKnown &&
                      $0.channel.v5VolumeControlTailKnown && $0.channel.v5PanControlTailKnown &&
                      $0.channel.v5FourControlFieldsKnown && $0.channel.streamSampleValuesKnown }) else {
                throw ResourceError.rejected("legacy_v5_stream_bank_live_fields_uncovered")
            }
        }
        guard let liveLineLogLock = storage.lineLogLockTag, decoded.engine.rawFlag == liveLineLogLock else {
            throw ResourceError.rejected("legacy_v5_line_log_write_state_mismatch")
        }
        if let liveFileLog = storage.legacyFileLogRegistration {
            guard try decoded.engine.fileLogRegistration(in: decoded.state) == liveFileLog else {
                throw ResourceError.rejected("legacy_v5_file_log_write_state_mismatch")
            }
        } else {
            guard storage.fileLogLocked != true, storage.registeredFileLogPaths.isEmpty,
                  try allZero(decoded.engine.nameTable) else {
                throw ResourceError.rejected("legacy_v5_file_log_write_state_unavailable")
            }
        }
        if let cursor = storage.title03InitialCursor {
            guard decoded.scenes.matchesInitialCursors(in: decoded.state, cursor: cursor) else {
                throw ResourceError.rejected("legacy_v5_cursor_write_roundtrip_mismatch")
            }
        } else {
            for (index, scene) in decoded.scenes.scenes.enumerated() {
                if let issue = try blankSceneIssue(scene) {
                    throw ResourceError.rejected("legacy_v5_scene_state_write_unimplemented:index_\(index):\(issue)")
                }
            }
        }
        if storage.title03GraphicsKnown {
            guard decoded.graphicsKeys.graphics.version == 3 else {
                throw ResourceError.rejected("legacy_graphics_write_version_mismatch")
            }
        } else {
            if let issue = try blankSceneIssue(decoded.graphicsKeys.graphics.scene) {
                throw ResourceError.rejected("legacy_v5_scene_state_write_unimplemented:index_2:\(issue)")
            }
            guard decoded.graphicsKeys.graphics.version == 0, decoded.graphicsKeys.graphics.mode == 0,
                  decoded.graphicsKeys.graphics.captures.allSatisfy({ $0 == nil }) else {
                throw ResourceError.rejected("legacy_v5_graphics_state_write_unimplemented")
            }
        }
        if storage.title03SystemKeyOrder != nil {
            guard decoded.graphicsKeys.systemKeys.version == 1 else {
                throw ResourceError.rejected("legacy_system_key_write_version_mismatch")
            }
        } else {
            guard decoded.graphicsKeys.systemKeys.version == 0, decoded.graphicsKeys.systemKeys.rawFlag == 0,
                  decoded.graphicsKeys.systemKeys.bindings.isEmpty, decoded.graphicsKeys.systemKeys.gestures.isEmpty,
                  decoded.graphicsKeys.systemKeys.rawGestureState == nil else {
                throw ResourceError.rejected("legacy_v5_system_key_state_write_unimplemented")
            }
        }
        if storage.title03PresentationAtRest {
            guard try decoded.presentation.bytes(in: decoded.state) ==
                SaveLegacyPresentationState.title03AtRestRecord() else {
                throw ResourceError.rejected("legacy_presentation_write_state_mismatch")
            }
        } else {
            guard try allZero(decoded.presentation.camera), decoded.presentation.movie.marker == nil,
                  decoded.presentation.movie.version == 0, decoded.presentation.movie.filename.length == 0,
                  try allZero(decoded.presentation.movie.fixedRecord),
                  decoded.presentation.textDialog.strings.allSatisfy({ $0.length == 0 }),
                  decoded.presentation.textDialog.integerField == 0 else {
                throw ResourceError.rejected("legacy_v5_presentation_state_write_unimplemented")
            }
        }
        guard try decoded.engine.optionalName?.verifiedBytes(in: decoded.state) == storage.systemFrameEventName else {
            throw ResourceError.rejected("legacy_v5_frame_event_state_write_unimplemented")
        }
        guard decoded.engine.checkpoints.isEmpty,
              try allZero(decoded.engine.flash),
              try cameraFixedFieldsMatchLiveState(),
              try cameraEasingRecordMatchesLiveState(),
              try cameraMatrixScalarsMatchLiveState(),
              try cameraColorRecordMatchesLiveState(),
              try cameraFilterListMatchesLiveState(),
              decoded.engine.camera.colorTransitionRecord.length == 28 else {
            throw ResourceError.rejected("legacy_v5_engine_camera_state_write_unimplemented")
        }
        guard try cameraTransitionRecordsMatchLiveState() else {
            throw ResourceError.rejected("legacy_v5_engine_camera_transition_write_unimplemented")
        }
        let engine = try decoded.engine.fixedRecord.verifiedBytes(in: decoded.state)
        var blankEngine = Data(repeating: 0, count: 0x4af)
        blankEngine[0x3af] = storage.systemFrameEventName == nil ? 0 : 1
        blankEngine[0x3b0] = 5
        guard engine == blankEngine else {
            throw ResourceError.rejected("legacy_v5_engine_tail_write_unimplemented")
        }
          for record in decoded.variables.globals.records {
              guard case .objects(let objects) = record.values else { continue }
              let type = try asciiLower(record.descriptor.cp932Text(in: decoded.state))
              guard objects.allSatisfy({ object in
                  SaveLegacyVariableArrays.supportsTimedWaitWriterPayload(
                      object.payload, rawObjectFlag: record.rawObjectFlag, type: type)
              }) else {
                  throw ResourceError.rejected("legacy_v5_owned_object_payload_write_unimplemented")
              }
        }
    }

    /// Build an experimental slot in memory from a validated timed-wait snapshot.
    package func encodeTimedWaitResearchSlot(template: Data, positions: [Int32: Int32],
                                             streamPans: [Int32: SavedStreamPanSample] = [:],
                                             streamVolumes: [Int32: SavedDelayedVolumeSample] = [:],
                                             streamCurrentVolumes: [Int32: Int32] = [:],
                                             streamRepeats: [Int32: SavedFiniteRepeatSample] = [:],
                                             displaySurfaces: [Int: Data] = [:],
                                             metadata: [String], thumbnail: Data, savedDays: Double,
                                             seed: UInt32? = nil, headerVerification: Data? = nil,
                                             packedCodec: UInt32? = nil, clearHeaderTemplate: Data? = nil,
                                             headerSeed: UInt32? = nil,
                                             channelCount: Int? = nil,
                                             legacyDirectChannelCount: Int? = nil,
                                             legacyStreamChannelCount: Int? = nil,
                                             legacyOutputStreamChannelCount: Int? = nil) throws -> Data {
        if let clearHeaderTemplate, clearHeaderTemplate.count == 32 {
            guard metadata.count == 8, metadata[7].isEmpty,
                  let legacySeed = headerSeed ?? seed,
                  let legacyDirectChannelCount, let legacyStreamChannelCount else {
                throw ResourceError.rejected("legacy_slot_write_header_template_seed_required")
            }
            let donor = try SaveLegacyDecodedState(state: template,
                directChannelCount: legacyDirectChannelCount, streamChannelCount: legacyStreamChannelCount)
            // Verify the donor's structural profile first. Validate live-state
            // coverage after assembling the candidate so unsupported live sections
            // cannot mask the next serializer boundary. No bytes are published
            // before the second full profile check succeeds.
            try requireLegacyV5TimedWaitWriterTailProfile(donor, validateCandidateState: false)
            let readerOpaqueFields = try donor.reader.opaqueFixedFields.verifiedBytes(in: donor.state)
            let outputStreamCount = legacyOutputStreamChannelCount ?? legacyStreamBankOutputChannelCount
            let candidate = try assembleLegacyTimedWaitTemplateCandidate(from: donor,
                readerOpaqueFields: readerOpaqueFields, updateDirectAudio: true,
                streamPositions: positions, streamPans: streamPans,
                streamCurrentVolumes: streamCurrentVolumes,
                streamRepeats: streamRepeats,
                targetStreamChannelCount: outputStreamCount)
            try requireLegacyV5TimedWaitWriterTailProfile(candidate, donorTemplate: donor)
            do {
                let data = try SaveLegacySlot.encode(state: candidate.state, thumbnail: thumbnail,
                    metadata: Array(metadata.prefix(7)), savedLocalDays: savedDays,
                    headerTemplate: clearHeaderTemplate, seed: legacySeed)
                let checked = try SaveLegacySlot(data: data, headerTemplate: clearHeaderTemplate)
                guard checked.metadata == Array(metadata.prefix(7)), try checked.decodeState() == candidate.state else {
                    throw ResourceError.rejected("legacy_slot_write_roundtrip_mismatch")
                }
                _ = try SaveLegacyDecodedState(slot: checked,
                    directChannelCount: candidate.audioBanks.directChannels.count,
                    streamChannelCount: candidate.audioBanks.streamChannels.count)
                return data
            } catch {
                throw ResourceError.rejected("legacy_slot_state_writer_outside_profile: \(error)")
            }
        }
        let state = try assembleTimedWaitResearchState(template: template, positions: positions, streamPans: streamPans,
            streamVolumes: streamVolumes, streamRepeats: streamRepeats, displaySurfaces: displaySurfaces,
            channelCount: channelCount)
        return try SaveEnvelope.encodeSlot(state: state, metadata: metadata, thumbnail: thumbnail,
                                           savedDays: savedDays, seed: seed, headerVerification: headerVerification,
                                           packedCodec: packedCodec, clearHeaderTemplate: clearHeaderTemplate,
                                           headerSeed: headerSeed)
    }

    /// Research-only assembly against a parsed donor. Host captures can
    /// replace embedded surfaces. Other image state remains template data.
    package func assembleTimedWaitResearchState(template: Data, positions: [Int32: Int32],
                                                streamPans: [Int32: SavedStreamPanSample] = [:],
                                                streamVolumes: [Int32: SavedDelayedVolumeSample] = [:],
                                                streamRepeats: [Int32: SavedFiniteRepeatSample] = [:],
                                                displaySurfaces: [Int: Data] = [:],
                                                channelCount: Int? = nil) throws -> Data {
        guard template.count <= SaveEnvelope.maxFileBytes else {
            throw ResourceError.rejected("save_research_template_size_limit")
        }
        let originalReader = try SaveReaderCursor(threadState: template)
        let originalPrefix = try SaveStatePrefix(state: template, after: originalReader)
        let opaqueStart = originalReader.decodedOffset + 13
        let opaqueFields = Data(template[(template.startIndex + opaqueStart)..<(template.startIndex + opaqueStart + 64)])
        let thread = try encodeTimedWaitThread(readerOpaqueFields: opaqueFields, allowsIndexedLocals: true)
        try validateTimedWaitReturnCursors(thread)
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
        let originalGlobalEnd = try SaveVariableArrays.readCalVal(state: logUpdated, at: originalCalVal).nextDecodedOffset
        _ = try SaveVariableArrays.encodeIndexedLocals(in: logUpdated, at: originalGlobalEnd,
            frames: storage.frames, liveStorage: storage)
        let globalTemplate = Data(logUpdated[(logUpdated.startIndex + originalCalVal)..<(logUpdated.startIndex + originalGlobalEnd)])
        _ = try encodeTimedWaitGlobals(template: globalTemplate)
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
        let globalEnd = try SaveVariableArrays.readCalVal(state: updated, at: calVal).nextDecodedOffset
        let indexed = try SaveVariableArrays.encodeIndexedLocals(in: updated, at: globalEnd,
            frames: storage.frames, liveStorage: storage)
        func span(_ start: Int, _ end: Int) -> Data {
            Data(updated[(updated.startIndex + start)..<(updated.startIndex + end)])
        }
        let globals = try encodeTimedWaitGlobals(template: span(calVal, globalEnd)) + indexed.bytes
        let tail = try encodeTimedWaitSystemFields(template: span(indexed.end, updated.count))
        let middle = span(originalReader.nextDecodedOffset, calVal)
        guard thread.count + middle.count + globals.count + tail.count <= SaveEnvelope.maxFileBytes else {
            throw ResourceError.rejected("save_research_state_size_limit")
        }
        let state = thread + middle + globals + tail
        let reader = try SaveReaderCursor(threadState: state)
        let prefix = try SaveStatePrefix(state: state, after: reader)
        let rebuiltCalVal = try prefix.locateCalVal(in: state)
        let rebuiltArrays = try SaveVariableArrays.inspectCalVal(state: state, at: rebuiltCalVal)
        let rebuiltEngine = rebuiltArrays.indexed.nextDecodedOffset ?? rebuiltArrays.nextDecodedOffset
        guard reader.nextDecodedOffset == thread.count, rebuiltCalVal == thread.count + middle.count,
              rebuiltEngine == rebuiltCalVal + globals.count,
              try SaveEngineState(state: state, at: rebuiltEngine).status == .verified else {
            throw ResourceError.rejected("save_research_state_section_boundary")
        }
        return state
    }
}
