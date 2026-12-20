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

    func validateSavedImageFilters(_ validator: @Sendable (ScriptLocation, String) throws -> Void,
                                      videoProfiles: [String: ResearchVideoSaveProfile] = [:]) throws -> Int {
        var count = 0
        for image in images.values where !image.filterOverrides.isEmpty {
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
                    // V11 retains the matching text buffers while a button is disabled.
                    // Validate them now so the script can re-enable the button later.
                    let enabled = staged.enabledButtons.contains(handle)
                    let retainedDisabledText = secondaryDuplicateCandidate && !enabled && payload.rawImageEnableFlag == 0
                    if !retainedDisabledText {
                        if !enabled { textRestoreIssueCodes.append("button_not_enabled") }
                        if payload.rawImageEnableFlag != 1 { textRestoreIssueCodes.append("image_enable_flag_not_one") }
                    }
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
        var snowBasicSetReleased = false
        var standaloneVideoDuration: Int32? = nil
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
                // Older local Snow slots copied message enablement into both
                // gate bytes. A positive +898 is only written with a selected
                // +808 action (SaveVisualObjectEncoder+Messages). Layer clocks
                // stay frozen while hidden. Do not infer action zero from a
                // reset-only record, or turn on either gate during restore.
                let hiddenSnowWindow = payload.rawImageEnableFlag == 0 && payload.rawImageDrawGate == 0 &&
                    resource?.location.sourceSHA256 == "19eacc32755b0f71334e17fac78e5bcf261e022e6f6031a4042c85618686d463" &&
                    resource?.hasExtendedContainerMetadata == true && resource?.motionCount == 2 &&
                    payload.nativeActionIndex == 0 && payload.nativeActionElapsed > 0 &&
                    payload.isNativeResetMotionState && payload.textureSlots.isEmpty &&
                    payload.layerTiming.timeWords.allSatisfy { $0 == 0 } &&
                    payload.layerTiming.auxiliaryWords.allSatisfy { $0 == 0 }
                let restoreBackgroundAction = payload.rawImageDrawGate != 0 || hiddenSnowWindow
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
                    if restoreBackgroundAction, resource.hasExtendedContainerMetadata, hasSavedMotion {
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
                if restoreBackgroundAction, (resource?.motionCount ?? 0) > 0, hasSavedMotion {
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

    mutating func stageSavedGlobalImageIdentities(_ arrays: SaveVariableArrays,
                                                  resources: [Int: SavedImageResource] = [:],
                                                  savedState: Data? = nil,
                                                  researchVideoProfiles: [String: ResearchVideoSaveProfile] = [:]) throws -> Int {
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
                          let expected = try? V11CameraSaveState.imageFilterRecord(descriptor, clock: clock),
                          savedState.dropFirst(generator.decodedOffset).prefix(56).elementsEqual(expected) else {
                        throw ResourceError.rejected("saved_image_generator_group_state_unmapped")
                    }
                    staged.images[handle]?.generatorFilterRequests = [descriptor]
                    staged.images[handle]?.generatorFilterModeClock = generator.rawWordsAt04[0]
                }
                let resource = resources[payload.decodedOffset]
                let filters = staged.images[handle]?.filterOverrides ?? [:]
                let usesResearchClock = resource.map { source in
                    researchVideoProfiles[source.location.sourceSHA256]?.matches(source.location, filters: filters) == true
                } ?? false
                let nativeVideo = resource?.isTheoraResource == true && !usesResearchClock
                let profiledMovie = nativeVideo && (resource?.location.sourceSHA256 == ScriptMovieHeader.snowSpeedLinesDigest ||
                    resource?.location.sourceSHA256 == ScriptMovieHeader.snowFilmOverlayDigest ||
                    resource.map({ ScriptMovieHeader.snowSixtyHzDigests.contains($0.location.sourceSHA256) ||
                        ScriptMovieHeader.snowFirstPass[$0.location.sourceSHA256] != nil ||
                        ScriptMovieHeader.snowLightLayers[$0.location.sourceSHA256] != nil }) == true)
                if profiledMovie || payload.fixedSnowRotation != nil {
                    // The V11 image writer persists bm at +9b5. Do not infer
                    // Screen or Overlay from the filename when resuming a different state.
                    let record = payload.fixedRecord
                    guard let savedState, record.length == 0xa5e, record.decodedOffset >= 0,
                          record.decodedOffset <= savedState.count - record.length else {
                        throw ResourceError.rejected("snow_video_blend_record_bounds")
                    }
                    let start = savedState.startIndex + record.decodedOffset
                    let fixed = Data(savedState[start..<(start + record.length)])
                    guard fixed.sha256Hex == record.sha256 else {
                        throw ResourceError.rejected("snow_video_blend_record_identity")
                    }
                    staged.images[handle]?.blendMode = fixed.withUnsafeBytes {
                        Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 0x9b5, as: Int32.self))
                    }
                }
                // Older local ABMP slots wrote elapsed time at +0x894 and
                // animation speed at +0x814. The native clock leaves +0x894
                // clear and uses +0x898, +0x810 and +0x814 for its three values.
                let nativeMotion = resource?.hasExtendedContainerMetadata == true &&
                    resource?.isTheoraResource == false && payload.rawActionElapsed == 0 &&
                    payload.nativeLayerRemainder >= 0 && Float(exactly: payload.nativeLayerRemainder) != nil &&
                    (0...3000).contains(payload.nativeAnimationSpeed) &&
                    (payload.nativeActionElapsed > 0 ||
                     (payload.nativeActionElapsed == 0 && payload.nativeAnimationSpeed == 100 &&
                      payload.nativeLayerRemainder == 0))
                let nativeClock = nativeVideo || nativeMotion
                let actionElapsed = nativeClock ? payload.nativeActionElapsed : payload.rawActionElapsed
                let layerRemainder = nativeClock ? payload.nativeLayerRemainder : payload.rawActionClockRemainder
                // A vacant IMO_Image still carries the constructor's speed at
                // +810. +814 is zero in this reset tuple, not a request to
                // pause a future movie. An existing video's explicit zero
                // remains authoritative, as does a later script speed setter.
                let vacantImage = resource == nil && payload.imageSource == nil &&
                    key == Data("imo_image".utf8) && payload.textureSlots.isEmpty &&
                    payload.rawActionIndex == 0 && payload.rawActionElapsed == 0 &&
                    payload.nativeActionElapsed == 0 && payload.nativeAnimationSpeed == 100 &&
                    payload.nativeLayerRemainder == 0 && payload.rawActionSpeed == 100 &&
                    payload.layerTiming.timeWords.allSatisfy { $0 == 0 } &&
                    payload.layerTiming.auxiliaryWords.allSatisfy { $0 == 0 }
                let animationSpeed = nativeClock || vacantImage ? payload.nativeAnimationSpeed : payload.rawAnimationSpeed
                let legacyMotionAtOrigin = !nativeClock && resource?.hasExtendedContainerMetadata == true &&
                    resource?.isTheoraResource == false && payload.rawActionElapsed == 0 &&
                    payload.rawActionClockRemainder == 0 && (1...3000).contains(payload.rawAnimationSpeed) &&
                    payload.rawAnimationSpeed != 100
                staged.images[handle]?.hasIndependentActionClock = nativeMotion || legacyMotionAtOrigin
                if nativeMotion {
                    staged.images[handle]?.layerClockRemainder = Float(layerRemainder)
                }
                staged.images[handle]?.animationSpeed = min(3000, max(0, animationSpeed))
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
                        guard payload.rawActionIndex == -1 ||
                            (payload.rawActionIndex == 0 && actionElapsed >= 0 &&
                             layerRemainder == 0 && payload.rawActionSpeed == 100 &&
                             (!nativeVideo || animationSpeed == 0 || animationSpeed == 100)) else {
                            throw ResourceError.rejected("saved_video_image_clock_outside_profile:\(payload.decodedOffset)")
                        }
                    }
                    staged.images[handle]?.resource = resource.location
                    staged.images[handle]?.resourceName = resource.resourceName
                    staged.images[handle]?.boundImages = resource.boundTextures
                    staged.images[handle]?.boundImageNames = resource.boundTextureNames
                    staged.images[handle]?.snowBasicSetReleased = resource.snowBasicSetReleased
                    staged.images[handle]?.width = resource.width > 0 ? resource.width : nil
                    staged.images[handle]?.height = resource.height > 0 ? resource.height : nil
                    staged.images[handle]?.memberCount = resource.memberCount
                    staged.images[handle]?.hasExtendedContainerMetadata = resource.hasExtendedContainerMetadata
                    staged.images[handle]?.isTheoraResource = resource.isTheoraResource
                    if nativeVideo { staged.images[handle]?.standaloneVideoDuration = resource.standaloneVideoDuration }
                    if let count = resource.motionCount, payload.rawActionIndex >= 0,
                       Int(payload.rawActionIndex) < count {
                        staged.images[handle]?.selectedMember = payload.rawActionIndex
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
                staged.images[handle]?.savedDrawGate = payload.drawGate != 0
                staged.images[handle]?.enabled = payload.enableFlag != 0
                let settings = payload.drawSettings
                staged.images[handle]?.drawChannel = settings.channel
                staged.images[handle]?.inputMask = settings.inputMask
                staged.images[handle]?.outputMask = settings.outputMask
                staged.images[handle]?.tabOrder = settings.tabOrder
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
                    guard !motion.snowSpin || staged.images[handle]?.resource?.sourceSHA256 ==
                        "bcac4d54a7a932e13c802c1294601497c5fb59ae06399798cb6fa793f011b17c" else {
                        throw ResourceError.rejected("saved_rotation_source_unverified")
                    }
                    staged.images[handle]?.placement = [motion.origin.x, motion.origin.y, motion.origin.z]
                    staged.placementTransitions[handle] = .init(
                        destination: [motion.destination.x, motion.destination.y, motion.destination.z],
                        duration: motion.duration, elapsed: motion.duration - motion.remaining,
                        destinationTransform: .init(depth: 0, scale: [motion.destinationScale.x, motion.destinationScale.y, motion.destinationScale.z],
                                                    rotation: [0, 0, motion.snowSpin ? -360 : 0], loop: motion.snowSpin ? -1 : 0),
                        savedMode: motion.mode)
                }
                if let fade = payload.opacityTransition {
                    staged.images[handle]?.immediateOpacity = fade.origin
                    staged.images[handle]?.opacityEndpoint = (fade.target, fade.remaining, fade.duration, fade.repeats)
                } else if let opacity = payload.staticOpacity {
                    staged.images[handle]?.immediateOpacity = opacity
                }
                if let rotation = payload.fixedSnowRotation {
                    guard let scale = payload.staticScale, payload.staticPlacement != nil,
                          payload.activePlacement == nil, payload.textureSlots.isEmpty,
                          rotation.matches(resource?.location, scale: [scale.x, scale.y, scale.z],
                                           enabled: payload.enableFlag != 0, drawable: payload.drawGate != 0) else {
                        throw ResourceError.rejected("saved_fixed_rotation_source_unverified")
                    }
                }
                if let scale = payload.staticScale {
                    staged.images[handle]?.transform = .init(depth: 0, scale: [scale.x, scale.y, scale.z],
                                                              rotation: payload.fixedSnowRotation?.angles ?? [0, 0, 0], loop: 0)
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
