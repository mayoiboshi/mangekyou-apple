import Foundation

extension ScriptMachine {
    package var researchSceneObjectInventory: ResearchSceneObjectInventory {
        Self.makeResearchSceneObjectInventory(from: storage, presentationLayers: staticImageLayers,
            scopeTransitions: researchSceneScopeTransitions,
            scopeTransitionsTruncated: researchSceneScopeTransitionsTruncated,
            scopeTransitionTotalCount: researchSceneScopeTransitionTotalCount,
            nativeSceneScopeTagCounts: researchNativeSceneScopeTagCounts)
    }

    private static func researchSceneScopeObjectType(storage: ScriptStorage, handle: UInt64) -> String? {
        if let visualType = storage.visualObjectTypes[handle] { return visualType }
        if storage.tables[handle] != nil { return "table" }
        if storage.lists[handle] != nil { return "list" }
        if storage.movies[handle] != nil { return "movie" }
        if storage.timers[handle] != nil { return "timer" }
        if storage.bars[handle] != nil { return "bar" }
        if ScriptStorage.isDirectSoundHandle(handle) { return "direct_sound" }
        if ScriptStorage.isStreamHandle(handle) { return "stream_sound" }
        return nil
    }

    static func researchScopeSelectorBaseSHA256(_ raw: String) -> String? {
        let bytes = Array(raw.utf8)
        var index = 0
        while index < bytes.count, [9, 10, 11, 12, 13, 32].contains(Int(bytes[index])) { index += 1 }
        if index < bytes.count, bytes[index] == 36 { index += 1 }
        guard index < bytes.count else { return nil }
        let first = bytes[index]
        guard (65...90).contains(first) || (97...122).contains(first) || first == 95 else { return nil }
        let start = index
        index += 1
        while index < bytes.count {
            let byte = bytes[index]
            guard (65...90).contains(byte) || (97...122).contains(byte) ||
                (48...57).contains(byte) || byte == 95 else { break }
            index += 1
        }
        return Data(asciiLower(String(decoding: bytes[start..<index], as: UTF8.self)).utf8).sha256Hex
    }

    static func researchSceneScopeTransitionSnapshot(storage: ScriptStorage, step: Int,
                                                              location: ScriptLocation,
                                                              action: String,
                                                              selectorBaseSHA256s: [String?]?) -> ResearchSceneScopeTransitionSnapshot? {
        guard let frameIndex = storage.frames.indices.last else { return nil }
        let frame = storage.frames[frameIndex]
        let handles = Array(frame.tableScope.prefix(16))
        let selectorBases = Array((selectorBaseSHA256s ?? []).prefix(handles.count)) +
            Array(repeating: nil, count: max(0, 16 - min(handles.count, selectorBaseSHA256s?.count ?? 0)))
        let names = handles.map { handle -> String? in
            if handle == ScriptStorage.systemHandle { return "0_sys,0" }
            return storage.legacyObjectInstanceNamesByHandle[handle]
        }
        let nameHashes = names.map { $0.map { Data($0.utf8).sha256Hex } } +
            Array(repeating: nil, count: max(0, 16 - names.count))
        let objectTypes = handles.map { researchSceneScopeObjectType(storage: storage, handle: $0) } +
            Array(repeating: nil, count: max(0, 16 - handles.count))
        var identityHashes: [String?] = []
        var identityStatuses: [EvidenceStatus?] = []
        for handle in handles {
            if let identity = try? storage.legacyObjectOwnerIdentity(for: handle, allowInferredArrayName: true) {
                identityHashes.append(Data(identity.name.utf8).sha256Hex)
                identityStatuses.append(identity.status)
            } else {
                identityHashes.append(nil)
                identityStatuses.append(.unsupported)
            }
        }
        identityHashes += Array(repeating: nil, count: max(0, 16 - identityHashes.count))
        identityStatuses += Array(repeating: nil, count: max(0, 16 - identityStatuses.count))
        var selectorBindingScopes: [String?] = []
        var selectorBindingElementIndices: [[Int]] = []
        for (index, handle) in handles.enumerated() {
            let selectorHash = index < selectorBases.count ? selectorBases[index] : nil
            var matchedScope: String?
            var matchedIndices: [Int] = []
            if let selectorHash,
               let local = frame.locals.first(where: { $0.key.sha256Hex == selectorHash }) {
                matchedIndices = local.value.elements.enumerated().compactMap { elementIndex, value in
                    guard case .object(let candidate) = value, candidate == handle else { return nil }
                    return elementIndex
                }
                if !matchedIndices.isEmpty { matchedScope = "local" }
            } else if let selectorHash,
                      let global = storage.global.first(where: { $0.key.sha256Hex == selectorHash }) {
                matchedIndices = global.value.elements.enumerated().compactMap { elementIndex, value in
                    guard case .object(let candidate) = value, candidate == handle else { return nil }
                    return elementIndex
                }
                if !matchedIndices.isEmpty { matchedScope = "global" }
            }
            selectorBindingScopes.append(matchedScope)
            selectorBindingElementIndices.append(matchedIndices)
        }
        selectorBindingScopes += Array(repeating: nil, count: max(0, 16 - selectorBindingScopes.count))
        selectorBindingElementIndices += Array(repeating: [], count: max(0, 16 - selectorBindingElementIndices.count))
        var localObjectTypeCounts: [String: Int] = [:]
        for binding in frame.locals.values {
            for value in binding.elements {
                if case .object(let handle) = value {
                    let type = researchSceneScopeObjectType(storage: storage, handle: handle) ?? "untyped"
                    localObjectTypeCounts[type, default: 0] += 1
                }
            }
        }
        let entryLabelHash: String?
        if let entryLabel = frame.entryLabel {
            entryLabelHash = Data(entryLabel.utf8).sha256Hex
        } else {
            entryLabelHash = nil
        }
        let scopeSlotCount = frame.tableScope.count
        let scopeOverflowCount = max(0, scopeSlotCount - 16)
        let unresolvedNameCount = names.reduce(into: 0) { count, name in
            if name == nil { count += 1 }
        }
        let localBindingCount = frame.locals.count
        let objectAliasCount = frame.objectAliases.count
        let objectParameterCount = frame.objectParameterNames.count
        let snapshot = ResearchSceneScopeTransitionSnapshot(
            step: step,
            location: location,
            action: action,
            frameIndex: frameIndex,
            entryLabelSHA256: entryLabelHash,
            scopeSlotCount: scopeSlotCount,
            scopeOverflowCount: scopeOverflowCount,
            scopeNameSHA256s: nameHashes,
            scopeObjectTypes: objectTypes,
            scopeIdentityCandidateSHA256s: identityHashes,
            scopeIdentityCandidateStatuses: identityStatuses,
            selectorBaseSHA256s: Array(selectorBases.prefix(16)),
            selectorOwnerBindingScopes: selectorBindingScopes,
            selectorOwnerBindingElementIndices: selectorBindingElementIndices,
            unresolvedScopeNameCount: unresolvedNameCount,
            localBindingCount: localBindingCount,
            localObjectTypeCounts: localObjectTypeCounts,
            objectAliasCount: objectAliasCount,
            objectParameterCount: objectParameterCount)
        return snapshot
    }

    static func makeResearchSceneObjectInventory(from storage: ScriptStorage,
                                                          presentationLayers: [StaticImageLayer]? = nil,
                                                          scopeTransitions: [ResearchSceneScopeTransitionSnapshot] = [],
                                                          scopeTransitionsTruncated: Bool = false,
                                                          scopeTransitionTotalCount: Int = 0,
                                                          nativeSceneScopeTagCounts: [String: [String: Int]] = [:]) -> ResearchSceneObjectInventory {
        let maximumObjects = 512
        let maximumOwnersPerObject = 64

        func nameHash(_ value: String?) -> String? {
            guard let value else { return nil }
            return Data(value.utf8).sha256Hex
        }

        func owners(for handle: UInt64) -> ([ResearchSceneObjectOwnerSnapshot], Bool) {
            var result: [ResearchSceneObjectOwnerSnapshot] = []
            for (key, binding) in storage.global {
                for (index, value) in binding.elements.enumerated() {
                    if case .object(let candidate) = value, candidate == handle {
                        result.append(.init(scope: "global", frameIndex: nil,
                                            keySHA256: key.sha256Hex, elementIndex: index))
                    }
                }
            }
            for (frameIndex, frame) in storage.frames.enumerated() {
                for (key, binding) in frame.locals {
                    for (index, value) in binding.elements.enumerated() {
                        if case .object(let candidate) = value, candidate == handle {
                            result.append(.init(scope: "local", frameIndex: frameIndex,
                                                keySHA256: key.sha256Hex, elementIndex: index))
                        }
                    }
                }
            }
            result.sort {
                ($0.scope, $0.frameIndex ?? -1, $0.keySHA256, $0.elementIndex) <
                    ($1.scope, $1.frameIndex ?? -1, $1.keySHA256, $1.elementIndex)
            }
            return (Array(result.prefix(maximumOwnersPerObject)), result.count > maximumOwnersPerObject)
        }

        var items: [ResearchSceneObjectSnapshot] = []
        for (handle, image) in storage.images.sorted(by: { $0.key < $1.key }) {
            let ownerResult = owners(for: handle)
            let imageSlots = image.boundImages.keys.sorted()
            let soundNames: [String] = []
            items.append(.init(kind: "image", handle: handle,
                objectType: storage.visualObjectTypes[handle], owners: ownerResult.0,
                ownersTruncated: ownerResult.1,
                resourceNameSHA256: nameHash(image.resourceName),
                resourceSourceSHA256: image.resource?.sourceSHA256,
                resourceRangeSHA256: image.resource?.rangeSHA256,
                imageSlots: imageSlots,
                imageNameSHA256s: imageSlots.compactMap { image.boundImageNames[$0].map { Data($0.utf8).sha256Hex } },
                soundSlots: [], soundNameSHA256s: soundNames, userStringSHA256s: [],
                stateFlags: ["hasResource": image.resource != nil,
                    "hasExtendedContainerMetadata": image.hasExtendedContainerMetadata,
                    "isTheoraResource": image.isTheoraResource,
                    "isDrawable": image.isDrawable],
                stateCounts: ["boundImageSlots": image.boundImages.count,
                    "generatorRequests": image.generatorRequests.count,
                    "generatorFilterRequests": image.generatorFilterRequests.count,
                    "filterOverrides": image.filterOverrides.count]))
        }
        for (handle, message) in storage.messages.sorted(by: { $0.key < $1.key }) {
            let ownerResult = owners(for: handle)
            let imageSlots = message.backgroundBoundImages.keys.sorted()
            items.append(.init(kind: "message", handle: handle,
                objectType: storage.visualObjectTypes[handle], owners: ownerResult.0,
                ownersTruncated: ownerResult.1,
                resourceNameSHA256: nameHash(message.backgroundName),
                resourceSourceSHA256: message.background?.sourceSHA256,
                resourceRangeSHA256: nil,
                imageSlots: imageSlots,
                imageNameSHA256s: imageSlots.compactMap { message.backgroundBoundImageNames[$0].map { Data($0.utf8).sha256Hex } },
                soundSlots: [], soundNameSHA256s: [], userStringSHA256s: [],
                stateFlags: ["hasBackground": message.background != nil,
                    "backgroundIsTheora": message.backgroundIsTheora,
                    "backgroundHasExtendedContainerMetadata": message.backgroundHasExtendedContainerMetadata],
                stateCounts: ["backgroundBoundImageSlots": message.backgroundBoundImages.count,
                    "pendingOutput": message.pendingOutput.count,
                    "committedOutput": message.committedOutput.count]))
        }
        for handle in storage.buttons.sorted() {
            let ownerResult = owners(for: handle)
            let imageSlots = (storage.buttonImages[handle] ?? [:]).keys.sorted()
            let soundSlots = (storage.buttonSounds[handle] ?? [:]).keys.sorted()
            let userStrings = (storage.buttonUserStrings[handle] ?? [:]).keys.sorted().compactMap {
                storage.buttonUserStrings[handle]?[$0].map { Data($0.utf8).sha256Hex }
            }
            items.append(.init(kind: "button", handle: handle,
                objectType: storage.visualObjectTypes[handle], owners: ownerResult.0,
                ownersTruncated: ownerResult.1,
                resourceNameSHA256: nameHash(storage.buttonResourceNames[handle]),
                resourceSourceSHA256: storage.buttonResources[handle]?.sourceSHA256,
                resourceRangeSHA256: nil,
                imageSlots: imageSlots,
                imageNameSHA256s: imageSlots.compactMap { storage.buttonImageNames[handle]?[$0].map { Data($0.utf8).sha256Hex } },
                soundSlots: soundSlots,
                soundNameSHA256s: soundSlots.compactMap { storage.buttonSoundNames[handle]?[$0].map { Data($0.utf8).sha256Hex } },
                userStringSHA256s: userStrings,
                stateFlags: ["enabled": storage.enabledButtons.contains(handle),
                    "drawGateKnown": storage.buttonDrawGates[handle] != nil,
                    "legacyTailUnknown": storage.buttonLegacyTailUnknown.contains(handle)],
                stateCounts: ["imageSlots": imageSlots.count, "soundSlots": soundSlots.count,
                    "userIntegers": (storage.buttonUserIntegers[handle] ?? [:]).count,
                    "userStrings": (storage.buttonUserStrings[handle] ?? [:]).count]))
        }
        let truncated = items.count > maximumObjects
        let itemByHandle = Dictionary(uniqueKeysWithValues: items.map { ($0.handle, $0) })
        let maximumPresentationLayers = 64
        func layerKind(_ handle: UInt64) -> String {
            if storage.images[handle] != nil { return "image" }
            if storage.buttons.contains(handle) { return storage.visualObjectTypes[handle] ?? "button" }
            if storage.messages[handle] != nil { return "message" }
            return "unknown"
        }
        func layerResourceName(_ handle: UInt64, kind: String) -> String? {
            switch kind {
            case "image": return storage.images[handle]?.resourceName
            case "message": return storage.messages[handle]?.backgroundName
            case "btn", "sbtn", "button": return storage.buttonResourceNames[handle]
            default: return nil
            }
        }
        func textureName(_ handle: UInt64, kind: String, slot: Int32) -> String? {
            switch kind {
            case "image": return storage.images[handle]?.boundImageNames[slot]
            case "message": return storage.messages[handle]?.backgroundBoundImageNames[slot]
            case "btn", "sbtn", "button": return storage.buttonImageNames[handle]?[slot]
            default: return nil
            }
        }
        let presentationLayerSnapshots: [ResearchSceneLayerSnapshot]? = presentationLayers.map { layers in
            layers.prefix(maximumPresentationLayers).enumerated().map { order, layer in
                let kind = layerKind(layer.id)
                let textures = layer.boundTextureLocations.keys.sorted().compactMap { slot -> ResearchSceneLayerTextureSnapshot? in
                    guard let location = layer.boundTextureLocations[slot] else { return nil }
                    return .init(slot: slot, nameSHA256: nameHash(textureName(layer.id, kind: kind, slot: slot)),
                                 sourceSHA256: location.sourceSHA256, rangeSHA256: location.rangeSHA256)
                }
                return .init(presentationOrder: order, kind: kind, handle: layer.id,
                    ownerKeySHA256s: itemByHandle[layer.id]?.owners.map(\.keySHA256) ?? [],
                    resourceNameSHA256: nameHash(layerResourceName(layer.id, kind: kind)),
                    resourceSourceSHA256: layer.resource.sourceSHA256,
                    resourceRangeSHA256: layer.resource.rangeSHA256,
                    x: layer.x, y: layer.y, priority: layer.priority, opacity: layer.opacity,
                    scaleXPercent: layer.scaleXPercent, scaleYPercent: layer.scaleYPercent,
                    selectedMember: layer.selectedMember, motionElapsedTicks: layer.motionElapsedTicks,
                    motionIsAdvancing: layer.motionIsAdvancing, drawChannel: layer.drawChannel,
                    imageColorMultiply: layer.imageColor?.multiply,
                    imageColorAdd: layer.imageColor?.add,
                    imageColorDuration: layer.imageColor?.duration,
                    imageBlendMode: layer.imageBlendMode,
                    hasExplicitAlignment: layer.hasExplicitAlignment,
                    alignmentXPercent: layer.alignmentXPercent, alignmentYPercent: layer.alignmentYPercent,
                    unappliedTransform: layer.unappliedTransform,
                    unappliedTransformReasons: layer.unappliedTransformReasons,
                    isTheoraResource: layer.isTheoraResource,
                    boundTextures: textures)
            }
        }
        let maximumRoutineFrames = 64
        let maximumLocalBindingKeysPerFrame = 128
        let routineScopeSnapshots = storage.frames.enumerated().prefix(maximumRoutineFrames).map { frameIndex, frame in
            let scopeHandles = Array(frame.tableScope.prefix(16))
            let scopeNames: [String?] = scopeHandles.map { handle in
                if handle == ScriptStorage.systemHandle { return "0_sys,0" }
                return storage.legacyObjectInstanceNamesByHandle[handle]
            }
            let scopeNameHashes = scopeNames.map { $0.map { Data($0.utf8).sha256Hex } } +
                Array(repeating: nil, count: max(0, 16 - scopeNames.count))
            let scopeTypes = scopeHandles.map { storage.visualObjectTypes[$0] } +
                Array(repeating: nil, count: max(0, 16 - scopeHandles.count))
            var localValueTypeCounts: [String: Int] = [:]
            var localObjectTypeCounts: [String: Int] = [:]
            for binding in frame.locals.values {
                for value in binding.elements {
                    localValueTypeCounts[value.typeName, default: 0] += 1
                    if case .object(let handle) = value {
                        localObjectTypeCounts[storage.visualObjectTypes[handle] ?? "untyped", default: 0] += 1
                    }
                }
            }
            let localKeyHashes = frame.locals.keys.map(\.sha256Hex).sorted()
            return ResearchRoutineScopeSnapshot(
                frameIndex: frameIndex,
                entryLabelSHA256: frame.entryLabel.map { Data($0.utf8).sha256Hex },
                scopeSlotCount: frame.tableScope.count,
                scopeOverflowCount: max(0, frame.tableScope.count - 16),
                scopeNameSHA256s: scopeNameHashes,
                scopeObjectTypes: scopeTypes,
                unresolvedScopeNameCount: scopeNames.filter { $0 == nil }.count,
                localBindingCount: frame.locals.count,
                localBindingKeySHA256s: Array(localKeyHashes.prefix(maximumLocalBindingKeysPerFrame)),
                localBindingKeysTruncated: localKeyHashes.count > maximumLocalBindingKeysPerFrame,
                localValueTypeCounts: localValueTypeCounts,
                localObjectTypeCounts: localObjectTypeCounts,
                objectAliasCount: frame.objectAliases.count,
                objectParameterCount: frame.objectParameterNames.count)
        }
        return .init(status: .inferred,
            scope: "Process-local ScriptStorage image/message/button identities; owner and resource names are hashed. Scope transition totals and the scsr/csr hash counters cover the full observed run; the retained transition array is bounded. Native scene-holder mapping not_tested",
            objectCount: items.count, truncated: truncated, items: Array(items.prefix(maximumObjects)),
            presentationLayerStatus: presentationLayers == nil ? nil : .inferred,
            presentationLayerScope: presentationLayers == nil ? nil : "Swift staticImageLayers order is by (priority,handle); this is a presentation candidate, not native TImageLib slot identity",
            presentationLayerCount: presentationLayers?.count,
            presentationLayersTruncated: presentationLayers.map { $0.count > maximumPresentationLayers },
            presentationLayers: presentationLayerSnapshots,
            routineScopes: routineScopeSnapshots,
            routineScopesTruncated: storage.frames.count > maximumRoutineFrames,
            scopeTransitionTotalCount: scopeTransitionTotalCount,
            scopeTransitions: scopeTransitions,
            scopeTransitionsTruncated: scopeTransitionsTruncated,
            nativeSceneScopeTagCounts: nativeSceneScopeTagCounts,
            cameraGeneratorFilterRequestCount: storage.cameraGeneratorFilterRequests.count,
            cameraGeneratorFilterRequestSHA256s: storage.cameraGeneratorFilterRequests.map {
                Data($0.utf8).sha256Hex
            },
            cameraGeneratorFilterClockSamples: storage.cameraGeneratorFilterStates.map {
                $0?.currentTime
            },
            cameraGeneratorFilterActiveSamples: storage.cameraGeneratorFilterStates.map {
                $0?.active
            })
    }
}
