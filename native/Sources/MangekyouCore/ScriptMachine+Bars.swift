import Foundation

extension ScriptMachine {
    package struct UnrenderedBarSnapshot: Encodable, Sendable {
        package let handle: UInt64
        package let resources: [ScriptLocation?]
        package let resourceLoadMode: Int32
        package let childVolumeType: Int32?
        package let trackEnableMotion: Int32?
        package let thumbEnableMotion: Int32?
        package let progressEnableMotion: Int32?
        package let callbackName: String?
        package let hitTrackSize: SIMD2<Int32>?
        package let placement: [Int32]
        package let placementSet: Bool
        package let value: Int32
        package let maximum: Int32
        package let locked: Bool
        package let lockStateChanged: Bool
        package let transitionStart: Int32
        package let transitionDuration: Int32
        package let transitionRemaining: Int32
        let rendering: EvidenceStatus = .unsupported
        let pointerInput: EvidenceStatus = .unsupported
    }

    public struct SoundmodeBarControl: Sendable, Identifiable {
        public let handle: UInt64
        public let callbackName: String
        public let origin: SIMD2<Int32>
        public let trackSize: SIMD2<Int32>
        public let value: Int32
        public let maximum: Int32
        public let locked: Bool
        public let track: ScriptLocation
        public let knob: ScriptLocation?
        public let knobLength: Int32
        public let progress: ScriptLocation?
        public let priority: Int32
        public var id: UInt64 { handle }
    }

    private static let configurationBarTracks: [String: Int32] = [
        "0a5c07bb6ed69a5048230ecfa4993963731578ea74e73961d30c2a83f0476f91": 480,
        "c92a80445f881fd2434e3bb9477b7df29a3947e1b2f14a04670c3ab8af6f6b81": 256
    ]

    private static let configurationBarCallbacks: Set<String> = [
        "@@!autospeed", "@@!bgmvolume", "@@!mastervolume", "@@!movievolume",
        "@@!sevolume", "@@!syssevolume", "@@!windowalpha", "@@!textspeed", "@@!voicevolume",
        "@@!bgmdown", "@@!carsol_speed"
    ]

    private static let configurationBarKnob =
        "2291eefbba8f51633dd3103351034d53869c089154a5c02aa606e8bcb5dbc541"

    package static let configurationFontPreviewDigest =
        "04fcfea49473ef8d2be54d184a299a5a0e5f94fb3e3641b0d345de1e98257f69"

    package static let configurationOpacityPreviewDigest =
        "1577f50ad29921099456c3bc2f659ad2a686a65724bfa3752da5c2e6288c423f"

    package var configurationMessageAlpha: UInt8? {
        guard let control = soundmodeBarControls.first(where: { $0.callbackName == "@@!windowalpha" })
        else { return nil }
        return UInt8(clamping: Int64(control.value) * 255 / Int64(control.maximum))
    }

    package mutating func prepareSnowSceneMessageAlpha() throws -> [Int32]? {
        let snowStartupDigest = "793c5f20ea7b732168e3211642853e19c4a4be969f2aab84f660616f3c7294d1"
        guard repository?.loadedSourceSnapshots.contains(where: {
            $0.sourceFile == "data0.pack/startup.s" && $0.sourceSHA256 == snowStartupDigest
        }) == true else { return nil }
        let keys = ["MessageAlpha", "MessageAlpha1", "MessageAlpha2", "MessageAlpha3"]
        let values = try keys.map { key in
            if let value = storage.configMessageOverrides[key] { return value }
            let configured = try storage.configuration?.value(for: key)
            return configured.flatMap(ScriptExpression.integerTextCache) ?? 255
        }
        // The capture renderer applies these values to named motion layers and textures.
        storage.configMessageAlphaNeedsRendering = false
        return values
    }

    public var soundmodeBarControls: [SoundmodeBarControl] {
        unrenderedBarSnapshots.compactMap { bar in
            guard let callback = bar.callbackName, let size = bar.hitTrackSize,
                  bar.placementSet, bar.placement.count >= 3,
                  size.x > 0, size.y > 0,
                  bar.resources.count == 3, let track = bar.resources[1],
                  bar.maximum > 0 else { return nil }
            let knob = bar.resources[0]
            let name = asciiLower(callback)
            let legacyBar = knob?.sourceSHA256 == Self.configurationBarKnob &&
                Self.configurationBarTracks[track.sourceSHA256] == size.x && size.y == 32
            let snowBar = knob?.sourceSHA256 == "79ed63e9d3e00bf156380933ce5a47df97dea191a6b7e90afbe23fd580942990" &&
                track.sourceSHA256 == "fbbf5048ddd31eca9c702e44c10bc5149e5088170c41b98d56a4867db4b005fa" &&
                size == SIMD2(450, 20)
            let isConfiguration = (legacyBar || snowBar) && Self.configurationBarCallbacks.contains(name)
            guard isConfiguration || SoundmodeBarPointerCandidate.supports(callback: callback,
                trackSHA256: track.sourceSHA256, trackSize: size) else { return nil }
            return .init(handle: bar.handle, callbackName: name,
                         origin: SIMD2(bar.placement[0], bar.placement[1]), trackSize: size, value: bar.value,
                         maximum: bar.maximum, locked: bar.locked, track: track,
                         knob: isConfiguration ? knob : nil, knobLength: isConfiguration ? (snowBar ? 24 : 32) : 0,
                         progress: bar.resources[2], priority: bar.placement[2])
        }
    }

    package var unrenderedBarSnapshots: [UnrenderedBarSnapshot] {
        storage.bars.keys.sorted().compactMap { handle in
            guard let bar = storage.bars[handle], bar.enabled else { return nil }
            return .init(handle: handle, resources: bar.resources, resourceLoadMode: bar.resourceLoadMode,
                         childVolumeType: bar.childVolumeType, trackEnableMotion: bar.trackEnableMotion,
                         thumbEnableMotion: bar.thumbEnableMotion, progressEnableMotion: bar.progressEnableMotion,
                         callbackName: bar.userStrings[0], hitTrackSize: bar.hitTrackSize,
                         placement: bar.placement, placementSet: bar.placementSet,
                         value: bar.value, maximum: bar.maximum, locked: bar.locked, lockStateChanged: bar.lockStateChanged,
                         transitionStart: bar.transitionStart,
                         transitionDuration: bar.transition, transitionRemaining: bar.transitionRemaining)
        }
    }

    public struct DialogueLogScrollbar: Encodable, Sendable {
        public static let trackWidth: Int32 = 34
        public static let trackHeight: Int32 = 528
        public static let knobWidth: Int32 = 24
        public static let knobHeight: Int32 = 47
        fileprivate let handle: UInt64
        public let track: ScriptLocation
        public let knob: ScriptLocation
        public let x: Int32
        public let y: Int32
        public let priority: Int32
        public let value: Int32
        public let maximum: Int32
        public let locked: Bool
        public let knobOffset: Int32
    }

    public var dialogueLogScrollbar: DialogueLogScrollbar? {
        guard isWaitingInDialogueLog, case .object(let handle) = try? storage.read("ScrollBar"),
              let bar = storage.bars[handle], bar.enabled, bar.resourceLoadMode == 1,
              bar.userStrings[0].map(asciiLower) == "@@!bar", bar.resources.count == 3,
              let knob = bar.resources[0], let track = bar.resources[1], bar.resources[2] == nil,
              knob.sourceSHA256 == "f4f238be53e65eddc88edea69066997baae63ca63ca4f0c409cd4010685dbc0f",
              track.sourceSHA256 == "49a4d1956f6081a3942a2c1bbe78e5f273f7994613c29546e03f6cd28c17c879",
              let placement = bar.placementSet ? bar.placement : bar.dialogueLogPlacement,
              let geometry = BarPointerGeometry(knobLength: DialogueLogScrollbar.knobHeight,
                                                trackLength: DialogueLogScrollbar.trackHeight, maximum: bar.maximum),
              let ratio = BarMotionSampling.animationTime(start: bar.transitionStart, target: bar.value,
                  maximum: bar.maximum, duration: max(0, bar.transition), remaining: bar.transitionRemaining,
                  animationDuration: 1, easing: .power) else { return nil }
        // The vertical branch at 0x67ec21 uses the interpolated ratio along the Y axis.
        let knobOffset = Int32((Float(geometry.end - geometry.start) * ratio).rounded(.toNearestOrEven))
        return .init(handle: handle, track: track, knob: knob, x: placement[0], y: placement[1], priority: placement[2],
                     value: bar.value, maximum: bar.maximum, locked: bar.locked, knobOffset: knobOffset)
    }

    @discardableResult
    public mutating func dispatchDialogueLogScrollbar(y: Int32) throws -> Bool {
        guard let scrollbar = dialogueLogScrollbar else {
            throw ResourceError.rejected("dialogue_log_scrollbar_unavailable")
        }
        guard !scrollbar.locked, scrollbar.maximum > 0,
              let geometry = BarPointerGeometry(knobLength: DialogueLogScrollbar.knobHeight,
                                                trackLength: DialogueLogScrollbar.trackHeight, maximum: scrollbar.maximum),
              let value = geometry.value(pointer: y, origin: scrollbar.y, rounding: .nearestEven),
              value != scrollbar.value else { return false }
        try dispatchStopCallback()
        // 0x67e41f sets the value; 0x67e424 marks it for the existing gsc callback.
        storage.bars[scrollbar.handle]?.movePointer(to: value, changeCycles: 4)
        return true
    }

    package func unrenderedBarSnapshot(named name: String) throws -> UnrenderedBarSnapshot {
        guard inspectUnrenderedBars, case .object(let handle) = try storage.read(name),
              let snapshot = unrenderedBarSnapshots.first(where: { $0.handle == handle }) else {
            throw ResourceError.rejected("unrendered_bar_not_available")
        }
        return snapshot
    }

    package var unrenderedButtonLineAdvanceCount: Int {
        storage.buttonText.values.reduce(0) { total, button in
            total + button.pendingOutput.filter {
                if case .directive("n", let operands) = $0 { return operands.count == 1 }
                return false
            }.count
        }
    }

    package func researchButtonTextOperationCounts(_ handle: UInt64) -> (pending: Int, committed: Int, text: Int, parameterizedNewlines: Int)? {
        guard let message = storage.buttonText[handle], storage.buttonTextBounds[handle] != nil else { return nil }
        let operations = message.committedOutput + message.pendingOutput
        return (message.pendingOutput.count, message.committedOutput.count,
                operations.filter { if case .text = $0 { return true }; return false }.count,
                operations.filter { if case .directive("n", let values) = $0 { return !values.isEmpty }; return false }.count)
    }

    package func researchButtonTextShape(_ handle: UInt64) -> (bounds: [Int32], operations: [String])? {
        guard let message = storage.buttonText[handle], let bounds = storage.buttonTextBounds[handle] else { return nil }
        let operations = message.committedOutput.map { operation in
            switch operation {
            case .text(let value): return "text_length:\(value.utf16.count)"
            case .ruby(let base, let annotation): return "ruby_lengths:\(base.utf16.count),\(annotation.utf16.count)"
            case .directive(let name, let operands): return name + ":" + operands.map(String.init).joined(separator: ",")
            }
        }
        return (bounds, operations)
    }
}
