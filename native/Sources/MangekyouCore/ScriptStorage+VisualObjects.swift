import Foundation

extension ScriptStorage {
    struct CameraPlacementRequest: Sendable {
        let position: [Int32]
        let scale: [Int32]
        let rotation: [Int32]
        let duration: Int32
        let loop: Int32
    }

    struct GeneratorRequest: Sendable {
        let index: Int32
        let arguments: [Int32]
        let persistent: Bool
        // Native +0x04 is a wrapping frame-tick counter. The local player
        // advances it only while the owning image is enabled.
        var currentTime: UInt32 = 1
    }

    struct PlacementTransition: Sendable {
        let destination: [Int32]
        let duration: Int32
        var elapsed: Int32 = 0
        var destinationTransform: ImageTransform?
        var savedMode: UInt8?

        func matchesUnchangedRequest(destination: [Int32], duration: Int32, transform: ImageTransform) -> Bool {
            guard savedMode == nil, transform.loop == 0, self.duration == duration,
                  self.destination == destination, let previous = destinationTransform else { return false }
            return previous.loop == 0 && previous.depth == transform.depth && previous.scale == transform.scale &&
                previous.rotation == transform.rotation
        }

        var quantizedProgress: Double {
            let remaining = Int64(duration - elapsed)
            return Double(1024 - remaining * 1024 / Int64(duration)) / 1024
        }

        static func canSample(mode: UInt8, strength: Int32) -> Bool {
            mode == 1 || ((mode == 3 || mode == 15) && (0...1000).contains(strength))
        }

        static func curveProgress(mode: UInt8, strength: Int32, fraction: Double) -> Double? {
            guard mode == 3 || mode == 15 else { return nil }
            let normalized = Float(Double(strength) / 100)
            let exponent = Float(1 + 1.4 * Double(normalized))
            let eased = Float(1 - pow(Double(1 - Float(fraction)), Double(exponent)))
            guard mode == 15 else { return Double(eased) }
            // Snow's mode 15 dispatch at 0x5aab8c → 0x5aadff → 0x4fd42c
            // multiplies the residual power curve by cos(2πt). 0x4fcf4c
            // uses exponent 1 + 1.4 * strength; 0x4fcd5c/0x4fcd40 map the
            // angle to a 1024-entry cosine table. The native FISTP conversion
            // truncates toward zero before wrapping the 1024-slot index.
            let tableIndex = Int((fraction * 1024).rounded(.towardZero)) & 0x3ff
            let cosine = Float(cos(Double(tableIndex) * 2 * Double.pi / 1024))
            return Double(Float(1 - (1 - Double(eased)) * Double(cosine)))
        }

        func sampleSavedAxis(from origin: Int32, to target: Int32, mode: UInt8 = 1, strength: Int32 = 100,
                             fifthTitle: Bool = false) -> Int32 {
            let value = sampleAxis(from: origin, to: target, mode: mode, strength: strength, fifthTitle: fifthTitle)
            return Int32(value.rounded(fifthTitle ? .toNearestOrAwayFromZero : .toNearestOrEven))
        }

        func sampleAxis(from origin: Int32, to target: Int32, mode: UInt8 = 1, strength: Int32 = 100,
                        fifthTitle: Bool = false) -> Float {
            // 0x5ce98c stores the fifth game's progress as a Single before
            // 0x5cfbb6 normalizes it. The fourth game uses integer progress.
            let fraction = fifthTitle
                ? Double(Float(1024 - 1024 * Double(duration - elapsed) / Double(duration)) / 1024)
                : quantizedProgress
            // 0x5ac36b stores the normalized strength as Single; mode 3
            // and Snow mode 15 share the native power interpolation helper.
            let progress = Self.curveProgress(mode: mode, strength: strength, fraction: fraction) ?? fraction
            if fifthTitle {
                return Float((Double(target) - Double(origin)) * progress + Double(origin))
            }
            return Float(Double(origin) * (1 - progress) + Double(target) * progress)
        }
    }

    struct MotionSettings: Sendable {
        var mode: UInt8
        var strength: Int32
    }

    struct ImageTransform: Sendable {
        let depth: Int32
        let scale: [Int32]
        let rotation: [Int32]
        let loop: Int32
    }

    struct ImageObject: Sendable {
        var generatorRequests: [Int32: GeneratorRequest] = [:]
        var generatorFilterRequests: [String] = []
        // Enabled images advance this clock for a supported single-generator group.
        var generatorFilterModeClock: UInt32?
        mutating func advanceGeneratorFilterModeClock(_ ticks: UInt32) {
            if let clock = generatorFilterModeClock {
                generatorFilterModeClock = (clock &+ ticks) & 0x0fff_ffff
            }
        }
        var transform: ImageTransform?
        // Nil for a newly constructed image; native initialization selects 1.
        var savedPlacementMode: UInt8?
        var savedPlacementStrength: Int32?
        var extendedDefaultsPrepared = false
        var hasExtendedContainerMetadata = false
        var boundImages: [Int32: ScriptLocation] = [:]
        var boundImageNames: [Int32: String] = [:]
        // An explicit li release is distinct from using the embedded member.
        var snowBasicSetReleased = false
        var extendedScalarValues: [Int: Int32] = [:]
        var filterOverrides: [Int32: String] = [:]
        var playbackSpeed: Int32?
        var animationSpeed: Int32?
        var volume: Int32?
        var volumeType: Int32?
        var alignment: (x: Int32, y: Int32)?
        var immediateOpacity: UInt8 = 255
        var opacityEndpoint: (value: UInt8, remaining: Int32, duration: Int32, repeats: Int32)?
        var presentedOpacity: UInt8 {
            guard let endpoint = opacityEndpoint else { return immediateOpacity }
            // 0x5ab050–0x5ab094 quantizes time, uses motion mode 1 and rounds.
            let step = 1024 - Int64(endpoint.remaining) * 1024 / Int64(endpoint.duration)
            let origin = Double(immediateOpacity)
            return UInt8(clamping: Int((origin + (Double(endpoint.value) - origin)
                * Double(step) / 1024).rounded(.toNearestOrEven)))
        }
        mutating func advanceOpacity(ticks: Int32) {
            guard var endpoint = opacityEndpoint else { return }
            let remaining = endpoint.remaining - ticks
            if endpoint.repeats != 0 {
                // 0x5ab002–0x5ab040 rolls over only after the clock crosses zero.
                if remaining < 0 {
                    if endpoint.repeats > 0 { endpoint.repeats -= 1 }
                    endpoint.remaining = max(0, remaining + endpoint.duration)
                } else {
                    endpoint.remaining = remaining
                }
                opacityEndpoint = endpoint
            } else if remaining <= 0 {
                immediateOpacity = endpoint.value
                opacityEndpoint = nil
            } else {
                endpoint.remaining = remaining
                opacityEndpoint = endpoint
            }
        }
        var colorRequest: (alpha: Int32, multiply: Int32, repeats: Int32, duration: Int32, add: Int32)?
        var colorMultiply: Int32?
        var colorAdd: Int32?
        var colorRepeatCount: Int32?
        var colorTransitionActive = false
        var colorTransitionChangesRGB: Bool? = nil
        var blendMode: Int32?
        var textureFilter: Int32?
        var drawChannel: Int32?
        var inputMask: Int32?
        var outputMask: Int32?
        var miFlag: UInt8 = 0
        var resource: ScriptLocation?
        // Resource name from the load operand or serialized object record.
        var resourceName: String?
        var isTheoraResource = false
        var standaloneVideoDuration: Int32?
        var resourceLoadLocation: ScriptLocation?
        var width: Int?
        var height: Int?
        var placement: [Int32]?
        var motion: MotionSettings?
        var tabOrder: Int32?
        var memberCount = 0
        var selectedMember: Int32?
        struct SavedLayerTimeSnapshot: Sendable {
            let times: [Int32]
            let auxiliary: [Int32]
            let visualTick: Int64
        }
        // A read-only snapshot for an explicitly requested frozen preview.
        // It is not an implementation of the subsequent layer clock updates.
        var savedLayerTimeSnapshot: SavedLayerTimeSnapshot?
        // Tracks the live image manager's 256 bytes copied from layer rows +0x21.
        var layerAuxiliaryFlags: [UInt8]? = Array(repeating: 1, count: 256)
        var motionStartTick: Int64?
        var motionElapsedBeforeSpeedChange: Int64 = 0
        var restoredMotionThreshold: Int64?
        var restoredMotionRemainder: Int64 = 0
        // 0x57fcf0 keeps sub-cycle scaled ticks separately from the 256 layer clocks.
        var layerClockRemainder: Float = 0

        var hasIndependentActionClock = false

        var actionAdvancePercent: Int32 {
            hasIndependentActionClock ? animationSpeed ?? 100 : playbackSpeed ?? 100
        }

        mutating func advanceRestoredMotion(ticks: Int32) {
            guard let threshold = restoredMotionThreshold, motionStartTick != nil,
                  !hasIndependentActionClock || enabled else { return }
            restoredMotionRemainder += Int64(ticks) * Int64(actionAdvancePercent)
            if restoredMotionRemainder >= threshold {
                motionElapsedBeforeSpeedChange = min(motionElapsedBeforeSpeedChange + restoredMotionRemainder, Int64(Int32.max) * 100)
                restoredMotionRemainder = 0
            }
        }

        mutating func selectNativeMotion(_ index: Int32, at tick: Int64, rowFlags: [UInt8]?) {
            hasIndependentActionClock = hasExtendedContainerMetadata && !isTheoraResource &&
                (hasIndependentActionClock || (playbackSpeed ?? 100) != 100)
            selectedMember = index
            motionStartTick = tick
            motionElapsedBeforeSpeedChange = 0
            restoredMotionRemainder = 0
            layerClockRemainder = 0
            if let rowFlags, rowFlags.count <= 256 {
                var flags = layerAuxiliaryFlags ?? Array(repeating: UInt8(1), count: 256)
                for (offset, value) in rowFlags.enumerated() { flags[offset] = value }
                layerAuxiliaryFlags = flags
                savedLayerTimeSnapshot = .init(times: Array(repeating: 0, count: 256),
                    auxiliary: Array(repeating: 0, count: 256), visualTick: tick)
            } else if hasExtendedContainerMetadata {
                layerAuxiliaryFlags = nil
                savedLayerTimeSnapshot = nil
            } else {
                savedLayerTimeSnapshot = .init(times: Array(repeating: 0, count: 256),
                    auxiliary: Array(repeating: 0, count: 256), visualTick: tick)
            }
        }

        var isDialogueWindowAnimation: Bool {
            placement?.dropFirst(2).first == 1500 &&
                resource?.sourceSHA256 == "49c040e37eebc295e9fc2b8fdf9db40e70cc773dd41ab9ae486e95dd84cdda39"
        }

        func motionElapsedHundredths(at tick: Int64) -> Int64? {
            guard let motionStartTick else { return nil }
            if restoredMotionThreshold != nil { return motionElapsedBeforeSpeedChange }
            let speed = Int64(actionAdvancePercent)
            let elapsed = min(tick - motionStartTick, Int64(Int32.max) * 100)
            return min(motionElapsedBeforeSpeedChange + elapsed * speed, Int64(Int32.max) * 100)
        }

        // End-exclusive millisecond bound. A fractional last millisecond
        // still belongs to the last frame, never to a fabricated loop.
        var standaloneClockLimit: Int32? {
            if let duration = standaloneVideoDuration { return duration }
            guard isTheoraResource, let resource, resource.byteOffset == 0,
                  resource.rangeSHA256 == resource.sourceSHA256, filterOverrides.isEmpty,
                  let video = ScriptMovieHeader.snowFirstPass[resource.sourceSHA256],
                  resource.byteLength == video.bytes else { return nil }
            return (video.frames * 1000 + video.fps - 1) / video.fps
        }

        var canUseStandaloneVideoClock: Bool {
            isTheoraResource && standaloneClockLimit != nil &&
                StandaloneVideoClockCandidate.supportsDirectSurfaceFilters(filterOverrides)
        }

        func researchVideoProfile(in profiles: [String: ResearchVideoSaveProfile]) -> ResearchVideoSaveProfile? {
            guard isTheoraResource, let source = resource, let profile = profiles[source.sourceSHA256],
                  profile.matches(source, filters: filterOverrides) else { return nil }
            return profile
        }

        func standaloneVideoIsPaused(in researchProfiles: [String: ResearchVideoSaveProfile]) -> Bool {
            animationSpeed == 0 && canUseStandaloneVideoClock && researchVideoProfile(in: researchProfiles) == nil
        }

        func standaloneVideoLayerTick(at tick: Int64) -> Int32? {
            // Disabled objects retain their frozen clocks for save and restore.
            // The separate draw gate controls whether the validated frame is shown.
            guard canUseStandaloneVideoClock, boundImages.isEmpty,
                  !hasExtendedContainerMetadata, memberCount == 1, selectedMember == 0,
                  (animationSpeed == 0 || (animationSpeed ?? 100) == 100), (playbackSpeed ?? 100) == 100,
                  let limit = standaloneClockLimit, limit > 0,
                  layerClockRemainder == 0, restoredMotionThreshold == nil, restoredMotionRemainder == 0,
                  let snapshot = savedLayerTimeSnapshot, snapshot.visualTick == tick,
                  snapshot.times.count == 256, snapshot.auxiliary.count == 256,
                  snapshot.auxiliary.allSatisfy({ $0 == 0 }),
                  snapshot.times.dropFirst().allSatisfy({ $0 == 0 }),
                  let elapsed = motionElapsedHundredths(at: tick), elapsed >= 0, elapsed % 100 == 0 else { return nil }
            let milliseconds = elapsed / 100
            guard standaloneVideoDuration != nil || milliseconds < Int64(limit) else { return nil }
            let position = Int32(milliseconds % Int64(limit))
            return Float(bitPattern: UInt32(bitPattern: snapshot.times[0])) == Float(position) ? position : nil
        }
        var enabled = false
        // A restored image can still draw while the separate enable byte is zero.
        var savedDrawGate: Bool?
        var isDrawable: Bool { savedDrawGate ?? enabled }
    }

    struct MovieObject: Sendable {
        var initialized = false
        var durationTicks: Int32?
        var remainingTicks: Int32?
        var volumeTarget: Int32?
        var volume: Int32?
        var textureFilter: UInt8?
        var size: (Int32, Int32)?
        var resource: ScriptLocation?
        var placement: [Int32]?
        var enabled = false
    }

    // Preserve script-declared subtype for future save serialization.
    struct BarObject: Sendable {
        var resources: [ScriptLocation?] = [nil, nil, nil]
        var hitTrackSize: SIMD2<Int32>?
        var resourceLoadMode: Int32 = 0
        var childVolumeType: Int32?
        var enabled = false
        // Optional motion indices used only when constructing the research
        // preview. The native bar `e` command calls each child TImageScrollBar's
        // draw-gate method; it does not by itself prove `*Enable` is selected
        // as the active motion.
        var trackEnableMotion: Int32?
        var thumbEnableMotion: Int32?
        var progressEnableMotion: Int32?
        var maximum: Int32 = 100
        var value: Int32 = 0
        var transition: Int32 = 0
        // Native +0x103 and +0xfb: previous target and remaining transition ticks.
        var transitionStart: Int32 = 0
        var transitionRemaining: Int32 = 0
        var locked = false
        // Research guard: lock changes can select a different child motion.
        // Keep this sticky because unlocking does not restore the enable frame.
        var lockStateChanged = false
        mutating func setLock(_ value: Bool) {
            if locked != value { lockStateChanged = true }
            locked = value
        }
        var placement: [Int32] = [0, 0, 0]
        var dialogueLogPlacement: [Int32]?
        // The research hit candidate requires an explicit immediate placement.
        var placementSet = false
        mutating func setImmediatePlacement(_ value: [Int32]) {
            // 0x67eddc skips the child update when all target fields already match.
            if placement != value { placementSet = true }
            placement = value
        }
        var userIntegers: [Int: Int32] = [:]
        var userStrings: [Int: String] = [:]
        // Input-change marker; aging over native update cycles is not yet connected.
        var changeCyclesRemaining: Int32 = 0

        mutating func movePointer(to target: Int32, changeCycles: Int32) {
            transitionStart = value
            value = target
            transitionRemaining = max(0, transition)
            changeCyclesRemaining = changeCycles
        }
    }

    func visualAnchorTarget(_ reference: String) -> UInt64? {
        guard let expression = try? ScriptExpression.parse(reference) else { return nil }
        let name: String
        let index: Int
        switch expression {
        case .name(let raw):
            name = raw
            index = 0
        case .indexed(let raw, .literal(let text)):
            guard let value = ScriptExpression.integerTextCache(text), value >= 0 else { return nil }
            name = raw
            index = Int(value)
        default:
            return nil
        }
        let key = Data(asciiLower(name).utf8)
        guard !globalObjectAliases.contains(key), let elements = global[key]?.elements,
              elements.indices.contains(index), case .object(let target) = elements[index],
              images[target] != nil else { return nil }
        return target
    }

    func buttonIsKnownUnlocked(_ handle: UInt64) -> Bool {
        !unknownSavedButtonLocks.contains(handle) && buttonLocks[handle, default: 0] == 0
    }

    mutating func selectNativeButtonMotion(_ handle: UInt64, index: Int32, at tick: Int64,
                                          rowFlags: [UInt8]?) {
        buttonSelectedMembers[handle] = index
        buttonMotionStartTicks[handle] = tick
        if let rowFlags, rowFlags.count <= 256 {
            var flags = buttonLayerAuxiliaryFlags[handle] ?? Array(repeating: UInt8(1), count: 256)
            for (offset, value) in rowFlags.enumerated() { flags[offset] = value }
            buttonLayerAuxiliaryFlags[handle] = flags
            buttonSavedLayerTimeSnapshots[handle] = .init(times: Array(repeating: 0, count: 256),
                auxiliary: Array(repeating: 0, count: 256), visualTick: tick)
        } else if buttonHasExtendedContainerMetadata.contains(handle) {
            buttonLayerAuxiliaryFlags.removeValue(forKey: handle)
            buttonSavedLayerTimeSnapshots.removeValue(forKey: handle)
        } else {
            buttonLayerAuxiliaryFlags[handle] = Array(repeating: 1, count: 256)
            buttonSavedLayerTimeSnapshots[handle] = .init(times: Array(repeating: 0, count: 256),
                auxiliary: Array(repeating: 0, count: 256), visualTick: tick)
        }
    }

    func buttonArrayCount(_ raw: String) throws -> Int32 {
        let key = Data(asciiLower(raw).utf8)
        guard let binding = frames.last?.locals[key] ?? global[key],
              binding.elements.allSatisfy({ if case .object(let handle) = $0 { return buttons.contains(handle) }; return false })
        else { throw ResourceError.rejected("garr_requires_button_array") }
        return Int32(binding.elements.count)
    }
}
