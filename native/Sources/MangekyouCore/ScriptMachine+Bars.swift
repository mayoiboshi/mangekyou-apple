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
        public let progress: ScriptLocation?
        public let priority: Int32
        public var id: UInt64 { handle }
    }

    private static let configurationBarTracks: [String: Int32] = [
        "0a5c07bb6ed69a5048230ecfa4993963731578ea74e73961d30c2a83f0476f91": 480,
        "c92a80445f881fd2434e3bb9477b7df29a3947e1b2f14a04670c3ab8af6f6b81": 256
    ]

    private static let firstConfigurationTracks: [String: Int32] = [
        "d9686693ae89737a1f9a4f8a0d0dd62fccbfc422a19d4cd42263f8380daefd92": 480,
        "a6e2cf49ea273bdce90689b34f68f2c1bdf2e6b784c3f43f3d36e6644de12a4f": 256
    ]

    private static let configurationBarCallbacks: Set<String> = [
        "@@!autospeed", "@@!bgmvolume", "@@!mastervolume", "@@!movievolume",
        "@@!sevolume", "@@!syssevolume", "@@!windowalpha", "@@!textspeed", "@@!voicevolume"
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

    public var soundmodeBarControls: [SoundmodeBarControl] {
        unrenderedBarSnapshots.compactMap { bar in
            guard let callback = bar.callbackName, let size = bar.hitTrackSize,
                  bar.placementSet, bar.placement.count >= 3,
                  size.x > 0, size.y > 0,
                  bar.resources.count == 3, let track = bar.resources[1],
                  bar.maximum > 0 else { return nil }
            let knob = bar.resources[0]
            let standard = knob?.sourceSHA256 == Self.configurationBarKnob &&
                Self.configurationBarTracks[track.sourceSHA256] == size.x
            let first = knob?.sourceSHA256 == "b0b2fa43b568b49fbcabfe8e0d9ce24ab07ad8e326ef8e5e3c75f9e9f1e89248" &&
                Self.firstConfigurationTracks[track.sourceSHA256] == size.x &&
                bar.resourceLoadMode == 0 && bar.resources[2] == nil && bar.maximum == 20 && usesFirstTitleWindow
            let second = storage.isTitle02 && knob?.sourceSHA256 == SecondTitleProfile.configKnobSHA &&
                SecondTitleProfile.configTracks[track.sourceSHA256] == size.x
            let isConfiguration = (standard || first || second) && size.y == 32 &&
                Self.configurationBarCallbacks.contains(asciiLower(callback))
            guard isConfiguration || SoundmodeBarPointerCandidate.supports(callback: callback,
                trackSHA256: track.sourceSHA256, trackSize: size) else { return nil }
            return .init(handle: bar.handle, callbackName: asciiLower(callback),
                         origin: SIMD2(bar.placement[0], bar.placement[1]), trackSize: size, value: bar.value,
                         maximum: bar.maximum, locked: bar.locked, track: track,
                         knob: isConfiguration ? knob : nil, progress: bar.resources[2], priority: bar.placement[2])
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
        package var railHeight: Int32 { track.sourceSHA256 == ScriptMachine.firstLogTrack ? 550 : Self.trackHeight }
    }

    public var dialogueLogScrollbar: DialogueLogScrollbar? {
        guard isWaitingInDialogueLog, case .object(let handle) = try? storage.read("ScrollBar"),
              let bar = storage.bars[handle], bar.enabled, bar.resourceLoadMode == 1,
              bar.userStrings[0].map(asciiLower) == "@@!bar", bar.resources.count == 3,
              let knob = bar.resources[0], let track = bar.resources[1], bar.resources[2] == nil,
              (knob.sourceSHA256 == "f4f238be53e65eddc88edea69066997baae63ca63ca4f0c409cd4010685dbc0f" &&
               track.sourceSHA256 == "49a4d1956f6081a3942a2c1bbe78e5f273f7994613c29546e03f6cd28c17c879") ||
              (usesFirstTitleWindow && knob.sourceSHA256 == Self.firstLogKnob && track.sourceSHA256 == Self.firstLogTrack),
              let placement = bar.placementSet ? bar.placement : bar.dialogueLogPlacement,
              let geometry = BarPointerGeometry(knobLength: DialogueLogScrollbar.knobHeight,
                                                trackLength: track.sourceSHA256 == Self.firstLogTrack ? 550 : DialogueLogScrollbar.trackHeight, maximum: bar.maximum),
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
                                                trackLength: scrollbar.railHeight, maximum: scrollbar.maximum),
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
