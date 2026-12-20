import CoreText
import Foundation

struct SourceCoverageMutationCountKey: Hashable, Sendable {
    let sourceFile: String
    let sourceSHA256: String
    let command: String
    let action: String
    let scopeKinds: [String]
}

private struct FocusedCommandScopeCounter: Sendable {
    let scopeKinds: [String]
    var attempts = 0
    var inferred = 0
    var unsupported = 0

    mutating func record(_ status: EvidenceStatus) {
        attempts += 1
        switch status {
        case .inferred: inferred += 1
        case .unsupported: unsupported += 1
        default: break
        }
    }

    func summary() -> ScriptSourceCoverageFocusedCommandScopeCount {
        .init(scopeKinds: scopeKinds, attempts: attempts, inferred: inferred, unsupported: unsupported)
    }
}

private struct FocusedCommandSourceCounter: Sendable {
    let sourceFile: String
    let sourceSHA256: String
    var attempts = 0
    var inferred = 0
    var unsupported = 0
    var firstStep: Int?
    var lastStep: Int?
    var firstLocation: ScriptLocation?
    var lastLocation: ScriptLocation?
    var firstStatus: String?
    var lastStatus: String?
    var firstAction: String?
    var lastAction: String?
    var scopeCounts: [String: FocusedCommandScopeCounter] = [:]
    var scopeCountsTruncated = false

    mutating func record(_ item: ScriptTrace, scopeKinds: [String]) {
        attempts += 1
        switch item.status {
        case .inferred: inferred += 1
        case .unsupported: unsupported += 1
        default: break
        }
        if firstStep == nil {
            firstStep = item.sequence
            firstLocation = item.location
            firstStatus = item.status.rawValue
            firstAction = item.action
        }
        lastStep = item.sequence
        lastLocation = item.location
        lastStatus = item.status.rawValue
        lastAction = item.action

        let key = scopeKinds.joined(separator: "\u{1f}")
        if var value = scopeCounts[key] {
            value.record(item.status)
            scopeCounts[key] = value
        } else if scopeCounts.count < 16 {
            var value = FocusedCommandScopeCounter(scopeKinds: scopeKinds)
            value.record(item.status)
            scopeCounts[key] = value
        } else {
            scopeCountsTruncated = true
        }
    }

    func summary() -> ScriptSourceCoverageFocusedCommandSource? {
        guard let firstStep, let lastStep, let firstLocation, let lastLocation,
              let firstStatus, let lastStatus, let firstAction, let lastAction else { return nil }
        let scopes = scopeCounts.values.map { $0.summary() }.sorted {
            $0.scopeKinds.joined(separator: "+") < $1.scopeKinds.joined(separator: "+")
        }
        return .init(sourceFile: sourceFile, sourceSHA256: sourceSHA256,
                     attempts: attempts, inferred: inferred, unsupported: unsupported,
                     firstStep: firstStep, lastStep: lastStep,
                     firstLocation: firstLocation, lastLocation: lastLocation,
                     firstStatus: firstStatus, lastStatus: lastStatus,
                     firstAction: firstAction, lastAction: lastAction,
                     scopeCounts: scopes, scopeCountsTruncated: scopeCountsTruncated)
    }
}

private struct FocusedCommandCounter: Sendable {
    var attempts = 0
    var inferred = 0
    var unsupported = 0
    var firstStep: Int?
    var lastStep: Int?
    var firstLocation: ScriptLocation?
    var lastLocation: ScriptLocation?
    var firstStatus: String?
    var lastStatus: String?
    var firstAction: String?
    var lastAction: String?
    var sources: [String: FocusedCommandSourceCounter] = [:]
    var sourcesTruncated = false

    mutating func record(_ item: ScriptTrace, scopeKinds: [String]) {
        attempts += 1
        switch item.status {
        case .inferred: inferred += 1
        case .unsupported: unsupported += 1
        default: break
        }
        if firstStep == nil {
            firstStep = item.sequence
            firstLocation = item.location
            firstStatus = item.status.rawValue
            firstAction = item.action
        }
        lastStep = item.sequence
        lastLocation = item.location
        lastStatus = item.status.rawValue
        lastAction = item.action

        let source = item.location.sourceFile + "\u{1f}" + item.location.sourceSHA256
        if var value = sources[source] {
            value.record(item, scopeKinds: scopeKinds)
            sources[source] = value
        } else if sources.count < 512 {
            var value = FocusedCommandSourceCounter(sourceFile: item.location.sourceFile,
                                                     sourceSHA256: item.location.sourceSHA256)
            value.record(item, scopeKinds: scopeKinds)
            sources[source] = value
        } else {
            sourcesTruncated = true
        }
    }

    func summary(command: String) -> ScriptSourceCoverageFocusedCommand {
        let sourceSummaries = sources.values.compactMap { $0.summary() }.sorted {
            if $0.sourceFile != $1.sourceFile { return $0.sourceFile < $1.sourceFile }
            return $0.sourceSHA256 < $1.sourceSHA256
        }
        return .init(command: command, attempts: attempts, inferred: inferred, unsupported: unsupported,
                     firstStep: firstStep, lastStep: lastStep,
                     firstLocation: firstLocation, lastLocation: lastLocation,
                     firstStatus: firstStatus, lastStatus: lastStatus,
                     firstAction: firstAction, lastAction: lastAction,
                     sources: sourceSummaries, sourcesTruncated: sourcesTruncated)
    }
}

/// Explicit opt-in required. Unknowns are terminal; they are never advanced past.
public struct ScriptMachine: Sendable {
    package enum NativeCommandProfile: Sendable, Equatable {
        case sharedSeries
        case title03
    }

    public struct StopCallbackButton: Sendable, Equatable {
        public let array: String
        public let index: Int32
    }
    package struct ScriptStepFailure: Sendable {
        package let location: ScriptLocation
        package let programSourceFile: String
        package let programSourceSHA256: String
        package let programCounter: Int
        package let reason: String
    }
    struct MacExceptionBackupContinuation: Sendable {
        let programSourceFile: String
        let programSourceSHA256: String
        let returnIndex: Int
        let returnFrameDepth: Int
        let failureReason: String
        var saveCommitted = false
        var saveIssue: String?
    }

    public private(set) var program: ScriptProgram
    public internal(set) var phase: ScriptMachinePhase = .ready
    package var nativeCommandProfile: NativeCommandProfile = .sharedSeries
    private(set) var nativeCommandCandidateCounts: [String: Int] = [:]
    let retainFullTrace: Bool
    public var allowLabelHistoryCandidate = false
    package var allowResearchVideoImageDimensions = false
    package private(set) var labelHistoryReadOutcomes: [String: Int] = [:]
    package var observeLocalSkipReads = false
    package private(set) var localSkipReadObservations: [LocalSkipReadObservation] = []
    package private(set) var researchUnreadLabelQueries: [ResearchUnreadLabelQuery] = []
    package private(set) var researchUnreadLabelQueriesTruncated = false
    package var allowLabelProgressCandidate = false
    package var allowResearchSkipFrameCandidate = false
    package internal(set) var researchSkipFrameSamples = 0
    package internal(set) var researchPlacementConflict: ResearchPlacementConflict?
    package var allowResearchSkipTimeCandidate = false
    var usesLiveDialogueSkipClock = false

    package var researchStopAtDrawBoundary = false
    package var researchPendingDrawCount: Int32? { storage.drawRequestCount }
    package internal(set) var researchDrawZeroClockFrames = 0
    package internal(set) var researchWaitZeroClockFrames = 0
    package var researchZeroWaitClockPending: Bool {
        (researchStopAtDrawBoundary || storage.researchSkipTime > 0) && (storage.engineField98 ?? 0) > 0
    }
    package var pendingResearchSkipTime: Int32 { storage.researchSkipTime }
    package internal(set) var researchSkipTimeConsumed: Int64 = 0
    package internal(set) var labelProgressCandidateOutcomes: [String: Int] = [:]
    package internal(set) var labelProgressReturnOutcomes: [String: Int] = [:]
    package internal(set) var labelProgressFirstContexts: [String: LabelProgressContext] = [:]
    package var allowImageFileLogCandidate = false
    package var allowAudioFileLogCandidate = false
    package var allowActiveSceneImageBindingCapture = false
    package private(set) var audioFileLogCandidateAttempts = 0
    package private(set) var audioFileLogCandidateOutcomes: [String: Int] = [:]
    package private(set) var imageFileLogCandidateAttempts = 0
    package private(set) var imageFileLogCandidateMatches = 0
    package private(set) var imageFileLogCandidateOutcomes: [String: Int] = [:]
    package private(set) var firstImageFileLogNoMatchSnapshot: FileLogPatternSnapshot?
    package private(set) var executedSteps = 0
    var callDepthProbeMinimum: Int?
    package internal(set) var streamChannelTransitions: [StreamChannelTransition] = []
    package internal(set) var streamChannelTransitionsOmitted = 0
    public private(set) var traces: [ScriptTrace] = []
    public var captureSourceVisits = false
    private(set) var sourceVisits: [String: ScriptSourceVisit] = [:]
    private var previousVisitSource: String?
    private(set) var sourceVisitsTruncated = false
    public var coverageSourceFile: String?
    private(set) var sourceCoverage: [ScriptLocation: ScriptSourceCoverageEntry] = [:]
    private(set) var sourceCoverageTruncated = false
    private(set) var sourceCoverageCommandHitProbes: [ScriptSourceCoverageCommandHitProbe] = []
    private(set) var sourceCoverageCommandHitProbesTruncated = false
    private(set) var sourceCoverageExecutedMutationTokenCounts = ["l": 0, "pp": 0, "ss": 0, "tz": 0, "hdr": 0]
    private(set) var sourceCoverageExecutedMutationTokenCountsBySource: [String: [String: Int]] = [:]
    private(set) var sourceCoverageExecutedMutationTokenCountsBySourceTruncated = false
    private(set) var sourceCoverageMutationActionScopeCounts: [SourceCoverageMutationCountKey: Int] = [:]
    private(set) var sourceCoverageMutationActionScopeCountsTruncated = false
    private var sourceCoverageFocusedCommandCounters = [
        "tz": FocusedCommandCounter(),
        "hdr": FocusedCommandCounter()
    ]
    package var sourceCoveragePrimarySnapshotAtSaveStart: ScriptSourceCoveragePrimarySnapshot?
    public private(set) var lastResult: ScriptValue?
    public internal(set) var stopReason: String?
    public private(set) var retryableResourceIssue: ResourceError?
    package private(set) var unboundScalarNameSHA256: String?
    public private(set) var pc: Int
    package private(set) var scriptStepFailure: ScriptStepFailure?
    private var macExceptionBackupTestFailure: (programSourceSHA256: String, programCounter: Int, reason: String)?
    private var macExceptionBackupAttempted = false
    var macExceptionBackupContinuation: MacExceptionBackupContinuation?
    // Live storage belongs to the machine. Instruction handlers work on ScriptStep until commit.
    var storage = ScriptStorage()

    package func sourceCoverageFocusedCommandSummaries() -> [ScriptSourceCoverageFocusedCommand] {
        ["tz", "hdr"].map { token in
            (sourceCoverageFocusedCommandCounters[token] ?? FocusedCommandCounter()).summary(command: token)
        }
    }

    package func sourceCoverageSnapshotForSaveTask() -> ScriptSourceCoveragePrimarySnapshot? {
        guard coverageSourceFile != nil else { return nil }
        var lastSteps: [String: Int] = [:]
        for token in ["tz", "hdr"] {
            if let step = sourceCoverageFocusedCommandCounters[token]?.lastStep {
                lastSteps[token] = step
            }
        }
        return .init(step: executedSteps, phase: phase,
                     commandAttemptCounts: [
                        "tz": sourceCoverageFocusedCommandCounters["tz"]?.attempts ?? 0,
                        "hdr": sourceCoverageFocusedCommandCounters["hdr"]?.attempts ?? 0
                     ],
                     commandLastSteps: lastSteps)
    }

    /// Preview staged messages without publishing the staged state to the live machine.
    func savedMessagePreview(using snapshot: ScriptStorage) -> ScriptMachine {
        var copy = self
        copy.storage = snapshot
        return copy
    }

    // CLI research only: expose enabled slider state while rendering and hit
    // testing remain explicitly unsupported. Normal execution stays strict.
    package var inspectUnrenderedBars = false

    var directSoundLockMilliseconds: Int32?
    package struct DirectSoundLockRangeObservation: Encodable, Sendable {
        package let location: ScriptLocation
        package let channelIndex: Int32
        package let resourcePresent: Bool
        package let previousStartTick: UInt32
        package let currentTick: UInt32
        package let signedElapsedMilliseconds: Int32
        package let permitsMinimumLock: Bool
        package let permitsMaximumLock: Bool
        package let repeatRequest: Int32?
        package let decision: String
    }
    package var researchDirectSoundLockRangeCandidateEnabled = false
    package var directSoundLockRangeObservations: [DirectSoundLockRangeObservation] = []

    /// Opt in only when the host provides the game's sound-manager settings.
    public mutating func configureHeadlessDirectSound(channelCount: Int32, lockMilliseconds: Int32) throws {
        try configureDirectSoundHost(channelCount: channelCount, lockMilliseconds: lockMilliseconds)
    }

    /// Bounded host configuration adapter shared by the CLI observer and Mac player.
    package mutating func configureDirectSoundHost(channelCount: Int32, lockMilliseconds: Int32) throws {
        guard executedSteps == 0, (1...16).contains(channelCount), (0...60_000).contains(lockMilliseconds) else {
            throw ResourceError.rejected("direct_sound_configuration_outside_profile")
        }
        storage.directSoundChannelCount = channelCount
        directSoundLockMilliseconds = lockMilliseconds
    }
    var saveDirectory: SafeDirectory?
    var macExceptionBackupLiveWaitOverride: (remaining: Int32, initial: Int32, mode: UInt8, command: String, stopLabel: String?, commandIndex: Int)?
    var inferSaveStateSeed = false
    var saveHeaderTemplate: Data?
    struct SaveSlotSource: Sendable {
        let name: String
        let sha256: String
        let verifyHeader: Bool
        let legacyV5: Bool
        let legacyStateValidated: Bool
        let legacyDirectChannelCount: Int?
        let legacyStreamChannelCount: Int?
    }
    var saveSources: [Data: SaveSlotSource] = [:]
    package var activeLegacyV5DonorSourceName: String?
    package var saveImageFilterValidator: (@Sendable (ScriptLocation, String) throws -> Void)?
    package var hasVerifiedUniformABMPCanvas: (@Sendable (ScriptLocation) -> Bool)?
    package var researchVideoSaveProfiles: [String: ResearchVideoSaveProfile] = [:]
    // Internal so the publication/refresh failure boundary can be fault-injected in tests.
    package var allowPrimarySave = false
    /// Optional runtime V5 stream-bank size supplied by the title/config-bound CLI.
    /// The value is distinct from the donor slot's parse count.
    package var legacyStreamBankOutputChannelCount: Int?
    package var includeResearchSceneObjectInventory = false
    // Keep the last N transitions in execution order without shifting N records per scp.
    private var sceneTransitionBuffer: [ResearchSceneScopeTransitionSnapshot] = []
    private var nextSceneTransition = 0
    package var researchSceneScopeTransitions: [ResearchSceneScopeTransitionSnapshot] {
        guard nextSceneTransition != 0 else { return sceneTransitionBuffer }
        return Array(sceneTransitionBuffer[nextSceneTransition...] + sceneTransitionBuffer[..<nextSceneTransition])
    }

    package var inspectCameraStateLifecycle = false
    package var researchTGeneratorSeed: UInt32?
    private var cameraMonitor = CameraMonitor()
    package var cameraObservation: CameraObservation { cameraMonitor.observation(from: storage) }

    package private(set) var researchSceneScopeTransitionTotalCount = 0
    package private(set) var researchSceneScopeTransitionsTruncated = false
    private(set) var researchNativeSceneScopeTagCounts: [String: [String: Int]] = [
        "scsr": ["scopeName": 0, "scopeIdentity": 0, "selectorBase": 0, "scopeObjectType": 0],
        "csr": ["scopeName": 0, "scopeIdentity": 0, "selectorBase": 0, "scopeObjectType": 0],
    ]
    var pendingResearchScopeSelectorBaseSHA256s: [String?]?
    private static let researchNativeSceneScopeTagNameHashes = [
        "scsr": Data("scsr".utf8).sha256Hex,
        "csr": Data("csr".utf8).sha256Hex,
    ]
    /// Bounded history sized to cover the current third-title research route without retaining an unbounded trace.
    private static let maximumResearchSceneScopeTransitions = 16_384
    public var allowTemporaryLogCheckpoints = false
    package internal(set) var primarySaveRequest: PrimarySaveRequest?
    package internal(set) var saveWriterSourceSceneObjectInventory: ResearchSceneObjectInventory?
    var saveWriteHandler: (@Sendable (String, [String], ScriptStorage, String?) throws -> SlotPublication)?
    struct SystemDataSaveTarget: Sendable {
        let name: String
        let headerTemplate: Data
        var sha256: String?
    }
    var systemDataSaveTarget: SystemDataSaveTarget?
    package internal(set) var lastSaveWriteIssue: String?
    package internal(set) var legacyV5LivePrefixCandidateObservation: String?
    package internal(set) var lastTaskSaveWriteSceneObjectInventory: ResearchSceneObjectInventory?
    var observedLocalActorEnables = Set<Int>()
    var observedLocalClearFlags = Set<Data>()
    var localPortraitProofs: [UInt64: ScriptStorage.DormantPortrait] = [:]
    package var captureTitle03LocalResearchCheckpoint = false
    package var researchLocalCheckpointSystemDataSHA256: String?
    var localMenuPredecessor: (decoded: [String: String], successor: String, slots: [String: String])?
    package var title03LocalResearchCheckpointCandidate: Data?
    package var title03LocalResearchCheckpointIssue: String?
    package var title03LocalCheckpointMenuLoadRequest: Title03LocalResearchCheckpointMenuSlot?
    package internal(set) var observedSlotWriteName: String?
    var savedDisplayPreview: SavedDisplayPreview?
    package var compactSavedReplay = false
    package var inspectSaveRestoreBoundary = true
    package var listNameLocale: Locale?
    package var savedMotionUpdateThreshold: (@Sendable (ScriptLocation) -> Int32?)?
    package var savedReplayStepLimit = 512
    package var savedAutoWaitClicks = 0
    package var savedDialogueClicks = 0
    package var clickAfterSavedMovie = false
    package var savedSoundDecodeHandler: (@Sendable (ScriptLocation, Int32?) throws -> Void)?
    package var savedMovieDecodeHandler: (@Sendable (MoviePlaybackRequest) throws -> Int32)?
    package enum SavedScenePass: Sendable {
        case scene
        case frozenLayerScene
        case capture(Int32)
        case overlapSample(Int32, elapsed: UInt32, duration: UInt32)
    }
    package var savedEventSampleTicks: Int32?
    package var savedFrozenLayerPreview = false
    package var savedSceneDrawHandler: (@Sendable (ScriptMachine, SavedScenePass) throws -> (SavedDisplayDraw, Data?))?
    package var captureTitle03Effects = false
    var replayEffectSurface: Data?

    mutating func bindReplayEffectSurface(_ surface: Data) {
        replayEffectSurface = surface
    }

    mutating func consumeReplayDrawRequest() {
        storage.drawRequestCount = nil
    }

    package var savedDisplayDrawHandler: (@Sendable (SavedDisplayPreview) throws -> SavedDisplayDraw)?
    package var savedDisplayDrawReceipt: SavedDisplayDraw? {
        saveResumeBoundary?.isolatedContinuation?.previewDraw
    }

    package internal(set) var saveResumeBoundary: SaveResumeBoundary?
    var repository: ScriptRepository?

    package var repositoryForPreparation: ScriptRepository? { repository }

    package mutating func cachePreparedModule(_ program: ScriptProgram, logical: String) throws {
        try repository?.cachePreparedModule(program, logical: logical)
    }
    private var calculationExpressions: [Data: ScriptExpression] = [:]

    mutating func calculationExpression(_ text: String) throws -> ScriptExpression {
        let key = Data(text.utf8)
        if let cached = calculationExpressions[key] { return cached }
        let expression = try ScriptExpression.parse(text)
        if calculationExpressions.count < 4096, key.count <= 512 {
            calculationExpressions[key] = expression
        }
        return expression
    }
    public internal(set) var pendingModuleCandidates: [ScriptModuleReference] = []
    package static let maximumFullSavedReplaySteps = 262_144
    package static let maximumCompactSavedReplaySteps = 524_288
    public static let maximumSupportedSteps = 96_000_000
    let maximumSteps: Int
    let maximumFrames: Int
    public internal(set) var clickWaitRemaining: Int32?
    var clickWaitInitial: Int32?
    struct LogJumpCheckpoint: Sendable {
        let name: String
        let options: Int32
        let mode: Int32
        let storage: ScriptStorage
        let program: ScriptProgram
        let resumeIndex: Int
    }
    var memoryCheckpoints: [Data: LogJumpCheckpoint] = [:]
    var logJumpLimit = 16
    struct TemporaryCheckpoint: Sendable {
        let key: Data
        let stream: Data?
    }
    var logJumpCheckpoints: [TemporaryCheckpoint] = []
    var linkedLogJumpCheckpoints: [TemporaryCheckpoint]?

    var callbackElapsedTicks: Int32?
    var pendingClick = false
    var pendingLoadEscape = false
    var pendingDialogueLogNavigation: DialogueLogNavigation?
    var pendingDialogueLogWheel: Int32?
    var syntheticBarCallbackActive = false
    var pendingButton: UInt64?
    var pointerPosition: (x: Int32, y: Int32)?
    // Last explicitly supplied host sample; it can outlive an event callback.
    var lastPointerPosition: (x: Int32, y: Int32)?
    public internal(set) var timedStopRequest: (duration: Int32, alternateDuration: Int32)?
    var stopCallback: Int?
    var stopCallbackFrameDepth: Int?
    package var researchStopCallbackRunning: Bool { stopCallbackFrameDepth != nil }
    var timerReturn: (depth: Int, phase: ScriptMachinePhase, clickWait: Int32?, clickInitial: Int32?)?

    public var ticksUntilTimer: Int32? {
        guard timerReturn == nil else { return nil }
        return storage.timers.values.filter { $0.enabled && $0.callback != nil }
            .map { $0.interval - $0.elapsed }.min()
    }

    // Mac playback tracks acknowledged dialogue separately from the original
    // reader's inferred label-log key mapping.
    var observedReadDialogueKeys: Set<String> = []

    var cleanShutdownInProgress = false
    package var allowTitleQuit = false
    package internal(set) var titleQuitShutdownRequested = false

    public internal(set) var moviePlaybackRequest: MoviePlaybackRequest?

    public internal(set) var systemTaskRequest: SystemTaskRequest?
    public internal(set) var systemTaskExitRequested = false
    var systemTaskEntryLabel: String?
    var allowsLinkedTitleReset = false
    public internal(set) var linkedTitleResetRequested = false
    var systemLoadTaskID: UUID?
    package var retainExperimentalSaveCandidate = false
    var savedExecutionCandidate: SavedExecutionCandidate?
    var savedAudioStarts: [UInt64] = []
    var phaseAfterSavedAudioStarts: ScriptMachinePhase?

    var failedSaveRestore = false
    var pendingMemoryCheckpointRestore: CheckpointScope?
    var returnsToDialogueAfterLoad = false
    var pendingSlotDeletion: (name: String, sha256: String, confirmed: Bool)?
    var systemTaskResumeState: (phase: ScriptMachinePhase,
                                        clickWaitRemaining: Int32?, clickWaitInitial: Int32?)?
    var systemLoadRollback: (id: UUID, bindings: [Data: ScriptBinding], mask: Int32, outputMask: Int32, mode: Int32, nameSlots: [String])?

    public internal(set) var screenCaptureRequest: ScreenCaptureRequest?

    public internal(set) var soundPlaybackRequest: ScriptLocation?
    public internal(set) var soundPlaybackChannel: UInt64?
    public internal(set) var soundPlaybackPreservesPosition = false

    public var allowLiveSoundPositionQuery = false
    public var allowLiveSoundSwapHandoff = false
    package var allowLiveSoundFilterHandoff = false
    package var allowLiveSoundFilterChainHandoff = false
    public internal(set) var soundPositionRequest: SoundPositionRequest?
    public internal(set) var soundSeekRequest: SoundSeekRequest?
    public internal(set) var soundSwapRequest: SoundSwapRequest?
    package internal(set) var soundFilterRequest: SoundFilterRequest?

    let imageMemberLookup: (@Sendable (ScriptLocation, String) throws -> (offset: Int, length: Int, sha256: String)?)?
    func motionIndex(_ name: String, in names: [String]) -> Int32 {
        let key = Data(asciiLower(name).utf8)
        return Int32(names.lastIndex { Data(asciiLower($0).utf8) == key } ?? -1)
    }

    let imageMotionNames: (@Sendable (ScriptLocation) -> [String]?)?
    let imageExtendedValues: (@Sendable (ScriptLocation) -> [Int: Int32]?)?
    let imageLayerFlags: (@Sendable (ScriptLocation, Int32) -> [UInt8]?)?
    let imageLayerClockAdvance: (@Sendable (ScriptLocation, Int32, [Int32], [Int32], Float)
        -> (times: [Int32], auxiliary: [Int32])?)?
    let imageLoader: (@Sendable (Data) throws -> (Int, Int, Int))?
    let saveTextureJPEGEncoder: (@Sendable (Data) throws -> Data)?

    public init(program: ScriptProgram, allowExperimental: Bool, entryLabel: String? = nil,
                entryArguments: [ScriptValue] = [], maximumSteps: Int = 10_000, maximumFrames: Int = 64, repository: ScriptRepository? = nil, configuration: ScriptTable? = nil,
                imageLoader: (@Sendable (Data) throws -> (Int, Int, Int))? = nil,
                imageMemberLookup: (@Sendable (ScriptLocation, String) throws -> (offset: Int, length: Int, sha256: String)?)? = nil,
                imageExtendedValues: (@Sendable (ScriptLocation) -> [Int: Int32]?)? = nil,
                imageMotionNames: (@Sendable (ScriptLocation) -> [String]?)? = nil,
                imageLayerFlags: (@Sendable (ScriptLocation, Int32) -> [UInt8]?)? = nil,
                imageLayerClockAdvance: (@Sendable (ScriptLocation, Int32, [Int32], [Int32], Float)
                    -> (times: [Int32], auxiliary: [Int32])?)? = nil,
                saveTextureJPEGEncoder: (@Sendable (Data) throws -> Data)? = nil,
                retainFullTrace: Bool = true) throws {
        guard allowExperimental else { throw ResourceError.rejected("experimental_execution_not_enabled") }
        guard (1...Self.maximumSupportedSteps).contains(maximumSteps), (1...64).contains(maximumFrames) else { throw ResourceError.rejected("machine_limits") }
        self.retainFullTrace = retainFullTrace
        self.maximumSteps = maximumSteps; self.maximumFrames = maximumFrames
        self.imageLoader = imageLoader
        self.imageMemberLookup = imageMemberLookup
        self.imageExtendedValues = imageExtendedValues
        self.imageMotionNames = imageMotionNames
        self.imageLayerFlags = imageLayerFlags
        self.imageLayerClockAdvance = imageLayerClockAdvance
        self.saveTextureJPEGEncoder = saveTextureJPEGEncoder
        storage.configuration = configuration
        var pinnedRepository = repository
        let prepared = try pinnedRepository?.attachRoot(program) ?? program
        self.program = prepared; self.repository = pinnedRepository
        storage.frames[0].entryLabel = entryLabel
        guard entryArguments.count <= 16, entryArguments.isEmpty || entryLabel != nil else {
            throw ResourceError.rejected("entry_arguments_outside_profile")
        }
        if !entryArguments.isEmpty {
            var integers = Array(repeating: Int32(0), count: 16)
            var strings = Array(repeating: "", count: 16)
            for (index, value) in entryArguments.enumerated() {
                switch value {
                case .integer(let integer):
                    integers[index] = integer
                    strings[index] = String(integer)
                case .string(let string):
                    guard string.utf8.count <= 8192 else { throw ResourceError.rejected("call_string_parameter_limit") }
                    strings[index] = string
                    integers[index] = ScriptExpression.integerTextCache(string) ?? 0
                case .object:
                    throw ResourceError.rejected("entry_object_argument_unsupported")
                }
            }
            storage.frames[0].parameterCount = Int32(entryArguments.count)
            storage.frames[0].integerParameters = integers
            storage.frames[0].stringParameters = strings
        }
        pc = try entryLabel.map { try prepared.label($0) } ?? 0
        if pc < prepared.ancestors.count, !prepared.ancestors[pc].isEmpty { throw ResourceError.rejected("entry_inside_control_block") }
    }

    /// Callers validate the destination before transferring to another program or callback.
    mutating func transferControl(to destination: ScriptProgram, at index: Int) {
        program = destination
        pc = index
    }

    /// Retry a failed audited resource-load command at its original reader position.
    public mutating func retryLocalResourceLoad() throws {
        guard phase == .stopped, retryableResourceIssue != nil, macExceptionBackupContinuation == nil,
              let failed = scriptStepFailure, pc == failed.programCounter,
              program.document.source.relativePath == failed.programSourceFile,
              program.document.source.sha256 == failed.programSourceSHA256 else {
            throw ResourceError.rejected("local_resource_retry_not_pending")
        }
        retryableResourceIssue = nil
        scriptStepFailure = nil
        stopReason = nil
        phase = .ready
    }

    public mutating func run(stepQuota: Int = 10_000) throws {
        guard (1...Self.maximumSupportedSteps).contains(stepQuota) else { throw ResourceError.rejected("invalid_step_quota") }
        let clock = ContinuousClock(), started = ContinuousClock.now
        let initialProviderWait = repository?.resourceProviderWait ?? .zero
        for _ in 0..<stepQuota {
            if phase != .ready { return }
            if Task.isCancelled { stopReason = "machine_cancelled"; phase = .stopped; return }
            let providerWait = max(.zero, (repository?.resourceProviderWait ?? .zero) - initialProviderWait)
            // A caller can schedule another slice after bounded archive reads.
            if providerWait >= .seconds(180) { return }
            if started.duration(to: clock.now) - providerWait >= .seconds(30) {
                stopReason = "machine_time_limit"; phase = .stopped; return
            }
            _ = step()
        }
    }

    /// Mac-only safety extension: publish the last stable stop wait through
    /// the ordinary slot writer. This deliberately does not model the original
    /// engine's debug-refresh callback.
    package mutating func beginMacExceptionBackup(fromSafeWait failure: ScriptStepFailure) throws -> Bool {
        guard phase == .waitingForEvent, stopCallback != nil, stopCallbackFrameDepth == nil,
              !macExceptionBackupAttempted, macExceptionBackupContinuation == nil,
              allowPrimarySave, saveDirectory != nil, saveHeaderTemplate != nil,
              systemDataSaveTarget != nil, primarySaveRequest == nil, var pinned = repository,
              let safeWait = liveSaveWait else { return false }
        let thread = try encodeTimedWaitThread(readerOpaqueFields: Data(repeating: 0, count: 64),
                                               allowsIndexedLocals: true)
        try validateTimedWaitReturnCursors(thread)
        let cursor = try SaveReaderCursor(threadState: thread)
        let active = try cursor.resolveResumeInstruction(in: thread, repository: &pinned)
        let activePosition = try Self.mapSavedPosition((active.program, active.index, active.location), to: program)
        var metadata = Array(storage.systemNameSlots.prefix(7))
        if metadata.count < 7 { metadata.append(contentsOf: repeatElement("", count: 7 - metadata.count)) }
        let priority = storage.thumbnailPriorities?.0 ?? 0
        repository = pinned
        macExceptionBackupLiveWaitOverride = safeWait
        primarySaveRequest = .init(priority: priority, name: "ExceptionBackup.svd",
                                   macSafetyBackupWithoutThumbnail: true, metadata: metadata + [""],
                                   resumeIndex: activePosition.index)
        phase = .waitingForPrimarySave
        stopReason = nil
        macExceptionBackupAttempted = true
        macExceptionBackupContinuation = MacExceptionBackupContinuation(
            programSourceFile: program.document.source.relativePath,
            programSourceSHA256: program.document.source.sha256, returnIndex: pc,
            returnFrameDepth: storage.frames.count, failureReason: failure.reason)
        return true
    }

    /// Private-player verification hook. The next actual step throws a
    /// controlled error inside the ordinary atomic instruction boundary.
    package mutating func injectMacExceptionBackupFailureForTesting(reason: String) throws {
        guard phase == .waitingForEvent, scriptStepFailure == nil,
              macExceptionBackupContinuation == nil, pc < program.document.records.count else {
            throw ResourceError.rejected("mac_exception_backup_test_injection_outside_wait")
        }
        guard let target = program.document.records.indices.dropFirst(pc).first(where: { index in
            let kind = program.document.records[index].kind
            return kind == .command || kind == .lineTag
        }) else {
            throw ResourceError.rejected("mac_exception_backup_test_instruction_unavailable")
        }
        macExceptionBackupTestFailure = (program.document.source.sha256, target, reason)
        phase = .ready
    }

    @discardableResult public mutating func step() -> ScriptTrace? {
        if phase == .ready, let continuation = macExceptionBackupContinuation,
           pc == continuation.returnIndex, storage.frames.count == continuation.returnFrameDepth,
           program.document.source.relativePath == continuation.programSourceFile,
           program.document.source.sha256 == continuation.programSourceSHA256 {
            phase = .stopped
            stopReason = continuation.saveCommitted
                ? "mac_exception_backup_written: \(continuation.failureReason)"
                : "mac_exception_backup_failed: failure=\(continuation.failureReason); save=\(continuation.saveIssue ?? "exception-save-script-returned-without-commit")"
            return nil
        }
        guard phase == .ready else { return nil }
        if executedSteps == 0, nativeCommandProfile == .title03,
           program.document.source.relativePath == "data0.pack/startup.s",
           storage.frames[0].entryLabel == nil {
            // The third-title GameThread constructs both cursor holders here.
            // Its target count comes from the same Game.dat value as the direct bank.
            storage.title03InitialCursor = .init(targetCount: storage.directSoundChannelCount)
            storage.title03GraphicsKnown = storage.title03InitialCursor != nil
            // The separately declared Theora objects are not the built-in movie controller.
            storage.title03PresentationAtRest = true
            storage.systemFrameEventName = Data()
            storage.title03SystemKeyOrder = []
            storage.systemKeyEnabled = true
        }
        pendingResearchScopeSelectorBaseSHA256s = nil
        let executingProgram = program
        let records = program.document.records
        guard pc < records.count else {
            if storage.frames.count > 1 { phase = .stopped; stopReason = "callee_reached_EOF_without_return" }
            else { phase = .finished }
            return nil
        }
        let record = records[pc]
        let raw = record.command
        let traceCommand = raw.flatMap { program.traceCommands[Data($0.utf8)] }
        let safeCommand = traceCommand?.safe
        func trace(_ status: EvidenceStatus, _ action: String, reason: String? = nil,
                   target: ScriptLocation? = nil, skipped: [ScriptSkippedSpan] = [], resultType: String? = nil,
                   resource: ScriptLocation? = nil, resourceRequestPath: String? = nil) -> ScriptTrace {
            ScriptTrace(sequence: executedSteps+1,location: record.location,recordType: record.kind,command: safeCommand,
                commandSHA256: traceCommand?.sha256,status: status,action: action,reason: reason,
                target: target, callDepth: storage.frames.count, skipped: skipped.count == 1 ? skipped[0] : nil,
                skippedSpans: skipped.count > 1 ? skipped : nil, resultType: resultType, resource: resource,
                resourceRequestPath: resourceRequestPath)
        }
        guard executedSteps < maximumSteps else { stopReason = "machine_total_step_limit"; phase = .stopped; return nil }
        // These records only advance the reader when the progress candidate
        // cannot observe a completed source line. Keep the regular path for
        // every record which could update that candidate.
        let following = pc + 1 < records.count ? records[pc + 1] : nil
        let progressCannotChange = !allowLabelProgressCandidate ||
            [.bom, .include, .label].contains(record.kind) || following == nil ||
            following?.location.sourceFile != record.location.sourceFile ||
            following?.location.sourceSHA256 != record.location.sourceSHA256 ||
            (following?.location.lineNumber ?? 0) <= record.location.lineNumber
        if progressCannotChange {
            let action: String?
            switch record.kind {
            case .bom, .layout, .label, .comment: action = "advance"
            case .include where program.includesExpanded: action = "include_expansion_marker"
            case .empty where storage.noWordLineText?.isEmpty ?? true: action = "advance"
            default: action = nil
            }
            if let action {
                let item = trace(.inferred, action)
                pc += 1
                pendingModuleCandidates = []
                recordTrace(item, sourceRecord: record, sourceProgram: executingProgram)
                return item
            }
        }
        let activeStreamsBefore = Set(storage.soundChannels.compactMap { handle, channel -> Int32? in
            guard channel.playing else { return nil }
            return ScriptStorage.streamChannelIndex(handle)
        })
        pendingModuleCandidates = []
        var step = ScriptStep(record: record, storage: storage, repository: repository,
                              nextProgram: program, next: pc + 1)
        do {
            try executeRecord(&step, safeCommand: safeCommand)
            try updateLabelProgress(&step)
            try publishSaveOperations(&step)
            commit(step, activeStreamsBefore: activeStreamsBefore)
            let item = trace(.inferred,step.action,target: step.target,skipped: step.skip,resultType: step.result?.typeName,
                             resource: step.resourceLocation)
            recordTrace(item, sourceRecord: record, sourceProgram: executingProgram)
            return item
        } catch {
            let failureTraceReason = recordFailure(error, step: &step)
            let item = trace(.unsupported,"stop",reason: failureTraceReason,resource: step.resourceLocation,
                             resourceRequestPath: step.resourceRequestPath)
            recordTrace(item, sourceRecord: record, sourceProgram: executingProgram)
            return item
        }
    }

    private mutating func executeRecord(_ step: inout ScriptStep, safeCommand: String?) throws {
        let record = step.record
        let oldPC = pc
        if let injected = macExceptionBackupTestFailure,
           injected.programCounter == oldPC,
           injected.programSourceSHA256 == program.document.source.sha256 {
            macExceptionBackupTestFailure = nil
            throw ResourceError.rejected(injected.reason)
        }
        switch record.kind {
        case .bom, .layout, .label, .comment: break
        case .include:
            guard program.includesExpanded else { throw ResourceError.rejected("include_preprocessing_required") }
            step.action = "include_expansion_marker"
        case .empty:
            try applyBlankLinePrefix(&step)
        case .text, .sound:
            try applyTextPrefix(&step)
        case .lineTag:
            try applyLineTag(&step)
        case .command:
            guard let raw = record.command, safeCommand != nil else { throw ResourceError.rejected("invalid_command_identifier") }
            let command = asciiLower(raw)
            if step.storage.selectsPrimaryScriptSource, step.storage.linkedPrimaryPlayMode != nil {
                // 0x6cb45c returns the current instance when its +0xc8 parent is nil;
                // a standalone machine therefore has no cross-instance routing here.
                let selectsSystem = command == "scp" && record.fields.count == 1 &&
                    asciiLower(record.fields[0].raw) == "sys"
                let usesSystem = (command == "p" || command == "?p" || command == "n2" || command == "?fcs") &&
                    step.storage.frames.last?.tableScope == [ScriptStorage.systemHandle]
                let selectsSaveData = command == "scp" && record.fields.count == 1 &&
                    asciiLower(record.fields[0].raw) == "dat"
                let usesSaveData = (command == "l" || command == "s") &&
                    step.storage.frames.last?.tableScope == [ScriptStorage.saveDataHandle]
                let usesLinkedLog = linkedLogJumpCheckpoints != nil &&
                    ((command == "scp" && record.fields.count == 1 && asciiLower(record.fields[0].raw) == "tdat") ||
                     (command == "l" && step.storage.frames.last?.tableScope == [ScriptStorage.temporaryDataHandle]))
                let queriesRestoredVariable = command == "vexs" && isLinkedLogTask &&
                    pendingMemoryCheckpointRestore == .temporary && savedExecutionCandidate != nil
                guard command == "srct" || selectsSystem || usesSystem || selectsSaveData || usesSaveData ||
                      usesLinkedLog || queriesRestoredVariable else {
                    throw ResourceError.rejected("script_source_target_outside_profile")
                }
            }
            try dispatch(command, step: &step)
        default: throw ResourceError.rejected("unsupported_record_\(record.kind.rawValue)")
        }
    }

    private mutating func commit(_ step: ScriptStep, activeStreamsBefore: Set<Int32>) {
        let record = step.record
        if record.location.lineNumber == 35, researchLocalCheckpointSystemDataSHA256 != nil,
           record.location.sourceFile == "data7.pack/misc/misc.s",
           record.location.sourceSHA256 == "743b2854ac257f2bf66f68b59d618fd35d79a18521fff25c12deb4fbaf514784",
           record.command?.lowercased() == "cal" {
            observeLocalActorEnable(step.storage)
        }
        if localMenuPredecessor != nil, record.location.lineNumber >= 2248,
           record.location.sourceFile == "data8.pack/scenario/root.s",
           record.location.sourceSHA256 == "fdc78040811c11d0243ed16ffaea560017df7409400670810902dae43d5716e1",
           record.command?.lowercased() == "cal" {
            observeLocalClearFlag(step.storage, line: record.location.lineNumber)
        }
        storage = step.storage
        repository = step.repository
        transferControl(to: step.nextProgram, at: step.next)
        pendingModuleCandidates = []
        callDepthProbeMinimum = min(callDepthProbeMinimum ?? storage.frames.count, storage.frames.count)
        let activeStreamsAfter = Set(storage.soundChannels.compactMap { handle, channel -> Int32? in
            guard channel.playing else { return nil }
            return ScriptStorage.streamChannelIndex(handle)
        })
        if activeStreamsBefore != activeStreamsAfter || step.swappedStreamHandles != nil {
            if streamChannelTransitions.count < 256 {
                streamChannelTransitions.append(.init(step: executedSteps + 1, location: record.location,
                    action: step.action, before: activeStreamsBefore.sorted(), after: activeStreamsAfter.sorted(),
                    swappedHandles: step.swappedStreamHandles))
            } else {
                streamChannelTransitionsOmitted += 1
            }
        }
        if let labelHistoryReadOutcome = step.labelHistoryReadOutcome {
            labelHistoryReadOutcomes[String(labelHistoryReadOutcome), default: 0] += 1
            if observeLocalSkipReads, storage.systemPlayMode == 3 {
                localSkipReadObservations.append(.init(story: currentStoryDialoguePosition,
                    query: record.location, outcome: labelHistoryReadOutcome, method: step.action,
                    historyCount: storage.dialogueLogEntries.count,
                    historySHA256: storage.dialogueLogEntries.last.map { Data($0.text.utf8).sha256Hex }))
            }
        }
        if let unreadLabelProbe = step.unreadLabelProbe {
            if researchUnreadLabelQueries.count < 16 {
                researchUnreadLabelQueries.append(.init(step: executedSteps + 1, location: record.location, probe: unreadLabelProbe))
            } else { researchUnreadLabelQueriesTruncated = true }
        }
        if let imageFileLogOutcome = step.imageFileLogOutcome {
            imageFileLogCandidateAttempts += 1
            imageFileLogCandidateOutcomes[imageFileLogOutcome.rawValue, default: 0] += 1
            if imageFileLogOutcome == .matched { imageFileLogCandidateMatches += 1 }
        }
        if let audioFileLogOutcome = step.audioFileLogOutcome {
            audioFileLogCandidateAttempts += 1
            audioFileLogCandidateOutcomes[audioFileLogOutcome.rawValue, default: 0] += 1
        }
        if let imageFileLogSnapshot = step.imageFileLogSnapshot { firstImageFileLogNoMatchSnapshot = imageFileLogSnapshot }
        if let result = step.result { lastResult = result }
    }

    private mutating func recordFailure(_ error: Error, step: inout ScriptStep) -> String {
        let raw = step.record.command
        let oldPC = pc
        let record = step.record
        if let resourceError = error as? ResourceError,
           case .unboundScalarNameSHA256(let digest) = resourceError {
            unboundScalarNameSHA256 = digest
        }
        if let resourceError = error as? ResourceError,
           let resource = resourceError.localResourceRecovery,
           resource.expectedSHA256 != nil, resource.relativePath.hasPrefix("assets/"),
           ["l", "li", "ls"].contains(asciiLower(raw ?? "")),
           macExceptionBackupContinuation == nil {
            // The pinned file read occurs before these commands publish
            // their candidate storage, program or repository.
            retryableResourceIssue = resourceError
        }
        if let failure = error as? ScriptTableFailure { step.resourceLocation = failure.location }
        let failureReason = String(describing: error)

        if var continuation = macExceptionBackupContinuation {
            let issue = "exception-save-script-error: \(failureReason)"
            continuation.saveIssue = issue
            macExceptionBackupContinuation = continuation
            stopReason = "mac_exception_backup_failed: \(issue)"
        } else {
            stopReason = failureReason
        }
        phase = .stopped
        if scriptStepFailure == nil, macExceptionBackupContinuation == nil {
            let source = program.document.source
            scriptStepFailure = ScriptStepFailure(location: record.location,
                programSourceFile: source.relativePath, programSourceSHA256: source.sha256,
                programCounter: oldPC, reason: stopReason ?? "script_step_failed")
        }
        if stopReason == "ambiguous_module_variants", let variants = step.repository?.pendingVariants, !variants.isEmpty {
            pendingModuleCandidates = variants
        }
        return failureReason.hasPrefix("script_error: ") ? "script_error" : failureReason
    }

    private mutating func recordTrace(_ item: ScriptTrace, sourceRecord: ScriptRecord,
                                      sourceProgram: ScriptProgram) {
        executedSteps += 1
        if inspectCameraStateLifecycle { cameraMonitor.observe(item, storage: storage) }
        let scopeTransitionActions = ["clear_empty_scope_candidate", "select_scope_empty_suffix_candidate",
                                      "select_table_scope_candidate"]
        if includeResearchSceneObjectInventory, item.status == .inferred,
           item.command == "scp", scopeTransitionActions.contains(item.action) {
            if let snapshot = Self.researchSceneScopeTransitionSnapshot(storage: storage,
                    step: item.sequence, location: item.location, action: item.action,
                    selectorBaseSHA256s: pendingResearchScopeSelectorBaseSHA256s) {
                researchSceneScopeTransitionTotalCount += 1
                for (tag, tagHash) in Self.researchNativeSceneScopeTagNameHashes {
                    if snapshot.scopeNameSHA256s.contains(where: { $0 == tagHash }) {
                        researchNativeSceneScopeTagCounts[tag, default: [:]]["scopeName", default: 0] += 1
                    }
                    if snapshot.scopeIdentityCandidateSHA256s.contains(where: { $0 == tagHash }) {
                        researchNativeSceneScopeTagCounts[tag, default: [:]]["scopeIdentity", default: 0] += 1
                    }
                    if snapshot.selectorBaseSHA256s.contains(where: { $0 == tagHash }) {
                        researchNativeSceneScopeTagCounts[tag, default: [:]]["selectorBase", default: 0] += 1
                    }
                    if snapshot.scopeObjectTypes.contains(where: { $0 == tag }) {
                        researchNativeSceneScopeTagCounts[tag, default: [:]]["scopeObjectType", default: 0] += 1
                    }
                }
                if sceneTransitionBuffer.count < Self.maximumResearchSceneScopeTransitions {
                    sceneTransitionBuffer.append(snapshot)
                } else {
                    sceneTransitionBuffer[nextSceneTransition] = snapshot
                    nextSceneTransition = (nextSceneTransition + 1) % Self.maximumResearchSceneScopeTransitions
                    researchSceneScopeTransitionsTruncated = true
                }
            }
        }
        pendingResearchScopeSelectorBaseSHA256s = nil
        if ["image_wim_speed_candidate", "image_tab_scene_parameter_candidate", "image_vtn_accumulator_candidate",
            "image_sp_pair_candidate", "image_animation_speed_candidate"]
            .contains(item.action) {
            nativeCommandCandidateCounts[item.action, default: 0] += 1
        }
        if let source = coverageSourceFile,
           (source == "*" || item.location.sourceFile == source),
           item.recordType == .command,
           let token = sourceRecord.command, ["tz", "hdr"].contains(token),
           (item.status == .inferred || item.status == .unsupported) {
            var counters = sourceCoverageFocusedCommandCounters[token] ?? FocusedCommandCounter()
            let scopeKinds = storage.frames.last?.tableScope.map(sourceCoverageScopeKind) ?? []
            counters.record(item, scopeKinds: scopeKinds)
            sourceCoverageFocusedCommandCounters[token] = counters
        }
        if let source = coverageSourceFile, item.status == .inferred,
           (source == "*" || item.location.sourceFile == source),
           item.recordType == .command || item.recordType == .label {
            if item.recordType == .command,
               let token = sourceRecord.command, ["l", "pp", "ss", "tz", "hdr"].contains(token) {
                sourceCoverageExecutedMutationTokenCounts[token, default: 0] += 1
                if var sourceCounts = sourceCoverageExecutedMutationTokenCountsBySource[item.location.sourceFile] {
                    sourceCounts[token, default: 0] += 1
                    sourceCoverageExecutedMutationTokenCountsBySource[item.location.sourceFile] = sourceCounts
                } else if sourceCoverageExecutedMutationTokenCountsBySource.count < 512 {
                    var sourceCounts = ["l": 0, "pp": 0, "ss": 0, "tz": 0, "hdr": 0]
                    sourceCounts[token] = 1
                    sourceCoverageExecutedMutationTokenCountsBySource[item.location.sourceFile] = sourceCounts
                } else {
                    sourceCoverageExecutedMutationTokenCountsBySourceTruncated = true
                }
                let activeScopeKinds = storage.frames.last?.tableScope.map(sourceCoverageScopeKind) ?? []
                let actionScopeKey = SourceCoverageMutationCountKey(
                    sourceFile: item.location.sourceFile,
                    sourceSHA256: item.location.sourceSHA256,
                    command: token,
                    action: item.action,
                    scopeKinds: activeScopeKinds)
                if let previous = sourceCoverageMutationActionScopeCounts[actionScopeKey] {
                    sourceCoverageMutationActionScopeCounts[actionScopeKey] = previous + 1
                } else if sourceCoverageMutationActionScopeCounts.count < 2048 {
                    sourceCoverageMutationActionScopeCounts[actionScopeKey] = 1
                } else {
                    sourceCoverageMutationActionScopeCountsTruncated = true
                }
            }
            if var entry = sourceCoverage[item.location] {
                entry.lastStep = item.sequence
                entry.executions += 1
                sourceCoverage[item.location] = entry
            } else if sourceCoverage.count < 4096 {
                sourceCoverage[item.location] = ScriptSourceCoverageEntry(location: item.location,
                    recordType: item.recordType, command: item.command,
                    firstStep: item.sequence, lastStep: item.sequence, executions: 1)
            } else {
                sourceCoverageTruncated = true
            }
            if item.recordType == .command,
               ["l", "pp", "ss"].contains(sourceRecord.command ?? "") {
                if sourceCoverageCommandHitProbes.count < 16 {
                    sourceCoverageCommandHitProbes.append(sourceCoverageCommandHitProbe(
                        item, record: sourceRecord, program: sourceProgram))
                } else {
                    sourceCoverageCommandHitProbesTruncated = true
                }
            }
        }
        if captureSourceVisits, item.status == .inferred, previousVisitSource != item.location.sourceFile {
            let name = item.location.sourceFile
            previousVisitSource = name
            if var visit = sourceVisits[name] {
                visit.lastStep = item.sequence
                visit.lastLocation = item.location
                visit.entries += 1
                sourceVisits[name] = visit
            } else if sourceVisits.count < 512 {
                sourceVisits[name] = ScriptSourceVisit(firstStep: item.sequence, firstLocation: item.location,
                                                      lastStep: item.sequence, lastLocation: item.location, entries: 1)
            } else {
                sourceVisitsTruncated = true
            }
        }
        traces.append(item)
        if !retainFullTrace, traces.count == 2048 {
            traces.removeFirst(1024)
        }
    }

    private func sourceCoverageCommandHitProbe(
        _ item: ScriptTrace, record: ScriptRecord, program: ScriptProgram
    ) -> ScriptSourceCoverageCommandHitProbe {
        let sourceKey = Data(item.location.sourceFile.utf8)
        let source = program.sources[sourceKey] ??
            (program.document.source.relativePath == item.location.sourceFile ? program.document.source : nil)
        let offset = item.location.byteOffset
        let prefixHex: String?
        if let source, offset >= 0, offset < source.data.count {
            let prefixLength = 1 + (record.command ?? "").utf8.count
            let end = min(source.data.count, offset + min(item.location.byteLength, prefixLength))
            prefixHex = source.data[offset..<end].map { String(format: "%02x", Int($0)) }.joined()
        } else {
            prefixHex = nil
        }
        let fields = record.fields.prefix(16).map { field in
            let raw = field.raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return ScriptSourceCoverageFieldProbe(
                rawByteLength: field.location.byteLength,
                valueUTF8ByteLength: field.value.utf8.count,
                isQuoted: raw.hasPrefix("\"") && raw.hasSuffix("\""),
                hasKey: field.key != nil)
        }
        let frames = storage.frames.prefix(32).enumerated().map { depth, frame in
            let returnSource = frame.returnProgram?.document.source
            let parameterCount = frame.parameterCount.map { max(0, Int($0)) }
            let stringParameters = frame.stringParameters ?? []
            let boundedParameterCount = min(min(parameterCount ?? 0, stringParameters.count), 16)
            return ScriptSourceCoverageFrameProbe(
                depth: depth,
                returnSourceFile: returnSource?.relativePath,
                returnSourceSHA256: returnSource?.sha256,
                returnIndex: frame.returnIndex,
                entryLabelPresent: frame.entryLabel != nil,
                entryLabelUTF8ByteLength: frame.entryLabel.map { $0.utf8.count },
                entryLabelSHA256: frame.entryLabel.map { Data($0.utf8).sha256Hex },
                parameterCount: frame.parameterCount.map(Int.init),
                stringParameterUTF8ByteLengths: Array(stringParameters.prefix(boundedParameterCount)).map { $0.utf8.count },
                tableScopeCount: frame.tableScope.count,
                tableScopeKinds: frame.tableScope.map(sourceCoverageScopeKind))
        }
        return ScriptSourceCoverageCommandHitProbe(
            step: item.sequence,
            location: item.location,
            command: record.command ?? "",
            action: item.action,
            rawPrefixHex: prefixHex,
            fieldCount: record.fields.count,
            fields: Array(fields),
            fieldsTruncated: record.fields.count > 16,
            callDepth: item.callDepth,
            activeProgramSourceFile: program.document.source.relativePath,
            activeProgramSourceSHA256: program.document.source.sha256,
            expansionFrames: Array(frames),
            expansionFramesTruncated: storage.frames.count > 32)
    }

    private func sourceCoverageScopeKind(_ handle: UInt64) -> String {
        switch handle {
        case ScriptStorage.configHandle: return "config"
        case ScriptStorage.inputHandle: return "input"
        case ScriptStorage.soundHandle: return "sound"
        case ScriptStorage.effectHandle: return "effect"
        case ScriptStorage.mathHandle: return "math"
        case ScriptStorage.miscHandle: return "misc"
        case ScriptStorage.dialogueLogHandle: return "dialogue_log"
        case ScriptStorage.lineLogHandle: return "line_log"
        case ScriptStorage.fileLogHandle: return "file_log"
        case ScriptStorage.dialogHandle: return "dialog"
        case ScriptStorage.systemHandle: return "system"
        case ScriptStorage.systemKeyHandle: return "system_key"
        case ScriptStorage.temporaryDataHandle: return "temporary_data"
        case ScriptStorage.memoryDataHandle: return "memory_data"
        case ScriptStorage.saveDataHandle: return "save_data"
        case ScriptStorage.cameraHandle: return "camera"
        case ScriptStorage.replacementHandle: return "replacement"
        case ScriptStorage.nullHandle: return "null"
        default: break
        }
        if ScriptStorage.isDirectSoundHandle(handle) { return "direct_sound" }
        if ScriptStorage.isStreamHandle(handle) { return "stream" }
        if storage.timers[handle] != nil { return "timer" }
        if storage.tables[handle] != nil { return "table" }
        if storage.lists[handle] != nil { return "list" }
        if storage.images[handle] != nil { return "image" }
        if storage.movies[handle] != nil { return "movie" }
        if storage.buttons.contains(handle) { return "button" }
        if storage.messages[handle] != nil { return "message" }
        if storage.bars[handle] != nil { return "bar" }
        return "unknown"
    }

}
