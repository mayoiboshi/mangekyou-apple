import Foundation

public struct ScriptTrace: Encodable, Sendable {
    public let sequence: Int
    public let location: ScriptLocation
    public let recordType: ScriptRecordKind
    public let command: String?
    public let commandSHA256: String?
    public let status: EvidenceStatus
    public let action: String
    public let reason: String?
    public let target: ScriptLocation?
    public let callDepth: Int
    public let skipped: ScriptSkippedSpan?
    public let skippedSpans: [ScriptSkippedSpan]?
    public let resultType: String?
    public let resource: ScriptLocation?
    public let resourceRequestPath: String?
}

package struct StreamChannelTransition: Encodable, Sendable {
    package let step: Int
    package let location: ScriptLocation
    package let action: String
    package let before: [Int32]
    package let after: [Int32]
    package let swappedHandles: [UInt64]?
}

public struct ScriptSkippedSpan: Encodable, Sendable {
    public let status: EvidenceStatus = .notTested
    public let reason = "Not executed under the experimental branch model"
    public let location: ScriptLocation
    public let recordCount: Int
    public let recordTypes: [String: Int]
}

public struct ScriptSourceVisit: Encodable, Sendable {
    public let firstStep: Int
    public let firstLocation: ScriptLocation
    public var lastStep: Int
    public var lastLocation: ScriptLocation
    public var entries: Int
    public let status: EvidenceStatus = .inferred
}

/// A loaded script or include identity for bounded research diagnostics.
public struct ScriptSourceSnapshot: Encodable, Sendable, Hashable {
    public let sourceFile: String
    public let sourceSHA256: String
}

public struct ScriptSourceCoverageEntry: Encodable, Sendable {
    public let location: ScriptLocation
    public let recordType: ScriptRecordKind
    public let command: String?
    public let firstStep: Int
    public var lastStep: Int
    public var executions: Int
    public let status: EvidenceStatus = .inferred
}

/// Bounded metadata for an executed command in the selected coverage source.
/// Operand contents are deliberately omitted.
public struct ScriptSourceCoverageFieldProbe: Encodable, Sendable {
    public let rawByteLength: Int
    public let valueUTF8ByteLength: Int
    public let isQuoted: Bool
    public let hasKey: Bool
}

public struct ScriptSourceCoverageFrameProbe: Encodable, Sendable {
    public let depth: Int
    public let returnSourceFile: String?
    public let returnSourceSHA256: String?
    public let returnIndex: Int?
    public let entryLabelPresent: Bool
    public let entryLabelUTF8ByteLength: Int?
    public let entryLabelSHA256: String?
    public let parameterCount: Int?
    public let stringParameterUTF8ByteLengths: [Int]
    public let tableScopeCount: Int
    public let tableScopeKinds: [String]
}

public struct ScriptSourceCoverageCommandHitProbe: Encodable, Sendable {
    public let step: Int
    public let location: ScriptLocation
    public let command: String
    public let action: String
    public let rawPrefixHex: String?
    public let fieldCount: Int
    public let fields: [ScriptSourceCoverageFieldProbe]
    public let fieldsTruncated: Bool
    public let callDepth: Int
    public let activeProgramSourceFile: String
    public let activeProgramSourceSHA256: String
    public let expansionFrames: [ScriptSourceCoverageFrameProbe]
    public let expansionFramesTruncated: Bool
}

public struct ScriptSourceCoverageMutationCount: Encodable, Sendable {
    public let sourceFile: String
    public let sourceSHA256: String
    public let command: String
    public let action: String
    public let scopeKinds: [String]
    public let executions: Int
}

/// Bounded command-token telemetry independent of the 4096-location coverage table.
public struct ScriptSourceCoverageFocusedCommandScopeCount: Encodable, Sendable {
    public let scopeKinds: [String]
    public let attempts: Int
    public let inferred: Int
    public let unsupported: Int
}

public struct ScriptSourceCoverageFocusedCommandSource: Encodable, Sendable {
    public let sourceFile: String
    public let sourceSHA256: String
    public let attempts: Int
    public let inferred: Int
    public let unsupported: Int
    public let firstStep: Int
    public let lastStep: Int
    public let firstLocation: ScriptLocation
    public let lastLocation: ScriptLocation
    public let firstStatus: String
    public let lastStatus: String
    public let firstAction: String
    public let lastAction: String
    public let scopeCounts: [ScriptSourceCoverageFocusedCommandScopeCount]
    public let scopeCountsTruncated: Bool
}

public struct ScriptSourceCoverageFocusedCommand: Encodable, Sendable {
    public let command: String
    public let attempts: Int
    public let inferred: Int
    public let unsupported: Int
    public let firstStep: Int?
    public let lastStep: Int?
    public let firstLocation: ScriptLocation?
    public let lastLocation: ScriptLocation?
    public let firstStatus: String?
    public let lastStatus: String?
    public let firstAction: String?
    public let lastAction: String?
    public let sources: [ScriptSourceCoverageFocusedCommandSource]
    public let sourcesTruncated: Bool
}

public struct ScriptSourceCoveragePrimarySnapshot: Encodable, Sendable {
    public let step: Int
    public let phase: ScriptMachinePhase
    public let commandAttemptCounts: [String: Int]
    public let commandLastSteps: [String: Int]
}

public struct ScriptSourceCoverage: Encodable, Sendable {
    public let sourceFile: String
    public let entries: [ScriptSourceCoverageEntry]
    public let truncated: Bool
    public let commandHitProbes: [ScriptSourceCoverageCommandHitProbe]
    public let commandHitProbesTruncated: Bool
    public let executedMutationTokenCounts: [String: Int]
    public let executedMutationTokenCountsBySource: [String: [String: Int]]
    public let executedMutationTokenCountsBySourceTruncated: Bool
    public let mutationActionScopeCounts: [ScriptSourceCoverageMutationCount]
    public let mutationActionScopeCountsTruncated: Bool
    public let focusedCommandAttempts: [ScriptSourceCoverageFocusedCommand]
    public let primarySnapshotAtSaveStart: ScriptSourceCoveragePrimarySnapshot?
}

/// Research-only comparison of local frame anchors with imported label-log keys.
package struct LabelHistoryProbe: Encodable, Sendable {
    package struct Frame: Encodable, Sendable {
        let depth: Int
        let programSource: ScriptLocation
        let position: ScriptLocation
        let nearestLabel: ScriptLocation?
        let eligibleLabel: Bool
        let readerEligibleLabel: Bool
        let uniqueLabel: Bool
        let logicalPathAvailable: Bool
        let keyMatchWithMarker: Bool?
        let keyMatchWithoutMarker: Bool?
        let candidateReadStatus: Int32?
        let candidateStoredLine: Int32?
        let relativeLine: Int?
    }
    let status: EvidenceStatus = .inferred
    let scope = "Local lexical frame anchors only; original reader mapping not_tested"
    let frames: [Frame]
}

package struct ResearchUnreadLabelQuery: Encodable, Sendable {
    let step: Int
    let location: ScriptLocation
    let probe: LabelHistoryProbe
}

package struct ResearchPlacementConflict: Encodable, Sendable {
    let location: ScriptLocation
    let elapsed: Int32
    let duration: Int32
    let requestedDuration: Int32
    let origin: [Int32]
    let previousTarget: [Int32]
    let requestedTarget: [Int32]
    let previousTransform: [Int32]?
    let requestedTransform: [Int32]
    let motionMode: UInt8?
    let motionStrength: Int32?
    let savedMode: UInt8?
}

public enum ScriptMachinePhase: String, Encodable, Sendable {
    case ready, waiting, waitingForEvent, waitingForFrame, waitingForMedia, waitingForSoundPosition, waitingForSoundSeek, waitingForSoundSwap, waitingForSoundFilter, waitingForSystemTask, waitingForScreenCapture, waitingForPrimarySave, finished, stopped
}

public struct ScriptMachineSummary: Encodable, Sendable {
    public let status: EvidenceStatus
    public let phase: ScriptMachinePhase
    public let profile = "experimental_static_contracts_v41"
    public let evidenceStatus: EvidenceStatus = .inferred
    public let originalEngineEquivalence: EvidenceStatus = .notTested
    public let scope = "Bounded arrays, table/list text, loops, format pairs and pinned includes; complete preprocessing, locale/media/saves not_tested"
    public let errorPolicy = "Atomic instruction commit and stop; original error rollback not_tested"
    public let scalarInitialization = "Candidate int-zero/string-empty/table/list initialization; no verified native ownership ABI"
    public let steps: Int
    public let currentLocation: ScriptLocation?
    public let stopReason: String?
    public let saveWriteIssue: String?
    public let legacyV5LivePrefixCandidateObservation: String?
    public let unboundScalarNameSHA256: String?
    public let displayConfigurationHostStatus: EvidenceStatus
    public let displayRefreshRequested: Bool
    public let callDepth: Int
    public let variableCounts: [String: Int]
    public let moduleSnapshotCount: Int
    public let moduleSnapshotBytes: Int
    public let sourceSnapshotCount: Int
    public let nativeCommandProfile: String
    public let nativeCommandCandidateCounts: [String: Int]
    public let tableObjectCount: Int
    public let tableEntryCount: Int
    public let tableSnapshots: [ScriptTableSummary]
    public let listObjectCount: Int
    public let listLineCount: Int
    public let listSnapshots: [ScriptStringListSummary]
    public let tableAuxiliaryResultFlags: EvidenceStatus = .notTested
    public let objectLifetime = "Bounded table/list handles retained until the run ends; original destruction and aliasing not_tested"
    public let inputSnapshotPolicy = "Pinned immutable snapshots within one run; identical source bytes may alias, differing variants require explicit selection"
    public let trace: [ScriptTrace]
    public let sourceVisits: [ScriptSourceVisit]?
    public let sourceVisitsTruncated: Bool?
    public let loadedSourceFiles: [ScriptSourceSnapshot]?
    public let loadedSourceFilesTruncated: Bool?
    public let sourceCoverage: ScriptSourceCoverage?
}

public struct DisplayConfigurationHostRequest: Sendable, Equatable {
    public let revision: UInt64
    public let fullScreen: Int32?
    public let interlace: Int32?
    public let refreshRequested: Bool
}

package struct LegacyV5ButtonArrayCandidateProbe: Encodable, Sendable {
    package let status: EvidenceStatus
    package let sourceObjectCount: Int
    package let encodedGlobalRecordCount: Int?
    package let encodedObjectCount: Int?
    package let dimensions: [Int32]?
    package let objectOrderMatches: Bool?
    package let payloadRoundTripCount: Int?
    package let aliasReferenceCount: Int?
    package let usedGenericObjectEncoder: Bool
    package let completeGlobalGroupStatus: EvidenceStatus = .notTested
    package let issueCode: String?
    package let writerPath = "prepareNewBindings→appendNewRecords→ObjectValidation"
    package let scope = "one live V5 btn array with a type-specific btn header; full slot/global state not_tested"
}

package struct LegacyV5GlobalObjectCategoryCount: Encodable, Sendable {
    package let category: String
    package let liveBindingCount: Int
    package let liveObjectCount: Int
    package let preparedRecordCount: Int
    package let encodedRecordCount: Int
    package let unsupportedBindingCount: Int
    package let unsupportedReasons: [String: Int]
}

package struct LegacyV5VolumeBindingObservation: Encodable, Sendable {
    package let category: String
    package let bindingKeySHA256: String
    package let objectCount: Int
    package let volumeSource: String
    package let sceneVolumeStateCounts: [String: Int]
    package let volumeTypeStateCounts: [String: Int]
    package let constructorDefaultVolumeCandidateAppliedCount: Int
    package let writerDisposition: String
}

package struct LegacyV5CombinedGlobalGroupCandidateProbe: Encodable, Sendable {
    package let status: EvidenceStatus
    package let liveGlobalBindingCount: Int
    package let liveRoutineResultBindingCount: Int
    package let scalarSourceCandidateBindingCount: Int
    package let scalarRoutineResultBindingCount: Int
    package let scalarObjectKeyIntersectionCount: Int
    package let objectCandidateRecordCount: Int
    package let expectedCalValKeyCount: Int
    package let unexpectedCalValKeyCount: Int
    package let combinedReaderRecordCount: Int?
    package let parsedKeySetMatchesCalValScope: Bool?
    package let duplicateKeyCount: Int?
    package let unaccountedCalValKeyCount: Int
    package let scalarValueRoundTripCount: Int?
    package let objectRecordBytePreservationCount: Int?
    package let aliasRecordCount: Int?
    package let aliasReferenceRoundTripCount: Int?
    package let readerConsumedCompleteGroup: Bool?
    package let recordOrderCandidate: String
    package let scalarHeaderCandidate: String
    package let scalarHeaderOpaqueBytesNotMapped = 12
    package let nativeEngineEquivalence = "not_tested"
    package let issueCode: String?
    package let scope = "in-memory combined V5 CalVal candidate; zeroed scalar header placeholder is parser-tested only and never publishable"
}

package struct LegacyV5GlobalObjectCategoriesProbe: Encodable, Sendable {
    package let status: EvidenceStatus
    package let categories: [LegacyV5GlobalObjectCategoryCount]
    package let volumeBindings: [LegacyV5VolumeBindingObservation]
    package let constructorDefaultVolumeCandidate: Int32?
    package let combinedGlobalGroup: LegacyV5CombinedGlobalGroupCandidateProbe
    package let nonButtonCandidateCategory: String?
    package let nonButtonCandidateStatus: EvidenceStatus
    package let nonButtonCandidateObjectCount: Int?
    package let nonButtonCandidateRoundTripMatches: Bool?
    package let nonButtonCandidateIssueCode: String?
    package let preparationOrder = "sorted_live_global_binding_keys"
    package let appendOrder = "img_simg,list_table,msg,btn_sbtn,alias"
    package let genericHeaderDependency = "img_constructor_candidate;inferred_for_non_image_classes"
    package let writerPath = "prepareNewBindings→appendNewRecords→ObjectValidation"
    package let scope = "in-memory V5 partial candidate only; omitted unsupported bindings prevent publication; original engine equivalence not_tested"
}

package struct ResearchButtonAvailabilitySnapshot: Encodable, Sendable {
    package let handle: UInt64
    package let objectType: String?
    package let placement: [Int32]?
    package let scriptTarget: String?
    package let userIntegers: [Int: Int32]
    package let userStringSlotCount: Int
    package let globalOwnerKeySHA256s: [String]
    package let knownCheckByte: UInt8?
    package let knownLockByte: UInt8?
    package let enabled: Bool
    package let hasResource: Bool
    package let resourceMemberCount: Int?
    package let hasExtendedContainerMetadata: Bool
    package let selectedMember: Int32?
    package let motionStartTickPresent: Bool
    package let layerFlagByteCount: Int?
    package let hasLayerClockSnapshot: Bool
    package let imageSlotCount: Int
    package let soundSlotCount: Int
    package let buttonVolumeTypeValue: Int32?
    package let legacyTailByteCount: Int?
    package let legacyTailAllZero: Bool
    package let legacyClickCountdown: UInt8?
    package let legacyTailUnknown: Bool
    package let legacyWriterStateIssueCodes: [String]
    package let actionSelectionUnknown: Bool
    package let buttonTextObjectPresent: Bool
    package let buttonTextObjectEnabled: Bool?
    package let buttonTextCandidateStatus: EvidenceStatus
    package let displayedTextUTF16Units: Int?
    package let pendingTextUTF16Units: Int?
    package let committedTextOperationCount: Int?
    package let pendingTextOperationCount: Int?
    package let visualObjectWriterCursorUTF16Candidate: Int?
    package let enabledButtonPendingTextCandidate: Bool?
    package let legacyV5TextSubsegmentRoundTripStatus: EvidenceStatus
    package let legacyV5TextSubsegmentFieldsMatch: Bool?
    package let legacyV5TextCommittedUTF16Units: Int?
    package let legacyV5TextPendingUTF16Units: Int?
    package let legacyV5TextCommittedOperationCount: Int?
    package let legacyV5TextPendingOperationCount: Int?
    package let legacyV5TextBlockHasCursorFieldCandidate: Bool?
    package let legacyV5TextReaderInitialCursorCandidate: Int?
    package let legacyV5TextCarriesButtonEnabledCandidate: Bool?
    package let legacyV5ButtonPayloadSubsegments: LegacyV5ButtonPayloadSubsegmentProbe?
    package let legacyV5ButtonArrayCandidate: LegacyV5ButtonArrayCandidateProbe?
    package let legacyV5GlobalObjectCategories: LegacyV5GlobalObjectCategoriesProbe?
    package let status: EvidenceStatus = .inferred
    package let scope = "candidate interpreter button state; original engine equivalence not_tested"
}
