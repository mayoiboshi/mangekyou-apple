import Foundation

struct LegacySingletonAliasArrayRestoreEvidence: Sendable {
    let declarationLocation: ScriptLocation
    let liveReferences: [String?]
}

private func safeLegacyV5RestoreIssue(_ error: Error) -> String {
    guard case ResourceError.rejected(let issue) = error else { return "unexpected" }
    let code = issue.split(separator: ":", maxSplits: 1).first.map(String.init) ?? "rejected"
    if code == "legacy_message_background_state_unrestored" {
        let field = issue.split(separator: ":").dropFirst().first { $0.hasPrefix("field=") }
        return [code, field.map(String.init)].compactMap { $0 }.joined(separator: ":")
    }
    guard code == "legacy_image_fixed_state_unrestored" else { return code }
    let details = issue.split(separator: ":").dropFirst().filter {
        $0.hasPrefix("offset=0x") || $0.hasPrefix("remaining_nonzero=")
    }
    return ([code] + details.map(String.init)).joined(separator: ":")
}

extension SaveLegacyVariableArrays.Group {
    func scalarBindings(in state: Data) throws -> [Data: ScriptBinding] {
        var staged = ScriptStorage()
        for record in records {
            let values: [ScriptValue]
            let type: String
            switch record.values {
            case .integers(let integers):
                values = integers.map(ScriptValue.integer)
                type = "int"
            case .strings(let references):
                let strings = try references.map { try $0.cp932Text(in: state) }
                guard strings.allSatisfy({ $0.utf8.count <= 8192 }) else {
                    throw ResourceError.rejected("legacy_saved_scalar_string_limit")
                }
                values = strings.map(ScriptValue.string)
                type = "str"
            case .absent:
                throw ResourceError.rejected("legacy_saved_absent_variable_unrestored")
            case .objects:
                continue
            }
            guard record.dimensions.first == Int32(values.count),
                  record.dimensions.dropFirst().allSatisfy({ $0 == 1 }) else {
                throw ResourceError.rejected("legacy_saved_scalar_dimensions_unsupported")
            }
            let name = try record.name.cp932Text(in: state)
            try staged.stageSavedGlobalScalar(name, type: type, values: values)
            // A multi-element declaration is necessarily an array. The V5
            // dimensions alone cannot distinguish a singleton from a scalar.
            if values.count > 1 {
                staged.global[Data(asciiLower(name).utf8)]?.explicitArray = true
            }
        }
        try staged.validate()
        return staged.global
    }
}

private func restoreLegacyV5MessageText(
    fixedRecord: SaveReaderCursor.Reference, strings: [SaveReaderCursor.Reference], in state: Data
) throws -> ScriptStorage.MessageObject {
    let fixed = try fixedRecord.verifiedBytes(in: state)
    guard fixed.count == 0x29c, fixed[0] <= 1, fixed[0x21a] <= 1, fixed[0x21b] <= 1,
          fixed[0x21d] <= 1, strings.count == (fixed[0x21d] == 0 ? 2 : 4),
          strings.dropFirst(2).allSatisfy({ $0.length == 0 }) else {
        throw ResourceError.rejected("legacy_message_text_shape_unrestored")
    }

    func word(at offset: Int) -> Int32 {
        fixed.withUnsafeBytes {
            Int32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: Int32.self))
        }
    }
    func shortText(at offset: Int) throws -> String {
        let length = Int(fixed[offset])
        guard length <= 0x7f,
              let value = String(data: fixed[(offset + 1)..<(offset + 1 + length)],
                                 encoding: scriptCP932Encoding) else {
            throw ResourceError.rejected("legacy_message_layout_text_unrestored")
        }
        return value
    }
    // 0x517f8c writes the primary text pair after the layout block.
    var message = ScriptStorage.MessageObject()
    message.usesLegacyJapaneseOutput = true
    let displayed = try strings[0].cp932Text(in: state)
    let pending = try strings[1].cp932Text(in: state)
    message.committedOutput = try ScriptStorage.MessageObject.parseOutput(displayed, legacyJapanese: true)
    message.pendingOutput = try ScriptStorage.MessageObject.parseOutput(pending, legacyJapanese: true)
    message.committedRawOutput = displayed
    message.pendingRawOutput = pending

    let bounds = [0x0a, 0x0e, 0x12, 0x16].map { word(at: $0) }
    if bounds.contains(where: { $0 != 0 }) { message.textBounds = bounds }
    let margins = [word(at: 0x223), word(at: 0x227)]
    if margins.contains(where: { $0 != 0 }) { message.textMargins = margins }
    let spacing = (word(at: 0x4e), word(at: 0x52))
    if spacing != (0, 0) { message.returnSpacing = spacing }
    message.prohibitedLineStart = try shortText(at: 0x76)
    message.prohibitedLineEnd = try shortText(at: 0xf6)
    message.ignoredReturnWords = try shortText(at: 0x196)
    message.asEnabled = fixed[0x21a] != 0
    message.apEnabled = fixed[0x21b] != 0
    if fixed[0] != 0 { message.kinsokuWordLength = word(at: 0x21f) }

    // The current native writer always sets the four-string flag.
    var expected = fixed
    expected[0x21d] = 1
    guard try message.matchesLegacyFixedRecord(expected) else {
        throw ResourceError.rejected("legacy_message_layout_fixed_state_unrestored")
    }
    return message
}

private extension SaveLegacyVariableArrays.Message {
    func restoredText(in state: Data) throws -> ScriptStorage.MessageObject {
        try restoreLegacyV5MessageText(fixedRecord: fixedRecord, strings: strings, in: state)
    }
}

extension SaveLegacyVariableArrays {
    /// Read back only the V5 fixed message text block and its four ANSI string
    /// records. This local candidate never publishes or mutates button state.
    static func roundTripV5ButtonTextCandidate(
        fixedRecord: Data, strings: [String]
    ) throws -> ScriptStorage.MessageObject {
        guard fixedRecord.count == 0x29c, strings.count == 4 else {
            throw ResourceError.rejected("legacy_button_text_candidate_shape")
        }
        var state = fixedRecord
        let fixedReference = SaveReaderCursor.Reference(decodedOffset: 0, length: fixedRecord.count,
                                                        sha256: fixedRecord.sha256Hex)
        var stringReferences: [SaveReaderCursor.Reference] = []
        for string in strings {
            let bytes = try encodeScriptCP932(string)
            guard bytes.count <= 8192, let length = UInt16(exactly: bytes.count),
                  state.count <= SaveEnvelope.maxFileBytes - 2 - bytes.count else {
                throw ResourceError.rejected("legacy_button_text_candidate_string_bounds")
            }
            var little = length.littleEndian
            withUnsafeBytes(of: &little) { state.append(contentsOf: $0) }
            let offset = state.count
            state.append(bytes)
            stringReferences.append(.init(decodedOffset: offset, length: bytes.count,
                                          sha256: bytes.sha256Hex))
        }
        return try restoreLegacyV5MessageText(fixedRecord: fixedReference, strings: stringReferences, in: state)
    }
}

extension SaveLegacyVariableArrays.Message {
    func validateSavedText(in state: Data) throws {
        _ = try restoredText(in: state)
    }
}

private extension ScriptStorage.ImageObject {
    var hasOnlyLegacySceneTagScalar: Bool {
        // The scene tag and version occupy the upper bytes of raw slot 11.
        extendedScalarValues.allSatisfy { $0.key == 11 && $0.value.bitPattern & 0xffff == 0 }
    }
}

private extension ScriptStorage {
    mutating func restoreLegacyLayerBytes(_ scene: SaveLegacyScenePair.Scene, image: ImageObject,
                                          state: Data) throws {
        for (slot, record) in scene.layerImages.enumerated() where record.payload.length > 0 {
            guard let location = image.boundImages[Int32(slot)] else {
                throw ResourceError.rejected("saved_image_layer_location_missing")
            }
            let payload = try record.payload.verifiedBytes(in: state)
            guard payload.sha256Hex == location.rangeSHA256 else {
                throw ResourceError.rejected("saved_image_layer_payload_identity")
            }
            savedTextureData[location] = payload
        }
    }

    mutating func restoreLegacyMessage(_ payload: SaveLegacyVariableArrays.Message, handle: UInt64,
                                       state: Data, resolveImage: SaveLegacyVariableArrays.ImageResolver) throws {
        var message = try payload.restoredText(in: state)
        let image = try payload.scene.restoreImage(in: state, resolve: resolveImage)
        let backgroundFieldIssue: String?
        if image.immediateOpacity != 255 { backgroundFieldIssue = "immediate_opacity" }
        else if image.opacityEndpoint != nil { backgroundFieldIssue = "opacity_endpoint" }
        else if image.colorMultiply != 0x00ff_ffff { backgroundFieldIssue = "color_multiply" }
        else if image.colorAdd != 0 { backgroundFieldIssue = "color_add" }
        else if !image.generatorRequests.isEmpty { backgroundFieldIssue = "generator_requests" }
        else if !image.filterOverrides.isEmpty { backgroundFieldIssue = "filter_overrides" }
        else if !image.hasOnlyLegacySceneTagScalar { backgroundFieldIssue = "extended_scene_scalar" }
        else if image.nativeSPParameters != nil { backgroundFieldIssue = "native_sp_parameters" }
        else if image.blendMode != 0 { backgroundFieldIssue = "blend_mode" }
        else if image.textureFilter != 0 { backgroundFieldIssue = "texture_filter" }
        else if image.volume != 0 &&
            image.volume != SaveLegacyScenePair.title03NativeConstructorVolumeCandidate {
            backgroundFieldIssue = "scene_volume_unmapped"
        } else { backgroundFieldIssue = nil }
        if let backgroundFieldIssue {
            throw ResourceError.rejected("legacy_message_background_state_unrestored:field=\(backgroundFieldIssue)")
        }
        try restoreLegacyLayerBytes(payload.scene, image: image, state: state)
        message.enabled = image.enabled
        message.placement = image.placement
        message.alignment = image.alignment.map { ($0.x, $0.y) }
        message.inputMask = image.inputMask
        message.outputMask = image.outputMask
        message.drawChannel = image.drawChannel
        message.generatorFilterRequests = image.generatorFilterRequests
        message.backgroundDrawGate = image.savedDrawGate
        message.background = image.resource
        message.backgroundName = image.resourceName
        message.backgroundLegacySerializedResourceName = image.legacySerializedResourceName
        message.backgroundResourceLoadLocation = image.resourceLoadLocation
        message.backgroundBoundImages = image.boundImages
        message.backgroundBoundImageNames = image.boundImageNames
        message.backgroundHasExtendedContainerMetadata = image.hasExtendedContainerMetadata
        message.backgroundMemberCount = image.memberCount
        message.backgroundSelectedMember = image.selectedMember
        message.backgroundMotionStartTick = image.motionStartTick
        message.backgroundLayerAuxiliaryFlags = image.layerAuxiliaryFlags ?? message.backgroundLayerAuxiliaryFlags
        message.backgroundSavedLayerTimeSnapshot = image.savedLayerTimeSnapshot.map {
            .init(times: $0.times, auxiliary: $0.auxiliary, visualTick: $0.visualTick)
        }
        message.backgroundMotionElapsedBeforeSpeedChange = image.motionElapsedBeforeSpeedChange
        message.backgroundPlaybackSpeed = image.nativeRuntimeActionSpeed ?? 100
        messages[handle] = message
    }

    mutating func restoreLegacyButton(_ payload: SaveLegacyVariableArrays.Message, tail: SaveReaderCursor.Reference,
                                      handle: UInt64, state: Data, isSystemButton: Bool,
                                      soundSourceContext: String?,
                                      resolveImage: SaveLegacyVariableArrays.ImageResolver,
                                      resolveSound: SaveLegacyVariableArrays.SoundResolver?) throws {
        let tail = try tail.verifiedBytes(in: state)
        guard let clickCountdown = Self.title03ButtonClickCountdown(in: tail, isSystemButton: isSystemButton) else {
            throw ResourceError.rejected("legacy_button_click_countdown_tail_unrestored")
        }
        let text = try payload.restoredText(in: state)
        let image = try payload.scene.restoreImage(in: state, forButton: true, resolve: resolveImage)
        guard image.immediateOpacity == 255, image.opacityEndpoint == nil,
              image.colorMultiply == 0x00ff_ffff, image.colorAdd == 0,
              image.hasOnlyLegacySceneTagScalar, image.filterOverrides.isEmpty,
              image.generatorRequests.isEmpty, image.generatorFilterRequests.isEmpty,
              image.nativeRuntimeActionSpeed == 100, image.blendMode == 0, image.textureFilter == 0,
              image.volume == 0 ||
                image.volume == SaveLegacyScenePair.title03NativeConstructorVolumeCandidate,
              image.drawChannel == 0,
              image.alignment.map({ $0.x == 0 && $0.y == 0 }) == true,
              Set(image.boundImages.keys) == Set(image.boundImageNames.keys) else {
            throw ResourceError.rejected("legacy_button_scene_state_unrestored")
        }

        try restoreLegacyLayerBytes(payload.scene, image: image, state: state)
        buttonText[handle] = text
        drawableRectangles[handle] = text.textBounds
        buttonTextBounds[handle] = text.textBounds
        buttonResources[handle] = image.resource
        buttonResourceNames[handle] = image.resourceName
        if let name = image.legacySerializedResourceName {
            buttonLegacySerializedResourceNames[handle] = name
        }
        buttonResourceNameSources[handle] = image.resourceLoadLocation?.sourceFile
        buttonResourceMemberCounts[handle] = image.memberCount
        if image.hasExtendedContainerMetadata { buttonHasExtendedContainerMetadata.insert(handle) }
        buttonSelectedMembers[handle] = image.selectedMember
        buttonMotionStartTicks[handle] = image.motionStartTick.map {
            $0 - image.motionElapsedBeforeSpeedChange / 100
        }
        buttonLayerAuxiliaryFlags[handle] = image.layerAuxiliaryFlags
        buttonSavedLayerTimeSnapshots[handle] = image.savedLayerTimeSnapshot
        buttonPlacement[handle] = image.placement
        buttonDrawGates[handle] = image.savedDrawGate
        buttonExtendedScalarValues[handle] = try payload.scene.restoredButtonExtendedValues(in: state)
        buttonInputMasks[handle] = image.inputMask
        buttonOutputMasks[handle] = image.outputMask
        buttonVolumeType[handle] = image.volumeType
        buttonSP[handle] = image.nativeSPParameters.map { [$0.x, $0.y] }
        buttonTabOrder[handle] = image.nativeTabParameter
        buttonImages[handle] = image.boundImages
        buttonImageNames[handle] = image.boundImageNames
        buttonLegacyClickCountdowns[handle] = clickCountdown
        buttonLegacyTailUnknown.remove(handle)
        if image.enabled { enabledButtons.insert(handle) }

        let fixed = try payload.scene.fixedRecord.verifiedBytes(in: state)
        var userIntegers: [Int: Int32] = [:]
        var userStrings: [Int: String] = [:]
        for slot in 0..<4 {
            let offset = 0x97b + slot * 4
            let value = fixed.withUnsafeBytes {
                Int32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: Int32.self))
            }
            if value != 0 { userIntegers[slot] = value }
            let start = 0x98b + slot * 0x40
            let buffer = fixed[start..<(start + 0x40)]
            guard let end = buffer.firstIndex(of: 0),
                  let label = String(data: buffer[..<end], encoding: scriptCP932Encoding) else {
                throw ResourceError.rejected("legacy_button_user_string_unrestored")
            }
            if !label.isEmpty { userStrings[slot] = label }
        }
        if !userIntegers.isEmpty { buttonUserIntegers[handle] = userIntegers }
        if !userStrings.isEmpty { buttonUserStrings[handle] = userStrings }

        var sounds: [Int32: ScriptLocation] = [:]
        var names: [Int32: String] = [:]
        var serializedNames: [Int32: String] = [:]
        for (slot, reference) in payload.scene.layerNameGroups[0].enumerated() where reference.length > 0 {
            let name = try reference.cp932Text(in: state)
            guard name.hasSuffix("@"), name.count > 1, let resolveSound else {
                throw ResourceError.rejected("legacy_button_sound_unrestored")
            }
            let (location, logical) = try resolveSound(String(name.dropLast()))
            sounds[Int32(slot)] = location
            names[Int32(slot)] = logical + "@"
            serializedNames[Int32(slot)] = name
        }
        if !sounds.isEmpty {
            buttonSounds[handle] = sounds
            buttonSoundNames[handle] = names
            buttonLegacySerializedSoundNames[handle] = serializedNames
            if let soundSourceContext {
                buttonSoundNameSources[handle] = Dictionary(uniqueKeysWithValues:
                    sounds.keys.map { ($0, soundSourceContext) })
            }
        }
    }
}

extension SaveLegacyVariableArrays {
    /// Build the root variable bindings and reattach references by their saved byte names.
    typealias ImageResolver = (String) throws -> ScriptStorage.ImageObject
    typealias SoundResolver = (String) throws -> (ScriptLocation, String)

    func stageRootStorage(in state: Data, routine: SaveLegacyThread.Routine, resolveImage: ImageResolver? = nil) throws -> ScriptStorage {
        try stageStorage(in: state, routines: [routine], frames: [ScriptFrame(returnIndex: nil)], resolveImage: resolveImage)
    }

    func stageStorage(in state: Data, routines: [SaveLegacyThread.Routine], frames: [ScriptFrame],
                      resolveImage: ImageResolver?, resolveButtonSound: SoundResolver? = nil,
                      legacyStreamCount: Int = 0,
                      inferGlobalObjectArrayShapeFromOwnerIdentity: Bool = false,
                      singletonGlobalAliasArrayEvidence: [Data: LegacySingletonAliasArrayRestoreEvidence] = [:],
                      buttonSoundSourceContext: String? = nil,
                      captureLocalCheckpointTextPreviews: Bool = false) throws -> ScriptStorage {
        guard !frames.isEmpty, routines.count == frames.count,
              indexedGroups.isEmpty || indexedGroups.count == frames.count else {
            throw ResourceError.rejected("legacy_saved_local_group_count")
        }
        guard frames.count == 1 || indexedGroups.allSatisfy({ group in
            group.records.allSatisfy { record in
                if case .objects = record.values { return false }
                return true
            }
        }) else {
            throw ResourceError.rejected("legacy_saved_nested_local_object_unrestored")
        }
        var storage = ScriptStorage()
        storage.frames = frames
        storage.global = try globals.scalarBindings(in: state)
        for (index, group) in indexedGroups.enumerated() {
            storage.frames[index].locals = try group.scalarBindings(in: state)
        }

        struct Binding {
            let name: String
            let local: Bool
            let type: String
            let objects: [Object]
        }
        struct Identity {
            let value: ScriptValue
            let reference: String
        }

        var inline: [Binding] = []
        var aliases: [Binding] = []
        for (index, group) in ([globals] + indexedGroups).enumerated() {
            for record in group.records {
                guard case .objects(let objects) = record.values else { continue }
                guard !objects.isEmpty, objects.count <= 4096,
                      record.dimensions.first == Int32(objects.count),
                      record.dimensions.dropFirst().allSatisfy({ $0 == 1 }) else {
                    throw ResourceError.rejected("legacy_saved_object_dimensions_unsupported")
                }
                let name = try record.name.cp932Text(in: state)
                switch record.rawObjectFlag {
                case 0:
                    let type = asciiLower(try record.descriptor.cp932Text(in: state))
                    guard type == "list" || type == "table" || type == "sys" ||
                          (["img", "simg", "msg", "btn", "sbtn"].contains(type) && resolveImage != nil) else {
                        throw ResourceError.rejected("legacy_saved_object_execution_unrestored:type=\(type)")
                    }
                    inline.append(.init(name: name, local: index != 0, type: type, objects: objects))
                case 1 where objects.allSatisfy({ $0.payload == nil }):
                    aliases.append(.init(name: name, local: index != 0, type: "obj", objects: objects))
                default:
                    throw ResourceError.rejected("legacy_saved_object_reference_flag_unsupported")
                }
            }
        }

        func identityKey(_ name: SaveReaderCursor.Reference) throws -> Data {
            guard (1...4096).contains(name.length) else {
                throw ResourceError.rejected("legacy_saved_object_name_bounds")
            }
            let bytes = try name.verifiedBytes(in: state)
            guard bytes.allSatisfy({ $0 >= 0x20 && $0 != 0x7f }),
                  String(data: bytes, encoding: scriptCP932Encoding) != nil else {
                throw ResourceError.rejected("legacy_saved_object_name_outside_profile")
            }
            // 0x482890 folds ASCII letters while stepping over CP932 pairs.
            var key = bytes
            var index = key.startIndex
            while index < key.endIndex {
                let byte = key[index]
                if (0x81...0x9f).contains(byte) || (0xe0...0xfc).contains(byte) {
                    index += 2
                } else {
                    if (0x41...0x5a).contains(byte) { key[index] = byte + 0x20 }
                    index += 1
                }
            }
            return key
        }
        func declare(_ binding: Binding) throws -> Data {
            if binding.type == "sys" {
                let key = Data(asciiLower(binding.name).utf8)
                guard binding.objects.count == 1, storage.lookupCategory(binding.name) == 0 else {
                    throw ResourceError.rejected("legacy_saved_system_object_binding_collision")
                }
                let value = ScriptBinding(elements: [.object(ScriptStorage.systemHandle)])
                if binding.local { storage.frames[0].locals[key] = value }
                else { storage.global[key] = value }
                return key
            }
            guard try storage.declare(binding.name, category: binding.local ? "var" : "gvar",
                                      type: binding.type, count: binding.objects.count,
                                      explicitArray: try explicitArrayShape(binding,
                                          enabled: inferGlobalObjectArrayShapeFromOwnerIdentity)) else {
                throw ResourceError.rejected("legacy_saved_object_binding_collision")
            }
            return Data(asciiLower(binding.name).utf8)
        }

        func explicitArrayShape(_ binding: Binding, enabled: Bool) throws -> Bool {
            if binding.objects.count > 1 { return true }
            guard enabled, !binding.local,
                  ["list", "table", "img", "simg", "msg", "btn", "sbtn"].contains(binding.type),
                  let object = binding.objects.first else { return false }
            // Global scalar objects retain the binding name; singleton arrays
            // carry FUN_00531f74's context/base/index instance name. The V5
            // dimensions alone cannot distinguish these two one-element cases.
            let ownerName = try object.name.cp932Text(in: state)
            let foldedOwner = Data(asciiLower(ownerName).utf8)
            let scalarName = Data(asciiLower(binding.name).utf8)
            let singletonArrayName = Data(asciiLower("0_\(binding.name),0").utf8)
            if foldedOwner == scalarName { return false }
            if foldedOwner == singletonArrayName { return true }
            throw ResourceError.rejected("legacy_v5_singleton_global_object_array_shape_unmapped")
        }

        var ownedObjects: [Data: Identity] = [:]
        let systemIdentity = Data("0_sys,0".utf8)
        let null = Identity(value: .object(ScriptStorage.nullHandle), reference: "")
        func resolve(_ name: SaveReaderCursor.Reference) throws -> Identity {
            if name.length == 0 { return null }
            let key = try identityKey(name)
            if key == systemIdentity {
                guard ownedObjects[key] == nil else {
                    throw ResourceError.rejected("legacy_saved_object_identity_collision")
                }
                return .init(value: .object(ScriptStorage.systemHandle), reference: "sys")
            }
            if let reference = String(data: key, encoding: .ascii),
               reference.hasPrefix("snd["), reference.hasSuffix("]"),
               let index = Int32(reference.dropFirst(4).dropLast()),
               reference == "snd[\(index)]", (0..<legacyStreamCount).contains(Int(index)) {
                guard ownedObjects[key] == nil else {
                    throw ResourceError.rejected("legacy_saved_object_identity_collision")
                }
                return .init(value: try storage.readIndexed("snd", index), reference: reference)
            }
            guard let identity = ownedObjects[key] else {
                throw ResourceError.rejected("legacy_saved_object_reference_unresolved")
            }
            return identity
        }

        var remainingTextBytes = 8 * 1024 * 1024
        for binding in inline {
            let key = try declare(binding)
            let elements = binding.local ? storage.frames[0].locals[key]?.elements : storage.global[key]?.elements
            guard let elements, elements.count == binding.objects.count else {
                throw ResourceError.rejected("legacy_saved_object_binding_shape")
            }
            for (index, object) in binding.objects.enumerated() {
                let identity = try identityKey(object.name)
                if binding.type == "sys" {
                    guard identity == systemIdentity, binding.objects.count == 1, object.payload == nil,
                          case .object(let handle) = elements[index], handle == ScriptStorage.systemHandle else {
                        throw ResourceError.rejected("legacy_saved_system_object_identity")
                    }
                    continue
                }
                guard identity != systemIdentity else {
                    throw ResourceError.rejected("legacy_saved_object_identity_collision")
                }
                guard case .object(let handle) = elements[index], ownedObjects[identity] == nil else {
                    throw ResourceError.rejected("legacy_saved_owned_object_identity")
                }
                do {
                    switch object.payload {
                    case .scene(let scene) where binding.type == "img" || binding.type == "simg":
                        guard let resolveImage else { throw ResourceError.rejected("legacy_image_loader_missing") }
                        let image = try scene.restoreImage(in: state, resolve: resolveImage)
                        try storage.restoreLegacyLayerBytes(scene, image: image, state: state)
                        storage.images[handle] = image
                    case .message(let message) where binding.type == "msg":
                        guard let resolveImage else { throw ResourceError.rejected("legacy_image_loader_missing") }
                        try storage.restoreLegacyMessage(message, handle: handle, state: state, resolveImage: resolveImage)
                    case .button(let message, let tail) where binding.type == "btn" || binding.type == "sbtn":
                        guard let resolveImage else { throw ResourceError.rejected("legacy_image_loader_missing") }
                        try storage.restoreLegacyButton(message, tail: tail, handle: handle, state: state,
                                                        isSystemButton: binding.type == "sbtn",
                                                        soundSourceContext: buttonSoundSourceContext,
                                                        resolveImage: resolveImage, resolveSound: resolveButtonSound)
                    case .textItems(let items):
                        guard items.count <= 10_000 else {
                            throw ResourceError.rejected("saved_text_object_line_limit")
                        }
                        let lines = try items.map { try $0.cp932Text(in: state) }
                        try storage.restoreSavedTextObject(handle, lines: lines, remainingBytes: &remainingTextBytes,
                            captureLocalCheckpointPreview: captureLocalCheckpointTextPreviews)
                    default:
                        throw ResourceError.rejected("legacy_saved_owned_object_identity")
                    }
                } catch {
                    throw ResourceError.rejected("legacy_v5_object_restore_failed:type=\(binding.type):" +
                        "binding_key_sha256=\(key.sha256Hex):element=\(index):reason=\(safeLegacyV5RestoreIssue(error))")
                }
                let instanceName = try object.name.cp932Text(in: state)
                storage.legacyUnresolvedInstanceBasesByHandle.removeValue(forKey: handle)
                storage.legacyArrayOwnerNameCandidatesByHandle.removeValue(forKey: handle)
                storage.legacyObjectInstanceNamesByHandle[handle] = instanceName
                let reference = elements.count == 1 ? binding.name : "\(binding.name)[\(index)]"
                ownedObjects[identity] = .init(value: .object(handle), reference: reference)
            }
        }

        // The reference records contain the registry names written at 0x531f36.
        // Resolve after allocating all owned objects, including forward references.
        for binding in aliases {
            let key = try declare(binding)
            let targets = try binding.objects.map { try resolve($0.name) }
            let references = targets.map { Optional($0.reference) }
            let singletonEvidence = singletonGlobalAliasArrayEvidence[key]
            if let singletonEvidence {
                let declaration = singletonEvidence.declarationLocation
                let validDigest = #"^[a-f0-9]{64}$"#
                guard !binding.local, targets.count == 1,
                      singletonEvidence.liveReferences == references,
                      declaration.byteLength > 0, declaration.lineNumber > 0,
                      declaration.sourceSHA256.range(of: validDigest, options: .regularExpression) != nil,
                      declaration.rangeSHA256.range(of: validDigest, options: .regularExpression) != nil else {
                    throw ResourceError.rejected("legacy_singleton_alias_array_declaration_identity_mismatch")
                }
            }
            let values = ScriptBinding(elements: targets.map(\.value),
                explicitArray: targets.count > 1 || (!binding.local && singletonEvidence != nil))
            if binding.local {
                storage.frames[0].locals[key] = values
                storage.frames[0].objectAliasReferences[key] = references
            } else {
                storage.global[key] = values
                storage.globalAliasReferences[key] = references
            }
        }

        for (index, routine) in routines.enumerated() {
            var sawEmptyScope = false
            for field in routine.scope {
                if field.length == 0 {
                    sawEmptyScope = true
                    continue
                }
                guard !sawEmptyScope, case .object(let handle) = try resolve(field).value else {
                    throw ResourceError.rejected("legacy_saved_routine_scope_outside_profile")
                }
                storage.frames[index].tableScope.append(handle)
            }
        }
        if let snapshot = routines.last?.resultSnapshot {
            guard snapshot.buttonReference.length == 0 else {
                throw ResourceError.rejected("legacy_saved_result_button_unrestored")
            }
            try storage.applySavedResultScalars(snapshot.scalarValues(in: state))
            let results = try snapshot.objectReferences.map { try resolve($0).value }
            storage.global[Data("resultobj".utf8)] = ScriptBinding(elements: results)
        }

        try storage.validate()
        return storage
    }
}
