import Foundation

package struct ResearchSceneObjectOwnerSnapshot: Encodable, Sendable {
    package let scope: String
    package let frameIndex: Int?
    package let keySHA256: String
    package let elementIndex: Int
}

package struct ResearchSceneObjectSnapshot: Encodable, Sendable {
    package let kind: String
    package let handle: UInt64
    package let objectType: String?
    package let owners: [ResearchSceneObjectOwnerSnapshot]
    package let ownersTruncated: Bool
    package let resourceNameSHA256: String?
    package let resourceSourceSHA256: String?
    package let resourceRangeSHA256: String?
    package let imageSlots: [Int32]
    package let imageNameSHA256s: [String]
    package let soundSlots: [Int32]
    package let soundNameSHA256s: [String]
    package let userStringSHA256s: [String]
    package let stateFlags: [String: Bool]
    package let stateCounts: [String: Int]
}

package struct ResearchSceneLayerTextureSnapshot: Encodable, Sendable {
    package let slot: Int32
    package let nameSHA256: String?
    package let sourceSHA256: String
    package let rangeSHA256: String
}

package struct ResearchSceneLayerSnapshot: Encodable, Sendable {
    package let presentationOrder: Int
    package let kind: String
    package let handle: UInt64
    package let ownerKeySHA256s: [String]
    package let resourceNameSHA256: String?
    package let resourceSourceSHA256: String
    package let resourceRangeSHA256: String
    package let x: Int32
    package let y: Int32
    package let priority: Int32
    package let opacity: UInt8
    package let scaleXPercent: Int32
    package let scaleYPercent: Int32
    package let selectedMember: Int32?
    package let motionElapsedTicks: Int32?
    package let motionIsAdvancing: Bool
    package let drawChannel: Int32?
    package let imageColorMultiply: Int32?
    package let imageColorAdd: Int32?
    package let imageColorDuration: Int32?
    package let imageBlendMode: Int32?
    package let hasExplicitAlignment: Bool
    package let alignmentXPercent: Int32
    package let alignmentYPercent: Int32
    package let unappliedTransform: Bool
    package let unappliedTransformReasons: [String]
    package let isTheoraResource: Bool
    package let boundTextures: [ResearchSceneLayerTextureSnapshot]
}

package struct ResearchRoutineScopeSnapshot: Encodable, Sendable {
    package let frameIndex: Int
    package let entryLabelSHA256: String?
    package let scopeSlotCount: Int
    package let scopeOverflowCount: Int
    package let scopeNameSHA256s: [String?]
    package let scopeObjectTypes: [String?]
    package let unresolvedScopeNameCount: Int
    package let localBindingCount: Int
    package let localBindingKeySHA256s: [String]
    package let localBindingKeysTruncated: Bool
    package let localValueTypeCounts: [String: Int]
    package let localObjectTypeCounts: [String: Int]
    package let objectAliasCount: Int
    package let objectParameterCount: Int
}

package struct ResearchSceneScopeTransitionSnapshot: Encodable, Sendable {
    package let step: Int
    package let location: ScriptLocation
    package let action: String
    package let frameIndex: Int
    package let entryLabelSHA256: String?
    package let scopeSlotCount: Int
    package let scopeOverflowCount: Int
    package let scopeNameSHA256s: [String?]
    package let scopeObjectTypes: [String?]
    package let scopeIdentityCandidateSHA256s: [String?]
    package let scopeIdentityCandidateStatuses: [EvidenceStatus?]
    package let selectorBaseSHA256s: [String?]
    package let selectorOwnerBindingScopes: [String?]
    package let selectorOwnerBindingElementIndices: [[Int]]
    package let unresolvedScopeNameCount: Int
    package let localBindingCount: Int
    package let localObjectTypeCounts: [String: Int]
    package let objectAliasCount: Int
    package let objectParameterCount: Int
}

package struct ResearchSceneObjectInventory: Encodable, Sendable {
    package let status: EvidenceStatus
    package let scope: String
    package let objectCount: Int
    package let truncated: Bool
    package let items: [ResearchSceneObjectSnapshot]
    package let presentationLayerStatus: EvidenceStatus?
    package let presentationLayerScope: String?
    package let presentationLayerCount: Int?
    package let presentationLayersTruncated: Bool?
    package let presentationLayers: [ResearchSceneLayerSnapshot]?
    package let routineScopes: [ResearchRoutineScopeSnapshot]
    package let routineScopesTruncated: Bool
    package let scopeTransitionTotalCount: Int
    package let scopeTransitions: [ResearchSceneScopeTransitionSnapshot]
    package let scopeTransitionsTruncated: Bool
    package let nativeSceneScopeTagCounts: [String: [String: Int]]
    package let cameraGeneratorFilterRequestCount: Int
    package let cameraGeneratorFilterRequestSHA256s: [String]
    package let cameraGeneratorFilterClockSamples: [UInt32?]
    package let cameraGeneratorFilterActiveSamples: [Bool?]
}

func title03ButtonWriterStateIssueCodes(storage: ScriptStorage, handle: UInt64) -> [String] {
    var issues = Set<String>()
    if (storage.buttonResources[handle] == nil) != (storage.buttonResourceNames[handle] == nil) {
        issues.insert("resource_identity")
    }
    if storage.buttonLegacyClickCountdowns[handle] == nil {
        issues.insert("click_countdown_tail_unmapped")
    }
    if storage.buttonLocks[handle].map({ $0 != 0 }) == true || storage.unknownSavedButtonLocks.contains(handle) ||
       storage.buttonCheckVisual[handle].map({ $0 != 0 }) == true || storage.unknownSavedButtonChecks.contains(handle) {
        issues.insert("button_flags")
    }
    if storage.buttonActionSelectionUnknown.contains(handle) { issues.insert("motion_state") }
    if storage.buttonMI.contains(handle) || storage.placementTransitions[handle] != nil ||
       storage.savedObjectBaseWords[handle].map({ $0 != 0 }) == true || storage.visualAnchorNames[handle] != nil {
        issues.insert("placement_or_base_state")
    }
    if storage.buttonExtendedScalarValues[handle]?.isEmpty == false || storage.savedButtonTextOpaque[handle] != nil ||
       storage.dirtySavedButtonText.contains(handle) || storage.unknownSavedButtonText.contains(handle) {
        issues.insert("text_layout_state")
    }
    if let text = storage.buttonText[handle],
       text.background != nil || text.backgroundName != nil || text.backgroundResourceLoadLocation != nil ||
        !text.backgroundBoundImages.isEmpty || !text.backgroundBoundImageNames.isEmpty ||
        text.backgroundMemberCount != 0 || text.backgroundSelectedMember != nil ||
        text.backgroundHasExtendedContainerMetadata || !text.generatorFilterRequests.isEmpty || text.transform != nil ||
        text.placement != nil || text.alignment != nil || text.enabled || text.volumeType != nil ||
        text.drawChannel != nil {
        issues.insert("text_content_or_scene")
    }
    return issues.sorted()
}
