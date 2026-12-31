import Foundation

extension ScriptMachine {
    package struct SaveResumeBoundary: Encodable, Sendable {
        var location: ScriptLocation? = nil
        var controlDepth: Int? = nil
        var instructionIndex: Int? = nil
        var isolatedCalculation: ScriptTrace? = nil
        var isolatedContinuation: SavedCalculationContinuation? = nil
        package var replaySceneDraw: SavedDisplayDraw? {
            guard let replay = isolatedContinuation else { return nil }
            let frames = [replay.sceneDraw, replay.textDraw, replay.eventFrame, replay.advancedEventFrame].compactMap { $0 }
            return frames.first { $0.status == .unsupported } ?? frames.last
        }
        var isolatedCallFrameStatus: EvidenceStatus? = nil
        var isolatedReturnScalarFrameCount: Int? = nil
        package var isolatedCallFrameIssue: String? = nil
        var isolatedActiveLoopStatus: EvidenceStatus? = nil
        var isolatedActiveLoopIssue: String? = nil
        var isolatedActiveControlStatus: EvidenceStatus? = nil
        var isolatedActiveControlIssue: String? = nil
        var cursorIssue: String? = nil
        let routineCount: Int
        let resultSnapshotCount: Int
        let controlBlockCount: Int
        var controlBlockCountIssue: String? = nil
        package struct LegacySlotResume: Encodable, Sendable {
            package let slotVersion: Int32
            package let decodedStateLength: Int
            package let decodedStateSHA256: String
            package let decodedEndOffset: Int
            package let savedScriptPath: String
            package let savedLabel: String
            package let rootRoutineState: UInt8?
            package let remainingWait: Int32?
            package let location: ScriptLocation?
            package let instructionIndex: Int?
            package var status: EvidenceStatus
            package var issue: String?
            package var savedPathReferenceCount: Int? = nil
            package var savedPathFlag: UInt8? = nil
            package var readerOpaqueFieldsZero: Bool? = nil
            package var staticControlDepth: Int? = nil
            package var stagedListCount: Int? = nil
            package var stagedTableCount: Int? = nil
            package var stagedAliasBindingCount: Int? = nil
            package var stagedScopeCount: Int? = nil
            package var stagedResultObjectCount: Int? = nil
            package var legacyDirectAudioStatus: EvidenceStatus? = nil
            package var stagedDirectAudioChannelCount: Int? = nil
            package var skippedDefaultDirectAudioChannelCount: Int? = nil
            package var unsupportedDirectAudioChannelCount: Int? = nil
            package var scheduledDirectAudioPlaybackCount: Int? = nil
            package var legacyDirectAudioIssueCodes: [String]? = nil
            package var isolatedTimedWaitStatus: EvidenceStatus? = nil
            package var timedWaitRemainingAtRestore: Int32? = nil
            package var timedWaitElapsedWhileWaiting: Int32? = nil
            package var timedWaitRemainingAfterAdvance: Int32? = nil
            package var timedWaitSuccessor: ScriptLocation? = nil
            package var timedWaitPhaseAfterExpiry: ScriptMachinePhase? = nil
            package var isolatedTimedWaitIssue: String? = nil
            package var isolatedCalculationStatus: EvidenceStatus? = nil
            package var isolatedCalculationBefore: Int32? = nil
            package var isolatedCalculationAfter: Int32? = nil
            package var isolatedCalculationCommand: ScriptLocation? = nil
            package var isolatedCalculationIssue: String? = nil
            package struct IsolatedContinuation: Encodable, Sendable {
                package let status: EvidenceStatus
                package let executedStepCount: Int
                package let omittedStepCount: Int?
                package let nextLocation: ScriptLocation?
                package let stopReason: String
                package let waitRemaining: Int32?
                package let simulatedSavedWaitTicks: Int32?
            }
            package var isolatedContinuation: IsolatedContinuation? = nil
            package var isolatedContinuationStatus: EvidenceStatus? = nil
            package var isolatedContinuationIssue: String? = nil
        }
        package var legacySlotResume: LegacySlotResume? = nil
        var controlAlignment: ControlAlignment? = nil
        struct RoutineReturnCandidate: Encodable, Sendable {
            let routineOffset: Int
            let blockOffset: Int?
            let location: ScriptLocation?
            let instructionIndex: Int?
            let status: EvidenceStatus
            let resolution: String
            let scope: String
            let issue: String?
        }
        var routineReturnCandidates: [RoutineReturnCandidate]? = nil
        var loopReturnCandidates: [LoopReturnCandidate]? = nil
        var loopReturnCandidateOmittedCount: Int? = nil
        struct LoopReturnCandidate: Encodable, Sendable {
            let blockOffset: Int
            let location: ScriptLocation?
            let status: EvidenceStatus
            let issue: String?
        }
        struct ControlAlignment: Encodable, Sendable {
            let savedBlockOffsets: [Int]
            let staticBlockLocations: [ScriptLocation]
            let status: EvidenceStatus
            let issue: String?
        }
        var unresolvedResultObjectReferenceCount: Int
        var unresolvedResultButtonReferenceCount: Int? = nil
        package struct SoundResumeRequest: Encodable, Sendable {
            package let recordOffset: Int
            package let source: ScriptLocation
            package let minimumDecodedBytes: Int?
            let slotIndex: Int
            let startOffset: Int
            let looping: Bool
            let volumeInput: Int32
            let status: EvidenceStatus = .inferred
        }

        package var stagedSoundRequests: [SoundResumeRequest] {
            guard let statePrefix, let directSoundResources else { return [] }
            let sources = Dictionary(uniqueKeysWithValues: directSoundResources.compactMap { match in
                match.stagedLocation.map { (match.recordOffset, $0) }
            })
            return statePrefix.dsndReferences.enumerated().compactMap { slot, record in
                let offset = record.record.decodedOffset
                guard let source = sources[offset], let channel = record.directChannel,
                      let start = channel.requestedStartOffset, let looping = channel.loopingRequested else { return nil }
                return SoundResumeRequest(recordOffset: offset, source: source,
                                          minimumDecodedBytes: channel.minimumDecodedBufferBytes,
                                          slotIndex: slot, startOffset: start, looping: looping,
                                          volumeInput: channel.volumeInput)
            }
        }
        package var stagedStreamSeeks: [(recordOffset: Int, source: ScriptLocation, seconds: Double,
                                        milliseconds: Int32?, status: EvidenceStatus, issue: String?)] {
            (streamedSoundResources ?? []).compactMap { match in
                guard let source = match.stagedLocation, let seconds = match.requestedSeekSeconds,
                      let status = match.seekStatus else { return nil }
                return (match.recordOffset, source, seconds, match.requestedSeekMilliseconds, status, match.seekIssue)
            }
        }

        struct SavedSoundWait: Encodable, Sendable {
            let routineOffset: Int
            let channel: Int32
            let rawTarget: Int32
            let streamRecordOffset: Int?
            let status: EvidenceStatus
        }
        var savedSoundWaits: [SavedSoundWait]? = nil
        struct SavedTimedWait: Encodable, Sendable {
            let routineOffset: Int
            let remaining: Int32
            let skipTime: Int32
            let status: EvidenceStatus
        }
        var savedTimedWaits: [SavedTimedWait]? = nil
        struct EmbeddedImageCheck: Encodable, Sendable {
            let decodedOffset: Int
            let status: EvidenceStatus
            var width: Int? = nil
            var height: Int? = nil
            var issue: String? = nil
            var argbHeader: SaveStatePrefix.ARGBHeader? = nil
        }
        var imageLibraries: [SaveStatePrefix.ImageLibrarySummary]? = nil
        var savedDisplay: SaveStatePrefix.DisplaySummary? = nil
        struct DisplayResourceCheck: Encodable, Sendable {
            let status: EvidenceStatus
            var sourceSHA256: String? = nil
            var width: Int? = nil
            var height: Int? = nil
            var issue: String? = nil
        }
        var displayResourceCheck: DisplayResourceCheck? = nil
        struct NestedDisplayResourceCheck: Encodable, Sendable {
            let status: EvidenceStatus
            var sourceSHA256: String? = nil
            var sourceName: String? = nil
            var sourceNameSHA256: String? = nil
            var signature: String? = nil
            var resolution: String? = nil
            var issue: String? = nil
        }
        var nestedDisplayResourceCheck: NestedDisplayResourceCheck? = nil
        struct SavedButtonImageCheck: Encodable, Sendable {
            let objectDecodedOffset: Int
            let resource: NestedDisplayResourceCheck
        }
        var savedButtonImageChecks: [SavedButtonImageCheck]? = nil
        var savedImageResourceChecks: [SavedButtonImageCheck]? = nil
        var savedMessageResourceChecks: [SavedButtonImageCheck]? = nil
        struct SavedMessageTextCheck: Encodable, Sendable {
            let objectDecodedOffset: Int
            let status: EvidenceStatus
            let displayedUTF16Units: Int?
            let pendingUTF16Units: Int?
            let displayedOperationCount: Int?
            let pendingOperationCount: Int?
            let issue: String?
        }
        var savedMessageTextChecks: [SavedMessageTextCheck]? = nil
        struct SavedMessagePreview: Encodable, Sendable {
            let status: EvidenceStatus
            let scope = "partial isolated preview; not a restored execution candidate"
            let arrayCount: Int?
            let visibleTextLayerCount: Int?
            let draw: SavedDisplayDraw?
            let issue: String?
        }
        var savedMessagePreview: SavedMessagePreview? = nil
        struct SavedTextureBindingCheck: Encodable, Sendable {
            let objectOffset: Int
            let slot: Int
            let status: EvidenceStatus
            let issue: String?
        }
        var savedTextureBindings: [SavedTextureBindingCheck]? = nil
        var savedButtonSoundBindings: [SavedTextureBindingCheck]? = nil
        var savedImageStaticPlacements: [Int: SIMD3<Int32>]? = nil
        struct SavedImageVisibility: Encodable, Sendable {
            let objectDecodedOffset: Int
            let drawGateDecodedOffset: Int
            let enableFlagDecodedOffset: Int
            let drawGate: UInt8
            let enableFlag: UInt8
        }
        var savedImageVisibility: [SavedImageVisibility]? = nil
        var savedImageFixedRecords: [SaveReaderCursor.Reference]? = nil
        var embeddedImageChecks: [EmbeddedImageCheck]? = nil
        var displaySurfaceChecks: [EmbeddedImageCheck]? = nil
        var statePrefix: SaveStatePrefix?
        var directSoundResources: [SaveStatePrefix.SoundResourceMatch]?
        var streamedSoundResources: [SaveStatePrefix.SoundResourceMatch]?
        var variableArrays: SaveVariableArrays.Summary?
        var indexedScalarGroups: [IndexedScalarGroup]? = nil
        struct IndexedScalarGroup: Encodable, Sendable {
            let slot: Int
            let decodedOffset: Int
            let scalarCount: Int?
            let status: EvidenceStatus
            let issue: String?
        }
        var stagedRootResultScalarSnapshot: EvidenceStatus? = nil
        var rootResultScalarIssue: String? = nil
        var rootResultObjectChecks: [ScriptStorage.SavedResultObjectCheck]? = nil
        var inferredRootResultObjectMatchCount: Int? = nil
        var rootResultObjectIssue: String? = nil
        var stagedGlobalScalarCount: Int? = nil
        var globalScalarIssue: String? = nil
        var stagedGlobalListCount: Int? = nil
        var stagedGlobalTableCount: Int? = nil
        var stagedGlobalSoundAliasCount: Int? = nil
        var globalSoundAliasIssue: String? = nil
        var stagedGlobalObjectAliasCount: Int? = nil
        var globalObjectAliasIssue: String? = nil
        var unstagedGlobalObjectArrayCount: Int? = nil
        var stagedGlobalButtonIdentityArrayCount: Int? = nil
        var globalButtonIdentityIssue: String? = nil
        var stagedGlobalImageIdentityArrayCount: Int? = nil
        var stagedGlobalMessageIdentityArrayCount: Int? = nil
        var globalMessageIdentityIssue: String? = nil
        var stagedGlobalInactiveTimerArrayCount: Int? = nil
        var stagedGlobalActiveCallbackTimerArrayCount: Int? = nil
        var globalTimerIdentityIssue: String? = nil
        var globalImageIdentityIssue: String? = nil
        var isolatedStorageIssue: String? = nil
        var firstAbsentGlobalBindingOffset: Int? = nil
        var globalTextObjectIssue: String? = nil
        var engineState: SaveEngineState? = nil
        var stagedMemoryCheckpointCount: Int? = nil
        var stagedSystemNameSlotCount: Int? = nil
        var stateSeedInference: EvidenceStatus? = nil
        var slotHeaderVerification: EvidenceStatus? = nil
        var status: EvidenceStatus = .unsupported
    }
}
