import Foundation

package struct LegacyV5ButtonPayloadSubsegmentProbe: Encodable, Sendable {
    package let independentSubsegmentsStatus: EvidenceStatus
    package let buttonSpecificStateStatus: EvidenceStatus
    package let buttonSpecificStateIssueCode: String?
    package let sceneImageCandidateStatus: EvidenceStatus
    package let sceneEnabledCandidate: Bool?
    package let sceneDrawGateCandidate: Bool?
    package let sceneMemberCount: Int?
    package let sceneExtendedContainerCandidate: Bool?
    package let sceneSelectedMemberCandidate: Int32?
    package let sceneMotionStartTickPresent: Bool?
    package let sceneLayerFlagByteCount: Int?
    package let sceneLayerFlagsBinary: Bool?
    package let sceneLayerClockSnapshotCurrent: Bool?
    package let sceneElapsedWholeTickCandidate: Bool?
    package let layerRecordRoundTripStatus: EvidenceStatus
    package let layerRecordSlotCount: Int?
    package let populatedLayerRecordCount: Int?
    package let soundNameRoundTripStatus: EvidenceStatus
    package let soundNameSlotCount: Int?
    package let populatedSoundNameCount: Int?
    package let tailRoundTripStatus: EvidenceStatus
    package let tailByteCount: Int?
    package let clickCountdown: UInt8?
    package let sceneConstructorTemplateStatus: EvidenceStatus
    package let sceneTemplateCursorSurfaceIndexExcluded: Bool
    package let completePayloadStatus: EvidenceStatus
    package let completePayloadFieldsMatch: Bool?
    package let completePayloadIssueCode: String?
    package let completePayloadIssueOffsetHex: String?
    package let sceneTemplateRequired = true
    package let scope = "per-button subsegments; aggregate V5 button array candidate is reported separately"
}

/// Build mapped visual records without modifying the source storage or the donor scene.
struct LegacyV5VisualPayloads {
    let storage: ScriptStorage
    let catalog: ScriptModuleCatalog?
    let repository: ScriptRepository?
    let jpegEncoder: (@Sendable (Data) throws -> Data)?

    struct MessagePayload {
        let scene: Data
        let fixedRecord: Data
        let strings: [String]
        let constructorDefaultVolumeCandidateApplied: Bool
    }

    struct ButtonPayload {
        let message: MessagePayload
        let soundNames: [String]
        let tail: Data
    }

    func messagePayload(_ handle: UInt64, template: SaveLegacyScenePair.Scene,
                        templateState: Data,
                        constructorDefaultVolumeCandidate: Int32? = nil) throws -> MessagePayload {
        guard let message = storage.messages[handle] else {
            throw ResourceError.rejected("message_object_missing")
        }
        guard storage.placementTransitions[handle] == nil else {
            throw ResourceError.rejected("state_placement_transition")
        }
        guard storage.savedObjectBaseWords[handle].map({ $0 == 0 }) ?? true else {
            throw ResourceError.rejected("state_object_base_word")
        }
        guard storage.visualAnchorNames[handle] == nil else {
            throw ResourceError.rejected("state_visual_anchor")
        }
        guard storage.buttonUserStrings[handle] == nil else {
            throw ResourceError.rejected("state_user_strings")
        }
        var sceneCandidate = try message.title03SceneImageCandidate(catalog: catalog, repository: repository)
        let appliedConstructorDefault = sceneCandidate.image.volume == nil &&
            constructorDefaultVolumeCandidate != nil
        if sceneCandidate.image.volume == nil, let constructorDefaultVolumeCandidate {
            // MessageObject stores volumeType separately. Its TImageLib scene
            // volume comes from the verified shared constructor path unless
            // a future live field explicitly maps a script override.
            sceneCandidate.image.volume = constructorDefaultVolumeCandidate
        }
        let layerImageCandidates = try storage.title03ImageLayerCandidates(
            image: sceneCandidate.image, repository: repository, jpegEncoder: jpegEncoder)
        let scene = try template.replacingSimpleImageState(in: templateState,
            image: sceneCandidate.image, sourceName: sceneCandidate.sourceName,
            hasActivePlacementTransition: false, currentVisualTick: storage.visualTicks,
            layerImageCandidates: layerImageCandidates)
        let messageRecord = try message.title03MessageRecordCandidate()
        return MessagePayload(scene: scene, fixedRecord: messageRecord.fixedRecord,
                              strings: messageRecord.strings,
                              constructorDefaultVolumeCandidateApplied: appliedConstructorDefault)
    }

    func buttonPayload(_ handle: UInt64, isSystemButton: Bool, template: SaveLegacyScenePair.Scene,
                       templateState: Data) throws -> ButtonPayload {
        guard storage.buttons.contains(handle),
              storage.savedObjectBaseWords[handle].map({ $0 == 0 }) ?? true else {
            throw ResourceError.rejected("button_identity_or_base_word_unmapped")
        }
        let stateIssue = storage.title03ButtonStateIssues(handles: [handle])
        guard stateIssue == "state_empty" else {
            throw ResourceError.rejected("button_\(stateIssue)")
        }
        let integers = storage.buttonUserIntegers[handle] ?? [:]
        let strings = storage.buttonUserStrings[handle] ?? [:]
        guard integers.keys.allSatisfy({ (0..<4).contains($0) }),
              strings.keys.allSatisfy({ (0..<4).contains($0) }) else {
            throw ResourceError.rejected("button_user_slot_index_outside_v5_profile")
        }
        let buttonImage = try storage.title03ButtonSceneImageCandidate(handle: handle,
            catalog: catalog, repository: repository, currentVisualTick: storage.visualTicks)
        let soundNames = try storage.title03ButtonSoundNamesCandidate(
            handle: handle, catalog: catalog, repository: repository)
        let imageLayers = try storage.title03ButtonLayerCandidates(handle: handle,
            repository: repository, jpegEncoder: jpegEncoder)
        var message = storage.buttonText[handle] ?? ScriptStorage.MessageObject()
        let rectangles = [storage.buttonTextBounds[handle], storage.drawableRectangles[handle]].compactMap { $0 }
        guard rectangles.dropFirst().allSatisfy({ $0 == rectangles.first }),
              rectangles.first.map({ message.textBounds == nil || message.textBounds == $0 }) ?? true else {
            throw ResourceError.rejected("button_text_bounds_mapping_mismatch")
        }
        if message.textBounds == nil { message.textBounds = rectangles.first }
        // TButton's save callback writes the shared TMessage block and four strings.
        let text = try message.title03MessageRecordCandidate()
        let buttonTail = try buttonTailCandidate(handle: handle, isSystemButton: isSystemButton)
        let scene = try template.replacingSimpleButtonState(
            in: templateState, image: buttonImage.image, sourceName: buttonImage.sourceName,
            soundNames: soundNames, layerImages: imageLayers,
            userIntegers: integers, userStrings: strings,
            extendedValues: storage.buttonExtendedScalarValues[handle] ?? [:],
            currentVisualTick: storage.visualTicks)
        let display = MessagePayload(scene: scene, fixedRecord: text.fixedRecord, strings: text.strings,
                                     constructorDefaultVolumeCandidateApplied: false)
        return ButtonPayload(message: display, soundNames: soundNames, tail: buttonTail)
    }

    package func buttonPayloadSubsegmentProbe(handle: UInt64, isSystemButton: Bool,
                                               currentVisualTick: Int64) -> LegacyV5ButtonPayloadSubsegmentProbe {
        let stateIssue = storage.title03ButtonStateIssues(handles: [handle])
        let stateStatus: EvidenceStatus = stateIssue == "state_empty" ? .inferred : .unsupported
        let sceneImage: ScriptStorage.ImageObject?
        let sceneStatus: EvidenceStatus
        do {
            sceneImage = try storage.title03ButtonSceneImageCandidate(handle: handle, catalog: catalog,
                repository: repository, currentVisualTick: currentVisualTick).image
            sceneStatus = .inferred
        } catch {
            sceneImage = nil
            sceneStatus = .unsupported
        }

        let layerCandidates: [(name: String, payload: Data)]?
        let layerStatus: EvidenceStatus
        do {
            let candidates = try storage.title03ButtonLayerCandidates(handle: handle,
                repository: repository, jpegEncoder: jpegEncoder)
            layerStatus = try roundTripButtonLayerRecords(candidates) ? .inferred : .unsupported
            layerCandidates = candidates
        } catch {
            layerCandidates = nil
            layerStatus = .unsupported
        }

        let soundCandidates: [String]?
        let soundStatus: EvidenceStatus
        do {
            let candidates = try storage.title03ButtonSoundNamesCandidate(handle: handle,
                catalog: catalog, repository: repository)
            soundStatus = try roundTripButtonSoundNames(candidates) ? .inferred : .unsupported
            soundCandidates = candidates
        } catch {
            soundCandidates = nil
            soundStatus = .unsupported
        }

        let tail: Data?
        let countdown: UInt8?
        let tailStatus: EvidenceStatus
        do {
            let candidate = try buttonTailCandidate(handle: handle, isSystemButton: isSystemButton)
            let restored = ScriptStorage.title03ButtonClickCountdown(in: candidate, isSystemButton: isSystemButton)
            tail = candidate
            countdown = restored
            tailStatus = restored == storage.buttonLegacyClickCountdowns[handle] ? .inferred : .unsupported
        } catch {
            tail = nil
            countdown = nil
            tailStatus = .unsupported
        }

        let sceneTemplateStatus: EvidenceStatus = .notTested
        let completePayloadStatus: EvidenceStatus = .notTested
        let completePayloadFieldsMatch: Bool? = nil
        let completePayloadIssueCode: String? = nil
        let completePayloadIssueOffsetHex: String? = nil

        let elapsed = sceneImage?.motionElapsedHundredths(at: currentVisualTick)
        let wholeTick = elapsed.map {
            $0 >= 0 && $0.isMultiple(of: 100) && Int32(exactly: $0 / 100) != nil
        }
        let subsegmentsMatch = stateStatus == .inferred && sceneStatus == .inferred &&
            layerStatus == .inferred && soundStatus == .inferred && tailStatus == .inferred
        return .init(independentSubsegmentsStatus: subsegmentsMatch ? .inferred : .unsupported,
            buttonSpecificStateStatus: stateStatus,
            buttonSpecificStateIssueCode: stateIssue == "state_empty" ? nil : stateIssue,
            sceneImageCandidateStatus: sceneStatus,
            sceneEnabledCandidate: sceneImage?.enabled,
            sceneDrawGateCandidate: sceneImage?.savedDrawGate,
            sceneMemberCount: sceneImage?.memberCount,
            sceneExtendedContainerCandidate: sceneImage?.hasExtendedContainerMetadata,
            sceneSelectedMemberCandidate: sceneImage?.selectedMember,
            sceneMotionStartTickPresent: sceneImage?.motionStartTick != nil,
            sceneLayerFlagByteCount: sceneImage?.layerAuxiliaryFlags?.count,
            sceneLayerFlagsBinary: sceneImage?.layerAuxiliaryFlags.map { $0.allSatisfy { $0 <= 1 } },
            sceneLayerClockSnapshotCurrent: sceneImage?.savedLayerTimeSnapshot?.visualTick == currentVisualTick,
            sceneElapsedWholeTickCandidate: wholeTick,
            layerRecordRoundTripStatus: layerStatus,
            layerRecordSlotCount: layerCandidates?.count,
            populatedLayerRecordCount: layerCandidates?.count(where: { !$0.name.isEmpty || !$0.payload.isEmpty }),
            soundNameRoundTripStatus: soundStatus,
            soundNameSlotCount: soundCandidates?.count,
            populatedSoundNameCount: soundCandidates?.count(where: { !$0.isEmpty }),
            tailRoundTripStatus: tailStatus,
            tailByteCount: tail?.count,
            clickCountdown: countdown,
            sceneConstructorTemplateStatus: sceneTemplateStatus,
            sceneTemplateCursorSurfaceIndexExcluded: true,
            completePayloadStatus: completePayloadStatus,
            completePayloadFieldsMatch: completePayloadFieldsMatch,
            completePayloadIssueCode: completePayloadIssueCode,
            completePayloadIssueOffsetHex: completePayloadIssueOffsetHex)
    }

    private func buttonTailCandidate(handle: UInt64, isSystemButton: Bool) throws -> Data {
        guard let countdown = storage.buttonLegacyClickCountdowns[handle],
              isSystemButton || countdown == 0 else {
            throw ResourceError.rejected("button_click_countdown_tail_unmapped")
        }
        var tail = Data(repeating: 0, count: ScriptStorage.title03ButtonTailByteCount)
        tail[ScriptStorage.title03ButtonClickCountdownOffset] = countdown
        guard ScriptStorage.title03ButtonClickCountdown(in: tail, isSystemButton: isSystemButton) == countdown else {
            throw ResourceError.rejected("button_click_countdown_tail_candidate_mismatch")
        }
        return tail
    }

    private func roundTripButtonSoundNames(_ names: [String]) throws -> Bool {
        guard names.count == 32 else { throw ResourceError.rejected("button_sound_name_slot_shape") }
        var state = Data()
        for name in names {
            let bytes = try encodeScriptCP932(name)
            guard !bytes.contains(0), let length = UInt16(exactly: bytes.count),
                  state.count <= SaveEnvelope.maxFileBytes - 2 - bytes.count else {
                throw ResourceError.rejected("button_sound_name_record_bounds")
            }
            withUnsafeBytes(of: length.littleEndian) { state.append(contentsOf: $0) }
            state.append(bytes)
        }
        let references = try state.withUnsafeBytes { bytes -> [SaveReaderCursor.Reference] in
            var input = LegacyStateCursor(bytes: bytes, offset: 0)
            let references = try (0..<32).map { _ in try input.ansiString() }
            guard input.remaining == 0 else { throw ResourceError.rejected("button_sound_name_reader_tail") }
            return references
        }
        let restored = try references.map { try $0.cp932Text(in: state) }
        return restored == names
    }

    private func roundTripButtonLayerRecords(_ layers: [(name: String, payload: Data)]) throws -> Bool {
        guard layers.count == 32 else { throw ResourceError.rejected("button_layer_record_slot_shape") }
        var state = Data()
        for layer in layers {
            let name = try encodeScriptCP932(layer.name)
            guard !name.contains(0), let nameLength = UInt16(exactly: name.count),
                  layer.payload.count <= 16 * 1024 * 1024,
                  let payloadLength = Int32(exactly: layer.payload.count),
                  !layer.name.isEmpty || layer.payload.isEmpty,
                  layer.payload.isEmpty || InventoryScanner.signature(Data(layer.payload.prefix(16))) == "JPEG",
                  state.count <= SaveEnvelope.maxFileBytes - 6 - name.count - layer.payload.count else {
                throw ResourceError.rejected("button_layer_record_bounds")
            }
            withUnsafeBytes(of: nameLength.littleEndian) { state.append(contentsOf: $0) }
            state.append(name)
            withUnsafeBytes(of: payloadLength.littleEndian) { state.append(contentsOf: $0) }
            state.append(layer.payload)
        }
        let records = try state.withUnsafeBytes { bytes -> [SaveLegacyScenePair.ImageRecord] in
            var input = LegacyStateCursor(bytes: bytes, offset: 0)
            let records = try (0..<32).map { _ in try SaveLegacyScenePair.imageRecord(in: &input) }
            guard input.remaining == 0 else { throw ResourceError.rejected("button_layer_record_reader_tail") }
            return records
        }
        return try zip(records, layers).allSatisfy { record, layer in
            try record.name.cp932Text(in: state) == layer.name &&
                record.payload.verifiedBytes(in: state) == layer.payload
        }
    }

    func newImageName(_ image: ScriptStorage.ImageObject, catalog: ScriptModuleCatalog) throws -> String {
        let resourceName: String
        if let name = image.resourceName, !name.isEmpty,
           let resourceLocation = image.resourceLoadLocation,
           let resource = image.resource {
            let physicalReference = catalog.reference(forPhysical: resource.sourceFile)
            let validContentIdentity = resource.sourceSHA256.range(of: #"^[a-f0-9]{64}$"#,
                options: .regularExpression) != nil &&
                resource.rangeSHA256.range(of: #"^[a-f0-9]{64}$"#,
                    options: .regularExpression) != nil && resource.byteLength > 0
            let validLoadLocation = resourceLocation.sourceSHA256.range(of: #"^[a-f0-9]{64}$"#,
                options: .regularExpression) != nil
            // Successful image loading stores the raw resource name
            // and its resolved byte identity together. Keep that pair
            // when a provider receipt omitted a physical catalog row;
            // this remains an inferred path-selection candidate.
            guard !resource.sourceFile.isEmpty, validContentIdentity, validLoadLocation,
                  physicalReference == nil || physicalReference?.sourceSHA256 == resource.sourceSHA256 else {
                throw ResourceError.rejected("image_resource_identity_mismatch")
            }
            let rawName = image.legacySerializedResourceName ?? name
            let resolution = try resolveTitle03LegacyResourcePath(rawName,
                preferredSourceFile: resourceLocation.sourceFile, resource: resource,
                catalog: catalog, repository: repository,
                requireSourceContext: image.legacySerializedResourceName != nil,
                noContextIssue: "legacy_visual_resource_identity_unavailable",
                ambiguityIssue: "legacy_visual_resource_context_ambiguous",
                identityIssue: "legacy_visual_resource_identity_mismatch")
            let canonicalResourceName = resolution.logicalPath
            if let savedName = image.legacySerializedResourceName {
                resourceName = try verifiedLegacySerializedVisualName(savedName,
                    expectedLogicalPath: canonicalResourceName, currentSourceFile: resolution.sourceFile,
                    resource: resource, catalog: catalog, repository: repository)
            } else {
                resourceName = canonicalResourceName
            }
        } else {
            // Empty path is the native image-release state. Keep it
            // only when no resource or motion identity remains.
            guard image.hasBlankLegacyResource else {
                throw ResourceError.rejected("image_blank_path_state_outside_profile")
            }
            resourceName = ""
        }
        return resourceName
    }

    func existingImageName(_ image: ScriptStorage.ImageObject, catalog: ScriptModuleCatalog) throws -> String {
        let logicalPath: String
        if image.hasBlankLegacyResource {
            logicalPath = ""
        } else {
            guard let resourceName = image.resourceName,
                  let resourceLocation = image.resourceLoadLocation,
                  let resource = image.resource else {
                throw ResourceError.rejected("legacy_calval_image_scene_live_identity_unavailable")
            }
            logicalPath = try resolveTitle03LegacyResourcePath(resourceName,
                preferredSourceFile: resourceLocation.sourceFile, resource: resource,
                catalog: catalog, repository: repository, requireSourceContext: false,
                noContextIssue: "legacy_calval_image_scene_live_identity_unavailable",
                ambiguityIssue: "legacy_calval_image_resource_context_ambiguous",
                identityIssue: "legacy_calval_image_resource_identity_mismatch").logicalPath
        }
        return logicalPath
    }
}

private extension ScriptStorage {
    func title03ButtonStateIssues(handles: [UInt64]) -> String {
        var issues = Set<String>()
        for handle in handles {
            if (buttonResources[handle] == nil) != (buttonResourceNames[handle] == nil) {
                issues.insert("resource_identity")
            }
            if buttonLegacyClickCountdowns[handle] == nil {
                issues.insert("click_countdown_tail_unmapped")
            }
            if buttonLocks[handle].map({ $0 != 0 }) == true || unknownSavedButtonLocks.contains(handle) ||
               buttonCheckVisual[handle].map({ $0 != 0 }) == true || unknownSavedButtonChecks.contains(handle) {
                issues.insert("button_flags")
            }
            if buttonActionSelectionUnknown.contains(handle) {
                issues.insert("motion_state")
            }
            if buttonMI.contains(handle) || placementTransitions[handle] != nil ||
               savedObjectBaseWords[handle].map({ $0 != 0 }) == true || visualAnchorNames[handle] != nil {
                issues.insert("placement_or_base_state")
            }
            if savedButtonTextOpaque[handle] != nil || dirtySavedButtonText.contains(handle) ||
               unknownSavedButtonText.contains(handle) {
                issues.insert("text_layout_state")
            }
            if let text = buttonText[handle],
               text.background != nil || text.backgroundName != nil || text.backgroundResourceLoadLocation != nil ||
                !text.backgroundBoundImages.isEmpty || !text.backgroundBoundImageNames.isEmpty ||
                text.backgroundMemberCount != 0 || text.backgroundSelectedMember != nil ||
                text.backgroundHasExtendedContainerMetadata || !text.generatorFilterRequests.isEmpty || text.transform != nil ||
                text.placement != nil || text.alignment != nil || text.enabled ||
                text.volumeType != nil || text.drawChannel != nil {
                issues.insert("text_content_or_scene")
            }
        }
        return issues.isEmpty ? "state_empty" : issues.sorted().joined(separator: "_and_")
    }

    func title03ButtonSceneImageCandidate(handle: UInt64, catalog: ScriptModuleCatalog?,
                                          repository: ScriptRepository?,
                                          currentVisualTick: Int64) throws ->
        (image: ImageObject, sourceName: String) {
        var image = ImageObject()
        image.enabled = enabledButtons.contains(handle)
        // TButton's constructor chain writes the visible gate via FUN_00511938;
        // loaded states preserve the raw byte in buttonDrawGates.
        guard let drawGate = buttonDrawGates[handle] else {
            throw ResourceError.rejected("button_scene_draw_gate_unmapped")
        }
        image.savedDrawGate = drawGate
        image.placement = buttonPlacement[handle] ?? [0, 0, 0]
        image.inputMask = buttonInputMasks[handle]
        image.outputMask = buttonOutputMasks[handle]
        image.volumeType = buttonVolumeType[handle]
        image.nativeTabParameter = buttonTabOrder[handle]
        if let sp = buttonSP[handle] {
            guard sp.count == 2 else { throw ResourceError.rejected("button_sp_shape") }
            image.nativeSPParameters = SIMD2(sp[0], sp[1])
        }
        if let scale = savedButtonPlacementScale[handle] {
            image.transform = ScriptStorage.ImageTransform(depth: 0,
                scale: [scale.x, scale.y, 100], rotation: [0, 0, 0], loop: 0)
        }

        guard let resource = buttonResources[handle] else {
            guard buttonResourceNames[handle] == nil,
                  buttonResourceMemberCounts[handle] == nil || buttonResourceMemberCounts[handle] == 0,
                  !buttonHasExtendedContainerMetadata.contains(handle),
                  buttonSelectedMembers[handle] == nil, buttonMotionStartTicks[handle] == nil else {
                throw ResourceError.rejected("button_resource_state_without_resource")
            }
            return (image, "")
        }
        guard let catalog, !resource.sourceFile.isEmpty, resource.byteLength > 0,
              resource.sourceSHA256.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil,
              resource.rangeSHA256.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil else {
            throw ResourceError.rejected("button_resource_identity_unavailable")
        }
        guard let rawName = buttonLegacySerializedResourceNames[handle] ?? buttonResourceNames[handle] else {
            throw ResourceError.rejected("button_resource_name_context_unavailable")
        }
        let caller = buttonResourceNameSources[handle]
        let resolution = try resolveTitle03LegacyResourcePath(rawName,
            preferredSourceFile: caller, resource: resource, catalog: catalog,
            repository: repository,
            requireSourceContext: buttonLegacySerializedResourceNames[handle] != nil,
            noContextIssue: "button_resource_name_context_unavailable",
            ambiguityIssue: "button_resource_name_context_ambiguous",
            identityIssue: "button_resource_identity_mismatch")
        let logicalPath = resolution.logicalPath
        let sourceName: String
        if let savedName = buttonLegacySerializedResourceNames[handle] {
            sourceName = try verifiedLegacySerializedVisualName(savedName,
                expectedLogicalPath: logicalPath, currentSourceFile: resolution.sourceFile,
                resource: resource, catalog: catalog, repository: repository)
        } else {
            sourceName = logicalPath
        }
        image.resource = resource
        image.resourceName = logicalPath
        image.legacySerializedResourceName = buttonLegacySerializedResourceNames[handle]
        image.memberCount = buttonResourceMemberCounts[handle] ?? 0
        image.hasExtendedContainerMetadata = buttonHasExtendedContainerMetadata.contains(handle)
        image.selectedMember = buttonSelectedMembers[handle]
        image.motionStartTick = buttonMotionStartTicks[handle]
        image.layerAuxiliaryFlags = buttonLayerAuxiliaryFlags[handle]
        image.savedLayerTimeSnapshot = buttonSavedLayerTimeSnapshots[handle]
        return (image, sourceName)
    }

    func title03ButtonLayerCandidates(handle: UInt64, repository: ScriptRepository?,
                                     jpegEncoder: (@Sendable (Data) throws -> Data)?) throws ->
        [(name: String, payload: Data)] {
        let images = buttonImages[handle] ?? [:]
        let names = buttonImageNames[handle] ?? [:]
        guard Set(images.keys) == Set(names.keys), names.keys.allSatisfy({ (0..<32).contains($0) }) else {
            throw ResourceError.rejected("button_image_name_mapping_incomplete")
        }
        var layers = Array(repeating: (name: "", payload: Data()), count: 32)
        for slot in names.keys.sorted() {
            guard let name = names[slot], let image = images[slot] else {
                throw ResourceError.rejected("button_image_slot_identity_missing")
            }
            layers[Int(slot)] = try SaveVisualObjectEncoder.encodeLegacyButtonLayerCandidate(
                name: name, location: image, storage: self, repository: repository,
                jpegEncoder: jpegEncoder)
        }
        return layers
    }
}

private extension ScriptStorage.ImageObject {
    var hasBlankLegacyResource: Bool {
        (resourceName == nil || resourceName?.isEmpty == true) &&
            resource == nil && resourceLoadLocation == nil && memberCount == 0 &&
            !hasExtendedContainerMetadata && !isTheoraResource &&
            selectedMember == nil && motionStartTick == nil
    }
}

struct Title03LegacyResourceResolution {
    let logicalPath: String
    let sourceFile: String
}

/// Resolve a serialized resource name against the source module that owns its
/// relative-path context. After a V5/local restore that context can be the
/// resumed script rather than the script that originally loaded the object.
/// Recovery is limited to already-loaded, digest-pinned script modules and an
/// exact resource identity; a unique provider receipt by physical path alone
/// is not enough to prove that an arbitrary saved name selected that resource.
func resolveTitle03LegacyResourcePath(_ name: String, preferredSourceFile: String?,
                                      resource: ScriptLocation, catalog: ScriptModuleCatalog,
                                      repository: ScriptRepository?, requireSourceContext: Bool,
                                      noContextIssue: String, ambiguityIssue: String,
                                      identityIssue: String) throws -> Title03LegacyResourceResolution {
    guard !resource.sourceFile.isEmpty, resource.byteLength > 0,
          resource.sourceSHA256.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil,
          resource.rangeSHA256.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil else {
        throw ResourceError.rejected(identityIssue)
    }
    if let physical = catalog.reference(forPhysical: resource.sourceFile),
       physical.sourceSHA256 != resource.sourceSHA256 {
        throw ResourceError.rejected(identityIssue)
    }

    func exactReference(_ logicalPath: String) throws -> ScriptModuleReference? {
        // ScriptRepository gives an already-pinned provider receipt precedence
        // over catalog variants, so use the same exact identity here before
        // asking the catalog. Otherwise a matching catalog variant can pass
        // this probe while readResource returns the selected supplied source.
        if let supplied = try repository?.verifiedSuppliedResourceReference(for: logicalPath,
            sourceFile: resource.sourceFile, sourceSHA256: resource.sourceSHA256) {
            return supplied
        }
        do {
            let reference = try catalog.resolve(logicalPath)
            return reference.sourceFile == resource.sourceFile &&
                reference.sourceSHA256 == resource.sourceSHA256 ? reference : nil
        } catch ResourceError.rejected(let issue) where issue == "module_not_in_catalog" {
            return try repository?.verifiedSuppliedResourceReference(for: logicalPath,
                sourceFile: resource.sourceFile, sourceSHA256: resource.sourceSHA256)
        }
    }

    func candidate(sourceFile: String) throws -> Title03LegacyResourceResolution? {
        guard let source = catalog.reference(forPhysical: sourceFile),
              (source.sourceFile as NSString).pathExtension.lowercased() == "s" else { return nil }
        let logicalPath: String
        do {
            logicalPath = try catalog.resourcePath(name, currentSourceFile: sourceFile)
        } catch ResourceError.rejected {
            return nil
        }
        guard try exactReference(logicalPath) != nil else { return nil }
        return .init(logicalPath: logicalPath, sourceFile: source.sourceFile)
    }

    if let preferredSourceFile, let match = try candidate(sourceFile: preferredSourceFile) {
        return match
    }

    var matches: [String: Title03LegacyResourceResolution] = [:]
    let loadedSources = repository?.loadedSourceSnapshots ?? []
    for snapshot in loadedSources {
        guard let source = catalog.reference(forPhysical: snapshot.sourceFile),
              source.sourceSHA256 == snapshot.sourceSHA256 else { continue }
        if let match = try candidate(sourceFile: source.sourceFile) {
            matches[match.logicalPath] = match
        }
    }
    // The replay may restore only the current call stack and therefore omit
    // the module that originally loaded a visual object. Search the bounded,
    // digest-pinned script catalog as well; this performs path and reference
    // matching only, without loading or supplying additional asset files.
    let catalogSources = catalog.entries.filter {
        ($0.sourceFile as NSString).pathExtension.lowercased() == "s"
    }
    guard catalogSources.count <= 2_000 else {
        throw ResourceError.rejected(ambiguityIssue)
    }
    for source in catalogSources {
        if let match = try candidate(sourceFile: source.sourceFile) {
            matches[match.logicalPath] = match
        }
    }
    if matches.count == 1, let match = matches.values.first { return match }
    if matches.count > 1 { throw ResourceError.rejected(ambiguityIssue) }

    // Some restored objects carry the canonical logical path in their saved
    // variable array. Accept that exact spelling only when it resolves to the
    // same pinned resource.
    if !requireSourceContext, let reference = try exactReference(name) {
        return .init(logicalPath: reference.logicalPath,
                     sourceFile: preferredSourceFile ?? reference.sourceFile)
    }
    let canonicalNameMatch = !requireSourceContext && (try? exactReference(name)) != nil
    let preferredModuleAvailable = preferredSourceFile.flatMap(catalog.reference(forPhysical:)) != nil
    let snapshotCount = loadedSources.count
    let snapshotsTruncated = repository?.loadedSourceSnapshotsTruncated == true
    let nameDigestPrefix = String(Data(name.utf8).sha256Hex.prefix(12))
    throw ResourceError.rejected("\(noContextIssue)_pm\(preferredModuleAvailable ? 1 : 0)_" +
        "src\(snapshotCount)_cat\(catalogSources.count)_tr\(snapshotsTruncated ? 1 : 0)_" +
        "cn\(canonicalNameMatch ? 1 : 0)_" +
        "n\(nameDigestPrefix)")
}

private func verifiedLegacySerializedVisualName(_ name: String, expectedLogicalPath: String,
                                               currentSourceFile: String,
                                               resource: ScriptLocation, catalog: ScriptModuleCatalog,
                                               repository: ScriptRepository?) throws -> String {
    let encoded = try encodeScriptCP932(name)
    guard (1...127).contains(encoded.count), !encoded.contains(0),
          resource.byteOffset == 0, resource.byteLength > 0,
          let repository else {
        throw ResourceError.rejected("legacy_serialized_visual_name_unverifiable")
    }
    let resolution = try resolveTitle03LegacyResourcePath(name,
        preferredSourceFile: currentSourceFile, resource: resource,
        catalog: catalog, repository: repository, requireSourceContext: true,
        noContextIssue: "legacy_serialized_visual_name_context_unavailable",
        ambiguityIssue: "legacy_serialized_visual_name_context_ambiguous",
        identityIssue: "legacy_serialized_visual_name_resource_identity_mismatch")
    guard resolution.logicalPath == expectedLogicalPath else {
        throw ResourceError.rejected("legacy_serialized_visual_name_resource_identity_mismatch_logical_path")
    }
    var resourceRepository = repository
    let (reference, data) = try resourceRepository.readResource(resolution.logicalPath)
    guard try ScriptModuleCatalog.key(reference.logicalPath) == ScriptModuleCatalog.key(expectedLogicalPath) else {
        throw ResourceError.rejected("legacy_serialized_visual_name_resource_identity_mismatch_reader_logical_path")
    }
    guard reference.sourceFile == resource.sourceFile else {
        throw ResourceError.rejected("legacy_serialized_visual_name_resource_identity_mismatch_reader_source_file")
    }
    guard reference.sourceSHA256 == resource.sourceSHA256 else {
        throw ResourceError.rejected("legacy_serialized_visual_name_resource_identity_mismatch_reader_source_sha256")
    }
    guard data.count == resource.byteLength else {
        throw ResourceError.rejected("legacy_serialized_visual_name_resource_identity_mismatch_reader_byte_length")
    }
    guard data.sha256Hex == resource.rangeSHA256 else {
        throw ResourceError.rejected("legacy_serialized_visual_name_resource_identity_mismatch_reader_content_sha256")
    }
    return name
}

private extension ScriptStorage.MessageObject {
    func title03SceneImageCandidate(catalog: ScriptModuleCatalog?, repository: ScriptRepository?) throws ->
        (image: ScriptStorage.ImageObject, sourceName: String) {
        // The shared V5 scene writer keeps its native 100% scale/zero rotation
        // defaults in the donor block. Only accept the matching modeled pose;
        // nondefault message transforms remain unsupported here.
        if let transform,
           !(transform.depth == 0 && transform.scale == [100, 100, 100] &&
             transform.rotation == [0, 0, 0] && transform.loop == 0) {
            throw ResourceError.rejected("message_transform_outside_default_profile")
        }
        var image = ScriptStorage.ImageObject()
        image.generatorFilterRequests = generatorFilterRequests
        image.placement = placement
        image.alignment = alignment.map { (x: $0.0, y: $0.1) }
        image.enabled = enabled
        image.savedDrawGate = backgroundDrawGate
        image.volumeType = volumeType
        image.inputMask = inputMask
        image.outputMask = outputMask
        image.drawChannel = drawChannel

        if let background {
            guard !backgroundIsTheora else {
                throw ResourceError.rejected("message_background_theora_outside_profile")
            }
            guard let name = backgroundName, !name.isEmpty,
                  let loadLocation = backgroundResourceLoadLocation,
                  let catalog else {
                throw ResourceError.rejected("message_background_load_identity_unavailable")
            }
            let rawName = backgroundLegacySerializedResourceName ?? name
            let resolution = try resolveTitle03LegacyResourcePath(rawName,
                preferredSourceFile: loadLocation.sourceFile, resource: background,
                catalog: catalog, repository: repository,
                requireSourceContext: backgroundLegacySerializedResourceName != nil,
                noContextIssue: "legacy_visual_resource_identity_unavailable",
                ambiguityIssue: "legacy_visual_resource_context_ambiguous",
                identityIssue: "legacy_visual_resource_identity_mismatch")
            let logicalPath = resolution.logicalPath
            let sourceName: String
            if let savedName = backgroundLegacySerializedResourceName {
                sourceName = try verifiedLegacySerializedVisualName(savedName,
                    expectedLogicalPath: logicalPath, currentSourceFile: resolution.sourceFile,
                    resource: background, catalog: catalog, repository: repository)
            } else {
                sourceName = logicalPath
            }
            image.resource = background
            image.resourceName = logicalPath
            image.legacySerializedResourceName = backgroundLegacySerializedResourceName
            image.resourceLoadLocation = loadLocation
            image.memberCount = backgroundMemberCount
            image.isTheoraResource = backgroundIsTheora
            image.boundImages = backgroundBoundImages
            image.boundImageNames = backgroundBoundImageNames
            image.hasExtendedContainerMetadata = backgroundHasExtendedContainerMetadata
            image.selectedMember = backgroundSelectedMember
            image.motionStartTick = backgroundMotionStartTick
            image.layerAuxiliaryFlags = backgroundLayerAuxiliaryFlags
            image.savedLayerTimeSnapshot = backgroundSavedLayerTimeSnapshot.map {
                .init(times: $0.times, auxiliary: $0.auxiliary, visualTick: $0.visualTick)
            }
            image.motionElapsedBeforeSpeedChange = backgroundMotionElapsedBeforeSpeedChange
            image.restoredMotionThreshold = backgroundRestoredMotionThreshold
            image.restoredMotionRemainder = backgroundRestoredMotionRemainder
            image.extendedDefaultsPrepared = backgroundExtendedDefaultsPrepared
            image.playbackSpeed = backgroundPlaybackSpeed
            if backgroundAnimationSpeed != 0 {
                image.animationSpeed = backgroundAnimationSpeed
            }
            return (image, sourceName)
        }

        guard (backgroundName == nil || backgroundName?.isEmpty == true),
              backgroundResourceLoadLocation == nil, backgroundMemberCount == 0,
              backgroundSelectedMember == nil, backgroundMotionStartTick == nil,
              !backgroundHasExtendedContainerMetadata, backgroundBoundImages.isEmpty,
              backgroundBoundImageNames.isEmpty, backgroundLayerAuxiliaryFlags == Array(repeating: UInt8(1), count: 256),
              backgroundSavedLayerTimeSnapshot == nil, backgroundMotionElapsedBeforeSpeedChange == 0,
              backgroundRestoredMotionThreshold == nil, backgroundRestoredMotionRemainder == 0,
              !backgroundExtendedDefaultsPrepared, backgroundAnimationSpeed == 0,
              backgroundPlaybackSpeed == 100 else {
            throw ResourceError.rejected("message_background_state_without_resource")
        }
        return (image, "")
    }

    func title03RawTextCandidate() throws -> (displayed: String, pending: String) {
        guard let displayed = committedRawOutput, let pending = pendingRawOutput else {
            throw ResourceError.rejected("message_raw_text_unavailable")
        }
        guard displayed.utf8.count + pending.utf8.count <= 8192 else {
            throw ResourceError.rejected("message_raw_text_limit")
        }
        guard !(displayed + pending).unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else {
            throw ResourceError.rejected("message_raw_text_control_character")
        }
        let shown: [Output]
        let queued: [Output]
        do {
            shown = try Self.parseOutput(displayed, legacyJapanese: usesLegacyJapaneseOutput)
            queued = try Self.parseOutput(pending, legacyJapanese: usesLegacyJapaneseOutput)
        } catch {
            throw ResourceError.rejected("message_raw_text_directive_outside_profile")
        }
        guard shown.count + queued.count <= 128 else {
            throw ResourceError.rejected("message_raw_text_token_limit")
        }
        func normalized(_ items: [Output]) -> [Output] {
            var result: [Output] = []
            for item in items {
                if case .text(let text) = item, case .text(let previous)? = result.last {
                    result[result.count - 1] = .text(previous + text)
                } else { result.append(item) }
            }
            return result
        }
        guard normalized(shown) == normalized(committedOutput),
              normalized(queued) == normalized(pendingOutput) else {
            throw ResourceError.rejected("message_raw_text_model_mismatch")
        }
        return (displayed, pending)
    }

    func title03MessageRecordCandidate() throws -> (fixedRecord: Data, strings: [String]) {
        guard legacyRevealSpeed == nil else {
            throw ResourceError.rejected("message_reveal_speed_outside_profile")
        }
        // FUN_00517f8c overwrites object+0x1873 (= fixed+0x21f) with 2
        // before copying the 0x29c-byte record, so mirror that save behavior
        // even when the live kinsoku setting differs.
        let text = try title03RawTextCandidate()
        var fixed = Data(repeating: 0, count: 0x29c)
        func put(_ value: Int32, at offset: Int) {
            withUnsafeBytes(of: value.littleEndian) {
                fixed.replaceSubrange(offset..<(offset + 4), with: $0)
            }
        }
        func copyText(_ value: String, at offset: Int, capacity: Int) throws {
            let bytes = try encodeScriptCP932(value)
            let length = min(bytes.count, min(capacity - 1, 0x7f))
            // FUN_00518050 passes each fixed field to FUN_00403c58, which
            // reads the Pascal-string length byte and copies at most 0x7f bytes.
            // The association between these three fields and the model remains inferred.
            fixed[offset] = UInt8(length)
            fixed.replaceSubrange((offset + 1)..<(offset + 1 + length), with: bytes.prefix(length))
        }

        if let bounds = textBounds {
            guard bounds.count == 4, bounds[2] >= bounds[0], bounds[3] >= bounds[1],
                  Int64(bounds[2]) - Int64(bounds[0]) <= 4096,
                  Int64(bounds[3]) - Int64(bounds[1]) <= 4096 else {
                throw ResourceError.rejected("message_text_bounds_outside_profile")
            }
            for (index, value) in bounds.enumerated() { put(value, at: 0x0a + index * 4) }
        }
        if let margins = textMargins {
            guard margins.count == 2 else { throw ResourceError.rejected("message_text_margins_outside_profile") }
            put(margins[0], at: 0x223)
            put(margins[1], at: 0x227)
        }
        // FUN_005179d4 re-emits `rs` from object+0x16a2/+0x16a6, which falls
        // at fixed +0x4e/+0x52. This field association remains inferred.
        if let (x, y) = returnSpacing {
            put(x, at: 0x4e)
            put(y, at: 0x52)
        }
        // FUN_00518050 restores the three 0x7f-byte text arrays from these
        // fixed offsets. Their app-level names are inferred from the model.
        try copyText(prohibitedLineStart, at: 0x76, capacity: 0x80)
        try copyText(prohibitedLineEnd, at: 0xf6, capacity: 0x80)
        try copyText(ignoredReturnWords, at: 0x196, capacity: 0x84)
        // The reader copies fixed +0x21a/+0x21b to message bytes +0x186e/+0x186f.
        // The AP/AS name association follows the v11 model and remains inferred.
        fixed[0x21a] = asEnabled ? 1 : 0
        fixed[0x21b] = apEnabled ? 1 : 0
        // FUN_00517f8c sets these before writing the common message block.
        fixed[0x21d] = 1
        put(2, at: 0x21f)
        let hasDirectiveState = (committedOutput + pendingOutput).contains { output in
            switch output {
            case .directive, .centeredText, .ruby: return true
            case .text: return false
            }
        }
        if hasDirectiveState || kinsokuWordLength != nil || returnSpacing != nil ||
            !prohibitedLineStart.isEmpty || !prohibitedLineEnd.isEmpty || !ignoredReturnWords.isEmpty ||
            apEnabled || asEnabled {
            // FUN_005184b0 marks the raw fixed block when it serializes text directives.
            fixed[0] = 1
        }
        // The first pair maps to the message text buffers; the optional pair
        // has no live model field and is restricted to its empty default.
        return (fixed, [text.displayed, text.pending, "", ""])
    }
}

extension ScriptStorage.MessageObject {
    func matchesLegacyFixedRecord(_ expected: Data) throws -> Bool {
        try title03MessageRecordCandidate().fixedRecord == expected
    }
}

struct LegacyV5ButtonTextRoundTrip {
    let fieldsMatch: Bool
    let committedUTF16Units: Int
    let pendingUTF16Units: Int
    let committedOperationCount: Int
    let pendingOperationCount: Int
}

func roundTripLegacyV5ButtonText(_ message: ScriptStorage.MessageObject) throws -> LegacyV5ButtonTextRoundTrip {
    let candidate = try message.title03MessageRecordCandidate()
    let restored = try SaveLegacyVariableArrays.roundTripV5ButtonTextCandidate(
        fixedRecord: candidate.fixedRecord, strings: candidate.strings)
    let restoredCandidate = try restored.title03MessageRecordCandidate()
    let fieldsMatch = restored.committedRawOutput == candidate.strings[0] &&
        restored.pendingRawOutput == candidate.strings[1] &&
        restored.committedOutput == message.committedOutput &&
        restored.pendingOutput == message.pendingOutput &&
        restoredCandidate.fixedRecord == candidate.fixedRecord &&
        restoredCandidate.strings == candidate.strings
    return .init(fieldsMatch: fieldsMatch,
                 committedUTF16Units: restored.committedRawOutput?.utf16.count ?? 0,
                 pendingUTF16Units: restored.pendingRawOutput?.utf16.count ?? 0,
                 committedOperationCount: restored.committedOutput.count,
                 pendingOperationCount: restored.pendingOutput.count)
}

extension ScriptStorage.ImageObject {
    func isBlankLegacyScene(named sourceName: String) -> Bool {
        sourceName.isEmpty && hasBlankLegacyResource
    }
}
