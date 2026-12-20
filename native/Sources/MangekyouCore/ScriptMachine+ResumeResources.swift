import Foundation

extension ScriptMachine {
    mutating func inspectSavedDisplay(_ input: ResumeInput, step: inout ScriptStep) throws
        -> (SaveStatePrefix.DisplaySummary, Int) {
        let cursor = input.cursor
        let slot = input.slot
        let state = input.state
        let prefix = try SaveStatePrefix(state: state, after: cursor)
        saveResumeBoundary?.statePrefix = prefix
        if slot.headerVersion == 11, var isolatedRepository = step.repository {
            let paths = try prefix.pathReferences.map { try $0.utf16Text(in: state) }
            try isolatedRepository.restoreSavedSearchPaths(paths, flag: prefix.rawPathFlag)
            step.repository = isolatedRepository
            saveResumeBoundary?.stagedSearchPathCount = paths.count
        }
        // ssSndTimer (0x6bbb14) queries the stream bank using routine +0x5c.
        let soundWaits = cursor.routines.filter { $0.rawState == 6 }.map { routine in
            let index = Int(routine.channel)
            let streamOffset = prefix.ssndReferences.indices.contains(index)
                ? prefix.ssndReferences[index].record.decodedOffset : nil
            return SaveResumeBoundary.SavedSoundWait(routineOffset: routine.decodedOffset,
                channel: routine.channel, rawTarget: routine.waitTime,
                streamRecordOffset: streamOffset, status: streamOffset == nil ? .unsupported : .inferred)
        }
        if !soundWaits.isEmpty { saveResumeBoundary?.savedSoundWaits = soundWaits }
        if let repository = step.repository {
            saveResumeBoundary?.directSoundResources = prefix.soundResources(in: state, repository: repository)
            saveResumeBoundary?.streamedSoundResources = prefix.soundResources(in: state, repository: repository, streamed: true)
        }
        let displayState = try prefix.inspectDisplayState(in: state)
        let offset = displayState.calValOffset
        let imageLibraries = displayState.imageLibraries
        let display = displayState.display
        saveResumeBoundary?.imageLibraries = imageLibraries
        saveResumeBoundary?.savedDisplay = display
        if let rect = display.proceduralRect, display.postReplacementReloadRequested == false {
            savedDisplayPreview = .rectangle(rect)
        }
        if let reference = display.nestedImageLibrarySource, var repository = step.repository {
            do {
                let path = try reference.utf16Text(in: state)
                guard path.utf8.count <= 4096 else {
                    throw ResourceError.rejected("saved_display_resource_name_outside_profile")
                }
                if asciiLower(path).hasPrefix("rect,") {
                    saveResumeBoundary?.nestedDisplayResourceCheck = .init(status: .unsupported,
                        issue: display.proceduralRectIssue ?? "saved_display_procedural_rect_unrestored")
                } else {
                    let (source, data) = try repository.readResource(path, byteLimit: 16 * 1024 * 1024)
                    let signature = InventoryScanner.signature(Data(data.prefix(16)))
                    saveResumeBoundary?.nestedDisplayResourceCheck = .init(status: .inferred,
                        sourceSHA256: source.sourceSHA256, signature: signature)
                }
            } catch {
                saveResumeBoundary?.nestedDisplayResourceCheck = .init(status: .unsupported,
                    issue: String(describing: error))
            }
        }
        if let reload = display.externalReload {
            var check = SaveResumeBoundary.DisplayResourceCheck(status: .notTested,
                issue: "saved_display_repository_unavailable")
            if var repository = step.repository {
                var sourceSHA256: String?
                do {
                    let (source, data) = try reload.readImage(in: state, repository: &repository)
                    sourceSHA256 = source.sourceSHA256
                    if let loader = imageLoader {
                        let (width, height, _) = try loader(data)
                        check = .init(status: .inferred, sourceSHA256: sourceSHA256,
                                      width: width, height: height)
                        savedDisplayPreview = .externalImage(data, reload.transform)
                    } else {
                        check = .init(status: .notTested, sourceSHA256: sourceSHA256,
                                      issue: "saved_display_decoder_unavailable")
                    }
                } catch {
                    check = .init(status: .unsupported, sourceSHA256: sourceSHA256,
                                  issue: String(describing: error))
                }
            }
            saveResumeBoundary?.displayResourceCheck = check
        }

        let embeddedSlots = imageLibraries.flatMap(\.slots).filter { $0.embeddedLength != 0 }
        let displaySurfaces = display.surfaces
        if !embeddedSlots.isEmpty || !displaySurfaces.isEmpty {
            var remainingBytes = 32 * 1024 * 1024
            let loader = imageLoader
            func check(_ slot: SaveStatePrefix.ImageLibrarySummary.Slot) -> SaveResumeBoundary.EmbeddedImageCheck {
                let offset = slot.embeddedOffset
                guard let signature = slot.embeddedSignature,
                      ["PNG", "JPEG", "BMP", "DPNG", "ARGB"].contains(signature) else {
                    return .init(decodedOffset: offset, status: .unsupported,
                                 issue: "saved_embedded_image_format_unsupported")
                }
                guard SaveStatePrefix.imageDecoder(slot.nativeDecoder, accepts: signature) else {
                    return .init(decodedOffset: offset, status: .unsupported,
                                 issue: "saved_embedded_image_native_decoder_mismatch")
                }
                guard let loader else {
                    return .init(decodedOffset: offset, status: .notTested,
                                 issue: "saved_embedded_image_decoder_unavailable")
                }
                guard slot.embeddedLength <= min(16 * 1024 * 1024, remainingBytes) else {
                    return .init(decodedOffset: offset, status: .unsupported,
                                 issue: "saved_embedded_image_decode_budget")
                }
                remainingBytes -= slot.embeddedLength
                do {
                    let start = state.startIndex + offset
                    let payload = state[start..<(start + slot.embeddedLength)]
                    let header = signature == "ARGB" ? try SaveStatePrefix.ARGBHeader(payload) : nil
                    do {
                        let (width, height, _) = try loader(Data(payload))
                        return .init(decodedOffset: offset, status: .verified, width: width, height: height,
                                     argbHeader: header)
                    } catch {
                        return .init(decodedOffset: offset, status: .unsupported,
                                     issue: String(describing: error), argbHeader: header)
                    }
                } catch {
                    return .init(decodedOffset: offset, status: .unsupported, issue: String(describing: error))
                }
            }
            if !displaySurfaces.isEmpty {
                let checks = displaySurfaces.map(check)
                saveResumeBoundary?.displaySurfaceChecks = checks
                // Mode 1 dispatches to 0x692a70 and submits the +0x20 surface (slot 0).
                if display.rawMode == 1,
                   let index = displaySurfaces.firstIndex(where: { $0.index == 0 }),
                   checks[index].status == .verified, checks[index].width == 1280,
                   checks[index].height == 720 {
                    let slot = displaySurfaces[index]
                    let start = state.startIndex + slot.embeddedOffset
                    savedDisplayPreview = .capturedSurface(Data(state[start..<(start + slot.embeddedLength)]))
                }
            }
            if !embeddedSlots.isEmpty {
                saveResumeBoundary?.embeddedImageChecks = embeddedSlots.map(check)
            }
        }
        return (display, offset)
    }

    mutating func resolveSavedMedia(_ input: ResumeInput, positions: ResumePositions,
                                    summary: SaveVariableArrays.Summary, step: ScriptStep) throws -> ResumeMedia {
        let state = input.state
        let resumeInstruction = positions.active
        var savedTextureData: [ScriptLocation: Data] = [:]
        var savedButtonSounds: [Int: [Int32: ScriptLocation]] = [:]
        var savedVisualResources: [Int: ScriptStorage.SavedImageResource] = [:]
        var savedTheoraResources: [Int: ScriptStorage.SavedTheoraResource] = [:]
        if !summary.buttonPayloads.isEmpty || !summary.imagePayloads.isEmpty || !summary.messagePayloads.isEmpty {
            var remaining = 32 * 1024 * 1024
            func checkImage(offset: Int, source: SaveReaderCursor.Reference?)
                -> SaveResumeBoundary.SavedButtonImageCheck {
                var result: SaveResumeBoundary.NestedDisplayResourceCheck
                var sourceName: String?
                var sourceNameSHA256: String?
                if let reference = source, var repository = step.repository {
                    do {
                        guard remaining > 0 else {
                            throw ResourceError.rejected("saved_button_image_read_budget")
                        }
                        let path = try reference.utf16Text(in: state)
                        sourceName = path
                        sourceNameSHA256 = Data(path.utf8).sha256Hex
                        guard path.utf8.count <= 4096 else {
                            throw ResourceError.rejected("saved_button_image_name_outside_profile")
                        }
                        let (source, bytes) = try repository.readResource(path,
                            byteLimit: min(16 * 1024 * 1024, remaining))
                        remaining -= bytes.count
                        let signature = InventoryScanner.signature(Data(bytes.prefix(16)))
                        result = .init(status: .inferred, sourceSHA256: source.sourceSHA256,
                                       signature: signature)
                        if let imageLoader, let (width, height, memberCount) = try? imageLoader(bytes) {
                            let location = ScriptLocation(
                                sourceFile: source.sourceFile, sourceSHA256: source.sourceSHA256,
                                byteOffset: 0, byteLength: bytes.count,
                                rangeSHA256: source.sourceSHA256, lineNumber: 1)
                            let theoraDimensions = bytes.starts(with: Data("OggS".utf8))
                                ? try? ScriptMovieHeader.theoraDimensions(bytes) : nil
                            if bytes.starts(with: Data("OggS".utf8)) {
                                guard let theoraDimensions, memberCount == 1,
                                      theoraDimensions.0 == width, theoraDimensions.1 == height else {
                                    throw ResourceError.rejected("theora_image_header_dimensions_mismatch")
                                }
                            }
                            let motionCount = theoraDimensions == nil ? imageMotionNames?(location)?.count : 1
                            let motionOnly = width == 0 && height == 0 && memberCount == 0 &&
                                (motionCount ?? 0) > 0
                            if motionOnly || ((1...8192).contains(width) && (1...8192).contains(height)) {
                                savedVisualResources[offset] = .init(location: location, resourceName: path,
                                    width: width,
                                    height: height, memberCount: memberCount,
                                    hasExtendedContainerMetadata: bytes.starts(with: Data("abmp12".utf8)),
                                    isTheoraResource: theoraDimensions != nil,
                                    motionCount: motionCount,
                                    motionUpdateThreshold: savedMotionUpdateThreshold?(location),
                                    standaloneVideoDuration: theoraDimensions != nil
                                        && path.lowercased().hasSuffix(".ogv")
                                        ? try? ScriptMovieHeader.standaloneTheoraDuration(bytes) : nil)
                            } else {
                                result.issue = "saved_button_image_decoder_or_dimensions"
                            }
                        } else {
                            result.issue = "saved_button_image_decoder_or_dimensions"
                        }
                    } catch {
                        result = .init(status: .unsupported, issue: String(describing: error))
                    }
                    result.sourceName = sourceName
                    result.sourceNameSHA256 = sourceNameSHA256
                } else {
                    result = .init(status: .notTested, issue: source == nil
                        ? "saved_button_image_source_absent" : "saved_button_image_repository_unavailable")
                }
                return SaveResumeBoundary.SavedButtonImageCheck(objectDecodedOffset: offset, resource: result)
            }
            if !summary.buttonPayloads.isEmpty {
                let checks = summary.buttonPayloads.map { checkImage(offset: $0.decodedOffset, source: $0.imageSource) }
                saveResumeBoundary?.savedButtonImageChecks = checks
                func soundPath(_ path: String, catalog: ScriptModuleCatalog) throws -> String {
                    guard path.hasPrefix("..") else { return path }
                    guard let source = resumeInstruction?.program.document.source.relativePath else {
                        throw ResourceError.rejected("saved_button_sound_module_unresolved")
                    }
                    return try catalog.relativeResourcePath(path, currentSourceFile: source)
                }
                var soundChecks: [SaveResumeBoundary.SavedTextureBindingCheck] = []
                var resolvedButtonSoundCache: [String: ScriptLocation] = [:]
                for button in summary.buttonPayloads {
                    for (slot, name) in button.soundNames.prefix(32).enumerated() where name.length > 0 {
                        let offset = button.decodedOffset
                        guard name.length <= 8192,
                              let path = try? name.utf16Text(in: state),
                              var repository = step.repository,
                              let logical = try? soundPath(path, catalog: repository.catalog) else {
                            soundChecks.append(.init(objectOffset: offset, slot: slot,
                                status: .unsupported, issue: "saved_button_sound_source_unresolved"))
                            continue
                        }
                        if let cached = resolvedButtonSoundCache[logical] {
                            savedButtonSounds[offset, default: [:]][Int32(slot)] = cached
                            soundChecks.append(.init(objectOffset: offset, slot: slot, status: .inferred, issue: nil))
                            continue
                        }
                        guard remaining > 0,
                              let (reference, bytes) = try? repository.readResource(logical,
                                byteLimit: min(remaining, 8 * 1024 * 1024)) else {
                            soundChecks.append(.init(objectOffset: offset, slot: slot,
                                status: .unsupported, issue: "saved_button_sound_source_unresolved"))
                            continue
                        }
                        remaining -= bytes.count
                        let isWave = bytes.count >= 12 && bytes.prefix(4) == Data("RIFF".utf8) &&
                            bytes.dropFirst(8).prefix(4) == Data("WAVE".utf8)
                        let isVorbis = (try? ScriptMovieHeader.validateVorbis(bytes)) != nil
                        guard isWave || isVorbis else {
                            soundChecks.append(.init(objectOffset: offset, slot: slot,
                                status: .unsupported, issue: "saved_button_sound_requires_wave"))
                            continue
                        }
                        let location = reference.wholeFileLocation(byteLength: bytes.count)
                        resolvedButtonSoundCache[logical] = location
                        savedButtonSounds[offset, default: [:]][Int32(slot)] = location
                        soundChecks.append(.init(objectOffset: offset, slot: slot, status: .inferred, issue: nil))
                    }
                }
                if !soundChecks.isEmpty { saveResumeBoundary?.savedButtonSoundBindings = soundChecks }
            }
            if !summary.imagePayloads.isEmpty {
                saveResumeBoundary?.savedImageFixedRecords = summary.imagePayloads.map(\.fixedRecord)
                saveResumeBoundary?.savedImageVisibility = summary.imagePayloads.map {
                    .init(objectDecodedOffset: $0.decodedOffset,
                          drawGateDecodedOffset: $0.fixedRecord.decodedOffset + 0x9f9,
                          enableFlagDecodedOffset: $0.fixedRecord.decodedOffset + 0x9fa,
                          drawGate: $0.drawGate, enableFlag: $0.enableFlag)
                }
                saveResumeBoundary?.savedImageStaticPlacements = Dictionary(uniqueKeysWithValues:
                    summary.imagePayloads.compactMap { image in
                        image.staticPlacement.map { (image.decodedOffset, $0) }
                    })
                let checks = summary.imagePayloads.map { image in
                    if SaveVariableArrays.ImagePayload.hasVerifiedEmptyFileResource(
                        source: image.imageSource, textureSlots: image.textureSlots) {
                        return SaveResumeBoundary.SavedButtonImageCheck(
                            objectDecodedOffset: image.decodedOffset,
                            resource: .init(status: .verified,
                                resolution: "empty_filename_and_no_serialized_texture_slots"))
                    }
                    return checkImage(offset: image.decodedOffset, source: image.imageSource)
                }
                saveResumeBoundary?.savedImageResourceChecks = checks
            }
            if !summary.messagePayloads.isEmpty {
                let checks = summary.messagePayloads.map { message in
                    if SaveVariableArrays.MessagePayload.hasVerifiedEmptyFileResource(
                        source: message.imageSource, textureSlots: message.textureSlots) {
                        return SaveResumeBoundary.SavedButtonImageCheck(
                            objectDecodedOffset: message.decodedOffset,
                            resource: .init(status: .verified,
                                resolution: "empty_filename_and_no_serialized_texture_slots"))
                    }
                    return checkImage(offset: message.decodedOffset, source: message.imageSource)
                }
                saveResumeBoundary?.savedMessageResourceChecks = checks
                saveResumeBoundary?.savedMessageTextChecks = summary.messagePayloads.map { message in
                    do {
                        let text = try message.primaryText(in: state)
                        return .init(objectDecodedOffset: message.decodedOffset, status: .inferred,
                            displayedUTF16Units: text.displayed.utf16.count,
                            pendingUTF16Units: text.pending.utf16.count,
                            displayedOperationCount: text.displayedOutput.count,
                            pendingOperationCount: text.pendingOutput.count, issue: nil)
                    } catch {
                        return .init(objectDecodedOffset: message.decodedOffset, status: .unsupported,
                            displayedUTF16Units: nil, pendingUTF16Units: nil,
                            displayedOperationCount: nil, pendingOperationCount: nil,
                            issue: String(describing: error))
                    }
                }
            }
            if !summary.buttonPayloads.isEmpty || !summary.imagePayloads.isEmpty || !summary.messagePayloads.isEmpty {
                // The original reload pass calls 0x5ae808 for named slots 0–31.
                // Only the player's existing ordinary raster binding is staged here.
                let owners = summary.imagePayloads.map { ($0.decodedOffset, $0.textureSlots) } +
                    summary.buttonPayloads.map { ($0.decodedOffset, $0.textureSlots.filter { (0...1).contains($0.index) }) } +
                    summary.messagePayloads.map { ($0.decodedOffset, $0.textureSlots.filter { (0...1).contains($0.index) }) }
                var recoveredPNGCache: [String: (location: ScriptLocation, name: String)?] = [:]
                let bindings = owners.flatMap { offset, slots in
                    slots.map { slot -> SaveResumeBoundary.SavedTextureBindingCheck in
                        guard savedVisualResources[offset] != nil, (0..<32).contains(slot.index),
                              let name = slot.name, name.length <= 8192, remaining > 0,
                              let path = try? name.utf16Text(in: state) else {
                            return .init(objectOffset: offset, slot: slot.index, status: .unsupported,
                                         issue: "saved_texture_slot_or_source_unresolved")
                        }
                        if slot.embeddedLength == 0 && path == "@" {
                            // 0x004fbe9d..0x004fbec6 calls 0x004ff1cc for "@" to clear the slot on cold load.
                            savedVisualResources[offset]?.clearedBoundTextureSlots.insert(Int32(slot.index))
                            return .init(objectOffset: offset, slot: slot.index, status: .inferred, issue: nil)
                        }
                        let bytes: Data
                        let location: ScriptLocation
                        var bindingName = path
                        var usesEmbeddedBytes = slot.embeddedLength > 0
                        if slot.embeddedLength > 0 {
                            let suffix = asciiLower((path as NSString).pathExtension)
                            let expected = SaveStatePrefix.imageDecoder(for: path)
                            guard let expected, slot.embeddedLength <= min(remaining, 16 * 1024 * 1024),
                                  slot.embeddedOffset >= 0, slot.embeddedOffset <= state.count,
                                  slot.embeddedLength <= state.count - slot.embeddedOffset else {
                                return .init(objectOffset: offset, slot: slot.index, status: .unsupported,
                                             issue: "saved_embedded_texture_bounds_or_decoder")
                            }
                            let start = state.startIndex + slot.embeddedOffset
                            bytes = Data(state[start..<(start + slot.embeddedLength)])
                            guard SaveStatePrefix.imageDecoder(expected, accepts: InventoryScanner.signature(Data(bytes.prefix(16)))) else {
                                return .init(objectOffset: offset, slot: slot.index, status: .unsupported,
                                             issue: "saved_embedded_texture_signature_mismatch")
                            }
                            let originalPath = (path as NSString).deletingPathExtension + ".png"
                            let digest = bytes.sha256Hex
                            var recovered: (location: ScriptLocation, name: String)? = nil
                            if suffix == "jpg", var repository = step.repository {
                                var candidates: [String] = []
                                if let ownerFile = savedVisualResources[offset]?.location.sourceFile,
                                   let mapped = try? repository.catalog.resourcePath(originalPath, currentSourceFile: ownerFile) {
                                    candidates.append(mapped)
                                }
                                if !candidates.contains(originalPath) {
                                    candidates.append(originalPath)
                                }
                                for candidate in candidates {
                                    let cacheKey = "\(candidate):\(digest)"
                                    if let cached = recoveredPNGCache[cacheKey] {
                                        if let match = cached {
                                            recovered = match
                                            break
                                        }
                                        continue
                                    }
                                    if let (reference, original) = try? repository.readResource(candidate,
                                            byteLimit: min(max(0, remaining - bytes.count), 4 * 1024 * 1024)),
                                       ["PNG", "DPNG"].contains(InventoryScanner.signature(Data(original.prefix(16)))),
                                       let encoded = try? SaveVisualObjectEncoder.jpegRepresentation(original,
                                            fallback: saveTextureJPEGEncoder), encoded == bytes {
                                        let match = (reference.wholeFileLocation(byteLength: original.count), originalPath)
                                        recoveredPNGCache[cacheKey] = match
                                        remaining -= original.count
                                        recovered = match
                                        break
                                    }
                                    recoveredPNGCache[cacheKey] = .some(nil)
                                }
                            }
                            if let recovered {
                                location = recovered.location
                                bindingName = recovered.name
                                usesEmbeddedBytes = false
                            } else {
                                let savedPath = "saved-texture/\(digest).\(suffix)"
                                location = ScriptModuleReference(logicalPath: savedPath,
                                    sourceFile: savedPath, sourceSHA256: digest)
                                    .wholeFileLocation(byteLength: bytes.count)
                            }
                        } else {
                            guard var repository = step.repository,
                                  let (reference, resource) = try? repository.readResource(path,
                                    byteLimit: min(remaining, 16 * 1024 * 1024)) else {
                                return .init(objectOffset: offset, slot: slot.index, status: .unsupported,
                                             issue: "saved_texture_slot_or_source_unresolved")
                            }
                            bytes = resource
                            location = reference.wholeFileLocation(byteLength: bytes.count)
                        }
                        remaining -= bytes.count
                        guard ["PNG", "JPEG", "BMP", "DPNG"].contains(InventoryScanner.signature(Data(bytes.prefix(16)))),
                              let dimensions = try? imageLoader?(bytes),
                              (1...8192).contains(dimensions.0), (1...8192).contains(dimensions.1) else {
                            return .init(objectOffset: offset, slot: slot.index, status: .unsupported,
                                         issue: "saved_texture_raster_unsupported")
                        }
                        savedVisualResources[offset]?.boundTextures[Int32(slot.index)] = location
                        savedVisualResources[offset]?.boundTextureNames[Int32(slot.index)] = bindingName
                        if usesEmbeddedBytes { savedTextureData[location] = bytes }
                        return .init(objectOffset: offset, slot: slot.index, status: .inferred, issue: nil)
                    }
                }
                if !bindings.isEmpty { saveResumeBoundary?.savedTextureBindings = bindings }
            }
        }
        if !summary.theoraPayloads.isEmpty {
            var theoraRemaining = 128 * 1024 * 1024
            for payload in summary.theoraPayloads {
                guard payload.filenameLength > 0,
                      let filename = try? payload.filenameString(in: state), !filename.isEmpty,
                      var repository = step.repository, theoraRemaining > 0 else { continue }
                let logical: String
                if let activeFile = resumeInstruction?.program.document.source.relativePath,
                   let mapped = try? repository.catalog.resourcePath(filename, currentSourceFile: activeFile) {
                    logical = mapped
                } else {
                    logical = filename
                }
                guard let (reference, bytes) = try? repository.readResource(logical,
                        byteLimit: min(64 * 1024 * 1024, theoraRemaining)),
                      let dimensions = try? ScriptMovieHeader.theoraDimensions(bytes),
                      (1...8192).contains(dimensions.0), (1...8192).contains(dimensions.1),
                      let (durationTicks, _) = try? ScriptMovieHeader.theoraVideoTiming(bytes) else {
                    continue
                }
                theoraRemaining -= bytes.count
                let location = reference.wholeFileLocation(byteLength: bytes.count)
                savedTheoraResources[payload.decodedOffset] = .init(
                    location: location,
                    resourceName: filename,
                    naturalSize: (Int32(dimensions.0), Int32(dimensions.1)),
                    durationTicks: durationTicks)
            }
        }
        return ResumeMedia(textures: savedTextureData, buttonSounds: savedButtonSounds,
                           visualResources: savedVisualResources, theoraResources: savedTheoraResources)
    }
}
