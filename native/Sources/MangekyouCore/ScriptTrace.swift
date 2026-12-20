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
    public let resultType: String?
    public let resource: ScriptLocation?
}

/// Bounded, path-redacted FileLog research evidence for explicitly targeted keys.
package struct ImageFileLogDiagnosticEvent: Encodable, Sendable {
    package let kind: String
    package let step: Int
    package let sourceLocation: ScriptLocation
    package let callerLocations: [ScriptLocation]
    package let callDepth: Int
    package let objectHandle: UInt64?
    package let bindingGeneration: Int?
    package let filterOverrideIndicesAtLoad: [Int32]
    package let filterDescriptorSHA256sAtLoad: [String]
    package let boundTextureSlotsAtLoad: [Int32]
    package let instruction: String
    package let keySHA256: String
    package let resourceSHA256: String?
    package let outcome: String
    package let valueBefore: Int32?
    package let valueAfter: Int32?
    package let valueDelta: Int64?
    package let resourceDecoded: Bool?
    package var postDecodeBindingAction: String?
    package let drawEvidence: EvidenceStatus
    package let displayEvidence: String

    package init(kind: String, step: Int, sourceLocation: ScriptLocation, callerLocations: [ScriptLocation], callDepth: Int,
                 instruction: String, objectHandle: UInt64? = nil, bindingGeneration: Int? = nil,
                 filterOverrideIndicesAtLoad: [Int32] = [], filterDescriptorSHA256sAtLoad: [String] = [],
                 boundTextureSlotsAtLoad: [Int32] = [],
                 keySHA256: String, resourceSHA256: String?, outcome: String,
                 valueBefore: Int32?, valueAfter: Int32?, valueDelta: Int64?, resourceDecoded: Bool?,
                 postDecodeBindingAction: String? = nil, drawEvidence: EvidenceStatus = .notTested,
                 displayEvidence: String) {
        self.kind = kind
        self.step = step
        self.sourceLocation = sourceLocation
        self.callerLocations = callerLocations
        self.callDepth = callDepth
        self.objectHandle = objectHandle
        self.bindingGeneration = bindingGeneration
        self.filterOverrideIndicesAtLoad = filterOverrideIndicesAtLoad
        self.filterDescriptorSHA256sAtLoad = filterDescriptorSHA256sAtLoad
        self.boundTextureSlotsAtLoad = boundTextureSlotsAtLoad
        self.instruction = instruction
        self.keySHA256 = keySHA256
        self.resourceSHA256 = resourceSHA256
        self.outcome = outcome
        self.valueBefore = valueBefore
        self.valueAfter = valueAfter
        self.valueDelta = valueDelta
        self.resourceDecoded = resourceDecoded
        self.postDecodeBindingAction = postDecodeBindingAction
        self.drawEvidence = drawEvidence
        self.displayEvidence = displayEvidence
    }
}

package struct ImageFileLogFilterTransition: Encodable, Sendable {
    package let step: Int
    package let sourceLocation: ScriptLocation
    package let callerLocations: [ScriptLocation]
    package let callDepth: Int
    package let objectHandle: UInt64
    package let bindingGeneration: Int
    package let resourceSHA256: String?
    package let resourceSourceSHA256: String?
    package let index: Int32
    package let operation: String
    package let previousDescriptorSHA256: String?
    package let descriptorSHA256: String?
    package let activeOverrideIndices: [Int32]
    package let matchingDescriptorIndices: [Int32]
    package let descriptorShape: ImageFileLogFilterDescriptorShape?
    package let clearedAllOverrides: Bool
}

package struct ImageFileLogFilterDescriptorShape: Encodable, Sendable {
    package let utf8ByteLength: Int
    package let parameterCount: Int
    package let typeIdentifierSHA256: String
    package let knownLocalBlurCandidateNameMatch: Bool
    package let nativeRegistrationNameMatchStatus: String
    package let numericArgumentShapes: [String]
    package let omittedNumericArgumentShapeCount: Int
}

package struct ImageFileLogPostClearCandidate: Encodable, Sendable {
    package let step: Int
    package let sourceLocation: ScriptLocation
    package let callerLocations: [ScriptLocation]
    package let objectHandle: UInt64
    package let bindingGeneration: Int
    package let resourceSHA256: String?
    package let resourceSourceSHA256: String?
}

package struct ImageFileLogDiagnosticBindingSnapshot: Encodable, Sendable {
    package let objectHandle: UInt64
    package let bindingGeneration: Int
    package let bindingKind: String
    package let resourceSHA256: String?
    package let drawable: Bool
    package let hasPlacement: Bool
}

func boundedScriptCallSiteStack(_ frames: [ScriptFrame], limit: Int = 8) -> [ScriptLocation] {
    guard limit > 0 else { return [] }
    var locations: [ScriptLocation] = []
    for frame in frames.dropFirst().reversed() {
        guard let caller = frame.returnProgram, let index = frame.returnIndex,
              index > 0, index <= caller.document.records.count else { continue }
        locations.append(caller.document.records[index - 1].location)
        if locations.count >= limit { break }
    }
    return locations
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
    public let firstStep: Int
    public var lastStep: Int
    public var executions: Int
    public let status: EvidenceStatus = .inferred
}

public struct ScriptSourceCoverage: Encodable, Sendable {
    public let sourceFile: String
    public let entries: [ScriptSourceCoverageEntry]
    public let truncated: Bool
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
    case ready, waiting, waitingForEvent, waitingForFrame, waitingForMedia, waitingForSoundPosition, waitingForSoundSeek, waitingForSoundSwap, waitingForSoundFilter, waitingForSystemTask, waitingForScreenCapture, waitingForPrimarySave, waitingForTextInput, finished, stopped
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
    public let unboundScalarNameSHA256: String?
    public let displayConfigurationHostStatus: EvidenceStatus
    public let displayRefreshRequested: Bool
    public let callDepth: Int
    public let variableCounts: [String: Int]
    public let moduleSnapshotCount: Int
    public let moduleSnapshotBytes: Int
    public let sourceSnapshotCount: Int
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

package struct ResearchButtonAvailabilitySnapshot: Encodable, Sendable {
    package let handle: UInt64
    package let placement: [Int32]?
    package let scriptTarget: String?
    package let userIntegers: [Int: Int32]
    package let knownLockByte: UInt8?
    package let enabled: Bool
    package let actionSelectionUnknown: Bool
    package let status: EvidenceStatus = .inferred
    package let scope = "candidate interpreter button state; original engine equivalence not_tested"
}
