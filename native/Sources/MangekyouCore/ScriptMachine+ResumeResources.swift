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
        var savedButtonSounds: [Int: [Int32: ScriptLocation]] = [:]
        var savedVisualResources: [Int: ScriptStorage.SavedImageResource] = [:]
        if !summary.buttonPayloads.isEmpty || !summary.imagePayloads.isEmpty || !summary.messagePayloads.isEmpty {
            var remaining = 32 * 1024 * 1024
            var remainingVideoBytes = ScriptMovieHeader.standaloneVideoByteLimit
            // One bounded ABMP with an embedded movie. Do not expand the
            // ordinary image or external-video budgets for other resources.
            var snowEyecatchBytes = 18_837_323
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
                        let eyecatchDigest = "c3d9c39c47c53f289f3c2a9a0a9c5576adb731ee6f3d214140feed110cc2247a"
                        let largeContainer = imageObject && slot.headerVersion == 11 &&
                            path == "画像/eyecatch/eyecatch02.b" &&
                            (try? repository.catalog.resolve(path).sourceSHA256) == eyecatchDigest
                        let limit = largeContainer ? snowEyecatchBytes :
                            (video ? remainingVideoBytes : min(16 * 1024 * 1024, remaining))
                        guard limit > 0 else { throw ResourceError.rejected("saved_button_image_read_budget") }
                        let (source, bytes) = try repository.readResource(path, byteLimit: limit)
                        if largeContainer {
                            guard bytes.count == snowEyecatchBytes, bytes.sha256Hex == eyecatchDigest,
                                  bytes.starts(with: Data("abmp12".utf8)) else {
                                throw ResourceError.rejected("saved_eyecatch_container_identity")
                            }
                            snowEyecatchBytes = 0
                        } else if video {
                            remainingVideoBytes -= bytes.count
                            guard (try? ScriptMovieHeader.theoraDimensions(bytes)) != nil else {
                                throw ResourceError.rejected("ogg_theora_identification_missing")
                            }
                        } else {
                            remaining -= bytes.count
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
                for button in summary.buttonPayloads {
                    for (slot, name) in button.soundNames.prefix(2).enumerated() where name.length > 0 {
                        let offset = button.decodedOffset
                        guard name.length <= 8192, remaining > 0,
                              let path = try? name.utf16Text(in: state),
                              var repository = step.repository,
                              let logical = try? soundPath(path, catalog: repository.catalog),
                              let (reference, bytes) = try? repository.readResource(logical,
                                byteLimit: min(remaining, 8 * 1024 * 1024)) else {
                            soundChecks.append(.init(objectOffset: offset, slot: slot,
                                status: .unsupported, issue: "saved_button_sound_source_unresolved"))
                            continue
                        }
                        remaining -= bytes.count
                        do {
                            try ScriptMovieHeader.validateButtonSound(bytes)
                        } catch {
                            soundChecks.append(.init(objectOffset: offset, slot: slot,
                                status: .unsupported, issue: "saved_button_sound_format_unsupported"))
                            continue
                        }
                        savedButtonSounds[offset, default: [:]][Int32(slot)] =
                            reference.wholeFileLocation(byteLength: bytes.count)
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
                let slotHeaderVersion = slot.headerVersion
                let videoTextureOwners = Set(summary.imagePayloads.map(\.decodedOffset))
                let owners = summary.imagePayloads.map { ($0.decodedOffset, $0.textureSlots) } +
                    summary.buttonPayloads.map { ($0.decodedOffset, $0.textureSlots.filter { (0...1).contains($0.index) }) } +
                    summary.messagePayloads.map { ($0.decodedOffset, $0.textureSlots.filter { (0...1).contains($0.index) }) }
                let bindings = owners.flatMap { offset, slots in
                    slots.map { slot -> SaveResumeBoundary.SavedTextureBindingCheck in
                        guard savedVisualResources[offset] != nil, (0..<32).contains(slot.index),
                              let name = slot.name, name.length <= 8192, remaining > 0,
                              let path = try? name.utf16Text(in: state) else {
                            return .init(objectOffset: offset, slot: slot.index, status: .unsupported,
                                         issue: "saved_texture_slot_or_source_unresolved")
                        }
                        let bytes: Data
                        let location: ScriptLocation
                        if path == "@", slotHeaderVersion == 11, slot.index == 0,
                           videoTextureOwners.contains(offset), slot.embeddedLength == 0,
                           savedVisualResources[offset]?.location.sourceSHA256 == Self.snowBasicSetDigest {
                            // 0x5cfe3b..5e restores named slots through 0x5d299c.
                            savedVisualResources[offset]?.snowBasicSetReleased = true
                            return .init(objectOffset: offset, slot: slot.index, status: .inferred, issue: nil)
                        }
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
                            let ownerDigest = savedVisualResources[offset]?.location.sourceSHA256
                            let portraitTexture = slot.index == 0 && ownerDigest ==
                                "5b0f2bc31cc6b14311642df53590c1efd3edec3b6a032e13b90424ce70e99b03"
                            // Match the owner and authored slot-zero name before
                            // reading a transparent original. Both the original
                            // digest and re-encoded cached bytes must agree.
                            let snowPortraitDigest: String?
                            switch (slotHeaderVersion, slot.index, ownerDigest,
                                    originalPath.replacingOccurrences(of: "\\", with: "/")) {
                            case (11, 0, "c3d9c39c47c53f289f3c2a9a0a9c5576adb731ee6f3d214140feed110cc2247a",
                                  "画像/eyecatch/eyecatch01_姫_3.png"):
                                snowPortraitDigest = "c818444309acdc8a6acb6d46977b9f5a52c1239ca8249e4084fd6f71397ca1b5"
                            case (11, 0, "52d65f9113d5c32e62800398ffcda3a3046a248e9c6098fa5cb583dfc86fdc11",
                                  "立ち絵/him_大_着物13_002通常02.png"):
                                snowPortraitDigest = "ebdd9a178be818adf84a03b628fe1bb90adb17c2c09249922ab88c48a6452b45"
                            case (11, 0, "52d65f9113d5c32e62800398ffcda3a3046a248e9c6098fa5cb583dfc86fdc11",
                                  "立ち絵/him_大_着物21頬_087余裕06.png"):
                                snowPortraitDigest = "2b23b7b476b7a32c21c2f9eb056f59a4a1c6b04a36544c1fb80dd9b078c4abd9"
                            case (11, 0, "52d65f9113d5c32e62800398ffcda3a3046a248e9c6098fa5cb583dfc86fdc11",
                                  "立ち絵/him_中_着物11_005通常05.png"):
                                snowPortraitDigest = "52e39a24359438dd44d7ed1b5fb0127bae51925c8e067ba2b012bbbd4740cf33"
                            case (11, 0, "52d65f9113d5c32e62800398ffcda3a3046a248e9c6098fa5cb583dfc86fdc11",
                                  "立ち絵/him_中_着物12_005通常05.png"):
                                snowPortraitDigest = "73241abcf424ae3cca8487edc65311f57b5151a83ed049c1ebfb2b88313e2495"
                            case (11, 0, "52d65f9113d5c32e62800398ffcda3a3046a248e9c6098fa5cb583dfc86fdc11",
                                  "立ち絵/him_中_制服11頬_005通常05.png"):
                                snowPortraitDigest = "b4a952b7eb8b544cd5f848e4b51fedbd25ee97cb4057b69dacd7ad1b0627ff2b"
                            case (11, 0, "52d65f9113d5c32e62800398ffcda3a3046a248e9c6098fa5cb583dfc86fdc11",
                                  "立ち絵/him_中_着物12_016困惑07.png"):
                                snowPortraitDigest = "7469d299c1456caac0c4291d67028f117f87307e678e691e9becbbe1e07119dd"
                            default:
                                snowPortraitDigest = nil
                            }
                            let fifthTitleSystemButtonTexture = slotHeaderVersion == 11 &&
                                (0...1).contains(slot.index) && (
                                    ownerDigest == "b5fc319a125f6b956448c68b9ed0c9bdcc9e6c36a921e99dc761940413f8e5b8" ||
                                    ownerDigest == "8b6f871a0a54047558bd8c4c3d8da41c3bffe4acd71823a33763ab95080c7b4e")
                            // The cached JPEG drops alpha. Recover the named PNG for
                            // these bindings when it reproduces the saved JPEG.
                            if suffix == "jpg", portraitTexture || fifthTitleSystemButtonTexture || snowPortraitDigest != nil,
                               var repository = step.repository,
                               let (reference, original) = try? repository.readResource(originalPath,
                                    byteLimit: min(max(0, remaining - bytes.count), 4 * 1024 * 1024)),
                               snowPortraitDigest == nil || reference.sourceSHA256 == snowPortraitDigest,
                               ["PNG", "DPNG"].contains(InventoryScanner.signature(Data(original.prefix(16)))),
                               let encoded = try? SaveVisualObjectEncoder.jpegRepresentation(original,
                                    fallback: saveTextureJPEGEncoder), encoded == bytes {
                                location = reference.wholeFileLocation(byteLength: original.count)
                                bindingName = originalPath
                                usesEmbeddedBytes = false
                                remaining -= original.count
                            } else {
                                let digest = bytes.sha256Hex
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
                        let signature = InventoryScanner.signature(Data(bytes.prefix(16)))
                        let videoReference = slotHeaderVersion == 11 && videoTextureOwners.contains(offset) &&
                            slot.embeddedLength == 0 && asciiLower(path).hasSuffix(".ogv") && signature == "Ogg"
                        let size: (Int, Int)?
                        if videoReference {
                            size = try? ScriptMovieHeader.theoraDimensions(bytes)
                        } else if ["PNG", "JPEG", "BMP", "DPNG"].contains(signature),
                                  let dimensions = try? imageLoader?(bytes) {
                            size = (dimensions.0, dimensions.1)
                        } else {
                            size = nil
                        }
                        guard let size, (1...8192).contains(size.0), (1...8192).contains(size.1) else {
                            let issue = videoReference ? "saved_texture_video_unsupported" : "saved_texture_raster_unsupported"
                            return .init(objectOffset: offset, slot: slot.index, status: .unsupported, issue: issue)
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
        return ResumeMedia(textures: savedTextureData, buttonSounds: savedButtonSounds,
                           visualResources: savedVisualResources)
    }
}
