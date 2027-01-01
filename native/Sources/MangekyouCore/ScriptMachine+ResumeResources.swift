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
        let slot = input.slot
        let state = input.state
        let resumeInstruction = positions.active
        var savedTextureData: [ScriptLocation: Data] = [:]
        // Reuse the already budgeted, verified button containers. An embedded
        // member is eligible only if it reproduces the slot's JPEG exactly.
        var buttonContainers: [String: Data] = [:]
        var savedButtonSounds: [Int: [Int32: ScriptLocation]] = [:]
        var savedVisualResources: [Int: ScriptStorage.SavedImageResource] = [:]
        var savedTheoraResources: [Int: ScriptStorage.SavedTheoraResource] = [:]
        var unbackedClears = Set<Int>()
        if !summary.buttonPayloads.isEmpty || !summary.imagePayloads.isEmpty || !summary.messagePayloads.isEmpty {
            var remaining = 32 * 1024 * 1024
            var remainingVideoBytes = ScriptMovieHeader.standaloneVideoByteLimit
            func checkImage(offset: Int, source: SaveReaderCursor.Reference?, imageObject: Bool = false)
                -> SaveResumeBoundary.SavedButtonImageCheck {
                var result: SaveResumeBoundary.NestedDisplayResourceCheck
                var sourceName: String?
                var sourceNameSHA256: String?
                if let reference = source, var repository = step.repository {
                    do {
                        let path = try reference.utf16Text(in: state)
                        sourceName = path
                        sourceNameSHA256 = Data(path.utf8).sha256Hex
                        guard path.utf8.count <= 4096 else {
                            throw ResourceError.rejected("saved_button_image_name_outside_profile")
                        }
                        let video = imageObject && slot.headerVersion == 11 && path.lowercased().hasSuffix(".ogv")
                        let limit = video ? remainingVideoBytes : min(16 * 1024 * 1024, remaining)
                        guard limit > 0 else { throw ResourceError.rejected("saved_button_image_read_budget") }
                        let resolvedPath: String
                        if let owner = resumeInstruction?.program.document.source.relativePath {
                            resolvedPath = try repository.catalog.savedVisualResourcePath(path, currentSourceFile: owner)
                        } else {
                            resolvedPath = path
                        }
                        let (source, bytes) = try repository.readResource(resolvedPath, byteLimit: limit)
                        if video {
                            remainingVideoBytes -= bytes.count
                            guard (try? ScriptMovieHeader.theoraDimensions(bytes)) != nil else {
                                throw ResourceError.rejected("ogg_theora_identification_missing")
                            }
                        } else {
                            remaining -= bytes.count
                            if !imageObject && slot.headerVersion == 11 && Self.windowButtonContainers.contains(source.sourceSHA256) {
                                buttonContainers[source.sourceSHA256] = bytes
                            }
                        }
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
                                        ? try? ScriptMovieHeader.standaloneTheoraDuration(bytes,
                                            allowsVorbis: slot.headerVersion == 11) : nil)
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
                    if step.storage.isTitle02, slot.headerVersion == 10,
                       SaveVariableArrays.ImagePayload.isUnbackedSlotClear(
                        source: image.imageSource, textureSlots: image.textureSlots, state: state) {
                        unbackedClears.insert(image.decodedOffset)
                        return SaveResumeBoundary.SavedButtonImageCheck(
                            objectDecodedOffset: image.decodedOffset,
                            resource: .init(status: .verified, resolution: "empty_filename_and_verified_clear"))
                    }
                    return checkImage(offset: image.decodedOffset, source: image.imageSource, imageObject: true)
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
                // Slot-zero motion videos use the separate bounded video budget.
                let slotHeaderVersion = slot.headerVersion
                let imageOffsets = Set(summary.imagePayloads.map(\.decodedOffset))
                let owners = summary.imagePayloads.filter { !unbackedClears.contains($0.decodedOffset) }
                    .map { ($0.decodedOffset, $0.textureSlots) } +
                    summary.buttonPayloads.map { button in
                        let digest = savedVisualResources[button.decodedOffset]?.location.sourceSHA256
                        let windowButton = slotHeaderVersion == 11 && digest.map(Self.windowButtonContainers.contains) == true
                        return (button.decodedOffset, button.textureSlots.filter {
                            (0...1).contains($0.index) || (windowButton && $0.index == 2 && $0.embeddedLength > 0)
                        })
                    } +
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
                        if path.lowercased().hasSuffix(".ogv") {
                            guard slotHeaderVersion == 11, imageOffsets.contains(offset), slot.index == 0,
                                  slots.count == 1, slot.embeddedLength == 0,
                                  let owner = savedVisualResources[offset], owner.hasExtendedContainerMetadata,
                                  let pin = V11MotionVideoBinding.resolve(owner: owner.location, name: path),
                                  pin.movieLength <= remainingVideoBytes, var repository = step.repository else {
                                return .init(objectOffset: offset, slot: slot.index, status: .unsupported,
                                             issue: "saved_motion_video_texture_unverified")
                            }
                            remainingVideoBytes -= pin.movieLength
                            guard let (reference, video) = try? repository.readResource(path, byteLimit: pin.movieLength),
                                  pin.matches(reference.wholeFileLocation(byteLength: video.count)),
                                  video.sha256Hex == pin.movieSHA256,
                                  let size = try? ScriptMovieHeader.theoraDimensions(video),
                                  size.0 == 1280, size.1 == 720 else {
                                return .init(objectOffset: offset, slot: slot.index, status: .unsupported,
                                             issue: "saved_motion_video_texture_identity")
                            }
                            savedVisualResources[offset]?.boundTextures[0] = reference.wholeFileLocation(byteLength: video.count)
                            savedVisualResources[offset]?.boundTextureNames[0] = path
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
                            if slotHeaderVersion != 11, suffix == "jpg", var repository = step.repository {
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
                            let ownerDigest = savedVisualResources[offset]?.location.sourceSHA256
                            let portraitTexture = slot.index == 0 && (
                                ownerDigest == FirstTitleProfile.faceWindow ||
                                ownerDigest == "5b0f2bc31cc6b14311642df53590c1efd3edec3b6a032e13b90424ce70e99b03" ||
                                (slotHeaderVersion == 11 &&
                                 ownerDigest == "52d65f9113d5c32e62800398ffcda3a3046a248e9c6098fa5cb583dfc86fdc11"))
                            let fifthTitleSystemButtonTexture = slotHeaderVersion == 11 &&
                                (0...2).contains(slot.index) && ownerDigest.map(Self.windowButtonContainers.contains) == true
                            // The layout scripts bind button members by filename.
                            // Match their lookup order: container, sibling PNG, then literal path.
                            let sibling: String? = {
                                guard fifthTitleSystemButtonTexture,
                                      let owner = savedVisualResources[offset]?.location,
                                      !originalPath.contains("/"), !originalPath.contains("\\"),
                                      let catalog = step.repository?.catalog else { return nil }
                                return try? catalog.resourcePath(originalPath, currentSourceFile: owner.sourceFile)
                            }()
                            // The cached JPEG drops alpha. Recover the named PNG for
                            // these bindings when it reproduces the saved JPEG.
                            if let recovered {
                                location = recovered.location
                                bindingName = recovered.name
                                usesEmbeddedBytes = false
                            } else if suffix == "jpg", fifthTitleSystemButtonTexture,
                               let container = savedVisualResources[offset]?.location,
                               let data = buttonContainers[container.sourceSHA256],
                               let lookup = imageMemberLookup,
                               let range = try? lookup(container, originalPath),
                               range.offset >= 0, range.length > 0, range.offset <= data.count,
                               range.length <= min(remaining - bytes.count, data.count - range.offset),
                               let png = Self.matchingButtonPNG(data, range: range, jpeg: bytes) {
                                location = ScriptLocation(sourceFile: container.sourceFile,
                                    sourceSHA256: container.sourceSHA256, byteOffset: range.offset,
                                    byteLength: range.length, rangeSHA256: range.sha256, lineNumber: 1)
                                bindingName = originalPath
                                usesEmbeddedBytes = false
                                remaining -= png.count
                            } else if suffix == "jpg", portraitTexture || fifthTitleSystemButtonTexture,
                               var repository = step.repository,
                               let (reference, original) = try? repository.readResource(sibling ?? originalPath,
                                    byteLimit: min(max(0, remaining - bytes.count), 4 * 1024 * 1024)),
                               ["PNG", "DPNG"].contains(InventoryScanner.signature(Data(original.prefix(16)))),
                               let encoded = try? SaveVisualObjectEncoder.jpegRepresentation(original,
                                    fallback: saveTextureJPEGEncoder), encoded == bytes {
                                location = reference.wholeFileLocation(byteLength: original.count)
                                bindingName = originalPath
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
                           visualResources: savedVisualResources, theoraResources: savedTheoraResources,
                           unbackedClears: unbackedClears)
    }
}

extension ScriptMachine {
    private static let windowButtonContainers: Set<String> = [
        "63215beb5843f6cf52577c8202e350e80baaa8fc6b808255e093e125084383fa",
        "b5fc319a125f6b956448c68b9ed0c9bdcc9e6c36a921e99dc761940413f8e5b8",
        "8b6f871a0a54047558bd8c4c3d8da41c3bffe4acd71823a33763ab95080c7b4e"
    ]

    private static func matchingButtonPNG(_ container: Data,
        range: (offset: Int, length: Int, sha256: String), jpeg: Data) -> Data? {
        let start = container.startIndex + range.offset
        let png = Data(container[start..<(start + range.length)])
        guard png.sha256Hex == range.sha256, InventoryScanner.signature(png) == "PNG",
              let encoded = try? SaveVisualObjectEncoder.jpegRepresentation(png, fallback: nil),
              encoded == jpeg else { return nil }
        return png
    }
}
