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
    package var allowResearchVideoImageDimensions = false
    package private(set) var labelHistoryReadOutcomes: [String: Int] = [:]
    package private(set) var researchUnreadLabelQueries: [ResearchUnreadLabelQuery] = []
    package private(set) var researchUnreadLabelQueriesTruncated = false
    package var allowLabelProgressCandidate = false
    package var allowResearchSkipFrameCandidate = false
    package var useFifthTitlePlacementSampling = false
    package var researchSnowWindowLiveLayerClockCandidate = false
    package var researchSnowImageFilterChainCandidate = false
    package internal(set) var researchSkipFrameSamples = 0
    package internal(set) var researchPlacementConflict: ResearchPlacementConflict?
    package var allowResearchSkipTimeCandidate = false
    var usesLiveDialogueSkipClock = false

    package var researchSkipFrameStateDiagnostic: String {
        let linkedPrimary = storage.linkedPrimaryPlayMode.map(String.init) ?? "nil"
        let skipFlag = storage.researchSystemSkip.map(String.init) ?? "nil"
        return "systemPlayMode=\(storage.systemPlayMode),linkedPrimaryPlayMode=\(linkedPrimary)," +
            "allowResearchSkipFrameCandidate=\(allowResearchSkipFrameCandidate)," +
            "researchSystemSkip=\(skipFlag),usesLiveDialogueSkipClock=\(usesLiveDialogueSkipClock)"
    }

    package var researchStopAtDrawBoundary = false
    package var researchStopAtDrawBoundaryForImageFileLogCandidate = false
    package var researchSkipReadCandidate = false
    package var researchPendingDrawCount: Int32? { storage.drawRequestCount }
    package internal(set) var researchDrawZeroClockFrames = 0
    package internal(set) var researchWaitZeroClockFrames = 0
    package var researchZeroWaitClockPending: Bool {
        (researchStopAtDrawBoundary || storage.researchSkipTime > 0) && (storage.engineField98 ?? 0) > 0
    }
    package var researchFiniteWaitZeroClockPending: Bool {
        phase == .waiting && (clickWaitRemaining ?? -1) >= 0 && (storage.engineField98 ?? 0) > 0
    }
    package var pendingResearchSkipTime: Int32 { storage.researchSkipTime }
    package internal(set) var researchSkipTimeConsumed: Int64 = 0
    package internal(set) var lastResearchSkipTimeAccumulation: String?
    package internal(set) var lastResearchSkipTimeCandidateEnable: String?
    package internal(set) var systemTaskExitClockResetCandidate: SystemTaskExitClockResetCandidate?
    package internal(set) var labelProgressCandidateOutcomes: [String: Int] = [:]
    package internal(set) var labelProgressReturnOutcomes: [String: Int] = [:]
    package internal(set) var labelProgressFirstContexts: [String: LabelProgressContext] = [:]
    package var allowImageFileLogCandidate = false
    package var imageFileLogDiagnosticTargetKeySHA256s: Set<String> = []
    package private(set) var imageFileLogDiagnosticEvents: [ImageFileLogDiagnosticEvent] = []
    package private(set) var imageFileLogDiagnosticEventsOmitted = 0
    package private(set) var imageFileLogDiagnosticBindingGenerations: [UInt64: Int] = [:]
    package private(set) var imageFileLogDiagnosticTrackedHandles: Set<UInt64> = []
    package private(set) var imageFileLogDiagnosticFilterTransitions: [ImageFileLogFilterTransition] = []
    package private(set) var imageFileLogDiagnosticFilterTransitionsOmitted = 0
    package private(set) var imageFileLogPostClearCandidate: ImageFileLogPostClearCandidate?
    package static let maximumImageFileLogDiagnosticEvents = 64

    package func nextImageFileLogDiagnosticBindingGeneration(for handle: UInt64) -> Int {
        let current = imageFileLogDiagnosticBindingGenerations[handle] ?? 0
        return current == Int.max ? Int.max : current + 1
    }
    package var allowAudioFileLogCandidate = false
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
    public private(set) var lastResult: ScriptValue?
    public internal(set) var stopReason: String?
    public internal(set) var regexMatchPatternDiagnostic: RegexMatchPatternDiagnostic?
    public private(set) var retryableResourceIssue: ResourceError?
    package private(set) var unboundScalarNameSHA256: String?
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
    var saveSources: [Data: (name: String, sha256: String, verifyHeader: Bool)] = [:]
    package var saveImageFilterValidator: (@Sendable (ScriptLocation, String) throws -> Void)?
    package var researchVideoSaveProfiles: [String: ResearchVideoSaveProfile] = [:]
    // Internal so the publication/refresh failure boundary can be fault-injected in tests.
    package var allowPrimarySave = false
    public var allowTemporaryLogCheckpoints = false
    package internal(set) var primarySaveRequest: PrimarySaveRequest?
    var saveWriteHandler: (@Sendable (String, [String], ScriptStorage, String?) throws -> SlotPublication)?
    struct SystemDataSaveTarget: Sendable {
        let name: String
        let headerTemplate: Data
        var sha256: String?
    }
    var systemDataSaveTarget: SystemDataSaveTarget?
    package internal(set) var lastSaveWriteIssue: String?
    package internal(set) var lastSlotPublicationDiagnostic: SlotPublicationDiagnostic?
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
            .map { $0.interval - $0.elapsed }.min()
    }

    // Mac playback tracks acknowledged dialogue separately from the original
    // reader's inferred label-log key mapping.
    var observedReadDialogueKeys: Set<String> = []

    var cleanShutdownInProgress = false
    package var allowTitleQuit = false
    package internal(set) var titleQuitShutdownRequested = false
    package internal(set) var researchConfirmedTitleQuitCancellation = false

    public internal(set) var moviePlaybackRequest: MoviePlaybackRequest?

    public internal(set) var systemTaskRequest: SystemTaskRequest?
    public internal(set) var systemTaskExitRequested = false
    var systemTaskEntryLabel: String?
    var allowsLinkedTitleReset = false
    public internal(set) var linkedTitleResetRequested = false
    var systemLoadTaskID: UUID?
    package var retainExperimentalSaveCandidate = false
    package var researchConfirmedQuickLoadCancel = false
    package var researchQuickLoadMissingSlotExitCandidate = false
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

    public internal(set) var textInputRequest: TextInputRequest?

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
            let item = trace(.inferred,step.action,target: step.target,skipped: step.skip,resultType: step.result?.typeName,resource: step.resourceLocation)
            recordTrace(item)
            return item
        } catch {
            let failureTraceReason = recordFailure(error, step: &step)
            let item = trace(.unsupported,"stop",reason: failureTraceReason,resource: step.resourceLocation)
            recordTrace(item)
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
            let command = record.dispatchToken(raw)
            if step.storage.selectsPrimaryScriptSource, step.storage.linkedPrimaryPlayMode != nil {
                // 0x6cb45c returns the current instance when its +0xc8 parent is nil;
                // a standalone machine therefore has no cross-instance routing here.
                let selectsSystem = command == "scp" && record.fields.count == 1 &&
                    asciiLower(record.fields[0].raw) == "sys"
                let usesSystem = (command == "p" || command == "?p" || command == "n2" ||
                                  command == "tz" || command == "?fcs" || command == "?lk") &&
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
        storage = step.storage
        repository = step.repository
        transferControl(to: step.nextProgram, at: step.next)
        pendingModuleCandidates = []
        if step.researchStopAtDrawBoundaryAfterTargetFileLog { researchStopAtDrawBoundary = true }
        if allowImageFileLogCandidate, !imageFileLogDiagnosticTargetKeySHA256s.isEmpty,
           let handle = step.imageFileLogDiagnosticBindingHandle {
            imageFileLogDiagnosticBindingGenerations[handle] = nextImageFileLogDiagnosticBindingGeneration(for: handle)
        }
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
        if let diagnostic = step.imageFileLogDiagnostic {
            if let handle = diagnostic.objectHandle { imageFileLogDiagnosticTrackedHandles.insert(handle) }
            if imageFileLogDiagnosticEvents.count < Self.maximumImageFileLogDiagnosticEvents {
                imageFileLogDiagnosticEvents.append(diagnostic)
            } else if imageFileLogDiagnosticEventsOmitted < Int.max {
                imageFileLogDiagnosticEventsOmitted += 1
            }
        }
        if let transition = step.imageFileLogFilterTransition {
            if imageFileLogDiagnosticFilterTransitions.count < Self.maximumImageFileLogDiagnosticEvents {
                imageFileLogDiagnosticFilterTransitions.append(transition)
            } else if imageFileLogDiagnosticFilterTransitionsOmitted < Int.max {
                imageFileLogDiagnosticFilterTransitionsOmitted += 1
            }
            if transition.clearedAllOverrides, imageFileLogPostClearCandidate == nil {
                imageFileLogPostClearCandidate = .init(step: transition.step,
                    sourceLocation: transition.sourceLocation, callerLocations: transition.callerLocations,
                    objectHandle: transition.objectHandle, bindingGeneration: transition.bindingGeneration,
                    resourceSHA256: transition.resourceSHA256, resourceSourceSHA256: transition.resourceSourceSHA256)
            }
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

    private mutating func recordTrace(_ item: ScriptTrace) {
        executedSteps += 1
        if let source = coverageSourceFile, item.status == .inferred,
           item.location.sourceFile == source, item.recordType == .command || item.recordType == .label {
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
