import Foundation

/// Explicit opt-in required. Unknowns are terminal; they are never advanced past.
public struct ScriptMachine: Sendable {
    public struct StopCallbackButton: Sendable, Equatable {
        public let array: String
        public let index: Int32
    }
    public struct RegexMatchPatternDiagnostic: Encodable, Sendable {
        public let location: ScriptLocation
        public let patternSHA256: String
        public let utf8Length: Int
        public let asciiOnly: Bool
        public let slashDelimited: Bool
        public let hasAsciiDigitClass: Bool
        public let hasNegatedAsciiDigitClass: Bool
        public let hasDigitEscape: Bool
        public let hasGroup: Bool
        public let hasAlternation: Bool
        public let hasStartAnchor: Bool
        public let hasEndAnchor: Bool
        public let hasPlusQuantifier: Bool
        public let hasStarQuantifier: Bool
        public let hasQuestionQuantifier: Bool
        public let hasBoundedQuantifier: Bool
        public let status: EvidenceStatus = .notTested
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
    let retainFullTrace: Bool
    public var allowLabelHistoryCandidate = false
    package var researchLabelLogLineageEnabled = false
    package var researchLabelLogLineageEpoch = 0
    package var researchLabelLogLineageEvents: [ResearchLineLogLineageEvent] = []
    package var researchLabelLogLineageEventsOmitted = 0
    package var researchLabelLogLineageLastWrites: [String: ResearchLineLogWriteOrigin] = [:]
    package var allowResearchVideoImageDimensions = false
    package private(set) var labelHistoryReadOutcomes: [String: Int] = [:]
    package private(set) var researchUnreadLabelQueries: [ResearchUnreadLabelQuery] = []
    package private(set) var researchUnreadLabelQueriesTruncated = false
    package var allowLabelProgressCandidate = false
    package var allowResearchSkipFrameCandidate = false
    package var useFifthTitlePlacementSampling = false
    package var captureResearchCameraRequests: Bool {
        get { storage.captureResearchCameraRequests }
        set { storage.captureResearchCameraRequests = newValue }
    }
    package var researchCameraRequestSamples: [ResearchCameraRequestSample] { storage.researchCameraRequestSamples }
    package var researchCameraRequestSamplesOmitted: Int { storage.researchCameraRequestSamplesOmitted }
    package internal(set) var researchSkipFrameSamples = 0
    package internal(set) var researchPlacementConflict: ResearchPlacementConflict?
    // Title 01 EXE 0x52cbe4..0x52cc14 + 0x52a035..0x52a045: \skip accumulates into engine+0x88
    // and adds to elapsed frame ticks before clearing.
    package var allowResearchSkipTimeCandidate = true
    var usesLiveDialogueSkipClock = false
    package internal(set) var researchZeroClockUncertainLocation: ScriptLocation?
    package internal(set) var researchZeroClockUncertainStep: Int?
    package internal(set) var researchZeroClockUncertainEngineField98: Int32?
    package internal(set) var researchZeroClockUncertainPlayMode: Int32?
    package internal(set) var researchZeroClockUncertainHostTicks: Int32?
    package internal(set) var researchEngineField98WriteCount = 0
    package internal(set) var researchLastEngineField98Write: ResearchEngineField98WriteSnapshot?
    // Local to this machine's step numbering. Unlike the diagnostic write
    // snapshot these records must not be inherited from a previous reader.
    package private(set) var lastClockResetTrace: ScriptTrace?
    package private(set) var lastDrawRequestSequence: Int?

    package var researchStopAtDrawBoundary = false
    package var scheduleObservedWindowSkipDraws = false
    package internal(set) var windowSkipRequestedDrawFrames: Int64 = 0
    package internal(set) var windowSkipRequestedTicks: Int64 = 0
    package internal(set) var windowSkipFirstTimeRequest: ScriptLocation?
    package internal(set) var windowSkipLastTimeRequest: ScriptLocation?
    package var researchPendingDrawCount: Int32? { storage.drawRequestCount }
    var researchDrawSchedulerAuditCount = 0
    var k07ChromaAuditWrites = 0
    var k07ChromaAuditHandle: UInt64?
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
    let researchFileLogAuditSites: [String: Set<Int>] = {
        guard let raw = ProcessInfo.processInfo.environment["MANGEKYOU_FILE_LOG_AUDIT_SITES"] else { return [:] }
        var sites: [String: Set<Int>] = [:]
        for entry in raw.split(separator: ",").prefix(16) {
            let parts = entry.split(separator: "@")
            guard parts.count == 2, parts[0].utf8.count == 64,
                  parts[0].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  let line = Int(parts[1]), line > 0, line <= 100_000 else { continue }
            sites[String(parts[0]), default: []].insert(line)
        }
        return sites
    }()
    let researchFileLogAuditKeys: Set<String> = {
        let raw = ProcessInfo.processInfo.environment["MANGEKYOU_FILE_LOG_AUDIT_KEYS"] ?? ""
        return Set(raw.split(separator: ",").prefix(16).filter {
            $0.utf8.count == 64 && $0.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }.map(String.init))
    }()
    var researchFileLogAuditCount = 0
    package var allowAudioFileLogCandidate = false
    package private(set) var audioFileLogCandidateAttempts = 0
    package private(set) var audioFileLogCandidateOutcomes: [String: Int] = [:]
    package private(set) var imageFileLogCandidateAttempts = 0
    package private(set) var imageFileLogCandidateMatches = 0
    package private(set) var imageFileLogCandidateOutcomes: [String: Int] = [:]
    package private(set) var firstImageFileLogNoMatchSnapshot: FileLogPatternSnapshot?
    package private(set) var executedSteps = 0
    var callDepthProbeMinimum: Int?
    package var restoredScopeProbe: RestoredScopeProbe?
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
    public private(set) var lastResult: ScriptValue?
    public internal(set) var stopReason: String?
    public internal(set) var regexMatchPatternDiagnostic: RegexMatchPatternDiagnostic?
    public private(set) var retryableResourceIssue: ResourceError?
    package private(set) var unboundScalarNameSHA256: String?
    package private(set) var unboundScalarLookupKind: String?
    package private(set) var unboundScalarLookupIndex: Int32?
    let researchStopDispatchSite: (source: String, lower: Int, upper: Int)? = {
        let env = ProcessInfo.processInfo.environment
        guard let source = env["MANGEKYOU_STOP_DISPATCH_SOURCE_SHA256"], source.utf8.count == 64,
              source.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let lower = Int(env["MANGEKYOU_STOP_DISPATCH_OFFSET_MIN"] ?? ""),
              let upper = Int(env["MANGEKYOU_STOP_DISPATCH_OFFSET_MAX"] ?? ""),
              lower >= 0, upper >= lower, upper - lower <= 4096 else { return nil }
        return (source, lower, upper)
    }()
    let researchStopDispatchScalarName: String? = {
        guard let name = ProcessInfo.processInfo.environment["MANGEKYOU_STOP_DISPATCH_SCALAR_NAME"],
              (1...64).contains(name.utf8.count),
              name.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                  (48...57).contains($0) || $0 == 95 }) else { return nil }
        return name
    }()
    var researchStopDispatchLastStep: Int?
    var researchStopDispatchEpisode = 0
    var researchStopDispatchRemaining = 0
    var researchSkipHandoffAuditCount = 0
    var researchSkipHandoffArmed = false
    var researchUnboundDiagnosticEnabled =
        ProcessInfo.processInfo.environment["MANGEKYOU_UNBOUND_SCALAR_DIAGNOSTIC"] == "1"
    let researchGeneratorTraceTarget: String? = {
        if ProcessInfo.processInfo.environment["MANGEKYOU_GENERATOR_TRACE_ALL"] == "1" { return "*" }
        guard let value = ProcessInfo.processInfo.environment["MANGEKYOU_GENERATOR_TRACE_SHA256"],
              value.utf8.count == 64, value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { return nil }
        return value
    }()
    var researchGeneratorTracked: [UInt64: Int64] = [:]
    var researchGeneratorFingerprints: [UInt64: String] = [:]
    var researchGeneratorEventCount = 0
    let researchGradientTraceEnabled = ProcessInfo.processInfo.environment["MANGEKYOU_GRADIENT_TRACE"] == "1"
    var researchGradientFingerprints: [UInt64: String] = [:]
    var researchGradientEventCount = 0
    var researchVisualDiscoveryFingerprint: String?
    var researchVisualDiscoveryFilterChecks: Set<String> = []
    var researchVisualDiscoveryEvents = 0
    let researchLabelReadTraceEnabled = ProcessInfo.processInfo.environment["MANGEKYOU_LABEL_READ_TRACE"] == "1"
    var researchLabelReadTraceCount = 0
    let researchLabelWriteTarget: String? = {
        guard let value = ProcessInfo.processInfo.environment["MANGEKYOU_LABEL_WRITE_TRACE_SHA256"],
              value.utf8.count == 64, value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
        else { return nil }
        return value
    }()
    var researchLabelWriteTraceCount = 0
    var researchUnboundDiagnosticSequence = 0
    var researchUnboundDiagnosticEmitted = 0
    var researchUnboundDiagnosticOmitted = 0
    var researchUnboundDiagnosticSummaryWritten = false
    public private(set) var pc: Int
    package private(set) var scriptStepFailure: ScriptStepFailure?
    private var macExceptionBackupTestFailure: (programSourceSHA256: String, programCounter: Int, reason: String)?
    private var macExceptionBackupAttempted = false
    var macExceptionBackupContinuation: MacExceptionBackupContinuation?
    // Live storage belongs to the machine. Instruction handlers work on ScriptStep until commit.
    var storage = ScriptStorage()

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
    var saveWriteHeaderVersion: Int32 = 10
    var verifiedDiskV11SHA256: String?
    var saveSources: [Data: (name: String, sha256: String, verifyHeader: Bool)] = [:]
    package var saveImageFilterValidator: (@Sendable (ScriptLocation, String) throws -> Void)?
    package var saveImageResourceIdentityValidator: (@Sendable (ScriptLocation) throws -> Void)?
    package var researchVideoSaveProfiles: [String: ResearchVideoSaveProfile] = [:]
    // Internal so the publication/refresh failure boundary can be fault-injected in tests.
    package var allowPrimarySave = false
    public var allowTemporaryLogCheckpoints = false
    public internal(set) var primarySaveRequest: PrimarySaveRequest?
    var saveWriteHandler: (@Sendable (String, [String], ScriptStorage, String?) throws -> SlotPublication)?
    struct SystemDataSaveTarget: Sendable {
        let name: String
        let headerTemplate: Data
        var sha256: String?
    }
    var systemDataSaveTarget: SystemDataSaveTarget?
    package internal(set) var lastSaveWriteIssue: String?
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
    public static let maximumSupportedSteps = 128_000_000

    /// Bound one host script slice on the strict natural route while retaining
    /// the cumulative maximumSteps hard limit.
    package static func boundedNaturalHostStepQuota(maximumSteps: Int, boundedNatural: Bool) -> Int {
        boundedNatural ? min(maximumSteps, 65_536) : maximumSteps
    }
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
        var failedPublication = false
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
    var pendingAlbumViewerKey: Int32?
    var pendingDialogueLogNavigation: DialogueLogNavigation?
    var pendingDialogueLogWheel: Int32?
    var barInputCallbackActive = false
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
            .map { max(1, $0.interval) - $0.elapsed }.min()
    }

    package var researchHasOnlyDispatchableActiveTimers: Bool {
        let active = storage.timers.values.filter(\.enabled)
        return !active.isEmpty && active.allSatisfy { timer in
            timer.callback != nil && timer.argument.isEmpty && (timer.interval > 0 || (storage.isTitle02 && timer.interval == 0)) &&
                timer.elapsed >= 0 && timer.elapsed < max(1, timer.interval)
        }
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
    var firstSlotDeletionNotice: FirstSlotDeletionNotice?
    var systemTaskResumeState: (phase: ScriptMachinePhase,
                                        clickWaitRemaining: Int32?, clickWaitInitial: Int32?)?
    var systemLoadRollback: (id: UUID, bindings: [Data: ScriptBinding], mask: Int32, outputMask: Int32, mode: Int32, nameSlots: [String])?

    public internal(set) var screenCaptureRequest: ScreenCaptureRequest?

    public internal(set) var textInputRequest: TextInputRequest?

    public internal(set) var soundPlaybackRequest: ScriptLocation?
    public internal(set) var soundPlaybackChannel: UInt64?
    public internal(set) var soundPlaybackPreservesPosition = false
    /// Only the host owning this exact earlier stream can supply a live
    /// envelope when a second-title restart replaces an active player.
    package internal(set) var replacedStreamStartStep: Int?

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
    let imageMemoLines: (@Sendable (ScriptLocation) -> [String]?)?
    let imageExtendedValues: (@Sendable (ScriptLocation) -> [Int: Int32]?)?
    let imageLayerFlags: (@Sendable (ScriptLocation, Int32) -> [UInt8]?)?
    let imageLayerClockAdvance: (@Sendable (ScriptLocation, Int32, [Int32], [Int32], Float)
        -> (times: [Int32], auxiliary: [Int32])?)?
    let imageLoader: (@Sendable (Data) throws -> (Int, Int, Int))?
    let saveTextureJPEGEncoder: (@Sendable (Data) throws -> Data)?
    var saveVisualJPEGCache: SaveVisualJPEGCache? = nil

    // The host opts in only when its fallback encoder is deterministic for identical bytes.
    package mutating func enableDeterministicSaveTextureCache() {
        saveVisualJPEGCache = SaveVisualJPEGCache()
    }

    public init(program: ScriptProgram, allowExperimental: Bool, entryLabel: String? = nil,
                entryArguments: [ScriptValue] = [], maximumSteps: Int = 10_000, maximumFrames: Int = 64, repository: ScriptRepository? = nil, configuration: ScriptTable? = nil,
                imageLoader: (@Sendable (Data) throws -> (Int, Int, Int))? = nil,
                imageMemberLookup: (@Sendable (ScriptLocation, String) throws -> (offset: Int, length: Int, sha256: String)?)? = nil,
                imageExtendedValues: (@Sendable (ScriptLocation) -> [Int: Int32]?)? = nil,
                imageMotionNames: (@Sendable (ScriptLocation) -> [String]?)? = nil,
                imageMemoLines: (@Sendable (ScriptLocation) -> [String]?)? = nil,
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
        self.imageMemoLines = imageMemoLines
        self.imageLayerFlags = imageLayerFlags
        self.imageLayerClockAdvance = imageLayerClockAdvance
        self.saveTextureJPEGEncoder = saveTextureJPEGEncoder
        storage.configuration = configuration
        storage.isTitle02 = configuration?.summary?.source.sourceSHA256 == SecondTitleProfile.configSHA256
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
        _ = try runSlice(stepQuota: stepQuota, stopAtCapture: false)
    }

    // Only a live compositor needs to observe the outgoing scene before
    // the following script instructions mutate it. Do not add a VM phase,
    // consume a wait or change the normal replay/CLI execution boundary.
    mutating func runSlice(stepQuota: Int, stopAtCapture: Bool) throws -> ScriptLocation? {
        guard (1...Self.maximumSupportedSteps).contains(stepQuota) else { throw ResourceError.rejected("invalid_step_quota") }
        let clock = ContinuousClock(), started = ContinuousClock.now
        let initialProviderWait = repository?.resourceProviderWait ?? .zero
        for _ in 0..<stepQuota {
            if phase != .ready { return nil }
            if Task.isCancelled { stopReason = "machine_cancelled"; phase = .stopped; return nil }
            let providerWait = max(.zero, (repository?.resourceProviderWait ?? .zero) - initialProviderWait)
            // A caller can schedule another slice after bounded archive reads.
            if providerWait >= .seconds(180) { return nil }
            if started.duration(to: clock.now) - providerWait >= .seconds(30) {
                stopReason = "machine_time_limit"; phase = .stopped; return nil
            }
            let committed = step()
            if stopAtCapture, let committed, committed.command == "c",
               committed.action == "effect_capture_request_candidate" || committed.action == "effect_black_fill_candidate" {
                return committed.location
            }
        }
        return nil
    }

    /// Research-only continuation for a verified non-interactive helper that
    /// reaches a host wait without installing a stop callback.
    package mutating func resumeResearchSystemScriptWithoutInput() throws {
        guard phase == .waitingForEvent, stopCallback == nil else {
            throw ResourceError.rejected("research_system_script_resume_requires_callbackless_wait")
        }
        phase = .ready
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
                   target: ScriptLocation? = nil, skipped: ScriptSkippedSpan? = nil, resultType: String? = nil,
                   resource: ScriptLocation? = nil) -> ScriptTrace {
            ScriptTrace(sequence: executedSteps+1,location: record.location,recordType: record.kind,command: safeCommand,
                commandSHA256: traceCommand?.sha256,status: status,action: action,reason: reason,
                target: target,callDepth: storage.frames.count,skipped: skipped,resultType: resultType,resource: resource)
        }
        guard executedSteps < maximumSteps else { stopReason = "machine_total_step_limit"; phase = .stopped; return nil }
        let bindingTraceOperation = researchUnboundBindingOperation(for: record)
        let bindingTraceBefore = bindingTraceOperation == nil
            ? nil : researchUnboundBindingState(in: storage)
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
                recordTrace(item)
                return item
            }
        }
        let skipHandoffBefore = researchSkipHandoffShouldTraceRecord(record)
            ? researchSkipHandoffRecordSnapshot() : nil
        let activeStreamsBefore = storage.activeStreamMask
        pendingModuleCandidates = []
        var step = ScriptStep(record: record, storage: storage, repository: repository,
                              nextProgram: program, next: pc + 1)
        do {
            try executeRecord(&step, safeCommand: safeCommand)
            try updateLabelProgress(&step)
            try publishSaveOperations(&step)
            recordResearchGeneratorTransition(record: record, candidate: step.storage)
            recordResearchGradientTransition(record: record, candidate: step.storage)
            recordResearchFileLogAudit(step)
            if step.action == "file_log_initialize_candidate" || step.action == "file_log_path_candidate" ||
                step.action == "file_log_lock_candidate" || step.action == "file_log_path_remove_candidate" {
                recordFileLogLifecycle(step.action, state: step.storage, location: record.location)
            }
            commit(step, activeStreamsBefore: activeStreamsBefore)
            if let skipHandoffBefore {
                recordResearchSkipHandoff("script_step_committed", before: skipHandoffBefore,
                    details: ["action": step.action, "location": researchSkipHandoffLocation(record.location)])
            }
            commitResearchLineLogEvents(step.researchLineLogLineageEvents, committed: true)
            let item = trace(.inferred,step.action,target: step.target,skipped: step.skip,resultType: step.result?.typeName,resource: step.resourceLocation)
            recordTrace(item)
            if let bindingTraceOperation, let bindingTraceBefore {
                recordResearchUnboundBindingTransition(record: record, operation: bindingTraceOperation,
                    before: bindingTraceBefore, after: researchUnboundBindingState(in: storage), outcome: "committed")
            }
            return item
        } catch {
            let failureTraceReason = recordFailure(error, step: &step)
            if let skipHandoffBefore {
                recordResearchSkipHandoff("script_step_failed", before: skipHandoffBefore,
                    details: ["reason": failureTraceReason, "location": researchSkipHandoffLocation(record.location)])
            }
            commitResearchLineLogEvents(step.researchLineLogLineageEvents, committed: false,
                                        failure: failureTraceReason)
            let item = trace(.unsupported,"stop",reason: failureTraceReason,resource: step.resourceLocation)
            recordTrace(item)
            if let bindingTraceOperation, let bindingTraceBefore {
                recordResearchUnboundBindingTransition(record: record, operation: bindingTraceOperation,
                    before: bindingTraceBefore, after: researchUnboundBindingState(in: storage), outcome: "failed")
            }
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
                let usesSaveData = step.storage.frames.last?.tableScope == [ScriptStorage.saveDataHandle] &&
                    (command == "l" || command == "s" ||
                     (command == "d" && permitsFirstSlotDeletion(at: record.location)))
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
            if restoredScopeProbe != nil {
                let scope = command == "scp" ? step.storage.frames.last?.tableScope : storage.frames.last?.tableScope
                if let scope, scope.count == 1 {
                    restoredScopeProbe?.record(scope[0], command: command, action: step.action, location: record.location)
                }
            }
        default: throw ResourceError.rejected("unsupported_record_\(record.kind.rawValue)")
        }
    }

    private mutating func commit(_ step: ScriptStep, activeStreamsBefore: UInt32) {
        let record = step.record
        storage = step.storage
        repository = step.repository
        transferControl(to: step.nextProgram, at: step.next)
        pendingModuleCandidates = []
        callDepthProbeMinimum = min(callDepthProbeMinimum ?? storage.frames.count, storage.frames.count)
        let activeStreamsAfter = storage.activeStreamMask
        if activeStreamsBefore != activeStreamsAfter || step.swappedStreamHandles != nil {
            if streamChannelTransitions.count < 256 {
                func indices(_ mask: UInt32) -> [Int32] {
                    (0..<ScriptStorage.streamChannelCount).filter { mask & (UInt32(1) << UInt32($0)) != 0 }
                }
                streamChannelTransitions.append(.init(step: executedSteps + 1, location: record.location,
                    action: step.action, before: indices(activeStreamsBefore), after: indices(activeStreamsAfter),
                    swappedHandles: step.swappedStreamHandles))
            } else {
                streamChannelTransitionsOmitted += 1
            }
        }
        if let labelHistoryReadOutcome = step.labelHistoryReadOutcome {
            labelHistoryReadOutcomes[String(labelHistoryReadOutcome), default: 0] += 1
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
           let lookup = resourceError.unboundNameLookup {
            unboundScalarNameSHA256 = lookup.nameSHA256
            unboundScalarLookupKind = lookup.kind
            unboundScalarLookupIndex = lookup.index
            recordResearchUnboundDiagnosticEvent([
                "event": "instruction_lookup_failure",
                "lookupKind": lookup.kind,
                "index": lookup.index.map { $0 as Any } ?? NSNull(),
                "nameSHA256": lookup.nameSHA256,
                "sourceFile": record.location.sourceFile,
                "sourceSHA256": record.location.sourceSHA256,
                "lineNumber": record.location.lineNumber,
                "byteOffset": record.location.byteOffset,
                "commandSHA256": Data(asciiLower(raw ?? "").utf8).sha256Hex,
                "callDepth": storage.frames.count,
                "scopeHandles": storage.frames.last?.tableScope ?? []
            ])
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

    private mutating func recordTrace(_ item: ScriptTrace) {
        executedSteps += 1
        recordResearchStopDispatchStep(item)
        // A continuation can outlive the compact trace window.
        if item.status == .inferred && item.action == "engine_field_98_write_candidate" {
            lastClockResetTrace = item
        }
        if item.action == "draw_request_candidate" { lastDrawRequestSequence = item.sequence }
        if let source = coverageSourceFile, item.status == .inferred,
           item.location.sourceFile == source,
           item.recordType == .command || item.recordType == .label ||
            item.recordType == .lineTag || item.recordType == .include {
            if var entry = sourceCoverage[item.location] {
                entry.lastStep = item.sequence
                entry.executions += 1
                sourceCoverage[item.location] = entry
            } else if sourceCoverage.count < 4096 {
                sourceCoverage[item.location] = ScriptSourceCoverageEntry(location: item.location,
                    recordType: item.recordType, firstStep: item.sequence, lastStep: item.sequence, executions: 1)
            } else {
                sourceCoverageTruncated = true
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

}
