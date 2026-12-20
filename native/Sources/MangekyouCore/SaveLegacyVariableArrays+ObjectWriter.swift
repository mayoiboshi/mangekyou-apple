import Foundation

extension SaveLegacyVariableArrays {
    private static let writerEmptyPayloadObjectTypes: Set<String> = [
        "sys", "dat", "sdat", "snd", "dsnd", "eff", "scsr", "csr", "log", "cam",
        "camex", "rep", "path", "show", "flash", "mdat", "tcp", "dlg", "slog", "flog",
        "math", "cfg", "misc", "inp", "skey", "clip", "dlgs", "reg", "ext"
    ]

    static func supportsTimedWaitWriterPayload(_ payload: ObjectPayload?, rawObjectFlag: UInt8,
                                               type: String) -> Bool {
        let type = asciiLower(type)
        guard rawObjectFlag <= 1 else { return false }
        guard let payload else {
            return (rawObjectFlag == 1 && type == "obj") ||
                (rawObjectFlag == 0 && writerEmptyPayloadObjectTypes.contains(type))
        }
        guard rawObjectFlag == 0 else { return false }
        switch (type, payload) {
        case ("img", .scene(_)), ("simg", .scene(_)),
             ("msg", .message(_)), ("btn", .button(_, _)), ("sbtn", .button(_, _)),
             ("list", .textItems(_)), ("table", .textItems(_)):
            return true
        default:
            return false
        }
    }

    /// Update existing global text/image payloads and append restricted new
    /// owned objects only when a same-kind donor header and mapped payload exist.
    func replacingExistingGlobalTextObjects(in state: Data, storage: ScriptStorage,
                                            catalog: ScriptModuleCatalog? = nil,
                                            repository: ScriptRepository? = nil,
                                            jpegEncoder: (@Sendable (Data) throws -> Data)? = nil,
                                            activePlacementTransitionHandles: Set<UInt64> = [],
                                            imageTemplateState donorState: Data? = nil,
                                            imageTemplateVariables donorVariables: SaveLegacyVariableArrays? = nil,
                                            currentVisualTick: Int64 = 0) throws -> Data {
        guard state.count <= SaveEnvelope.maxFileBytes, matchesParsedState(state) else {
            throw ResourceError.rejected("legacy_calval_template_changed")
        }
        let imageTemplateState = donorState ?? state
        let imageTemplateVariables = donorVariables ?? self
        guard imageTemplateState.count <= SaveEnvelope.maxFileBytes,
              imageTemplateVariables.matchesParsedState(imageTemplateState) else {
            throw ResourceError.rejected("legacy_calval_image_donor_template_changed")
        }
        let globalEnd = indexedSectionOffset ?? nextDecodedOffset
        guard globals.offset <= globalEnd, globalEnd <= state.count else {
            throw ResourceError.rejected("legacy_calval_write_bounds")
        }
        let visual = LegacyV5VisualPayloads(storage: storage, catalog: catalog, repository: repository,
                                            jpegEncoder: jpegEncoder)
        var writer = GlobalObjectWriter(arrays: self, state: state, globalEnd: globalEnd,
                                        visual: visual, activePlacementTransitionHandles: activePlacementTransitionHandles,
                                        buttonArrayTemplate: nil)
        return try writer.encode(donor: imageTemplateVariables, donorState: imageTemplateState)
    }

    /// Accumulate one CalVal rewrite. No bytes escape until reparsing succeeds.
    struct GlobalObjectWriter {
        typealias MessagePayload = LegacyV5VisualPayloads.MessagePayload
        typealias ButtonPayload = LegacyV5VisualPayloads.ButtonPayload

        let arrays: SaveLegacyVariableArrays
        let state: Data
        let globalEnd: Int
        let visual: LegacyV5VisualPayloads
        let activePlacementTransitionHandles: Set<UInt64>
        let buttonArrayTemplate: ButtonArrayTemplate?
        var storage: ScriptStorage { visual.storage }
        var globals: Group { arrays.globals }
        let resultObjectKey = Data("resultobj".utf8)

        struct NewImageBinding {
            let key: Data
            let objectType: String
            let exemplar: Record
            let exemplarState: Data
            let ownerNames: [String]
            let resourceNames: [String]
            let scenes: [Data]
        }
        struct ImageTemplate {
            let record: Record
            let state: Data
            let objectType: String
            let scenes: [SaveLegacyScenePair.Scene]
            let constructorDefaultVolumeCandidate: Int32?
        }
        struct ButtonArrayTemplate {
            let record: Record
            let state: Data
            let scene: SaveLegacyScenePair.Scene
        }
        struct NewTextBinding {
            let key: Data
            let objectType: String
            let exemplar: Record
            let exemplarState: Data
            let ownerNames: [String]
            let items: [[String]]
        }
        struct MessageBinding {
            let key: Data
            let exemplar: Record
            let exemplarState: Data
            let dimensions: [Int32]
            let ownerNames: [String]
            let payloads: [MessagePayload]
        }

        struct ButtonBinding {
            let key: Data
            let objectType: String
            let exemplar: Record
            let exemplarState: Data
            let dimensions: [Int32]
            let ownerNames: [String]
            let payloads: [ButtonPayload]
        }

        struct NewAliasBinding {
            let key: Data
            let exemplar: Record
            let exemplarState: Data
            let references: [String]
        }

        var inferredArrayOwnerNameHandles: Set<UInt64> = []
        var inferredExtendedImageActionHandles: Set<UInt64> = []
        var newImageBindings: [NewImageBinding] = []
        var newTextBindings: [NewTextBinding] = []
        var newMessageBindings: [MessageBinding] = []
        var newButtonBindings: [ButtonBinding] = []
        var newAliasBindings: [NewAliasBinding] = []
        var unsupportedNewObjects: [Data: String] = [:]
        var constructorDefaultVolumeAppliedByKey: [Data: Int] = [:]
        var seen: Set<Data> = []
        var rewrittenMessageBindings: [MessageBinding] = []
        var rewrittenButtonBindings: [ButtonBinding] = []
        var rewrittenSoundAliases: [(key: Data, references: [String])] = []

        private static func buttonArrayTemplateCandidate(
            from sceneTemplate: (state: Data, scene: SaveLegacyScenePair.Scene)
        ) throws -> ButtonArrayTemplate {
            var state = Data(repeating: 0, count: 14)
            state[8] = 2
            state[9] = 0
            let fixedReference = SaveReaderCursor.Reference(decodedOffset: 0, length: state.count,
                                                             sha256: state.sha256Hex)
            func appendANSI(_ value: String, to data: inout Data) throws -> SaveReaderCursor.Reference {
                let bytes = try encodeScriptCP932(value)
                guard !bytes.contains(0), let length = UInt16(exactly: bytes.count),
                      data.count <= SaveEnvelope.maxFileBytes - 2 - bytes.count else {
                    throw ResourceError.rejected("v5_btn_array_header_string_bounds")
                }
                withUnsafeBytes(of: length.littleEndian) { data.append(contentsOf: $0) }
                let offset = data.count
                data.append(bytes)
                return .init(decodedOffset: offset, length: bytes.count, sha256: bytes.sha256Hex)
            }
            let name = try appendANSI("__button_array_header__", to: &state)
            let descriptor = try appendANSI("btn", to: &state)
            func appendInteger(_ value: Int32, to data: inout Data) {
                withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
            }
            for _ in 0..<4 { appendInteger(1, to: &state) }
            appendInteger(1, to: &state)
            _ = try appendANSI("template", to: &state)
            let sceneStart = state.count
            state.append(sceneTemplate.state)
            let scene = try state.withUnsafeBytes { bytes -> SaveLegacyScenePair.Scene in
                var input = LegacyStateCursor(bytes: bytes, offset: sceneStart)
                let scene = try SaveLegacyScenePair.readScene(in: &input)
                guard input.remaining == 0 else {
                    throw ResourceError.rejected("v5_btn_array_header_scene_tail")
                }
                return scene
            }
            let record = SaveLegacyVariableArrays.Record(fixedRecord: fixedReference, kind: 2,
                rawObjectFlag: 0, name: name, descriptor: descriptor, dimensions: [1, 1, 1, 1],
                values: .objects([]))
            return .init(record: record, state: state, scene: scene)
        }

        private static func imageArrayTemplateCandidate(
            from sceneTemplate: (state: Data, scene: SaveLegacyScenePair.Scene)
        ) throws -> ImageTemplate {
            var state = Data(repeating: 0, count: 14)
            state[8] = 2
            let fixedReference = SaveReaderCursor.Reference(decodedOffset: 0, length: state.count,
                                                             sha256: state.sha256Hex)
            func appendANSI(_ value: String, to data: inout Data) throws -> SaveReaderCursor.Reference {
                let bytes = try encodeScriptCP932(value)
                guard !bytes.contains(0), let length = UInt16(exactly: bytes.count),
                      data.count <= SaveEnvelope.maxFileBytes - 2 - bytes.count else {
                    throw ResourceError.rejected("v5_img_array_header_string_bounds")
                }
                withUnsafeBytes(of: length.littleEndian) { data.append(contentsOf: $0) }
                let offset = data.count
                data.append(bytes)
                return .init(decodedOffset: offset, length: bytes.count, sha256: bytes.sha256Hex)
            }
            let name = try appendANSI("__image_array_header__", to: &state)
            let descriptor = try appendANSI("img", to: &state)
            func appendInteger(_ value: Int32, to data: inout Data) {
                withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
            }
            for _ in 0..<4 { appendInteger(1, to: &state) }
            appendInteger(1, to: &state)
            _ = try appendANSI("template", to: &state)
            let sceneStart = state.count
            state.append(sceneTemplate.state)
            let scene = try state.withUnsafeBytes { bytes -> SaveLegacyScenePair.Scene in
                var input = LegacyStateCursor(bytes: bytes, offset: sceneStart)
                let scene = try SaveLegacyScenePair.readScene(in: &input)
                guard input.remaining == 0 else {
                    throw ResourceError.rejected("v5_img_array_header_scene_tail")
                }
                return scene
            }
            let record = SaveLegacyVariableArrays.Record(fixedRecord: fixedReference, kind: 2,
                rawObjectFlag: 0, name: name, descriptor: descriptor, dimensions: [1, 1, 1, 1],
                values: .objects([]))
            return .init(record: record, state: state, objectType: "img", scenes: [scene],
                         constructorDefaultVolumeCandidate: SaveLegacyScenePair.title03NativeConstructorVolumeCandidate)
        }

        private static func objectCategory(for key: Data, binding: ScriptBinding,
                                           storage: ScriptStorage) -> String {
            if storage.globalObjectAliases.contains(key) { return "alias" }
            let handles = binding.elements.compactMap { value -> UInt64? in
                guard case .object(let handle) = value else { return nil }
                return handle
            }
            guard handles.count == binding.elements.count, !handles.isEmpty else { return "other" }
            let types = Set(handles.map { handle -> String in
                if let declared = storage.visualObjectTypes[handle] { return asciiLower(declared) }
                if storage.images[handle] != nil { return "image" }
                if storage.messages[handle] != nil { return "msg" }
                if storage.buttons.contains(handle) { return "button" }
                if storage.lists[handle] != nil { return "list" }
                if storage.tables[handle] != nil { return "table" }
                return "unknown_object"
            })
            guard types.count == 1, let type = types.first else { return "other" }
            switch type {
            case "img", "image": return "img"
            case "simg": return "simg"
            case "msg": return "msg"
            case "list": return "list"
            case "table": return "table"
            case "btn": return "btn"
            case "sbtn": return "sbtn"
            default: return "other"
            }
        }

        private static func safeUnsupportedReason(_ reason: String) -> String {
            let token = reason.split(separator: ":", maxSplits: 1).first.map(String.init) ?? "unknown"
            let safe = String(token.unicodeScalars.filter {
                CharacterSet.alphanumerics.contains($0) || $0 == "_"
            }.prefix(96))
            return safe.isEmpty ? "unknown" : safe
        }

        package static func probeLiveGlobalObjectCategories(
            storage: ScriptStorage, catalog: ScriptModuleCatalog?, repository: ScriptRepository?,
            jpegEncoder: (@Sendable (Data) throws -> Data)?,
            captureCombinedCandidate: ((Data) -> Void)? = nil
        ) -> LegacyV5GlobalObjectCategoriesProbe {
            let categoryOrder = ["img", "simg", "msg", "list", "table", "alias", "btn", "sbtn", "other"]
            let resultObjectKey = Data("resultobj".utf8)
            var categoryByKey: [Data: String] = [:]
            var liveBindingCounts: [String: Int] = [:]
            var liveObjectCounts: [String: Int] = [:]
            for key in storage.global.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
                guard key != resultObjectKey, let binding = storage.global[key],
                      binding.elements.contains(where: { if case .object = $0 { return true }; return false }) else {
                    continue
                }
                let category = objectCategory(for: key, binding: binding, storage: storage)
                categoryByKey[key] = category
                liveBindingCounts[category, default: 0] += 1
                liveObjectCounts[category, default: 0] += binding.elements.count
            }
            let routineResultKeys = SaveVariableArrays.routineResultBindingKeys
            let liveGlobalKeys = Set(storage.global.keys)
            let liveRoutineResultKeys = liveGlobalKeys.intersection(routineResultKeys)
            let liveCalValKeys = liveGlobalKeys.subtracting(routineResultKeys)
            let scalarSourceKeys = Set(storage.global.keys.filter { key in
                guard let type = SaveVariableArrays.generatedBindingType(key, in: storage) else { return false }
                return type.kind <= 1
            })
            let scalarRoutineResultKeys = scalarSourceKeys.intersection(routineResultKeys)
            let scalarCalValKeys = scalarSourceKeys.subtracting(routineResultKeys)
            let objectKeys = Set(categoryByKey.keys)
            let scalarObjectIntersection = scalarCalValKeys.intersection(objectKeys)
            let compositeKeyUnion = scalarCalValKeys.union(objectKeys)
            let unaccountedCalValKeys = liveCalValKeys.subtracting(compositeKeyUnion)
            let unexpectedCalValKeys = compositeKeyUnion.subtracting(liveCalValKeys)

            let emptyCalVal = Data("CalVal\0\0".utf8) + Data([1, 0, 0, 0]) + Data(repeating: 0, count: 8)
            let arrays: SaveLegacyVariableArrays
            do {
                arrays = try SaveLegacyVariableArrays(state: emptyCalVal, at: 0)
            } catch {
                return .init(status: .unsupported, categories: categoryOrder.map {
                    .init(category: $0, liveBindingCount: liveBindingCounts[$0, default: 0],
                          liveObjectCount: liveObjectCounts[$0, default: 0], preparedRecordCount: 0,
                          encodedRecordCount: 0, unsupportedBindingCount: 0, unsupportedReasons: [:])
                }, volumeBindings: [], constructorDefaultVolumeCandidate: nil,
                   combinedGlobalGroup: .init(status: .unsupported,
                    liveGlobalBindingCount: liveGlobalKeys.count,
                    liveRoutineResultBindingCount: liveRoutineResultKeys.count,
                    scalarSourceCandidateBindingCount: scalarCalValKeys.count,
                    scalarRoutineResultBindingCount: scalarRoutineResultKeys.count,
                    scalarObjectKeyIntersectionCount: scalarObjectIntersection.count,
                    objectCandidateRecordCount: objectKeys.count,
                    expectedCalValKeyCount: liveCalValKeys.count,
                    unexpectedCalValKeyCount: unexpectedCalValKeys.count,
                    combinedReaderRecordCount: nil, parsedKeySetMatchesCalValScope: nil,
                    duplicateKeyCount: nil, unaccountedCalValKeyCount: unaccountedCalValKeys.count,
                    scalarValueRoundTripCount: nil, objectRecordBytePreservationCount: nil,
                    aliasRecordCount: nil, aliasReferenceRoundTripCount: nil,
                    readerConsumedCompleteGroup: nil,
                    recordOrderCandidate: "lexical_scalar_candidates_then_legacy_object_writer_order",
                    scalarHeaderCandidate: "not_constructed", issueCode: "v5_global_category_empty_calval_invalid"),
                   nonButtonCandidateCategory: nil, nonButtonCandidateStatus: .unsupported,
                   nonButtonCandidateObjectCount: nil, nonButtonCandidateRoundTripMatches: nil,
                   nonButtonCandidateIssueCode: "v5_global_category_empty_calval_invalid")
            }

            var imageTemplate: ImageTemplate?
            var imageTemplateIssue: String?
            let liveImageHandle = storage.global.keys.sorted(by: { $0.lexicographicallyPrecedes($1) })
                .compactMap { key -> UInt64? in
                    guard !storage.globalObjectAliases.contains(key), let binding = storage.global[key],
                          objectCategory(for: key, binding: binding, storage: storage) == "img" ||
                            objectCategory(for: key, binding: binding, storage: storage) == "simg",
                          case .object(let handle)? = binding.elements.first else { return nil }
                    return handle
                }.first
            if let liveImageHandle, let image = storage.images[liveImageHandle],
               let layerFlags = image.layerAuxiliaryFlags {
                do {
                    let scene = try SaveLegacyScenePair.buttonConstructorSceneTemplateCandidate(layerFlags: layerFlags)
                    imageTemplate = try imageArrayTemplateCandidate(from: scene)
                } catch ResourceError.rejected(let issue) {
                    imageTemplateIssue = safeUnsupportedReason(issue)
                } catch {
                    imageTemplateIssue = "v5_img_constructor_candidate_error"
                }
            } else if liveImageHandle != nil {
                imageTemplateIssue = "v5_img_layer_flags_missing"
            }

            var buttonTemplate: ButtonArrayTemplate?
            let liveButtonHandle = storage.buttons.sorted().first { storage.visualObjectTypes[$0] == "btn" }
            if let liveButtonHandle, let layerFlags = storage.buttonLayerAuxiliaryFlags[liveButtonHandle] {
                do {
                    let scene = try SaveLegacyScenePair.buttonConstructorSceneTemplateCandidate(layerFlags: layerFlags)
                    buttonTemplate = try buttonArrayTemplateCandidate(from: scene)
                } catch {
                    buttonTemplate = nil
                }
            }

            let visual = LegacyV5VisualPayloads(storage: storage, catalog: catalog,
                repository: repository, jpegEncoder: jpegEncoder)
            var writer = GlobalObjectWriter(arrays: arrays, state: emptyCalVal,
                globalEnd: arrays.nextDecodedOffset, visual: visual,
                activePlacementTransitionHandles: [], buttonArrayTemplate: buttonTemplate)
            let candidateTemplates = imageTemplate.map { [$0] } ?? []
            let genericHeader = candidateTemplates.first { template in
                template.objectType == "img" && template.record.dimensions == [1, 1, 1, 1]
            }
            var encodedCounts: [String: Int] = [:]
            var encodedObjectCounts: [String: Int] = [:]
            var objectRecordEntries: [(key: Data, category: String, bytes: Data)] = []
            var overallStatus: EvidenceStatus = .unsupported
            var candidateIssueCode: String?

            do {
                try writer.prepareNewBindings(savedGlobalKeys: [], imageTemplates: candidateTemplates,
                    genericObjectHeader: genericHeader, buttonArrayTemplate: buttonTemplate)
                let outputRecordCount = writer.newImageBindings.count + writer.newTextBindings.count +
                    writer.newMessageBindings.count + writer.newButtonBindings.count + writer.newAliasBindings.count
                guard let recordCount = Int32(exactly: outputRecordCount) else {
                    throw ResourceError.rejected("v5_global_category_record_count_bounds")
                }
                var output = Data(emptyCalVal.prefix(arrays.globals.offset))
                writer.append(recordCount, to: &output)
                try writer.rewriteExistingRecords(into: &output, genericObjectHeader: genericHeader)
                try writer.appendNewRecords(to: &output)
                output.append(emptyCalVal[arrays.nextDecodedOffset...])
                // This is an in-memory diagnostic only. It permits reparsing the
                // supported subset so omissions and unsupported reasons can be
                // counted; this partial candidate is never returned to save code.
                try writer.validate(output, savedGlobalKeys: [], deletedRecordCount: 0,
                                    allowUnsupportedNewObjectsForResearchProbe: true)
                let checked = try SaveLegacyVariableArrays(state: output, at: 0)
                guard checked.nextDecodedOffset == output.count else {
                    throw ResourceError.rejected("v5_global_category_reader_boundary_mismatch")
                }
                for (index, record) in checked.globals.records.enumerated() {
                    let descriptor = asciiLower(try record.descriptor.cp932Text(in: output))
                    let category = record.rawObjectFlag == 1 ? "alias" : descriptor
                    let name = try record.name.cp932Text(in: output)
                    let key = Data(asciiLower(name).utf8)
                    let start = record.fixedRecord.decodedOffset
                    let end = index + 1 < checked.globals.records.count
                        ? checked.globals.records[index + 1].fixedRecord.decodedOffset : checked.nextDecodedOffset
                    guard start >= arrays.globals.offset + 4, start <= end, end <= checked.nextDecodedOffset else {
                        throw ResourceError.rejected("v5_object_candidate_record_span_invalid")
                    }
                    objectRecordEntries.append((key, category, Data(output[start..<end])))
                    encodedCounts[category, default: 0] += 1
                    if case .objects(let objects) = record.values {
                        encodedObjectCounts[category, default: 0] += objects.count
                    }
                }
                overallStatus = .inferred
            } catch ResourceError.rejected(let issue) {
                candidateIssueCode = safeUnsupportedReason(issue)
            } catch {
                candidateIssueCode = "v5_global_category_writer_error"
            }

            var preparedCounts: [String: Int] = [:]
            for item in writer.newImageBindings { preparedCounts[item.objectType, default: 0] += 1 }
            for item in writer.newTextBindings { preparedCounts[item.objectType, default: 0] += 1 }
            for _ in writer.newMessageBindings { preparedCounts["msg", default: 0] += 1 }
            for item in writer.newButtonBindings { preparedCounts[item.objectType, default: 0] += 1 }
            for _ in writer.newAliasBindings { preparedCounts["alias", default: 0] += 1 }
            let preparedKeys = Set(writer.newImageBindings.map(\.key) + writer.newTextBindings.map(\.key) +
                writer.newMessageBindings.map(\.key) + writer.newButtonBindings.map(\.key) +
                writer.newAliasBindings.map(\.key))

            var unsupportedCounts: [String: Int] = [:]
            var unsupportedReasons: [String: [String: Int]] = [:]
            for (key, reason) in writer.unsupportedNewObjects {
                let category = categoryByKey[key] ?? "other"
                unsupportedCounts[category, default: 0] += 1
                let code = safeUnsupportedReason(reason)
                unsupportedReasons[category, default: [:]][code, default: 0] += 1
            }

            func sceneVolumeBucket(_ value: Int32?) -> String {
                guard let value else { return "unset" }
                if value == 0 { return "explicit_zero" }
                if value == SaveLegacyScenePair.title03NativeConstructorVolumeCandidate {
                    return "explicit_constructor_default_0x100"
                }
                return "explicit_other"
            }
            func volumeTypeBucket(_ value: Int32?) -> String {
                guard let value else { return "unset" }
                return value == 0 ? "explicit_zero" : "explicit_nonzero"
            }
            let volumeBindings = categoryByKey.keys.sorted(by: { $0.lexicographicallyPrecedes($1) })
                .compactMap { key -> LegacyV5VolumeBindingObservation? in
                    guard let category = categoryByKey[key], ["img", "simg", "msg"].contains(category),
                          let binding = storage.global[key] else { return nil }
                    let handles = binding.elements.compactMap { value -> UInt64? in
                        guard case .object(let handle) = value else { return nil }
                        return handle
                    }
                    var sceneVolumeStateCounts: [String: Int] = [:]
                    var volumeTypeStateCounts: [String: Int] = [:]
                    if category == "msg" {
                        for handle in handles {
                            sceneVolumeStateCounts["not_stored_on_message", default: 0] += 1
                            volumeTypeStateCounts[volumeTypeBucket(storage.messages[handle]?.volumeType), default: 0] += 1
                        }
                    } else {
                        for handle in handles {
                            guard let image = storage.images[handle] else {
                                sceneVolumeStateCounts["image_state_missing", default: 0] += 1
                                volumeTypeStateCounts["image_state_missing", default: 0] += 1
                                continue
                            }
                            sceneVolumeStateCounts[sceneVolumeBucket(image.volume), default: 0] += 1
                            volumeTypeStateCounts[volumeTypeBucket(image.volumeType), default: 0] += 1
                        }
                    }
                    let disposition: String
                    if let issue = writer.unsupportedNewObjects[key] {
                        disposition = "unsupported:\(safeUnsupportedReason(issue))"
                    } else if preparedKeys.contains(key) {
                        disposition = "prepared_for_writer"
                    } else {
                        disposition = "not_prepared"
                    }
                    return .init(category: category, bindingKeySHA256: key.sha256Hex,
                        objectCount: handles.count,
                        volumeSource: category == "msg" ?
                            "MessageObject lacks scene-volume field; volumeType is separate" :
                            "ScriptStorage.ImageObject.volume",
                        sceneVolumeStateCounts: sceneVolumeStateCounts,
                        volumeTypeStateCounts: volumeTypeStateCounts,
                        constructorDefaultVolumeCandidateAppliedCount:
                            writer.constructorDefaultVolumeAppliedByKey[key, default: 0],
                        writerDisposition: disposition)
                }

            var combinedStatus: EvidenceStatus = .unsupported
            var combinedReaderRecordCount: Int?
            var combinedKeySetMatches: Bool?
            var combinedDuplicateCount: Int?
            var combinedScalarRoundTrips: Int?
            var combinedObjectByteMatches: Int?
            var combinedAliasRecordCount: Int?
            var combinedAliasReferenceRoundTrips: Int?
            var combinedConsumedGroup: Bool?
            var combinedIssueCode: String?
            do {
                guard scalarObjectIntersection.isEmpty, unaccountedCalValKeys.isEmpty,
                      unexpectedCalValKeys.isEmpty, overallStatus == .inferred,
                      objectRecordEntries.count == objectKeys.count else {
                    throw ResourceError.rejected("v5_global_scalar_object_key_partition_mismatch")
                }
                let commonScalarTemplate = Data("CalVal\0\0".utf8) + Data([1, 0, 0, 0]) + Data(repeating: 0, count: 8)
                let commonScalarBytes = try SaveVariableArrays.encodeCalValValues(
                    template: commonScalarTemplate, storage: storage, newBindingKeys: scalarCalValKeys)
                let commonScalars = try SaveVariableArrays.readCalVal(state: commonScalarBytes, at: 0)
                guard commonScalars.nextDecodedOffset == commonScalarBytes.count,
                      commonScalars.records.count == scalarCalValKeys.count else {
                    throw ResourceError.rejected("v5_global_scalar_source_boundary_mismatch")
                }
                let restoredScalars = try ScriptStorage.stageSavedGlobalScalars(commonScalars)
                let sourceScalarKeys = Set(commonScalars.records.map {
                    Data(asciiLower($0.textFields[0]).utf8)
                })
                guard sourceScalarKeys == scalarCalValKeys,
                      commonScalars.records.allSatisfy({ record in
                          let key = Data(asciiLower(record.textFields[0]).utf8)
                          return restoredScalars.global[key]?.elements == storage.global[key]?.elements
                      }) else {
                    throw ResourceError.rejected("v5_global_scalar_source_key_or_value_mismatch")
                }

                func appendLegacyANSI(_ value: String, to data: inout Data) throws {
                    let bytes = try encodeScriptCP932(value)
                    guard !bytes.contains(0), let length = UInt16(exactly: bytes.count),
                          data.count <= SaveEnvelope.maxFileBytes - 2 - bytes.count else {
                        throw ResourceError.rejected("v5_global_scalar_candidate_string_bounds")
                    }
                    var little = length.littleEndian
                    withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
                    data.append(bytes)
                }
                func appendLegacyWord(_ value: Int32, to data: inout Data) {
                    var little = value.littleEndian
                    withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
                }
                func liveStringValues(_ values: [ScriptValue]) -> [String] {
                    values.compactMap { value in
                        guard case .string(let string) = value else { return nil }
                        return string
                    }
                }
                var scalarRecordEntries: [(key: Data, bytes: Data)] = []
                for record in commonScalars.records.sorted(by: {
                    Data(asciiLower($0.textFields[0]).utf8).lexicographicallyPrecedes(
                        Data(asciiLower($1.textFields[0]).utf8))
                }) {
                    let key = Data(asciiLower(record.textFields[0]).utf8)
                    guard scalarCalValKeys.contains(key),
                          let name = String(data: key, encoding: .utf8),
                          let binding = storage.global[key], !binding.elements.isEmpty,
                          let count = Int32(exactly: binding.elements.count) else {
                        throw ResourceError.rejected("v5_global_scalar_candidate_binding_shape")
                    }
                    var fixed = Data(repeating: 0, count: 14)
                    fixed[9] = 0
                    var bytes = fixed
                    let descriptor: String
                    switch record.values {
                    case .integers(let values):
                        guard values == binding.elements.compactMap(\.integer),
                              values.count == binding.elements.count else {
                            throw ResourceError.rejected("v5_global_scalar_candidate_integer_mismatch")
                        }
                        fixed[8] = 0
                        bytes = fixed
                        descriptor = "int"
                    case .strings(let values):
                        guard values == liveStringValues(binding.elements),
                              values.count == binding.elements.count else {
                            throw ResourceError.rejected("v5_global_scalar_candidate_string_mismatch")
                        }
                        fixed[8] = 1
                        bytes = fixed
                        descriptor = "str"
                    case .objectText, .absent:
                        throw ResourceError.rejected("v5_global_scalar_candidate_not_scalar")
                    }
                    try appendLegacyANSI(name, to: &bytes)
                    try appendLegacyANSI(descriptor, to: &bytes)
                    for dimension in [count, 1, 1, 1] { appendLegacyWord(dimension, to: &bytes) }
                    appendLegacyWord(count, to: &bytes)
                    switch record.values {
                    case .integers(let values):
                        for value in values { appendLegacyWord(value, to: &bytes) }
                    case .strings(let values):
                        for value in values { try appendLegacyANSI(value, to: &bytes) }
                    case .objectText, .absent:
                        throw ResourceError.rejected("v5_global_scalar_candidate_not_scalar")
                    }
                    scalarRecordEntries.append((key, bytes))
                }

                let orderedKeys = scalarRecordEntries.map(\.key) + objectRecordEntries.map(\.key)
                let uniqueKeys = Set(orderedKeys)
                combinedDuplicateCount = orderedKeys.count - uniqueKeys.count
                guard combinedDuplicateCount == 0, uniqueKeys == liveCalValKeys else {
                    throw ResourceError.rejected("v5_global_combined_candidate_key_set_mismatch")
                }
                let totalRecords = scalarRecordEntries.count + objectRecordEntries.count
                guard let count = Int32(exactly: totalRecords) else {
                    throw ResourceError.rejected("v5_global_combined_candidate_record_count_bounds")
                }
                var combined = Data(emptyCalVal.prefix(arrays.globals.offset))
                writer.append(count, to: &combined)
                for record in scalarRecordEntries { combined.append(record.bytes) }
                for record in objectRecordEntries { combined.append(record.bytes) }
                combined.append(emptyCalVal[arrays.nextDecodedOffset...])

                let checked = try SaveLegacyVariableArrays(state: combined, at: 0)
                let parsedKeysInOrder = try checked.globals.records.map {
                    Data(asciiLower(try $0.name.cp932Text(in: combined)).utf8)
                }
                combinedReaderRecordCount = checked.globals.records.count
                combinedKeySetMatches = Set(parsedKeysInOrder) == liveCalValKeys
                combinedConsumedGroup = checked.nextDecodedOffset == combined.count
                guard combinedKeySetMatches == true, combinedConsumedGroup == true,
                      parsedKeysInOrder == orderedKeys, checked.globals.records.count == totalRecords else {
                    throw ResourceError.rejected("v5_global_combined_reader_shape_mismatch")
                }
                let parsedByKey = Dictionary(uniqueKeysWithValues: checked.globals.records.enumerated().map {
                    (parsedKeysInOrder[$0.offset], ($0.offset, $0.element))
                })
                var scalarMatches = 0
                for scalar in scalarRecordEntries {
                    guard let (index, record) = parsedByKey[scalar.key],
                          let binding = storage.global[scalar.key],
                          record.dimensions == [Int32(binding.elements.count), 1, 1, 1] else {
                        throw ResourceError.rejected("v5_global_combined_scalar_missing")
                    }
                    let valuesMatch: Bool
                    switch record.values {
                    case .integers(let values):
                        valuesMatch = values == binding.elements.compactMap(\.integer) && record.kind == 0
                    case .strings(let references):
                        valuesMatch = try references.map { try $0.cp932Text(in: combined) } ==
                            liveStringValues(binding.elements) && record.kind == 1
                    case .objects, .absent:
                        valuesMatch = false
                    }
                    guard valuesMatch, parsedKeysInOrder[index] == scalar.key else {
                        throw ResourceError.rejected("v5_global_combined_scalar_value_mismatch")
                    }
                    scalarMatches += 1
                }
                combinedScalarRoundTrips = scalarMatches

                var objectBytesMatch = 0
                for objectRecord in objectRecordEntries {
                    guard let (index, record) = parsedByKey[objectRecord.key] else {
                        throw ResourceError.rejected("v5_global_combined_object_missing")
                    }
                    let start = record.fixedRecord.decodedOffset
                    let end = index + 1 < checked.globals.records.count
                        ? checked.globals.records[index + 1].fixedRecord.decodedOffset : checked.nextDecodedOffset
                    guard start <= end, end <= combined.count,
                          Data(combined[start..<end]) == objectRecord.bytes else {
                        throw ResourceError.rejected("v5_global_combined_object_bytes_changed")
                    }
                    objectBytesMatch += 1
                }
                combinedObjectByteMatches = objectBytesMatch

                let aliasRecords = checked.globals.records.filter { $0.rawObjectFlag == 1 }
                var aliasReferences = 0
                for record in aliasRecords {
                    let key = Data(asciiLower(try record.name.cp932Text(in: combined)).utf8)
                    guard let references = storage.savedObjectAliasTexts(key),
                          case .objects(let objects) = record.values,
                          try objects.map({ try $0.name.cp932Text(in: combined) }) == references else {
                        throw ResourceError.rejected("v5_global_combined_alias_reference_mismatch")
                    }
                    aliasReferences += references.count
                }
                combinedAliasRecordCount = aliasRecords.count
                combinedAliasReferenceRoundTrips = aliasReferences
                guard scalarMatches == scalarCalValKeys.count,
                      objectBytesMatch == objectRecordEntries.count else {
                    throw ResourceError.rejected("v5_global_combined_roundtrip_count_mismatch")
                }
                combinedStatus = .inferred
                captureCombinedCandidate?(combined)
            } catch ResourceError.rejected(let issue) {
                combinedIssueCode = safeUnsupportedReason(issue)
            } catch {
                combinedIssueCode = "v5_global_combined_candidate_error"
            }
            let combinedGlobalGroup = LegacyV5CombinedGlobalGroupCandidateProbe(
                status: combinedStatus,
                liveGlobalBindingCount: liveGlobalKeys.count,
                liveRoutineResultBindingCount: liveRoutineResultKeys.count,
                scalarSourceCandidateBindingCount: scalarCalValKeys.count,
                scalarRoutineResultBindingCount: scalarRoutineResultKeys.count,
                scalarObjectKeyIntersectionCount: scalarObjectIntersection.count,
                objectCandidateRecordCount: objectRecordEntries.count,
                expectedCalValKeyCount: liveCalValKeys.count,
                unexpectedCalValKeyCount: unexpectedCalValKeys.count,
                combinedReaderRecordCount: combinedReaderRecordCount,
                parsedKeySetMatchesCalValScope: combinedKeySetMatches,
                duplicateKeyCount: combinedDuplicateCount,
                unaccountedCalValKeyCount: unaccountedCalValKeys.count,
                scalarValueRoundTripCount: combinedScalarRoundTrips,
                objectRecordBytePreservationCount: combinedObjectByteMatches,
                aliasRecordCount: combinedAliasRecordCount,
                aliasReferenceRoundTripCount: combinedAliasReferenceRoundTrips,
                readerConsumedCompleteGroup: combinedConsumedGroup,
                recordOrderCandidate: "scalar_keys_sorted_lexically_then_V5_object_writer_order",
                scalarHeaderCandidate: "14-byte zeroed V5 header with kind/raw flag set; parser-tested placeholder",
                issueCode: combinedIssueCode)

            let summaries = categoryOrder.map { category in
                LegacyV5GlobalObjectCategoryCount(category: category,
                    liveBindingCount: liveBindingCounts[category, default: 0],
                    liveObjectCount: liveObjectCounts[category, default: 0],
                    preparedRecordCount: preparedCounts[category, default: 0],
                    encodedRecordCount: encodedCounts[category, default: 0],
                    unsupportedBindingCount: unsupportedCounts[category, default: 0],
                    unsupportedReasons: unsupportedReasons[category, default: [:]])
            }
            let firstNonButton = ["img", "simg", "list", "table", "msg", "alias"]
                .first { encodedCounts[$0, default: 0] > 0 }
            let candidateObjects = firstNonButton.map { encodedObjectCounts[$0] ?? 0 }
            let candidateStatus: EvidenceStatus
            if firstNonButton != nil, overallStatus == .inferred {
                candidateStatus = .inferred
            } else if liveBindingCounts["img", default: 0] + liveBindingCounts["simg", default: 0] +
                liveBindingCounts["list", default: 0] + liveBindingCounts["table", default: 0] +
                liveBindingCounts["msg", default: 0] + liveBindingCounts["alias", default: 0] > 0 {
                candidateStatus = .unsupported
                if candidateIssueCode == nil {
                    candidateIssueCode = imageTemplateIssue ?? "v5_non_button_candidate_not_written"
                }
            } else {
                candidateStatus = .notTested
            }
            return .init(status: overallStatus, categories: summaries, volumeBindings: volumeBindings,
                constructorDefaultVolumeCandidate: imageTemplate?.constructorDefaultVolumeCandidate,
                combinedGlobalGroup: combinedGlobalGroup,
                nonButtonCandidateCategory: firstNonButton,
                nonButtonCandidateStatus: candidateStatus,
                nonButtonCandidateObjectCount: candidateObjects,
                nonButtonCandidateRoundTripMatches: firstNonButton == nil ? nil : overallStatus == .inferred,
                nonButtonCandidateIssueCode: candidateIssueCode)
        }

        package static func probeLiveButtonArrayCandidate(storage: ScriptStorage,
                                                          catalog: ScriptModuleCatalog?,
                                                          repository: ScriptRepository?,
                                                          jpegEncoder: (@Sendable (Data) throws -> Data)?)
            -> LegacyV5ButtonArrayCandidateProbe {
            let candidates = storage.global.compactMap { key, binding -> (Data, ScriptBinding, [UInt64])? in
                guard !storage.globalObjectAliases.contains(key), binding.elements.count == 6 else { return nil }
                let handles = binding.elements.compactMap { value -> UInt64? in
                    guard case .object(let handle) = value else { return nil }
                    return handle
                }
                guard handles.count == binding.elements.count,
                      handles.allSatisfy({
                          storage.buttons.contains($0) && storage.visualObjectTypes[$0] == "btn"
                      }) else {
                    return nil
                }
                return (key, binding, handles)
            }
            guard candidates.count == 1, let (buttonKey, buttonBinding, handles) = candidates.first else {
                return .init(status: .unsupported, sourceObjectCount: 0,
                    encodedGlobalRecordCount: nil, encodedObjectCount: nil, dimensions: nil,
                    objectOrderMatches: nil, payloadRoundTripCount: nil, aliasReferenceCount: nil,
                    usedGenericObjectEncoder: false,
                    issueCode: candidates.isEmpty ? "v5_btn_array_source_missing" : "v5_btn_array_source_ambiguous")
            }

            do {
                guard let firstHandle = handles.first,
                      let layerFlags = storage.buttonLayerAuxiliaryFlags[firstHandle] else {
                    throw ResourceError.rejected("v5_btn_array_layer_flags_missing")
                }
                let sceneTemplate = try SaveLegacyScenePair.buttonConstructorSceneTemplateCandidate(
                    layerFlags: layerFlags)
                let buttonTemplate = try buttonArrayTemplateCandidate(from: sceneTemplate)
                let emptyCalVal = Data("CalVal\0\0".utf8) + Data([1, 0, 0, 0]) + Data(repeating: 0, count: 8)
                let arrays = try SaveLegacyVariableArrays(state: emptyCalVal, at: 0)
                guard arrays.nextDecodedOffset == emptyCalVal.count, arrays.globals.records.isEmpty else {
                    throw ResourceError.rejected("v5_btn_array_empty_writer_template_mismatch")
                }
                var candidateStorage = storage
                candidateStorage.global = [buttonKey: buttonBinding]
                candidateStorage.globalObjectAliases = []
                candidateStorage.deletedGlobalBindings = []
                let visual = LegacyV5VisualPayloads(storage: candidateStorage, catalog: catalog,
                    repository: repository, jpegEncoder: jpegEncoder)
                var writer = GlobalObjectWriter(arrays: arrays, state: emptyCalVal,
                    globalEnd: arrays.nextDecodedOffset, visual: visual,
                    activePlacementTransitionHandles: [], buttonArrayTemplate: buttonTemplate)
                let encoded = try writer.encode(donor: arrays, donorState: emptyCalVal)
                let checked = try SaveLegacyVariableArrays(state: encoded, at: 0)
                guard checked.nextDecodedOffset == encoded.count,
                      checked.globals.records.count == 1 else {
                    throw ResourceError.rejected("v5_btn_array_record_count_roundtrip_mismatch")
                }
                let record = checked.globals.records[0]
                let expectedName = String(data: buttonKey, encoding: .utf8)
                guard record.kind == 2, record.rawObjectFlag == 0,
                      try record.name.cp932Text(in: encoded) == expectedName,
                      try asciiLower(record.descriptor.cp932Text(in: encoded)) == "btn",
                      case .objects(let objects) = record.values, objects.count == handles.count else {
                    throw ResourceError.rejected("v5_btn_array_shape_roundtrip_mismatch")
                }
                let expectedOwners = try handles.map {
                    try candidateStorage.legacyObjectOwnerIdentity(for: $0, allowInferredArrayName: true).name
                }
                let ownerOrderMatches = try zip(objects, expectedOwners).allSatisfy { object, owner in
                    try object.name.cp932Text(in: encoded) == owner
                }
                let payloadCount = objects.count(where: {
                    if case .button = $0.payload { return true }
                    return false
                })
                guard ownerOrderMatches, payloadCount == handles.count else {
                    throw ResourceError.rejected("v5_btn_array_order_or_payload_roundtrip_mismatch")
                }
                return .init(status: .inferred, sourceObjectCount: handles.count,
                    encodedGlobalRecordCount: checked.globals.records.count,
                    encodedObjectCount: objects.count, dimensions: record.dimensions,
                    objectOrderMatches: ownerOrderMatches, payloadRoundTripCount: payloadCount,
                    aliasReferenceCount: 0, usedGenericObjectEncoder: false, issueCode: nil)

            } catch ResourceError.rejected(let issue) {
                let code = issue.split(separator: ":", maxSplits: 1).first.map(String.init) ??
                    "v5_btn_array_candidate_error"
                return .init(status: .unsupported, sourceObjectCount: handles.count,
                    encodedGlobalRecordCount: nil, encodedObjectCount: nil, dimensions: nil,
                    objectOrderMatches: nil, payloadRoundTripCount: nil, aliasReferenceCount: nil,
                    usedGenericObjectEncoder: false, issueCode: code)
            } catch {
                return .init(status: .unsupported, sourceObjectCount: handles.count,
                    encodedGlobalRecordCount: nil, encodedObjectCount: nil, dimensions: nil,
                    objectOrderMatches: nil, payloadRoundTripCount: nil, aliasReferenceCount: nil,
                    usedGenericObjectEncoder: false, issueCode: "v5_btn_array_candidate_error")
            }
        }

        mutating func encode(donor: SaveLegacyVariableArrays, donorState: Data) throws -> Data {
            var output = Data(state.prefix(globals.offset))
            let savedGlobalKeys = try Set(globals.records.map {
                Data(asciiLower(try $0.name.cp932Text(in: state)).utf8)
            })
            let templates = try imageTemplates(from: [(arrays, state), (donor, donorState)])
            // All available donor records share the same zeroed opaque TImoVal
            // header bytes (verified on the current private donor). Reusing this
            // generic object header across list/table/alias classes is an inferred
            // candidate; complete V5 publication remains gated below.
            let genericObjectHeader = try templates.first { template in
                guard template.objectType == "img", template.record.dimensions == [1, 1, 1, 1] else { return false }
                let fixed = try template.record.fixedRecord.verifiedBytes(in: template.state)
                return fixed.count == 14 && fixed[8] == 2 && fixed[9] == 0 &&
                    fixed.prefix(8).allSatisfy({ $0 == 0 }) && fixed.dropFirst(10).allSatisfy({ $0 == 0 })
            }
            try prepareNewBindings(savedGlobalKeys: savedGlobalKeys, imageTemplates: templates,
                                   genericObjectHeader: genericObjectHeader,
                                   buttonArrayTemplate: buttonArrayTemplate)
            guard output.count <= SaveEnvelope.maxFileBytes - 4 else {
                throw ResourceError.rejected("legacy_calval_object_write_size_limit")
            }
            let deletedRecordCount = try globals.records.reduce(into: 0) { count, record in
                let key = Data(asciiLower(try record.name.cp932Text(in: state)).utf8)
                if storage.deletedGlobalBindings.contains(key) { count += 1 }
            }
            guard let retainedGlobalCount = Int32(exactly: globals.records.count - deletedRecordCount +
                newImageBindings.count + newTextBindings.count + newMessageBindings.count +
                newButtonBindings.count + newAliasBindings.count) else {
                throw ResourceError.rejected("legacy_calval_object_write_record_count")
            }
            append(retainedGlobalCount, to: &output)
            try rewriteExistingRecords(into: &output, genericObjectHeader: genericObjectHeader)
            try appendNewRecords(to: &output)
            for (key, binding) in storage.global where key != resultObjectKey &&
                binding.elements.contains(where: { if case .object = $0 { return true }; return false }) {
                if unsupportedNewObjects[key] != nil { continue }
                guard seen.contains(key) else {
                    throw ResourceError.rejected("legacy_calval_new_object_binding_unencoded:key_sha256=\(key.sha256Hex)")
                }
            }
            guard output.count <= SaveEnvelope.maxFileBytes,
                  state.count - globalEnd <= SaveEnvelope.maxFileBytes - output.count else {
                throw ResourceError.rejected("legacy_calval_object_write_size_limit")
            }
            output.append(state[globalEnd...])
            try validate(output, savedGlobalKeys: savedGlobalKeys, deletedRecordCount: deletedRecordCount)
            return output
        }

        private func imageTemplates(from templateSources: [(SaveLegacyVariableArrays, Data)]) throws -> [ImageTemplate] {
            var imageTemplates: [ImageTemplate] = []
            for (variables, templateState) in templateSources {
                guard variables.matchesParsedState(templateState) else {
                    throw ResourceError.rejected("legacy_calval_image_donor_template_changed")
                }
                for record in variables.globals.records where record.kind == 2 && record.rawObjectFlag == 0 {
                    let type = asciiLower(try record.descriptor.cp932Text(in: templateState))
                    guard ["img", "simg"].contains(type), case .objects(let objects) = record.values,
                          !objects.isEmpty else { continue }
                    var scenes: [SaveLegacyScenePair.Scene] = []
                    var allScenes = true
                    for object in objects {
                        guard case .scene(let scene)? = object.payload else { allScenes = false; break }
                        scenes.append(scene)
                    }
                    if allScenes {
                        imageTemplates.append(.init(record: record, state: templateState,
                            objectType: type, scenes: scenes, constructorDefaultVolumeCandidate: nil))
                    }
                }
            }
            return imageTemplates
        }

        private mutating func prepareNewBindings(savedGlobalKeys: Set<Data>, imageTemplates: [ImageTemplate],
                                                 genericObjectHeader: ImageTemplate?,
                                                 buttonArrayTemplate: ButtonArrayTemplate?) throws {
            let newObjectKeys = storage.global.keys.filter { key in
                key != resultObjectKey && !savedGlobalKeys.contains(key) &&
                    storage.global[key]?.elements.contains(where: { if case .object = $0 { return true }; return false }) == true
            }.sorted { $0.lexicographicallyPrecedes($1) }
            for key in newObjectKeys {
                guard let binding = storage.global[key], !binding.elements.isEmpty,
                      binding.elements.count <= 4096,
                      binding.elements.allSatisfy({ if case .object = $0 { return true }; return false }) else {
                    unsupportedNewObjects[key] = "mixed_or_oversized"
                    continue
                }
                let handles = binding.elements.compactMap { value -> UInt64? in
                    guard case .object(let handle) = value else { return nil }
                    return handle
                }
                let objectTypes = Set(handles.map { handle -> String in
                    if storage.globalObjectAliases.contains(key) { return "alias" }
                    if let declared = storage.visualObjectTypes[handle] { return asciiLower(declared) }
                    if storage.images[handle] != nil { return "image" }
                    if storage.messages[handle] != nil { return "msg" }
                    if storage.buttons.contains(handle) { return "button" }
                    if storage.lists[handle] != nil { return "list" }
                    if storage.tables[handle] != nil { return "table" }
                    return "unknown_object"
                })
                guard objectTypes.count == 1, let objectType = objectTypes.first,
                      handles.count == binding.elements.count,
                      let name = String(data: key, encoding: .utf8),
                      Data(asciiLower(name).utf8) == key,
                      (try? encodeScriptCP932(name)) != nil,
                      let elementCount = Int32(exactly: handles.count) else {
                    unsupportedNewObjects[key] = "object_type_or_name_\(objectTypes.sorted().joined(separator: "+"))"
                    continue
                }
                switch objectType {
                case "img", "simg":
                    let dimensions = [elementCount, 1, 1, 1]
                    let matchingTemplates = imageTemplates.filter {
                        $0.objectType == objectType || ((objectType == "img" || objectType == "simg") && $0.objectType == "img")
                    }
                    let exactTemplate = matchingTemplates.first {
                        $0.record.dimensions == dimensions && $0.scenes.count == handles.count
                    }
                    let genericTemplate = try matchingTemplates.first { template in
                        guard template.scenes.count == 1,
                              template.record.dimensions == [1, 1, 1, 1] else { return false }
                        let fixed = try template.record.fixedRecord.verifiedBytes(in: template.state)
                        return fixed.count == 14 && fixed[8] == 2 && fixed[9] == 0 &&
                            fixed.prefix(8).allSatisfy({ $0 == 0 }) && fixed.dropFirst(10).allSatisfy({ $0 == 0 })
                    }
                    // img/simg share the pinned scene writer. For larger arrays, the
                    // donor header is reused only after checking the observed zeroed
                    // opaque fields; new scene state still passes its own strict profile.
                    guard let template = exactTemplate ?? genericTemplate else {
                        unsupportedNewObjects[key] = "img_record_template_missing_count_\(handles.count)"
                        continue
                    }
                    guard let catalog = visual.catalog else {
                        unsupportedNewObjects[key] = "img_catalog_missing"
                        continue
                    }
                    do {
                        var ownerNames: [String] = []
                        var resourceNames: [String] = []
                        var scenes: [Data] = []
                        constructorDefaultVolumeAppliedByKey[key] = 0
                        for (index, handle) in handles.enumerated() {
                            guard var image = storage.images[handle] else {
                                throw ResourceError.rejected("image_state_missing")
                            }
                            if image.volume == nil, let defaultVolume = template.constructorDefaultVolumeCandidate {
                                image.volume = defaultVolume
                                constructorDefaultVolumeAppliedByKey[key, default: 0] += 1
                            }
                            let resourceName = try visual.newImageName(image, catalog: catalog)
                            ownerNames.append(try ownerName(handle))
                            resourceNames.append(resourceName)
                            let templateScene = template.scenes[min(index, template.scenes.count - 1)]
                            let layerImageCandidates = try storage.title03ImageLayerCandidates(
                                image: image, repository: visual.repository, jpegEncoder: visual.jpegEncoder)
                            scenes.append(try templateScene.replacingSimpleImageState(in: template.state,
                                image: image, sourceName: resourceName,
                                hasActivePlacementTransition: activePlacementTransitionHandles.contains(handle),
                                currentVisualTick: storage.visualTicks,
                                layerImageCandidates: layerImageCandidates))
                            if image.hasExtendedContainerMetadata {
                                inferredExtendedImageActionHandles.insert(handle)
                            }
                        }
                        newImageBindings.append(.init(key: key, objectType: objectType,
                            exemplar: template.record, exemplarState: template.state,
                            ownerNames: ownerNames, resourceNames: resourceNames, scenes: scenes))
                    } catch ResourceError.rejected(let issue) {
                        let token = issue.split(separator: ":", maxSplits: 1).first.map(String.init) ?? "unknown"
                        let code = String(token.unicodeScalars.filter {
                            CharacterSet.alphanumerics.contains($0) || $0 == "_"
                        })
                        unsupportedNewObjects[key] = "img_payload_\(code.isEmpty ? "unknown" : code)"
                    } catch {
                        unsupportedNewObjects[key] = "img_payload_outside_profile"
                    }
                case "list", "table":
                    guard let header = genericObjectHeader else {
                        unsupportedNewObjects[key] = "\(objectType)_generic_object_header_unavailable"
                        continue
                    }
                    do {
                        var ownerNames: [String] = []
                        var textItems: [[String]] = []
                        for handle in handles {
                            let items: [String]
                            if objectType == "list" {
                                guard let list = storage.lists[handle] else {
                                    throw ResourceError.rejected("list_state_missing")
                                }
                                items = list.rawLines
                            } else {
                                guard let table = storage.tables[handle] else {
                                    throw ResourceError.rejected("table_state_missing")
                                }
                                items = try table.savedTextLines()
                            }
                            guard items.count <= 10_000,
                                  items.allSatisfy({ text in
                                      guard let bytes = try? encodeScriptCP932(text) else { return false }
                                      return bytes.count <= Int(UInt16.max)
                                  }) else {
                                throw ResourceError.rejected("text_object_state_outside_profile")
                            }
                            ownerNames.append(try ownerName(handle))
                            textItems.append(items)
                        }
                        newTextBindings.append(.init(key: key, objectType: objectType,
                            exemplar: header.record, exemplarState: header.state,
                            ownerNames: ownerNames, items: textItems))
                    } catch ResourceError.rejected(let issue) {
                        let token = issue.split(separator: ":", maxSplits: 1).first.map(String.init) ?? "unknown"
                        unsupportedNewObjects[key] = "\(objectType)_\(token)"
                    } catch {
                        unsupportedNewObjects[key] = "\(objectType)_state_outside_profile"
                    }
                case "msg":
                    guard let template = genericObjectHeader, template.scenes.count == 1 else {
                        unsupportedNewObjects[key] = "msg_generic_object_template_unavailable"
                        continue
                    }
                    do {
                        var ownerNames: [String] = []
                        var payloads: [MessagePayload] = []
                        constructorDefaultVolumeAppliedByKey[key] = 0
                        for handle in handles {
                            ownerNames.append(try ownerName(handle))
                            payloads.append(try visual.messagePayload(handle, template: template.scenes[0],
                                templateState: template.state,
                                constructorDefaultVolumeCandidate: template.constructorDefaultVolumeCandidate))
                            if payloads.last?.constructorDefaultVolumeCandidateApplied == true {
                                constructorDefaultVolumeAppliedByKey[key, default: 0] += 1
                            }
                        }
                        newMessageBindings.append(.init(key: key, exemplar: template.record,
                            exemplarState: template.state, dimensions: [elementCount, 1, 1, 1], ownerNames: ownerNames, payloads: payloads))
                    } catch ResourceError.rejected(let issue) {
                        let token = issue.split(separator: ":", maxSplits: 1).first.map(String.init) ?? "unknown"
                        unsupportedNewObjects[key] = "msg_\(token)"
                    } catch {
                        unsupportedNewObjects[key] = "msg_state_outside_profile"
                    }
                case "btn", "sbtn":
                    let templateRecord: Record
                    let templateState: Data
                    let templateScene: SaveLegacyScenePair.Scene
                    if let buttonArrayTemplate {
                        templateRecord = buttonArrayTemplate.record
                        templateState = buttonArrayTemplate.state
                        templateScene = buttonArrayTemplate.scene
                    } else if let genericObjectHeader, genericObjectHeader.scenes.count == 1 {
                        templateRecord = genericObjectHeader.record
                        templateState = genericObjectHeader.state
                        templateScene = genericObjectHeader.scenes[0]
                    } else {
                        unsupportedNewObjects[key] = "\(objectType)_generic_object_template_unavailable"
                        continue
                    }
                    do {
                        var ownerNames: [String] = []
                        var payloads: [ButtonPayload] = []
                        for handle in handles {
                            ownerNames.append(try ownerName(handle))
                            payloads.append(try visual.buttonPayload(handle, isSystemButton: objectType == "sbtn",
                                template: templateScene, templateState: templateState))
                        }
                        newButtonBindings.append(.init(key: key, objectType: objectType,
                            exemplar: templateRecord, exemplarState: templateState, dimensions: [elementCount, 1, 1, 1],
                            ownerNames: ownerNames, payloads: payloads))
                    } catch ResourceError.rejected(let issue) {
                        let token = issue.split(separator: ":", maxSplits: 1).first.map(String.init) ?? "unknown"
                        unsupportedNewObjects[key] = "\(objectType)_\(token)"
                    } catch {
                        unsupportedNewObjects[key] = "\(objectType)_state_outside_profile"
                    }
                case "button":
                    unsupportedNewObjects[key] = "button_object_type_unresolved"
                case "alias":
                    guard let header = genericObjectHeader,
                          let references = storage.savedObjectAliasTexts(key),
                          references.count == handles.count,
                          references.allSatisfy({ (try? encodeScriptCP932($0).count) != nil }) else {
                        unsupportedNewObjects[key] = "alias_reference_or_header_unavailable"
                        continue
                    }
                    newAliasBindings.append(.init(key: key, exemplar: header.record,
                        exemplarState: header.state, references: references))
                default:
                    unsupportedNewObjects[key] = "object_type_\(objectType)"
                }
            }
        }

        private mutating func rewriteExistingRecords(into output: inout Data, genericObjectHeader: ImageTemplate?) throws {
            // These registered classes inherit empty native object save/load callbacks.
            // Their CalVal entries carry names but no per-object payload, so unchanged,
            // identity-matched records can be retained byte-for-byte.
            let emptyPayloadObjectTypes = SaveLegacyVariableArrays.writerEmptyPayloadObjectTypes
            for index in globals.records.indices {
                let record = globals.records[index]
                let start = record.fixedRecord.decodedOffset
                let end = index + 1 < globals.records.count
                    ? globals.records[index + 1].fixedRecord.decodedOffset : globalEnd
                guard start >= globals.offset + 4, start <= end, end <= globalEnd else {
                    throw ResourceError.rejected("legacy_calval_record_boundary")
                }
                let key = Data(asciiLower(try record.name.cp932Text(in: state)).utf8)
                guard seen.insert(key).inserted else {
                    throw ResourceError.rejected("legacy_calval_object_binding_collision")
                }
                if storage.deletedGlobalBindings.contains(key) { continue }
                guard case .objects(let objects) = record.values else {
                    try appendBytes(Data(state[start..<end]), to: &output)
                    continue
                }
                let objectType = asciiLower(try record.descriptor.cp932Text(in: state))
                guard let binding = storage.global[key], binding.elements.count == objects.count,
                      !objects.isEmpty else {
                    throw ResourceError.rejected("legacy_calval_live_object_binding_mismatch")
                }
                if record.rawObjectFlag == 1, objectType == "obj", objects.allSatisfy({ $0.payload == nil }),
                   let references = storage.savedSoundAliasTexts(key) {
                    // Stream handles resolve through snd[n] and have no owned-object name.
                    if try objects.map({ try $0.name.cp932Text(in: state) }) == references {
                        try appendBytes(Data(state[start..<end]), to: &output)
                    } else {
                        try appendHeader(record, objectCount: objects.count, to: &output)
                        for reference in references { try appendText(reference, to: &output) }
                    }
                    rewrittenSoundAliases.append((key, references))
                    continue
                }
                let objectNames = try zip(objects, binding.elements).map { object, value -> String in
                    guard case .object(let handle) = value else {
                        throw ResourceError.rejected("legacy_calval_live_object_type_mismatch")
                    }
                    let currentName = handle == ScriptStorage.nullHandle ? "" : try ownerName(handle)
                    let savedName = try object.name.cp932Text(in: state)
                    if handle != ScriptStorage.nullHandle,
                       Data(asciiLower(currentName).utf8) != Data(asciiLower(savedName).utf8) {
                        throw ResourceError.rejected("legacy_calval_owned_object_identity_changed")
                    }
                    return currentName
                }

                if record.rawObjectFlag == 0, objectType == "msg" {
                    var payloads: [MessagePayload] = []
                    var savedNames: [String] = []
                    try appendHeader(record, objectCount: objects.count, to: &output)
                    for (object, value) in zip(objects, binding.elements) {
                        guard case .object(let handle) = value, case .message(let saved)? = object.payload else {
                            throw ResourceError.rejected("legacy_calval_message_object_payload_mismatch")
                        }
                        try saved.validateSavedText(in: state)
                        let payload = try visual.messagePayload(handle, template: saved.scene, templateState: state)
                        savedNames.append(try object.name.cp932Text(in: state))
                        payloads.append(payload)
                        try appendReference(object.name, to: &output)
                        try appendMessagePayload(payload, to: &output)
                    }
                    rewrittenMessageBindings.append(.init(key: key, exemplar: record, exemplarState: state,
                        dimensions: record.dimensions, ownerNames: savedNames, payloads: payloads))
                    continue
                }
                if record.rawObjectFlag == 0, objectType == "btn" || objectType == "sbtn" {
                    // The existing button serializer builds its layer and sound groups
                    // from a clean scene template and the current modeled fields.
                    guard let template = genericObjectHeader, template.scenes.count == 1 else {
                        throw ResourceError.rejected("legacy_calval_button_scene_template_unavailable")
                    }
                    var payloads: [ButtonPayload] = []
                    var savedNames: [String] = []
                    try appendHeader(record, objectCount: objects.count, to: &output)
                    for (object, value) in zip(objects, binding.elements) {
                        guard case .object(let handle) = value, case .button(let saved, let tail)? = object.payload,
                              try ScriptStorage.title03ButtonClickCountdown(
                                in: tail.verifiedBytes(in: state), isSystemButton: objectType == "sbtn") != nil else {
                            throw ResourceError.rejected("legacy_calval_button_object_payload_mismatch")
                        }
                        try saved.validateSavedText(in: state)
                        let payload = try visual.buttonPayload(handle, isSystemButton: objectType == "sbtn",
                            template: template.scenes[0], templateState: template.state)
                        savedNames.append(try object.name.cp932Text(in: state))
                        payloads.append(payload)
                        try appendReference(object.name, to: &output)
                        try appendButtonPayload(payload, to: &output)
                    }
                    rewrittenButtonBindings.append(.init(key: key, objectType: objectType, exemplar: record,
                        exemplarState: state, dimensions: record.dimensions, ownerNames: savedNames, payloads: payloads))
                    continue
                }

                var changed = false
                var liveItems: [[String]] = []
                var liveImageScenes: [Data] = []
                if record.rawObjectFlag == 0, objectType == "list" || objectType == "table" {
                    for (object, value) in zip(objects, binding.elements) {
                        guard case .object(let handle) = value,
                              case .textItems(let references)? = object.payload else {
                            throw ResourceError.rejected("legacy_calval_text_object_payload_mismatch")
                        }
                        let items: [String]
                        if objectType == "list" {
                            guard let list = storage.lists[handle] else {
                                throw ResourceError.rejected("legacy_calval_live_list_missing")
                            }
                            items = list.rawLines
                        } else {
                            guard let table = storage.tables[handle] else {
                                throw ResourceError.rejected("legacy_calval_live_table_missing")
                            }
                            items = try table.savedTextLines()
                        }
                        guard items.count <= 10_000 else {
                            throw ResourceError.rejected("legacy_calval_text_object_line_limit")
                        }
                        if try references.map({ try $0.cp932Text(in: state) }) != items { changed = true }
                        liveItems.append(items)
                    }
                } else if record.rawObjectFlag == 0, objectType == "img" || objectType == "simg" {
                    guard let catalog = visual.catalog else {
                        throw ResourceError.rejected("legacy_calval_image_scene_catalog_required")
                    }
                    for (object, value) in zip(objects, binding.elements) {
                        guard case .object(let handle) = value, let image = storage.images[handle],
                              case .scene(let scene)? = object.payload else {
                            throw ResourceError.rejected("legacy_calval_image_scene_live_identity_unavailable")
                        }
                        let logicalPath = try visual.existingImageName(image, catalog: catalog)
                        let layerImageCandidates = try storage.title03ImageLayerCandidates(
                            image: image, repository: visual.repository, jpegEncoder: visual.jpegEncoder)
                        let payload = try scene.replacingSimpleImageState(in: state, image: image,
                            sourceName: logicalPath,
                            hasActivePlacementTransition: activePlacementTransitionHandles.contains(handle),
                            currentVisualTick: storage.visualTicks,
                            layerImageCandidates: layerImageCandidates)
                        if image.hasExtendedContainerMetadata {
                            inferredExtendedImageActionHandles.insert(handle)
                        }
                        guard (scene.fixedRecord.decodedOffset..<scene.nextDecodedOffset).upperBound <= globalEnd else {
                            throw ResourceError.rejected("legacy_calval_image_scene_record_bounds")
                        }
                        let oldPayload = Data(state[scene.fixedRecord.decodedOffset..<scene.nextDecodedOffset])
                        if payload != oldPayload { changed = true }
                        liveImageScenes.append(payload)
                    }
                } else if record.rawObjectFlag == 1, objectType == "obj",
                          storage.globalObjectAliases.contains(key), objects.allSatisfy({ $0.payload == nil }) {
                    changed = zip(objects, objectNames).contains { pair in
                        let (object, currentName) = pair
                        let savedName = (try? object.name.cp932Text(in: state)) ?? ""
                        return Data(asciiLower(savedName).utf8) != Data(asciiLower(currentName).utf8)
                    }
                } else if record.rawObjectFlag == 0, emptyPayloadObjectTypes.contains(objectType),
                          objects.allSatisfy({ $0.payload == nil }), objectNames.allSatisfy({ !$0.isEmpty }) {
                    // No fields exist to rewrite for these classes. The owner-name
                    // check above proves that each live binding still names the saved object.
                    changed = false
                } else {
                    throw ResourceError.rejected("legacy_calval_object_write_outside_profile:type=\(objectType)")
                }
                guard changed else {
                    try appendBytes(Data(state[start..<end]), to: &output)
                    continue
                }
                try appendHeader(record, objectCount: objects.count, to: &output)
                if record.rawObjectFlag == 1 {
                    for name in objectNames { try appendText(name, to: &output) }
                } else if objectType == "img" || objectType == "simg" {
                    guard liveImageScenes.count == objects.count else {
                        throw ResourceError.rejected("legacy_calval_image_scene_count_mismatch")
                    }
                    for (object, scene) in zip(objects, liveImageScenes) {
                        try appendReference(object.name, to: &output)
                        try appendBytes(scene, to: &output)
                    }
                } else {
                    for (object, items) in zip(objects, liveItems) {
                        try appendReference(object.name, to: &output)
                        guard let count = Int32(exactly: items.count) else {
                            throw ResourceError.rejected("legacy_calval_text_object_line_limit")
                        }
                        append(count, to: &output)
                        for item in items { try appendText(item, to: &output) }
                    }
                }
            }
        }

        private mutating func appendNewRecords(to output: inout Data) throws {
            for imageBinding in newImageBindings {
                guard seen.insert(imageBinding.key).inserted,
                      let name = String(data: imageBinding.key, encoding: .utf8),
                      imageBinding.ownerNames.count == imageBinding.scenes.count,
                      imageBinding.resourceNames.count == imageBinding.scenes.count,
                      let count = Int32(exactly: imageBinding.scenes.count) else {
                    throw ResourceError.rejected("legacy_calval_new_image_record_shape_mismatch")
                }
                try appendBytes(imageBinding.exemplar.fixedRecord.verifiedBytes(in: imageBinding.exemplarState), to: &output)
                try appendANSI(encodeScriptCP932(name), to: &output)
                try appendText(imageBinding.objectType, to: &output)
                for dimension in [count, 1, 1, 1] { append(dimension, to: &output) }
                append(count, to: &output)
                for index in imageBinding.scenes.indices {
                    try appendText(imageBinding.ownerNames[index], to: &output)
                    try appendBytes(imageBinding.scenes[index], to: &output)
                }
            }
            for textBinding in newTextBindings {
                guard seen.insert(textBinding.key).inserted,
                      let name = String(data: textBinding.key, encoding: .utf8),
                      textBinding.ownerNames.count == textBinding.items.count,
                      let count = Int32(exactly: textBinding.items.count) else {
                    throw ResourceError.rejected("legacy_calval_new_text_object_shape_mismatch")
                }
                let fixed = try textBinding.exemplar.fixedRecord.verifiedBytes(in: textBinding.exemplarState)
                guard fixed.count == 14, fixed[8] == 2, fixed[9] == 0,
                      fixed.prefix(8).allSatisfy({ $0 == 0 }), fixed.dropFirst(10).allSatisfy({ $0 == 0 }) else {
                    throw ResourceError.rejected("legacy_calval_new_text_object_header_outside_profile")
                }
                try appendBytes(fixed, to: &output)
                try appendANSI(encodeScriptCP932(name), to: &output)
                try appendText(textBinding.objectType, to: &output)
                for dimension in [count, 1, 1, 1] { append(dimension, to: &output) }
                append(count, to: &output)
                for (owner, items) in zip(textBinding.ownerNames, textBinding.items) {
                    try appendText(owner, to: &output)
                    guard let itemCount = Int32(exactly: items.count) else {
                        throw ResourceError.rejected("legacy_calval_new_text_item_count")
                    }
                    append(itemCount, to: &output)
                    for item in items { try appendText(item, to: &output) }
                }
            }
            for messageBinding in newMessageBindings {
                guard seen.insert(messageBinding.key).inserted,
                      let name = String(data: messageBinding.key, encoding: .utf8),
                      messageBinding.ownerNames.count == messageBinding.payloads.count,
                      let count = Int32(exactly: messageBinding.payloads.count) else {
                    throw ResourceError.rejected("legacy_calval_new_message_record_shape_mismatch")
                }
                let fixed = try messageBinding.exemplar.fixedRecord.verifiedBytes(in: messageBinding.exemplarState)
                guard fixed.count == 14, fixed[8] == 2, fixed[9] == 0,
                      fixed.prefix(8).allSatisfy({ $0 == 0 }), fixed.dropFirst(10).allSatisfy({ $0 == 0 }) else {
                    throw ResourceError.rejected("legacy_calval_new_message_object_header_outside_profile")
                }
                try appendBytes(fixed, to: &output)
                try appendANSI(encodeScriptCP932(name), to: &output)
                try appendText("msg", to: &output)
                for dimension in [count, 1, 1, 1] { append(dimension, to: &output) }
                append(count, to: &output)
                for (owner, payload) in zip(messageBinding.ownerNames, messageBinding.payloads) {
                    try appendText(owner, to: &output)
                    try appendMessagePayload(payload, to: &output)
                }
            }
            for buttonBinding in newButtonBindings {
                guard seen.insert(buttonBinding.key).inserted,
                      let name = String(data: buttonBinding.key, encoding: .utf8),
                      buttonBinding.ownerNames.count == buttonBinding.payloads.count,
                      let count = Int32(exactly: buttonBinding.payloads.count) else {
                    throw ResourceError.rejected("legacy_calval_new_button_record_shape_mismatch")
                }
                let fixed = try buttonBinding.exemplar.fixedRecord.verifiedBytes(in: buttonBinding.exemplarState)
                guard fixed.count == 14, fixed[8] == 2, fixed[9] == 0,
                      fixed.prefix(8).allSatisfy({ $0 == 0 }), fixed.dropFirst(10).allSatisfy({ $0 == 0 }) else {
                    throw ResourceError.rejected("legacy_calval_new_button_object_header_outside_profile")
                }
                try appendBytes(fixed, to: &output)
                try appendANSI(encodeScriptCP932(name), to: &output)
                try appendText(buttonBinding.objectType, to: &output)
                for dimension in [count, 1, 1, 1] { append(dimension, to: &output) }
                append(count, to: &output)
                for (owner, payload) in zip(buttonBinding.ownerNames, buttonBinding.payloads) {
                    try appendText(owner, to: &output)
                    try appendButtonPayload(payload, to: &output)
                }
            }
            for aliasBinding in newAliasBindings {
                guard seen.insert(aliasBinding.key).inserted,
                      let name = String(data: aliasBinding.key, encoding: .utf8),
                      let count = Int32(exactly: aliasBinding.references.count) else {
                    throw ResourceError.rejected("legacy_calval_new_alias_shape_mismatch")
                }
                var fixed = try aliasBinding.exemplar.fixedRecord.verifiedBytes(in: aliasBinding.exemplarState)
                guard fixed.count == 14, fixed[8] == 2, fixed[9] == 0,
                      fixed.prefix(8).allSatisfy({ $0 == 0 }), fixed.dropFirst(10).allSatisfy({ $0 == 0 }) else {
                    throw ResourceError.rejected("legacy_calval_new_alias_header_outside_profile")
                }
                fixed[9] = 1
                try appendBytes(fixed, to: &output)
                try appendANSI(encodeScriptCP932(name), to: &output)
                try appendText("obj", to: &output)
                for dimension in [count, 1, 1, 1] { append(dimension, to: &output) }
                append(count, to: &output)
                for reference in aliasBinding.references { try appendText(reference, to: &output) }
            }
        }

        private mutating func ownerName(_ handle: UInt64) throws -> String {
            let identity: (name: String, status: EvidenceStatus)
            do {
                identity = try storage.legacyObjectOwnerIdentity(for: handle,
                    allowInferredArrayName: true)
            } catch ResourceError.rejected(let issue) where issue == "legacy_scope_write_identity_missing" {
                throw ResourceError.rejected("legacy_calval_object_identity_missing")
            }
            if identity.status == .inferred { inferredArrayOwnerNameHandles.insert(handle) }
            return identity.name
        }

        private func appendHeader(_ record: Record, objectCount: Int, to output: inout Data) throws {
            try appendBytes(record.fixedRecord.verifiedBytes(in: state), to: &output)
            try appendReference(record.name, to: &output)
            try appendReference(record.descriptor, to: &output)
            guard output.count <= SaveEnvelope.maxFileBytes - 20, record.dimensions.count == 4,
                  let count = Int32(exactly: objectCount), record.dimensions.first == count,
                  record.dimensions.dropFirst().allSatisfy({ $0 == 1 }) else {
                throw ResourceError.rejected("legacy_calval_object_shape_mismatch")
            }
            for dimension in record.dimensions { append(dimension, to: &output) }
            append(count, to: &output)
        }

        private func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        private func appendBytes(_ bytes: Data, to data: inout Data) throws {
            guard data.count <= SaveEnvelope.maxFileBytes,
                  bytes.count <= SaveEnvelope.maxFileBytes - data.count else {
                throw ResourceError.rejected("legacy_calval_object_write_size_limit")
            }
            data.append(bytes)
        }
        private func appendANSI(_ bytes: Data, to data: inout Data) throws {
            guard data.count <= SaveEnvelope.maxFileBytes - 2,
                  let length = UInt16(exactly: bytes.count),
                  bytes.count <= SaveEnvelope.maxFileBytes - data.count - 2 else {
                throw ResourceError.rejected("legacy_calval_object_string_bounds")
            }
            append(length, to: &data)
            data.append(bytes)
        }
        private func appendText(_ text: String, to data: inout Data) throws {
            try appendANSI(encodeScriptCP932(text), to: &data)
        }
        private func appendReference(_ reference: SaveReaderCursor.Reference, to data: inout Data) throws {
            _ = try reference.cp932Text(in: state)
            try appendANSI(reference.verifiedBytes(in: state), to: &data)
        }

        private func appendMessagePayload(_ payload: MessagePayload, to output: inout Data) throws {
            guard payload.scene.count >= 0x12a8, payload.fixedRecord.count == 0x29c,
                  payload.fixedRecord[0x21d] == 1, payload.strings.count == 4 else {
                throw ResourceError.rejected("legacy_calval_message_payload_outside_profile")
            }
            let savedMode = Int32(littleEndian: payload.fixedRecord.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: 0x21f, as: Int32.self)
            })
            guard savedMode == 2 else {
                throw ResourceError.rejected("legacy_calval_message_payload_outside_profile")
            }
            try appendBytes(payload.scene, to: &output)
            try appendBytes(payload.fixedRecord, to: &output)
            for string in payload.strings { try appendText(string, to: &output) }
        }

        private func appendButtonPayload(_ payload: ButtonPayload, to output: inout Data) throws {
            guard payload.soundNames.count == 32,
                  ScriptStorage.title03ButtonClickCountdown(in: payload.tail, isSystemButton: true) != nil else {
                throw ResourceError.rejected("legacy_calval_button_payload_outside_profile")
            }
            try appendMessagePayload(payload.message, to: &output)
            try appendBytes(payload.tail, to: &output)
        }
    }
}
