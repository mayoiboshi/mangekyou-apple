import Foundation

extension Title03LocalResearchCheckpoint {
    package struct CameraGeneratorSnapshot: Codable, Sendable {
        package let index: Int32
        package let arguments: [Int32]
        package let active: Bool
        package let nativeOutputValues: [Float]?
        package let currentTime: UInt32
        package let startOffset: Int32

        init(_ request: ScriptStorage.GeneratorRequest) {
            index = request.index
            arguments = request.arguments
            active = request.active
            nativeOutputValues = request.nativeOutputValues
            currentTime = request.currentTime
            startOffset = request.startOffset
        }

        var request: ScriptStorage.GeneratorRequest {
            .init(index: index, arguments: arguments, active: active,
                  nativeOutputValues: nativeOutputValues, currentTime: currentTime,
                  startOffset: startOffset)
        }

        package func validate() throws {
            guard (0..<4).contains(index), arguments.count == 8,
                  currentTime <= 0x0fff_ffff,
                  nativeOutputValues.map({ $0.count == 3 && $0.allSatisfy(\.isFinite) }) ?? true else {
                throw ResourceError.rejected("title03_local_camera_generator_bounds")
            }
        }
    }

    package struct CameraGeneratorEntrySnapshot: Codable, Sendable {
        package let slot: Int32
        package let state: CameraGeneratorSnapshot
    }

    package struct CameraPlacementSnapshot: Codable, Sendable {
        package let location: Location
        package let nativeOperands: [Int32]
        package let duration: Int32
        package let easingMode: UInt8
        package let easingStrengthPercent: Int32
        package let easingStrength: Float
        package let targetComponents: [Float]

        init(_ request: ScriptStorage.CameraPlacementRequest) {
            location = Location(request.location)
            nativeOperands = request.nativeOperands
            duration = request.duration
            easingMode = request.easingMode
            easingStrengthPercent = request.easingStrengthPercent
            easingStrength = request.easingStrength
            targetComponents = request.targetComponents
        }

        var request: ScriptStorage.CameraPlacementRequest {
            .init(location: location.scriptLocation, nativeOperands: nativeOperands,
                  duration: duration, easingMode: easingMode,
                  easingStrengthPercent: easingStrengthPercent,
                  easingStrength: easingStrength, targetComponents: targetComponents)
        }

        package func validate() throws {
            guard nativeOperands.count == 9, targetComponents.count == 9,
                  targetComponents.allSatisfy(\.isFinite), easingMode <= 14,
                  easingStrength.isFinite,
                  location.byteOffset >= 0, location.byteLength > 0, location.lineNumber > 0,
                  [location.sourceSHA256, location.rangeSHA256].allSatisfy({
                      $0.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil
                  }) else {
                throw ResourceError.rejected("title03_local_camera_placement_bounds")
            }
        }
    }

    package struct CameraEasingSnapshot: Codable, Sendable {
        package let elapsed: Int32
        package let duration: Int32
        package let selector: UInt8
        package let strength: Float
        package let current: [Float]
        package let start: [Float]
        package let target: [Float]
        package let currentIsKnown: Bool

        init(_ state: ScriptStorage.CameraEasingState) {
            elapsed = state.elapsed
            duration = state.duration
            selector = state.selector
            strength = state.strength
            current = state.current
            start = state.start
            target = state.target
            currentIsKnown = state.currentIsKnown
        }

        func restore() -> ScriptStorage.CameraEasingState {
            var state = ScriptStorage.CameraEasingState()
            state.elapsed = elapsed
            state.duration = duration
            state.selector = selector
            state.strength = strength
            state.current = current
            state.start = start
            state.target = target
            state.currentIsKnown = currentIsKnown
            return state
        }

        package func validate() throws {
            guard duration >= 0, elapsed >= 0, elapsed <= duration, selector <= 14,
                  strength.isFinite, current.count == 9, start.count == 9, target.count == 9,
                  current.allSatisfy(\.isFinite), start.allSatisfy(\.isFinite),
                  target.allSatisfy(\.isFinite) else {
                throw ResourceError.rejected("title03_local_camera_easing_bounds")
            }
        }
    }

    package struct CameraColorSnapshot: Codable, Sendable {
        package let duration: Int32
        package let elapsed: Int32
        package let startRGB: Int32
        package let targetRGB: Int32
        package let startAlpha: Int32
        package let targetAlpha: Int32
        package let currentRGB: Int32
        package let currentAlpha: Int32

        init(_ state: ScriptStorage.CameraColorState) {
            duration = state.duration
            elapsed = state.elapsed
            startRGB = state.startRGB
            targetRGB = state.targetRGB
            startAlpha = state.startAlpha
            targetAlpha = state.targetAlpha
            currentRGB = state.currentRGB
            currentAlpha = state.currentAlpha
        }

        func restore() -> ScriptStorage.CameraColorState {
            var state = ScriptStorage.CameraColorState()
            state.duration = duration
            state.elapsed = elapsed
            state.startRGB = startRGB
            state.targetRGB = targetRGB
            state.startAlpha = startAlpha
            state.targetAlpha = targetAlpha
            state.currentRGB = currentRGB
            state.currentAlpha = currentAlpha
            return state
        }

        package func validate() throws {
            guard duration >= 0, elapsed >= 0, elapsed <= duration,
                  [startRGB, targetRGB, currentRGB].allSatisfy({ (0...0x00ff_ffff).contains($0) }),
                  [startAlpha, targetAlpha, currentAlpha].allSatisfy({ (0...255).contains($0) }) else {
                throw ResourceError.rejected("title03_local_camera_color_bounds")
            }
        }
    }

    package struct CameraStateSnapshot: Codable, Sendable {
        package let initialized: Bool
        package let motionRawMode: Int32?
        package let motionRawStrength: Int32?
        package let blendMode: Int32?
        package let textureFilter: UInt8
        package let textureFilterKnown: Bool
        package let priorityLower: Int32?
        package let priorityUpper: Int32?
        package let placementRequest: CameraPlacementSnapshot?
        package let easing: CameraEasingSnapshot
        package let color: CameraColorSnapshot
        package let generatorRequests: [CameraGeneratorEntrySnapshot]
        package let generatorFilterRequests: [String]
        package let generatorFilterStates: [CameraGeneratorSnapshot?]

        init(storage: ScriptStorage) throws {
            initialized = storage.cameraInitialized
            motionRawMode = storage.cameraMotion?.mode
            motionRawStrength = storage.cameraMotion?.strength
            blendMode = storage.cameraBlendMode
            textureFilter = storage.cameraTextureFilter
            textureFilterKnown = storage.cameraTextureFilterKnown
            priorityLower = storage.cameraPriorities?.lower
            priorityUpper = storage.cameraPriorities?.upper
            placementRequest = storage.cameraPlacementRequest.map(CameraPlacementSnapshot.init)
            easing = CameraEasingSnapshot(storage.cameraEasingState)
            color = CameraColorSnapshot(storage.cameraColorState)
            generatorRequests = storage.cameraGeneratorRequests.sorted { $0.key < $1.key }.map {
                .init(slot: $0.key, state: CameraGeneratorSnapshot($0.value))
            }
            generatorFilterRequests = storage.cameraGeneratorFilterRequests
            generatorFilterStates = storage.cameraGeneratorFilterStates.map { $0.map(CameraGeneratorSnapshot.init) }
            try validate()
        }

        package func validate() throws {
            guard (motionRawMode == nil) == (motionRawStrength == nil),
                  (priorityLower == nil) == (priorityUpper == nil),
                  priorityLower.map({ lower in priorityUpper.map { lower < $0 } ?? false }) ?? true,
                  blendMode.map({ (0...14).contains($0) }) ?? true,
                  generatorRequests.count <= 4, generatorFilterRequests.count <= 4,
                  generatorFilterStates.count <= 4,
                  generatorFilterRequests.allSatisfy({ $0.utf8.count <= 4096 && !$0.utf8.contains(0) }) else {
                throw ResourceError.rejected("title03_local_camera_state_bounds")
            }
            try easing.validate()
            try color.validate()
            if let placementRequest { try placementRequest.validate() }
            var slots = Set<Int32>()
            for entry in generatorRequests {
                guard (0..<4).contains(entry.slot), slots.insert(entry.slot).inserted else {
                    throw ResourceError.rejected("title03_local_camera_generator_slot_bounds")
                }
                try entry.state.validate()
            }
            for state in generatorFilterStates.compactMap({ $0 }) { try state.validate() }
        }

        func restore(into storage: inout ScriptStorage) throws {
            try validate()
            storage.cameraInitialized = initialized
            if let motionRawMode, let motionRawStrength {
                storage.cameraMotion = (mode: motionRawMode, strength: motionRawStrength)
            } else {
                storage.cameraMotion = nil
            }
            storage.cameraBlendMode = blendMode
            storage.cameraTextureFilter = textureFilter
            storage.cameraTextureFilterKnown = textureFilterKnown
            if let priorityLower, let priorityUpper {
                storage.cameraPriorities = (lower: priorityLower, upper: priorityUpper)
            } else {
                storage.cameraPriorities = nil
            }
            storage.cameraPlacementRequest = placementRequest?.request
            storage.cameraEasingState = easing.restore()
            storage.cameraColorState = color.restore()
            storage.cameraGeneratorRequests = Dictionary(uniqueKeysWithValues: generatorRequests.map {
                ($0.slot, $0.state.request)
            })
            storage.cameraGeneratorFilterRequests = generatorFilterRequests
            storage.cameraGeneratorFilterStates = generatorFilterStates.map { $0?.request }
        }
    }
}
