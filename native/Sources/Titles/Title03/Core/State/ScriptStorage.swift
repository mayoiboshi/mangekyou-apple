import Foundation

package struct Title03LocalResearchCheckpointMenuSlot: Sendable {
    package let menuName: String
    package let fileName: String
    package let sha256: String
    package let resumeLocation: ScriptLocation
}

struct ScriptBinding: Sendable {
    var elements: [ScriptValue]
    var explicitArray = false
    var first: ScriptValue { elements[0] }
}

struct ScriptFrame: Sendable {
    struct SavedResultScalars: Sendable {
        let integers: [Int32]
        let strings: [String]
        var click: Int32? = nil
        var stop: Int32? = nil
        var buttonInts: [Int32] = []
        var buttonStrings: [String] = []
        var subInts: [Int32] = []
        var subStrings: [String] = []
    }
    var savedReturnScalars: SavedResultScalars? = nil
    let returnIndex: Int?
    var returnProgram: ScriptProgram?
    var entryLabel: String?
    var locals: [Data: ScriptBinding] = [:]
    var controls: [Int] = []
    var ifConditions: [Int: Int32] = [:]
    var tableScope: [UInt64] = []
    var parameterCount: Int32?
    var integerParameters: [Int32]?
    var objectParameterNames: [Data: UInt64] = [:]
    var stringParameters: [String]?
    var objectAliases: Set<Data> = []
    var objectAliasReferences: [Data: [String?]] = [:]
    var forPlans: [Int: ScriptForPlan] = [:]
    // Set only for locally constructed text/sound/line-tag prefix calls.
    var completedLineReturnCandidate = false
}

/// Explicit experimental storage profile; does not reproduce native object ownership/ABI.
struct ScriptStorage: Sendable {
    var visualTicks: Int64 = 0
    var drawRequestCount: Int32?
    static let cameraHandle = UInt64.max-8
    private static let cameraName = Data("camex".utf8)
    var cameraGeneratorFilterRequests: [String] = []
    var cameraGeneratorFilterStates: [GeneratorRequest?] = []
    var cameraGeneratorRequests: [Int32: GeneratorRequest] = [:]
    // The native process fills this 1024-entry BSS table from its startup RNG.
    // Generate it lazily and retain it across value snapshots of this machine.
    var nativeTGeneratorRandomTable: [UInt32]? = nil

    var cameraPlacementRequest: CameraPlacementRequest?
    var cameraEasingState = CameraEasingState()
    var cameraColorState = CameraColorState()
    // FUN_0051e798 initializes the shared camera object before script commands.
    var cameraMotion: (mode: Int32, strength: Int32)? = (mode: 1, strength: 100)
    var cameraBlendMode: Int32? = 0
    var cameraTextureFilter: UInt8 = 0
    var cameraTextureFilterKnown = true
    var cameraPriorities: (lower: Int32, upper: Int32)? = (lower: -2000, upper: 999)
    var cameraInitialized = false
    static let replacementHandle = UInt64.max-7
    private static let replacementName = Data("rep".utf8)
    var exceptTextPrefix: String?
    var noWordLineText: String?
    var replacementOrder: [Data] = []
    var replacementRules: [Data: ReplacementRule] = [:]

    static let nullHandle = UInt64.max-6
    var voiceActorAliases: [[String]]?
    static let configHandle: UInt64 = 0
    static let inputHandle = UInt64.max-5
    private static let inputName = Data("inp".utf8)
    static let soundHandle = UInt64.max-4
    private static let soundName = Data("snd".utf8)
    private static let directSoundName = Data("dsnd".utf8)
    // A bounded candidate for the observed game configuration, not a claim
    // that every native configuration has sixteen channels.
    private static let directSoundBase = UInt64.max - 2048
    static func isDirectSoundHandle(_ handle: UInt64) -> Bool {
        handle <= directSoundBase && handle >= directSoundBase - 15
    }
    var directSoundChannels: [UInt64: DirectSoundChannel] = [:]
    var directSoundChannelCount: Int32 = 16
    var title03InitialCursor: SaveLegacyScenePair.InitialCursor?
    static func directSoundIndex(_ handle: UInt64) -> Int32? {
        guard isDirectSoundHandle(handle) else { return nil }
        return Int32(directSoundBase - handle)
    }
    static func directSoundHandle(_ index: Int) -> UInt64 {
        directSoundBase - UInt64(index)
    }
    var soundChannels: [UInt64: SoundChannel] = [:]
    // Keep transient changes visible even when a later instruction clears the
    // filter before the host gets control back.
    var activeStreamFilterApplicationUnverified = false
    // Records outside the saved bank have no reconstructed string state.
    var unknownStreamFieldsOnRestore = false

    var title03GraphicsKnown = false
    var title03PresentationAtRest = false
    static let effectHandle = UInt64.max-3
    private static let effectName = Data("eff".utf8)
    // Requested solid-color transition for the headless scene.
    var effectBackgroundColor: UInt32?
    var effectFillColor: UInt32?
    var effectCapturePriority: Int32?
    var effectField5F: UInt8?
    var fadeInMode: Int32?
    var fadeInDuration: Int32?
    var fadeInStartTick: Int64?
    var fadeInPriority: Int32?
    var fadeInAnimation: ScriptLocation?
    var fadeInRule: (resource: ScriptLocation, power: Int32)?
    var fadeTransform: [Int32]?
    var fadeTiming: (mode: UInt8, power: Int32)?
    static let mathHandle = UInt64.max-46
    private static let mathName = Data("math".utf8)
    static let miscHandle = UInt64.max-43
    private static let miscName = Data("misc".utf8)
    static let dialogueLogHandle = UInt64.max-42
    private static let dialogueLogName = Data("log".utf8)
    var dialogueLogEntries: [DialogueLogEntry] = []
    var dialogueLogBytes = 0

    static let lineLogHandle = UInt64.max-41
    private static let lineLogName = Data("llog".utf8)
    var lineLogValues: [Data: Int32] = [:]
    var importedLabelHistory = false
    // TLabelLog's allocation path zero-initializes the instance; its
    // constructor only assigns the backend pointer (0x405704, 0x5b15fc).
    var lineLogLockTag: UInt8? = 0
    static let fileLogHandle = UInt64.max-40
    private static let fileLogName = Data("flog".utf8)
    // Registered by the shipped executable as native type 0x1d; this host
    // handle only gives the observed built-in name a stable object identity.
    // Member commands and native dialog behavior remain unsupported.
    static let dialogHandle = UInt64.max-39
    private static let dialogName = Data("dlgs".utf8)
    var fileLogPaths: [String] = []
    var legacyFileLogPathSlots: [String]?
    var fileLogValues: [Data: Int32] = [:]
    var fileLogLocked: Bool?

    var timers: [UInt64: TimerObject] = [:]
    var systemReleaseArgument = ""
    var restoredSystemSkip: Bool?
    // Opt-in, frame-sampled candidate; nil means no eligible frame was sampled.
    var researchSystemSkip: Bool?
    var researchSkipTime: Int32 = 0
    var systemPlayMode: Int32 = 0
    var systemInputMask: Int32 = 0xffffff
    var linkedPrimaryInputMask: Int32?
    var systemOutputMask: Int32 = 0xffffff
    var linkedPrimaryOutputMask: Int32?
    var selectsPrimaryScriptSource = false
    var linkedPrimaryPlayMode: Int32?
    var formCloseSaveFilename = ""
    var linkedPrimaryFormCloseSaveFilename: String?
    var systemAutoPlayValue: Int32 = 0
    static let systemHandle = UInt64.max-2
    private static let systemName = Data("sys".utf8)
    private static let soundEffectTypeName = Data("_stse".utf8)
    private static let linearMotionName = Data("_mmlinear".utf8)
    private static let outQuartName = Data("_mmoutquart".utf8)
    private static let saveLockName = Data("_lksave".utf8)
    private static let loadLockName = Data("_lkload".utf8)
    private static let skipLockName = Data("_lkskip".utf8)
    private static let autoLockName = Data("_lkauto".utf8)
    private static let screenLockName = Data("_lkscreen".utf8)
    var systemNameSlots = Array(repeating: "", count: 7)
    var serializedMemoryCheckpoints: [SaveEngineState.MemoryCheckpoint] = []

    var thumbnailPriorities: (Int32, Int32)?
    // V5 stores the native ANSI bytes. Empty bytes clear the registration.
    var systemFrameEventName: Data?
    // The reset at 0x6aef06 clears both fields, then 0x6aef33 sets only the main lock.
    var systemLockMask: Int32 = 0x0fff_ffff
    var systemCustomLockMask: Int32 = 0
    // The zero command writes this engine field; its downstream effect is unresolved.
    var engineField98: Int32?
    // A host clock advanced after zero without modelling the native reset.
    var researchZeroClockHistoryUncertain = false
    static let systemKeyHandle = UInt64.max-1
    private static let systemKeyName = Data("skey".utf8)
    var mouseGestureMode: Int32?
    var swipeSettings: (mode: Int32, option: Int32)?
    struct SystemKeyBinding: Sendable {
        let name: String
        let target: String?
        var legacyNumericText = "0"
        var legacyExtraText = ""
    }
    var systemKeyEnabled: Bool?
    var systemKeyBindings: [Int32: SystemKeyBinding] = [:]
    // The V5 key writer visits its registration list in insertion order.
    var title03SystemKeyOrder: [Int32]?
    static let temporaryDataHandle = UInt64.max-44
    static let memoryDataHandle = UInt64.max-45
    private static let memoryDataName = Data("mdat".utf8)
    private static let temporaryDataName = Data("tdat".utf8)
    static let saveDataHandle = UInt64.max
    private static let configName = Data("cfg".utf8)
    private static let saveDataName = Data("dat".utf8)
    // Read-only slot names admitted by the host for this session.
    var sessionSaveNames: Set<Data> = []
    var sessionSaveMetadata: [Data: (strings: [String], time: DateComponents?)] = [:]
    var sessionSaveThumbnails: [Data: ScriptLocation] = [:]
    var localResearchCheckpointMenuSlots: [Data: Title03LocalResearchCheckpointMenuSlot] = [:]
    var selectedLocalResearchCheckpointMenuSlot: Data?
    var confirmedLocalResearchCheckpointMenuSlot: Data?
    var localResearchCheckpointMenuAnswer: Bool?

    var globalObjectAliases: Set<Data> = []
    // Preserve only reference text explicitly supplied at assignment. A nil
    // entry means the object was assigned by handle and its spelling is unknown.
    var globalAliasReferences: [Data: [String?]] = [:]
    // Recorded only when an executed gvar obj[index] declaration has one slot.
    // V5 does not serialize this singleton-array bit on alias records.
    var legacySingletonGlobalObjectAliasArrayDeclarations: [Data: ScriptLocation] = [:]
    var system: [Data: ScriptBinding] = [:]
    // Local adapters for TScriptRoutineResult fields, not declarations from a system-data table.
    var transientButtonResultNames: Set<Data> = []
    var configuration: ScriptTable?
    var fontOverrides: [String: ScriptValue] = [:]
    var configMessageOverrides: [String: Int32] = [:]
    var configDisplayOverrides: [String: Int32] = [:]
    var configDisplayNeedsHostUpdate = false
    var configDisplayRefreshRequested = false
    var configDisplayRevision: UInt64 = 0
    var configDisplayHostApplied = false
    var configDisplayHostAppliedKeys: Set<String> = []
    var configMessageAlphaNeedsRendering = false
    var actorVolumeOverrides: [Int32: Int32] = [:]
    var actorMuteOverrides: [Int32: Int32] = [:]
    var researchExpectedActorAliasSHA256: String?

    var configVoiceValues: [Int32: Int32] = [:]
    var configVoiceModes: [Int32: Int32] = [:]

    var global: [Data: ScriptBinding] = [:]
    var deletedGlobalBindings: Set<Data> = []
    var frames: [ScriptFrame] = [ScriptFrame(returnIndex: nil)]
    var tables: [UInt64: ScriptTable] = [:]
    var lists: [UInt64: ScriptStringList] = [:]
    var localRestoreTextObjectPreviewSources: [String: Data] = [:]
    // v5 stores the owned object's evaluated instance name in each routine
    // scope slot. Only scalar declarations have an established name here;
    // indexed declarations retain an unresolved base so collisions fail closed.
    var legacyObjectInstanceNamesByHandle: [UInt64: String] = [:]
    var legacyUnresolvedInstanceBasesByHandle: [UInt64: Data] = [:]
    struct LegacyArrayOwnerNameCandidate: Sendable {
        let baseName: String
        let contextIndex: Int32
        let elementIndex: Int32
        let status: EvidenceStatus = .inferred

        var serializedName: String { "\(contextIndex)_\(baseName),\(elementIndex)" }
    }
    // FUN_00531f74 constructs indexed owner names from a context, base name,
    // and element index. The global context value is not available in the
    // current CLI state, so global arrays retain this explicit inferred candidate.
    var legacyArrayOwnerNameCandidatesByHandle: [UInt64: LegacyArrayOwnerNameCandidate] = [:]
    var placementTransitions: [UInt64: PlacementTransition] = [:]

    var movies: [UInt64: MovieObject] = [:]
    var bars: [UInt64: BarObject] = [:]
    var visualObjectTypes: [UInt64: String] = [:]
    var visualAnchorNames: [UInt64: String] = [:]

    // Shared objd base word at native +0x14. Image pri/?pri use this field.
    var savedObjectBaseWords: [UInt64: Int32] = [:]
    var buttons: Set<UInt64> = []
    var messages: [UInt64: MessageObject] = [:]
    var buttonUserStrings: [UInt64: [Int: String]] = [:]
    var buttonScriptTargets: [UInt64: String] = [:]
    var buttonVolumeType: [UInt64: Int32] = [:]
    var buttonResourceNames: [UInt64: String] = [:]
    var buttonLegacySerializedResourceNames: [UInt64: String] = [:]
    var buttonResourceNameSources: [UInt64: String] = [:]
    var buttonDrawGates: [UInt64: Bool] = [:]
    static let title03ButtonTailByteCount = 0x84
    static let title03ButtonClickCountdownOffset = 2
    static let title03ButtonClickCountdownStart: UInt8 = 4
    var buttonLegacyClickCountdowns: [UInt64: UInt8] = [:]
    var buttonLegacyTailUnknown: Set<UInt64> = []
    var enabledButtons: Set<UInt64> = []
    var buttonInputMasks: [UInt64: Int32] = [:]
    var buttonOutputMasks: [UInt64: Int32] = [:]
    var buttonLocks: [UInt64: UInt8] = [:]
    // Older saved button records have not been mapped to these state bytes.
    var unknownSavedButtonLocks: Set<UInt64> = []
    var unknownSavedButtonChecks: Set<UInt64> = []

    var buttonResourceMemberCounts: [UInt64: Int] = [:]
    var buttonHasExtendedContainerMetadata: Set<UInt64> = []
    var buttonSelectedMembers: [UInt64: Int32] = [:]
    var buttonMotionStartTicks: [UInt64: Int64] = [:]
    var buttonLayerAuxiliaryFlags: [UInt64: [UInt8]] = [:]
    var buttonSavedLayerTimeSnapshots: [UInt64: ImageObject.SavedLayerTimeSnapshot] = [:]
    var buttonActionSelectionUnknown: Set<UInt64> = []

    /// Hashes global object-binding names that contain one button handle, without
    /// exposing the script names in private availability reports.
    func globalObjectOwnerKeySHA256s(for handle: UInt64) -> [String] {
        global.compactMap { key, binding in
            let ownsHandle = binding.elements.contains { value in
                if case .object(let candidate) = value { return candidate == handle }
                return false
            }
            return ownsHandle ? key.sha256Hex : nil
        }.sorted()
    }

    func scriptObjectArrayCount(_ raw: String) throws -> Int32 {
        let key = Data(asciiLower(raw).utf8)
        guard let binding = frames.last?.locals[key] ?? global[key] else {
            throw ResourceError.rejected("garr_requires_supported_object_array")
        }
        let isButtonArray = binding.elements.allSatisfy {
            if case .object(let handle) = $0 { return buttons.contains(handle) }; return false
        }
        let isMessageArray = binding.elements.allSatisfy {
            if case .object(let handle) = $0 { return messages[handle] != nil }; return false
        }
        guard isButtonArray || isMessageArray else { throw ResourceError.rejected("garr_requires_supported_object_array") }
        return Int32(binding.elements.count)
    }
    var buttonUserIntegers: [UInt64: [Int: Int32]] = [:]
    var buttonText: [UInt64: MessageObject] = [:]
    var drawableRectangles: [UInt64: [Int32]] = [:]
    var buttonExtendedScalarValues: [UInt64: [Int: Int32]] = [:]
    var buttonTextBounds: [UInt64: [Int32]] = [:]
    var unknownSavedButtonText: Set<UInt64> = []
    var savedButtonTextOpaque: [UInt64: SavedButtonTextOpaque] = [:]
    var dirtySavedButtonText: Set<UInt64> = []
    var buttonCheckVisual: [UInt64: UInt8] = [:]
    var buttonMI: Set<UInt64> = []
    var buttonTabOrder: [UInt64: Int32] = [:]
    // Native `sp` writes image object +0xbfd/+0xc01, not placement scale.
    var buttonSP: [UInt64: [Int32]] = [:]
    var savedButtonPlacementScale: [UInt64: SIMD2<Int32>] = [:]
    var buttonMotion: [UInt64: MotionSettings] = [:]
    var buttonPlacement: [UInt64: [Int32]] = [:]
    var buttonSounds: [UInt64: [Int32: ScriptLocation]] = [:]
    var buttonSoundNames: [UInt64: [Int32: String]] = [:]
    var buttonSoundNameSources: [UInt64: [Int32: String]] = [:]
    var buttonLegacySerializedSoundNames: [UInt64: [Int32: String]] = [:]
    var buttonImages: [UInt64: [Int32: ScriptLocation]] = [:]
    var buttonImageNames: [UInt64: [Int32: String]] = [:]
    var buttonResources: [UInt64: ScriptLocation] = [:]
    var images: [UInt64: ImageObject] = [:]
    var savedTextureData: [ScriptLocation: Data] = [:]
    private var nextObject: UInt64 = 1

    private static let indexedSoundBase = UInt64.max - 1024
    // Bounded candidate for the 32-channel configuration used by the
    // observed replay cleanup; other configurations remain unverified.
    package static let streamChannelCount: Int32 = 32

    static func isStreamHandle(_ handle: UInt64) -> Bool {
        streamChannelIndex(handle) != nil
    }

    static func streamChannelIndex(_ handle: UInt64) -> Int32? {
        if handle == soundHandle { return 0 }
        guard handle < indexedSoundBase,
              handle >= indexedSoundBase - UInt64(streamChannelCount - 1) else { return nil }
        return Int32(indexedSoundBase - handle)
    }

    var resultStopInt: Int32?

    func read(_ raw: String) throws -> ScriptValue {
        if asciiLower(raw) == "resultstopint", let resultStopInt { return .integer(resultStopInt) }
        let name = Data(asciiLower(raw).utf8)
        if name == Data("paramcount".utf8), let count = frames.last?.parameterCount {
            return .integer(count)
        }
        if name == Data("null".utf8) { return .object(Self.nullHandle) }
        // The original registers this string at 0x6bd007.
        if name == Data("#quot".utf8) { return .string("\"") }
        // 0x6bca4c registers the name of the current script thread.
        if name == Data("selfthreadname".utf8) { return .string(linkedPrimaryPlayMode == nil ? "game" : "system") }
        if name == Self.cameraName { return .object(Self.cameraHandle) }
        if name == Self.replacementName { return .object(Self.replacementHandle) }
        if name == Self.inputName { return .object(Self.inputHandle) }
        if name == Self.configName { return .object(Self.configHandle) }
        if name == Self.effectName { return .object(Self.effectHandle) }
        if name == Self.mathName { return .object(Self.mathHandle) }
        if name == Self.miscName { return .object(Self.miscHandle) }
        if name == Self.dialogueLogName { return .object(Self.dialogueLogHandle) }
        if name == Self.lineLogName { return .object(Self.lineLogHandle) }
        if name == Self.fileLogName { return .object(Self.fileLogHandle) }
        if name == Self.dialogName { return .object(Self.dialogHandle) }
        if name == Self.systemName { return .object(Self.systemHandle) }
        if name == Self.soundEffectTypeName { return .integer(2) }
        if name == Self.linearMotionName { return .integer(1) } // 0x6bd619 registers the value.
        if name == Self.outQuartName { return .integer(3) }
        // System constants initialized by the original engine at 0x6bd2fe and 0x6bd30e.
        if name == Self.saveLockName { return .integer(2) }
        if name == Self.loadLockName { return .integer(4) }
        if name == Self.skipLockName { return .integer(0x80) }
        if name == Self.autoLockName { return .integer(0x40) }
        if name == Self.screenLockName { return .integer(1) }
        if name == Self.systemKeyName { return .object(Self.systemKeyHandle) }
        if name == Self.memoryDataName { return .object(Self.memoryDataHandle) }
        if name == Self.temporaryDataName { return .object(Self.temporaryDataHandle) }
        if name == Self.saveDataName { return .object(Self.saveDataHandle) }
        guard let value = frames.last?.locals[name] ?? global[name] ?? system[name]
        else { throw ResourceError.unboundScalarNameSHA256(name.sha256Hex) }
        return value.first
    }
    func readIndexed(_ raw: String, _ index: Int32) throws -> ScriptValue {
        let name = Data(asciiLower(raw).utf8)
        if name == Self.directSoundName {
            guard (0..<directSoundChannelCount).contains(index) else { throw ResourceError.rejected("direct_sound_channel_outside_profile") }
            return .object(Self.directSoundBase - UInt64(index))
        }
        if name == Self.soundName {
            guard (0..<Self.streamChannelCount).contains(index) else { throw ResourceError.rejected("sound_channel_outside_profile") }
            return .object(index == 0 ? Self.soundHandle : Self.indexedSoundBase - UInt64(index))
        }
        if name == Data("paramstr".utf8), let parameters = frames.last?.stringParameters {
            guard (0..<16).contains(index) else { throw ResourceError.rejected("parameter_index_out_of_range") }
            return .string(parameters[Int(index)])
        }
        if name == Data("paramint".utf8), let parameters = frames.last?.integerParameters {
            guard (0..<16).contains(index) else { throw ResourceError.rejected("parameter_index_out_of_range") }
            return .integer(parameters[Int(index)])
        }
        guard name != Self.configName && name != Self.saveDataName && name != Self.systemKeyName && name != Self.systemName else { throw ResourceError.rejected("object_index_outside_profile") }
        guard let binding = frames.last?.locals[name] ?? global[name] ?? system[name]
        else {
            // The native thread initializes all sixteen result registers to
            // zero or an empty string even when no command has written them.
            if (0..<16).contains(index), name == Data("resultint".utf8) { return .integer(0) }
            if (0..<16).contains(index), name == Data("resultstr".utf8) { return .string("") }
            throw ResourceError.unboundScalarNameSHA256(name.sha256Hex)
        }
        if case .object(let handle) = binding.first, !globalObjectAliases.contains(name), !((frames.last?.objectAliases.contains(name)) ?? false), name != Data("resultobj".utf8), !buttons.contains(handle), messages[handle] == nil, tables[handle] == nil, images[handle] == nil, bars[handle] == nil,
           lists[handle] == nil || (binding.elements.count == 1 && !binding.explicitArray) {
            throw ResourceError.rejected("object_index_outside_profile")
        }
        guard index >= 0, Int(index) < binding.elements.count else {
            // Result arrays are fixed-width in the guest ABI. The runtime stores
            // only the slots a command filled, leaving the others at their defaults.
            if (0..<16).contains(index), frames.last?.locals[name] == nil, global[name] != nil {
                if name == Data("resultstr".utf8) { return .string("") }
                if name == Data("resultint".utf8) { return .integer(0) }
            }
            if ProcessInfo.processInfo.environment["MANGEKYOU_INDEX_DIAGNOSTIC"] == "1" {
                FileHandle.standardError.write(Data("array_index=\(index) array_count=\(binding.elements.count) binding_sha256=\(name.sha256Hex)\n".utf8))
            }
            throw ResourceError.rejected("array_index_out_of_range")
        }
        return binding.elements[Int(index)]
    }

    static func isDecimalDeclarationName(_ raw: String, category: String, type: String) -> Bool {
        category == "var" && type == "int" && !raw.isEmpty &&
            raw.utf8.allSatisfy { (48...57).contains($0) }
    }
    var isLogMenu = false

    private mutating func allocateVisualObjects(_ type: String, count: Int) throws -> [ScriptValue] {
        switch type {
        case "msg":
            guard count <= (isLogMenu ? 256 : 128) - messages.count else {
                throw ResourceError.rejected("message_object_limit")
            }
        case "btn", "sbtn":
            guard count <= (isLogMenu ? 512 : 128) - buttons.count else {
                throw ResourceError.rejected("button_object_limit")
            }
        case "img", "simg":
            guard count <= (isLogMenu ? 256 : 128) - images.count else {
                throw ResourceError.rejected("image_object_limit")
            }
        default:
            throw ResourceError.rejected("visual_array_type_outside_profile")
        }
        return (0..<count).map { _ in
            let handle = nextObject
            nextObject += 1
            switch type {
            case "msg":
                messages[handle] = MessageObject()
            case "btn", "sbtn":
                buttons.insert(handle)
                visualObjectTypes[handle] = type
            default:
                images[handle] = ImageObject()
                visualObjectTypes[handle] = type
            }
            savedObjectBaseWords[handle] = 0
            return .object(handle)
        }
    }

    private static func isLegacyNamedObjectType(_ type: String) -> Bool {
        ["table", "list", "img", "simg", "btn", "sbtn", "msg", "bar", "timer", "theora"]
            .contains(asciiLower(type))
    }

    private mutating func registerLegacyInstanceNames(_ values: [ScriptValue], rawName: String,
                                                      type: String, scalar: Bool,
                                                      inferredArrayContext: Int32?) {
        guard Self.isLegacyNamedObjectType(type) else { return }
        let unresolvedBase = Data(asciiLower(rawName).utf8)
        for (index, value) in values.enumerated() {
            guard case .object(let handle) = value, handle != Self.nullHandle else { continue }
            if scalar {
                legacyObjectInstanceNamesByHandle[handle] = rawName
                legacyUnresolvedInstanceBasesByHandle.removeValue(forKey: handle)
                legacyArrayOwnerNameCandidatesByHandle.removeValue(forKey: handle)
            } else {
                legacyUnresolvedInstanceBasesByHandle[handle] = unresolvedBase
                if let inferredArrayContext, let elementIndex = Int32(exactly: index) {
                    legacyArrayOwnerNameCandidatesByHandle[handle] = .init(baseName: rawName,
                        contextIndex: inferredArrayContext, elementIndex: elementIndex)
                } else {
                    legacyArrayOwnerNameCandidatesByHandle.removeValue(forKey: handle)
                }
            }
        }
    }

    func legacyObjectOwnerIdentity(for handle: UInt64,
                                   allowInferredArrayName: Bool = false) throws -> (name: String, status: EvidenceStatus) {
        if handle == Self.systemHandle { return ("0_sys,0", .verified) }
        let name: String
        let status: EvidenceStatus
        if let identity = legacyObjectInstanceNamesByHandle[handle], !identity.isEmpty {
            name = identity
            status = .verified
        } else if allowInferredArrayName,
                  let candidate = legacyArrayOwnerNameCandidatesByHandle[handle] {
            name = candidate.serializedName
            status = candidate.status
        } else {
            throw ResourceError.rejected("legacy_scope_write_identity_missing")
        }
        let key = Data(asciiLower(name).utf8)
        let sameNamedOwners = legacyObjectInstanceNamesByHandle.contains { entry in
            entry.key != handle && Data(asciiLower(entry.value).utf8) == key
        } || legacyArrayOwnerNameCandidatesByHandle.contains { entry in
            entry.key != handle && Data(asciiLower(entry.value.serializedName).utf8) == key
        }
        let unresolvedArrayOwner = legacyUnresolvedInstanceBasesByHandle.contains { entry in
            guard entry.key != handle,
                  legacyArrayOwnerNameCandidatesByHandle[entry.key] == nil else { return false }
            if case .inferred = status,
               let candidate = legacyArrayOwnerNameCandidatesByHandle[handle] {
                return entry.value == Data(asciiLower(candidate.baseName).utf8)
            }
            return entry.value == key
        }
        guard !sameNamedOwners, !unresolvedArrayOwner,
              Data(asciiLower(name).utf8) != Data("0_sys,0".utf8) else {
            throw ResourceError.rejected("legacy_saved_object_identity_collision")
        }
        return (name, status)
    }

    func legacyScopeFields(for frame: ScriptFrame) throws -> [String] {
        for handle in frame.tableScope where handle != Self.systemHandle {
            _ = try legacyObjectOwnerIdentity(for: handle)
        }
        return try frame.legacyScopeFields(instanceNames: legacyObjectInstanceNamesByHandle)
    }

    @discardableResult mutating func declare(_ raw: String, category: String, type: String, count: Int = 1,
                                             validateAfter: Bool = true, explicitArray: Bool = false,
                                             title03ButtonDefaults: Bool = false) throws -> Bool {
        guard (1...4096).contains(count) else { throw ResourceError.rejected("array_element_count_limit") }
        guard !["theora","timer"].contains(type) || count == 1 else { throw ResourceError.rejected("object_array_outside_profile") }
        guard raw.utf8.count <= 4096, Self.isDecimalDeclarationName(raw,category: category,type: type) || raw.range(of: #"^#?[\p{L}_][\p{L}\p{N}_]*$"#, options: .regularExpression) != nil
        else { throw ResourceError.rejected("non_scalar_declaration_name") }
        guard ["int","str","table","list","img","simg","theora","btn","sbtn","bar","obj","msg","timer"].contains(type) else { throw ResourceError.rejected("declaration_type_outside_profile") }
        guard category != "svar" || ["int","str"].contains(type) else { throw ResourceError.rejected("system_object_declaration_outside_profile") }
        guard type != "obj" || category == "gvar" || (category == "var" && count == 1) else {
            throw ResourceError.rejected("object_alias_declaration_outside_profile")
        }
        guard type != "msg" || category == "gvar" else {
            throw ResourceError.rejected("message_declaration_outside_profile")
        }
        // 0x69d048 tests the visible lookup category before allocating a binding.
        if lookupCategory(raw) != 0 { return false }
        if (type == "table" || type == "list"), count > 512-tables.count-lists.count {
            // Returned frames leave their allocations in these dictionaries.
            // Preserve aliases and scopes that any active frame can still use.
            var reachable = Set<UInt64>()
            func mark(_ bindings: [Data: ScriptBinding]) {
                for binding in bindings.values {
                    for case .object(let handle) in binding.elements { reachable.insert(handle) }
                }
            }
            mark(global)
            mark(system)
            for frame in frames {
                mark(frame.locals)
                reachable.formUnion(frame.tableScope)
                reachable.formUnion(frame.objectParameterNames.values)
            }
            tables = tables.filter { reachable.contains($0.key) }
            lists = lists.filter { reachable.contains($0.key) }
        }
        let name = Data(asciiLower(raw).utf8), i = frames.count-1
        let elements: [ScriptValue]
        if type == "bar" {
            guard count == 1, category == "gvar", bars.count < 128 else {
                throw ResourceError.rejected("bar_declaration_outside_profile")
            }
            let handle = nextObject
            nextObject += 1
            bars[handle] = BarObject()
            elements = [.object(handle)]
        } else if ["msg", "btn", "sbtn", "img", "simg"].contains(type) {
            elements = try allocateVisualObjects(type, count: count)
        } else if type == "table" || type == "list" {
            guard count <= 512-tables.count-lists.count else { throw ResourceError.rejected("table_object_limit") }
            elements = (0..<count).map { _ in
                let handle = nextObject
                nextObject += 1
                if type == "table" { tables[handle] = ScriptTable(allowWideKeys: true) }
                else { lists[handle] = ScriptStringList() }
                return .object(handle)
            }
        } else {
            let value: ScriptValue
            switch type {
            case "obj":
                if category == "gvar" {
                    globalObjectAliases.insert(name)
                    globalAliasReferences[name] = Array(repeating: "", count: count)
                } else {
                    frames[i].objectAliases.insert(name)
                    frames[i].objectAliasReferences[name] = Array(repeating: "", count: count)
                }
                value = .object(Self.nullHandle)
            case "int": value = .integer(0)
            case "str": value = .string("")
            case "timer":
                // The original type factory dispatches to 0x68ee58.
                guard category == "gvar", timers.count < 32 else {
                    throw ResourceError.rejected("timer_declaration_outside_profile")
                }
                value = .object(nextObject)
                timers[nextObject] = TimerObject()
                savedObjectBaseWords[nextObject] = 0
                nextObject += 1
            case "theora":
                guard movies.count < 32 else { throw ResourceError.rejected("movie_object_limit") }
                value = .object(nextObject); movies[nextObject] = MovieObject(); nextObject += 1
            default: throw ResourceError.rejected("declaration_type_outside_profile")
            }
            elements = Array(repeating: value,count: count)
        }
        if title03ButtonDefaults, ["btn", "sbtn"].contains(type) {
            for value in elements {
                guard case .object(let handle) = value else { continue }
                // The title-three TButton constructor's final inherited callback sets
                // both scene gates to one; `d` changes only the input-enabled model.
                buttonDrawGates[handle] = true
                enabledButtons.insert(handle)
                buttonLegacyClickCountdowns[handle] = 0
                buttonLegacyTailUnknown.remove(handle)
            }
        }
        if Self.isLegacyNamedObjectType(type) {
            registerLegacyInstanceNames(elements, rawName: raw, type: type,
                scalar: count == 1 && !explicitArray,
                inferredArrayContext: category == "gvar" ? 0 : nil)
        }
        let binding = ScriptBinding(elements: elements, explicitArray: explicitArray)
        if category == "var" { frames[i].locals[name] = binding }
        else if category == "gvar" {
            global[name] = binding
            deletedGlobalBindings.remove(name)
        }
        else { system[name] = binding }
        if validateAfter { try validate() }
        return true
    }

    mutating func resizeGlobalVisualArray(_ raw: String, requestedCount: Int32) throws {
        let count = max(1, Int(requestedCount))
        guard count <= 4096 else { throw ResourceError.rejected("array_element_count_limit") }
        let key = Data(asciiLower(raw).utf8)
        let category = lookupCategory(raw)
        guard category != 0 else { return }
        guard category == 2, var binding = global[key], binding.explicitArray || binding.elements.count > 1,
              !globalObjectAliases.contains(key) else {
            throw ResourceError.rejected("sarr_requires_global_visual_array")
        }
        func type(_ value: ScriptValue) -> String? {
            guard case .object(let handle) = value else { return nil }
            return messages[handle] != nil ? "msg" : visualObjectTypes[handle]
        }
        guard let objectType = type(binding.first), binding.elements.allSatisfy({ type($0) == objectType }) else {
            throw ResourceError.rejected("sarr_requires_homogeneous_visual_array")
        }
        let oldCount = binding.elements.count
        if count > oldCount {
            let added = try allocateVisualObjects(objectType, count: count - oldCount)
            binding.elements += added
            let unresolvedBase = Data(asciiLower(raw).utf8)
            for (index, value) in added.enumerated() {
                guard case .object(let handle) = value else { continue }
                legacyUnresolvedInstanceBasesByHandle[handle] = unresolvedBase
                let elementIndex = oldCount + index
                if let elementIndex = Int32(exactly: elementIndex) {
                    legacyArrayOwnerNameCandidatesByHandle[handle] = .init(baseName: raw,
                        contextIndex: 0, elementIndex: elementIndex)
                }
            }
        } else if count < oldCount {
            let removed = Set(binding.elements.dropFirst(count).compactMap { value -> UInt64? in
                guard case .object(let handle) = value else { return nil }
                return handle
            })
            func referencesRemovedObject(_ binding: ScriptBinding?) -> Bool {
                binding?.elements.contains {
                    if case .object(let handle) = $0 { return removed.contains(handle) }
                    return false
                } ?? false
            }
            guard !globalObjectAliases.contains(where: { referencesRemovedObject(global[$0]) }),
                  !frames.contains(where: { frame in
                      frame.objectParameterNames.values.contains(where: removed.contains) ||
                          frame.objectAliases.contains(where: { referencesRemovedObject(frame.locals[$0]) })
                  }) else {
                throw ResourceError.rejected("sarr_referenced_object_outside_profile")
            }
            binding.elements.removeLast(oldCount - count)
            removeOwnedObjects(removed)
        }
        binding.explicitArray = true
        global[key] = binding
        try validate()
    }
    func lookupCategory(_ raw: String) -> Int32 {
        let key = Data(asciiLower(raw).utf8)
        return frames.last?.locals[key] != nil ? 3 : global[key] != nil ? 2 : (system[key] != nil || key == Self.cameraName || key == Self.replacementName || key == Self.inputName || key == Self.configName || key == Self.temporaryDataName || key == Self.memoryDataName || key == Self.saveDataName || key == Self.miscName || key == Self.dialogueLogName || key == Self.lineLogName || key == Self.fileLogName || key == Self.dialogName || key == Self.systemKeyName || key == Self.systemName || key == Self.saveLockName || key == Self.loadLockName || key == Self.skipLockName || key == Self.autoLockName || key == Self.screenLockName || key == Self.soundEffectTypeName || key == Self.outQuartName || key == Self.linearMotionName || key == Self.effectName || key == Self.soundName || key == Self.directSoundName) ? 1 : 0
    }
    /// An empty scope is valid, but an instruction without a call frame cannot select a target.
    func requireTableScope() throws -> [UInt64] {
        guard let scope = frames.last?.tableScope else { throw ResourceError.rejected("script_frame_missing") }
        return scope
    }

    func scopedTables() throws -> [UInt64] {
        let scope = try requireTableScope()
        guard !scope.isEmpty, scope.allSatisfy({ tables[$0] != nil || lists[$0] != nil })
        else { throw ResourceError.rejected("table_object_scope_required") }
        return scope
    }
}
