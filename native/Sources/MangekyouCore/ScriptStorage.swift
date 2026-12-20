import Foundation

struct ScriptBinding: Sendable {
    var elements: [ScriptValue]
    var explicitArray = false
    var arrayDimensions: [Int32]? = nil
    var first: ScriptValue { elements[0] }
    var savedArrayDimensions: [Int32] { arrayDimensions ?? [Int32(elements.count), 1, 1, 1] }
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
    static let maximumArrayElements = 65_536
    var visualTicks: Int64 = 0
    var drawRequestCount: Int32?
    static let cameraHandle = UInt64.max-8
    private static let cameraName = Data("camex".utf8)
    var cameraGeneratorFilterRequests: [String] = []
    var v11Camera = V11CameraSaveState()
    var cameraMotion: (mode: Int32, strength: Int32)?
    var cameraBlendMode: Int32?
    var cameraTextureFilter: UInt8 = 0
    var snowCameraTextureFilterProfileEnabled = false
    var cameraPriorities: (lower: Int32, upper: Int32)?
    var cameraInitialized = false

    mutating func configureCameraTextureFilter(_ input: Int32) -> String {
        if snowCameraTextureFilterProfileEnabled {
            guard (0..<5).contains(input) else { return "camera_texture_filter_snow_out_of_range_no_change" }
            cameraTextureFilter = UInt8(input)
            return "camera_texture_filter_snow_tabmp10_candidate"
        }
        cameraTextureFilter = (1...2).contains(input) ? UInt8(input) : 0
        return "camera_texture_filter_legacy_candidate"
    }
    static let replacementHandle = UInt64.max-7
    private static let replacementName = Data("rep".utf8)
    var exceptTextPrefix: String?
    var noWordLineText: String?
    var replacementEnabled = true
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
    struct MathColorCandidateState: Sendable {
        // Native col dispatch applies five operands to the receiver's color component.
        // Keep the numeric slots explicit until the host rendering mapping is verified.
        var parameter2: Int32?
        var parameter3: Int32?
        var parameter4: Int32?
        var parameter5: Int32?
        var parameter6: Int32?
        var currentParameter2: Int32?
        var currentParameter3: Int32?
        var currentParameter6: Int32?
    }
    var mathColorCandidateState = MathColorCandidateState()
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
    var linkedPrimaryLockMask: Int32?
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
    static let savedBuiltinScalarNames: Set<Data> = [
        screenLockName, saveLockName, loadLockName, autoLockName, skipLockName,
        soundEffectTypeName, linearMotionName, outQuartName
    ]
    var systemNameSlots = Array(repeating: "", count: 7)
    var serializedMemoryCheckpoints: [SaveEngineState.MemoryCheckpoint] = []

    var thumbnailPriorities: (Int32, Int32)?
    var systemFrameEvent: ScriptLocation?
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
    var inputBsv: (Int32, Int32)?
    var systemKeyEnabled: Bool?
    var systemKeyBindings: [Int32: (name: String, target: String?)] = [:]
    static let temporaryDataHandle = UInt64.max-44
    static let memoryDataHandle = UInt64.max-45
    private static let memoryDataName = Data("mdat".utf8)
    private static let temporaryDataName = Data("tdat".utf8)
    static let saveDataHandle = UInt64.max
    static let systemDataHandle = UInt64.max - 47
    private static let systemDataName = Data("sdat".utf8)
    static let pathHandle = UInt64.max - 48
    private static let pathName = Data("path".utf8)
    static let imagePoolHandle = UInt64.max - 49
    static let imagePoolName = Data("ppngpool".utf8)
    // Static v11 VMT evidence confirms generic objd serialization for these
    // singleton types, but not their script methods. Expose opaque identity
    // candidates only while inspecting/restoring a v11 slot; normal playback
    // continues to report the names as unbound.
    static let v11OpaqueBuiltinIdentityTypes: Set<String> = ["cam", "clip", "csr", "ext", "reg", "scsr", "twitter"]
    private static let v11OpaqueBuiltinNames = v11OpaqueBuiltinIdentityTypes.sorted().map { Data($0.utf8) }
    private static let v11OpaqueBuiltinHandleBase = UInt64.max - 64
    var allowSavedV11OpaqueBuiltinIdentityCandidates = false

    static func v11OpaqueBuiltinHandle(for name: Data) -> UInt64? {
        guard let index = v11OpaqueBuiltinNames.firstIndex(of: name) else { return nil }
        return v11OpaqueBuiltinHandleBase - UInt64(index)
    }
    private static let configName = Data("cfg".utf8)
    private static let saveDataName = Data("dat".utf8)
    // Read-only slot names admitted by the host for this session.
    var sessionSaveNames: Set<Data> = []
    var sessionSaveMetadata: [Data: (strings: [String], time: DateComponents?)] = [:]
    var sessionSaveThumbnails: [Data: ScriptLocation] = [:]

    var globalObjectAliases: Set<Data> = []
    // Preserve only reference text explicitly supplied at assignment. A nil
    // entry means the object was assigned by handle and its spelling is unknown.
    var globalAliasReferences: [Data: [String?]] = [:]
    var system: [Data: ScriptBinding] = [:]
    var readOnlySystemBank: ReadOnlySystemBank?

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

    func scriptArrayCount(_ raw: String, includeScalarArrays: Bool = false) throws -> Int32 {
        let key = Data(asciiLower(raw).utf8)
        if key == Self.soundName { return Self.streamChannelCount }
        if key == Self.directSoundName { return directSoundChannelCount }
        guard let binding = frames.last?.locals[key] ?? global[key] ?? system[key] else {
            // The shared save/load script queries the delete buttons even when
            // the load layout did not create that optional array.
            if linkedPrimaryPlayMode != nil && key == Data("delbutton".utf8) { return 0 }
            throw ResourceError.rejected("garr_requires_supported_object_array")
        }
        if includeScalarArrays, binding.explicitArray, binding.arrayDimensions == nil {
            switch binding.first {
            case .integer, .string: return Int32(binding.elements.count)
            case .object: break
            }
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
    var savedButtonTextCandidateChecks: [SavedButtonTextCandidateCheck] = []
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
        if name == Self.systemDataName, readOnlySystemBank != nil { return .object(Self.systemDataHandle) }
        if name == Self.pathName { return .object(Self.pathHandle) }
        if name == Self.imagePoolName { return .object(Self.imagePoolHandle) }
        if allowSavedV11OpaqueBuiltinIdentityCandidates,
           let handle = Self.v11OpaqueBuiltinHandle(for: name) { return .object(handle) }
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
        guard let binding = frames.last?.locals[name] ?? global[name] ?? system[name] else {
            // Fifth title 0x6c4894 zeroes the existing integer result slots.
            // Our sparse representation drops an empty result bank instead.
            if name == Data("resultint".utf8), (0..<16).contains(index) { return .integer(0) }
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

    @discardableResult mutating func declare(_ raw: String, category: String, type: String,
                                             count requestedCount: Int = 1, validateAfter: Bool = true,
                                             explicitArray: Bool = false, arrayDimensions: [Int32]? = nil) throws -> Bool {
        let elementLimit = arrayDimensions == nil ? 4096 : Self.maximumArrayElements
        var count = requestedCount
        if let arrayDimensions {
            guard type == "int" || type == "str" else { throw ResourceError.rejected("ranked_object_array_outside_profile") }
            guard arrayDimensions.count == ScriptArrayIndex.maximumRank else {
                throw ResourceError.rejected("array_dimension_count_limit")
            }
            count = 1
            for extent in arrayDimensions {
                guard (1...(elementLimit / count)).contains(Int(extent)) else {
                    throw ResourceError.rejected("array_element_count_limit")
                }
                count *= Int(extent)
            }
        }
        guard (1...elementLimit).contains(count) else { throw ResourceError.rejected("array_element_count_limit") }
        guard !["theora","timer"].contains(type) || count == 1 else { throw ResourceError.rejected("object_array_outside_profile") }
        guard raw.utf8.count <= 4096, Self.isDecimalDeclarationName(raw,category: category,type: type) || raw.range(of: #"^#?[\p{L}_][\p{L}\p{N}_]*$"#, options: .regularExpression) != nil
        else { throw ResourceError.rejected("non_scalar_declaration_name") }
        guard ["int","str","table","list","img","simg","theora","btn","sbtn","bar","obj","msg","timer"].contains(type) else { throw ResourceError.rejected("declaration_type_outside_profile") }
        guard category != "svar" || ["int","str"].contains(type) else { throw ResourceError.rejected("system_object_declaration_outside_profile") }
        guard type != "obj" || category == "gvar" || (category == "var" && count == 1) else {
            throw ResourceError.rejected("object_alias_declaration_outside_profile")
        }
        // Fifth title 0x6d8b1e selects the frame-local declaration path.
        guard type != "msg" || category == "gvar" ||
                (category == "var" && count == 1 && !explicitArray) else {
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
            guard category == "gvar", count <= 128 - bars.count else {
                throw ResourceError.rejected("bar_declaration_outside_profile")
            }
            elements = (0..<count).map { _ in
                let handle = nextObject
                nextObject += 1
                bars[handle] = BarObject()
                return .object(handle)
            }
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
        let binding = ScriptBinding(elements: elements, explicitArray: explicitArray, arrayDimensions: arrayDimensions)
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
            binding.elements += try allocateVisualObjects(objectType, count: count - oldCount)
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
        if key == Self.pathName || key == Self.imagePoolName || (key == Self.systemDataName && readOnlySystemBank != nil) { return 1 }
        return frames.last?.locals[key] != nil ? 3 : global[key] != nil ? 2 : (system[key] != nil || key == Self.cameraName || key == Self.replacementName || key == Self.inputName || key == Self.configName || key == Self.temporaryDataName || key == Self.memoryDataName || key == Self.saveDataName || key == Self.miscName || key == Self.dialogueLogName || key == Self.lineLogName || key == Self.fileLogName || key == Self.dialogName || key == Self.systemKeyName || key == Self.systemName || key == Self.saveLockName || key == Self.loadLockName || key == Self.skipLockName || key == Self.autoLockName || key == Self.screenLockName || key == Self.soundEffectTypeName || key == Self.outQuartName || key == Self.linearMotionName || key == Self.effectName || key == Self.soundName || key == Self.directSoundName) ? 1 : 0
    }
    mutating func deleteGlobalBinding(_ name: String) throws {
        let key = Data(asciiLower(name).utf8)
        // 0x69f03a returns without deleting when lookup finds no binding.
        if lookupCategory(name) == 0 { return }
        if let local = frames.last?.locals[key] {
            let frame = frames.count - 1
            if local.elements.contains(where: { $0.typeName == "object" }) {
                // The native local-frame deletion path (0x69f074) also handles the
                // temporary image allocated by the log jump's load transition.
                guard local.elements.count == 1, !local.explicitArray,
                      case .object(let handle) = local.first, images[handle] != nil || messages[handle] != nil,
                      !frames[frame].objectAliases.contains(key),
                      !global.values.contains(where: { $0.elements.contains(.object(handle)) }),
                      !frames.contains(where: { scope in
                          scope.objectParameterNames.values.contains(handle) || scope.objectAliases.contains {
                              scope.locals[$0]?.elements.contains(.object(handle)) == true
                          }
                      }) else {
                    throw ResourceError.rejected("delete_local_object_outside_profile")
                }
                removeOwnedObjects([handle])
            }
            frames[frame].locals.removeValue(forKey: key)
            return
        }
        guard frames.last?.locals[key] == nil, let binding = global[key] else {
            throw ResourceError.rejected("delete_requires_global_binding")
        }
        if globalObjectAliases.remove(key) != nil {
            globalAliasReferences.removeValue(forKey: key)
            global.removeValue(forKey: key)
            deletedGlobalBindings.insert(key)
            return
        }
        let handles = binding.elements.compactMap { value -> UInt64? in
            if case .object(let handle) = value { return handle }
            return nil
        }
        guard handles.allSatisfy({ images[$0] != nil || movies[$0] != nil || buttons.contains($0)
            || messages[$0] != nil || timers[$0] != nil || tables[$0] != nil || lists[$0] != nil || bars[$0] != nil }) else {
            throw ResourceError.rejected("delete_object_type_outside_profile")
        }
        global.removeValue(forKey: key)
        deletedGlobalBindings.insert(key)
        removeOwnedObjects(Set(handles))
    }

    mutating func releaseLocalMessages(fromFrame first: Int) {
        var removed = Set<UInt64>()
        for frame in frames.dropFirst(first) {
            for (name, binding) in frame.locals where !frame.objectAliases.contains(name) {
                for case .object(let handle) in binding.elements where messages[handle] != nil {
                    removed.insert(handle)
                }
            }
        }
        guard !removed.isEmpty else { return }
        for binding in global.values {
            for case .object(let handle) in binding.elements { removed.remove(handle) }
        }
        for frame in frames.prefix(first) {
            removed.subtract(frame.objectParameterNames.values)
            for binding in frame.locals.values {
                for case .object(let handle) in binding.elements { removed.remove(handle) }
            }
        }
        removeOwnedObjects(removed)
    }

    mutating func removeOwnedObjects(_ removed: Set<UInt64>) {
        for handle in removed {
            placementTransitions.removeValue(forKey: handle)
            images.removeValue(forKey: handle)
            bars.removeValue(forKey: handle)
            visualObjectTypes.removeValue(forKey: handle)
            savedObjectBaseWords.removeValue(forKey: handle)
            visualAnchorNames.removeValue(forKey: handle)
            movies.removeValue(forKey: handle)
            messages.removeValue(forKey: handle)
            timers.removeValue(forKey: handle)
            tables.removeValue(forKey: handle)
            lists.removeValue(forKey: handle)
            buttons.remove(handle)
            enabledButtons.remove(handle)
            buttonResources.removeValue(forKey: handle)
            buttonResourceMemberCounts.removeValue(forKey: handle)
            buttonHasExtendedContainerMetadata.remove(handle)
            buttonSelectedMembers.removeValue(forKey: handle)
            buttonMotionStartTicks.removeValue(forKey: handle)
            buttonLayerAuxiliaryFlags.removeValue(forKey: handle)
            buttonSavedLayerTimeSnapshots.removeValue(forKey: handle)
            buttonActionSelectionUnknown.remove(handle)
            buttonImages.removeValue(forKey: handle)
            buttonImageNames.removeValue(forKey: handle)
            buttonSounds.removeValue(forKey: handle)
            buttonSoundNames.removeValue(forKey: handle)
            buttonMotion.removeValue(forKey: handle)
            buttonPlacement.removeValue(forKey: handle)
            buttonSP.removeValue(forKey: handle)
            savedButtonPlacementScale.removeValue(forKey: handle)
            buttonUserIntegers.removeValue(forKey: handle)
            buttonText.removeValue(forKey: handle)
            drawableRectangles.removeValue(forKey: handle)
            buttonExtendedScalarValues.removeValue(forKey: handle)
            buttonTextBounds.removeValue(forKey: handle)
            unknownSavedButtonText.remove(handle)
            savedButtonTextOpaque.removeValue(forKey: handle)
            dirtySavedButtonText.remove(handle)
            buttonCheckVisual.removeValue(forKey: handle)
            buttonMI.remove(handle)
            buttonTabOrder.removeValue(forKey: handle)
            buttonInputMasks.removeValue(forKey: handle)
            buttonOutputMasks.removeValue(forKey: handle)
            buttonLocks.removeValue(forKey: handle)
            unknownSavedButtonLocks.remove(handle)
            unknownSavedButtonChecks.remove(handle)
            buttonVolumeType.removeValue(forKey: handle)
            buttonResourceNames.removeValue(forKey: handle)
            buttonUserStrings.removeValue(forKey: handle)
            buttonScriptTargets.removeValue(forKey: handle)
        }
        for index in frames.indices {
            frames[index].tableScope.removeAll { removed.contains($0) }
        }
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
