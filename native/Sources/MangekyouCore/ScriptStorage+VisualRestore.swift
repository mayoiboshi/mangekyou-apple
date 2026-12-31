import Foundation

extension ScriptStorage {
    private mutating func restoreVisualAnchor(_ reference: SaveReaderCursor.Reference?, from state: Data?,
                                              handle: UInt64) throws {
        guard let reference else { return }
        guard let state, reference.length <= 8192, reference.length.isMultiple(of: 2) else {
            throw ResourceError.rejected("saved_visual_anchor_name_unavailable")
        }
        visualAnchorNames[handle] = try reference.utf16Text(in: state)
    }

    func requireKnownSavedButtonStatesForAdoption() throws {
        guard unknownSavedButtonLocks.isEmpty, unknownSavedButtonChecks.isEmpty else {
            throw ResourceError.rejected("saved_button_state_unverified")
        }
        guard unknownSavedButtonText.isDisjoint(with: enabledButtons) else {
            throw ResourceError.rejected("saved_button_text_unverified")
        }
    }

    func requireSupportedSavedImageFiltersForAdoption() throws {
        guard images.values.allSatisfy({ $0.filterOverrides.isEmpty }) else {
            throw ResourceError.rejected("saved_image_filter_rendering_unverified")
        }
    }

    // The filter is applied to the bound bitmap before the motion key
    // transforms it. Validate the container, binding and descriptor together.
    static func k05GradientBinding(_ image: ImageObject) -> (ScriptLocation, ScriptLocation, String)? {
        guard image.hasExtendedContainerMetadata, !image.isTheoraResource, image.selectedMember == 0,
              image.filterOverrides.count == 1, let descriptor = image.filterOverrides[0],
              let source = image.resource, image.boundImages.count == 1,
              let bound = image.boundImages[0], image.boundImageNames.count == 1,
              ImageGradientOverlayCandidate.matches(container: source, descriptor: descriptor, slot: 0,
                  bound: bound, name: image.boundImageNames[0]) else { return nil }
        return (source, bound, descriptor)
    }

    /// A disabled container may retain its filter while its texture slot is
    /// empty. Preserve that descriptor in V11. A later draw still requires
    /// the complete, independently validated texture binding.
    static func k05InactiveUnboundGradient(_ image: ImageObject) -> ScriptLocation? {
        guard !image.enabled, !image.isDrawable, image.hasExtendedContainerMetadata, !image.isTheoraResource,
              image.selectedMember == 0, image.boundImages.isEmpty, image.boundImageNames.isEmpty,
              image.filterOverrides.count == 1, let descriptor = image.filterOverrides[0],
              let source = image.resource,
              ImageGradientOverlayCandidate.matchesContainer(source, descriptor: descriptor) else { return nil }
        return source
    }

    /// An inactive image with no payload can retain a filter name in V11.
    /// No raster is available to filter. Re-enabling or loading it still
    /// requires the ordinary resource and descriptor validation.
    static func k07InactiveUnboundChroma(_ image: ImageObject) -> Bool {
        !image.enabled && !image.isDrawable && image.resource == nil && image.resourceName == nil &&
            image.memberCount == 0 && image.selectedMember == nil && image.motionStartTick == nil &&
            image.savedLayerTimeSnapshot == nil && !image.hasExtendedContainerMetadata && !image.isTheoraResource &&
            image.boundImages.isEmpty && image.boundImageNames.isEmpty &&
            image.generatorRequests.isEmpty && image.generatorFilterRequests.isEmpty &&
            image.filterOverrides == [0: "chroma,-100"]
    }

    // An empty K06 or K17 layer may retain its descriptor between bindings.
    // A subsequent raster still requires the complete source and filter check.
    static func unboundFilterPlaceholder(_ image: ImageObject) -> Bool {
        guard image.enabled, image.isDrawable, image.resource == nil, image.resourceName == nil,
              image.memberCount == 0, image.selectedMember == nil, image.motionStartTick == nil,
              image.savedLayerTimeSnapshot == nil, !image.hasExtendedContainerMetadata, !image.isTheoraResource,
              image.boundImages.isEmpty, image.boundImageNames.isEmpty,
              image.generatorFilterRequests.isEmpty else { return false }
        if image.placement == [620, 336, 0], image.filterOverrides == [0: "blur,10,10"] {
            return image.generatorRequests.isEmpty
        }
        return image.placement == [640, 360, 10] && image.filterOverrides == [0: K18SepiaFilterProfile.descriptor] &&
            K07SepiaFilterProfile.supportsGenerators(image)
    }

    func validateSavedImageFilters(_ validator: @Sendable (ScriptLocation, String) throws -> Void,
                                      videoProfiles: [String: ResearchVideoSaveProfile] = [:],
                                      resourceIdentity: (@Sendable (ScriptLocation) throws -> Void)? = nil) throws -> Int {
        var count = 0
        for (handle, image) in images where !image.filterOverrides.isEmpty {
            if Self.unboundFilterPlaceholder(image) {
                count += 1
                continue
            }
            if Self.k07InactiveUnboundChroma(image) {
                if ProcessInfo.processInfo.environment["MANGEKYOU_INACTIVE_CHROMA_AUDIT"] == "1", count < 16 {
                    let receipt: [String: Any] = ["handle": handle, "enabled": image.enabled,
                        "drawable": image.isDrawable, "hasResource": image.resource != nil,
                        "hasMember": image.selectedMember != nil, "slot": 0,
                        "descriptorSHA256": Data("chroma,-100".utf8).sha256Hex]
                    if let data = try? JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys]) {
                        FileHandle.standardError.write(Data("k07_inactive_chroma_validated=".utf8) + data + Data([10]))
                    }
                }
                // The descriptor is serialized verbatim. There is no bitmap
                // to decode or render while the object is inactive.
                count += 1
                continue
            }
            if !image.isTheoraResource, K07SepiaFilterProfile.supportsGenerators(image),
               let bound = K07SepiaFilterProfile.binding(container: image.resource, member: image.selectedMember,
                   bindings: image.boundImages, names: image.boundImageNames, filters: image.filterOverrides),
               let source = image.resource, let resourceIdentity {
                try resourceIdentity(source)
                try resourceIdentity(bound)
                try validator(bound, K07SepiaFilterProfile.descriptor)
                count += 1
                continue
            }
            if !image.hasExtendedContainerMetadata, !image.isTheoraResource, image.memberCount == 1,
               K07SepiaFilterProfile.supportsGenerators(image),
               K07SepiaFilterProfile.matchesBackground(source: image.resource, member: image.selectedMember,
                   bindings: image.boundImages, filters: image.filterOverrides),
               let source = image.resource, let resourceIdentity {
                try resourceIdentity(source)
                try validator(source, K07SepiaFilterProfile.descriptor)
                count += 1
                continue
            }
            if !image.hasExtendedContainerMetadata, !image.isTheoraResource, image.memberCount == 1,
               image.generatorRequests.isEmpty, image.generatorFilterRequests.isEmpty,
               K18SepiaFilterProfile.matches(source: image.resource, member: image.selectedMember,
                   bindings: image.boundImages, filters: image.filterOverrides),
               let source = image.resource, let resourceIdentity {
                try resourceIdentity(source)
                try validator(source, K18SepiaFilterProfile.descriptor)
                count += 1
                continue
            }
            if !image.hasExtendedContainerMetadata, !image.isTheoraResource, image.memberCount == 1,
               K07ChromaFilterProfile.matches(source: image.resource, member: image.selectedMember,
                   bindings: image.boundImages, filters: image.filterOverrides),
               let source = image.resource, let resourceIdentity {
                try resourceIdentity(source)
                try validator(source, K07ChromaFilterProfile.descriptor)
                count += 1
                continue
            }
            if let source = Self.k05InactiveUnboundGradient(image), let resourceIdentity {
                try resourceIdentity(source)
                count += 1
                continue
            }
            if let (source, bound, descriptor) = Self.k05GradientBinding(image), let resourceIdentity {
                try resourceIdentity(source)
                try resourceIdentity(bound)
                try validator(bound, descriptor)
                count += 1
                continue
            }
            if (image.canUseStandaloneVideoClock || image.researchVideoProfile(in: videoProfiles) != nil),
               image.boundImages.isEmpty, !image.hasExtendedContainerMetadata {
                count += 1
                continue
            }
            guard image.filterOverrides.count == 1, let descriptor = image.filterOverrides[0],
                  let source = image.resource, !image.isTheoraResource, image.boundImages.isEmpty,
                  image.memberCount <= 1,
                  (image.selectedMember == nil && image.motionStartTick == nil) || image.selectedMember == 0,
                  !image.hasExtendedContainerMetadata else {
                let slots = image.filterOverrides.keys.sorted().map(String.init).joined(separator: ",")
                let sourceHash = image.resource?.sourceSHA256 ?? "none"
                let descriptorHash = image.filterOverrides[0].map { Data($0.utf8).sha256Hex } ?? "none"
                let member = image.selectedMember.map(String.init) ?? "none"
                let elapsed = image.motionElapsedHundredths(at: visualTicks).map(String.init) ?? "none"
                let snapshotTime = image.savedLayerTimeSnapshot?.times.first.map(String.init) ?? "none"
                let snapshotTick = image.savedLayerTimeSnapshot.map { String($0.visualTick) } ?? "none"
                throw ResourceError.rejected("saved_image_filter_research_outside_profile:slots=\(slots):has_source=\(image.resource != nil):theora=\(image.isTheoraResource):bound_count=\(image.boundImages.count):extended=\(image.hasExtendedContainerMetadata):source_sha256=\(sourceHash):descriptor_sha256=\(descriptorHash):member=\(member):elapsed_hundredths=\(elapsed):enabled=\(image.enabled):layer0=\(snapshotTime):snapshot_tick=\(snapshotTick):visual_tick=\(visualTicks)")
            }
            try validator(source, descriptor)
            count += 1
        }
        return count
    }

    struct SavedButtonTextOpaque: Sendable {
        let fixedRecord: Data
        let strings: [String]
        let v12Tail: Data?
    }

    struct SavedButtonTextCandidateCheck: Encodable, Sendable {
        let objectDecodedOffset: Int
        let enabled: Bool
        let imageEnableFlag: UInt8
        let checkByteAvailable: Bool
        let lockByteAvailable: Bool
        let asEnabledFlag: UInt8
        let apEnabledFlag: UInt8
        let secondaryDuplicateCandidate: Bool
        let primaryByteLength: Int
        let secondaryByteLength: Int
        let cursor: Int32
        let status: EvidenceStatus
        let issueCodes: [String]
    }

    static func isV11DuplicateSavedButtonText(primary: SaveReaderCursor.Reference,
                                              secondary: SaveReaderCursor.Reference,
                                              cursor: Int32, slotHeaderVersion: Int32) -> Bool {
        slotHeaderVersion == 11 && cursor >= 0 && primary.length > 0 &&
            secondary.length == primary.length && secondary.sha256 == primary.sha256 &&
            primary.length == Int(cursor) * 2
    }

    /// Allocate identities for inline saved buttons in the isolated calculation probe.
    /// Reuse the script's single-label adapter when a saved target resolves in the resumed program.
    mutating func stageSavedGlobalButtonIdentities(_ arrays: SaveVariableArrays, resources: [Int: ScriptLocation] = [:],
                                                   resourceNames: [Int: String] = [:],
                                                   textures: [Int: [Int32: ScriptLocation]] = [:],
                                                   textureNames: [Int: [Int32: String]] = [:],
                                                   sounds: [Int: [Int32: ScriptLocation]] = [:],
                                                   resourceDetails: [Int: SavedImageResource] = [:],
                                                   savedState: Data? = nil, program: ScriptProgram? = nil,
                                                   slotHeaderVersion: Int32 = 10) throws -> Int {
        var staged = self
        var count = 0
        staged.savedButtonTextCandidateChecks = []
        for record in arrays.records {
            let type = asciiLower(record.textFields[1])
            guard ["btn", "sbtn"].contains(type),
                  case .objectText(let elements) = record.values, !elements.isEmpty,
                  arrays.hasOwnedObjectReferences(record),
                  elements.allSatisfy({ $0.buttonPayload != nil }) else { continue }
            guard try staged.declare(record.textFields[0], category: "gvar", type: type, count: elements.count) else {
                throw ResourceError.rejected("save_global_button_binding_identity")
            }
            let key = Data(asciiLower(record.textFields[0]).utf8)
            guard let binding = staged.global[key], binding.elements.count == elements.count else {
                throw ResourceError.rejected("save_global_button_binding_identity")
            }
            for (element, value) in zip(elements, binding.elements) {
                guard case .object(let handle) = value, let payload = element.buttonPayload else {
                    throw ResourceError.rejected("save_global_button_binding_identity")
                }
                staged.savedObjectBaseWords[handle] = payload.baseRecordWord
                try staged.restoreVisualAnchor(payload.anchorName, from: savedState, handle: handle)
                let rectangle = payload.drawableRectangle
                staged.buttonResources[handle] = resources[payload.decodedOffset]
                if let details = resourceDetails[payload.decodedOffset] {
                    staged.buttonResourceMemberCounts[handle] = details.memberCount
                    if details.hasExtendedContainerMetadata { staged.buttonHasExtendedContainerMetadata.insert(handle) }
                    else { staged.buttonHasExtendedContainerMetadata.remove(handle) }
                    if payload.rawActionIndex >= 0,
                       let motionCount = details.motionCount ?? Optional(details.memberCount),
                       Int(payload.rawActionIndex) < motionCount {
                        staged.buttonSelectedMembers[handle] = payload.rawActionIndex
                        staged.buttonMotionStartTicks[handle] = staged.visualTicks - Int64(payload.rawActionElapsed)
                        staged.buttonSavedLayerTimeSnapshots[handle] = .init(
                            times: SaveLayerClockWords.runtimeFloatBitPatterns(fromSavedWords: payload.layerTiming.timeWords),
                            auxiliary: SaveLayerClockWords.runtimeFloatBitPatterns(fromSavedWords: payload.layerTiming.auxiliaryWords),
                            visualTick: staged.visualTicks)
                    } else {
                        staged.buttonSelectedMembers.removeValue(forKey: handle)
                        staged.buttonMotionStartTicks.removeValue(forKey: handle)
                        staged.buttonSavedLayerTimeSnapshots.removeValue(forKey: handle)
                    }
                }
                if let savedState {
                    let reference = payload.layerAuxiliaryFlags
                    let range = reference.decodedOffset..<(reference.decodedOffset + reference.length)
                    guard reference.length == 256, range.lowerBound >= 0, range.upperBound <= savedState.count,
                          Data(savedState[range]).sha256Hex == reference.sha256 else {
                        throw ResourceError.rejected("saved_button_layer_flags_identity")
                    }
                    staged.buttonLayerAuxiliaryFlags[handle] = Array(savedState[range])
                } else if resourceDetails[payload.decodedOffset]?.hasExtendedContainerMetadata == true {
                    throw ResourceError.rejected("saved_button_layer_flags_state_required")
                } else {
                    staged.buttonLayerAuxiliaryFlags[handle] = Array(repeating: 1, count: 256)
                }
                if let logicalName = resourceNames[payload.decodedOffset] {
                    staged.buttonResourceNames[handle] = logicalName
                } else {
                    staged.buttonResourceNames.removeValue(forKey: handle)
                }
                staged.buttonImages[handle] = textures[payload.decodedOffset]
                if let names = textureNames[payload.decodedOffset] {
                    staged.buttonImageNames[handle] = names
                } else {
                    staged.buttonImageNames.removeValue(forKey: handle)
                }
                // The button shares the image record's volume-type word at +0x8b0.
                staged.buttonVolumeType[handle] = payload.rawVolumeType
                staged.buttonSounds[handle] = sounds[payload.decodedOffset]
                guard payload.soundNames.count == 32 else {
                    throw ResourceError.rejected("saved_button_sound_name_count")
                }
                if let savedState {
                    var names: [Int32: String] = [:]
                    for (index, reference) in payload.soundNames.enumerated() where reference.length != 0 {
                        names[Int32(index)] = try reference.utf16Text(in: savedState)
                    }
                    if names.isEmpty { staged.buttonSoundNames.removeValue(forKey: handle) }
                    else { staged.buttonSoundNames[handle] = names }
                } else if payload.soundNames.contains(where: { $0.length != 0 }) {
                    throw ResourceError.rejected("saved_button_sound_names_require_state")
                }
                guard payload.userIntegerWords.count == 8 else {
                    throw ResourceError.rejected("saved_button_user_integer_count")
                }
                // The script command exposes the first four of the eight saved words.
                staged.buttonUserIntegers[handle] = Dictionary(uniqueKeysWithValues:
                    payload.userIntegerWords.prefix(4).enumerated().map { ($0.offset, $0.element) })
                // 0x67c698 reads the v10 button record at +0xf00; ck is +0xf08.
                if let checked = payload.rawCheckByte { staged.buttonCheckVisual[handle] = checked }
                else { staged.unknownSavedButtonChecks.insert(handle) }
                if let locked = payload.rawLockByte { staged.buttonLocks[handle] = locked }
                else { staged.unknownSavedButtonLocks.insert(handle) }
                // The sbtn input paths at 0x67c57b and 0x67c940 test the
                // inherited enable byte through 0x5ad0dc.
                if payload.rawImageEnableFlag != 0, staged.buttonResources[handle] != nil {
                    staged.enabledButtons.insert(handle)
                }
                guard rectangle[2] >= rectangle[0], rectangle[3] >= rectangle[1] else {
                    throw ResourceError.rejected("saved_button_rectangle_inverted")
                }
                // 0x67bc12–0x67bc39 clamps both spans to 4096.
                let right = Int32(min(Int64(rectangle[2]), Int64(rectangle[0]) + 4096))
                let bottom = Int32(min(Int64(rectangle[3]), Int64(rectangle[1]) + 4096))
                staged.drawableRectangles[handle] = [rectangle[0], rectangle[1], right, bottom]
                guard payload.textStrings.count == 5, payload.rawTextMargins.count == 2,
                      payload.rawTextCursor >= 0 else {
                    throw ResourceError.rejected("saved_button_text_layout_unmapped")
                }
                var text = MessageObject()
                text.textBounds = [rectangle[0], rectangle[1], right, bottom]
                text.textMargins = payload.rawTextMargins
                text.kinsokuWordLength = payload.rawKinsokuWordLength
                text.asEnabled = payload.rawAsEnabled != 0
                text.apEnabled = payload.rawApEnabled != 0
                if let savedState {
                    let layout = try payload.textStrings[2...4].map { try $0.utf16Text(in: savedState) }
                    guard layout.allSatisfy({ $0.utf8.count <= 8192 }) else {
                        throw ResourceError.rejected("saved_button_text_layout_unmapped")
                    }
                    text.prohibitedLineStart = layout[0]
                    text.prohibitedLineEnd = layout[1]
                    text.ignoredReturnWords = layout[2]
                } else if payload.textStrings.contains(where: { $0.length != 0 }) {
                    throw ResourceError.rejected("saved_button_text_state_required")
                }
                if payload.returnSpacing != .zero || !text.ignoredReturnWords.isEmpty {
                    text.returnSpacing = (payload.returnSpacing.x, payload.returnSpacing.y)
                }
                staged.buttonTextBounds[handle] = [rectangle[0], rectangle[1], right, bottom]
                let hasSavedOutput = payload.rawTextCursor != 0 ||
                    payload.textStrings.prefix(2).contains(where: { $0.length != 0 })
                var textRestoreIssueCodes: [String] = []
                let primary = payload.textStrings[0]
                let secondary = payload.textStrings[1]
                let secondaryDuplicateCandidate = Self.isV11DuplicateSavedButtonText(
                    primary: primary, secondary: secondary, cursor: payload.rawTextCursor,
                    slotHeaderVersion: slotHeaderVersion)
                if hasSavedOutput {
                    // TButtonLib and TMessageLib share the 189-byte text
                    // record. V11's duplicated secondary slot is inferred only
                    // when the saved bytes and full primary cursor match.
                    if !staged.enabledButtons.contains(handle) { textRestoreIssueCodes.append("button_not_enabled") }
                    if payload.rawImageEnableFlag != 1 { textRestoreIssueCodes.append("image_enable_flag_not_one") }
                    if payload.rawCheckByte == nil { textRestoreIssueCodes.append("check_byte_unavailable") }
                    if payload.rawLockByte == nil { textRestoreIssueCodes.append("lock_byte_unavailable") }
                    if payload.rawAsEnabled > 1 || payload.rawApEnabled > 1 {
                        textRestoreIssueCodes.append("text_enable_flags_outside_profile")
                    }
                    if primary.length == 0 || primary.length > 16_384 {
                        textRestoreIssueCodes.append("primary_buffer_length_outside_profile")
                    }
                    if primary.length != Int(payload.rawTextCursor) * 2 {
                        textRestoreIssueCodes.append("primary_cursor_length_mismatch")
                    }
                    if secondary.length != 0 && !secondaryDuplicateCandidate {
                        textRestoreIssueCodes.append("secondary_buffer_nonempty")
                    }
                    var committedText: String?
                    if let savedState,
                       let value = try? primary.utf16Text(in: savedState),
                       value.data(using: .utf16LittleEndian)?.sha256Hex == primary.sha256 {
                        committedText = value
                    } else {
                        textRestoreIssueCodes.append(savedState == nil
                            ? "saved_text_state_unavailable" : "primary_buffer_decode_or_hash_mismatch")
                    }
                    if textRestoreIssueCodes.isEmpty, let committedText {
                        if let output = try? MessageObject.parseOutput(committedText) {
                            var restored = text
                            restored.committedRawOutput = committedText
                            restored.committedOutput = output
                            if restored.primaryTextWriteCandidate() != nil {
                                text = restored
                            } else {
                                textRestoreIssueCodes.append("primary_text_write_candidate_unavailable")
                            }
                        } else {
                            textRestoreIssueCodes.append("primary_output_parse_unsupported")
                        }
                    }
                }
                let unresolvedSavedOutput = hasSavedOutput && text.committedRawOutput == ""
                if unresolvedSavedOutput {
                    staged.unknownSavedButtonText.insert(handle)
                    if textRestoreIssueCodes.isEmpty { textRestoreIssueCodes.append("committed_primary_buffer_empty") }
                }
                if unresolvedSavedOutput || secondaryDuplicateCandidate {
                    if let savedState, rectangle == [rectangle[0], rectangle[1], right, bottom],
                       payload.fixedRecordOffset >= 0, payload.fixedRecordOffset <= savedState.count,
                       189 <= savedState.count - payload.fixedRecordOffset,
                       payload.textStrings.allSatisfy({ $0.length <= 16_384 }) {
                        let values = try payload.textStrings.map { try $0.utf16Text(in: savedState) }
                        guard zip(values, payload.textStrings).allSatisfy({ value, reference in
                            value.data(using: .utf16LittleEndian)?.sha256Hex == reference.sha256
                        }) else {
                            throw ResourceError.rejected("saved_button_text_roundtrip_identity")
                        }
                        let v12Tail = try payload.v12TextTail.map { reference in
                            guard reference.decodedOffset >= 0, reference.decodedOffset <= savedState.count,
                                  reference.length <= savedState.count - reference.decodedOffset else {
                                throw ResourceError.rejected("saved_button_v12_text_tail_bounds")
                            }
                            let start = savedState.startIndex + reference.decodedOffset
                            let tail = Data(savedState[start..<(start + reference.length)])
                            guard tail.sha256Hex == reference.sha256 else {
                                throw ResourceError.rejected("saved_button_v12_text_tail_identity")
                            }
                            return tail
                        }
                        staged.savedButtonTextOpaque[handle] = .init(
                            fixedRecord: savedState.subdata(in: payload.fixedRecordOffset..<(payload.fixedRecordOffset + 189)),
                            strings: values, v12Tail: v12Tail)
                    }
                }
                if hasSavedOutput {
                    let textRestored = text.committedRawOutput?.isEmpty == false
                    staged.savedButtonTextCandidateChecks.append(.init(
                        objectDecodedOffset: payload.decodedOffset,
                        enabled: staged.enabledButtons.contains(handle),
                        imageEnableFlag: payload.rawImageEnableFlag,
                        checkByteAvailable: payload.rawCheckByte != nil,
                        lockByteAvailable: payload.rawLockByte != nil,
                        asEnabledFlag: payload.rawAsEnabled,
                        apEnabledFlag: payload.rawApEnabled,
                        secondaryDuplicateCandidate: secondaryDuplicateCandidate,
                        primaryByteLength: payload.textStrings[0].length,
                        secondaryByteLength: payload.textStrings[1].length,
                        cursor: payload.rawTextCursor,
                        status: textRestored ? (secondaryDuplicateCandidate ? .inferred : .verified) : .unsupported,
                        issueCodes: textRestored ? [] : textRestoreIssueCodes))
                }
                staged.buttonText[handle] = text
                if let placement = payload.staticPlacement {
                    staged.buttonPlacement[handle] = [placement.x, placement.y, placement.z]
                }
                if let scale = payload.staticScale {
                    staged.savedButtonPlacementScale[handle] = SIMD2(scale.x, scale.y)
                }
                staged.buttonSP[handle] = payload.rawSP
                if let savedState {
                    let strings = try payload.userStrings.prefix(4).map { try $0.utf16Text(in: savedState) }
                    let populated = strings.enumerated().filter { !$0.element.isEmpty }
                    staged.buttonUserStrings[handle] = Dictionary(uniqueKeysWithValues: populated.map { ($0.offset, $0.element) })
                    if populated.count == 1, let first = populated.first, first.offset == 0,
                       let program, let destination = try? program.label(first.element),
                       program.ancestors[destination].isEmpty {
                        staged.buttonScriptTargets[handle] = first.element
                    }
                }
            }
            count += 1
        }
        self = staged
        return count
    }

    /// Stage inline image identities and verified static placement fields.
    struct SavedImageResource {
        let location: ScriptLocation
        var resourceName: String? = nil
        let width: Int
        let height: Int
        let memberCount: Int
        let hasExtendedContainerMetadata: Bool
        var isTheoraResource = false
        var motionCount: Int? = nil
        var motionUpdateThreshold: Int32? = nil
        var boundTextures: [Int32: ScriptLocation] = [:]
        var boundTextureNames: [Int32: String] = [:]
        var clearedBoundTextureSlots: Set<Int32> = []
        var standaloneVideoDuration: Int32? = nil
    }

    struct SavedTheoraResource: Sendable {
        let location: ScriptLocation
        let resourceName: String
        let naturalSize: (Int32, Int32)
        let durationTicks: Int32
    }

    mutating func stageSavedMessagePreviews(_ arrays: SaveVariableArrays, state: Data,
                                            resources: [Int: SavedImageResource]) throws -> Int {
        let messageRecords = arrays.records.filter { asciiLower($0.textFields[1]) == "msg" }
        let complete = messageRecords.allSatisfy { record in
            guard case .objectText(let elements) = record.values,
                  arrays.hasOwnedObjectReferences(record) else { return false }
            guard let binding = global[Data(asciiLower(record.textFields[0]).utf8)],
                  binding.elements.count == elements.count else { return false }
            return zip(elements, binding.elements).allSatisfy { element, value in
                guard let payload = element.messagePayload,
                      case .object(let handle) = value else { return false }
                return payload.decodedOffset >= 0 && messages[handle] != nil
            }
        }
        if complete { return messageRecords.count }
        return try stageSavedGlobalMessageIdentities(arrays, state: state, resources: resources)
    }

    /// Rebuild message object state, its primary text buffers, shared image
    /// fields, background clocks, and resource bindings from the saved payload.
    mutating func stageSavedGlobalMessageIdentities(_ arrays: SaveVariableArrays, state: Data,
                                                    resources: [Int: SavedImageResource]) throws -> Int {
        var staged = self
        var count = 0
        for record in arrays.records {
            guard asciiLower(record.textFields[1]) == "msg",
                  case .objectText(let elements) = record.values, !elements.isEmpty else { continue }
            guard arrays.hasOwnedObjectReferences(record), elements.allSatisfy({ $0.messagePayload != nil }),
                  try staged.declare(record.textFields[0], category: "gvar", type: "msg", count: elements.count),
                  let binding = staged.global[Data(asciiLower(record.textFields[0]).utf8)],
                  binding.elements.count == elements.count else {
                throw ResourceError.rejected("saved_message_binding_outside_profile")
            }
            for (element, value) in zip(elements, binding.elements) {
                guard case .object(let handle) = value, let payload = element.messagePayload,
                      let placement = payload.staticPlacement, let scale = payload.staticScale,
                      payload.drawableRectangle.count == 4, payload.rawTextMargins.count == 2,
                      payload.drawableRectangle[2] >= payload.drawableRectangle[0],
                      payload.drawableRectangle[3] >= payload.drawableRectangle[1],
                      payload.textureSlots.allSatisfy({ (0...32).contains($0.index) }),
                      payload.layerAuxiliaryFlags.length == 256,
                      payload.imageLibraryOffset >= 0,
                      payload.imageLibraryOffset <= state.count - 0xA5E else {
                    throw ResourceError.rejected("saved_message_layout_outside_profile")
                }
                let flagStart = payload.layerAuxiliaryFlags.decodedOffset
                let flagRange = flagStart..<(flagStart + payload.layerAuxiliaryFlags.length)
                guard flagRange.lowerBound >= 0, flagRange.upperBound <= state.count else {
                    throw ResourceError.rejected("saved_message_layer_flags_bounds")
                }
                let layerFlags = Data(state[flagRange])
                guard layerFlags.sha256Hex == payload.layerAuxiliaryFlags.sha256 else {
                    throw ResourceError.rejected("saved_message_layer_flags_identity")
                }
                func imageField(_ offset: Int) -> Int32 {
                    state.withUnsafeBytes {
                        Int32(littleEndian: $0.loadUnaligned(fromByteOffset: payload.imageLibraryOffset + offset,
                                                              as: Int32.self))
                    }
                }
                let resource = resources[payload.decodedOffset]
                let motionCount = resource?.motionCount ?? resource?.memberCount ?? 0
                // The native reader selects the action before restoring the layer clocks.
                // With a resolved action table the legacy reset tuple can also mean action 0 at time 0.
                let restoreZeroClockMotion = payload.isNativeResetMotionState &&
                    resource?.hasExtendedContainerMetadata == true && (resource?.motionCount ?? 0) > 0
                let usesNativeClock = payload.nativeActionIndex != 0 || payload.nativeActionElapsed != 0 ||
                    restoreZeroClockMotion
                let hasSavedMotion = usesNativeClock || !payload.isNativeResetMotionState
                let motionIndex = usesNativeClock ? payload.nativeActionIndex : payload.rawActionIndex
                let motionElapsed = usesNativeClock ? payload.nativeActionElapsed : payload.rawActionElapsed
                let motionClockRemainder = usesNativeClock ? payload.rawAnimationSpeed : payload.rawActionClockRemainder
                staged.savedObjectBaseWords[handle] = payload.baseRecordWord
                try staged.restoreVisualAnchor(payload.anchorName, from: state, handle: handle)
                if payload.imageSource != nil {
                    guard let resource else {
                        throw ResourceError.rejected("saved_message_background_resource_unresolved:object=\(payload.decodedOffset)")
                    }
                    let resourceSlots = Set(resource.boundTextures.keys)
                    let savedSlots = Set(payload.textureSlots.lazy
                        .filter { !arrays.isRedundantMessageBaseTexture($0, base: payload.imageSource) }
                        .map { Int32($0.index) })
                    guard resourceSlots == savedSlots else {
                        throw ResourceError.rejected(
                            "saved_message_background_texture_slots_unresolved:object=\(payload.decodedOffset):resource=\(resourceSlots.sorted()):saved=\(savedSlots.sorted())")
                    }
                    if payload.rawImageDrawGate != 0, resource.hasExtendedContainerMetadata, hasSavedMotion {
                        guard motionIndex >= 0, Int(motionIndex) < motionCount, motionElapsed >= 0,
                              motionClockRemainder == 0, payload.rawActionSpeed == 100,
                              !usesNativeClock || payload.rawActionClockRemainder == 100 else {
                            throw ResourceError.rejected(
                                "saved_message_background_motion_outside_profile:object=\(payload.decodedOffset):index=\(motionIndex):elapsed=\(motionElapsed):remainder=\(motionClockRemainder):speed=\(payload.rawActionSpeed):animation_speed=\(usesNativeClock ? payload.rawActionClockRemainder : payload.rawAnimationSpeed):motion_count=\(motionCount):member_count=\(resource.memberCount)")
                        }
                    } else if payload.rawImageDrawGate != 0,
                              !resource.hasExtendedContainerMetadata,
                              resource.memberCount > 1 || !resource.boundTextures.isEmpty {
                        throw ResourceError.rejected("saved_message_background_outside_profile")
                    }
                } else if !payload.textureSlots.isEmpty {
                    throw ResourceError.rejected(
                        "saved_message_background_textures_without_source:object=\(payload.decodedOffset):slots=\(payload.textureSlots.map(\.index).sorted())")
                }
                let text = try payload.primaryText(in: state)
                guard payload.textStrings.count == 5 else {
                    throw ResourceError.rejected("saved_message_layout_strings_outside_profile")
                }
                let layoutStrings = try payload.textStrings[2...4].map { reference in
                    guard reference.length <= 16_384 else {
                        throw ResourceError.rejected("saved_message_layout_strings_outside_profile")
                    }
                    let value = try reference.utf16Text(in: state)
                    guard value.utf8.count <= 8192 else {
                        throw ResourceError.rejected("saved_message_layout_strings_outside_profile")
                    }
                    return value
                }
                var message = MessageObject()
                message.placement = [placement.x, placement.y, placement.z]
                message.transform = .init(depth: 0, scale: [scale.x, scale.y, scale.z],
                                          rotation: [0, 0, 0], loop: 0)
                let rectangle = payload.drawableRectangle
                message.textBounds = [rectangle[0], rectangle[1],
                    Int32(min(Int64(rectangle[2]), Int64(rectangle[0]) + 4096)),
                    Int32(min(Int64(rectangle[3]), Int64(rectangle[1]) + 4096))]
                message.textMargins = payload.rawTextMargins
                message.prohibitedLineStart = layoutStrings[0]
                message.prohibitedLineEnd = layoutStrings[1]
                message.ignoredReturnWords = layoutStrings[2]
                message.kinsokuWordLength = payload.rawKinsokuWordLength
                if payload.returnSpacing != .zero || !message.ignoredReturnWords.isEmpty {
                    message.returnSpacing = (payload.returnSpacing.x, payload.returnSpacing.y)
                }
                message.asEnabled = payload.rawAsEnabled != 0
                message.apEnabled = payload.rawApEnabled != 0
                message.enabled = payload.rawImageEnableFlag != 0
                message.backgroundDrawGate = payload.rawImageDrawGate != 0
                message.backgroundAnimationSpeed = usesNativeClock ? 0 : payload.rawAnimationSpeed
                message.backgroundPlaybackSpeed = payload.rawActionSpeed
                message.background = resource?.location
                message.backgroundName = resource?.resourceName
                message.backgroundBoundImages = resource?.boundTextures ?? [:]
                message.backgroundBoundImageNames = resource?.boundTextureNames ?? [:]
                message.backgroundMemberCount = resource?.memberCount ?? 0
                message.backgroundHasExtendedContainerMetadata = resource?.hasExtendedContainerMetadata ?? false
                message.backgroundLayerAuxiliaryFlags = Array(layerFlags)
                message.volumeType = imageField(0x8b0)
                message.inputMask = imageField(0x8bd)
                message.outputMask = imageField(0x8c1)
                message.drawChannel = imageField(0x8a0)
                message.alignment = (imageField(0x8f1), imageField(0x8f5))
                if payload.rawImageDrawGate != 0, (resource?.motionCount ?? 0) > 0, hasSavedMotion {
                    message.backgroundSelectedMember = motionIndex
                    message.backgroundMotionStartTick = staged.visualTicks - Int64(motionElapsed)
                    message.backgroundSavedLayerTimeSnapshot = .init(
                        times: SaveLayerClockWords.runtimeFloatBitPatterns(fromSavedWords: payload.layerTiming.timeWords),
                        auxiliary: SaveLayerClockWords.runtimeFloatBitPatterns(fromSavedWords: payload.layerTiming.auxiliaryWords),
                        visualTick: staged.visualTicks)
                    if let threshold = resource?.motionUpdateThreshold, threshold > 0 {
                        message.backgroundMotionElapsedBeforeSpeedChange = Int64(motionElapsed) * 100
                        message.backgroundRestoredMotionThreshold = Int64(threshold) * 100
                        message.backgroundRestoredMotionRemainder = Int64(motionClockRemainder) * 100
                    }
                }
                let strings = try payload.userStrings.prefix(8).map { try $0.utf16Text(in: state) }
                if strings.contains(where: { !$0.isEmpty }) {
                    staged.buttonUserStrings[handle] = Dictionary(uniqueKeysWithValues:
                        strings.enumerated().filter { !$0.element.isEmpty }.map { ($0.offset, $0.element) })
                }
                message.committedOutput = text.displayedOutput
                message.pendingOutput = text.pendingOutput
                message.committedRawOutput = text.displayed
                message.pendingRawOutput = text.pending
                staged.messages[handle] = message
            }
            count += 1
        }
        try staged.validate()
        self = staged
        return count
    }

    /// Rebuild `theora` movie objects, placement, playback clocks, and asset bindings.
    mutating func stageSavedGlobalTheoraObjects(_ arrays: SaveVariableArrays, state: Data,
                                               resources: [Int: SavedTheoraResource]) throws -> Int {
        var staged = self
        var count = 0
        for record in arrays.records {
            guard asciiLower(record.textFields[1]) == "theora",
                  case .objectText(let elements) = record.values, !elements.isEmpty else { continue }
            guard elements.count == 1,
                  arrays.hasOwnedObjectReferences(record),
                  let element = elements.first, let payload = element.theoraPayload,
                  try staged.declare(record.textFields[0], category: "gvar", type: "theora", count: 1),
                  let binding = staged.global[Data(asciiLower(record.textFields[0]).utf8)],
                  binding.elements.count == 1,
                  case .object(let handle) = binding.elements[0] else {
                throw ResourceError.rejected("saved_theora_binding_outside_profile")
            }
            staged.savedObjectBaseWords[handle] = payload.baseRecordWord
            var movie = MovieObject(initialized: true)
            movie.placement = [payload.x, payload.y, payload.z]
            movie.currentTimeTicks = payload.currentTimeTicks
            movie.playing = payload.playing
            movie.enabled = payload.enabled
            movie.volume = payload.volume
            movie.volumeTarget = payload.volumeType
            movie.videoOnly = payload.videoOnly
            movie.inputMask = payload.inputMask
            movie.outputMask = payload.outputMask
            movie.blendMode = payload.blendMode
            movie.loop = payload.loop
            movie.pendingLoop = payload.loop
            movie.field125 = payload.field125
            movie.textureFilter = payload.textureFilter == 0 ? nil : payload.textureFilter
            if payload.filenameLength > 0 {
                guard let resource = resources[payload.decodedOffset] else {
                    throw ResourceError.rejected("saved_theora_resource_unresolved:object=\(payload.decodedOffset)")
                }
                movie.resource = resource.location
                movie.resourceName = try payload.filenameString(in: state)
                movie.naturalSize = resource.naturalSize
                movie.size = (payload.width, payload.height)
                movie.durationTicks = resource.durationTicks
                if payload.playing {
                    movie.remainingTicks = payload.loop
                        ? 0
                        : max(0, resource.durationTicks - max(0, payload.currentTimeTicks))
                }
            } else if payload.enabled || payload.playing {
                throw ResourceError.rejected("saved_theora_active_without_filename:object=\(payload.decodedOffset)")
            }
            staged.movies[handle] = movie
            count += 1
        }
        try staged.validate()
        self = staged
        return count
    }

    mutating func stageSavedGlobalImageIdentities(_ arrays: SaveVariableArrays,
                                                  resources: [Int: SavedImageResource] = [:],
                                                  savedState: Data? = nil,
                                                  researchVideoProfiles: [String: ResearchVideoSaveProfile] = [:],
                                                  usesDefaultRandomTable: Bool = false,
                                                  slotHeaderVersion: Int32 = 10) throws -> Int {
        var staged = self
        var count = 0
        for record in arrays.records {
            let type = asciiLower(record.textFields[1])
            guard ["img", "simg"].contains(type),
                  case .objectText(let elements) = record.values, !elements.isEmpty,
                  arrays.hasOwnedObjectReferences(record),
                  elements.allSatisfy({ $0.imagePayload != nil }) else { continue }
            guard try staged.declare(record.textFields[0], category: "gvar", type: type, count: elements.count) else {
                throw ResourceError.rejected("save_global_image_binding_identity")
            }
            let key = Data(asciiLower(record.textFields[0]).utf8)
            guard let binding = staged.global[key], binding.elements.count == elements.count else {
                throw ResourceError.rejected("save_global_image_binding_identity")
            }
            for (element, value) in zip(elements, binding.elements) {
                guard case .object(let handle) = value, let payload = element.imagePayload else {
                    throw ResourceError.rejected("save_global_image_binding_identity")
                }
                staged.savedObjectBaseWords[handle] = payload.baseRecordWord
                try staged.restoreVisualAnchor(payload.anchorName, from: savedState, handle: handle)
                guard payload.filterNames.count == 32 else {
                    throw ResourceError.rejected("saved_image_filter_names_count")
                }
                staged.images[handle]?.miFlag = payload.miFlag
                if let savedState {
                    let names = try payload.filterNames.map { try $0.utf16Text(in: savedState) }
                    staged.images[handle]?.filterOverrides = Dictionary(uniqueKeysWithValues:
                        names.enumerated().filter { !$0.element.isEmpty }.map { (Int32($0.offset), $0.element) })
                } else if payload.filterNames.contains(where: { $0.length != 0 }) {
                    throw ResourceError.rejected("saved_image_filter_names_state_required")
                }
                if let group = payload.generatorGroup {
                    guard let savedState,
                          payload.generatorGroupRecords.count == 1 else {
                        throw ResourceError.rejected("saved_image_generator_group_unmapped")
                    }
                    let generator = payload.generatorGroupRecords[0]
                    let descriptor = try group.utf16Text(in: savedState)
                    guard generator.version == 3, let clock = generator.rawWordsAt04.first,
                          generator.decodedOffset >= 0, generator.decodedOffset <= savedState.count - 56,
                          let expected = try? V11CameraSaveState.imageFilterRecord(descriptor, clock: clock,
                              usesDefaultRandomTable: usesDefaultRandomTable),
                          savedState.dropFirst(generator.decodedOffset).prefix(56).elementsEqual(expected) else {
                        throw ResourceError.rejected("saved_image_generator_group_state_unmapped")
                    }
                    staged.images[handle]?.generatorFilterRequests = [descriptor]
                    staged.images[handle]?.generatorFilterModeClock = generator.rawWordsAt04[0]
                }
                let resource = resources[payload.decodedOffset]
                if let descriptors = staged.images[handle]?.generatorFilterRequests,
                   descriptors.contains(where: K04RandomBezierProfile.supports) {
                    guard K04RandomBezierProfile.matches(source: resource?.location, member: 0,
                        bindings: resource?.boundTextures ?? [:], descriptors: descriptors) else {
                        throw ResourceError.rejected("saved_k04_random_image_binding")
                    }
                }
                let filters = staged.images[handle]?.filterOverrides ?? [:]
                let usesResearchClock = resource.map { source in
                    researchVideoProfiles[source.location.sourceSHA256]?.matches(source.location, filters: filters) == true
                } ?? false
                let nativeVideo = resource?.isTheoraResource == true && !usesResearchClock
                let hasMotionResource = resource?.hasExtendedContainerMetadata == true && resource?.isTheoraResource == false
                let v11SpeedBits = hasMotionResource || nativeVideo ? payload.nativeV11AnimationSpeedBits : nil
                let usesV11Clock = v11SpeedBits != nil
                // Older local ABMP slots wrote elapsed time at +0x894 and
                // animation speed at +0x814. The native clock leaves +0x894
                // clear and uses +0x898, +0x810 and +0x814 for its three values.
                let nativeMotion = hasMotionResource && (usesV11Clock || (payload.rawActionElapsed == 0 &&
                    payload.nativeLayerRemainder >= 0 && Float(exactly: payload.nativeLayerRemainder) != nil &&
                    (0...3000).contains(payload.nativeAnimationSpeed) &&
                    (payload.nativeActionElapsed > 0 ||
                     (payload.nativeActionElapsed == 0 && payload.nativeAnimationSpeed == 100 &&
                      payload.nativeLayerRemainder == 0))))
                let nativeClock = nativeVideo || nativeMotion
                let actionIndex = usesV11Clock ? payload.nativeActionIndex : payload.rawActionIndex
                let actionElapsed = nativeClock ? payload.nativeActionElapsed : payload.rawActionElapsed
                let layerRemainder = nativeClock ? payload.nativeLayerRemainder : payload.rawActionClockRemainder
                let animationSpeed: Int32
                if let v11SpeedBits {
                    guard layerRemainder == 0, let speed = Int32(exactly: Float(bitPattern: v11SpeedBits)),
                          (0...3000).contains(speed) else {
                        throw ResourceError.rejected("saved_image_v11_action_clock_outside_profile:\(payload.decodedOffset)")
                    }
                    animationSpeed = speed
                } else {
                    animationSpeed = nativeClock ? payload.nativeAnimationSpeed : payload.rawAnimationSpeed
                }
                let legacyMotionAtOrigin = !nativeClock && hasMotionResource && payload.rawActionElapsed == 0 &&
                    payload.rawActionClockRemainder == 0 && (1...3000).contains(payload.rawAnimationSpeed) &&
                    payload.rawAnimationSpeed != 100
                staged.images[handle]?.hasIndependentActionClock = nativeMotion || legacyMotionAtOrigin ||
                    (nativeVideo && usesV11Clock)
                if nativeMotion {
                    staged.images[handle]?.layerClockRemainder = Float(layerRemainder)
                }
                // The local fixed-record v10 writer stores zero at +0x814 for
                // an unset animation speed. A v11 native motion record carries
                // its explicit speed separately, including an actual zero.
                // Restore the legacy default before a later ps command makes
                // the animation clock independent of the wave multiplier.
                let legacyImplicitAnimationSpeed = slotHeaderVersion == 11 && hasMotionResource && !nativeClock &&
                    payload.drawSettings.recordVersion == 10 && payload.rawAnimationSpeed == 0 &&
                    payload.rawActionClockRemainder == 0 && payload.rawActionSpeed == 100 &&
                    payload.nativeActionIndex == 0 && payload.nativeActionElapsed == 0
                staged.images[handle]?.animationSpeed = legacyImplicitAnimationSpeed ? nil : min(3000, max(0, animationSpeed))
                staged.images[handle]?.playbackSpeed = min(3000, max(0, payload.rawActionSpeed))
                guard payload.userIntegerWords.count == 8 else {
                    throw ResourceError.rejected("saved_image_user_integer_count")
                }
                staged.buttonUserIntegers[handle] = Dictionary(uniqueKeysWithValues:
                    payload.userIntegerWords.prefix(4).enumerated().map { ($0.offset, $0.element) })
                guard payload.userStrings.count == 8 else {
                    throw ResourceError.rejected("saved_image_user_string_count")
                }
                if let savedState {
                    let reference = payload.layerAuxiliaryFlags
                    let range = reference.decodedOffset..<(reference.decodedOffset + reference.length)
                    guard reference.length == 256, range.lowerBound >= 0, range.upperBound <= savedState.count,
                          Data(savedState[range]).sha256Hex == reference.sha256 else {
                        throw ResourceError.rejected("saved_image_layer_flags_identity")
                    }
                    staged.images[handle]?.layerAuxiliaryFlags = Array(savedState[range])
                } else if resource?.hasExtendedContainerMetadata == true {
                    throw ResourceError.rejected("saved_image_layer_flags_state_required")
                }
                if let savedState {
                    let strings = try payload.userStrings.prefix(4).map { try $0.utf16Text(in: savedState) }
                    staged.buttonUserStrings[handle] = Dictionary(uniqueKeysWithValues:
                        strings.enumerated().filter { !$0.element.isEmpty }.map { ($0.offset, $0.element) })
                } else if payload.userStrings.prefix(4).contains(where: { $0.length != 0 }) {
                    throw ResourceError.rejected("saved_image_user_string_state_required")
                }
                guard payload.drawGate == 0 || payload.staticOpacity != nil || payload.opacityTransition != nil else {
                    throw ResourceError.rejected("saved_drawable_image_opacity_unrestored:\(payload.decodedOffset)")
                }
                guard payload.drawGate == 0 || payload.staticPlacement != nil || payload.activePlacement != nil else {
                    throw ResourceError.rejected("saved_drawable_image_placement_unrestored:\(payload.decodedOffset)")
                }
                guard payload.drawGate == 0 || payload.staticScale != nil else {
                    throw ResourceError.rejected("saved_drawable_image_scale_or_transform_unrestored:\(payload.decodedOffset)")
                }
                if let resource {
                    if resource.isTheoraResource {
                        let supportedPlaybackSpeed = nativeVideo && usesV11Clock
                            ? (0...3000).contains(payload.rawActionSpeed) : payload.rawActionSpeed == 100
                        guard actionIndex == -1 ||
                            (actionIndex == 0 && actionElapsed >= 0 &&
                             layerRemainder == 0 && supportedPlaybackSpeed &&
                             (!nativeVideo || animationSpeed == 0 || animationSpeed == 100)) else {
                            throw ResourceError.rejected("saved_video_image_clock_outside_profile:\(payload.decodedOffset)")
                        }
                    }
                    staged.images[handle]?.resource = resource.location
                    staged.images[handle]?.resourceName = resource.resourceName
                    staged.images[handle]?.boundImages = resource.boundTextures
                    staged.images[handle]?.boundImageNames = resource.boundTextureNames
                    staged.images[handle]?.clearedBoundImages = resource.clearedBoundTextureSlots
                    staged.images[handle]?.width = resource.width > 0 ? resource.width : nil
                    staged.images[handle]?.height = resource.height > 0 ? resource.height : nil
                    staged.images[handle]?.memberCount = resource.memberCount
                    staged.images[handle]?.hasExtendedContainerMetadata = resource.hasExtendedContainerMetadata
                    staged.images[handle]?.isTheoraResource = resource.isTheoraResource
                    if nativeVideo { staged.images[handle]?.standaloneVideoDuration = resource.standaloneVideoDuration }
                    if let count = resource.motionCount, actionIndex >= 0, Int(actionIndex) < count {
                        staged.images[handle]?.selectedMember = actionIndex
                        staged.images[handle]?.savedLayerTimeSnapshot = .init(
                            times: SaveLayerClockWords.runtimeFloatBitPatterns(fromSavedWords: payload.layerTiming.timeWords),
                            auxiliary: SaveLayerClockWords.runtimeFloatBitPatterns(fromSavedWords: payload.layerTiming.auxiliaryWords),
                            visualTick: staged.visualTicks)
                        if actionElapsed >= 0 {
                            staged.images[handle]?.motionStartTick = staged.visualTicks
                            staged.images[handle]?.motionElapsedBeforeSpeedChange = Int64(actionElapsed) * 100
                            staged.images[handle]?.playbackSpeed = min(3000, max(0, payload.rawActionSpeed))
                            if !nativeVideo, !legacyMotionAtOrigin,
                               let threshold = resource.motionUpdateThreshold, threshold > 0,
                               layerRemainder >= 0 {
                                staged.images[handle]?.restoredMotionThreshold = Int64(threshold) * 100
                                staged.images[handle]?.restoredMotionRemainder = nativeMotion ? 0 : Int64(layerRemainder) * 100
                            }
                        }
                    }
                }
                let descriptors = staged.images[handle]?.generatorFilterRequests ?? []
                let standaloneK04 = K04RandomBezierProfile.matchesStandaloneSource(resource?.location,
                    member: actionIndex, bindings: resource?.boundTextures ?? [:])
                let standaloneElapsed = resource.map {
                    $0.memberCount == 1 && !$0.hasExtendedContainerMetadata && !$0.isTheoraResource &&
                        $0.boundTextures.isEmpty
                } == true && actionIndex == 0 && payload.rawActionElapsed > 0
                // The disabled K18 background retains a legacy +0x814
                // speed mirror of 100 alongside the ordinary +0x894 clock.
                // Its native clock fields and layer clocks remain zero.
                let inactiveK18Clock = slotHeaderVersion == 11 && resource.map {
                    K18SepiaFilterProfile.matchesInactiveClockBackground($0.location) &&
                        $0.memberCount == 1 && !$0.hasExtendedContainerMetadata &&
                        !$0.isTheoraResource && $0.boundTextures.isEmpty
                } == true && payload.enableFlag == 0 && payload.drawGate == 0 &&
                    payload.nativeActionIndex == 0 && payload.nativeActionElapsed == 0 &&
                    payload.rawAnimationSpeed == 100 &&
                    filters.isEmpty && descriptors.isEmpty
                // The active white K18 overlay uses the same legacy clock
                // mirror. Require the pinned source and observed fixed state.
                let activeK18WhiteClock = slotHeaderVersion == 11 && resource.map {
                    K18SepiaFilterProfile.matchesActiveWhiteClockSource($0.location) &&
                        $0.memberCount == 1 && !$0.hasExtendedContainerMetadata &&
                        !$0.isTheoraResource && $0.boundTextures.isEmpty
                } == true && payload.enableFlag == 1 && payload.drawGate == 1 &&
                    payload.nativeActionIndex == 0 && payload.nativeActionElapsed == 0 &&
                    payload.rawAnimationSpeed == 100 && payload.staticOpacity == 255 &&
                    payload.staticPlacement == SIMD3<Int32>(640, 360, 0) &&
                    filters.isEmpty && descriptors.isEmpty
                if descriptors.contains(where: K04RandomBezierProfile.supports) ||
                    (standaloneK04 && descriptors.isEmpty) || standaloneElapsed {
                    // A standalone image with a positive legacy action clock
                    // retains member 0 without an ABMP motion table. The K04
                    // image also needs this path at the action origin.
                    guard let resource, resource.memberCount == 1, !resource.hasExtendedContainerMetadata,
                          !resource.isTheoraResource, actionIndex == 0, payload.rawActionElapsed >= 0,
                          payload.rawActionSpeed == 100, payload.rawActionClockRemainder == 0,
                          (payload.rawAnimationSpeed == 0 || inactiveK18Clock || activeK18WhiteClock),
                          payload.layerTiming.timeWords.allSatisfy({ $0 == 0 }) else {
                        let source = resource?.location.sourceSHA256 ?? "none"
                        throw ResourceError.rejected(
                            "saved_k04_random_action_clock:source=\(source):version=\(slotHeaderVersion):members=\(resource?.memberCount ?? -1):extended=\(resource?.hasExtendedContainerMetadata ?? false):theora=\(resource?.isTheoraResource ?? false):action=\(actionIndex):elapsed=\(payload.rawActionElapsed):speed=\(payload.rawActionSpeed):remainder=\(payload.rawActionClockRemainder):animation=\(payload.rawAnimationSpeed):inactive_k18=\(inactiveK18Clock):enabled=\(payload.enableFlag):draw=\(payload.drawGate):filters=\(filters.count):generators=\(descriptors.count):times_nonzero=\(payload.layerTiming.timeWords.filter { $0 != 0 }.count)")
                    }
                    staged.images[handle]?.selectedMember = 0
                    staged.images[handle]?.motionStartTick = staged.visualTicks
                    staged.images[handle]?.motionElapsedBeforeSpeedChange = Int64(payload.rawActionElapsed) * 100
                    staged.images[handle]?.playbackSpeed = payload.rawActionSpeed
                    staged.images[handle]?.savedLayerTimeSnapshot = .init(
                        times: SaveLayerClockWords.runtimeFloatBitPatterns(fromSavedWords: payload.layerTiming.timeWords),
                        auxiliary: SaveLayerClockWords.runtimeFloatBitPatterns(fromSavedWords: payload.layerTiming.auxiliaryWords),
                        visualTick: staged.visualTicks)
                }
                staged.images[handle]?.savedDrawGate = payload.drawGate != 0
                staged.images[handle]?.enabled = payload.enableFlag != 0
                let settings = payload.drawSettings
                staged.images[handle]?.drawChannel = settings.channel
                staged.images[handle]?.inputMask = settings.inputMask
                staged.images[handle]?.outputMask = settings.outputMask
                staged.images[handle]?.tabOrder = settings.tabOrder
                // V11 stores the host blend separately from the motion key.
                staged.images[handle]?.blendMode = settings.blendMode
                // The writer stores zero for an unset filter. Keep the renderer's
                // motion sampling fallback for slots with this default.
                if settings.textureFilter != 0 {
                    staged.images[handle]?.textureFilter = settings.textureFilter
                }
                if payload.alignment != .zero {
                    staged.images[handle]?.alignment = (payload.alignment.x, payload.alignment.y)
                }
                if let placement = payload.staticPlacement {
                    staged.images[handle]?.placement = [placement.x, placement.y, placement.z]
                } else if let motion = payload.activePlacement {
                    staged.images[handle]?.placement = [motion.origin.x, motion.origin.y, motion.origin.z]
                    staged.placementTransitions[handle] = .init(
                        destination: [motion.destination.x, motion.destination.y, motion.destination.z],
                        duration: motion.duration, elapsed: motion.duration - motion.remaining,
                        destinationTransform: .init(depth: 0, scale: [motion.destinationScale.x, motion.destinationScale.y, motion.destinationScale.z],
                                                    rotation: [0, 0, 0], loop: 0),
                        savedMode: motion.mode)
                }
                if let fade = payload.opacityTransition {
                    staged.images[handle]?.immediateOpacity = fade.origin
                    staged.images[handle]?.opacityEndpoint = (fade.target, fade.remaining, fade.duration, fade.repeats)
                } else if let opacity = payload.staticOpacity {
                    staged.images[handle]?.immediateOpacity = opacity
                }
                if let scale = payload.staticScale {
                    staged.images[handle]?.transform = .init(depth: 0, scale: [scale.x, scale.y, scale.z],
                                                              rotation: [0, 0, 0], loop: 0)
                }
                staged.images[handle]?.savedPlacementMode = payload.rawPlacementMode
                staged.images[handle]?.savedPlacementStrength = payload.rawPlacementStrength
            }
            count += 1
        }
        self = staged
        return count
    }
}
