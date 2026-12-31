import Foundation

extension ScriptStorage {
    struct CameraPlacementRequest: Sendable {
        let location: ScriptLocation
        // Third-title p dispatch stores its first nine operands without assigning axis names.
        let nativeOperands: [Int32]
        // Native operand 10 is the easing duration; operand 11 is not read by this title's p arm.
        let duration: Int32
        let easingMode: UInt8
        let easingStrengthPercent: Int32
        let easingStrength: Float
        // Native target float order; semantic axis names remain intentionally unassigned.
        let targetComponents: [Float]
    }

    struct CameraColorState: Sendable, Equatable {
        var duration: Int32 = 0
        var elapsed: Int32 = 0
        var startRGB: Int32 = 0
        var targetRGB: Int32 = 0
        var startAlpha: Int32 = 0
        var targetAlpha: Int32 = 0
        var currentRGB: Int32 = 0
        var currentAlpha: Int32 = 0

        mutating func setRequest(alpha rawAlpha: Int32, rgb rawRGB: Int32, duration rawDuration: Int32) {
            duration = max(0, rawDuration)
            elapsed = 0
            startRGB = currentRGB
            targetRGB = Int32(bitPattern: UInt32(bitPattern: rawRGB) & 0x00ff_ffff)
            startAlpha = currentAlpha
            targetAlpha = min(255, max(0, rawAlpha))
            if duration == 0 {
                currentRGB = targetRGB
                currentAlpha = targetAlpha
            }
        }

        mutating func advance(ticks: Int32) {
            guard ticks > 0 else { return }
            if duration > 0 {
                elapsed = min(duration, elapsed > Int32.max - ticks ? Int32.max : elapsed + ticks)
            }
            updateCurrent()
        }

        mutating func updateCurrent() {
            let progress: Int64 = duration > 1
                ? min(Int64(Int32.max), Int64(elapsed) * 256 / Int64(duration))
                : 256
            func interpolate(_ start: Int32, _ target: Int32) -> Int32 {
                let value = Int64(start) * (256 - progress) + Int64(target) * progress
                return Int32(value >> 8)
            }
            func interpolateRGB(_ start: Int32, _ target: Int32) -> Int32 {
                var result: Int32 = 0
                for shift in [0, 8, 16] {
                    let a = (start >> shift) & 0xff
                    let b = (target >> shift) & 0xff
                    result |= interpolate(a, b) << shift
                }
                return result
            }
            currentRGB = interpolateRGB(startRGB, targetRGB)
            currentAlpha = interpolate(startAlpha, targetAlpha)
        }

        func serializedRecord() -> Data {
            var bytes = Data()
            for value in [Int32(1), duration, elapsed, startRGB, targetRGB, startAlpha, targetAlpha] {
                var little = value.littleEndian
                withUnsafeBytes(of: &little) { bytes.append(contentsOf: $0) }
            }
            return bytes
        }

        static func restored(from bytes: Data) throws -> Self {
            guard bytes.count == 28 else { throw ResourceError.rejected("legacy_camera_color_record_length") }
            func word(_ offset: Int) -> Int32 {
                Int32(littleEndian: bytes.withUnsafeBytes {
                    $0.loadUnaligned(fromByteOffset: offset, as: Int32.self)
                })
            }
            let version = word(0)
            let duration = word(4)
            let elapsed = word(8)
            let startRGB = word(12)
            let targetRGB = word(16)
            let startAlpha = word(20)
            let targetAlpha = word(24)
            guard version == 1, duration >= 0, elapsed >= 0, elapsed <= duration,
                  (0...0x00ff_ffff).contains(startRGB), (0...0x00ff_ffff).contains(targetRGB),
                  (0...255).contains(startAlpha), (0...255).contains(targetAlpha) else {
                throw ResourceError.rejected("legacy_camera_color_state_outside_profile")
            }
            var state = Self(duration: duration, elapsed: elapsed, startRGB: startRGB,
                targetRGB: targetRGB, startAlpha: startAlpha, targetAlpha: targetAlpha)
            state.updateCurrent()
            return state
        }
    }

    /// Candidate live easing state for the nested TImoCameraMatrix request.
    /// Current/start/target arrays are kept in the native channel order.
    struct CameraEasingState: Sendable {
        static let initialComponents: [Float] = [0, 0, 0, 1, 1, 1, 0, 0, 0]
        var elapsed: Int32 = 0
        var duration: Int32 = 0
        var selector: UInt8 = 0
        var strength: Float = 1
        var current: [Float] = [0, 0, 0, 1, 1, 1, 0, 0, 0]
        var start: [Float] = [0, 0, 0, 1, 1, 1, 0, 0, 0]
        var target: [Float] = [0, 0, 0, 1, 1, 1, 0, 0, 0]
        var currentIsKnown = true

        mutating func setRequest(duration rawDuration: Int32, selector: UInt8,
                                 strength: Float, target components: [Float]) throws {
            guard components.count == 9 else {
                throw ResourceError.rejected("title03_camera_easing_target_count")
            }
            self.selector = selector
            self.strength = strength
            let resolvedDuration = max(0, rawDuration)
            guard resolvedDuration != duration || components != target else { return }
            duration = resolvedDuration
            elapsed = 0
            start = current
            target = components
            if resolvedDuration == 0 {
                start = components
                current = components
                currentIsKnown = true
            }
        }

        mutating func advance(ticks: Int32) {
            guard ticks > 0, duration > 0 else { return }
            let priorSampleKnown = currentIsKnown
            let remaining = duration - elapsed
            elapsed = ticks >= remaining ? duration : elapsed + ticks
            switch selector {
            case 0:
                // FUN_0051e300 selector 0 returns the start value until t >= 1.
                current = elapsed >= duration ? target : start
                currentIsKnown = priorSampleKnown || elapsed >= duration
            case 1:
                // FUN_004a2ccc computes start * (1 - t) + target * t.
                let ratio = Double(elapsed) / Double(duration)
                current = zip(start, target).map { pair in
                    let (from, to) = pair
                    return from == to ? from : Float(Double(from) * (1 - ratio) + Double(to) * ratio)
                }
                currentIsKnown = priorSampleKnown || elapsed >= duration
            default:
                // FUN_0051e300 clamps t >= 1 before selector dispatch and returns the
                // target operand. Unmapped curves remain unknown only before that endpoint.
                if elapsed >= duration {
                    current = target
                    currentIsKnown = true
                } else {
                    currentIsKnown = false
                }
            }
        }

        func serializedRecord() throws -> Data {
            guard currentIsKnown, elapsed >= 0, duration >= elapsed, strength.isFinite,
                  current.count == 9, start.count == 9, target.count == 9,
                  current.allSatisfy(\.isFinite), start.allSatisfy(\.isFinite),
                  target.allSatisfy(\.isFinite) else {
                throw ResourceError.rejected("title03_camera_easing_live_state_unavailable")
            }
            var bytes = Data()
            func appendWord(_ value: Int32, to data: inout Data) {
                var little = value.littleEndian
                withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
            }
            func appendFloat(_ value: Float, to data: inout Data) {
                var little = value.bitPattern.littleEndian
                withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
            }
            appendWord(2, to: &bytes)
            appendWord(elapsed, to: &bytes)
            appendWord(duration, to: &bytes)
            bytes.append(selector)
            appendFloat(strength, to: &bytes)
            for values in [current, start, target] {
                for value in values { appendFloat(value, to: &bytes) }
            }
            guard bytes.count == 125 else {
                throw ResourceError.rejected("title03_camera_easing_record_length")
            }
            return bytes
        }

        /// Restricted FUN_0051d428/FUN_0051d6f4 V5 matrix-buffer candidate.
        /// For unit scale and zero rotation, their 4x4 products reduce to the
        /// inverse/forward translation matrices after the shared camera offset cancels.
        func serializedMatrixBufferCandidate() throws -> Data {
            guard current.count == 9, current.allSatisfy(\.isFinite),
                  current[3] == 1, current[4] == 1, current[5] == 1,
                  current[6] == 0, current[7] == 0, current[8] == 0,
                  current[0..<3].allSatisfy({ abs($0) <= 16_777_216 && $0.rounded(.towardZero) == $0 }) else {
                throw ResourceError.rejected("legacy_camera_matrix_buffer_outside_profile")
            }
            var inverse = [Float](repeating: 0, count: 16)
            var forward = [Float](repeating: 0, count: 16)
            for offset in [0, 5, 10, 15] {
                inverse[offset] = 1
                forward[offset] = 1
            }
            for axis in 0..<3 {
                inverse[12 + axis] = -current[axis]
                forward[12 + axis] = current[axis]
            }
            var bytes = Data()
            for value in inverse + forward {
                var little = value.bitPattern.littleEndian
                withUnsafeBytes(of: &little) { bytes.append(contentsOf: $0) }
            }
            guard bytes.count == 128 else {
                throw ResourceError.rejected("legacy_camera_matrix_buffer_length")
            }
            return bytes
        }
    }

    /// FUN_0051e5c8 translates the camera's raw mm mode to the easing mode
    /// copied into the active p request at FUN_0051df6c.
    static func title03CameraEasingMode(rawMode: Int32) -> UInt8 {
        switch rawMode {
        case 0: return 0
        case 1, 2, 5, 6, 9, 10, 11: return 1
        case 3: return 2
        case 4: return 7
        case 7: return 3
        case 8: return 8
        case 12: return 12
        case 13: return 13
        case 14: return 14
        case 15: return 4
        case 16: return 9
        case 17: return 5
        case 18: return 10
        case 19: return 6
        case 20: return 11
        default: return 1
        }
    }

    /// FUN_0051e92c applies these transforms before passing the nine targets to FUN_0051df6c.
    /// Slots stay in native order; this intentionally does not assign position/scale/rotation names.
    static func title03CameraTargetComponents(operands: [Int32]) throws -> [Float] {
        guard operands.count == 9 else {
            throw ResourceError.rejected("title03_camera_target_operand_count")
        }
        return [
            Float(operands[0]),
            Float(operands[1]),
            Float(0 &- operands[2]),
            Float(Double(max(1, operands[3])) * 0.01),
            Float(Double(max(1, operands[4])) * 0.01),
            Float(Double(max(1, operands[5])) * 0.01),
            Float(Double(operands[6]) / 360.0),
            Float(Double(operands[7]) / 360.0),
            Float(Double(operands[8]) / 360.0)
        ]
    }

    /// The p setter clamps mm strength and converts the integer percentage to a native float.
    static func title03CameraEasingStrength(rawStrength: Int32) -> Float {
        Float(Double(min(200, max(0, rawStrength))) * 0.01)
    }

    struct GeneratorRequest: Sendable {
        let index: Int32
        let arguments: [Int32]
        let active: Bool
        // TGenerator +0x24/+0x28/+0x2c outputs, kept apart from its inputs.
        var nativeOutputValues: [Float]? = nil
        var nativeDuration: Int32 { max(1, arguments.count > 1 ? arguments[1] : 0) }
        // Native +0x10/+0x14/+0x18 values after the g unit conversion;
        // names/axes are intentionally not assigned.
        var nativeScaledValues: [Float] {
            guard arguments.count == 8 else { return [] }
            let unit = Self.nativeUnitScale(arguments[6])
            return arguments[3...5].map { Self.scaledNativeOperand($0, unit: unit) }
        }

        static func nativeUnitScale(_ mode: Int32) -> Float {
            switch mode {
            case 1: return Float(bitPattern: 0x3c23_d70a)
            case 2: return Float(bitPattern: 0x3b36_0b61)
            default: return 1
            }
        }

        static func scaledNativeOperand(_ value: Int32, unit: Float) -> Float {
            // 0x51eb9c multiplies the integer by the stored Single unit,
            // rounding once on the store. The exact integer product fits Int64.
            let significand = Int64((unit.bitPattern & 0x007f_ffff) | 0x0080_0000)
            let product = Int64(value) * significand
            return Float(sign: product < 0 ? .minus : .plus,
                         exponent: unit.exponent - 23, significand: Float(product.magnitude))
        }
        // Native +0x04 is a wrapping frame-tick counter advanced by the owner update loop.
        var currentTime: UInt32 = 1
        // Native +0x20 is the request's start offset within the owner clock.
        var startOffset: Int32 = 0

        /// Candidate third-title `g` mapping to a native TGenerator record.
        /// The image dispatcher derives active from the ease operand; the camera
        /// dispatcher passes its tenth operand separately through activeOperand.
        static func title03Candidate(index: Int32, arguments: [Int32],
                                     activeOperand: Int32? = nil) throws -> Self {
            guard arguments.count == 8 else {
                throw ResourceError.rejected("title03_generator_operand_count")
            }
            let slot = min(3, max(0, index))
            var mapped = arguments
            if !(0...12).contains(mapped[0]) { mapped[0] = 0 }
            if !(0...2).contains(mapped[6]) { mapped[6] = 0 }
            if !(0...6).contains(mapped[7]) { mapped[7] = 0 }
            let rawDuration = mapped[1]
            return Self(index: slot, arguments: mapped,
                        active: (activeOperand.map { $0 == 1 } ?? (mapped[7] == 1)) || rawDuration < 0,
                        currentTime: rawDuration <= 0 ? 1 : 0)
        }
    }

    mutating func tGeneratorRandomTable() -> [UInt32] {
        if let nativeTGeneratorRandomTable, nativeTGeneratorRandomTable.count == 1024 {
            return nativeTGeneratorRandomTable
        }
        var generator = SystemRandomNumberGenerator()
        var values: [UInt32] = []
        values.reserveCapacity(1024)
        for _ in 0..<1024 {
            values.append(UInt32.random(in: 0..<UInt32(Int32.max), using: &generator))
        }
        nativeTGeneratorRandomTable = values
        return values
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

        static func canSample(mode: UInt8, strength: Int32, thirdTitle: Bool = false) -> Bool {
            mode == 1 || ((mode == 3 || (thirdTitle && mode == 7)) && (0...1000).contains(strength))
        }

        func sampleSavedAxis(from origin: Int32, to target: Int32, mode: UInt8 = 1, strength: Int32 = 100) -> Int32 {
            let rounding: FloatingPointRoundingRule = mode == 7 ? .toNearestOrAwayFromZero : .toNearestOrEven
            return Int32(sampleAxis(from: origin, to: target, mode: mode, strength: strength).rounded(rounding))
        }

        func sampleAxis(from origin: Int32, to target: Int32, mode: UInt8 = 1, strength: Int32 = 100) -> Float {
            let fraction = quantizedProgress
            func easeOut(_ value: Double) -> Double {
                // 0x5ac36b stores the normalized strength as Single; 0x50ba30
                // rounds the exponent and eased fraction to Single as well.
                let normalized = Float(Double(strength) / 100)
                let exponent = Float(1 + 1.4 * Double(normalized))
                return Double(Float(1 - pow(1 - value, Double(exponent))))
            }
            if mode == 7 {
                // Title 3's 0x4a2e00 uses a Single midpoint. The first half
                // calls the ease-out path and the second its reversed ease-in path.
                let midpoint = Double(Float((Double(origin) + Double(target)) * 0.5))
                if fraction < 0.5 {
                    let progress = easeOut(fraction * 2)
                    return Float(Double(origin) * (1 - progress) + midpoint * progress)
                }
                let progress = easeOut(1 - (fraction - 0.5) * 2)
                let distance = Double(Float(Double(target) - midpoint))
                let displacement = Float(distance * (1 - progress))
                return Float(midpoint + Double(displacement))
            }
            let progress = mode == 3 ? easeOut(fraction) : fraction
            return Float(Double(origin) * (1 - progress) + Double(target) * progress)
        }
    }

    struct MotionSettings: Sendable {
        var mode: UInt8
        var strength: Int32
    }

    struct ImageTransform: Sendable {
        static let identity = Self(depth: 0, scale: [100, 100, 100], rotation: [0, 0, 0], loop: 0)

        let depth: Int32
        let scale: [Int32]
        let rotation: [Int32]
        let loop: Int32
    }

    struct ImageObject: Sendable {
        var generatorRequests: [Int32: GeneratorRequest] = [:]
        var generatorFilterRequests: [String] = []
        // Only the statically decoded single `mode` descriptor is tracked;
        // nil means the group is absent or outside this candidate profile.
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
        var uniformABMPCanvasSHA256: String?
        var boundImages: [Int32: ScriptLocation] = [:]
        var boundImageNames: [Int32: String] = [:]
        var extendedScalarValues: [Int: Float] = [:]
        var filterOverrides: [Int32: String] = [:]
        var playbackSpeed: Int32?
        var animationSpeed: Int32?
        // Inferred raw third-title tab field; native renderer semantics remain unnamed.
        var nativeTabParameter: Int32?
        // Current unscaled scene speed written by FUN_00515358 at scene +0xc3d.
        var nativeRuntimeActionSpeed: Int32?
        // Inferred raw third-title vtn value, stored at scene +0xc46 with +1 encoding.
        var nativeVtnValue: Int32?
        // Inferred third-title sp pair; raw words are preserved without naming
        // their renderer semantics.
        var nativeSPParameters: SIMD2<Int32>?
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
        // Third-title V5 persists the static color words inside its copied image scene.
        // This marker is set only when the title03 `col` candidate has no active RGB transition.
        var title03ColorSceneState = false
        var blendMode: Int32?
        var textureFilter: Int32?
        mutating func setNativeBlendMode(_ value: Int32) {
            blendMode = value
            extendedScalarValues[12] = Float(bitPattern: UInt32(bitPattern: value))
        }
        mutating func setNativeTextureFilter(_ value: Int32) {
            let byte = UInt8(truncatingIfNeeded: value)
            textureFilter = Int32(byte)
            let previous = extendedScalarValues[13]?.bitPattern ?? 0
            extendedScalarValues[13] = Float(bitPattern: (previous & 0xffff_ff00) | UInt32(byte))
        }
        mutating func setNativeExtendedScalarValue(index: Int, value: Float) {
            extendedScalarValues[index] = value
            if index == 12 { blendMode = Int32(bitPattern: value.bitPattern) }
            if index == 13 { textureFilter = Int32(UInt8(truncatingIfNeeded: value.bitPattern)) }
        }
        mutating func setNativeExtendedScalarValues(_ values: [Int: Int32]) {
            extendedScalarValues = values.mapValues(Float.init)
            if let value = extendedScalarValues[12] { blendMode = Int32(bitPattern: value.bitPattern) }
            if let value = extendedScalarValues[13] {
                textureFilter = Int32(UInt8(truncatingIfNeeded: value.bitPattern))
            }
        }
        var drawChannel: Int32?
        var inputMask: Int32?
        var outputMask: Int32?
        var miFlag: UInt8 = 0
        var resource: ScriptLocation?
        // Resource name from the load operand or serialized object record.
        var resourceName: String?
        // Exact nonempty V5 scene path, retained separately from catalog-normalized identity.
        var legacySerializedResourceName: String?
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

        var canUseStandaloneVideoClock: Bool {
            guard isTheoraResource, let standaloneVideoDuration else { return false }
            return StandaloneVideoClockCandidate.supportsDirectSurfaceFilters(
                filterOverrides, source: resource, duration: standaloneVideoDuration)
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
                  let duration = standaloneVideoDuration, duration > 0,
                  layerClockRemainder == 0, restoredMotionThreshold == nil, restoredMotionRemainder == 0,
                  let snapshot = savedLayerTimeSnapshot, snapshot.visualTick == tick,
                  snapshot.times.count == 256, snapshot.auxiliary.count == 256,
                  snapshot.auxiliary.allSatisfy({ $0 == 0 }),
                  snapshot.times.dropFirst().allSatisfy({ $0 == 0 }),
                  let elapsed = motionElapsedHundredths(at: tick), elapsed >= 0, elapsed % 100 == 0 else { return nil }
            let position = Int32((elapsed / 100) % Int64(duration))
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

    mutating func markTitle03ButtonTailUnknown(_ handle: UInt64) {
        guard buttons.contains(handle) else { return }
        buttonLegacyClickCountdowns.removeValue(forKey: handle)
        buttonLegacyTailUnknown.insert(handle)
    }

    static func title03ButtonClickCountdown(in tail: Data, isSystemButton: Bool) -> UInt8? {
        let offset = title03ButtonClickCountdownOffset
        guard tail.count == title03ButtonTailByteCount,
              tail.prefix(offset).allSatisfy({ $0 == 0 }),
              tail.dropFirst(offset + 1).allSatisfy({ $0 == 0 }) else { return nil }
        let countdown = tail[tail.startIndex + offset]
        return countdown <= (isSystemButton ? title03ButtonClickCountdownStart : 0) ? countdown : nil
    }

    mutating func recordTitle03SystemButtonClick(_ handle: UInt64) {
        // 0x522da1 -> 0x524aac -> 0x51b1f2 sets the click before 0x54c7ca
        // updates the sbtn class. The Save callback sees the countdown at 3.
        if buttonLegacyClickCountdowns[handle] != nil {
            buttonLegacyClickCountdowns[handle] = Self.title03ButtonClickCountdownStart
        }
        advanceTitle03ButtonClickCountdowns()
    }

    mutating func advanceTitle03ButtonClickCountdowns() {
        // 0x51b33d decrements once per button update, independently of elapsed time.
        for (handle, countdown) in buttonLegacyClickCountdowns where countdown > 0 {
            buttonLegacyClickCountdowns[handle] = countdown - 1
        }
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
