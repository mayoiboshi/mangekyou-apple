import AVKit
import AVFoundation
import AppKit
import CoreText
import Combine
import SwiftUI
import MangekyouCore
import MangekyouMedia

private struct PlayerVideoView: NSViewRepresentable {
    let player: AVPlayer
    let traceCutin: Bool

    final class Coordinator {
        var readiness: NSKeyValueObservation?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resize
        view.player = player
        if traceCutin {
            context.coordinator.readiness = view.observe(\.isReadyForDisplay, options: [.initial, .new]) { _, change in
                guard change.newValue == true else { return }
                FileHandle.standardError.write(Data("player_cutin_first_frame_ready=1\n".utf8))
            }
        }
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

private final class PlayerAudioCompletion: NSObject, AVAudioPlayerDelegate {
    let repeats = StreamRepeatCounter()
    let playbackID = UUID()
    @MainActor var channel: UInt64?
    private var finish: (@MainActor @Sendable (ObjectIdentifier, String?) -> Void)?

    override init() { super.init() }

    convenience init(finish: @escaping @MainActor @Sendable (ObjectIdentifier, String?) -> Void) {
        self.init()
        self.finish = finish
    }

    func update(finish: @escaping @MainActor @Sendable (ObjectIdentifier, String?) -> Void) {
        self.finish = finish
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        if let outcome = repeats.finished(player, succeeded: flag) {
            complete(player, error: outcome ? nil : "音频未能播放完毕")
        }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        if repeats.finished(player, succeeded: false) != nil {
            complete(player, error: error?.localizedDescription ?? "音频解码失败")
        }
    }

    private func complete(_ player: AVAudioPlayer, error: String?) {
        guard let finish else { return }
        let identity = ObjectIdentifier(player)
        Task { @MainActor [finish] in finish(identity, error) }
    }
}

private struct PlayerViewport {
    static let width: CGFloat = 1280
    static let height: CGFloat = 720
    let scale: CGFloat
    let origin: CGPoint

    init(_ size: CGSize) {
        let scale = min(size.width / Self.width, size.height / Self.height)
        self.scale = scale
        origin = CGPoint(x: (size.width - Self.width * scale) / 2,
                         y: (size.height - Self.height * scale) / 2)
    }

    func displayRect(_ rect: CGRect) -> CGRect {
        CGRect(x: origin.x + rect.minX * scale, y: origin.y + rect.minY * scale,
               width: rect.width * scale, height: rect.height * scale)
    }

    var canvasBounds: CGRect {
        displayRect(CGRect(x: 0, y: 0, width: Self.width, height: Self.height))
    }

    func canvasPoint(_ point: CGPoint) -> CGPoint? {
        guard scale > 0 else { return nil }
        let x = (point.x - origin.x) / scale
        let y = (point.y - origin.y) / scale
        guard (0..<Self.width).contains(x), (0..<Self.height).contains(y) else { return nil }
        return CGPoint(x: x, y: y)
    }
}

private struct PlayerCanvasClip: Shape {
    func path(in rect: CGRect) -> Path {
        Path(PlayerViewport(rect.size).canvasBounds.offsetBy(dx: rect.minX, dy: rect.minY))
    }
}

private struct PlayerCanvasPointerInput: NSViewRepresentable {
    struct DragTarget {
        let track: CGRect
        let thumb: CGRect
    }
    let dragTarget: DragTarget?
    let onWheel: ((Int32) -> Void)?
    let onDrag: ((Int32) -> Void)?
    let onRestoreDialogue: (() -> Void)?
    let stopFastForwardTarget: CGRect?
    let onStopFastForward: (() -> Void)?
    let onControl: ((Bool) -> Void)?

    func makeNSView(context: Context) -> PointerView { PointerView(frame: .zero) }

    func updateNSView(_ view: PointerView, context: Context) {
        view.dragTarget = dragTarget
        view.onWheel = onWheel
        view.onDrag = onDrag
        view.onRestoreDialogue = onRestoreDialogue
        view.stopFastForwardTarget = stopFastForwardTarget
        view.onStopFastForward = onStopFastForward
        view.onControl = onControl
    }

    static func dismantleNSView(_ view: PointerView, coordinator: ()) { view.detach() }

    final class PointerView: NSView {
        override var isFlipped: Bool { true }
        var onWheel: ((Int32) -> Void)?
        var onDrag: ((Int32) -> Void)?
        var onRestoreDialogue: (() -> Void)?
        var stopFastForwardTarget: CGRect?
        var onStopFastForward: (() -> Void)?
        var onControl: ((Bool) -> Void)?
        var dragTarget: DragTarget?
        private var monitor: Any?
        private var remainder: CGFloat = 0
        private var dragging = false
        private var grabOffset: CGFloat = 0
        private var lastDragY: Int32?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseUp, .flagsChanged]) { [weak self] event in
                let handled = MainActor.assumeIsolated { self?.handle(event) ?? false }
                return handled ? nil : event
            }
        }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            remainder = 0
            dragging = false
            grabOffset = 0
            lastDragY = nil
        }

        private func handle(_ event: NSEvent) -> Bool {
            if event.type == .flagsChanged {
                guard window?.isKeyWindow == true, event.keyCode == 59 || event.keyCode == 62 else { return false }
                let modifiers = event.modifierFlags
                let pressed = modifiers.contains(.control) && modifiers.isDisjoint(with: [.command, .option, .shift])
                onControl?(pressed)
                return false
            }
            guard let window, event.window === window else {
                if event.type == .leftMouseUp { dragging = false; lastDragY = nil }
                return false
            }
            let position = convert(event.locationInWindow, from: nil)
            let viewport = PlayerViewport(bounds.size)
            if event.type == .rightMouseUp {
                guard let onRestoreDialogue, visibleRect.contains(position),
                      viewport.canvasPoint(position) != nil else { return false }
                onRestoreDialogue()
                return true
            }
            if event.type == .leftMouseDown, let onStopFastForward, visibleRect.contains(position),
               let point = viewport.canvasPoint(position), stopFastForwardTarget?.contains(point) == true {
                onStopFastForward()
                return true
            }
            if event.type != .scrollWheel {
                if event.type == .leftMouseDown {
                    guard let dragTarget, visibleRect.contains(position), let point = viewport.canvasPoint(position),
                          dragTarget.track.contains(point) else { return false }
                    dragging = true
                    // Preserve the point grabbed on the thumb (native vertical path 0x67e142–0x67e16d).
                    if dragTarget.thumb.contains(point) {
                        grabOffset = point.y - dragTarget.thumb.midY
                        lastDragY = Int32(dragTarget.thumb.midY.rounded(.toNearestOrEven))
                        return true
                    }
                    grabOffset = 0
                    lastDragY = nil
                }
                guard dragging else { return false }
                if let dragTarget, viewport.scale > 0 {
                    let y = (position.y - viewport.origin.y) / viewport.scale - grabOffset
                    let axis = Int32(max(dragTarget.track.minY, min(dragTarget.track.maxY, y)).rounded(.toNearestOrEven))
                    if axis != lastDragY {
                        lastDragY = axis
                        onDrag?(axis)
                    }
                }
                if event.type == .leftMouseUp {
                    dragging = false
                    lastDragY = nil
                }
                return true
            }
            if dragging { return true }
            let delta = event.scrollingDeltaY
            guard let onWheel, delta.isFinite, delta != 0, visibleRect.contains(position),
                  viewport.canvasPoint(position) != nil else { return false }
            // A wheel event supplies one Windows-style notch. Precise scrolling follows the canvas scale.
            let movement: CGFloat = event.hasPreciseScrollingDeltas ? delta / viewport.scale : (delta > 0 ? 120 : -120)
            let limit = CGFloat(ScriptMachine.maximumDialogueLogWheelDelta)
            let accumulated = max(-limit, min(limit, movement + remainder))
            let rounded = accumulated.rounded(.towardZero)
            remainder = accumulated - rounded
            if rounded != 0 { onWheel(Int32(rounded)) }
            return true
        }
    }
}

private struct DialogueFrameTexture: Sendable {
    let image: CGImage
    let bounds: CGRect
    let alpha: UInt8
    var usesBoundSource = false
}

private struct PlayerLayer: Sendable, Identifiable {
    static let savedCaptureID = UInt64.max
    static let openingWhiteOverlapID = UInt64.max - 2
    static let thirdTransitionID = UInt64.max - 6
    static let logScrollbarThumbID = UInt64.max - 3
    let id: UInt64
    var image: CGImage
    let hoverImage: CGImage?
    var x: Int32
    var y: Int32
    var priority: Int32
    var opacity: UInt8
    var scaleXPercent: Int32
    var scaleYPercent: Int32
    var motionOffset: CGPoint = .zero
    var cameraTransform: CGAffineTransform = .identity
    let alignmentXPercent: Int32
    let alignmentYPercent: Int32
    var textureFilter: Int32?
    let usesVolumeButtonOffsets: Bool
    let isWindowControl: Bool
    var isDialogBlack = false
    var isWhiteFlash = false
    var isAdditiveFlash = false
    var isAdditiveParticleOverlay = false
    var isScreenParticleOverlay = false
    var noiseMovieFrameIndex: Int? = nil
    var noiseMovieTicks: Int32? = nil
    var portraitTransfer: UInt8? = nil
    var dialogueFrameTextures: [DialogueFrameTexture]? = nil
    var titleSceneTick: Int32? = nil
    var isLockedTitleLabel = false
    var isUpperDialogueMenu = false
    var isUpperScreenToggle = false
    var isFastForwardButton = false
    var messageSurfaceOrigin: CGPoint? = nil
    var isDialogueCursor = false
    var titleHoverMark: CGImage?
    var titleMarkX: CGFloat = -85
    var thirdAngle: Double?
    var thirdDraws: [ThirdDraw]?
    var objectRoll: Double = 0
    var thirdChoice = false
    var thirdVoiceRow = false

    var bounds: CGRect {
        if let textures = dialogueFrameTextures { return (textures.first?.bounds ?? .zero).applying(cameraTransform) }
        return bounds(for: image)
    }

    func containsInteractivePoint(_ point: CGPoint) -> Bool {
        opacity > 0 && hitArea.contains(point)
    }

    var hitArea: CGRect {
        if thirdChoice {
            // The texture includes a three-pixel side margin and seven
            // pixels top and bottom outside the 570 × 50 type-6 hit box.
            let r = bounds
            return r.insetBy(dx: r.width * 3 / 576, dy: r.height * 7 / 64)
        }
        if thirdVoiceRow {
            // The speaker icon also activates its associated history row.
            return CGRect(x: CGFloat(x)-20, y: CGFloat(y)-70, width: 840, height: 140)
        }
        return bounds
    }


    func bounds(for raster: CGImage, textureOffset: CGFloat = 0) -> CGRect {
        let width = CGFloat(raster.width) * abs(CGFloat(scaleXPercent)) / 100
        let height = CGFloat(raster.height) * abs(CGFloat(scaleYPercent)) / 100
        return CGRect(x: CGFloat(x) + motionOffset.x + textureOffset - (width * CGFloat(alignmentXPercent) / 100).rounded(),
                      y: CGFloat(y) + motionOffset.y + textureOffset - (height * CGFloat(alignmentYPercent) / 100).rounded(),
                      width: width, height: height).applying(cameraTransform)
    }
}

private struct PlayerCutinSource: Sendable {
    static let sha256 = "06e44e46d8ba357eb49f61bfca45c320aa0f281f3ec3656e1717f648edc13050"
    let resource: ScriptLocation
    let range: (offset: Int, length: Int, sha256: String)
}

private struct PlayerCutin: Sendable {
    var elapsed: Int32 = 0
    let id: UInt64
    let priority: Int32
    let bounds: CGRect
    let opacity: UInt8
}

private struct PlayerMenuSound: Sendable {
    let source: ScriptLocation
    let level: Int32
}

private struct PlayerAudioBuses: Sendable {
    var levels: [Int32: Int32] = [:]
    var channels: [UInt64: Int32] = [:]
    var buttons: [UInt64: Int32] = [:]
    var system: Int32 { levels[3] ?? 256 }
    var movie: Int32 { levels[4] ?? 256 }
}

private struct PlayerHistoryBar: Sendable {
    let track, knob: ScriptLocation
    let x, y, priority, value, maximum, knobOffset: Int32
    let locked: Bool

    init?(_ machine: ScriptMachine) {
        #if TITLE03_DESKTOP
        if let bar = machine.desktopHistoryBar, let track = bar.resources[1], let knob = bar.resources[0],
           let geometry = BarPointerGeometry(knobLength: ScriptMachine.DialogueLogScrollbar.knobHeight,
                                            trackLength: ScriptMachine.DialogueLogScrollbar.trackHeight,
                                            maximum: bar.maximum) {
            self.track = track
            self.knob = knob
            x = bar.placement[0]
            y = bar.placement[1]
            priority = bar.placement[2]
            value = bar.value
            maximum = bar.maximum
            locked = bar.locked
            knobOffset = Int32((Float(geometry.end - geometry.start) * Float(value) / Float(maximum)).rounded(.toNearestOrEven))
            return
        }
        #endif
        guard let bar = machine.dialogueLogScrollbar else { return nil }
        track = bar.track
        knob = bar.knob
        x = bar.x
        y = bar.y
        priority = bar.priority
        value = bar.value
        maximum = bar.maximum
        knobOffset = bar.knobOffset
        locked = bar.locked
    }
}

private struct PlayerState: Sendable {
    let playbackIdentity: UUID
    let cutinSource: PlayerCutinSource?
    var cutin: PlayerCutin?
    let status: (phase: ScriptMachinePhase, steps: Int, stopReason: String?, currentLocation: ScriptLocation?, callDepth: Int, callDepthMinimum: Int)
    var isTerminal: Bool { status.phase == .stopped || status.phase == .finished }
    let buses: PlayerAudioBuses
    let buttonSounds: [UInt64: [Int32: PlayerMenuSound]]
    let choiceButtons: [UInt64: Int32]
    let visibleChoiceButtons: [UInt64: Int32]
    var choices: [Int32] { choiceButtons.values.sorted() }
    let choiceText: [Int32: String]
    let choiceTextSizes: [UInt64: CGSize]
    let choiceTextStyles: [UInt64: ScriptMachine.ChoiceTextStyle]
    let waitingForChoice: Bool
    let windowViewButton: UInt64?
    let windowLoadButton: UInt64?
    let windowSaveButton: UInt64?
    let dialogueWindowHidden: Bool
    let dialogueAutoActive: Bool
    var dialogueFastForwardActive: Bool
    let isSystemLoadFrame: Bool
    let isSystemSaveTask: Bool
    let loadConfirmationButtons: [UInt64: Bool]
    let isWaitingForLoadConfirmation: Bool
    let isWaitingForStartupBackupConfirmation: Bool
    let isWaitingForTitleQuitConfirmation: Bool
    let isWaitingForTitleResetConfirmation: Bool
    let titleQuitCompleted: Bool
    let titleQuitCleanupIssue: String?
    let displayConfigurationHostRequest: DisplayConfigurationHostRequest?
    let isWaitingForSaveDeletionConfirmation: Bool
    let visibleSaveThumbnails: Int
    let loadMenuButtons: Set<UInt64>
    let saveMenuButtons: Set<UInt64>
    let dialogueLogButtons: Set<UInt64>
    let isDialogueLogFrame: Bool
    let dialogueLogScrollbar: PlayerHistoryBar?
    let canOpenDialogueLog: Bool
    let systemTaskSlotAccessibilityLabels: [UInt64: String]
    let saveWriteWarning: String?
    var systemTaskMenuButtons: Set<UInt64> { loadMenuButtons.union(saveMenuButtons).union(dialogueLogButtons) }
    var acceptsLoadEscape: Bool { isWaitingForLoadConfirmation || isDialogueLogFrame || !systemTaskMenuButtons.isEmpty }
    let loadCancelButton: UInt64?
    let loadPageIndices: [UInt64: Int32]
    let loadPageButtonPoints: [UInt64: CGPoint]
    let checkedLoadPageButtons: Set<UInt64>
    let titleButtons: [UInt64: Int32]
    let stopCallbackButtons: [UInt64: ScriptMachine.StopCallbackButton]
    let soundmodeBarControls: [ScriptMachine.SoundmodeBarControl]
    let titleButtonLabels: [UInt64: String]
    let titleStartButton: UInt64?
    let waitingForClick: Bool
    let timedWaitRemaining: Int32?
    func windowTaskInput(_ task: PlayerSession.WindowTask, handle: UInt64) -> PlayerSession.Input {
        .windowTask(task, handle: handle, playback: playbackIdentity, steps: status.steps, phase: status.phase)
    }
    var canStartFromTitle: Bool { titleStartButton != nil }
    var fullTextAlphas: [UInt64: UInt8]
    var centerTextMasks: [UInt64: CGImage]
    var messageLayers: [ScriptMachine.MessageTextLayer]
    var textInProgress = false
    var canCompleteText = false
    var messages: [String] { messageLayers.map(\.text) }
    var layers: [PlayerLayer]
    let layerDiagnostics: [String]
    var pendingOpacityImages: Set<UInt64>
    var unavailableLayers: [String]
    let unavailableLayerFailures: [UInt64: String]
    var unavailableLayerCount: Int { unavailableLayerFailures.count }
    var unimplementedAnimationCount: Int
    let maxMotionTicks: Int32
    let movie: PlayerMovie?
    let movieRequest: ScriptMachine.MoviePlaybackRequest?
    let systemTaskRequest: ScriptMachine.SystemTaskRequest?
    let primarySavePriority: Int32?
    let primarySaveNeedsThumbnail: Bool
    let primarySaveIsMemoryCheckpoint: Bool
    let canDispatchQuickLoad: Bool
    let soundChannel: UInt64?
    let soundSource: ScriptLocation?
    let soundPreservesPosition: Bool
    let soundRepeatCount: Int32
    let soundInitialVolume: Int32?
    let activeSoundChannels: Set<UInt64>
    let immediateSoundVolumes: [UInt64: Int32]
    let soundVolumeChanges: [UInt64: ScriptMachine.SoundControlChange]
    let immediateSoundPans: [UInt64: Int32]
    let soundPanChanges: [UInt64: ScriptMachine.SoundControlChange]
    let soundSeeks: [UInt64: Int32]
    let soundSeekSeconds: [UInt64: Double]
    let audioCacheHits: Int
    let audioConversions: Int
}

private struct PlaybackCache<Key: Hashable, Value> {
    private struct Entry {
        let value: Value
        let cost: Int
        var lastUse: UInt64
    }

    let byteLimit: Int
    let entryLimit: Int
    private var entries: [Key: Entry] = [:]
    private var bytes = 0
    private var clock: UInt64 = 0

    mutating func value(for key: Key) -> Value? {
        guard var entry = entries[key] else { return nil }
        clock += 1
        entry.lastUse = clock
        entries[key] = entry
        return entry.value
    }

    mutating func insert(_ value: Value, for key: Key, cost: Int) {
        guard cost <= byteLimit else { return }
        if let previous = entries.removeValue(forKey: key) { bytes -= previous.cost }
        while cost > byteLimit - bytes || entries.count >= entryLimit {
            guard let oldest = entries.min(by: { $0.value.lastUse < $1.value.lastUse }) else { break }
            bytes -= oldest.value.cost
            entries.removeValue(forKey: oldest.key)
        }
        clock += 1
        entries[key] = Entry(value: value, cost: cost, lastUse: clock)
        bytes += cost
    }
}

private func writeDisplayConfigurationTrace(_ message: String) {
    guard ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_DISPLAY_CONFIGURATION"] == "1" else { return }
    let data = Data((message + "\n").utf8)
    FileHandle.standardError.write(data)
    guard let path = ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_DISPLAY_CONFIGURATION_FILE"],
          path.hasPrefix("/"), !path.utf8.contains(0) else { return }
    let url = URL(fileURLWithPath: path)
    if !FileManager.default.fileExists(atPath: path),
       !FileManager.default.createFile(atPath: path, contents: nil) { return }
    guard (try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]))?.isRegularFile == true,
          (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true,
          let handle = try? FileHandle(forWritingTo: url) else { return }
    do {
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
        try handle.close()
    } catch {
        try? handle.close()
    }
}

private actor PlayerSession {
    fileprivate static func startupWaitCanBeSkipped(_ location: ScriptLocation?) -> Bool {
        guard let location else { return false }
        switch (location.sourceFile, location.lineNumber) {
        case ("data8.pack/script/caution/main.s", 29), ("data8.pack/script/title/main.s", 26):
            return true
        default:
            return false
        }
    }

    fileprivate static let makerLogoMovieDigest =
        "625776718ddb6f924876016ca263485f4681036df38703fc5e8120ec2dab17e7"

    private var startupSkipSteps: Int?

    func requestStartupSkip(steps: Int) {
        let status = machine.playbackStatus
        guard status.phase == .waiting, status.steps == steps,
              Self.startupWaitCanBeSkipped(status.currentLocation) else { return }
        startupSkipSteps = steps
    }
    static let dialogueLogKey: Int32 = 0x10009

    private func traceTitleButtonRouting(_ message: String) {
        writeDisplayConfigurationTrace(message)
    }

    enum WindowTask: Sendable { case save, load }

    enum Input: Sendable {
        case soundStarted(durationMilliseconds: Int32?)
        case movieFinished(Int32)
        case start
        case titlePointer(x: Int32, y: Int32)
        case click
        case timerTick
        case dialogueClock(Int32)
        case thirdMusicClock(x: Int32, y: Int32)
        case canvasClick(x: Int32, y: Int32, titleButton: Int32?)
        case scriptButtonClick(x: Int32, y: Int32, array: String, index: Int32)
        case scriptBarValueChange(handle: UInt64, value: Int32)
        case loadMenuButton(UInt64, x: Int32, y: Int32)
        case loadConfirmation(Bool)
        case loadMenuEscape
        case navigateDialogueLog(ScriptMachine.DialogueLogNavigation)
        case scrollDialogueLog(Int32)
        case dragDialogueLogScrollbar(Int32)
        case choice(Int32)
        case windowViewButton(UInt64)
        case restoreDialogueWindow
        case openDialogueLog(playback: UUID, steps: Int)
        case windowTask(WindowTask, handle: UInt64, playback: UUID, steps: Int, phase: ScriptMachinePhase)
        case thirdRestore(ThirdSlot)
        case quickSave
        case quickLoad
        case recoverAutosave(String)
    }
    private var machine: ScriptMachine
    private var titleCheckpoint: ScriptMachine?
    private var lastSafeMacExceptionBackupMachine: ScriptMachine?
    private var lastSafeMacExceptionBackupSample: (identity: UUID, steps: Int, sample: PrimarySaveSample)?
    private var tracedComposedSaveThumbnail = false
    private var playbackIdentity = UUID()
    private var hostedAudioIDs: [UInt64: UUID] = [:]
    private var systemLoadTask: ScriptMachine?
    private var systemLoadTaskEntryLabel: String?
    private var requestedAutosaveSlot: String?
    private(set) var startupBackupAnswer: Bool?
    private var startupBackupRecoveryIssue: String?
    private var startupBackupRecoveryFailed = false
    private var titleQuitCompleted = false
    private var titleQuitCleanupIssue: String?
    private var streamPositionsForSave: [Int32: Int32] = [:]
    private var streamPansForSave: [Int32: ScriptMachine.SavedStreamPanSample] = [:]
    private var streamVolumesForSave: [Int32: ScriptMachine.SavedDelayedVolumeSample] = [:]
    private var streamCurrentVolumesForSave: [Int32: Int32] = [:]
    private var streamRepeatsForSave: [Int32: ScriptMachine.SavedFiniteRepeatSample] = [:]
    private let saveDirectory: SafeDirectory?
    private var saveWriteWarning: String?
    private var restoredDisplay: CGImage?
    #if TITLE03_DESKTOP
    private var thirdTransition: ThirdTransition?
    #endif
    private var systemCaptures: [ScriptLocation: CGImage] = [:]
    private var systemCaptureThumbnail: Data?
    private let assets: SafeDirectory
    private let recipe: ScriptImageRecipe
    private let cutinSource: PlayerCutinSource?
    private let thirdStoryMovie: PlayerCutinSource?
    private var thirdInsideStory = false
    private let ffmpeg: URL
    private let thirdTitle: Bool
    private var thirdAlphaLogged: UInt8?
    nonisolated let thirdMenuArt: ThirdMenuArt?
    private let titleDisplayRecipe: ScriptImageRecipe?
    private let accelerated: Bool
    private let skipAudioForChoiceProbe: Bool
    let replayChoices: [Int32]
    // The session starts candidates muted and transfers each player once.
    // Only the receiver accesses the player after removal from this queue.
    struct PreparedSaveAudio: @unchecked Sendable {
        let channel: UInt64
        let source: ScriptLocation
        let player: AVAudioPlayer
        let completion: PlayerAudioCompletion

        func stop() { completion.repeats.stop(player) }
    }

    private var preparedSaveAudio: [PreparedSaveAudio] = []

    func takePreparedSaveAudio(channel: UInt64, source: ScriptLocation, identity: UUID) -> PreparedSaveAudio? {
        guard playbackIdentity == identity, let first = preparedSaveAudio.first,
              first.channel == channel, first.source == source else { return nil }
        return preparedSaveAudio.removeFirst()
    }

    let saveImportIssues: [String]
    private struct RasterKey: Hashable {
        let source: ScriptLocation
        let selectedMember: Int32?
        let choiceHover: Bool?
        let blur: String?
        var motionTime: Int32? = nil
        var objectID: UInt64? = nil
        var buttonTextIdentity: String? = nil
        var titleTextureBindings: [Int32: ScriptLocation] = [:]
    }
    private struct Raster {
        let image: CGImage
        let isInterfaceBackgroundPreview: Bool
        var originOffset: SIMD2<Int32> = .zero
    }
    private struct SceneVideo: Sendable {
        let movie: PlayerMovie
        let asset: AVURLAsset
        let frames: Int64
        var lastIndex: Int64? = nil
        var lastImage: CGImage? = nil

        mutating func frame(at index: Int64) async throws -> CGImage {
            guard (0..<frames).contains(index) else {
                throw ResourceError.rejected("scene_video_frame_index_out_of_bounds")
            }
            if lastIndex == index, let lastImage { return lastImage }
            let requested = CMTime(value: index, timescale: 30)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let (decoded, actual) = try await generator.image(at: requested)
            try Task.checkCancellation()
            guard CMTimeCompare(requested, actual) == 0 else {
                throw ResourceError.rejected("scene_video_frame_time_mismatch")
            }
            lastIndex = index
            lastImage = decoded
            return decoded
        }
    }
    private var sceneVideos: [ScriptLocation: SceneVideo] = [:]
    private let thirdTimings: [String: ThirdSceneStream.Timing]
    private let thirdComposites = ThirdComposites()
    private let thirdPortrait: ThirdPortrait?
    private var textureMovies: [ScriptLocation: ThirdSceneStream] = [:]
    private var lastTextureFrame: [UInt64: Int64] = [:]
    private var thirdMotionOnset = false
    private var sceneVideoOrder: [ScriptLocation] = []
    private var activeSceneVideos: [UInt64: ScriptLocation] = [:]
    private var sceneVideoCycles: [UInt64: Int64] = [:]
    private var sceneVideoFailures: [ScriptLocation: String] = [:]

    deinit {
        for video in sceneVideos.values { video.movie.remove() }
    }

    private var rasterCache = PlaybackCache<RasterKey, Result<Raster, Error>>(byteLimit: 64 * 1024 * 1024, entryLimit: 1024)
    private var portraitTransitionPixels: (first: Data, second: Data)?
    private struct ScreenParticleState: Equatable {
        let origin: SIMD2<Int32>
        let scale: SIMD2<Int32>
        let alignment: SIMD2<Int32>
        let opacity: UInt8
    }
    private var cachedScreenParticle: (state: ScreenParticleState, image: CGImage)?
    private var tracedButtonTextSurfaceIdentities: Set<String> = []
    private var tracedTitleButtonDiagnosticHandles: Set<UInt64> = []
    private var audioCacheHits = 0
    private var loggedCenterTextMaskSamples: Set<SIMD2<Int32>> = []
    private var audioConversions = 0
    private static let maximumCachedAudioBytes = 8 * 1024 * 1024
    private var audioCache = PlaybackCache<ScriptLocation, Data>(byteLimit: 32 * 1024 * 1024, entryLimit: 256)
    private var buttonAudioCache = PlaybackCache<ScriptLocation, Data>(byteLimit: 2 * 1024 * 1024, entryLimit: 32)

    private struct ReplaySelection: Decodable {
        struct Configuration: Decodable {
            let source_file: String
            let sha256: String
        }

        struct Attempt: Decodable { let attempt: Int }

        struct DerivedHostSelection: Decodable {
            let strategy: String
            let selected_conflict_count: Int
            let scope: String
        }

        let attempts: [Attempt]
        let story_choices: [Int32]
        let corpus_report_sha256: String
        struct Selection: Decodable { let source_file: String; let sha256: String }

        let selected_sources: [Selection]
        let derived_host_selection: DerivedHostSelection?
        let configuration_source: Configuration?
        let image_resources: [ScriptModuleReference]?
        let audio_resources: [ScriptModuleReference]?
        let wave_resources: [ScriptModuleReference]?
    }

    init(assets: SafeDirectory, replayDirectory: URL, gameDirectory: URL, ffmpeg: URL, saveURL: URL?, accelerated: Bool,
         skipAudioForChoiceProbe: Bool, allowSaveAdoption: Bool, allowLabelHistoryCandidate: Bool = false,
         recoverAutosaveSlot: String? = nil, resourceProvider: URL? = nil) throws {
        self.assets = assets
        saveDirectory = try saveURL.map { try SafeDirectory($0) }
        self.ffmpeg = ffmpeg
        self.accelerated = accelerated
        self.skipAudioForChoiceProbe = skipAudioForChoiceProbe
        let replay = try SafeDirectory(replayDirectory)
        let decoder = JSONDecoder()
        func readReplay(_ name: String, limit: Int) throws -> Data {
            try Task.checkCancellation()
            do { return try replay.read(name, limit: limit) }
            catch let error as ResourceError {
                throw ResourceError.rejected("player_replay_file_read_failed: \(name) · \(error)")
            }
        }
        func decodeReplay<T: Decodable>(_ type: T.Type, data: Data, name: String) throws -> T {
            do { return try decoder.decode(type, from: data) }
            catch is DecodingError {
                throw ResourceError.rejected("player_replay_file_invalid: \(name)")
            }
        }
        let third = ThirdDesktop.bundled
        self.thirdTitle = third
        thirdTimings = try third ? ThirdSceneStream.readTimings() : [:]
        let executable = third ? ThirdDesktop.executable : "美少女万華鏡４.exe"
        let prepared = try third ? ThirdDesktop.checkedInputs(replay, game: gameDirectory, ffmpeg: ffmpeg) : [:]
        let catalogData = try prepared["catalog.json"] ?? readReplay("combined-catalog.json", limit: 32 * 1024 * 1024)
        let selectionBytes: Data
        if let data = prepared["receipts.json"] {
            guard var payload = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw ResourceError.rejected("third_resource_table")
            }
            payload["attempts"] = []
            payload["story_choices"] = []
            payload["selected_sources"] = []
            payload["configuration_source"] = ["source_file":"GameData/System/config.txt", "sha256":ThirdDesktop.configSHA]
            selectionBytes = try JSONSerialization.data(withJSONObject: payload)
        } else {
            selectionBytes = try readReplay("summary.json", limit: 32 * 1024 * 1024)
        }
        let selection = try decodeReplay(ReplaySelection.self,
            data: selectionBytes, name: "summary.json")
        guard selection.story_choices.count <= 64,
              selection.story_choices.allSatisfy({ (0..<6).contains($0) }) else {
            throw ResourceError.rejected("player_replay_choice_limit")
        }
        replayChoices = selection.story_choices
        guard catalogData.sha256Hex == selection.corpus_report_sha256 else {
            throw ResourceError.rejected("player_catalog_identity_mismatch")
        }
        try Task.checkCancellation()
        let file = try decodeReplay(ScriptCatalogFile.self, data: catalogData, name: "combined-catalog.json")
        let receipts: [Data: ScriptModuleReference]
        if let images = selection.image_resources, let audio = selection.audio_resources,
           let waves = selection.wave_resources {
            receipts = try Self.resourceReceipts(images + audio + waves)
        } else {
            guard let attempt = selection.attempts.last?.attempt, (0...128).contains(attempt) else {
                throw ResourceError.rejected("player_replay_attempt_missing")
            }
            try Task.checkCancellation()
            let log = try readReplay(String(format: "attempt-%02d-stderr.log", attempt), limit: 32 * 1024 * 1024)
            receipts = try Self.resourceReceipts(Self.legacyReceiptEntries(log, decoder: decoder))
        }
        thirdMenuArt = try third ? ThirdMenuArt(assets: assets, receipts: receipts) : nil
        let configurationPath = "GameData/System/config.txt"
        guard let reference = selection.configuration_source, reference.source_file == configurationPath else {
            throw ResourceError.rejected("player_configuration_reference_required")
        }
        let game = try SafeDirectory(gameDirectory)
        try Task.checkCancellation()
        let configurationData = try game.read(configurationPath, limit: 1024 * 1024)
        guard configurationData.sha256Hex == reference.sha256 else {
            throw ResourceError.rejected("player_configuration_identity_mismatch")
        }
        let configuration = try ScriptTable(data: configurationData, relativePath: configurationPath)
        try Task.checkCancellation()
        var catalog = try ScriptModuleCatalog(entries: file.items, indexedResourceNames: file.indexedResourceNames)
        if let host = selection.derived_host_selection {
            guard host.strategy == "select data8.pack member for each conflicting logical path; otherwise retain the uniquely selected source",
                  host.scope == "isolated Mac candidate replay only; no original-engine pack precedence claim" else {
                throw ResourceError.rejected("player_derived_host_selection_unsupported")
            }
            try catalog.selectData8CandidatesForResearchReplay(expectedConflictCount: host.selected_conflict_count)
        }
        for entry in selection.selected_sources {
            try Task.checkCancellation()
            guard catalog.reference(forPhysical: entry.source_file)?.sourceSHA256 == entry.sha256 else {
                throw ResourceError.rejected("player_selection_identity_mismatch")
            }
            try catalog.select(sourceFile: entry.source_file)
        }
        if (try? catalog.resolve("script/title/main.s").sourceFile.lowercased().hasPrefix("data8.pack/")) == true {
            // Older local replay receipts omit the reset modules because the
            // route used to start and play without entering the reset dialog.
            for (logical, digest) in [
                ("script/reset/main.s", "08697ca9808116d13d455f445e7eaeb855dbb6a12836121a29d74fd45a02100a"),
                ("script/sequence/onreset.s", "1fc0142991cc70452979bcdc178374773ac47303df3747536b15d532bad5c026"),
            ] where (try? catalog.resolve(logical)) == nil {
                let source = "data8.pack/" + logical
                if catalog.reference(forPhysical: source)?.sourceSHA256 == digest {
                    try catalog.select(sourceFile: source)
                }
            }
        }
        let directSoundSettings: (channelCount: Int32, lockMilliseconds: Int32)? = {
            guard let variants = try? catalog.variants(for: "system/etc/game.txt"), !variants.isEmpty else {
                return nil
            }
            let selectedReference: ScriptModuleReference?
            if variants.count == 1 {
                selectedReference = variants[0]
            } else if let explicit = selection.selected_sources.first(where: { selected in
                variants.contains(where: { $0.sourceFile == selected.source_file && $0.sourceSHA256 == selected.sha256 })
            }), let reference = catalog.reference(forPhysical: explicit.source_file) {
                selectedReference = reference
            } else if let host = selection.derived_host_selection,
                      host.strategy == "select data8.pack member for each conflicting logical path; otherwise retain the uniquely selected source",
                      host.selected_conflict_count > 0,
                      host.scope == "isolated Mac candidate replay only; no original-engine pack precedence claim" {
                let data8 = variants.filter { $0.sourceFile.lowercased().hasPrefix("data8.pack/") }
                selectedReference = data8.count == 1 ? data8[0] : nil
            } else {
                selectedReference = nil
            }
            guard let reference = selectedReference,
                  let data = try? assets.read(reference.sourceFile, limit: 1024 * 1024),
                  data.sha256Hex == reference.sourceSHA256,
                  let table = try? ScriptTable(data: data, relativePath: reference.sourceFile),
                  let channelText = try? table.value(for: "DirectSoundChannel") ?? nil,
                  let lockText = try? table.value(for: "DirectSoundLockTime") ?? nil,
                  let channelCount = Int32(channelText.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let lockMilliseconds = Int32(lockText.trimmingCharacters(in: .whitespacesAndNewlines)),
                  (1...16).contains(channelCount), (0...60_000).contains(lockMilliseconds) else {
                return nil
            }
            return (channelCount, lockMilliseconds)
        }()
        try Task.checkCancellation()
        let imageRecipe = try decodeReplay(ScriptImageRecipe.self,
            data: prepared["recipe.json"] ?? readReplay("image-recipe.json", limit: 4 * 1024 * 1024), name: "image-recipe.json")
        recipe = imageRecipe
        titleDisplayRecipe = try prepared["recipe.json"].map(ThirdDesktop.titleDisplayRecipe)
        thirdPortrait = try prepared["recipe.json"].map(ThirdPortrait.init(recipe:))
        if third, let opening = receipts.values.first(where: { $0.sourceSHA256 == ThirdDesktop.mainTitle }) {
            guard let linked = receipts.values.first(where: { $0.sourceSHA256 == PlayerCutinSource.sha256 }) else {
                throw ResourceError.rejected("third_story_movie_source_missing")
            }
            let story = linked.wholeFileLocation(byteLength: 22_228_430)
            guard let clip = try imageRecipe.member(story, "万華鏡.ogv"), clip.sha256 == ThirdDesktop.storyMovie else {
                throw ResourceError.rejected("third_story_movie_member_missing")
            }
            thirdStoryMovie = PlayerCutinSource(resource: story, range: clip)
            cutinSource = PlayerCutinSource(resource: opening.wholeFileLocation(byteLength: 10_664_265),
                range: (2_377_982, 3_595_916, ThirdDesktop.introMovie))
        } else {
            thirdStoryMovie = nil
            cutinSource = file.items.first { $0.sourceSHA256 == PlayerCutinSource.sha256 }.flatMap { reference in
                let resource = reference.wholeFileLocation(byteLength: 22_228_430)
                return (try? imageRecipe.member(resource, "万華鏡.ogv")).map {
                    PlayerCutinSource(resource: resource, range: $0)
                }
            }
        }
        let provider = resourceProvider.map {
            let environment = ProcessInfo.processInfo.environment.merging([
                "MANGEKYOU_ASSETS_DIR": assets.root.path,
                "MANGEKYOU_REPLAY_DIR": replay.root.path,
                "MANGEKYOU_GAME_DIR": game.root.path,
            ]) { _, configured in configured }
            return LocalResourceProvider(executable: $0, environment: environment)
        }
        let repository = try ScriptRepository(directory: assets, catalog: catalog,
                                              materializePinnedResource: { reference in
            try provider?.materialize(reference, in: assets)
        }) { logical in
            guard let entry = receipts[try ScriptModuleCatalog.key(logical)] else {
                throw ResourceError.rejected("player_resource_copy_not_in_replay: \(logical)")
            }
            if let provider, (try? assets.withFile(entry.sourceFile) { _, _ in true }) != true,
               try provider.load(logical) != entry {
                throw ResourceError.rejected("player_resource_provider_receipt_mismatch")
            }
            return entry
        }
        let path = "data0.pack/startup.s"
        try Task.checkCancellation()
        guard let startupReference = catalog.reference(forPhysical: path) else {
            throw ResourceError.rejected("player_startup_reference_required")
        }
        try provider?.materialize(startupReference, in: assets)
        let startupData = try assets.read(path)
        guard startupData.sha256Hex == startupReference.sourceSHA256 else {
            throw ResourceError.rejected("player_startup_identity_mismatch")
        }
        let document = try ScriptDocument(data: startupData, relativePath: path)
        try Task.checkCancellation()
        machine = try ScriptMachine(program: ScriptProgram(document), allowExperimental: true,
            maximumSteps: ScriptMachine.maximumSupportedSteps, repository: repository, configuration: configuration,
            imageLoader: recipe.dimensions, imageMemberLookup: recipe.member,
            imageExtendedValues: recipe.extendedValues, imageMotionNames: recipe.motionNames,
            imageLayerFlags: recipe.motionLayerFlags,
            imageLayerClockAdvance: { resource, member, times, auxiliary, delta in
                guard let advanced = imageRecipe.advanceSavedLayerClockCandidate(resource, selectedMember: member,
                    layerTimes: times, auxiliary: auxiliary, delta: delta) else { return nil }
                return advanced
            },
            saveTextureJPEGEncoder: ResourceImage.jpegRepresentation,
            retainFullTrace: false)
        if third {
            machine.nativeCommandProfile = .title03
            machine.captureSourceVisits = ThirdDesktop.check == "journey"
            machine.listNameLocale = Locale(identifier: "ja_JP")
            machine.allowImageFileLogCandidate = true
            machine.allowAudioFileLogCandidate = true
            machine.allowLabelProgressCandidate = true
            machine.allowActiveSceneImageBindingCapture = true
            machine.captureTitle03Effects = true
            machine.hasVerifiedUniformABMPCanvas = { imageRecipe.hasVerifiedUniformABMPCanvas($0) }
            try machine.configureDirectSoundHost(channelCount: 16, lockMilliseconds: 0)
            try machine.supplyInitialPointerSample((1176,177))
        } else if let directSoundSettings {
            try machine.configureDirectSoundHost(channelCount: directSoundSettings.channelCount,
                                                 lockMilliseconds: directSoundSettings.lockMilliseconds)
            FileHandle.standardError.write(Data("player_direct_sound_configured=1 channels=\(directSoundSettings.channelCount) lock_ms=\(directSoundSettings.lockMilliseconds)\n".utf8))
        } else {
            FileHandle.standardError.write(Data("player_direct_sound_configured=0 reason=selected_game_settings_unavailable\n".utf8))
        }
        machine.savedMotionUpdateThreshold = recipe.motionUpdateThreshold
        machine.allowLiveSoundPositionQuery = true
        machine.allowLiveSoundSwapHandoff = !skipAudioForChoiceProbe
        machine.allowTitleQuit = true
        machine.inspectSaveRestoreBoundary = allowSaveAdoption
        machine.retainExperimentalSaveCandidate = allowSaveAdoption
        machine.allowLabelHistoryCandidate = allowLabelHistoryCandidate
        machine.saveImageFilterValidator = { source, descriptor in
            let data = try assets.read(source.sourceFile, limit: 16 * 1024 * 1024)
            _ = try ResourceImage.savedBlurRaster(data, source: source, descriptor: descriptor)
        }
        if let directory = saveDirectory {
            do {
                machine.mergeObservedDialogueReadHistory(try ObservedDialogueReadHistory.load(from: directory))
            } catch {
                FileHandle.standardError.write(Data("player_dialogue_history_import_issue=\(error)\n".utf8))
            }
            // Acquire the existing verification template before slot admission.
            // A failed lookup still permits the established clear-slot path.
            try Task.checkCancellation()
            let headerResult: Result<Data, Error> = Result {
                try SaveEnvelope.slotHeaderTemplate(from: game, executable: executable)
            }
            let headerTemplate = try? headerResult.get()
            let inspected: [SaveSlotInventory.Entry]
            let importedSystem: Result<Data, Error>?
            do {
                (inspected, importedSystem) = try SaveTransaction.withRecoveredDirectory(directory) { _ in
                    let entries = try SaveSlotInventory.scanForPlayback(directory, headerTemplate: headerTemplate,
                                                                        verifyUntransformedHeaders: false) { payload in
                        _ = try ResourceImage.decode(payload)
                    }
                    let system = entries.filter { $0.status == .verified && $0.envelope?.kind == "system" }
                    let bytes: Result<Data, Error>? = system.count == 1
                        ? Result { try directory.read(system[0].name, limit: SaveEnvelope.maxFileBytes) }
                        : nil
                    return (entries, bytes)
                }
            } catch let error as ResourceError {
                if recoverAutosaveSlot != nil { throw error }
                saveImportIssues = ["无法读取存档目录 · \(error)"]
                return
            }
            var issues = inspected.filter { $0.status != .verified }.map {
                "\($0.name) · \(PlayerWindow.playbackMessage($0.issue ?? $0.status.rawValue))"
            }
            if third {
                let template = try SaveSystemData.headerTemplate(from: game, executable: executable)
                let name = "SystemData.dat"
                var digest: String?
                if try directory.entries().contains(where: { $0.name == name }) {
                    let bytes = try directory.read(name, limit: SaveEnvelope.maxFileBytes)
                    _ = try machine.stageSystemDataScalars(SaveSystemData(data: bytes, headerTemplate: template))
                    digest = bytes.sha256Hex
                }
                try machine.configureSystemDataSave(name: name, headerTemplate: template, expectedSHA256: digest)
                try machine.setReadOnlySaveSlots(inspected, directory: directory, headerTemplate: headerTemplate)
                machine.allowPrimarySave = headerTemplate != nil
                saveImportIssues = issues
                FileHandle.standardError.write(Data("third_system_import=\(digest == nil ? 0 : 1)\n".utf8))
                return
            }
            let systemDataEntries = inspected.filter { $0.status == .verified && $0.envelope?.kind == "system" }
            let systemDataNames = Set(systemDataEntries.map(\.name))
            if systemDataEntries.count > 1 {
                issues.append("多个系统数据文件，无法确定应导入哪一个")
            } else if let systemDataEntry = systemDataEntries.first, let importedSystem {
                do {
                    let bytes = try importedSystem.get()
                    let template = try SaveSystemData.headerTemplate(from: game, executable: executable)
                    let source = try SaveSystemData(data: bytes, headerTemplate: template)
                    _ = try machine.stageSystemDataScalars(source)
                    try machine.configureSystemDataSave(name: systemDataEntry.name, headerTemplate: template,
                                                        expectedSHA256: bytes.sha256Hex)
                } catch {
                    issues.append("\(systemDataEntry.name) · 系统数据标量无法导入 · \(PlayerWindow.playbackMessage(String(describing: error)))")
                }
            }
            var entries = inspected.filter { entry in
                if systemDataNames.contains(entry.name) { return false }
                guard entry.status == .verified else { return false }
                guard let slot = entry.envelope?.slot else {
                    issues.append("\(entry.name) · 系统数据，无法作为剧情存档读取")
                    return false
                }
                guard slot.savedLocalTime != nil else {
                    issues.append("\(entry.name) · 存档日期无效，无法在原版读档菜单显示")
                    return false
                }
                if let issue = entry.issue {
                    issues.append("\(entry.name) · 使用占位缩略图 · \(issue)")
                }
                if headerTemplate != nil, let issue = entry.stateValidationIssue {
                    issues.append("\(entry.name) · 状态预检尚未完成 · \(issue)")
                }
                return true
            }
            if case .failure(let error) = headerResult {
                entries.removeAll { entry in
                    guard entry.envelope?.slot?.transformed == true else { return false }
                    issues.append("\(entry.name) · 无法取得原版存档校验模板 · \(error)")
                    return true
                }
                issues.append("无法取得新建或覆盖存档所需的原版存档头模板 · \(error)")
            }
            if headerTemplate != nil, systemDataEntries.isEmpty,
               !inspected.contains(where: { $0.name.lowercased() == "systemdata.dat" }) {
                do {
                    let template = try SaveSystemData.headerTemplate(from: game, executable: executable)
                    try machine.configureSystemDataSave(name: "SystemData.dat", headerTemplate: template, expectedSHA256: nil)
                } catch {
                    issues.append("无法取得新建系统数据所需的校验模板 · \(PlayerWindow.playbackMessage(String(describing: error)))")
                }
            }
            saveImportIssues = issues
            if let slot = recoverAutosaveSlot {
                guard entries.contains(where: { $0.name.lowercased() == slot.lowercased() }) else {
                    throw ResourceError.rejected("autosave_slot_unavailable")
                }
            }
            try machine.setReadOnlySaveSlots(entries, directory: directory, headerTemplate: headerTemplate,
                                             verifyUntransformedHeaders: false)
            machine.allowPrimarySave = headerTemplate != nil && !skipAudioForChoiceProbe
        } else {
            saveImportIssues = []
        }
    }

    private static func legacyReceiptEntries(_ log: Data, decoder: JSONDecoder) throws -> [ScriptModuleReference] {
        let prefix = Data("supplied_resource=".utf8)
        var entries: [ScriptModuleReference] = []
        for line in log.split(separator: 10) where line.starts(with: prefix) {
            try Task.checkCancellation()
            guard line.count <= 16 * 1024, entries.count < 50_000 else {
                throw ResourceError.rejected("player_resource_receipt_size_or_count")
            }
            entries.append(try decoder.decode(ScriptModuleReference.self, from: Data(line.dropFirst(prefix.count))))
        }
        return entries
    }

    private static func resourceReceipts(_ entries: [ScriptModuleReference]) throws -> [Data: ScriptModuleReference] {
        guard entries.count <= 50_000 else { throw ResourceError.rejected("player_resource_receipt_count") }
        let media = Set(["png", "jpg", "jpeg", "bmp", "ogg", "ogv", "wav", "b"])
        var receipts: [Data: ScriptModuleReference] = [:]
        for entry in entries {
            try Task.checkCancellation()
            _ = try SafeDirectory.components(entry.sourceFile)
            guard media.contains((entry.sourceFile as NSString).pathExtension.lowercased()),
                  entry.sourceSHA256.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil else {
                throw ResourceError.rejected("player_resource_receipt_invalid")
            }
            let key = try ScriptModuleCatalog.key(entry.logicalPath)
            guard receipts[key] == nil || receipts[key] == entry else {
                throw ResourceError.rejected("player_resource_receipt_conflict")
            }
            receipts[key] = entry
        }
        return receipts
    }

    private var thirdTextStep: Int?
    private var thirdTextCompletion: Int?

    func completeThirdDialogue(step: Int) {
        guard thirdTextStep == step else { return }
        thirdTextCompletion = step
    }

    #if TITLE03_DESKTOP
    private func showThirdDialogue(_ track: ScriptMachine.DesktopDialogue,
                                   present: @MainActor @Sendable (PlayerState) -> Void) async throws {
        let step = machine.playbackStatus.steps
        thirdTextStep = track.canComplete ? step : nil
        thirdTextCompletion = nil
        defer { thirdTextStep = nil; thirdTextCompletion = nil }
        let clock = ContinuousClock()
        let origin = clock.now
        var elapsed: Int32 = 0
        var samples = 0
        var partial = false
        while elapsed < track.duration && thirdTextCompletion != step {
            try Task.checkCancellation()
            var frame = await playbackSnapshot()
            frame.messageLayers = track.display(over: frame.messageLayers, elapsed: elapsed)
            frame.textInProgress = true
            frame.canCompleteText = track.canComplete
            if elapsed > 0 && frame.messageLayers.contains(where: { $0.isVisible && !$0.text.isEmpty }) {
                partial = true
            }
            await present(frame)
            samples += 1
            let target = min(track.duration, elapsed + 16)
            try await clock.sleep(until: origin.advanced(by: .milliseconds(Int64(target))), tolerance: .milliseconds(1))
            let wall = origin.duration(to: clock.now) / .milliseconds(1)
            let now = Int32(min(Double(track.duration), max(wall.rounded(), Double(target))))
            try machine.advancePlacementClock(ticks: now - elapsed)
            elapsed = now
        }
        if ThirdDesktop.check != nil {
            let skipped = thirdTextCompletion == step && elapsed < track.duration
            let line = "third_reveal=\(step) speed=\(track.interval) duration=\(track.duration) elapsed=\(elapsed) samples=\(samples) partial=\(partial) tap=\(skipped)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        guard try machine.commitHeadlessMessageOutput() else { throw ResourceError.rejected("third_reveal_no_commit") }
        try machine.dispatchStopCallback(elapsedTicks: elapsed)
    }
    #endif

    func run(input: Input? = nil, streamPositions: [Int32: Int32] = [:],
             streamPans: [Int32: ScriptMachine.SavedStreamPanSample] = [:],
             streamVolumes: [Int32: ScriptMachine.SavedDelayedVolumeSample] = [:],
             streamCurrentVolumes: [Int32: Int32] = [:],
             streamRepeats: [Int32: ScriptMachine.SavedFiniteRepeatSample] = [:],
             presentTimedFrame: @MainActor @Sendable (PlayerState) -> Void,
             captureScene: @MainActor @Sendable (PlayerState, Int32) throws -> Data,
             exchangeStreams: @MainActor @Sendable (ScriptMachine.SoundSwapRequest, [UInt64: UUID], StreamChannelTransition?) throws -> Void) async throws -> PlayerState {
        streamPositionsForSave = streamPositions
        streamPansForSave = streamPans
        streamVolumesForSave = streamVolumes
        streamCurrentVolumesForSave = streamCurrentVolumes
        streamRepeatsForSave = streamRepeats
        machine.beginCallDepthProbe()
        switch input {
        case .loadConfirmation(let accept) where machine.isWaitingForStartupBackupConfirmation:
            guard try machine.dispatchLoadConfirmation(accept: accept) else {
                throw ResourceError.rejected("startup_backup_confirmation_unavailable")
            }
            startupBackupAnswer = accept
            FileHandle.standardError.write(Data("player_startup_backup_answer=\(accept ? "yes" : "no")\n".utf8))
        case .loadMenuButton, .loadMenuEscape, .loadConfirmation, .navigateDialogueLog, .scrollDialogueLog, .dragDialogueLogScrollbar:
            guard var task = systemLoadTask else {
                throw ResourceError.rejected("system_load_task_required")
            }
            if case .loadMenuButton(let handle, let x, let y) = input {
                try task.dispatchSystemTaskMenuButton(handle, x: x, y: y)
            } else if case .navigateDialogueLog(let navigation) = input {
                #if TITLE03_DESKTOP
                if thirdTitle {
                    let distance: Int32
                    switch navigation {
                    case .up: distance = -1
                    case .down: distance = 1
                    case .pageUp: distance = -4
                    case .pageDown: distance = 4
                    }
                    try task.desktopScrollHistory(rows: distance)
                } else { try task.dispatchDialogueLogNavigation(navigation) }
                #else
                try task.dispatchDialogueLogNavigation(navigation)
                #endif
            } else if case .scrollDialogueLog(let delta) = input {
                #if TITLE03_DESKTOP
                if thirdTitle { try task.desktopScrollHistory(rows: delta > 0 ? -1 : 1) }
                else { try task.dispatchDialogueLogWheel(delta) }
                #else
                try task.dispatchDialogueLogWheel(delta)
                #endif
            } else if case .dragDialogueLogScrollbar(let y) = input {
                #if TITLE03_DESKTOP
                if thirdTitle { try task.desktopScrollHistory(thumbY: y) }
                else { try task.dispatchDialogueLogScrollbar(y: y) }
                #else
                try task.dispatchDialogueLogScrollbar(y: y)
                #endif
            } else if case .loadConfirmation(let accept) = input {
                guard try task.dispatchLoadConfirmation(accept: accept) else {
                    throw ResourceError.rejected("load_confirmation_not_waiting")
                }
            } else {
                try task.dispatchLoadMenuEscape()
            }
            let initial = try advanceSystemLoadTask(task)
            let status = try await runSystemLoadWaits(initial, presentTimedFrame: presentTimedFrame, captureScene: captureScene)
            if machine.retainExperimentalSaveCandidate,
               case .loadConfirmation(true) = input,
               let task = systemLoadTask, task.stopReason == "save_restore_candidate_ready" {
                let assets = assets, decoder = ffmpeg
                var restored = machine
                let audio = try restored.adoptExperimentalSaveCandidate(from: task) {
                    try PlayerMovie.savedDirectBufferBytes($0, assets: assets, ffmpeg: decoder)
                }
                try await adoptPlayback(restored, audio: audio, capturedDisplay: task.savedCapturedDisplay)
                let emptyImages = task.verifiedEmptyImageResourceCounts
                FileHandle.standardError.write(Data("player_experimental_save_adopted=1 staged_streams=\(audio.stagedStreams) scheduled_streams=\(audio.scheduledStreams) scheduled_direct=\(audio.scheduledDirectSounds) audio_gaps=\(audio.gaps.count) dialogue_history_count=\(restored.recentDialogueHistory.count) verified_empty_image_resources=\(emptyImages.total) active_empty_image_resources=\(emptyImages.active)\n".utf8))
                break
            }
            if try await finishCompletedSystemLoadTask() { break }
            guard let frame = systemLoadFrame() else {
                throw ResourceError.rejected(status.reason ?? "system_task_bootstrap_waiting")
            }
            return frame
        case .soundStarted(let durationMilliseconds):
            try machine.acknowledgeSoundPlayback(durationMilliseconds: durationMilliseconds)
        case .movieFinished(let duration):
            if machine.moviePlaybackRequest?.resource.sourceSHA256 == Self.makerLogoMovieDigest {
                completedMakerLogoDuration = duration
            }
            try machine.acknowledgeMoviePlayback(durationTicks: duration)
            try machine.advancePlacementClock(ticks: duration)
        case .start:
            prepareTitleExit()
            if thirdTitle, let id = machine.titleStartButton, let layer = machine.staticImageLayers.first(where: { $0.id == id }) {
                try machine.dispatchStopCallback(pointer: (layer.x, layer.y), buttonIndex: 0, click: true)
            } else {
                try machine.dispatchStopCallback(pointer: (1100, 360), buttonIndex: 0)
            }
        case .titlePointer(let x, let y):
            try machine.dispatchStopCallback(pointer: (x, y))
        case .scriptBarValueChange(let handle, let value):
            if var task = systemLoadTask {
                let callback = task.soundmodeBarControls.first(where: { $0.handle == handle })?.callbackName
                try task.dispatchSoundmodeBarValueChange(handle: handle, value: value)
                let initial = try advanceSystemLoadTask(task)
                let status = try await runSystemLoadWaits(initial,
                    presentTimedFrame: presentTimedFrame, captureScene: captureScene)
                if try await finishCompletedSystemLoadTask() { break }
                guard let frame = systemLoadFrame() else {
                    throw ResourceError.rejected(status.reason ?? "system_task_frame_unavailable")
                }
                if let callback, let updated = frame.soundmodeBarControls.first(where: { $0.handle == handle }) {
                    writeDisplayConfigurationTrace("player_configuration_bar callback=\(callback) requested=\(value) actual=\(updated.value)")
                }
                return frame
            }
            try machine.dispatchSoundmodeBarValueChange(handle: handle, value: value)
        case .click:
            if machine.isDialogueWindowHidden {
                machine.restoreDialogueWindow()
                break
            }
            if machine.isWaitingForStoryChoice { break }
            if skipAudioForChoiceProbe {
                // Model a short dwell before the automatic click so the probe can observe idle motion.
                for _ in 0..<20 {
                    guard hasActiveBoundMotion else { break }
                    try Task.checkCancellation()
                    machine.advanceVisualClock(ticks: 16)
                    await presentTimedFrame(playbackSnapshot())
                }
            }
            if machine.phase == .waiting { try machine.completeIndefiniteClickWait() }
            else {
                acknowledgeVisibleDialogue()
                try machine.dispatchStopCallback(click: true)
            }
        case .canvasClick(let x, let y, let titleButton):
            if var task = systemLoadTask {
                guard titleButton == nil, task.phase == .waitingForEvent else {
                    throw ResourceError.rejected("system_task_canvas_click_not_waiting")
                }
                try task.dispatchStopCallback(pointer: (x, y), click: true)
                let initial = try advanceSystemLoadTask(task)
                let status = try await runSystemLoadWaits(initial,
                    presentTimedFrame: presentTimedFrame, captureScene: captureScene)
                if try await finishCompletedSystemLoadTask() { break }
                guard let frame = systemLoadFrame() else {
                    throw ResourceError.rejected(status.reason ?? "system_task_frame_unavailable")
                }
                return frame
            }
            if machine.isDialogueWindowHidden {
                machine.restoreDialogueWindow()
                break
            }
            if machine.isWaitingForStoryChoice { break }
            if machine.phase == .waiting {
                try machine.completeIndefiniteClickWait()
            } else {
                if let titleButton,
                   let handle = machine.titleButtons.first(where: { $0.value == titleButton })?.key,
                   machine.titleButtonTarget(handle) == "@@!start" {
                    prepareTitleExit()
                }
                if let titleButton,
                   ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_DISPLAY_CONFIGURATION"] == "1" {
                    let selectedHandle = machine.titleButtons.first { $0.value == titleButton }?.key
                    traceTitleButtonRouting(
                        "player_title_button_core_dispatch=index:\(titleButton) handle:\(selectedHandle.map(String.init) ?? "none") target:\(selectedHandle.flatMap(machine.titleButtonTarget) ?? "none") pointer:\(x),\(y) phase:\(machine.phase.rawValue)")
                }
                if titleButton == nil { acknowledgeVisibleDialogue() }
                try machine.dispatchStopCallback(pointer: (x, y),
                                                 buttonIndex: titleButton, click: true)
            }
        case .scriptButtonClick(let x, let y, let array, let index):
            let traceDisplayConfiguration = ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_DISPLAY_CONFIGURATION"] == "1"
            if traceDisplayConfiguration {
                FileHandle.standardError.write(Data(
                    "player_script_button_input=array:\(array) index=\(index) pointer=\(x),\(y)\n".utf8))
            }
            if var task = systemLoadTask {
                guard task.phase == .waitingForEvent,
                      task.stopCallbackButtons.values.contains(where: {
                          $0.index == index && $0.array.caseInsensitiveCompare(array) == .orderedSame
                      }) else {
                    throw ResourceError.rejected("system_task_script_button_not_selectable")
                }
                try task.dispatchStopCallback(pointer: (x, y), buttonIndex: index,
                                              buttonArray: array, click: true)
                let initial = try advanceSystemLoadTask(task)
                let status = try await runSystemLoadWaits(initial,
                    presentTimedFrame: presentTimedFrame, captureScene: captureScene)
                if try await finishCompletedSystemLoadTask() { break }
                guard let frame = systemLoadFrame() else {
                    throw ResourceError.rejected(status.reason ?? "system_task_frame_unavailable")
                }
                return frame
            }
            if machine.isDialogueWindowHidden {
                machine.restoreDialogueWindow()
                break
            }
            if machine.isWaitingForStoryChoice { break }
            if machine.phase == .waiting {
                try machine.completeIndefiniteClickWait()
            } else {
                if machine.stopCallbackButtons.contains(where: {
                    $0.value.index == index && $0.value.array.caseInsensitiveCompare(array) == .orderedSame &&
                        machine.titleButtons[$0.key] == index && machine.titleButtonTarget($0.key) == "@@!start"
                }) {
                    prepareTitleExit()
                }
                try machine.dispatchStopCallback(pointer: (x, y), buttonIndex: index,
                                                 buttonArray: array, click: false)
            }
            if traceDisplayConfiguration {
                let request = machine.displayConfigurationHostRequest
                FileHandle.standardError.write(Data(
                    "player_display_configuration_after_button=\(request.map { "revision=\($0.revision) fullscreen=\($0.fullScreen.map(String.init) ?? "nil") interlace=\($0.interlace.map(String.init) ?? "nil") refresh=\($0.refreshRequested)" } ?? "none") location=\(machine.playbackStatus.currentLocation?.sourceFile ?? "nil"):\(machine.playbackStatus.currentLocation?.lineNumber ?? 0)\n".utf8))
            }
        case .choice(let index): try machine.dispatchStoryChoice(index)
        case .windowViewButton(let handle): try machine.dispatchWindowViewButton(handle)
        case .restoreDialogueWindow:
            machine.restoreDialogueWindow()
            machine.cancelDialogueAuto()
        case .dialogueClock(let ticks):
            if isAutomaticDialogueWait {
                let elapsed = try machine.sampleLiveDialogueSkipClock(ticks: ticks)
                try machine.dispatchStopCallback(elapsedTicks: elapsed)
            }
        case .openDialogueLog(let playback, let steps):
            if playback == playbackIdentity, steps == machine.playbackStatus.steps,
               machine.canDispatchDialogueLogShortcut(keyCode: Self.dialogueLogKey) {
                try machine.dispatchDialogueLogShortcut(keyCode: Self.dialogueLogKey)
            }
        case .thirdRestore(let slot):
            #if TITLE03_DESKTOP
            guard thirdTitle, let saveDirectory else { throw ResourceError.rejected("third_no_directory") }
            let (candidate, audio) = try machine.desktopStoryRestore(slot.read(saveDirectory))
            try await adoptPlayback(candidate, audio: audio, capturedDisplay: nil)
            FileHandle.standardError.write(Data("third_slot_loaded=\(slot.id) streams=\(audio.stagedStreams)\n".utf8))
            #else
            throw ResourceError.rejected("third_only_desktop")
            #endif
        case .quickSave: try machine.dispatchQuickSave()
        case .quickLoad: try machine.dispatchQuickLoad()
        case .recoverAutosave(let slot):
            try machine.dispatchQuickLoad()
            requestedAutosaveSlot = slot
        case .windowTask(let action, let handle, let playback, let steps, let phase):
            // A displayed frame can outlive the wait it represents.
            if playback == playbackIdentity, machine.phase == phase,
               machine.playbackStatus.steps == steps {
                switch action {
                case .save where machine.windowSaveButton == handle:
                    try machine.dispatchWindowSaveButton(handle)
                case .load where machine.windowLoadButton == handle:
                    try machine.dispatchWindowLoadButton(handle)
                default: break
                }
            }
        case .timerTick, nil: break
        case .thirdMusicClock(let x, let y):
            guard thirdTitle, machine.phase == .waitingForEvent,
                  machine.soundmodeBarControls.contains(where: { $0.callbackName == "@@!seek" && !$0.locked }) else {
                throw ResourceError.rejected("third_music_clock_unavailable")
            }
            // The script refreshes every fourth stop callback. Position
            // queries go through the live player's clock, just as on click.
            try machine.dispatchStopCallback(pointer: (x, y))
        }
        var sampledPreviousWait = false
        let traceStartup = ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_STARTUP_TIMING"] == "1"
        var tracedWait: ScriptLocation?
        var dismissedCover = false
        while true {
            #if TITLE03_DESKTOP
            if thirdTitle { machine.desktopStartCameraFilters() }
            if thirdTitle, let capture = machine.screenCaptureRequest, capture.scene == .title03Effect {
                thirdTransition = nil
                if capture.location.sourceFile.lowercased().hasSuffix("/avg/imoscripter_sentence.s") {
                    let scene = await playbackSnapshot()
                    guard scene.unavailableLayers.isEmpty else {
                        if ThirdDesktop.check != nil {
                            for reason in scene.unavailableLayers {
                                FileHandle.standardError.write(Data("third_transition_issue=\(reason)\n".utf8))
                            }
                        }
                        throw ResourceError.rejected("third_scene_capture_layer")
                    }
                    let bytes = try await captureScene(scene, capture.priority)
                    let image = try ResourceImage.decode(bytes).image
                    thirdTransition = try ThirdTransition(image: image, priority: capture.priority)
                    try machine.finishTitle03EffectCapture(bytes)
                    if ThirdDesktop.check != nil {
                        let line = "third_transition_capture=\(capture.priority) layers=\(scene.layers.count) step=\(scene.status.steps)\n"
                        FileHandle.standardError.write(Data(line.utf8))
                    }
                } else {
                    // Menus and the movie host own their independent surfaces.
                    try machine.finishTitle03EffectCapture(nil)
                }
                continue
            }
            #endif
            if thirdTitle, let capture = machine.screenCaptureRequest, capture.scene == .activeImageBinding {
                let bytes = try await captureScene(playbackSnapshot(), capture.priority)
                let raster = try ResourceImage.decode(bytes).image
                try machine.supplyActiveImageBindingCapture(bytes, width: raster.width, height: raster.height)
                continue
            }
            if thirdTitle, machine.phase == .waitingForEvent, let pointer = machine.thirdTitleMenuCoverPointer {
                guard !dismissedCover else { throw ResourceError.rejected("third_cover_not_dismissed") }
                try machine.dispatchStopCallback(pointer: pointer)
                dismissedCover = true
                continue
            }
            if machine.phase == .waitingForFrame {
                if !accelerated { await presentTimedFrame(playbackSnapshot()) }
                try await Task.sleep(for: .milliseconds(16))
                try machine.advanceLiveDialogueSkipDrawFrame(ticks: 16)
                continue
            }
            if machine.phase == .stopped, machine.scriptStepFailure != nil {
                if let failure = machine.scriptStepFailure,
                   var safe = lastSafeMacExceptionBackupMachine {
                    do {
                        if try safe.beginMacExceptionBackup(fromSafeWait: failure) {
                            FileHandle.standardError.write(Data(
                            "player_mac_exception_backup_started=1 failure=\(failure.programSourceFile):\(failure.location.lineNumber) source_sha256=\(failure.programSourceSHA256) pc=\(failure.programCounter) safe_steps=\(safe.playbackStatus.steps)\n".utf8))
                            machine = safe
                            continue
                        }
                        FileHandle.standardError.write(Data(
                        "player_mac_exception_backup_unavailable=last_safe_wait_not_writable failure=\(failure.programSourceFile):\(failure.location.lineNumber) source_sha256=\(failure.programSourceSHA256) pc=\(failure.programCounter) safe_phase=\(safe.phase.rawValue)\n".utf8))
                    } catch {
                        FileHandle.standardError.write(Data(
                            "player_mac_exception_backup_start_failed=\(error)\n".utf8))
                    }
                }
            }
            if let request = machine.soundSwapRequest {
                let previousIDs = hostedAudioIDs
                if request.first != request.second {
                    hostedAudioIDs[request.first] = previousIDs[request.second]
                    hostedAudioIDs[request.second] = previousIDs[request.first]
                }
                // The script has already exchanged its channels. Finish the host
                // handoff before cancellation can return control to a timed action.
                // Completions during the hop resolve the instance at its new channel.
                try await exchangeStreams(request, previousIDs, machine.streamChannelTransitions.last)
                try machine.acknowledgeSoundSwap(request)
                continue
            }
            try Task.checkCancellation()
            if machine.stoppedAtStartupBackupLoad || machine.stoppedAtMemoryCheckpointLoad {
                let startupBackup = machine.stoppedAtStartupBackupLoad
                let receipt = startupBackup ? "startup_backup" : "memory_checkpoint"
                do {
                    guard !startupBackup || startupBackupAnswer == true else {
                        throw ResourceError.rejected("startup_backup_confirmation_required")
                    }
                    let assets = assets, decoder = ffmpeg
                    var restored = machine
                    let directBufferBytes: (ScriptLocation) throws -> Int = {
                        try PlayerMovie.savedDirectBufferBytes($0, assets: assets, ffmpeg: decoder)
                    }
                    let audio = startupBackup
                        ? try restored.adoptStartupBackupCandidate(directBufferBytes: directBufferBytes)
                        : try restored.adoptMemoryCheckpointCandidate(directBufferBytes: directBufferBytes)
                    try await adoptPlayback(restored, audio: audio, capturedDisplay: machine.savedCapturedDisplay)
                    if startupBackup { startupBackupRecoveryFailed = false }
                    FileHandle.standardError.write(Data("player_\(receipt)_adopted=1 scheduled_streams=\(audio.scheduledStreams) scheduled_direct=\(audio.scheduledDirectSounds) audio_gaps=\(audio.gaps.count)\n".utf8))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    let reason = machine.saveResumeBoundary?.isolatedCallFrameIssue ??
                        machine.stopReason.flatMap { $0 == "save_restore_candidate_ready" ? nil : $0 } ??
                        String(describing: error)
                    if startupBackup {
                        try machine.continueStartupAfterBackupFailure()
                        startupBackupRecoveryFailed = true
                        startupBackupRecoveryIssue = reason
                    } else {
                        try machine.continueAfterMemoryCheckpointFailure()
                    }
                    FileHandle.standardError.write(Data("player_\(receipt)_restore_issue=\(reason)\n".utf8))
                }
                continue
            }
            if try machine.dispatchDueTimer() { continue }
            if machine.phase == .ready {
                tracedWait = nil
                let before = traceStartup ? machine.playbackStatus : nil
                let started = traceStartup ? ProcessInfo.processInfo.systemUptime : 0
                #if TITLE03_DESKTOP
                if thirdTitle {
                    if let delay = try machine.runDesktopBatch(stepQuota: 10_000), ThirdDesktop.check != nil {
                        let ms = Int64((delay / .milliseconds(1)).rounded())
                        FileHandle.standardError.write(Data("third_script_delay_ms=\(ms)\n".utf8))
                    }
                } else {
                    try machine.run(stepQuota: 10_000)
                }
                #else
                try machine.run(stepQuota: 10_000)
                #endif
                if let before {
                    let after = machine.playbackStatus
                    let milliseconds = (ProcessInfo.processInfo.systemUptime - started) * 1000
                    if milliseconds >= 5 {
                        let source = before.currentLocation?.sourceFile ?? "-"
                        FileHandle.standardError.write(Data(
                            "player_script_run ms=\(milliseconds) steps=\(after.steps - before.steps) source=\(source) line=\(before.currentLocation?.lineNumber ?? 0)\n".utf8))
                    }
                }
                if !skipAudioForChoiceProbe { await Task.yield() }
                continue
            }
            if machine.phase == .waiting, let remaining = machine.clickWaitRemaining, remaining >= 0 {
                let status = machine.playbackStatus
                if startupSkipSteps == status.steps, Self.startupWaitCanBeSkipped(status.currentLocation) {
                    startupSkipSteps = nil
                    try machine.advanceClickWait(ticks: remaining)
                    try machine.advancePlacementClock(ticks: remaining)
                    if traceStartup, let location = status.currentLocation {
                        FileHandle.standardError.write(Data(
                            "player_startup_skip source=\(location.sourceFile) remaining=\(remaining)\n".utf8))
                    }
                    continue
                }
                if traceStartup, remaining >= 250,
                   let location = machine.playbackStatus.currentLocation, location != tracedWait {
                    tracedWait = location
                    FileHandle.standardError.write(Data(
                        "player_script_wait remaining=\(remaining) source=\(location.sourceFile) line=\(location.lineNumber)\n".utf8))
                }
                if let duration = completedMakerLogoDuration {
                    completedMakerLogoDuration = nil
                    let thirdLogo = thirdTitle && status.currentLocation?.sourceSHA256 == ThirdDesktop.maker &&
                        status.currentLocation?.lineNumber == 30
                    if remaining == duration, machine.isMakerLogoPlaybackWait || thirdLogo {
                        // AVPlayer has already spent these ticks on the logo and
                        // delivered its completion before the script resumes.
                        try machine.advanceClickWait(ticks: remaining)
                        continue
                    }
                }
                if !accelerated, isTitleEntranceWait, !storyModulePreparationStarted,
                   let repository = machine.repositoryForPreparation {
                    storyModulePreparationStarted = true
                    let name = Self.startupStoryModule
                    Task { [weak self] in
                        let prepared = await Task.detached(priority: .utility) { () -> ScriptProgram? in
                            // Prefetch only files already available through the
                            // selected catalog. Normal playback owns the provider.
                            guard var local = try? ScriptRepository(directory: repository.directory,
                                catalog: repository.catalog, maximumModules: repository.maximumModules,
                                maximumBytes: repository.maximumBytes) else { return nil }
                            return try? local.load(name)
                        }.value
                        await self?.acceptPreparedStoryModule(prepared)
                    }
                }
                if isTitleExitWait, let program = preparedStoryModule {
                    preparedStoryModule = nil
                    do {
                        try machine.cachePreparedModule(program, logical: Self.startupStoryModule)
                        if traceStartup {
                            FileHandle.standardError.write(Data("player_startup_story_module_prepared=1\n".utf8))
                        }
                    } catch {
                        if traceStartup {
                            FileHandle.standardError.write(Data("player_startup_story_module_prepared=0\n".utf8))
                        }
                    }
                }
                var frameStart = !accelerated && (thirdTitle || isTitleEntranceWait || isTitleExitWait)
                    ? ProcessInfo.processInfo.systemUptime : nil
                let sample = samplesAcceleratedVisualWait
                if !accelerated || sample || sampledPreviousWait {
                    frameStart = await presentWaitFrame(from: frameStart, present: presentTimedFrame)
                }
                sampledPreviousWait = sample
                let ticks = try await waitTicks(remaining, sampleAccelerated: sample, frameStart: frameStart)
                try machine.advanceClickWait(ticks: ticks)
                try machine.advancePlacementClock(ticks: ticks)
                continue
            }
            if machine.phase == .waitingForEvent, let request = machine.timedStopRequest, request.duration >= 0 {
                var frameStart = !accelerated && (thirdTitle || isDialoguePresentationWait)
                    ? ProcessInfo.processInfo.systemUptime : nil
                if traceStartup, request.duration >= 250,
                   let location = machine.playbackStatus.currentLocation, location != tracedWait {
                    tracedWait = location
                    FileHandle.standardError.write(Data(
                        "player_script_timed_stop remaining=\(request.duration) source=\(location.sourceFile) line=\(location.lineNumber)\n".utf8))
                }
                let committedCenterText = try machine.commitTimedCenterText()
                let sample = samplesAcceleratedVisualWait
                if committedCenterText || !accelerated || sample || sampledPreviousWait {
                    frameStart = await presentWaitFrame(from: frameStart, present: presentTimedFrame)
                }
                sampledPreviousWait = sample
                let wallTicks = try await waitTicks(request.duration, sampleAccelerated: sample, frameStart: frameStart)
                let ticks = try machine.sampleLiveDialogueSkipClock(ticks: wallTicks)
                try machine.advanceTimedStop(ticks: ticks)
                try machine.advancePlacementClock(ticks: ticks)
                continue
            }
            #if TITLE03_DESKTOP
            if thirdTitle, !accelerated, !machine.isWaitingForStoryChoice, let track = try machine.desktopDialogue() {
                try await showThirdDialogue(track, present: presentTimedFrame)
                continue
            }
            #endif
            if !machine.isWaitingForStoryChoice, try machine.commitHeadlessMessageOutput() {
                if !accelerated, machine.hasVisibleMessageSurface {
                    await presentTimedFrame(playbackSnapshot())
                    try Task.checkCancellation()
                }
                try machine.dispatchStopCallback()
                continue
            }
            if machine.movieStopRemaining == 0 {
                try machine.dispatchStopCallback()
                continue
            }
            // Title pointer callbacks schedule a slide and return directly to stop.
            if case .titlePointer = input, machine.phase == .waitingForEvent,
               let endpoint = machine.ticksUntilPlacementEndpoint {
                let frameStart = !accelerated ? ProcessInfo.processInfo.systemUptime : nil
                if !accelerated { await presentTimedFrame(playbackSnapshot()) }
                let ticks = try await waitTicks(endpoint, frameStart: frameStart)
                try machine.advancePlacementClock(ticks: ticks)
                continue
            }
            if skipAudioForChoiceProbe, machine.soundPlaybackRequest != nil {
                try machine.acknowledgeSoundPlayback()
                continue
            }
            let movie: PlayerMovie?
            if let request = machine.moviePlaybackRequest {
                movie = try await PlayerMovie.prepare(request, assets: assets, ffmpeg: ffmpeg)
            } else {
                movie = nil
            }
            if Task.isCancelled {
                movie?.remove()
                throw CancellationError()
            }
            let frame = await playbackSnapshot(movie: movie)
            if case .canvasClick(let x, let y, let titleButton) = input,
               ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_DISPLAY_CONFIGURATION"] == "1" {
                let recent = machine.traces.suffix(16).map {
                    "\($0.action)@\($0.location.sourceFile):\($0.location.lineNumber)"
                }.joined(separator: ",")
                let request = machine.systemTaskRequest?.entryLabel ?? "none"
                traceTitleButtonRouting(
                    "player_title_button_core_result=index:\(titleButton.map(String.init) ?? "nil") pointer:\(x),\(y) phase:\(machine.phase.rawValue) steps:\(machine.playbackStatus.steps) location:\(machine.playbackStatus.currentLocation?.sourceFile ?? "nil"):\(machine.playbackStatus.currentLocation?.lineNumber ?? 0) task:\(request) recent:\(recent)")
            }
            if machine.phase == .waitingForEvent, systemLoadTask == nil,
               machine.systemTaskRequest == nil, !machine.isWaitingForStartupBackupConfirmation,
               !machine.researchStopCallbackRunning, machine.primarySaveRequest == nil {
                lastSafeMacExceptionBackupMachine = machine
            }
            return frame
        }
    }

    private func adoptPlayback(_ restored: ScriptMachine, audio: ScriptMachine.ExperimentalSaveAudio,
                               capturedDisplay: Data?) async throws {
        guard audio.gaps.isEmpty else {
            throw ResourceError.rejected("saved_audio_restore_incomplete")
        }
        // Validate queued playback before releasing the previous session.
        var preflight = restored
        var prepared: [PreparedSaveAudio] = []
        while let source = preflight.soundPlaybackRequest, let channel = preflight.soundPlaybackChannel {
            try Task.checkCancellation()
            let data = try convertedAudio(source)
            let seek = preflight.takePendingPlaybackSeekSeconds() ??
                preflight.takePendingPlaybackSeek().map { Double($0) / 1_000 }
            let repeats = preflight.soundPlaybackRepeatCount
            prepared.append(try await MainActor.run {
                let player = try AVAudioPlayer(data: data)
                try PlayerMovie.validateDuration(player.duration)
                if let seek {
                    guard seek < player.duration else {
                        throw ResourceError.rejected("saved_stream_seek_at_or_past_end")
                    }
                    player.currentTime = seek
                }
                let completion = PlayerAudioCompletion()
                completion.repeats.configure(repeats, player: player)
                player.delegate = completion
                player.volume = 0
                guard player.prepareToPlay() else {
                    throw ResourceError.rejected("saved_audio_prepare_failed")
                }
                return .init(channel: channel, source: source, player: player, completion: completion)
            })
            try preflight.acknowledgeSoundPlayback()
        }
        let restoredVideos = try await prepareRestoredScene(restored).videos
        var adoptedVideos = false
        defer {
            if !adoptedVideos {
                for video in restoredVideos.values { video.movie.remove() }
            }
        }
        let display = try capturedDisplay.map { try ResourceImage.decode($0).image }
        try Task.checkCancellation()
        let preparedPlayers = prepared
        do {
            try await MainActor.run {
                try Task.checkCancellation()
                for candidate in preparedPlayers {
                    guard candidate.player.play() else {
                        throw ResourceError.rejected("player_audio_start_failed")
                    }
                }
            }
            try Task.checkCancellation()
        } catch {
            await MainActor.run { for candidate in preparedPlayers { candidate.stop() } }
            throw error
        }
        var committed = restored
        if let issue = committed.synchronizeSystemDataAfterRestore(from: machine) {
            FileHandle.standardError.write(Data("player_restore_system_writeback_issue=\(issue)\n".utf8))
        }
        preparedSaveAudio = prepared
        machine = committed
        hostedAudioIDs.removeAll()
        restoredDisplay = display
        #if TITLE03_DESKTOP
        thirdTransition = nil
        #endif
        playbackIdentity = UUID()
        for video in sceneVideos.values { video.movie.remove() }
        sceneVideos = restoredVideos
        adoptedVideos = true
        sceneVideoOrder = Array(restoredVideos.keys)
        activeSceneVideos.removeAll()
        sceneVideoCycles.removeAll()
        sceneVideoFailures.removeAll()
        systemLoadTask = nil
        systemLoadTaskEntryLabel = nil
        systemCaptures.removeAll()
        systemCaptureThumbnail = nil
    }

    func takeStartupBackupRecoveryIssue() -> String? {
        defer { startupBackupRecoveryIssue = nil }
        return startupBackupRecoveryIssue
    }

    func convertedAudio(_ source: ScriptLocation) throws -> Data {
        if let cached = audioCache.value(for: source) {
            audioCacheHits += 1
            return cached
        }
        let prepared = try PlayerMovie.prepareAudio(source, assets: assets, ffmpeg: ffmpeg)
        defer { prepared.remove() }
        let data = try Data(contentsOf: prepared.url)
        try Task.checkCancellation()
        audioConversions += 1
        if ThirdDesktop.check != nil {
            let event = "third_alac=\(source.rangeSHA256) encoded=\(data.sha256Hex)\n"
            FileHandle.standardError.write(Data(event.utf8))
        }
        // Long ALAC tracks still play, but must not displace most short clips.
        if data.count <= Self.maximumCachedAudioBytes {
            audioCache.insert(data, for: source, cost: data.count)
        }
        return data
    }

    private static let dialogBlackDigest = "19e2101c218c9be4f0b459d8b58ff5acb38a0151a66c2bced8de3304bdc6f6f6"

    private static let blackPixel = solidPixel(gray: 0)
    private static let whitePixel = solidPixel(gray: 1)

    private static func solidPixel(gray: CGFloat) -> CGImage? {
        solidPixel(red: gray, green: gray, blue: gray)
    }

    private static func solidPixel(red: CGFloat, green: CGFloat, blue: CGFloat) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
            bytesPerRow: 4, space: space,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return context.makeImage()
    }

    private func thirdTextureVideo(_ source: ScriptLocation, layer: ScriptMachine.StaticImageLayer) throws -> CGImage {
        guard let timing = thirdTimings[source.sourceSHA256] else {
            throw ResourceError.rejected("third_movie_texture_timing")
        }
        let decoder: ThirdSceneStream
        if let old = textureMovies[source] { decoder = old }
        else {
            decoder = try ThirdSceneStream(source, timing: timing, assets: assets, ffmpeg: ffmpeg)
            textureMovies[source] = decoder
        }
        let index = decoder.index(for: layer)
        let held = ThirdSceneStream.boundPlayers.contains(layer.resource.sourceSHA256) && index == decoder.frames-1
        let image = try decoder.frame(at: index, advancing: !accelerated && layer.motionIsAdvancing && !held)
        if !accelerated, index == 0, lastTextureFrame[layer.id] != index, layer.motionIsAdvancing,
           (layer.standaloneVideoLayerTicks ?? layer.motionElapsedTicks) == 0 {
            thirdMotionOnset = true
        }
        if ThirdDesktop.check != nil, lastTextureFrame[layer.id] != index {
            let tick = layer.standaloneVideoLayerTicks ?? layer.motionElapsedTicks ?? 0
            let line = "third_video=\(source.sourceSHA256) rate=\(timing.rate) frames=\(timing.frames) tick=\(tick) index=\(index) bound=\(ThirdSceneStream.boundPlayers.contains(layer.resource.sourceSHA256))\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        lastTextureFrame[layer.id] = index
        return image
    }

    private func thirdPlaybackSnapshot(movie: PlayerMovie?) -> PlayerState {
        let sample = displaySample()
        let layers = sample.view.staticImageLayers
        let clips: [(ScriptMachine.StaticImageLayer, ScriptLocation)] = movie == nil ? layers.compactMap { layer in
            guard let source = ThirdSceneStream.movie(for: layer) else { return nil }
            return (layer, source)
        } : []
        let sources = Set(clips.map { $0.1 })
        for source in Array(textureMovies.keys) where !sources.contains(source) {
            textureMovies.removeValue(forKey: source)?.stop()
        }
        let bindings = Dictionary(uniqueKeysWithValues: clips.map { ($0.0.id, $0.1) })
        lastTextureFrame = lastTextureFrame.filter { bindings[$0.key] != nil && activeSceneVideos[$0.key] == bindings[$0.key] }
        activeSceneVideos = bindings
        sceneVideoFailures = sceneVideoFailures.filter { sources.contains($0.key) }
        var frames: [UInt64: CGImage] = [:]
        var issues: [UInt64: String] = [:]
        for (layer, source) in clips {
            guard textureMovies[source] != nil || textureMovies.count < 4 else {
                issues[layer.id] = "third_texture_movie_limit"
                continue
            }
            if let failed = sceneVideoFailures[source] { issues[layer.id] = failed; continue }
            do { frames[layer.id] = try thirdTextureVideo(source, layer: layer) }
            catch {
                issues[layer.id] = String(describing: error)
                if !(error is CancellationError) { sceneVideoFailures[source] = issues[layer.id] }
            }
        }
        return snapshot(movie: movie, sceneFrames: frames, sceneIssues: issues, display: sample)
    }

    private func playbackSnapshot(movie: PlayerMovie? = nil) async -> PlayerState {
        if titleCheckpoint == nil, machine.canStartFromTitle { titleCheckpoint = machine }
        if thirdTitle { return thirdPlaybackSnapshot(movie: movie) }
        let candidates = movie == nil ? machine.staticImageLayers.filter {
            $0.isTheoraResource && $0.selectedMember == 0 && $0.motionElapsedTicks != nil &&
                !$0.unappliedTransform && $0.boundRasterPreview == nil
        } : []
        let layers = candidates.filter { $0.opacity > 0 } + candidates.filter { $0.opacity == 0 }
        let admittedLayers = layers.prefix(2)
        let nextSceneVideos = Dictionary(uniqueKeysWithValues: admittedLayers.map { ($0.id, $0.resource) })
        sceneVideoCycles = sceneVideoCycles.filter { id, _ in
            nextSceneVideos[id] != nil && nextSceneVideos[id] == activeSceneVideos[id]
        }
        activeSceneVideos = nextSceneVideos
        let activeSources = Set(activeSceneVideos.values)
        sceneVideoFailures = sceneVideoFailures.filter { activeSources.contains($0.key) }
        for key in sceneVideoOrder where !activeSources.contains(key) {
            sceneVideos[key]?.lastImage = nil
            sceneVideos[key]?.lastIndex = nil
        }
        while sceneVideoOrder.count + activeSources.subtracting(sceneVideoOrder).count > 4,
              let evicted = sceneVideoOrder.firstIndex(where: { !activeSources.contains($0) }) {
            let key = sceneVideoOrder.remove(at: evicted)
            sceneVideos.removeValue(forKey: key)?.movie.remove()
        }
        var frames: [UInt64: CGImage] = [:]
        var issues: [UInt64: String] = [:]
        for layer in layers.dropFirst(admittedLayers.count) {
            issues[layer.id] = "scene_video_layer_budget_exceeded"
        }
        for layer in admittedLayers {
            if let issue = sceneVideoFailures[layer.resource] {
                issues[layer.id] = issue
                continue
            }
            do {
                frames[layer.id] = try await sceneFrame(layer)
            } catch {
                let issue = String(describing: error)
                issues[layer.id] = issue
                if !Task.isCancelled, !(error is CancellationError) { sceneVideoFailures[layer.resource] = issue }
            }
        }
        return snapshot(movie: movie, sceneFrames: frames, sceneIssues: issues)
    }

    func acknowledgeDisplayConfigurationHost(revision: UInt64, fullScreenValue: Int32?, refreshed: Bool) async throws -> PlayerState {
        if var task = systemLoadTask,
           task.displayConfigurationHostRequest?.revision == revision {
            try task.acknowledgeMacDisplayConfigurationHost(revision: revision,
                appliedFullScreenValue: fullScreenValue, refreshed: refreshed)
            if ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_DISPLAY_CONFIGURATION"] == "1" {
                FileHandle.standardError.write(Data(
                    "player_display_configuration_ack=revision:\(revision) status:\(task.summary.displayConfigurationHostStatus.rawValue) pending:\(task.displayConfigurationHostRequest != nil)\n".utf8))
            }
            systemLoadTask = task
            if let frame = systemLoadFrame() { return frame }
            return await playbackSnapshot()
        }
        try machine.acknowledgeMacDisplayConfigurationHost(revision: revision,
            appliedFullScreenValue: fullScreenValue, refreshed: refreshed)
        if ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_DISPLAY_CONFIGURATION"] == "1" {
            FileHandle.standardError.write(Data(
                "player_display_configuration_ack=revision:\(revision) status:\(machine.summary.displayConfigurationHostStatus.rawValue) pending:\(machine.displayConfigurationHostRequest != nil)\n".utf8))
        }
        return await playbackSnapshot()
    }

    private func prepareSceneVideo(_ source: ScriptLocation) async throws -> SceneVideo {
        let movie = try PlayerMovie.prepareSceneVideo(source, assets: assets, ffmpeg: ffmpeg)
        do {
            let asset = AVURLAsset(url: movie.url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                throw ResourceError.rejected("scene_video_track_missing")
            }
            let cadence = try await track.load(.minFrameDuration)
            let duration = try await asset.load(.duration).seconds
            guard CMTimeCompare(cadence, CMTime(value: 1, timescale: 30)) == 0,
                  duration.isFinite, (1...PlayerMovie.maximumSceneDuration).contains(duration) else {
                throw ResourceError.rejected("scene_video_timing_outside_profile")
            }
            try Task.checkCancellation()
            FileHandle.standardError.write(Data("player_scene_video_prepared=\(source.sourceSHA256)\n".utf8))
            return SceneVideo(movie: movie, asset: asset, frames: Int64((duration * 30).rounded()))
        } catch {
            movie.remove()
            throw error
        }
    }

    private func sceneFrame(_ layer: ScriptMachine.StaticImageLayer) async throws -> CGImage {
        let source = layer.resource
        if sceneVideos[source] == nil {
            sceneVideos[source] = try await prepareSceneVideo(source)
        }
        sceneVideoOrder.removeAll { $0 == source }
        sceneVideoOrder.append(source)
        guard var video = sceneVideos[source], let elapsed = layer.motionElapsedTicks, elapsed >= 0 else {
            throw ResourceError.rejected("scene_video_clock_missing")
        }
        let absoluteFrame = Int64(elapsed) * 30 / 1000
        let cycle = absoluteFrame / video.frames
        let ticks = layer.standaloneVideoLayerTicks ?? elapsed
        let index = (Int64(ticks) * 30 / 1000) % video.frames
        let image = try await video.frame(at: index)
        sceneVideos[source] = video
        if let previous = sceneVideoCycles.updateValue(cycle, forKey: layer.id) {
            if previous < cycle {
                FileHandle.standardError.write(Data("player_scene_video_wrap=\(source.sourceSHA256) ticks=\(ticks) frame=\(index) layer=\(layer.id)\n".utf8))
            }
        } else {
            FileHandle.standardError.write(Data("player_scene_video_first_frame=\(source.sourceSHA256) ticks=\(ticks) frame=\(index) layer=\(layer.id)\n".utf8))
        }
        return image
    }

    private func isDialogueFrame(_ layer: ScriptMachine.StaticImageLayer) -> Bool {
        layer.resource.sourceSHA256 == Self.dialogueFrameDigest ||
            (thirdTitle && layer.resource.sourceSHA256 == "7fe70fef6d1b9d8ef72b855ad89c21c3db087b5c511a134863bfbb9e762924c7")
    }
    private static let dialogueFrameDigest = "4cc07581ee78126b0bbbafb7dfd9dbbcdb78d025ec687f0d910e22f79fea9b5b"
    private static let selectionTransitionDigest = "fb5447fa373ecc9aef1718d2cb2ff5f4b44f77c5e302bf88ac526cadb38208bb"

    private func dialogueSurfaceOrigin(_ layer: ScriptMachine.StaticImageLayer) -> CGPoint? {
        let source = layer.resource.sourceSHA256
        let preview = thirdTitle && (source == ScriptMachine.configurationOpacityPreviewDigest ||
                                     source == ScriptMachine.configurationFontPreviewDigest)
        guard isDialogueFrame(layer) || preview, let member = layer.selectedMember, let ticks = layer.motionElapsedTicks,
              let keys = recipe.motionKeys(layer.resource, selectedMember: member, time: ticks),
              let entry = recipe.scopedTextureKeys(keys)?.first(where: {
                  guard $0.states.isEmpty, let slot = $0.texture.texture_numbers?.first else { return false }
                  return recipe.embeddedTexture(layer.resource, slot: slot)?.name.hasPrefix("*MesSurface") == true
              }),
              let slot = entry.texture.texture_numbers?.first,
              let texture = recipe.embeddedTexture(layer.resource, slot: slot),
              let bounds = recipe.fullTextureRectangle(entry.texture, size: texture.size ?? CGSize(width: 300, height: 50),
                  host: CGAffineTransform(translationX: CGFloat(layer.x), y: CGFloat(layer.y))) else { return nil }
        return bounds.origin
    }

    private func dialogueFrameTextures(_ layer: ScriptMachine.StaticImageLayer) throws -> [DialogueFrameTexture]? {
        let selectionTransition = layer.resource.rangeSHA256 == Self.selectionTransitionDigest
        let opacityPreview = layer.resource.sourceSHA256 == ScriptMachine.configurationOpacityPreviewDigest
        let configurationPreview = opacityPreview ||
            layer.resource.sourceSHA256 == ScriptMachine.configurationFontPreviewDigest
        let resolvesWindowOpacity = thirdTitle && isDialogueFrame(layer) &&
            layer.unappliedTransformReasons == ["message_alpha_host_rendering_pending"]
        guard isDialogueFrame(layer) || selectionTransition || configurationPreview,
              !layer.playerNeedsTransform || resolvesWindowOpacity,
              layer.alignmentXPercent == 0, layer.alignmentYPercent == 0,
              layer.scaleXPercent == 100, layer.scaleYPercent == 100 else { return nil }
        let defaultTime: Int32? = configurationPreview ? 0 : nil
        guard let member = layer.selectedMember ?? defaultTime,
              let ticks = layer.motionElapsedTicks ?? defaultTime,
              let keys = recipe.motionKeys(layer.resource, selectedMember: member, time: ticks),
              let entries = recipe.scopedTextureKeys(keys) else { return nil }
        if selectionTransition {
            guard layer.boundTextureLocations.isEmpty, entries.count == 1,
                  entries[0].texture.texture_numbers?.first == 0, entries[0].states.count <= 1 else { return nil }
        } else {
            guard entries.allSatisfy({ $0.states.isEmpty }) else { return nil }
        }
        let host = CGAffineTransform(translationX: CGFloat(layer.x), y: CGFloat(layer.y))
        let ordered = entries.enumerated().sorted {
            ($0.element.texture.transform_fields?["0xa8"] ?? 0, $0.offset) <
                ($1.element.texture.transform_fields?["0xa8"] ?? 0, $1.offset)
        }
        var result: [DialogueFrameTexture] = []
        for entry in ordered.map(\.element) {
            let key = entry.texture
            guard let modes = recipe.composedRasterModes(texture: key, states: entry.states),
                  modes.blend == 1, modes.sampling == 0,
                  let alpha = recipe.composedOpacity(texture: key, states: entry.states),
                  let slot = key.texture_numbers?.first,
                  let texture = recipe.embeddedTexture(layer.resource, slot: slot) else { return nil }
            // These configuration containers reserve textures for the host's
            // message surface and opacity callback. Draw the script text once.
            if configurationPreview &&
                ((!thirdTitle && texture.name.hasPrefix("*MesAlpha")) || texture.name.hasPrefix("*MesSurface")) { continue }
            // WindowFrame_Window's *MesSurface is a script-owned text
            // surface. Its embedded sample contains placeholder squares.
            // The canvas draws live text when the next message is committed.
            if isDialogueFrame(layer) &&
                texture.name.hasPrefix("*MesSurface") { continue }
            // The font preview and opacity preview bind the very same
            // gradient. In the font copy all three anchor words are nonzero
            // floats below 1e-30, with no effect on pixel coordinates.
            let previewGradient = thirdTitle && configurationPreview && slot == 1 &&
                texture.name.hasPrefix("*MesAlpha") && recipe.hasTinyAnchorOffsetCandidate(layer.resource, slot: slot)
            guard texture.hasZeroAnchorOffset || previewGradient else { return nil }
            let source = layer.boundTextureLocations[slot] ?? texture.location
            let image = try staticRaster(source, selectedMember: nil).image
            guard let rawBounds = recipe.fullTextureRectangle(key, size: CGSize(width: image.width, height: image.height),
                                                              host: host) else { return nil }
            let bounds: CGRect
            if entry.states.isEmpty {
                bounds = rawBounds
            } else {
                let viewport = CGSize(width: PlayerViewport.width, height: PlayerViewport.height)
                guard let scopedBounds = recipe.applyingAxisAlignedState(entry.states, to: rawBounds, target: viewport) else { return nil }
                bounds = scopedBounds
            }
            let pixelBounds = CGRect(x: bounds.minX.rounded(), y: bounds.minY.rounded(),
                                     width: bounds.width.rounded(), height: bounds.height.rounded())
            // V5 darkens the preview with its independent gradient, while
            // the image, frame and sample text stay at full opacity.
            let changesWithAlpha = thirdTitle ? configurationPreview && texture.name.hasPrefix("*MesAlpha")
                                               : opacityPreview && slot == 0
            let previewAlpha = changesWithAlpha ? machine.configurationMessageAlpha : nil
            var level = previewAlpha ?? alpha
            #if TITLE03_DESKTOP
            if thirdTitle && isDialogueFrame(layer) && texture.name.hasPrefix("*MesAlpha") {
                // Only the gradient is translucent. The independent text
                // surface and cursor must retain their original opacity.
                let setting = try machine.desktopMessageOpacity()
                level = UInt8((Int(level) * Int(setting) + 127) / 255)
                if ThirdDesktop.check != nil, thirdAlphaLogged != setting {
                    thirdAlphaLogged = setting
                    FileHandle.standardError.write(Data("third_window_alpha=\(setting)\n".utf8))
                }
            }
            #endif
            result.append(.init(image: image, bounds: pixelBounds, alpha: level,
                                usesBoundSource: layer.boundTextureLocations[slot] != nil))
        }
        return result.isEmpty ? nil : result
    }

    private func prepareRestoredScene(_ restored: ScriptMachine, through priority: Int32 = .max) async throws
        -> (videos: [ScriptLocation: SceneVideo], frame: PlayerState) {
        try Task.checkCancellation()
        let visible = restored.staticImageLayers.filter { $0.opacity > 0 && $0.priority <= priority }
        let videoLayers = visible.filter(\.isTheoraResource)
        guard videoLayers.count <= 2 else { throw ResourceError.rejected("scene_video_layer_budget_exceeded") }
        var prepared: [ScriptLocation: SceneVideo] = [:]
        var frames: [UInt64: CGImage] = [:]
        var validated = false
        defer {
            if !validated {
                for video in prepared.values { video.movie.remove() }
            }
        }
        for layer in videoLayers {
            let source = layer.resource
            guard layer.selectedMember == 0, !layer.playerNeedsTransform, layer.boundRasterPreview == nil,
                  let ticks = layer.standaloneVideoLayerTicks else {
                throw ResourceError.rejected("saved_scene_video_layer_outside_profile")
            }
            if prepared[source] == nil {
                let bytes = try assets.read(source.sourceFile, limit: 16 * 1024 * 1024)
                guard source.byteOffset == 0, bytes.count == source.byteLength,
                      source.rangeSHA256 == source.sourceSHA256, bytes.sha256Hex == source.sourceSHA256 else {
                    throw ResourceError.rejected("saved_scene_video_source_changed")
                }
                let period = try ScriptMovieHeader.standaloneTheoraDuration(bytes)
                let video = try await prepareSceneVideo(source)
                prepared[source] = video
                guard video.frames == Int64(period) * 30 / 1000 else {
                    throw ResourceError.rejected("saved_scene_video_period_mismatch")
                }
            }
            guard var video = prepared[source] else { throw ResourceError.rejected("saved_scene_video_missing") }
            let index = Int64(ticks) * 30 / 1000
            frames[layer.id] = try await video.frame(at: index)
            prepared[source] = video
            FileHandle.standardError.write(Data("player_saved_scene_video_prepared=\(source.sourceSHA256) ticks=\(ticks) frame=\(index) advancing=\(layer.motionIsAdvancing)\n".utf8))
        }
        try Task.checkCancellation()
        // Snapshot consumes pending sound changes. Render a disposable copy
        // so the adopted machine can still deliver them to the playback host.
        var previous = restored
        let previousDisplay = restoredDisplay
        swap(&machine, &previous)
        restoredDisplay = nil
        defer {
            swap(&machine, &previous)
            restoredDisplay = previousDisplay
        }
        let frame = snapshot(sceneFrames: frames)
        for layer in visible {
            if let detail = frame.unavailableLayerFailures[layer.id] {
                throw ResourceError.rejected("saved_initial_layer_unavailable: \(detail)")
            }
        }
        validated = true
        return (prepared, frame)
    }

    private func loadThumbnailBounds(_ layer: ScriptMachine.StaticImageLayer) -> CGRect {
        CGRect(x: Int(layer.x) - 8, y: Int(layer.y) - 8, width: 176, height: 106)
    }

    private func composedLoadThumbnail(_ layer: ScriptMachine.StaticImageLayer,
                                       backdrop: [PlayerLayer]? = nil) throws -> CGImage {
        guard layer.opacity == 255, layer.scaleXPercent == 100, layer.scaleYPercent == 100,
              layer.alignmentXPercent == 0, layer.alignmentYPercent == 0, !layer.playerNeedsTransform,
              let action = layer.selectedMember, let ticks = layer.motionElapsedTicks,
              let keys = recipe.motionKeys(layer.resource, selectedMember: action, time: ticks) else {
            throw ResourceError.rejected("thumbnail_composition_layer_profile")
        }
        let draws = keys.filter { $0.type != 0 }
        guard draws.map(\.type) == [4, 11] else {
            throw ResourceError.rejected("thumbnail_composition_draw_order_or_binding")
        }
        let usedSlots = Set(draws.flatMap { $0.texture_numbers ?? [] })
        let bindings = try layer.boundTextureLocations.filter { usedSlots.contains($0.key) }
            .mapValues { (try rasterPayload($0), $0) }
        let container = try rasterPayload(layer.resource)
        let patch = loadThumbnailBounds(layer)
        let width = Int(patch.width), height = Int(patch.height)
        let origin = SIMD2(8, 8)
        let pixel = backdrop == nil ? SIMD4<UInt8>.zero : SIMD4<UInt8>(0, 0, 0, 255)
        var canvas = Array(repeating: Array(repeating: pixel, count: width), count: height)
        for lower in backdrop ?? [] where lower.opacity > 0 && lower.bounds.intersects(patch) {
            guard lower.dialogueFrameTextures == nil, lower.hoverImage == nil, !lower.usesVolumeButtonOffsets else {
                throw ResourceError.rejected("thumbnail_composition_dynamic_backdrop")
            }
            let bounds = lower.bounds.offsetBy(dx: -patch.minX, dy: -patch.minY)
            try ResourceImage(image: lower.image, format: "display", notes: []).drawRasterPreview(
                bounds: bounds, opacity: lower.opacity, flipX: lower.scaleXPercent < 0,
                flipY: lower.scaleYPercent < 0, interpolation: lower.textureFilter == 1 ? .none : .low, canvas: &canvas)
        }
        let background = canvas
        guard try recipe.drawFullTexturePreview(draws[0], container: container,
            boundTextures: bindings.mapValues { $0.0 }, origin: origin, canvas: &canvas) else {
            throw ResourceError.rejected("thumbnail_composition_base_uncovered")
        }
        let base = canvas
        guard try recipe.drawFullTwoTextureKey(draws[1], container: container,
            boundTextures: bindings, origin: origin, canvas: &canvas) else {
            throw ResourceError.rejected("thumbnail_composition_pair_uncovered")
        }
        if backdrop == nil {
            for y in 0..<height {
                for x in 0..<width where canvas[y][x] != base[y][x] && base[y][x].w != 255 {
                    throw ResourceError.rejected("thumbnail_composition_requires_backdrop")
                }
            }
        } else {
            for y in 0..<height {
                for x in 0..<width {
                    // The lower layers are also drawn by the window. Replace
                    // only pixels changed by the thumbnail on that opaque target.
                    let pixel = canvas[y][x]
                    let prior = background[y][x]
                    canvas[y][x] = (pixel.x, pixel.y, pixel.z) == (prior.x, prior.y, prior.z)
                        ? .zero : SIMD4(pixel.x, pixel.y, pixel.z, 255)
                }
            }
        }
        let bytes = Data(canvas.flatMap { row in row.flatMap { [$0.x, $0.y, $0.z, $0.w] } })
        guard let provider = CGDataProvider(data: bytes as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)],
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
            throw ResourceError.rejected("thumbnail_composition_image")
        }
        return image
    }

    private typealias DisplaySample = (view: ScriptMachine, transforms: [UInt64: CGAffineTransform], rolls: [UInt64: Double])
    private func displaySample() -> DisplaySample {
        #if TITLE03_DESKTOP
        if thirdTitle, let plane = machine.desktopPlane() {
            if !accelerated, plane.rolls.keys.contains(where: { machine.desktopPlacement($0)?.elapsed == 0 }) {
                thirdMotionOnset = true
            }
            if ThirdDesktop.check == "journey" {
                for (handle, angle) in plane.rolls {
                    if let sample = machine.desktopPlacement(handle) {
                        let line = "third_roll=\(handle) angle=\(angle) tick=\(sample.elapsed) duration=\(sample.duration) mode=\(sample.mode) sx=\(sample.scale.x) sy=\(sample.scale.y)\n"
                        FileHandle.standardError.write(Data(line.utf8))
                    }
                }
            }
            if ThirdDesktop.check != nil, plane.depth != 0 || plane.objects != 0 || !plane.transforms.isEmpty {
                let depth = plane.depth.map { String($0) } ?? "interpolating"
                let line = "third_camera_z=\(depth) objects=\(plane.objects) transformed=\(plane.transforms.count)\n"
                FileHandle.standardError.write(Data(line.utf8))
            }
            return (plane.view, plane.transforms, plane.rolls)
        }
        if thirdTitle, ThirdDesktop.check != nil {
            FileHandle.standardError.write(Data("third_camera_issue=\(machine.playbackStatus.steps) \(machine.desktopCameraDiagnostic)\n".utf8))
        }
        #endif
        return (machine, [:], [:])
    }

    #if TITLE03_DESKTOP
    private func thirdTransitionLayer() throws -> PlayerLayer? {
        guard let phase = try machine.desktopTransition(), var transition = thirdTransition else { return nil }
        let (image, alpha) = try transition.sample(phase) { location in
            try self.staticRaster(location, selectedMember: nil).image
        }
        thirdTransition = transition
        return PlayerLayer(id: PlayerLayer.thirdTransitionID, image: image, hoverImage: nil, x: 0, y: 0,
            priority: phase.priority, opacity: alpha, scaleXPercent: 100, scaleYPercent: 100,
            alignmentXPercent: 0, alignmentYPercent: 0, usesVolumeButtonOffsets: false, isWindowControl: false)
    }
    #endif

    private func snapshot(movie: PlayerMovie? = nil, isSystemLoadFrame: Bool = false,
                          isSystemSaveTask: Bool = false,
                          sceneFrames: [UInt64: CGImage] = [:], sceneIssues: [UInt64: String] = [:],
                          display: DisplaySample? = nil) -> PlayerState {
        let choiceButtons = machine.storyChoiceButtons
        let visibleChoiceButtons = machine.visibleStoryChoiceButtons
        let loadMenuButtons = machine.loadMenuButtons
        let systemTaskMenuButtons = machine.systemTaskMenuButtons
        let confirmationButtons = machine.loadConfirmationButtons
        let sampled = display ?? displaySample()
        let layers = sampled.view.staticImageLayers
        if thirdTitle && !isSystemLoadFrame {
            if machine.canStartFromTitle || layers.contains(where: { ThirdDesktop.titleBackgrounds.contains($0.resource.sourceSHA256) }) {
                thirdInsideStory = false
            } else if machine.currentStoryDialoguePosition != nil ||
                        layers.contains(where: { $0.resource.sourceSHA256 == PlayerCutinSource.sha256 }) {
                thirdInsideStory = true
            }
        }
        let sceneMovie = thirdInsideStory ? thirdStoryMovie : cutinSource
        let loadPageButtonPoints: [UInt64: CGPoint] = loadMenuButtons.reduce(into: [:]) { points, handle in
            guard machine.loadPageIndex(handle) != nil,
                  let layer = layers.first(where: { $0.id == handle }) else { return }
            let x = layer.alignmentXPercent == 100 ? layer.x - 1 : layer.x + (layer.alignmentXPercent == 0 ? 1 : 0)
            let y = layer.alignmentYPercent == 100 ? layer.y - 1 : layer.y + (layer.alignmentYPercent == 0 ? 1 : 0)
            points[handle] = CGPoint(x: CGFloat(x), y: CGFloat(y))
        }
        let messages = sampled.view.messageTextLayers
        let openingWhite = layers.contains { $0.resource.sourceSHA256 == Self.openingWhiteDigest }
        let openingBamboo = layers.first { $0.resource.sourceSHA256 == Self.openingBambooDigest }
        let openingOverlap = openingPresentationPending ? machine.linearSceneOverlap : nil
        let openingPresentation = openingPresentationPending && isDialoguePresentationWait &&
            (openingWhite || openingBamboo != nil)
        let openingDialogueReady = messages.contains { $0.isVisible && $0.canvasBounds != nil }
        if openingPresentationPending, openingBamboo != nil, openingDialogueReady,
           !isDialoguePresentationWait, openingOverlap == nil {
            openingPresentationPending = false
        }
        let windowAnimation = windowControlState
        var unavailableLayers: [String] = []
        var unavailableLayerFailures: [UInt64: String] = [:]
        var unimplementedAnimationCount = 0
        var cutin: PlayerCutin?
        var visibleSaveThumbnails = 0
        let fullTextAlphas = sampledFullTextAlphas(layers)
        let centerTextMasks = sampledCenterTextMasks(layers, messages: messages)
        var rendered: [PlayerLayer] = []
        func resolveLayer(_ layer: ScriptMachine.StaticImageLayer) -> PlayerLayer? {
            let path = layer.resource.sourceFile.lowercased()
            let upperDialogueMenu = path.contains("/avg/uppermenu/")
            if openingPresentation {
                // The opening's unbound text motion exposes its embedded
                // sample bars when treated as a static raster.
                if openingWhite, textEffectTime(layer) != nil,
                   layer.boundRasterPreview == nil, layer.boundTextureLocations.isEmpty { return nil }
                if !openingDialogueReady, upperDialogueMenu || path.contains("/avg/window/") { return nil }
            }
            if portraitExitIsFinished(layer) { return nil }
            if isSystemLoadFrame, layer.resource.sourceSHA256 == "2b51a5003ff1e0663da31d3e0ccd2ec43f4baa2d0b88ffe67c35a257746cf9c7",
               layer.selectedMember == 0 {
                // Both active layers of the original log input mask are type-6 hit regions.
                return nil
            }
            if isSystemLoadFrame, layer.resource.sourceSHA256 == "3df2eb1319b962fc497540d79d8f476f14925e191cb51ddcfaf549cd8ff1f376",
               messages.contains(where: { $0.id == layer.id }) {
                // The sole texture is the live message surface, drawn by sceneCanvas.
                return nil
            }
            if recipe.isNonDrawingMotion(layer.resource, selectedMember: layer.selectedMember) {
                return nil
            }
            if let alpha = dialogBlackOpacity(layer),
               let pixel = Self.blackPixel {
                // Bounded preview of the audited 1280×720 untextured dialog layer.
                return PlayerLayer(id: layer.id, image: pixel, hoverImage: nil, x: layer.x, y: layer.y,
                    priority: layer.priority, opacity: alpha, scaleXPercent: 128000, scaleYPercent: 72000,
                    alignmentXPercent: 0, alignmentYPercent: 0, textureFilter: nil,
                    usesVolumeButtonOffsets: false, isWindowControl: false, isDialogBlack: true)
            }
            // The audited cursor's None and Skip actions contain no draw keys.
            let isDialogueCursor = layer.resource.sourceSHA256 == Self.dialogueCursorDigest ||
                (thirdTitle && layer.resource.sourceSHA256 == ThirdDesktop.messageCursor)
            if isDialogueCursor, layer.selectedMember == 0 || layer.selectedMember == 3 {
                return nil
            }
            func layerIssue(_ source: ScriptLocation, _ reason: String) -> String {
                let member: String
                if source == layer.resource, let index = layer.selectedMember {
                    let names = recipe.motionNames(source) ?? []
                    let name = names.indices.contains(Int(index)) ? " \(names[Int(index)])" : ""
                    let types = recipe.motionKeyTypes(source, selectedMember: index)?.map(String.init).joined(separator: ", ")
                    let details = types.map { " · 关键帧类型 \($0)" } ?? ""
                    let firstKeys = recipe.motionKeys(source, selectedMember: index, time: 0)
                    let firstTypes = firstKeys?.map { String($0.type) }.joined(separator: ", ")
                    let firstFrame = firstTypes.map { " · 起始绘制顺序 \($0)" } ?? ""
                    let textures = firstKeys.flatMap { recipe.scopedTextureKeys($0) }?.compactMap { entry -> String? in
                        let key = entry.texture
                        guard let number = key.texture_numbers?.first else { return nil }
                        let rect = key.source_areas?.first
                        let area = rect?.count == 4 && rect?.allSatisfy({ $0 == 0 }) == true ? "（整图）" : ""
                        let texture = recipe.embeddedTexture(source, slot: number)
                        let embedded = texture.map { texture in
                            let anchor = texture.hasZeroAnchorOffset ? " · 附加锚点偏移为零" : ""
                            return " [内嵌 \(texture.name)\(anchor)]"
                        } ?? ""
                        var scope = entry.states.isEmpty ? "" : " [绘制状态层数 \(entry.states.count)]"
                        if !entry.states.isEmpty, let state = recipe.axisAlignedState(entry.states) {
                            scope += " [平移 \(state.x), \(state.y) · 缩放 \(state.scaleX), \(state.scaleY)]"
                        }
                        if let local = recipe.axisAlignedState([key]) {
                            scope += " [纹理平移 \(local.x), \(local.y) · 缩放 \(local.scaleX), \(local.scaleY)]"
                        }
                        if let anchor = key.literalAnchorRatio {
                            scope += " [纹理锚点比例 \(anchor.x), \(anchor.y)]"
                        }
                        if texture?.hasZeroAnchorOffset == true, let size = texture?.size,
                           !layer.playerNeedsTransform, layer.alignmentXPercent == 0, layer.alignmentYPercent == 0,
                           layer.scaleXPercent > 0, layer.scaleYPercent > 0,
                           let rect = recipe.fullTextureRectangle(key, size: size,
                               host: CGAffineTransform(translationX: CGFloat(layer.x), y: CGFloat(layer.y))
                                   .scaledBy(x: CGFloat(layer.scaleXPercent) / 100,
                                             y: CGFloat(layer.scaleYPercent) / 100)),
                           let frame = recipe.applyingAxisAlignedState(entry.states, to: rect,
                               target: CGSize(width: PlayerViewport.width, height: PlayerViewport.height)) {
                            scope += " [起始矩形试算 \(frame.minX), \(frame.minY), \(frame.width), \(frame.height)]"
                        }
                        if let opacity = recipe.composedOpacity(texture: key, states: entry.states) {
                            scope += " [起始透明度 \(opacity)/255]"
                        }
                        if let modes = recipe.composedRasterModes(texture: key, states: entry.states) {
                            scope += " [后端混合 \(modes.blend) · 采样 \(modes.sampling)]"
                        }
                        return "\(number)\(area)\(embedded)\(scope)"
                    }.joined(separator: ", ") ?? ""
                    let textureDetails = textures.isEmpty ? "" : " · 首路纹理 \(textures)"
                    let sampled = layer.motionElapsedTicks.flatMap {
                        recipe.motionKeys(source, selectedMember: index, time: $0)
                    }
                    let sampledFrame = sampled.flatMap { keys in
                        layer.motionElapsedTicks.map { time in
                            " · 宿主时钟 \(time) · 试采样类型 " + keys.map { String($0.type) }.joined(separator: ", ")
                        }
                    } ?? ""
                    member = " · 动作 \(index)\(name)\(details)\(firstFrame)\(textureDetails)\(sampledFrame)"
                } else {
                    member = ""
                }
                let channel = layer.drawChannel.map { " · ABMP 音频通道 \($0)" } ?? ""
                return "图层 \(layer.id) · \(source.sourceFile) · offset \(source.byteOffset), length \(source.byteLength), SHA-256 \(source.sourceSHA256)\(member)\(channel) · \(reason)"
            }
            if thirdTitle {
                let digest = layer.resource.sourceSHA256
                if isSystemLoadFrame && machine.isWaitingInDialogueLog {
                    do {
                        if let view = try thirdHistoryLayer(layer) { return view }
                    } catch {
                        let detail = layerIssue(layer.resource, String(describing: error))
                        unavailableLayers.append(detail)
                        unavailableLayerFailures[layer.id] = detail
                        return nil
                    }
                }
                if ThirdDesktop.effects.contains(digest) || ThirdComposites.supports(layer) || ThirdPortrait.supports(layer) {
                    do { return try thirdEffectLayer(layer) }
                    catch {
                        let reason = layerIssue(layer.resource, String(describing: error))
                        unavailableLayers.append(reason)
                        unavailableLayerFailures[layer.id] = reason
                        return nil
                    }
                }
                if digest == Self.portraitMotionDigest && !layer.filterOverrides.isEmpty && ThirdDesktop.check != nil {
                    let descriptor = layer.filterOverrides[0] ?? ""
                    let label = descriptor.split(separator: ",").first ?? ""
                    let event = "third_portrait_filter=\(layer.id) kind=\(label.prefix(16)) sha=\(Data(descriptor.utf8).sha256Hex) bound=\(layer.boundTextureLocations.count)\n"
                    FileHandle.standardError.write(Data(event.utf8))
                }
                if digest == ThirdDesktop.caution, layer.selectedMember == 0, let time = layer.motionElapsedTicks {
                    guard time < 4000 else { return nil }
                    do {
                        guard let frame = recipe.embeddedTexture(layer.resource,slot:0),
                              frame.size == CGSize(width:1280,height:720) else {
                            throw ResourceError.rejected("third_caution_texture")
                        }
                        let image = try staticRaster(frame.location, selectedMember:nil).image
                        let fade = min(ThirdDesktop.ramp(time,0,500),1 - ThirdDesktop.ramp(time,3500,500))
                        return PlayerLayer(id:layer.id,image:image,hoverImage:nil,x:0,y:0,priority:layer.priority,
                            opacity:UInt8(clamping:Int(fade*CGFloat(layer.opacity))),scaleXPercent:100,scaleYPercent:100,
                            alignmentXPercent:0,alignmentYPercent:0,usesVolumeButtonOffsets:false,isWindowControl:false)
                    } catch {
                        unavailableLayers.append(layerIssue(layer.resource,String(describing:error)))
                        return nil
                    }
                }
                if digest == ThirdDesktop.mainTitle, let time = layer.motionElapsedTicks, time < 8042, cutinSource != nil {
                    let alpha = ThirdDesktop.ramp(time,0,1000) * (1 - ThirdDesktop.ramp(time,3500,1500))
                    cutin = PlayerCutin(elapsed: time, id: layer.id, priority: layer.priority - 1, bounds: CGRect(x:0,y:0,width:1280,height:720),
                                        opacity:UInt8(clamping:Int(CGFloat(layer.opacity)*alpha)))
                    if time < 7000 { return nil }
                }
                if digest == ThirdDesktop.dialogSurface, messages.contains(where: { $0.id == layer.id }) { return nil }
                // Selection plates exist in the object pool before a choice is active.
                if digest == ThirdDesktop.choicePlate, visibleChoiceButtons[layer.id] == nil { return nil }
                if textEffectTime(layer) != nil, layer.boundRasterPreview == nil,
                   layer.boundTextureLocations.isEmpty { return nil }
                if digest == ThirdDesktop.titleButton || digest == ThirdDesktop.extraButton || digest == ThirdDesktop.configButton ||
                   digest == ThirdDesktop.titlePanel || digest == ThirdDesktop.dialogFrame || digest == ThirdDesktop.cover {
                    do { return try thirdInterfaceLayer(layer) }
                    catch {
                        let detail = layerIssue(layer.resource, String(describing: error))
                        unavailableLayers.append(detail)
                        unavailableLayerFailures[layer.id] = detail
                        return nil
                    }
                }
            }
            if let windowAnimation, recipe.windowTextureIsOffCanvas(layer, offsetY: windowAnimation.y, canvasHeight: Int(PlayerViewport.height)) {
                if thirdTitle { return nil }
                unavailableLayers.append(layerIssue(layer.resource, "窗口纹理位于画布外，跨图层合成仅应用于已核对的控件"))
                return nil
            }
            if let frame = sceneFrames[layer.id] {
                return PlayerLayer(id: layer.id, image: frame, hoverImage: nil, x: layer.x, y: layer.y,
                    priority: layer.priority, opacity: layer.opacity, scaleXPercent: layer.scaleXPercent,
                    scaleYPercent: layer.scaleYPercent, alignmentXPercent: layer.alignmentXPercent,
                    alignmentYPercent: layer.alignmentYPercent, textureFilter: layer.textureFilter,
                    usesVolumeButtonOffsets: false, isWindowControl: false)
            }
            if let reason = sceneIssues[layer.id] {
                let detail = layerIssue(layer.resource, reason)
                unavailableLayerFailures[layer.id] = detail
                unavailableLayers.append(detail)
                unimplementedAnimationCount += 1
                return nil
            }
            if let videoLayer = cutinLayer(layer) {
                cutin = videoLayer
                return nil
            }
            if layer.resource.sourceSHA256 == ScriptImageRecipe.noiseMovieDigest {
                do {
                    return try noiseMovieLayer(layer)
                } catch {
                    let state = "混合 \(layer.imageBlendMode ?? 0) · 采样 \(layer.textureFilter ?? 0) · 颜色 \(String(describing: layer.imageColor)) · 变换 \(layer.unappliedTransform) · 绑定数 \(layer.boundTextureLocations.count) · 滤镜数 \(layer.filterOverrides.count)"
                    let detail = layerIssue(layer.resource, "\(error) · \(state)")
                    unavailableLayers.append(detail)
                    unavailableLayerFailures[layer.id] = detail
                    unimplementedAnimationCount += 1
                    return nil
                }
            }
            if layer.resource.sourceSHA256 == Self.portraitTransitionDigest {
                do {
                    return try portraitTransitionLayer(layer)
                } catch {
                    let detail = layerIssue(layer.resource, String(describing: error))
                    unavailableLayers.append(detail)
                    unavailableLayerFailures[layer.id] = detail
                    unimplementedAnimationCount += 1
                    return nil
                }
            }
            if isTitleSceneMotion(layer), let frame = try? titleSceneFrame(layer) {
                return frame
            }
            if layer.resource.sourceSHA256 == ScriptImageRecipe.screenParticleDigest,
               recipe.hasDirectNestedMotion(layer.resource) {
                do {
                    return try screenParticleLayer(layer)
                } catch {
                    let detail = layerIssue(layer.resource, String(describing: error))
                    unavailableLayers.append(detail)
                    unavailableLayerFailures[layer.id] = detail
                    unimplementedAnimationCount += 1
                    return nil
                }
            }
            if recipe.hasAdditiveParticleOverlay(layer) {
                do {
                    guard let image = try recipe.particleOverlay(layer, data: rasterPayload(layer.resource),
                        screen: false, particleTable: machine.particleRandomTable) else { return nil }
                    return PlayerLayer(id: layer.id, image: image, hoverImage: nil, x: 0, y: 0,
                        priority: layer.priority, opacity: 255, scaleXPercent: 100, scaleYPercent: 100,
                        alignmentXPercent: 0, alignmentYPercent: 0, textureFilter: 1,
                        usesVolumeButtonOffsets: false, isWindowControl: false, isAdditiveParticleOverlay: true)
                } catch {
                    let detail = layerIssue(layer.resource, String(describing: error))
                    unavailableLayers.append(detail)
                    unavailableLayerFailures[layer.id] = detail
                    unimplementedAnimationCount += 1
                    return nil
                }
            }
            if let flash = sampleBoundImageFlash(layer) {
                guard flash.alpha > 0 else { return nil }
                do {
                    let raster = try staticRaster(flash.source, selectedMember: nil)
                    return PlayerLayer(id: layer.id, image: raster.image, hoverImage: nil,
                        x: layer.x, y: layer.y, priority: layer.priority, opacity: flash.alpha,
                        scaleXPercent: 100, scaleYPercent: 100, alignmentXPercent: layer.alignmentXPercent,
                        alignmentYPercent: layer.alignmentYPercent, textureFilter: 0,
                        usesVolumeButtonOffsets: false, isWindowControl: false)
                } catch {
                    let detail = layerIssue(flash.source, String(describing: error))
                    unavailableLayers.append(detail)
                    unavailableLayerFailures[layer.id] = detail
                    return nil
                }
            }
            let unboundFlash = [Self.whiteFlashDigest, Self.layeredFlashDigest, Self.additiveFlashDigest, Self.imageFlashDigest].contains(layer.resource.sourceSHA256) &&
                layer.selectedMember == 0 && layer.boundRasterPreview == nil
            if let flash = sampleWhiteFlash(layer), let pixel = flashPixel(flash.rgb) {
                let usesImageAlignment = layer.resource.sourceSHA256 == Self.imageFlashDigest
                if flash.hasUnboundTexture {
                    unavailableLayers.append(layerIssue(layer.resource, "已绘制白光，槽 0 纹理指令尚未核对"))
                    unimplementedAnimationCount += 1
                }
                return PlayerLayer(id: layer.id, image: pixel, hoverImage: nil, x: layer.x, y: layer.y,
                    priority: layer.priority, opacity: flash.alpha,
                    scaleXPercent: Int32(flash.size.x * 100), scaleYPercent: Int32(flash.size.y * 100),
                    alignmentXPercent: usesImageAlignment ? layer.alignmentXPercent : 50,
                    alignmentYPercent: usesImageAlignment ? layer.alignmentYPercent : 50, textureFilter: nil,
                    usesVolumeButtonOffsets: false, isWindowControl: false, isWhiteFlash: true,
                    isAdditiveFlash: flash.additive)
            }
            if unboundFlash, let time = layer.motionElapsedTicks {
                guard let keys = flashMotionKeys(layer.resource, time: time) else {
                    unavailableLayers.append(layerIssue(layer.resource, "当前时钟 \(time) 缺少动作采样，原版时间控制尚未复现"))
                    unimplementedAnimationCount += 1
                    return nil
                }
                if keys.allSatisfy({ $0.type == 0 || recipe.isEmptyFlashTexture($0, layer: layer) }) {
                    return nil
                }
            }
            if layer.resource.sourceSHA256 == Self.centerTextDigest,
               let action = layer.selectedMember, (0...5).contains(action),
               let bounds = messages.first(where: { $0.id == layer.id })?.canvasBounds {
                if fullTextAlphas[layer.id] == nil && centerTextMasks[layer.id] == nil {
                    unavailableLayers.append(layerIssue(layer.resource, "实时文字区域 \(bounds)，双纹理过渡或当前动作无法采样"))
                }
                return nil
            }
            if layer.resource.sourceSHA256 == Self.fullTextDigest,
               let action = layer.selectedMember, (0...1).contains(action),
               let bounds = messages.first(where: { $0.id == layer.id })?.canvasBounds {
                // Slot 0 has no raster. Type 4 draws slot 1, the live text surface.
                if fullTextAlphas[layer.id] == nil {
                    unavailableLayers.append(layerIssue(layer.resource, "全屏文字区域 \(bounds)，消息动作无法采样"))
                }
                return nil
            }
            if Self.messageSurfaceOnlyLayerDigests.contains(layer.resource.sourceSHA256),
               recipe.hasNamedMessageSurface(layer.resource),
               messages.contains(where: { $0.id == layer.id && $0.isVisible && $0.canvasBounds != nil }) {
                // These hash-bound containers have only *MesSurface; sceneCanvas renders the matching live message layer.
                return nil
            }
            do {
                if isSystemLoadFrame, layer.resource.sourceFile.lowercased().hasSuffix("/saveload/thumimage.b") {
                    do {
                        let patch = loadThumbnailBounds(layer)
                        guard let x = Int32(exactly: Int(patch.minX)),
                              let y = Int32(exactly: Int(patch.minY)) else {
                            throw ResourceError.rejected("thumbnail_composition_position_out_of_range")
                        }
                        let image: CGImage
                        let usedBackdrop: Bool
                        do {
                            image = try composedLoadThumbnail(layer)
                            usedBackdrop = false
                        } catch ResourceError.rejected("thumbnail_composition_requires_backdrop") {
                            guard !messages.contains(where: {
                                guard $0.isVisible, ($0.priority ?? Int32.max) <= layer.priority,
                                      let bounds = $0.canvasBounds else { return false }
                                return patch.intersects(CGRect(x: Int(bounds[0]), y: Int(bounds[1]),
                                    width: Int(bounds[2]) - Int(bounds[0]), height: Int(bounds[3]) - Int(bounds[1])))
                            }) else { throw ResourceError.rejected("thumbnail_composition_text_backdrop") }
                            image = try composedLoadThumbnail(layer, backdrop: rendered)
                            usedBackdrop = true
                        }
                        if layer.boundRasterPreview?.sourceFile.hasPrefix("save-slot/") == true {
                            visibleSaveThumbnails += 1
                            if !tracedComposedSaveThumbnail {
                                tracedComposedSaveThumbnail = true
                                FileHandle.standardError.write(Data(
                                    "player_composed_save_thumbnail=1 backdrop=\(usedBackdrop)\n".utf8))
                            }
                        }
                        return PlayerLayer(id: layer.id, image: image, hoverImage: nil, x: x, y: y,
                            priority: layer.priority, opacity: 255, scaleXPercent: 100, scaleYPercent: 100,
                            alignmentXPercent: 0, alignmentYPercent: 0, usesVolumeButtonOffsets: false, isWindowControl: false)
                    } catch {
                        unavailableLayers.append(layerIssue(layer.resource, String(describing: error)))
                    }
                }
                let hasLiveMessageSurface = messages.contains { $0.id == layer.id && $0.canvasBounds != nil }
                if let textures = try dialogueFrameTextures(layer) {
                    guard let image = textures.first?.image ?? Self.whitePixel else { return nil }
                    return PlayerLayer(id: layer.id, image: image, hoverImage: nil, x: layer.x, y: layer.y,
                        priority: layer.priority, opacity: layer.opacity, scaleXPercent: 100, scaleYPercent: 100,
                        alignmentXPercent: 0, alignmentYPercent: 0, textureFilter: nil,
                        usesVolumeButtonOffsets: false, isWindowControl: false, dialogueFrameTextures: textures,
                        messageSurfaceOrigin: hasLiveMessageSurface ? dialogueSurfaceOrigin(layer) : nil)
                }
                if let member = layer.selectedMember, let time = layer.motionElapsedTicks,
                   recipe.hasNoActiveDrawKey(layer.resource, selectedMember: member, time: time) {
                    return nil
                }
                let isChoiceRaster = layer.resource.sourceFile.lowercased().hasSuffix("/select/selectbutton.b")
                let portraitFilter = thirdTitle && layer.resource.sourceSHA256 == Self.portraitMotionDigest
                    ? layer.filterOverrides[0] : nil
                let raster: Raster
                var usesBoundRaster = false
                var boundMotion: (offset: CGPoint, sampling: Int32?)?
                let dialogButtonTexture = dialogButtonBaseRasterSource(layer)
                let voiceCheckAction: Int32? = layer.resource.sourceSHA256 == Self.configurationVoiceCheckDigest
                    ? layer.researchButtonChecked.map { $0 ? 5 : 0 } : nil
                let blur: String?
                if !layer.isTheoraResource,
                   (layer.selectedMember == nil && layer.motionElapsedTicks == nil) || layer.selectedMember == 0,
                   layer.boundTextureLocations.isEmpty, layer.filterOverrides.count == 1,
                   let descriptor = layer.filterOverrides[0], BlurFilterCandidate.parameters(descriptor) != nil {
                    blur = descriptor
                } else {
                    blur = nil
                }
                let titleIdleTexture = titleButtonLabelTexture(layer)
                let isLockedTitleLabel = titleIdleTexture != nil && layer.researchButtonLocked == true
                let titleButtonHasBoundImages = titleIdleTexture != nil ||
                    (machine.titleButtons[layer.id] != nil && !layer.boundTextureLocations.isEmpty &&
                     Self.composedButtonRasterHashes.contains(layer.resource.sourceSHA256))
                let preferredTitleButtonRaster: Raster?
                if titleButtonHasBoundImages && !isLockedTitleLabel {
                    do {
                        preferredTitleButtonRaster = try composedButtonRasterCandidate(layer, timeOverride: 500)
                    } catch {
                        preferredTitleButtonRaster = nil
                        if ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_TITLE_BUTTONS"] == "1" {
                            FileHandle.standardError.write(Data(
                                "player_title_button_raster_failed=1 handle=\(layer.id) reason=\(error)\n".utf8))
                        }
                    }
                } else {
                    preferredTitleButtonRaster = nil
                }
                do {
                    if let preferredTitleButtonRaster {
                        raster = preferredTitleButtonRaster
                        boundMotion = boundMotionSample(layer)
                        if ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_TITLE_BUTTONS"] == "1" {
                            FileHandle.standardError.write(Data(
                                "player_title_button_raster_composed=1 handle=\(layer.id) phase=\(machine.phase.rawValue) slots=\(layer.boundTextureLocations.keys.sorted())\n".utf8))
                        }
                    } else if let titleIdleTexture {
                        // Slot 0 is the script's normal-state label, while
                        // the container's embedded bitmap is only a default.
                        // Keep slot 1 available to the existing hover path.
                        raster = try staticRaster(titleIdleTexture, selectedMember: nil)
                        if ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_TITLE_BUTTONS"] == "1" {
                            FileHandle.standardError.write(Data(
                                "player_title_button_idle_bound=\(layer.id) phase=\(machine.phase.rawValue) locked=\(isLockedTitleLabel) sha256=\(titleIdleTexture.sourceSHA256)\n".utf8))
                        }
                    } else if let voiceCheckAction,
                              let check = try composedButtonRasterCandidate(layer, timeOverride: 0,
                                                                           memberOverride: voiceCheckAction) {
                        raster = check
                    } else if let dialogButtonTexture,
                              let bound = try? staticRaster(dialogButtonTexture, selectedMember: nil) {
                        raster = bound
                        usesBoundRaster = true
                        boundMotion = boundMotionSample(layer)
                    } else {
                        // Click and Auto draw the same verified bitmap.
                        // Auto's color is applied by the canvas.
                        let member = isDialogueCursor && layer.selectedMember == 2 ? 1 : layer.selectedMember
                        raster = try staticRaster(layer.resource, selectedMember: member,
                                                  choiceHover: isChoiceRaster ? false : nil, blur: blur)
                    }
                } catch ResourceError.rejected(let reason) where [
                    "abmp_raster_requires_motion", "abmp_raster_requires_composition", "abmp_raster_recipe_missing"
                ].contains(reason) && !isChoiceRaster {
                    if let buttonRaster = try composedButtonRasterCandidate(layer) {
                        raster = buttonRaster
                    } else if let embedded = embeddedPortraitRaster(layer) {
                        raster = try staticRaster(embedded.source, selectedMember: nil, blur: portraitFilter)
                        boundMotion = embedded.motion
                    } else {
                        guard let preview = layer.boundRasterPreview else { throw ResourceError.rejected(reason) }
                        do {
                            raster = try staticRaster(preview, selectedMember: nil, blur: portraitFilter)
                            usesBoundRaster = true
                        } catch {
                            let detail = layerIssue(preview, "绑定图片无法绘制 · \(error)")
                            unavailableLayerFailures[layer.id] = detail
                            unavailableLayers.append(detail)
                            return nil
                        }
                    }
                    if boundMotion == nil { boundMotion = boundMotionSample(layer) }
                    if usesBoundRaster && boundMotion?.sampling == nil {
                        if ["abmp_raster_requires_motion", "abmp_raster_requires_composition", "theora_image_layer_playback_unsupported"].contains(reason) {
                            unimplementedAnimationCount += 1
                        }
                        let detail = boundMotion == nil
                            ? "已绘制脚本绑定图片，当前动作未应用"
                            : "已绘制脚本绑定图片并应用位移，完整动作尚未核对"
                        unavailableLayers.append(layerIssue(layer.resource, "\(detail) · \(reason)"))
                    }
                }
                if let filter = layer.textureFilter, ![0, 1, 2].contains(filter) {
                    unavailableLayers.append(layerIssue(layer.resource, "纹理采样设置 \(filter) 尚未映射，使用默认采样"))
                }
                if layer.playerNeedsTransform {
                    unavailableLayers.append(layerIssue(layer.resource, "图层变换未完成：\(layer.unappliedTransformReasons.joined(separator: ","))"))
                }
                var dialogFrameOpacity: UInt8?
                if raster.isInterfaceBackgroundPreview,
                   layer.resource.sourceSHA256 == "7c0cb9495c6a551403d42832ee067caa42d31677cfcbbb4ef0f4e3489ab70c55",
                   let action = layer.selectedMember, let time = layer.motionElapsedTicks,
                   let keys = recipe.samplePartialMotion(layer.resource, selectedMember: action, time: time) {
                    if keys.allSatisfy({ $0.type == 0 }) { return nil }
                    if let frame = keys.first(where: { $0.type == 4 && $0.texture_numbers?.first == 1 }),
                       let modes = recipe.composedRasterModes(texture: frame, states: []),
                       modes.blend == 1, modes.sampling == 0 {
                        dialogFrameOpacity = recipe.composedOpacity(texture: frame, states: [])
                    }
                }
                if raster.isInterfaceBackgroundPreview {
                    var detail = "仅显示静态底图，复合演出尚未实现"
                    if layer.resource.sourceFile.lowercased().hasSuffix("/script/dialog/message.b") {
                        let action = layer.selectedMember.map(String.init) ?? "无"
                        let ticks = layer.motionElapsedTicks.map(String.init) ?? "无"
                        detail = dialogFrameOpacity == nil
                            ? "弹窗静态边框，动作 \(action)，动作时钟 \(ticks)"
                            : "已采样边框透明度，文字表面合成尚未核对"
                    }
                    unavailableLayers.append(layerIssue(layer.resource,
                        "\(detail) · 位置 (\(layer.x), \(layer.y)) · 锚点 (\(layer.alignmentXPercent), \(layer.alignmentYPercent))"))
                }
                var hoverImage: CGImage?
                if isChoiceRaster && choiceButtons[layer.id] != nil {
                    do { hoverImage = try staticRaster(layer.resource, selectedMember: nil, choiceHover: true).image }
                    catch { unavailableLayers.append(layerIssue(layer.resource, "悬停图层 · \(error)")) }
                } else if let voiceCheckAction, layer.researchButtonLocked == false {
                    do {
                        let hoverAction: Int32 = voiceCheckAction == 5 ? 3 : 8
                        if let candidate = try composedButtonRasterCandidate(layer, timeOverride: 0,
                            memberOverride: hoverAction), candidate.originOffset == raster.originOffset,
                            candidate.image.width == raster.image.width, candidate.image.height == raster.image.height {
                            hoverImage = candidate.image
                        }
                    } catch {
                        unavailableLayers.append(layerIssue(layer.resource, "悬停图层 · \(error)"))
                    }
                } else if !isLockedTitleLabel, let hover = layer.hoverResource {
                    do { hoverImage = try staticRaster(hover, selectedMember: nil).image }
                    catch { unavailableLayers.append(layerIssue(hover, "悬停图层 · \(error)")) }
                } else if let hoverMember = loadButtonHoverMember(layer, menuButtons: systemTaskMenuButtons,
                                                               confirmationButtons: confirmationButtons) {
                    do {
                        if let member = try recipe.member(layer.resource, hoverMember) {
                            let source = ScriptLocation(sourceFile: layer.resource.sourceFile,
                                sourceSHA256: layer.resource.sourceSHA256, byteOffset: member.offset,
                                byteLength: member.length, rangeSHA256: member.sha256, lineNumber: 1)
                            hoverImage = try staticRaster(source, selectedMember: nil).image
                        }
                    } catch {
                        unavailableLayers.append(layerIssue(layer.resource, "悬停图层 · \(error)"))
                    }
                }
                let auditedDialogueFrame = [
                    "4cc07581ee78126b0bbbafb7dfd9dbbcdb78d025ec687f0d910e22f79fea9b5b",
                    "7fe70fef6d1b9d8ef72b855ad89c21c3db087b5c511a134863bfbb9e762924c7"
                ].contains(layer.resource.sourceSHA256)
                var alignmentX = layer.alignmentXPercent
                var alignmentY = layer.alignmentYPercent
                if usesBoundRaster && dialogButtonTexture != nil ||
                    isSystemLoadFrame && raster.originOffset == .zero &&
                        (layer.resource.sourceSHA256 == Self.saveSlotFrameDigest ||
                         Self.saveFooterButtonDigests.contains(layer.resource.sourceSHA256) ||
                         machine.isLoadPageChecked(layer.id)) {
                    // The dialog script positions these raw rasters by their center.
                    alignmentX = 50
                    alignmentY = 50
                }
                if raster.isInterfaceBackgroundPreview, !layer.hasExplicitAlignment,
                   layer.resource.sourceFile.lowercased().hasSuffix("/script/dialog/message.b") {
                    // Center the audited static frame on the script's dialog position.
                    alignmentX = 50
                    alignmentY = 50
                }
                if usesBoundRaster && !layer.hasExplicitAlignment && layer.resource.sourceSHA256 ==
                    Self.portraitMotionDigest {
                    // Audited motion_basicset type-4 keys use the center-bottom anchor.
                    alignmentX = 50
                    alignmentY = 100
                }
                let volumeButton = layer.resource.sourceSHA256 ==
                    "63215beb5843f6cf52577c8202e350e80baaa8fc6b808255e093e125084383fa"
                let systemButton = layer.resource.sourceSHA256 ==
                    "fbdc9326ec004de7c81fe0e38724ab16ec1564349a01543444d8773bddd35e7a"
                if systemButton || volumeButton || (thirdTitle && layer.resource.sourceSHA256 == ThirdDesktop.choicePlate) {
                    // The slot-0 and slot-1 texture keys both anchor at their center.
                    alignmentX = 50
                    alignmentY = 50
                }
                if isSystemLoadFrame, layer.selectedMember == 0, [
                    "338cadc3ac13bb4910489793357c54a1c5ad49a49c3ebb70097984b33e89869c",
                    "bf883fe2270eec13464517816f8c93b5606c457db1c08b97033a9ae5dc97e5d1",
                    "b6d56d4bcac78361763b872a01d8b58fbc7b32e068545a6f7be03184ae918652"
                ].contains(layer.resource.sourceSHA256) {
                    alignmentX = 50
                    alignmentY = 50
                }
                if raster.isInterfaceBackgroundPreview && auditedDialogueFrame {
                    // Older receipts omit keyframes. The audited frame's anchor is (0%, 100%).
                    var anchor = (x: 0.0, y: 1.0)
                    if let index = layer.selectedMember,
                       let keys = recipe.motionKeys(layer.resource, selectedMember: index, time: 0),
                       let key = keys.first(where: { $0.type == 4 && $0.texture_numbers?.first == 0 }),
                       let ratio = key.literalAnchorRatio {
                        anchor = ratio
                    }
                    if alignmentX == 0 { alignmentX = Int32((anchor.x * 100).rounded()) }
                    if alignmentY == 0 { alignmentY = Int32((anchor.y * 100).rounded()) }
                }
                var motionOffset = boundMotion?.offset ?? .zero
                var opacity = dialogFrameOpacity.map { UInt8((Int(layer.opacity) * Int($0) + 127) / 255) } ?? layer.opacity
                if openingPresentation, let overlap = openingOverlap,
                   layer.resource.sourceSHA256 == Self.openingWhiteDigest {
                    opacity = UInt8(Int(opacity) * (255 - Int(overlap.opacity)) / 255)
                } else if openingPresentation, openingOverlap == nil, let ticks = layer.motionElapsedTicks {
                    let duration: Int32? = layer.resource.sourceSHA256 == Self.openingWhiteDigest ? 1500 :
                        (layer.id == openingBamboo?.id ? 750 : nil)
                    if let duration {
                        opacity = UInt8(clamping: Int64(opacity) * Int64(min(max(ticks, 0), duration)) / Int64(duration))
                    }
                }
                if (systemButton || volumeButton), layer.priority == 1550, let windowAnimation {
                    motionOffset.y += windowAnimation.y
                    opacity = UInt8(Int(opacity) * Int(windowAnimation.alpha) / 255)
                }
                let rasterX = Int32(clamping: Int64(layer.x) + Int64(raster.originOffset.x))
                let rasterY = Int32(clamping: Int64(layer.y) + Int64(raster.originOffset.y))
                let renderedLayer = PlayerLayer(id: layer.id, image: raster.image, hoverImage: hoverImage, x: rasterX, y: rasterY, priority: layer.priority, opacity: opacity,
                                   scaleXPercent: layer.scaleXPercent, scaleYPercent: layer.scaleYPercent,
                                   motionOffset: motionOffset,
                                   alignmentXPercent: alignmentX, alignmentYPercent: alignmentY,
                                   textureFilter: layer.textureFilter ?? boundMotion?.sampling, usesVolumeButtonOffsets: volumeButton,
                                   isWindowControl: systemButton || volumeButton,
                                   isLockedTitleLabel: isLockedTitleLabel, isUpperDialogueMenu: upperDialogueMenu,
                                   isUpperScreenToggle: upperDialogueMenu &&
                                    layer.boundTextureLocations[0]?.sourceFile.hasSuffix("/画面の切り替え_off.png") == true,
                                   isFastForwardButton: systemButton &&
                                    layer.boundTextureLocations[0]?.sourceFile.hasSuffix("/スキップ_off.png") == true,
                                   isDialogueCursor: isDialogueCursor,
                                   titleHoverMark: titleIdleTexture != nil ? titleHoverMark(layer.resource) : nil,
                                   thirdChoice: thirdTitle && layer.resource.sourceSHA256 == ThirdDesktop.choicePlate)
                if renderedLayer.isFastForwardButton, !isSystemLoadFrame, machine.hidesUnreadDialogueSkipButton {
                    return nil
                }
                if isSystemLoadFrame, usesBoundRaster, opacity > 0,
                   layer.boundRasterPreview?.sourceFile.hasPrefix("save-slot/") == true,
                   renderedLayer.bounds.intersects(CGRect(x: 0, y: 0, width: PlayerViewport.width, height: PlayerViewport.height)) {
                    visibleSaveThumbnails += 1
                }
                return renderedLayer
            } catch {
                if case ResourceError.rejected(let reason) = error,
                   ["abmp_raster_requires_motion", "abmp_raster_requires_composition", "theora_image_layer_playback_unsupported"].contains(reason) {
                    unimplementedAnimationCount += 1
                }
                var reason = String(describing: error)
                if layer.resource.sourceSHA256 == PlayerCutinSource.sha256 {
                    reason += " · 演出视频状态 时间 \(layer.motionElapsedTicks ?? -1) 透明度 \(layer.opacity) 缩放 \(layer.scaleXPercent),\(layer.scaleYPercent) 锚点 \(layer.alignmentXPercent),\(layer.alignmentYPercent) 其他变换 \(layer.unappliedTransform)"
                }
                if reason == "theora_image_layer_playback_unsupported",
                   let load = machine.imageLoadLocation(layer.id) {
                    reason += " · 载入 \(load.sourceFile):\(load.lineNumber) · 动作时钟 \(layer.motionElapsedTicks ?? -1)"
                }
                if unboundFlash {
                    let location = machine.imageLoadLocation(layer.id).map { "\($0.sourceFile):\($0.lineNumber)" } ?? "未记录"
                    reason += " · 闪光载入 \(location) · 动作时钟 \(layer.motionElapsedTicks ?? -1) · 槽 0 已绑定 \(layer.boundRasterPreview != nil)"
                    if layer.resource.sourceSHA256 == Self.imageFlashDigest {
                        reason += " · 位置 \(layer.x),\(layer.y) · 锚点 \(layer.alignmentXPercent),\(layer.alignmentYPercent) · 缩放 \(layer.scaleXPercent),\(layer.scaleYPercent) · 透明度 \(layer.opacity) · 颜色 \(String(describing: layer.imageColor)) · 其他变换 \(layer.unappliedTransform)"
                    }
                }
                if layer.resource.sourceSHA256 == "97bb05fa8aaaff094f9ef12978d6fca0c7af6bd3081a01bbedd7ae5c02902a68" {
                    let text = messages.first { $0.id == layer.id }
                    reason += " · 居中文字已提交 \(text != nil) · 文字绘制区域可用 \(text?.canvasBounds != nil)"
                    if let surface = machine.messageSurfaceStatus(layer.id) {
                        reason += " · 文字表面队列 \(surface.pending) 已提交操作 \(surface.committed) 已设置范围 \(surface.hasBounds)"
                    }
                }
                let detail = layerIssue(layer.resource, reason)
                unavailableLayerFailures[layer.id] = detail
                unavailableLayers.append(detail)
                return nil
            }
        }
        for layer in layers {
            if let resolved = resolveLayer(layer) { rendered.append(resolved) }
        }
        #if TITLE03_DESKTOP
        if thirdTitle, !isSystemLoadFrame, movie == nil, thirdTransition != nil {
            do {
                if let layer = try thirdTransitionLayer() { rendered.append(layer) }
            } catch {
                unavailableLayers.append("场景转场 · \(error)")
            }
        }
        #endif
        let barControls = machine.soundmodeBarControls
        for bar in barControls where bar.knob != nil || (thirdTitle && bar.progress != nil) {
            do {
                if bar.knob != nil {
                    rendered.append(contentsOf: try configurationBarLayers(bar))
                } else {
                    rendered.append(contentsOf: try thirdMusicBarLayers(bar))
                }
            } catch {
                unavailableLayers.append("设置滑杆 · \(bar.callbackName) · \(error)")
            }
        }
        if !isSystemLoadFrame, isTitleExitWait, let remaining = machine.clickWaitRemaining,
           let black = Self.blackPixel,
           !titleExitLayers.isEmpty {
            let opacity = UInt8(clamping: (1100 - Int(remaining)) * 255 / 1000)
            rendered.append(contentsOf: titleExitLayers)
            rendered.append(PlayerLayer(id: UInt64.max - 1, image: black, hoverImage: nil,
                x: 0, y: 0, priority: Int32.max, opacity: opacity,
                scaleXPercent: 128000, scaleYPercent: 72000,
                alignmentXPercent: 0, alignmentYPercent: 0, usesVolumeButtonOffsets: false, isWindowControl: false))
            if opacity == 255 { titleExitLayers.removeAll() }
        }
        if let openingBamboo, openingPresentation || openingOverlap != nil, let white = Self.whitePixel {
            // The white capture overlaps the background. The dialogue is
            // above it and can appear while the overlap is still active.
            rendered.append(PlayerLayer(id: PlayerLayer.openingWhiteOverlapID, image: white, hoverImage: nil,
                x: 0, y: 0, priority: openingOverlap == nil ? openingBamboo.priority - 1 : openingBamboo.priority,
                opacity: openingOverlap?.opacity ?? 255, scaleXPercent: 128000, scaleYPercent: 72000,
                alignmentXPercent: 0, alignmentYPercent: 0, usesVolumeButtonOffsets: false, isWindowControl: false))
        }
        for index in rendered.indices {
            rendered[index].objectRoll = sampled.rolls[rendered[index].id] ?? 0
            if let transform = sampled.transforms[rendered[index].id] {
                rendered[index].cameraTransform = transform
            }
        }
        rendered.sort { ($0.priority, $0.id) < ($1.priority, $1.id) }
        let layerDiagnostics: [String] = ProcessInfo.processInfo.environment["MANGEKYOU_PLAYER_LAYER_TRACE"] == "1"
            ? layers.map { layer in
                let visual = rendered.first { $0.id == layer.id }
                let bounds = visual?.bounds ?? .zero
                let raster = visual.map { "\($0.image.width)x\($0.image.height)" } ?? "not_rendered"
                let member = layer.selectedMember.map(String.init) ?? "none"
                let motionTicks = layer.motionElapsedTicks.map(String.init) ?? "none"
                let loadLocation = machine.imageLoadLocation(layer.id).map { "\($0.sourceFile):\($0.lineNumber):\($0.byteOffset)" } ?? "none"
                let sampledKeys = layer.selectedMember.flatMap { member in
                    layer.motionElapsedTicks.flatMap { recipe.motionKeys(layer.resource, selectedMember: member, time: $0) }
                }
                let sampledTypes = sampledKeys?.map { String($0.type) }.joined(separator: ",") ?? "unknown"
                let noActiveDraw = layer.selectedMember.flatMap { member in
                    layer.motionElapsedTicks.map { recipe.hasNoActiveDrawKey(layer.resource, selectedMember: member, time: $0) }
                }.map(String.init) ?? "unknown"
                let boundRaster = layer.boundRasterPreview.map { $0.sourceFile } ?? "none"
                let messageAlpha = layer.resource.sourceSHA256 == Self.centerTextDigest
                    ? " centerTextMask=\(centerTextMasks[layer.id] != nil) messageSurfaceAlpha=\(fullTextAlphas[layer.id].map(String.init) ?? (centerTextMasks[layer.id] == nil ? "unsupported" : "masked"))" : ""
                return "id=\(layer.id) resource=\(layer.resource.sourceFile)#\(layer.resource.sourceSHA256) offset=\(layer.resource.byteOffset) length=\(layer.resource.byteLength) load=\(loadLocation) member=\(member) origin=\(layer.x),\(layer.y) priority=\(layer.priority) opacity=\(layer.opacity) scale=\(layer.scaleXPercent),\(layer.scaleYPercent) alignment=\(layer.alignmentXPercent),\(layer.alignmentYPercent) motionTicks=\(motionTicks) sampledTypes=\(sampledTypes) noActiveDraw=\(noActiveDraw) motionAdvancing=\(layer.motionIsAdvancing) unapplied=\(layer.unappliedTransform) raster=\(raster) bounds=\(bounds.origin.x),\(bounds.origin.y),\(bounds.width),\(bounds.height) boundRaster=\(boundRaster) drawnOpacity=\(visual?.opacity ?? 0)\(messageAlpha)"
            }
            : []
        var scrollbar: PlayerHistoryBar?
        if isSystemLoadFrame, let bar = PlayerHistoryBar(machine) {
            do {
                let barLayers = try dialogueLogScrollbarLayers(bar)
                rendered.append(contentsOf: barLayers)
                rendered.sort { ($0.priority, $0.id) < ($1.priority, $1.id) }
                scrollbar = bar
            } catch {
                unavailableLayers.append("日志滚动条 · \(error)")
            }
        }
        let upperMenuIDs = Set(layers.filter {
            $0.priority == 3010 && $0.resource.sourceFile.lowercased().contains("/avg/uppermenu/")
        }.map(\.id))
        if let upperRight = rendered.filter({ upperMenuIDs.contains($0.id) }).map({ $0.bounds.maxX }).max(),
           upperRight > PlayerViewport.width, upperRight - PlayerViewport.width <= 128 {
            let offset = PlayerViewport.width - upperRight
            for index in rendered.indices where upperMenuIDs.contains(rendered[index].id) {
                rendered[index].motionOffset.x += offset
            }
        }
        let bottomWindowIDs = Set(layers.filter {
            // Controls parked below the canvas do not belong to the visible row.
            $0.priority == 1550 && $0.resource.sourceFile.lowercased().contains("/avg/window/") &&
                (0..<Int32(PlayerViewport.height)).contains($0.y)
        }.map(\.id))
        if let bottomEdge = rendered.filter({ bottomWindowIDs.contains($0.id) }).map({ $0.bounds.maxY }).max(),
           bottomEdge > PlayerViewport.height, bottomEdge - PlayerViewport.height <= 80 {
            let offset = PlayerViewport.height - bottomEdge
            for index in rendered.indices where bottomWindowIDs.contains(rendered[index].id) {
                rendered[index].motionOffset.y += offset
            }
        }
        if !isSystemLoadFrame, machine.executedSteps > 0, !machine.savedCaptureIsBound {
            restoredDisplay = nil
        }
        if !isSystemLoadFrame, movie == nil, let image = restoredDisplay {
            let canvas = CGRect(x: 0, y: 0, width: PlayerViewport.width, height: PlayerViewport.height)
            let initialFrame = machine.executedSteps == 0 &&
                !rendered.contains { $0.opacity > 0 && $0.bounds.intersects(canvas) } &&
                !messages.contains { $0.isVisible && $0.canvasBounds != nil }
            let fade = machine.savedCaptureFade
            if initialFrame || fade != nil {
                let layer = PlayerLayer(id: PlayerLayer.savedCaptureID, image: image, hoverImage: nil, x: 0, y: 0,
                    priority: fade?.priority ?? Int32.min, opacity: fade?.opacity ?? 255,
                    scaleXPercent: 100, scaleYPercent: 100, alignmentXPercent: 0, alignmentYPercent: 0,
                    usesVolumeButtonOffsets: false, isWindowControl: false)
                let insertion = rendered.firstIndex { $0.priority > layer.priority } ?? rendered.endIndex
                rendered.insert(layer, at: insertion)
            }
        }
        let titleButtons = machine.titleButtons
        let titleButtonLabels = titleButtons.keys.reduce(into: [UInt64: String]()) { labels, handle in
            switch machine.titleButtonTarget(handle) {
            case "@@!start": labels[handle] = "开始游戏"
            case "@@!load": labels[handle] = "读取存档"
            case "@@!extra": labels[handle] = "相册"
            case "@@!config": labels[handle] = "设置"
            case "@@!quit": labels[handle] = "退出"
            case "@@!albummode": labels[handle] = "CG 鉴赏"
            case "@@!memorymode": labels[handle] = "回想"
            case "@@!soundmode": labels[handle] = "音乐鉴赏"
            case "@@!back": labels[handle] = "返回"
            default: break
            }
        }
        if ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_TITLE_BUTTONS"] == "1" {
            for handle in titleButtons.keys.sorted() where tracedTitleButtonDiagnosticHandles.insert(handle).inserted {
                guard let layer = machine.staticImageLayers.first(where: { $0.id == handle }) else { continue }
                let bound = layer.boundTextureLocations.keys.sorted().compactMap { slot -> String? in
                    guard let location = layer.boundTextureLocations[slot] else { return nil }
                    return "\(slot)=\(location.sourceFile)#\(location.sourceSHA256)"
                }.joined(separator: ",")
                let preview = layer.boundRasterPreview.map { "\($0.sourceFile)#\($0.sourceSHA256)" } ?? "none"
                let textHash = machine.researchButtonTextLayer(handle).map {
                    Data($0.layer.text.utf8).sha256Hex
                } ?? "none"
                let target = machine.titleButtonTarget(handle) ?? "none"
                let motionTime = layer.motionElapsedTicks.map(String.init) ?? "none"
                let fractionalScale = layer.fractionalScalePercent.map { "\($0.x),\($0.y)" } ?? "none"
                let alignment = layer.hasExplicitAlignment
                    ? "\(layer.alignmentXPercent),\(layer.alignmentYPercent)" : "implicit"
                FileHandle.standardError.write(Data(
                    "player_title_button handle=\(handle) target=\(target) label=\(titleButtonLabels[handle] ?? "none") resource=\(layer.resource.sourceFile)#\(layer.resource.sourceSHA256) member=\(layer.selectedMember.map(String.init) ?? "none") time=\(motionTime) preview=\(preview) bound=[\(bound)] text_sha256=\(textHash) unapplied=\(layer.unappliedTransform) fractional=\(fractionalScale) alignment=\(alignment)\n".utf8))
            }
        }
        var buttonSounds: [UInt64: [Int32: PlayerMenuSound]] = [:]
        let hoverableLayers = rendered.filter { $0.hoverImage != nil }.map(\.id)
        let stopCallbackButtons = machine.stopCallbackButtons
        var selectedPages = Set(loadMenuButtons.filter(machine.isLoadPageChecked))
        if thirdTitle {
            for (handle, button) in stopCallbackButtons where button.array == "pagebutton" {
                if machine.isLoadPageChecked(handle) { selectedPages.insert(handle) }
            }
        }
        let handles = Set(choiceButtons.keys).union(titleButtons.keys).union(stopCallbackButtons.keys)
            .union(systemTaskMenuButtons).union(machine.loadConfirmationButtons.keys).union(hoverableLayers)
        var buses = PlayerAudioBuses()
        #if TITLE03_DESKTOP
        if thirdTitle {
            do {
                let mix = try machine.desktopAudioBuses(for: handles)
                buses = PlayerAudioBuses(levels: mix.levels, channels: mix.channels, buttons: mix.buttonLevels)
            } catch {
                unavailableLayers.append("音量设置无法读取 · \(error)")
                buses.levels = [0: 0, 1: 0, 2: 0, 3: 0, 4: 0]
            }
        }
        #endif
        for handle in handles {
            let sounds = [Int32(0), 1].reduce(into: [Int32: PlayerMenuSound]()) { sounds, slot in
                guard let source = machine.buttonSound(handle, slot: slot) else { return }
                sounds[slot] = PlayerMenuSound(source: source, level: buses.buttons[handle] ?? buses.system)
            }
            if !sounds.isEmpty { buttonSounds[handle] = sounds }
        }
        let choiceText = Dictionary(uniqueKeysWithValues: visibleChoiceButtons.values.compactMap { index in
            machine.storyChoiceText(index).map { (index, $0) }
        })
        let choiceTextSizes = visibleChoiceButtons.keys.reduce(into: [UInt64: CGSize]()) { sizes, handle in
            if let size = machine.storyChoiceTextSize(handle) {
                sizes[handle] = CGSize(width: CGFloat(size.width), height: CGFloat(size.height))
            }
        }
        return PlayerState(playbackIdentity: playbackIdentity, cutinSource: sceneMovie, cutin: cutin, status: machine.playbackStatus, buses: buses, buttonSounds: buttonSounds, choiceButtons: choiceButtons, visibleChoiceButtons: visibleChoiceButtons, choiceText: choiceText, choiceTextSizes: choiceTextSizes,
                           choiceTextStyles: visibleChoiceButtons.keys.reduce(into: [:]) { $0[$1] = machine.storyChoiceTextStyle($1) },
                           waitingForChoice: machine.isWaitingForStoryChoice,
                           windowViewButton: machine.windowViewButton,
                           windowLoadButton: machine.windowLoadButton,
                           windowSaveButton: machine.windowSaveButton,
                           dialogueWindowHidden: machine.isDialogueWindowHidden,
                           dialogueAutoActive: !isSystemLoadFrame && machine.isDialogueAutoActive,
                           dialogueFastForwardActive: !isSystemLoadFrame && machine.liveDialogueSkipIsActive,
                           isSystemLoadFrame: isSystemLoadFrame,
                           isSystemSaveTask: isSystemLoadFrame && isSystemSaveTask,
                           loadConfirmationButtons: (isSystemLoadFrame || machine.isWaitingForStartupBackupConfirmation)
                                ? machine.loadConfirmationButtons : [:],
                           isWaitingForLoadConfirmation: machine.isWaitingForStartupBackupConfirmation ||
                                (isSystemLoadFrame && machine.isWaitingForLoadConfirmation),
                           isWaitingForStartupBackupConfirmation: machine.isWaitingForStartupBackupConfirmation,
                           isWaitingForTitleQuitConfirmation: isSystemLoadFrame && isTitleQuitTask &&
                                machine.isWaitingForLoadConfirmation,
                           isWaitingForTitleResetConfirmation: isSystemLoadFrame &&
                                systemLoadTaskEntryLabel?.lowercased() == "@@!reset" && machine.isWaitingForLoadConfirmation,
                           titleQuitCompleted: titleQuitCompleted,
                           titleQuitCleanupIssue: titleQuitCleanupIssue,
                           displayConfigurationHostRequest: machine.displayConfigurationHostRequest,
                           isWaitingForSaveDeletionConfirmation: isSystemLoadFrame && machine.isWaitingForSaveDeletionConfirmation,
                           visibleSaveThumbnails: visibleSaveThumbnails, loadMenuButtons: loadMenuButtons, saveMenuButtons: machine.saveMenuButtons,
                           dialogueLogButtons: machine.dialogueLogButtons, isDialogueLogFrame: machine.isWaitingInDialogueLog,
                           dialogueLogScrollbar: scrollbar,
                           canOpenDialogueLog: !isSystemLoadFrame && machine.canDispatchDialogueLogShortcut(keyCode: Self.dialogueLogKey),
                           systemTaskSlotAccessibilityLabels: machine.systemTaskSlotAccessibilityLabels,
                           saveWriteWarning: saveWriteWarning,
                           loadCancelButton: loadMenuButtons.sorted().first(where: machine.isLoadMenuCancelButton),
                           loadPageIndices: loadMenuButtons.reduce(into: [:]) { $0[$1] = machine.loadPageIndex($1) },
                           loadPageButtonPoints: loadPageButtonPoints,
                           checkedLoadPageButtons: selectedPages,
                           titleButtons: titleButtons, stopCallbackButtons: stopCallbackButtons,
                           soundmodeBarControls: barControls,
                           titleButtonLabels: titleButtonLabels, titleStartButton: machine.titleStartButton,
                           waitingForClick: machine.phase == .waiting && machine.clickWaitRemaining == -1,
                           timedWaitRemaining: machine.phase == .waiting ? machine.clickWaitRemaining : nil,
                           fullTextAlphas: fullTextAlphas, centerTextMasks: centerTextMasks,
                           messageLayers: openingPresentation ? messages.filter { $0.canvasBounds != nil } : messages,
                           layers: rendered,
                           layerDiagnostics: layerDiagnostics,
                           pendingOpacityImages: machine.pendingOpacityImages,
                           unavailableLayers: unavailableLayers, unavailableLayerFailures: unavailableLayerFailures,
                           unimplementedAnimationCount: unimplementedAnimationCount,
                           maxMotionTicks: layers.compactMap(\.motionElapsedTicks).max() ?? 0, movie: movie, movieRequest: machine.moviePlaybackRequest,
                           systemTaskRequest: machine.systemTaskRequest,
                           primarySavePriority: machine.primarySaveRequest?.priority,
                           primarySaveNeedsThumbnail: machine.primarySaveRequest?.needsThumbnail ?? false,
                           primarySaveIsMemoryCheckpoint: machine.primarySaveRequest.map {
                               !$0.needsThumbnail && !$0.isMacExceptionBackup
                           } ?? false,
                           canDispatchQuickLoad: machine.canDispatchQuickLoad,
                           soundChannel: machine.soundPlaybackChannel,
                           soundSource: machine.soundPlaybackRequest,
                           soundPreservesPosition: machine.soundPlaybackPreservesPosition,
                           soundRepeatCount: machine.soundPlaybackRepeatCount, soundInitialVolume: machine.soundPlaybackInitialVolume, activeSoundChannels: machine.activeSoundChannels,
                           immediateSoundVolumes: machine.immediateSoundVolumes,
                           soundVolumeChanges: machine.takeSoundVolumeChanges(),
                           immediateSoundPans: machine.immediateSoundPans,
                           soundPanChanges: machine.takeSoundPanChanges(),
                           soundSeeks: machine.takeActiveSoundSeeks(),
                           soundSeekSeconds: machine.takeActiveSoundSeekSeconds(),
                           audioCacheHits: audioCacheHits, audioConversions: audioConversions)
    }

    private func thirdMusicBarLayers(_ bar: ScriptMachine.SoundmodeBarControl) throws -> [PlayerLayer] {
        guard let progress = bar.progress, bar.maximum > 0, (0...bar.maximum).contains(bar.value),
              SoundmodeBarPointerCandidate.supports(callback: bar.callbackName, trackSHA256: bar.track.sourceSHA256,
                                                   trackSize: bar.trackSize) else {
            throw ResourceError.rejected("third_music_bar_layout")
        }
        let layout = PlayerBarLayout(bar)
        func raster(_ source: ScriptLocation, _ slot: Int32, _ size: SIMD2<Int32>) throws -> CGImage {
            guard let texture = recipe.embeddedTexture(source, slot: slot), texture.hasZeroAnchorOffset,
                  texture.size == CGSize(width: Int(size.x), height: Int(size.y)) else {
                throw ResourceError.rejected("third_music_bar_texture")
            }
            return try staticRaster(texture.location, selectedMember: nil).image
        }
        let track = try raster(bar.track, 0, bar.trackSize)
        let hover = bar.locked ? nil : try raster(bar.track, 1, bar.trackSize)
        let base = PlayerLayer(id: bar.handle, image: track, hoverImage: hover,
            x: layout.track.x, y: layout.track.y, priority: bar.priority, opacity: 255,
            scaleXPercent: 100, scaleYPercent: 100, alignmentXPercent: 0, alignmentYPercent: 0,
            usesVolumeButtonOffsets: false, isWindowControl: false)
        let width = Int((Double(layout.size.x) * Double(bar.value) / Double(bar.maximum)).rounded())
        guard width > 0 else { return [base] }
        let full = try raster(progress, 0, layout.size)
        guard let fill = full.cropping(to: CGRect(x: 0, y: 0, width: width, height: full.height)) else {
            throw ResourceError.rejected("third_music_bar_crop")
        }
        return [base, PlayerLayer(id: UInt64.max / 2 + bar.handle, image: fill, hoverImage: nil,
            x: layout.control.x, y: layout.control.y, priority: bar.priority + 1, opacity: 255,
            scaleXPercent: 100, scaleYPercent: 100, alignmentXPercent: 0, alignmentYPercent: 0,
            usesVolumeButtonOffsets: false, isWindowControl: false)]
    }

    private func configurationBarLayers(_ bar: ScriptMachine.SoundmodeBarControl) throws -> [PlayerLayer] {
        func raster(_ container: ScriptLocation, member name: String) throws -> CGImage {
            guard let member = try recipe.member(container, name) else {
                throw ResourceError.rejected("configuration_bar_texture_missing")
            }
            let location = ScriptLocation(sourceFile: container.sourceFile,
                sourceSHA256: container.sourceSHA256, byteOffset: member.offset,
                byteLength: member.length, rangeSHA256: member.sha256, lineNumber: 1)
            return try staticRaster(location, selectedMember: nil).image
        }
        guard let knob = bar.knob else { return [] }
        let name = bar.trackSize.x == 480 ? "音量_メーター_off.png" : "不透明度・フォント_メーター_off.png"
        let track = try raster(bar.track, member: name)
        let thumb = try raster(knob, member: "メーターつまみ_off.png")
        let layout = PlayerBarLayout(bar)
        func layer(_ id: UInt64, _ image: CGImage, at point: SIMD2<Int32>, priority: Int32) -> PlayerLayer {
            PlayerLayer(id: id, image: image, hoverImage: nil, x: point.x, y: point.y,
                        priority: priority, opacity: 255, scaleXPercent: 100, scaleYPercent: 100,
                        alignmentXPercent: 0, alignmentYPercent: 0, usesVolumeButtonOffsets: false,
                        isWindowControl: false)
        }
        return [layer(bar.handle, track, at: layout.track, priority: bar.priority),
                layer(UInt64.max / 2 + bar.handle, thumb, at: layout.knob(at: bar.value), priority: bar.priority + 1)]
    }

    private func thirdHistoryLayer(_ layer: ScriptMachine.StaticImageLayer) throws -> PlayerLayer? {
        let src = layer.resource
        let line = src.sourceSHA256 == "79d889d4e26d5ee56e53a50bcc5d3b2a9b491b894f29e1f3299273a8554a4300"
        let back = src.sourceSHA256 == "ebc7b94267bd56f2fff8d5a214aa2fd024b8066c6bd02f29cfffc9fb401bd851"
        let voice = src.sourceSHA256 == "726b40d677b3ba79ddff4a517fd56bd4ede4f738fdfe2e81615284724e88d19a"
        let shade = src.sourceSHA256 == "1c77971ab0c6952b111e0109919b93d4461fe8d9e623edf646845c3c82bc0606"
        guard line || back || voice || shade else { return nil }
        guard !layer.playerNeedsTransform, let member = layer.selectedMember,
              let keys = recipe.motionKeys(src, selectedMember: member, time: layer.motionElapsedTicks ?? 0),
              let key = keys.first(where: { $0.type == (shade ? 1 : 4) }),
              let opacity = recipe.composedOpacity(texture: key, states: []) else {
            throw ResourceError.rejected("third_history_geometry")
        }
        let alpha = UInt8((Int(opacity) * Int(layer.opacity) + 127) / 255)
        if shade, let black = Self.blackPixel {
            return PlayerLayer(id: layer.id, image: black, hoverImage: nil, x: layer.x, y: layer.y,
                priority: layer.priority, opacity: alpha, scaleXPercent: 128000, scaleYPercent: 72000,
                alignmentXPercent: 0, alignmentYPercent: 0, usesVolumeButtonOffsets: false, isWindowControl: false)
        }
        func image(_ slot: Int32) throws -> CGImage {
            guard let location = layer.boundTextureLocations[slot] ?? recipe.embeddedTexture(src, slot: slot)?.location else {
                throw ResourceError.rejected("third_history_texture")
            }
            return try staticRaster(location, selectedMember: nil).image
        }
        let face = try image(key.texture_numbers?.first ?? 0)
        let hover = back || voice ? try image(1) : nil
        return PlayerLayer(id: layer.id, image: face, hoverImage: hover, x: layer.x, y: layer.y,
            priority: layer.priority, opacity: alpha, scaleXPercent: 100, scaleYPercent: 100,
            alignmentXPercent: 50, alignmentYPercent: 50, usesVolumeButtonOffsets: false, isWindowControl: false,
            thirdVoiceRow: voice)
    }

    private func dialogueLogScrollbarLayers(_ bar: PlayerHistoryBar) throws -> [PlayerLayer] {
        func raster(_ container: ScriptLocation, slot: Int32) throws -> CGImage {
            guard let texture = recipe.embeddedTexture(container, slot: slot), texture.hasZeroAnchorOffset else {
                throw ResourceError.rejected("dialogue_log_scrollbar_texture_unavailable")
            }
            return try staticRaster(texture.location, selectedMember: nil).image
        }
        func layer(_ id: UInt64, _ image: CGImage, x: Int32, y: Int32, priority: Int32, alpha: UInt8 = 255) -> PlayerLayer {
            PlayerLayer(id: id, image: image, hoverImage: nil, x: x, y: y, priority: priority, opacity: alpha,
                        scaleXPercent: 100, scaleYPercent: 100, alignmentXPercent: 0, alignmentYPercent: 0,
                        usesVolumeButtonOffsets: false, isWindowControl: false)
        }
        typealias Bar = ScriptMachine.DialogueLogScrollbar
        let knobX = bar.x + (Bar.trackWidth - Bar.knobWidth) / 2
        // The time-zero keys of the pinned resources supply these texture offsets and alpha.
        return try [
            layer(UInt64.max - 5, raster(bar.track, slot: 1), x: bar.x, y: bar.y - 10, priority: bar.priority - 1, alpha: 191),
            layer(UInt64.max - 4, raster(bar.track, slot: 0), x: bar.x - 8, y: bar.y - 16, priority: bar.priority),
            layer(PlayerLayer.logScrollbarThumbID, raster(bar.knob, slot: 0), x: knobX - 4,
                  y: bar.y + bar.knobOffset - 9, priority: bar.priority + 10)
        ]
    }

    private static let portraitMotionDigest = "5b0f2bc31cc6b14311642df53590c1efd3edec3b6a032e13b90424ce70e99b03"

    private static let portraitStationaryTicks: [Int32: Int32] = [0: 0, 1: 300, 2: 700, 3: 1100, 7: 500, 11: 1500, 13: 300, 14: 700]

    private func portraitExitIsFinished(_ layer: ScriptMachine.StaticImageLayer) -> Bool {
        guard layer.resource.sourceSHA256 == Self.portraitMotionDigest,
              layer.selectedMember == 26, let ticks = layer.motionElapsedTicks,
              let keys = recipe.motionKeys(layer.resource, selectedMember: 26, time: ticks) else { return false }
        return keys.count == 2 && keys.allSatisfy { $0.type == 0 }
    }

    private func auditedPortraitSample(_ layer: ScriptMachine.StaticImageLayer) -> (offset: CGPoint, sampling: Int32)? {
        guard layer.resource.sourceSHA256 == Self.portraitMotionDigest,
              let action = layer.selectedMember,
              !layer.playerNeedsTransform,
              !layer.hasExplicitAlignment || (layer.alignmentXPercent == 50 && layer.alignmentYPercent == 100),
              let time = layer.motionElapsedTicks else { return nil }
        let sampleTime: Int32
        if action == 17 || action == 26 {
            // Action 17 has a literal loop on each track. Its two drawable
            // keys share the same transform, opacity and texture binding.
            sampleTime = time
        } else if action == 4 || action == 16 {
            // The second track loops back to its first key at tick 500.
            sampleTime = time % 500
        } else if thirdTitle && action == 6 {
            sampleTime = min(time, 300)
        } else if thirdTitle && action == 9 {
            sampleTime = min(time, 1000)
        } else if let stationaryTick = Self.portraitStationaryTicks[action] {
            sampleTime = min(time, stationaryTick)
        } else {
            return nil
        }
        guard let keys = recipe.motionKeys(layer.resource, selectedMember: action, time: sampleTime),
              keys.count == 2, keys[0].type == 0 else { return nil }
        let key = keys[1]
        guard key.type == 4, key.texture_numbers?.first == 0, key.source_areas?.first == [0, 0, 0, 0],
              key.literalAnchorRatio.map({ $0.x == 0.5 && $0.y == 1 }) == true,
              recipe.composedOpacity(texture: key, states: []) == 255,
              let modes = recipe.composedRasterModes(texture: key, states: []), modes.blend == 1,
              modes.sampling == 0 || modes.sampling == 2,
              let position = recipe.axisAlignedState([key]), position.scaleX == 1, position.scaleY == 1 else { return nil }
        let offset = CGPoint(x: position.x * Double(layer.scaleXPercent) / 100,
                             y: position.y * Double(layer.scaleYPercent) / 100)
        return (offset, Int32(modes.sampling))
    }

    private func boundMotionSample(_ layer: ScriptMachine.StaticImageLayer) -> (offset: CGPoint, sampling: Int32?)? {
        if layer.boundRasterPreview != nil, let sample = auditedPortraitSample(layer) {
            return (sample.offset, sample.sampling)
        }
        guard layer.boundRasterPreview != nil, layer.resource.sourceSHA256 ==
            Self.portraitMotionDigest,
              let member = layer.selectedMember, (1...4).contains(member),
              let time = layer.motionElapsedTicks else { return nil }
        // In the default control state the repeating texture layer jumps from 500 to 0.
        let sampleTime = member == 4 ? time % 500 : time
        guard let keys = recipe.motionKeys(layer.resource, selectedMember: member, time: sampleTime),
              let key = keys.first(where: { $0.type == 4 && $0.texture_numbers?.first == 0 }),
              let position = recipe.axisAlignedState([key]) else { return nil }
        return (CGPoint(x: position.x * Double(layer.scaleXPercent) / 100,
                        y: position.y * Double(layer.scaleYPercent) / 100), nil)
    }

    private func embeddedPortraitRaster(_ layer: ScriptMachine.StaticImageLayer)
        -> (source: ScriptLocation, motion: (offset: CGPoint, sampling: Int32?))? {
        guard layer.resource.rangeSHA256 == Self.portraitMotionDigest, layer.selectedMember == 0,
              layer.hasExplicitAlignment, layer.boundRasterPreview == nil, layer.boundTextureLocations.isEmpty,
              layer.filterOverrides.isEmpty || (thirdTitle && layer.filterOverrides.count == 1 && layer.filterOverrides[0] != nil),
              let time = layer.motionElapsedTicks,
              let keys = recipe.motionKeys(layer.resource, selectedMember: 0, time: time),
              keys.count == 2, keys[0].type == 0, keys[1].type == 4, keys[1].offset == 2133,
              let motion = auditedPortraitSample(layer),
              let texture = recipe.embeddedTexture(layer.resource, slot: 0), texture.hasZeroAnchorOffset else {
            return nil
        }
        return (texture.location, (motion.offset, motion.sampling))
    }

    private var windowControlState: (y: CGFloat, alpha: UInt8)? {
        machine.dialogueWindowMotion.map {
            ScriptImageRecipe.sampleDialogueWindow(closing: $0.closing, ticks: $0.ticks)
        }
    }

    private var hasActiveBoundMotion: Bool {
        #if TITLE03_DESKTOP
        if thirdTransition != nil, (try? machine.desktopTransition()) != nil { return true }
        #endif
        if let motion = machine.dialogueWindowMotion, motion.advancing,
           motion.closing || motion.ticks < 250 { return true }
        let layers = machine.staticImageLayers
        let otherEndpoints: [Int32: Int32] = [4: .max, 16: .max, 26: 400]
        return layers.contains { layer in
            if layer.motionIsAdvancing, isTitleSceneMotion(layer) { return true }
            if thirdTitle, layer.motionIsAdvancing, let source = activeSceneVideos[layer.id],
               let video = textureMovies[source], sceneVideoFailures[source] == nil,
               !ThirdSceneStream.boundPlayers.contains(layer.resource.sourceSHA256) ||
                video.index(for: layer) < video.frames - 1 { return true }
            if thirdTitle && (ThirdComposites.active(layer) || ThirdPortrait.active(layer)) { return true }
            if thirdTitle && layer.motionIsAdvancing && ThirdDesktop.effects.contains(layer.resource.sourceSHA256),
               layer.resource.sourceSHA256 == ThirdDesktop.speedLines || (layer.motionElapsedTicks ?? 0) < 3000 { return true }
            if isDialogueFrame(layer) {
                // Enable repeats the same two draw keys. Disable reaches a
                // non-drawing key at 250 ticks and stays there.
                return layer.motionIsAdvancing && layer.selectedMember == 1 &&
                    (layer.motionElapsedTicks ?? .max) < 250
            }
            // The audited enable action loops one opaque draw key. Only the
            // disable action needs idle samples to reach its non-drawing key.
            if layer.motionIsAdvancing, layer.selectedMember == 1,
               sampleFullText(layer)?.drawing == true { return true }
            if layer.resource.sourceSHA256 == Self.centerTextDigest, layer.motionIsAdvancing,
               let action = layer.selectedMember, (0...4).contains(action),
               let ticks = layer.motionElapsedTicks, ticks < 8000 - action * 1000 { return true }
            if layer.motionIsAdvancing, sampleWhiteFlash(layer) != nil || activeSceneVideos[layer.id] == layer.resource && sceneVideos[layer.resource] != nil && sceneVideoFailures[layer.resource] == nil { return true }
            if layer.motionIsAdvancing, let flash = sampleBoundImageFlash(layer), flash.alpha > 0 { return true }
            if layer.motionIsAdvancing, let time = textEffectTime(layer), time < 1000 { return true }
            if layer.motionIsAdvancing, layer.selectedMember == 0,
               layer.resource.sourceSHA256 == ScriptImageRecipe.noiseMovieDigest { return true }
            if layer.motionIsAdvancing, layer.selectedMember == 0,
               layer.resource.sourceSHA256 == Self.portraitTransitionDigest,
               let time = layer.motionElapsedTicks, time < 4000 { return true }
            if layer.motionIsAdvancing, layer.selectedMember == 0, layer.resource.sourceSHA256 == Self.portraitTransitionDigest,
               let ticks = layer.motionElapsedTicks, ticks < 4000 { return true }
            guard layer.motionIsAdvancing, let member = layer.selectedMember,
                  let endpoint = Self.portraitStationaryTicks[member] ?? otherEndpoints[member],
                  let time = layer.motionElapsedTicks, time < endpoint else { return false }
            return boundMotionSample(layer) != nil
        }
    }

    private var titleSceneSample: (id: UInt64, tick: Int32, frame: PlayerLayer?)?
    private var titleExitLayers: [PlayerLayer] = []
    private var openingPresentationPending = false
    private static let startupStoryModule = "Scenario\\Root.s"
    private var storyModulePreparationStarted = false
    private var preparedStoryModule: ScriptProgram?

    private func acceptPreparedStoryModule(_ program: ScriptProgram?) {
        preparedStoryModule = program
    }
    private var titleScenePayload: (source: ScriptLocation, data: Data)?
    private let titleTexturePixels = ScriptImageRecipe.TexturePixelsCache()
    private static let titleFrameInterval: Int32 = 16

    private var isTitleEntranceWait: Bool {
        guard let location = machine.playbackStatus.currentLocation else { return false }
        return location.sourceFile == "data8.pack/script/title/main.s" &&
            location.sourceSHA256 == "affc85eb52bd090afa48af71c74910eb4bf11f13ac8123de3957a5dc2c3e141c" &&
            location.lineNumber == 26
    }

    private var isTitleExitWait: Bool {
        guard let location = machine.playbackStatus.currentLocation else { return false }
        return location.sourceFile == "data8.pack/script/title/main.s" &&
            location.sourceSHA256 == "affc85eb52bd090afa48af71c74910eb4bf11f13ac8123de3957a5dc2c3e141c" &&
            location.lineNumber == 76
    }

    private func prepareTitleExit() {
        guard !accelerated, !machine.titleButtons.isEmpty else { return }
        // The start handler clears the title objects before its 1000 ms fade.
        // Keep the outgoing surfaces available until that fade has finished.
        titleExitLayers = snapshot().layers
        openingPresentationPending = true
    }

    private func acknowledgeVisibleDialogue() {
        guard let key = machine.acknowledgeVisibleDialogueForReadHistory(), let saveDirectory else { return }
        do {
            machine.mergeObservedDialogueReadHistory(try ObservedDialogueReadHistory.record(key, in: saveDirectory))
        } catch {
            FileHandle.standardError.write(Data("player_dialogue_history_write_issue=\(error)\n".utf8))
        }
    }

    private var isDialoguePresentationWait: Bool {
        guard let location = machine.playbackStatus.currentLocation else { return false }
        return location.sourceFile == "data8.pack/avg/imoscripter_custom.s" &&
            location.sourceSHA256 == "39791f66bf8989dce3216271a249a588fb2037215d6d1df626625097353c985a" &&
            location.lineNumber == 375
    }
    private var completedMakerLogoDuration: Int32?

    private func thirdEffectLayer(_ layer: ScriptMachine.StaticImageLayer) throws -> PlayerLayer? {
        if ThirdPortrait.supports(layer), let thirdPortrait {
            var position: SIMD2<Float>?
            var scale: SIMD2<Float>?
            #if TITLE03_DESKTOP
            if let pose = machine.desktopPlacement(layer.id), pose.roll == 0 {
                position = pose.position
                scale = pose.scale
                if ThirdDesktop.check == "journey", pose.elapsed > 0 {
                    let sample = "third_placement=\(pose.mode) at=\(pose.elapsed) duration=\(pose.duration) x=\(pose.position.x) y=\(pose.position.y) sx=\(pose.scale.x) sy=\(pose.scale.y)\n"
                    FileHandle.standardError.write(Data(sample.utf8))
                }
            }
            #endif
            let draws = try thirdPortrait.draws(layer, recipe: recipe, position: position, scale: scale) { location, descriptor in
                try self.staticRaster(location, selectedMember: nil, blur: descriptor).image
            }
            guard let first = draws.first else { return nil }
            return PlayerLayer(id: layer.id, image: first.image, hoverImage: nil, x: layer.x, y: layer.y,
                priority: layer.priority, opacity: layer.opacity, scaleXPercent: 100, scaleYPercent: 100,
                alignmentXPercent: 50, alignmentYPercent: 100, textureFilter: layer.textureFilter,
                usesVolumeButtonOffsets: false, isWindowControl: false, thirdDraws: draws)
        }
        if ThirdComposites.supports(layer), let white = Self.whitePixel {
            let draws = try thirdComposites.resolve(layer, recipe: recipe, white: white, raster: {
                try self.staticRaster($0, selectedMember: nil).image
            }, bytes: { try self.rasterPayload($0) })
            guard let first = draws.first else { return nil }
            if ThirdDesktop.check == "journey" {
                let trace = "third_composite=\(layer.resource.rangeSHA256) action=\(layer.selectedMember ?? -1) tick=\(layer.motionElapsedTicks ?? -1) draws=\(draws.count) handle=\(layer.id)\n"
                FileHandle.standardError.write(Data(trace.utf8))
            }
            return PlayerLayer(id: layer.id, image: first.image, hoverImage: nil, x: layer.x, y: layer.y,
                priority: layer.priority, opacity: layer.opacity, scaleXPercent: 100, scaleYPercent: 100,
                alignmentXPercent: 0, alignmentYPercent: 0, textureFilter: nil,
                usesVolumeButtonOffsets: false, isWindowControl: false, thirdDraws: draws)
        }
        guard !layer.playerNeedsTransform, layer.fractionalScalePercent == nil,
              let member = layer.selectedMember, let time = layer.motionElapsedTicks, time >= 0,
              let keys = recipe.motionKeys(layer.resource, selectedMember: member, time: time) else {
            throw ResourceError.rejected("third_effect_clock_or_transform")
        }
        let active = keys.filter { $0.type != 0 }
        guard !active.isEmpty else { return nil }
        guard active.count == 1, let key = active.first,
              let alpha = recipe.composedOpacity(texture: key, states: []) else {
            throw ResourceError.rejected("third_effect_draws")
        }
        let id = layer.resource.sourceSHA256
        let image: CGImage
        let align: Int32
        let sx: Int32, sy: Int32
        var offset = CGPoint.zero
        var angle = 0.0
        if id == ThirdDesktop.whiteTransition, key.type == 1, let white = Self.whitePixel {
            // The primary action addresses the two canvas extent variables.
            image = white
            sx = member == 0 ? 128000 : 80000
            sy = member == 0 ? 72000 : 60000
            align = 50
        } else if id == ThirdDesktop.speedLines, key.type == 4,
                  let slot = key.texture_numbers?.first, let ref = recipe.embeddedTexture(layer.resource, slot: slot),
                  let fields = key.transform_fields, let x = fields["0x90"], let y = fields["0x94"],
                  let rotation = fields["0xa4"], [0, 90, 180, 270].contains(rotation) {
            // Eight literal 50 ms keys alternate two full-frame textures.
            image = try staticRaster(ref.location, selectedMember: nil).image
            align = 50
            sx = x
            sy = y
            angle = Double(rotation)
        } else if id == ThirdDesktop.expression, key.type == 4, let slot = key.texture_numbers?.first,
                  ThirdDesktop.expressionSlots.indices.contains(Int(slot)),
                  let point = recipe.axisAlignedState([key]),
                  let ref = try recipe.memberLocation(layer.resource, named: ThirdDesktop.expressionSlots[Int(slot)]) {
            // A zero-size canvas anchors this icon at the script's position.
            image = try staticRaster(layer.boundTextureLocations[slot] ?? ref, selectedMember: nil).image
            align = 0
            sx = Int32(clamping: Int((point.scaleX * 100).rounded()))
            sy = Int32(clamping: Int((point.scaleY * 100).rounded()))
            offset = CGPoint(x: point.x, y: point.y)
        } else {
            throw ResourceError.rejected("third_effect_source")
        }
        let scaleX = Int32(clamping: Int64(sx) * Int64(layer.scaleXPercent) / 100)
        let scaleY = Int32(clamping: Int64(sy) * Int64(layer.scaleYPercent) / 100)
        return PlayerLayer(id: layer.id, image: image, hoverImage: nil, x: layer.x, y: layer.y,
            priority: layer.priority, opacity: UInt8(clamping: Int(alpha) * Int(layer.opacity) / 255),
            scaleXPercent: scaleX, scaleYPercent: scaleY, motionOffset: offset,
            alignmentXPercent: align, alignmentYPercent: align, textureFilter: layer.textureFilter,
            usesVolumeButtonOffsets: false, isWindowControl: false, thirdAngle: angle)
    }

    private func thirdInterfaceLayer(_ layer: ScriptMachine.StaticImageLayer) throws -> PlayerLayer? {
        let ref = layer.resource
        let setting = ref.sourceSHA256 == ThirdDesktop.configButton
        let titleControl = ref.sourceSHA256 == ThirdDesktop.titleButton || ref.sourceSHA256 == ThirdDesktop.extraButton
        let button = setting || titleControl
        let locked = button && layer.researchButtonLocked == true
        if setting && (layer.playerNeedsTransform || layer.researchButtonChecked == nil ||
                       layer.researchButtonLocked == nil) {
            throw ResourceError.rejected("third_configuration_state_unavailable")
        }
        // The settings container binds the label for each control to slots
        // 0 and 1. Actions 5 and 10 supply the checked and locked artwork.
        let member: Int32
        if setting && locked { member = 10 }
        else if setting && layer.researchButtonChecked == true { member = 5 }
        else { member = layer.selectedMember ?? 0 }
        let duration: Int32 = setting || ref.sourceSHA256 == ThirdDesktop.dialogFrame ? 250 : 500
        let time = ref.sourceSHA256 == ThirdDesktop.cover ? layer.motionElapsedTicks ?? 0 : min(duration, layer.motionElapsedTicks ?? duration)
        guard let keys = recipe.motionKeys(ref, selectedMember: member, time: time),
              let scoped = recipe.scopedTextureKeys(keys.filter { $0.type != 6 }) else {
            throw ResourceError.rejected("third_interface_timeline")
        }
        guard !scoped.isEmpty else { return nil }
        guard scoped.count == 1, let draw = scoped.first, let slot = draw.texture.texture_numbers?.first,
              draw.texture.source_areas?.first == [0, 0, 0, 0],
              let pose = recipe.axisAlignedState(draw.states + [draw.texture]),
              let alpha = recipe.composedOpacity(texture: draw.texture, states: draw.states),
              let modes = recipe.composedRasterModes(texture: draw.texture, states: draw.states),
              modes.blend == 1, let anchor = draw.texture.literalAnchorRatio else {
            throw ResourceError.rejected("third_interface_transform")
        }
        let bound = layer.boundTextureLocations[slot] ?? layer.boundRasterPreview
        guard let source = bound ?? recipe.embeddedTexture(ref, slot: slot)?.location, !button || bound != nil else {
            throw ResourceError.rejected("third_interface_slot")
        }
        let image = try staticRaster(source, selectedMember: nil).image
        var hover: CGImage?
        if button, !locked, let lit = layer.boundTextureLocations[1] {
            hover = try staticRaster(lit, selectedMember: nil).image
        }
        let sx = Double(layer.fractionalScalePercent?.x ?? Float(layer.scaleXPercent))
        let sy = Double(layer.fractionalScalePercent?.y ?? Float(layer.scaleYPercent))
        let opacity = Int(layer.opacity) * Int(alpha) / 255
        return PlayerLayer(id: layer.id, image: image, hoverImage: hover, x: layer.x, y: layer.y,
            priority: layer.priority, opacity: UInt8(clamping: locked && !setting ? opacity / 2 : opacity),
            scaleXPercent: Int32(clamping: Int((sx * pose.scaleX).rounded())),
            scaleYPercent: Int32(clamping: Int((sy * pose.scaleY).rounded())),
            motionOffset: CGPoint(x: pose.x * sx / 100, y: pose.y * sy / 100),
            alignmentXPercent: Int32((anchor.x * 100).rounded()), alignmentYPercent: Int32((anchor.y * 100).rounded()),
            textureFilter: Int32(modes.sampling), usesVolumeButtonOffsets: false, isWindowControl: false,
            isLockedTitleLabel: false,
            titleHoverMark: titleControl ? titleHoverMark(ref) : nil,
            titleMarkX: ref.sourceSHA256 == ThirdDesktop.extraButton ? -95 : -85)
    }

    private func isTitleSceneMotion(_ layer: ScriptMachine.StaticImageLayer) -> Bool {
        let recognized = thirdTitle ? ThirdDesktop.titleBackgrounds.contains(layer.resource.sourceSHA256)
            : layer.resource.sourceSHA256 == "e3ef4e84d81ebcb0b3d2c3e9773146d034111937c9f3a66d4a8fbe1533eaf4bc"
        return recognized &&
            layer.selectedMember == 0 && layer.x == 0 && layer.y == 0 &&
            layer.opacity == 255 && layer.scaleXPercent == 100 && layer.scaleYPercent == 100 &&
            recipe.hasDirectNestedMotion(layer.resource)
    }

    private func titleSceneFrame(_ layer: ScriptMachine.StaticImageLayer) throws -> PlayerLayer? {
        guard let elapsed = layer.motionElapsedTicks else { return nil }
        let tick = elapsed / Self.titleFrameInterval
        if let sample = titleSceneSample, sample.id == layer.id, sample.tick == tick { return sample.frame }
        titleSceneSample = (layer.id, tick, nil)
        let trace = ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_TITLE_SCENE"] == "1"
        let payload: Data
        if let cached = titleScenePayload, cached.source == layer.resource {
            payload = cached.data
        } else {
            payload = try rasterPayload(layer.resource)
            titleScenePayload = (layer.resource, payload)
        }
        let renderStart = trace ? ProcessInfo.processInfo.systemUptime : 0
        let display = layer.resource.sourceSHA256 == ThirdDesktop.mainTitle
            ? titleDisplayRecipe ?? recipe : recipe
        let isThirdIntro = thirdTitle && layer.resource.sourceSHA256 == ThirdDesktop.mainTitle && elapsed < 20_000
        let base: CGImage?
        if isThirdIntro && elapsed < 14_500 {
            base = nil
        } else {
            base = try display.particleOverlay(layer, data: payload,
                screen: true, particleTable: machine.particleRandomTable,
                textureCache: titleTexturePixels) { preview in
                if trace {
                    let summary = preview.children.map {
                        "\($0.slot):\($0.compositedDrawKeyOffsets):\($0.unresolvedReasons)"
                    }.joined(separator: " ")
                    FileHandle.standardError.write(Data(
                        "player_title_scene tick=\(elapsed) complete=\(preview.isComplete) coverage=\(preview.hasCoverage) \(summary)\n".utf8))
                }
                if !preview.isComplete {
                    let allowed = ["229:nested_draw_type_unsupported","2014:nested_draw_type_unsupported",
                                   "5585:nested_texture_draw_state_unsupported"]
                    let reasons = preview.children.flatMap { $0.unresolvedReasons }
                    // The parent color key is drawn by introFrame over
                    // the tower and both particle emitters. It has no child
                    // omissions during the first two seconds of the wipe.
                    let white = (14_500..<17_250).contains(elapsed) &&
                        display.samplePartialMotion(layer.resource, selectedMember: 0, time: elapsed)?
                        .filter({ $0.type == 1 }).map({ $0.offset }) == [10960]
                    let draws = preview.children.flatMap { $0.compositedDrawKeyOffsets }
                    guard isThirdIntro && preview.hasCoverage &&
                          [16319, 27477, 28828].allSatisfy(draws.contains) &&
                          (white || !reasons.isEmpty) && reasons.allSatisfy(allowed.contains) else {
                        throw ResourceError.rejected("title_scene_motion_incomplete")
                    }
                }
            }
        }
        let image: CGImage?
        if isThirdIntro {
            image = try ThirdDesktop.introFrame(elapsed, underlying: base) { name in
                guard let item = try recipe.memberLocation(layer.resource,named:name) else {
                    throw ResourceError.rejected("third_title_resource_not_found")
                }
                return try staticRaster(item,selectedMember:nil).image
            }
        } else { image = base }
        guard let image else { return nil }
        if trace {
            let milliseconds = (ProcessInfo.processInfo.systemUptime - renderStart) * 1000
            FileHandle.standardError.write(Data("player_title_scene_render tick=\(elapsed) ms=\(milliseconds)\n".utf8))
        }
        let frame = PlayerLayer(id: layer.id, image: image, hoverImage: nil, x: 0, y: 0,
            priority: layer.priority, opacity: 255, scaleXPercent: 100, scaleYPercent: 100,
            alignmentXPercent: 0, alignmentYPercent: 0, usesVolumeButtonOffsets: false, isWindowControl: false,
            titleSceneTick: elapsed)
        titleSceneSample = (layer.id, tick, frame)
        return frame
    }

    private func textEffectTime(_ layer: ScriptMachine.StaticImageLayer) -> Int32? {
        guard layer.selectedMember == 0, layer.resource.sourceSHA256 ==
            "cd20f60e0984abd828a5f8c8567335a385339372dd99c2731def35ac4b4e972b" else { return nil }
        return layer.motionElapsedTicks
    }

    private static let fullTextDigest = "4b8c83118bbeee2e040b2c7ffab4d4704d134a373faa28e936b930207020a5c8"
    fileprivate static let centerTextDigest = "97bb05fa8aaaff094f9ef12978d6fca0c7af6bd3081a01bbedd7ae5c02902a68"
    private static let messageSurfaceOnlyLayerDigests: Set<String> = [
        "6bc736bafc4cd9201c690042ce31aab147a59d052a920212d6f043a4c673efc9", // soundmode/ViewText.b
        "9ef439c55412a293de3c3651dec55077eafa6eebc6b268c6701d898aaa707800"  // albummode/ViewText.b
    ]

    private func sampledFullTextAlphas(_ layers: [ScriptMachine.StaticImageLayer]) -> [UInt64: UInt8] {
        Dictionary(uniqueKeysWithValues: layers.compactMap { layer in
            (sampleFullText(layer)?.alpha ?? sampleCenterTextAlpha(layer)).map { (layer.id, $0) }
        })
    }

    private func sampleCenterTextAlpha(_ layer: ScriptMachine.StaticImageLayer) -> UInt8? {
        guard layer.resource.sourceSHA256 == Self.centerTextDigest,
              let action = layer.selectedMember, (0...5).contains(action),
              let ticks = layer.motionElapsedTicks,
              let keys = recipe.motionKeys(layer.resource, selectedMember: action, time: ticks),
              !keys.isEmpty else { return nil }
        if keys.allSatisfy({ $0.type == 0 }) { return 0 }
        guard keys.count == 2, keys[0].type == 0, let key = keys.last,
              key.type == 4, key.texture_numbers?.first == 0,
              key.source_areas == [[0, 0, 0, 0], [0, 0, 0, 0]],
              let modes = recipe.composedRasterModes(texture: key, states: []),
              modes.blend == 1, modes.sampling == 2,
              let anchor = key.literalAnchorRatio, anchor.x == 0.5, anchor.y == 0.5,
              let transform = recipe.axisAlignedState([key]), transform.x == 0, transform.y == 0,
              transform.scaleX == 1, transform.scaleY == 1,
              let opacity = recipe.composedOpacity(texture: key, states: []) else { return nil }
        return UInt8(Int(opacity) * Int(layer.opacity) / 255)
    }

    private func sampledCenterTextMasks(_ layers: [ScriptMachine.StaticImageLayer],
                                        messages: [ScriptMachine.MessageTextLayer]) -> [UInt64: CGImage] {
        var masks: [UInt64: CGImage] = [:]
        for layer in layers where layer.resource.sourceSHA256 == Self.centerTextDigest {
            guard let action = layer.selectedMember, (0...4).contains(action),
                  let time = layer.motionElapsedTicks, !layer.playerNeedsTransform,
                  layer.opacity == 255, layer.scaleXPercent == 100, layer.scaleYPercent == 100,
                  layer.boundTextureLocations.isEmpty,
                  let keys = recipe.motionKeys(layer.resource, selectedMember: action, time: time),
                  keys.count == 2, keys[0].type == 0, keys[1].type == 10,
                  let message = messages.first(where: { $0.id == layer.id && $0.isVisible }),
                  let bounds = message.canvasBounds, bounds.count == 4,
                  message.surfaceMargins.count == 2,
                  message.surfaceMargins.allSatisfy({ (0...256).contains($0) }) else { continue }
            let width = Int(bounds[2]) - Int(bounds[0]), height = Int(bounds[3]) - Int(bounds[1])
            guard width > 0, height > 0,
                  Int(bounds[0]) + width / 2 == Int(layer.x),
                  Int(bounds[1]) + height / 2 == Int(layer.y),
                  let data = try? rasterPayload(layer.resource),
                  let mask = try? recipe.centerTextTransitionMaskCandidate(keys[1], container: data,
                      width: max(4, width) + 2 * Int(message.surfaceMargins[0]),
                      height: max(4, height) + 2 * Int(message.surfaceMargins[1])) else { continue }
            masks[layer.id] = mask
            if ProcessInfo.processInfo.environment["MANGEKYOU_PLAYER_LAYER_TRACE"] == "1",
               loggedCenterTextMaskSamples.insert(SIMD2(action, time / 250)).inserted,
               let bytes = mask.dataProvider?.data {
                let samples = bytes as Data
                FileHandle.standardError.write(Data(
                    "player_center_text_mask action=\(action) ticks=\(time) width=\(mask.width) height=\(mask.height) min=\(samples.min() ?? 0) max=\(samples.max() ?? 0)\n".utf8))
            }
        }
        return masks
    }

    private func sampleFullText(_ layer: ScriptMachine.StaticImageLayer) -> (alpha: UInt8, drawing: Bool)? {
        guard layer.resource.sourceSHA256 == Self.fullTextDigest,
              let action = layer.selectedMember, (0...1).contains(action),
              let ticks = layer.motionElapsedTicks,
              let keys = recipe.motionKeys(layer.resource, selectedMember: action, time: ticks),
              keys.count == 2, keys[0].type == 0 else { return nil }
        let key = keys[1]
        if key.type == 0 { return (0, false) }
        guard key.type == 4, key.texture_numbers?.first == 1,
              let alpha = recipe.composedOpacity(texture: key, states: []) else { return nil }
        return (UInt8(Int(alpha) * Int(layer.opacity) / 255), true)
    }

    private static let whiteFlashDigest = "dea47b18a5dac17a733523ca0a8c00167bf24217b168bf5330e8f11097f0d354"

    private static let regularFlashDigest = "fec9d49e9c5fe248bb6ec76d6c60b87f93c87ed70533a9c829c6e8621d811370"

    private static let layeredFlashDigest = "1ac81465631f953bcd762639ea41a940a5c9ae1bc42ce438fdf776a88f4ab497"
    private static let additiveFlashDigest = "7f71b227e46a73da8b74bb720dafc1875ff971eaf85e1dc10a12a5a9a51e69c1"

    private static let imageFlashDigest = "a677eaa00faf27dabf3b442d26f25200f03684cfe3772e53ba68e5d79dfe307d"

    private func flashMotionKeys(_ source: ScriptLocation, time: Int32) -> [ScriptImageRecipe.MotionKey]? {
        if source.sourceSHA256 == Self.imageFlashDigest {
            return recipe.samplePartialMotion(source, selectedMember: 0, time: time)
        }
        return recipe.motionKeys(source, selectedMember: 0, time: time)
    }

    private func flashPixel(_ rgb: Int32) -> CGImage? {
        if rgb == 0x00ff_ffff { return Self.whitePixel }
        return Self.solidPixel(red: CGFloat((rgb >> 16) & 255) / 255,
                               green: CGFloat((rgb >> 8) & 255) / 255,
                               blue: CGFloat(rgb & 255) / 255)
    }

    private func sampleBoundImageFlash(_ layer: ScriptMachine.StaticImageLayer)
        -> (source: ScriptLocation, alpha: UInt8)? {
        guard layer.resource.sourceSHA256 == Self.imageFlashDigest, layer.selectedMember == 0,
              layer.boundTextureLocations.count == 1, let source = layer.boundTextureLocations[0],
              layer.filterOverrides.isEmpty, (layer.textureFilter ?? 0) == 0,
              (layer.imageBlendMode ?? 0) == 0, !layer.playerNeedsTransform,
              layer.scaleXPercent == 100, layer.scaleYPercent == 100, layer.fractionalScalePercent == nil,
              let color = layer.imageColor, color.multiply == 0x00ff_ffff, color.add == 0, color.duration == 0,
              let time = layer.motionElapsedTicks, let keys = flashMotionKeys(layer.resource, time: time) else {
            return nil
        }
        let draws = keys.filter { $0.type != 0 }
        if draws.isEmpty { return (source, 0) }
        guard draws.count == 1, let key = draws.first, key.type == 4, key.offset == 14230,
              key.texture_numbers == [0], let alpha = recipe.composedOpacity(texture: key, states: []) else {
            return nil
        }
        return (source, UInt8(Int(alpha) * Int(layer.opacity) / 255))
    }

    private func sampleWhiteFlash(_ layer: ScriptMachine.StaticImageLayer)
        -> (size: SIMD2<Int>, alpha: UInt8, hasUnboundTexture: Bool, additive: Bool, rgb: Int32)? {
        guard [Self.whiteFlashDigest, Self.regularFlashDigest, Self.layeredFlashDigest, Self.additiveFlashDigest, Self.imageFlashDigest]
                .contains(layer.resource.sourceSHA256),
              layer.selectedMember == 0, layer.boundRasterPreview == nil, !layer.playerNeedsTransform,
              layer.scaleXPercent == 100, layer.scaleYPercent == 100,
              layer.fractionalScalePercent == nil,
              let time = layer.motionElapsedTicks,
              let keys = flashMotionKeys(layer.resource, time: time) else { return nil }
        let draws = keys.filter { $0.type != 0 && !recipe.isEmptyFlashTexture($0, layer: layer) }
        if layer.resource.sourceSHA256 == Self.imageFlashDigest {
            guard draws.count == 1, let key = draws.first, key.type == 4,
                  key.texture_numbers == [0], layer.boundTextureLocations.isEmpty,
                  layer.filterOverrides.isEmpty, let color = layer.imageColor, color.add == 0, color.duration == 0,
                  let alpha = recipe.composedOpacity(texture: key, states: []) else { return nil }
            // Slot 0 has a verified uniform white 1280 × 720 raster.
            return (SIMD2(1280, 720), UInt8(Int(alpha) * Int(layer.opacity) / 255), false, false, color.multiply)
        }
        guard layer.opacity == 255, layer.alignmentXPercent == 50, layer.alignmentYPercent == 50 else { return nil }
        guard let key = draws.last, let flash = recipe.whiteFlashPreview(key, container: layer.resource) else { return nil }
        if draws.count == 1 { return (flash.size, flash.alpha, false, flash.additive, 0x00ff_ffff) }
        guard draws.count == 2, draws[0].type == 4, draws[0].texture_numbers?.first == 0 else { return nil }
        return (flash.size, flash.alpha, true, flash.additive, 0x00ff_ffff)
    }

    private func dialogBlackOpacity(_ layer: ScriptMachine.StaticImageLayer) -> UInt8? {
        guard layer.resource.sourceSHA256 == Self.dialogBlackDigest,
              let member = layer.selectedMember, let time = layer.motionElapsedTicks,
              let keys = recipe.motionKeys(layer.resource, selectedMember: member, time: time),
              keys.count == 1, let key = keys.first, key.type == 1,
              let opacity = recipe.composedOpacity(texture: key, states: []) else { return nil }
        return UInt8((Int(opacity) * Int(layer.opacity) + 127) / 255)
    }

    private func cutinLayer(_ layer: ScriptMachine.StaticImageLayer) -> PlayerCutin? {
        guard layer.resource.sourceSHA256 == PlayerCutinSource.sha256,
              layer.selectedMember == 0, !layer.playerNeedsTransform,
              layer.scaleXPercent == 100, layer.scaleYPercent == 100,
              (try? recipe.member(layer.resource, "万華鏡.ogv")) != nil else { return nil }
        let x = Double(layer.x) - (1280 * Double(layer.alignmentXPercent) / 100).rounded()
        let y = Double(layer.y) - (720 * Double(layer.alignmentYPercent) / 100).rounded()
        return PlayerCutin(elapsed: layer.motionElapsedTicks ?? 0, id: layer.id, priority: layer.priority,
                           bounds: CGRect(x: x, y: y, width: 1280, height: 720), opacity: layer.opacity)
    }

    private static let portraitTransitionDigest = "314b88ba61c071017ab1fc3494dc5e8eb4bfbbff03e040c6e8ab93b18465e1c5"

    private func screenParticleLayer(_ layer: ScriptMachine.StaticImageLayer) throws -> PlayerLayer? {
        guard layer.selectedMember == 0, !layer.playerNeedsTransform, layer.fractionalScalePercent == nil,
              layer.boundTextureLocations.isEmpty, layer.filterOverrides.isEmpty, (layer.textureFilter ?? 0) == 0,
              (layer.imageBlendMode ?? 0) == 0,
              let color = layer.imageColor, color.multiply == 0x00ff_ffff, color.add == 0, color.duration == 0 else {
            throw ResourceError.rejected("screen_particle_outside_profile")
        }
        guard layer.opacity > 0 else { return nil }
        let state = ScreenParticleState(origin: SIMD2(layer.x, layer.y),
            scale: SIMD2(layer.scaleXPercent, layer.scaleYPercent),
            alignment: SIMD2(layer.alignmentXPercent, layer.alignmentYPercent), opacity: layer.opacity)
        let image: CGImage
        if let cached = cachedScreenParticle, cached.state == state {
            image = cached.image
        } else {
            // The audited parent and its particle clocks are constant between
            // the identical loop endpoints.
            guard let raster = try recipe.particleOverlay(layer, data: rasterPayload(layer.resource),
                screen: true, particleTable: machine.particleRandomTable) else { return nil }
            image = raster
            cachedScreenParticle = (state, image)
        }
        return PlayerLayer(id: layer.id, image: image, hoverImage: nil, x: 0, y: 0,
            priority: layer.priority, opacity: 255, scaleXPercent: 100, scaleYPercent: 100,
            alignmentXPercent: 0, alignmentYPercent: 0, textureFilter: 1,
            usesVolumeButtonOffsets: false, isWindowControl: false, isScreenParticleOverlay: true)
    }

    private func portraitTransitionLayer(_ layer: ScriptMachine.StaticImageLayer) throws -> PlayerLayer? {
        guard layer.selectedMember == 0, let ticks = layer.motionElapsedTicks, ticks >= 0,
              let first = layer.boundTextureLocations[0], let second = layer.boundTextureLocations[1],
              first.rangeSHA256 == "2e5b97ef0fe283d0cd0838fe6768e92d64c4b3b4442e6f418bd8e801072cbe90",
              second.rangeSHA256 == "1bb4b688c5e453a7a6d74f81906995df607b305ef030160d5373269f4610cda6",
              !layer.playerNeedsTransform, layer.fractionalScalePercent == nil,
              layer.filterOverrides.isEmpty, [0, 1].contains(layer.imageBlendMode ?? 0),
              let color = layer.imageColor, color.multiply == 0x00ff_ffff, color.add == 0, color.duration == 0 else {
            throw ResourceError.rejected("portrait_transition_outside_profile")
        }
        guard ticks < 4000 else { return nil }
        let transfer = UInt8(clamping: (ticks - 1000) * 255 / 2000)
        let key = RasterKey(source: layer.resource, selectedMember: 0, choiceHover: nil, blur: nil, motionTime: Int32(transfer >> 1))
        let image: CGImage
        if transfer == 0 || ticks >= 3000 {
            image = try staticRaster(ticks >= 3000 ? second : first, selectedMember: nil).image
        } else if let cached = rasterCache.value(for: key) {
            image = try cached.get().image
        } else {
            let width = 2900, height = 1800
            if portraitTransitionPixels == nil {
                let a = try ResourceImage.straightDPNGBytes(rasterPayload(first), pixelLimit: width * height)
                let b = try ResourceImage.straightDPNGBytes(rasterPayload(second), pixelLimit: width * height)
                guard a.width == width, a.height == height, b.width == width, b.height == height else {
                    throw ResourceError.rejected("portrait_transition_dimensions")
                }
                portraitTransitionPixels = (a.bgra, b.bgra)
            }
            guard let pair = portraitTransitionPixels else { throw ResourceError.rejected("portrait_transition_missing_pixels") }
            var output = Data(count: width * height * 4)
            let weight = Int32(transfer >> 1)
            output.withUnsafeMutableBytes { result in
                pair.first.withUnsafeBytes { a in
                    pair.second.withUnsafeBytes { b in
                        let left = a.bindMemory(to: UInt8.self)
                        let right = b.bindMemory(to: UInt8.self)
                        let target = result.bindMemory(to: UInt8.self)
                        for i in target.indices {
                            let source = Int32(left[i])
                            let delta = (Int32(right[i]) - source) * weight
                            target[i] = UInt8(clamping: source + (delta >> 7))
                        }
                    }
                }
            }
            guard let provider = CGDataProvider(data: output as CFData),
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let raster = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: width * 4, space: space,
                    bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)],
                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
                throw ResourceError.rejected("portrait_transition_raster")
            }
            image = raster
            rasterCache.insert(.success(Raster(image: image, isInterfaceBackgroundPreview: false)),
                               for: key, cost: output.count)
        }
        if ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_PORTRAIT_TRANSFER"] == String(transfer) {
            FileHandle.standardError.write(Data("player_portrait_transfer=\(transfer) ticks=\(ticks)\n".utf8))
            if transfer > 0, ticks < 3000, let pixels = image.dataProvider?.data,
               CFDataGetLength(pixels) == image.width * image.height * 4, let bytes = CFDataGetBytePtr(pixels) {
                var sampled = Data()
                sampled.reserveCapacity(17 * 13 * 4)
                for y in 0..<13 {
                    for x in 0..<17 {
                        let offset = ((y * image.height / 13) * image.width + x * image.width / 17) * 4
                        sampled.append(contentsOf: [bytes[offset + 2], bytes[offset + 1], bytes[offset], bytes[offset + 3]])
                    }
                }
                FileHandle.standardError.write(Data("player_portrait_pixel_sample=\(sampled.sha256Hex) ticks=\(ticks)\n".utf8))
            }
        }
        return PlayerLayer(id: layer.id, image: image, hoverImage: nil, x: layer.x, y: layer.y,
            priority: layer.priority, opacity: layer.opacity, scaleXPercent: layer.scaleXPercent,
            scaleYPercent: layer.scaleYPercent, alignmentXPercent: layer.alignmentXPercent,
            alignmentYPercent: layer.alignmentYPercent, textureFilter: layer.textureFilter,
            usesVolumeButtonOffsets: false, isWindowControl: false, portraitTransfer: transfer)
    }

    private func noiseMovieLayer(_ layer: ScriptMachine.StaticImageLayer) throws -> PlayerLayer? {
        guard layer.selectedMember == 0, let ticks = layer.motionElapsedTicks else {
            throw ResourceError.rejected("imoavi_noise_motion_outside_profile")
        }
        let blend = layer.imageBlendMode ?? 0
        guard [0, 1, 7].contains(blend), !layer.playerNeedsTransform, layer.fractionalScalePercent == nil,
              layer.boundTextureLocations.isEmpty, layer.filterOverrides.isEmpty,
              [0, 2].contains(layer.textureFilter ?? 0),
              let color = layer.imageColor, color.multiply == 0x00ff_ffff, color.add == 0, color.duration == 0 else {
            throw ResourceError.rejected("imoavi_noise_composition_outside_profile")
        }
        guard !recipe.hasNoActiveDrawKey(layer.resource, selectedMember: 0, time: ticks) else { return nil }
        let frameIndex = try recipe.noiseMovieFrameIndex(layer.resource, time: ticks)
        let key = RasterKey(source: layer.resource, selectedMember: 0, choiceHover: nil, blur: nil, motionTime: Int32(frameIndex))
        let image: CGImage
        if let cached = rasterCache.value(for: key) {
            image = try cached.get().image
        } else {
            let jpeg = try recipe.noiseMovieFrame(layer.resource, data: rasterPayload(layer.resource), index: frameIndex)
            image = try ResourceImage.decode(jpeg).image
            guard image.width == 400, image.height == 300 else {
                throw ResourceError.rejected("imoavi_noise_frame_dimensions")
            }
            rasterCache.insert(.success(Raster(image: image, isInterfaceBackgroundPreview: false)),
                               for: key, cost: image.bytesPerRow * image.height)
        }
        return PlayerLayer(id: layer.id, image: image, hoverImage: nil, x: layer.x, y: layer.y,
            priority: layer.priority, opacity: UInt8(Int(layer.opacity) * 153 / 255),
            scaleXPercent: Int32(clamping: Int64(layer.scaleXPercent) * 16 / 5),
            scaleYPercent: Int32(clamping: Int64(layer.scaleYPercent) * 12 / 5),
            alignmentXPercent: layer.alignmentXPercent, alignmentYPercent: layer.alignmentYPercent,
            textureFilter: layer.textureFilter, usesVolumeButtonOffsets: false, isWindowControl: false,
            isAdditiveFlash: blend != 1, noiseMovieFrameIndex: frameIndex, noiseMovieTicks: ticks)
    }

    private var isAutomaticDialogueWait: Bool {
        machine.isResearchMessageAutoWait && (2...5).contains(machine.researchMessageWaitPlayMode)
    }

    func stopDialogueFastForward() {
        machine.cancelLiveDialogueSkip()
    }

    func advanceIdleVisuals(ticks: Int32, cutinID: UInt64?) async -> (sceneFrames: [UInt64: CGImage], sceneIssues: [String], dialogueFrames: [UInt64: [DialogueFrameTexture]], layers: [UInt64: ScriptMachine.StaticImageLayer], motions: [UInt64: (offset: CGPoint, sampling: Int32?)], dialogBlackAlphas: [UInt64: UInt8], fullTextAlphas: [UInt64: UInt8], centerTextMasks: [UInt64: CGImage], whiteFlashes: [UInt64: UInt8], windowAnimation: (y: CGFloat, alpha: UInt8)?, pendingOpacity: Set<UInt64>, expiredTextEffects: Set<UInt64>, cutin: PlayerCutin?, savedCaptureOpacity: UInt8?, openingOverlapOpacity: UInt8?, timerDue: Bool, automaticDialogue: Bool, timedImageLayers: [PlayerLayer], transforms: [UInt64: CGAffineTransform], rolls: [UInt64: Double])? {
        // The load screen is rendered by a separate machine with its own layer IDs.
        guard !Task.isCancelled, !accelerated, systemLoadTask == nil, machine.moviePlaybackRequest == nil,
              machine.phase == .waitingForEvent || (machine.phase == .waiting && machine.clickWaitRemaining == -1),
              ticks > 0 else { return nil }
        guard hasActiveBoundMotion || machine.ticksUntilOpacityEndpoint != nil ||
                machine.ticksUntilPlacementEndpoint != nil || machine.ticksUntilTimer != nil ||
                machine.savedCaptureFade != nil || isAutomaticDialogueWait ||
                (openingPresentationPending && machine.linearSceneOverlap != nil) else { return nil }
        machine.advanceTimerClock(ticks: ticks)
        machine.advanceVisualClock(ticks: ticks)
        let sampled = displaySample()
        let layers = sampled.view.staticImageLayers.filter { !portraitExitIsFinished($0) }
        let motions = layers.compactMap { layer in boundMotionSample(layer).map { (layer.id, $0) } }
        let dialogBlackAlphas = layers.compactMap { layer in dialogBlackOpacity(layer).map { (layer.id, $0) } }
        var sceneFrames: [UInt64: CGImage] = [:]
        var sceneIssues: [String] = []
        var timedImageLayers: [PlayerLayer] = []
        #if TITLE03_DESKTOP
        if thirdTransition != nil {
            do {
                if let fade = try thirdTransitionLayer() { timedImageLayers.append(fade) }
            } catch {
                FileHandle.standardError.write(Data("third_transition_issue=\(error)\n".utf8))
                sceneIssues.append("场景转场 · \(error)")
            }
        }
        #endif
        for layer in layers where isTitleSceneMotion(layer) {
            if let frame = try? titleSceneFrame(layer) { timedImageLayers.append(frame) }
        }
        if thirdTitle {
            for layer in layers where ThirdDesktop.effects.contains(layer.resource.sourceSHA256) ||
                ThirdComposites.supports(layer) || ThirdPortrait.supports(layer) {
                do {
                    if var frame = try thirdEffectLayer(layer) {
                        frame.cameraTransform = sampled.transforms[layer.id] ?? .identity
                        timedImageLayers.append(frame)
                    }
                } catch {
                    sceneIssues.append("第三作效果无法绘制 · \(error)")
                }
            }
        }
        for layer in layers where layer.resource.sourceSHA256 == ScriptImageRecipe.noiseMovieDigest {
            do {
                if let frame = try noiseMovieLayer(layer) { timedImageLayers.append(frame) }
            } catch {
                sceneIssues.append("IMOAVI 图层无法绘制 · \(layer.resource.sourceFile) · \(error)")
            }
        }
        for layer in layers where layer.resource.sourceSHA256 == Self.portraitTransitionDigest {
            do {
                if let frame = try portraitTransitionLayer(layer) { timedImageLayers.append(frame) }
            } catch {
                sceneIssues.append("表情过渡图层无法绘制 · \(layer.resource.sourceFile) · \(error)")
            }
        }
        for layer in layers where layer.resource.sourceSHA256 == ScriptImageRecipe.screenParticleDigest &&
            recipe.hasDirectNestedMotion(layer.resource) {
            do {
                if let frame = try screenParticleLayer(layer) { timedImageLayers.append(frame) }
            } catch {
                sceneIssues.append("粒子图层无法绘制 · \(layer.resource.sourceFile) · \(error)")
            }
        }
        if thirdTitle {
            for layer in layers where layer.motionIsAdvancing {
                guard let source = activeSceneVideos[layer.id], sceneVideoFailures[source] == nil else { continue }
                do { sceneFrames[layer.id] = try thirdTextureVideo(source, layer: layer) }
                catch is CancellationError { return nil }
                catch {
                    let detail = String(describing: error)
                    sceneVideoFailures[source] = detail
                    sceneIssues.append("场景视频无法显示 · \(detail)")
                    FileHandle.standardError.write(Data("player_idle_scene_error=\(detail)\n".utf8))
                }
            }
        }
        for layer in layers where layer.motionIsAdvancing && activeSceneVideos[layer.id] == layer.resource &&
            sceneVideos[layer.resource] != nil &&
            sceneVideoFailures[layer.resource] == nil {
            do {
                sceneFrames[layer.id] = try await sceneFrame(layer)
            } catch is CancellationError {
                return nil
            } catch {
                guard !Task.isCancelled else { return nil }
                let reason = String(describing: error)
                sceneVideoFailures[layer.resource] = reason
                sceneIssues.append("动态 CG 停在最后可用帧 · \(layer.resource.sourceFile) · \(reason)")
                FileHandle.standardError.write(Data("player_idle_scene_error=\(reason)\n".utf8))
            }
        }
        var dialogueFrames: [UInt64: [DialogueFrameTexture]] = [:]
        for layer in layers where isDialogueFrame(layer) ||
            layer.resource.rangeSHA256 == Self.selectionTransitionDigest {
            do {
                dialogueFrames[layer.id] = try dialogueFrameTextures(layer)
            } catch {
                sceneIssues.append("对白边框无法采样 · \(layer.resource.sourceFile) · \(error)")
            }
        }
        return (sceneFrames, sceneIssues, dialogueFrames, Dictionary(uniqueKeysWithValues: layers.map { ($0.id, $0) }),
                Dictionary(uniqueKeysWithValues: motions), Dictionary(uniqueKeysWithValues: dialogBlackAlphas),
                sampledFullTextAlphas(layers), sampledCenterTextMasks(layers, messages: sampled.view.messageTextLayers),
                Dictionary(uniqueKeysWithValues: layers.compactMap { layer in
                    sampleWhiteFlash(layer).map { (layer.id, $0.alpha) }
                }), windowControlState, machine.pendingOpacityImages,
                Set(layers.filter { (textEffectTime($0) ?? 0) >= 1000 }.map(\.id)),
                cutinID.flatMap { id in layers.first { $0.id == id }.flatMap(cutinLayer) },
                machine.savedCaptureFade?.opacity, openingPresentationPending ? machine.linearSceneOverlap?.opacity : nil,
                machine.ticksUntilTimer == 0, isAutomaticDialogueWait, timedImageLayers, sampled.transforms, sampled.rolls)
    }

    func reachChoiceTimerDeadline() throws -> Int32 {
        guard machine.isWaitingForStoryChoice, let ticks = machine.ticksUntilTimer, (0...1000).contains(ticks) else {
            throw ResourceError.rejected("player_choice_timer_deadline_unavailable")
        }
        machine.advanceTimerClock(ticks: ticks)
        return ticks
    }

    func injectMacExceptionBackupFailureForTesting() throws {
        try machine.injectMacExceptionBackupFailureForTesting(reason: "controlled_mac_exception_backup_probe")
    }

    /// An unattended normal-clock run waits for the voice belonging to
    /// this exact stop. A human player can still advance at any time.
    func waitForThirdVoice(present: @MainActor @Sendable (PlayerState) -> Void) async throws {
        guard ThirdDesktop.timedJourney, thirdTitle, !accelerated, machine.isResearchMessageAutoWait,
              machine.researchMessageWaitPlayMode == 0, let story = machine.currentStoryDialoguePosition,
              let stream = try? machine.value(named: "#VoicePlaySoundChannel").integer,
              (0..<32).contains(stream), let (channel, playing) = machine.activeStreamPlaybackSnapshots.first(where: {
                  ScriptMachine.streamSaveChannelIndex($0.key) == stream
              }) else { return }
        guard let source = playing.source, let step = playing.step, let owner = hostedAudioIDs[channel] else {
            throw ResourceError.rejected("third_voice_owner_missing")
        }
        let start = ContinuousClock.now
        var last = start
        var ticks: Int64 = 0
        while let active = machine.activeStreamPlaybackSnapshots[channel] {
            guard active.step == step, active.source == source, hostedAudioIDs[channel] == owner,
                  machine.currentStoryDialoguePosition == story, start.duration(to: .now) < .seconds(600) else {
                throw ResourceError.rejected("third_voice_owner_changed")
            }
            try await ContinuousClock().sleep(until: last.advanced(by: .milliseconds(16)), tolerance: .milliseconds(1))
            try Task.checkCancellation()
            let now = ContinuousClock.now
            let delta = Int32(min(1000, max(1, (last.duration(to: now) / .milliseconds(1)).rounded())))
            last = now
            ticks += Int64(delta)
            try machine.advancePlacementClock(ticks: delta)
            if hasActiveBoundMotion || machine.ticksUntilOpacityEndpoint != nil || machine.ticksUntilPlacementEndpoint != nil {
                await present(playbackSnapshot())
            }
        }
        guard hostedAudioIDs[channel] == nil else { throw ResourceError.rejected("third_voice_completion_missing") }
        let event = "third_voice_end=\(step) channel=\(channel) source=\(source.rangeSHA256) ticks=\(ticks)\n"
        FileHandle.standardError.write(Data(event.utf8))
    }

    func recordThirdEndpoint() throws {
        let summary = machine.summary
        guard ThirdDesktop.check == "journey", machine.canStartFromTitle,
              let visits = summary.sourceVisits, summary.sourceVisitsTruncated == false else {
            throw ResourceError.rejected("third_journey_endpoint_unavailable")
        }
        let story = visits.filter { $0.lastLocation.sourceFile.contains("/scenario/本編/") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(story)
        FileHandle.standardError.write(Data("third_story_visits=".utf8) + bytes + Data([10]))
    }

    func dialogueHistory() -> [ScriptMachine.DialogueHistoryLine] {
        machine.recentDialogueHistory
    }

    struct SystemLoadStatus: Sendable {
        let steps: Int
        let reason: String?
        let location: ScriptLocation?
        let capturePriority: Int32?
        let waitTicks: Int32?
    }

    struct SaveSlotWriteReceipt: Sendable {
        let sha256: String
        let byteCount: Int
        let metadataLengths: [Int]
        let thumbnailSize: [Int]?
        let routineCount: Int
        let decodedStateLength: Int
    }

    private var configurationPreview: AVAudioPlayer?
    private var thirdMenuEffects: [UInt64: AVAudioPlayer] = [:]

    func runSystemLoadWaits(_ initial: SystemLoadStatus,
                            presentTimedFrame: @MainActor @Sendable (PlayerState) -> Void,
                            captureScene: @MainActor @Sendable (PlayerState, Int32) throws -> Data) async throws -> SystemLoadStatus {
        var status = initial
        var remainingCaptures = 8 - systemCaptures.count
        let clock = ContinuousClock()
        var deadline = clock.now
        while true {
            try Task.checkCancellation()
            let settings = systemLoadTaskEntryLabel?.lowercased() == "@@!config"
            let history = thirdTitle && systemLoadTaskEntryLabel?.lowercased() == "@@!log"
            if settings || history,
               var task = systemLoadTask, let source = task.soundPlaybackRequest,
               let channel = task.soundPlaybackChannel,
               (settings && source.sourceSHA256 == "e2b894389ffa44c1acc6a0ea17299a4eb20b48c5d73916e6d57c08e53fbee183" &&
                ScriptMachine.streamSaveChannelIndex(channel) == 14) ||
               (history && task.isLinkedLogTask && ScriptMachine.streamSaveChannelIndex(channel) != nil &&
                ScriptMachine.streamSaveChannelIndex(channel) == (try? task.value(named: "#VoicePlaySoundChannel").integer)) ||
               (thirdTitle && ThirdDesktop.menuEffects.contains(source.sourceSHA256) &&
                ScriptMachine.directSoundChannelIndex(channel) != nil) {
                let effect = ScriptMachine.directSoundChannelIndex(channel) != nil
                let sample = try AVAudioPlayer(data: convertedAudio(source))
                try PlayerMovie.validateDuration(sample.duration)
                let gain = try task.soundCategoryGains(only: [channel])[channel] ?? 256
                let preferences = UserDefaults.standard
                let muted = ThirdDesktop.check != nil || preferences.bool(forKey: "player.isMuted")
                let hostGain = preferences.object(forKey: "player.masterVolume") as? Double ?? 1
                sample.volume = muted ? 0 : Float(min(1, max(0, hostGain))) * Float(gain) / 256
                if effect {
                    // A return sound must outlive the settings task. Only
                    // replace a previous effect on the same direct channel.
                    thirdMenuEffects = thirdMenuEffects.filter { $0.value.isPlaying }
                    thirdMenuEffects[channel]?.stop()
                    let volume = task.immediateSoundVolumes[channel] ?? 256
                    sample.volume *= Float(min(256, max(0, volume))) / 256
                    guard sample.play() else { throw ResourceError.rejected("third_config_sound_start_failed") }
                    thirdMenuEffects[channel] = sample
                    try task.acknowledgeSoundPlayback()
                    if ThirdDesktop.check != nil {
                        FileHandle.standardError.write(Data("third_config_effect=1\n".utf8))
                    }
                } else {
                    configurationPreview?.stop()
                    if history {
                        let level = task.immediateSoundVolumes[channel] ?? 256
                        sample.volume *= Float(min(256, max(0, level))) / 256
                    }
                    guard sample.play() else { throw ResourceError.rejected("configuration_preview_audio_start_failed") }
                    configurationPreview = sample
                    if history, ThirdDesktop.check != nil {
                        let event = "third_history_voice=\(source.rangeSHA256) playing=\(sample.isPlaying) muted=\(sample.volume == 0) duration=\(Int(sample.duration * 1000))\n"
                        FileHandle.standardError.write(Data(event.utf8))
                    }
                    try task.acknowledgeSoundPlayback(durationMilliseconds: Int32((sample.duration * 1000).rounded()))
                }
                writeDisplayConfigurationTrace("player_configuration_audio_preview gain=\(gain)")
                status = try advanceSystemLoadTask(task)
                deadline = clock.now
                continue
            }
            if let task = systemLoadTask, let request = task.screenCaptureRequest,
               request.scene == .restoredCheckpoint {
                guard remainingCaptures > 0 else { throw ResourceError.rejected("game_thread_capture_request_limit") }
                let restored = try machine.systemTaskCaptureScene(for: task)
                let scene = try await prepareRestoredScene(restored, through: request.priority)
                defer { for video in scene.videos.values { video.movie.remove() } }
                if let cutin = scene.frame.cutin, cutin.priority <= request.priority {
                    throw ResourceError.rejected("game_thread_cutin_frame_unavailable")
                }
                let data = try await captureScene(scene.frame, request.priority)
                status = try supplySystemCapture(data)
                remainingCaptures -= 1
                deadline = clock.now
                continue
            }
            if let task = systemLoadTask, task.isWaitingInDialogueLog,
               let remaining = task.ticksUntilPlacementEndpoint, remaining > 0 {
                let ticks = accelerated ? remaining : min(16, remaining)
                if !accelerated {
                    if let frame = systemLoadFrame() { await presentTimedFrame(frame) }
                    deadline = deadline.advanced(by: .milliseconds(Int64(ticks)))
                    try await clock.sleep(until: deadline)
                }
                systemLoadTask?.advanceVisualClock(ticks: ticks)
                continue
            }
            guard let remaining = status.waitTicks, remaining >= 0 else { return status }
            var ticks = remaining
            if !accelerated, ticks > 0 {
                if let task = systemLoadTask, task.staticImageLayers.contains(where: {
                    $0.resource.sourceSHA256 == Self.dialogBlackDigest && $0.motionIsAdvancing
                }) {
                    ticks = min(16, remaining)
                }
                deadline = deadline.advanced(by: .milliseconds(Int64(ticks)))
                if let frame = systemLoadFrame() { await presentTimedFrame(frame) }
                try await clock.sleep(until: deadline)
            }
            status = try advanceSystemLoadWait(ticks: ticks)
            if ticks == remaining { deadline = clock.now }
        }
    }

    private func advanceSystemLoadWait(ticks: Int32) throws -> SystemLoadStatus {
        try Task.checkCancellation()
        guard var task = systemLoadTask else {
            throw ResourceError.rejected("system_load_task_required")
        }
        try task.advanceClickWait(ticks: ticks)
        try task.advancePlacementClock(ticks: ticks)
        return try advanceSystemLoadTask(task)
    }

    func startSystemLoadTask(streamPositions: [Int32: Int32],
                             streamPans: [Int32: ScriptMachine.SavedStreamPanSample],
                             streamVolumes: [Int32: ScriptMachine.SavedDelayedVolumeSample],
                             streamCurrentVolumes: [Int32: Int32],
                             streamRepeats: [Int32: ScriptMachine.SavedFiniteRepeatSample]) throws -> SystemLoadStatus {
        guard systemLoadTask == nil else { throw ResourceError.rejected("system_load_task_already_started") }
        streamPositionsForSave = streamPositions
        streamPansForSave = streamPans
        streamVolumesForSave = streamVolumes
        streamCurrentVolumesForSave = streamCurrentVolumes
        streamRepeatsForSave = streamRepeats
        systemCaptures.removeAll()
        systemCaptureThumbnail = nil
        let entryLabel = machine.systemTaskRequest?.entryLabel
        let slot = requestedAutosaveSlot
        requestedAutosaveSlot = nil
        let task: ScriptMachine
        if let slot {
            task = try machine.startAutosaveLoadTask(slot: slot)
            FileHandle.standardError.write(Data("player_named_autosave_requested=\(slot)\n".utf8))
        } else {
            task = try machine.startSystemLoadTask()
        }
        systemLoadTaskEntryLabel = entryLabel
        do {
            return try advanceSystemLoadTask(task)
        } catch {
            systemLoadTaskEntryLabel = nil
            throw error
        }
    }

    func supplySystemCapture(_ data: Data) throws -> SystemLoadStatus {
        guard var task = systemLoadTask, let request = task.screenCaptureRequest,
              systemCaptures.count < 8, (1...8 * 1024 * 1024).contains(data.count) else {
            throw ResourceError.rejected("invalid_game_thread_image_capture")
        }
        let image = try ResourceImage.decode(data).image
        let source = ScriptModuleReference(logicalPath: "system-capture.png", sourceFile: "system-capture.png",
                                           sourceSHA256: data.sha256Hex).wholeFileLocation(byteLength: data.count)
        try task.supplyScreenCapture(source, width: image.width, height: image.height)
        if request.scene == .suspendedPrimary {
            systemCaptureThumbnail = try ResourceImage.encodeSaveThumbnailJPEG(image)
        }
        systemCaptures[source] = image
        if task.isLinkedLogTask {
            FileHandle.standardError.write(Data("player_log_capture=\(request.scene.rawValue) sha256=\(source.sourceSHA256)\n".utf8))
        }
        return try advanceSystemLoadTask(task)
    }

    private func advanceSystemLoadTask(_ initial: ScriptMachine) throws
        -> SystemLoadStatus {
        var task = initial
        do {
            try machine.runSystemLoadTask(&task, streamPositions: streamPositionsForSave,
                                          streamPans: streamPansForSave,
                                          streamVolumes: streamVolumesForSave,
                                          streamCurrentVolumes: streamCurrentVolumesForSave,
                                          streamRepeats: streamRepeatsForSave,
                                          thumbnail: systemCaptureThumbnail)
        } catch {
            if ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_DISPLAY_CONFIGURATION"] == "1" {
                let candidates = task.pendingModuleCandidates.map {
                    "\($0.logicalPath)=\($0.sourceFile)#\($0.sourceSHA256)"
                }.joined(separator: ",")
                let location = task.playbackStatus.currentLocation
                writeDisplayConfigurationTrace(
                    "player_system_task_failed entry:\(systemLoadTaskEntryLabel ?? "nil") error:\(String(describing: error)) location:\(location?.sourceFile ?? "nil"):\(location?.lineNumber ?? 0) candidates:[\(candidates)]")
            }
            throw error
        }
        if let warning = task.summary.saveWriteIssue,
           warning.hasPrefix("save_committed_directory_sync_unconfirmed_errno_") ||
            warning.hasPrefix("save_committed_transaction_cleanup_unconfirmed") {
            saveWriteWarning = warning
            FileHandle.standardError.write(Data("player_save_durability_unconfirmed=\(warning)\n".utf8))
        } else {
            saveWriteWarning = nil
        }
        systemLoadTask = task
        let status = task.playbackStatus
        let wait = status.phase == .waiting ? task.clickWaitRemaining : nil
        let reason = status.phase == .stopped && task.lastSaveWriteIssue == "system_data_changed_since_session_load"
            ? task.lastSaveWriteIssue : status.stopReason
        return SystemLoadStatus(steps: status.steps, reason: reason, location: status.currentLocation,
                                capturePriority: task.screenCaptureRequest?.priority, waitTicks: wait)
    }

    func probeSaveThumbnailReplacement(slot name: String, jpeg: Data) throws -> Data {
        guard let saveDirectory, try SafeDirectory.components(name).count == 1 else {
            throw ResourceError.rejected("save_thumbnail_directory_unavailable")
        }
        let original = try saveDirectory.read(name, limit: SaveEnvelope.maxFileBytes)
        let rewritten = try SaveEnvelope.replacingSlotThumbnail(in: original, with: jpeg)
        guard let old = try SaveEnvelope(original).slot, let new = try SaveEnvelope(rewritten).slot,
              original.dropFirst(old.state.offset - 4).elementsEqual(rewritten.dropFirst(new.state.offset - 4)) else {
            throw ResourceError.rejected("save_thumbnail_replacement_changed_state")
        }
        return rewritten
    }

    func recoverFailedSaveLoad() -> Bool {
        guard machine.abortSystemLoad() else { return false }
        configurationPreview?.stop()
        configurationPreview = nil
        requestedAutosaveSlot = nil
        systemLoadTask = nil
        systemLoadTaskEntryLabel = nil
        systemCaptures.removeAll()
        systemCaptureThumbnail = nil
        return true
    }

    var isTitleQuitTask: Bool { systemLoadTaskEntryLabel?.lowercased() == "@@!quit" }
    var isDialogueLogTask: Bool { systemLoadTask?.isLinkedLogTask == true }

    func cleanShutdownForWindowClose(identity: UUID, steps: Int) throws -> String? {
        try Task.checkCancellation()
        guard identity == playbackIdentity, steps == machine.playbackStatus.steps, systemLoadTask == nil else {
            throw ResourceError.rejected("player_window_close_session_changed")
        }
        guard !startupBackupRecoveryFailed else {
            throw ResourceError.rejected("player_window_close_preserving_failed_backup")
        }
        try machine.beginCleanShutdown()
        try machine.run(stepQuota: 100)
        guard machine.phase == .finished else {
            throw ResourceError.rejected(machine.stopReason ?? "clean_shutdown_did_not_finish")
        }
        return machine.lastSaveWriteIssue
    }

    func finishCompletedSystemLoadTask() async throws -> Bool {
        guard let task = systemLoadTask, task.systemTaskExitRequested else { return false }
        configurationPreview?.stop()
        configurationPreview = nil
        if task.completedLinkedLogJump {
            let assets = assets, decoder = ffmpeg
            var restored = machine
            let audio = try restored.adoptLinkedLogJump(from: task) {
                try PlayerMovie.savedDirectBufferBytes($0, assets: assets, ffmpeg: decoder)
            }
            try await adoptPlayback(restored, audio: audio, capturedDisplay: task.savedCapturedDisplay)
            FileHandle.standardError.write(Data("player_log_jump_adopted=1 scheduled_streams=\(audio.scheduledStreams) audio_gaps=\(audio.gaps.count)\n".utf8))
            return true
        } else if task.titleQuitShutdownRequested {
            try machine.beginCleanShutdown(afterQuit: task)
            try machine.run(stepQuota: 100)
            guard machine.phase == .finished else {
                throw ResourceError.rejected(machine.stopReason ?? "clean_shutdown_did_not_finish")
            }
            titleQuitCleanupIssue = machine.lastSaveWriteIssue
            titleQuitCompleted = true
            FileHandle.standardError.write(Data("player_title_quit_finished=1 cleanup_issue=\(titleQuitCleanupIssue ?? "-")\n".utf8))
        } else if task.linkedTitleResetRequested {
            guard let titleCheckpoint else { throw ResourceError.rejected("title_checkpoint_unavailable") }
            try machine.restartAfterLinkedTitleReset(task, titleCheckpoint: titleCheckpoint)
            hostedAudioIDs.removeAll()
            lastSafeMacExceptionBackupMachine = nil
            lastSafeMacExceptionBackupSample = nil
            restoredDisplay = nil
            playbackIdentity = UUID()
            openingPresentationPending = false
            titleExitLayers.removeAll()
        } else {
            try machine.finishSystemLoadTask(task)
        }
        systemLoadTask = nil
        systemLoadTaskEntryLabel = nil
        systemCaptures.removeAll()
        systemCaptureThumbnail = nil
        return true
    }

    func failedSystemLoadLocation() -> ScriptLocation? {
        systemLoadTask?.playbackStatus.currentLocation
    }

    func failedSystemLoadSaveWriteIssue() -> String? {
        systemLoadTask?.summary.saveWriteIssue
    }

    func failedSystemLoadModuleCandidates() -> [ScriptModuleReference] {
        Array((systemLoadTask?.pendingModuleCandidates ?? []).prefix(8))
    }

    func loadSlotButton(named name: String) throws -> UInt64? {
        try systemLoadTask?.loadSlotButton(named: name)
    }

    func logJumpButton(named name: String) throws -> UInt64? {
        try systemLoadTask?.logJumpButton(named: name)
    }

    func saveSlotButton(named name: String) throws -> UInt64? {
        try systemLoadTask?.saveSlotButton(named: name)
    }

    func requireSaveSlotAbsent(named name: String) throws {
        guard let saveDirectory, try SafeDirectory.components(name).count == 1 else {
            throw ResourceError.rejected("save_write_probe_directory_unavailable")
        }
        guard !(try saveDirectory.entries()).contains(where: { $0.name == name }) else {
            throw ResourceError.rejected("save_write_probe_slot_already_exists")
        }
    }

    func saveSlotWriteReceipt(named name: String) throws -> SaveSlotWriteReceipt {
        guard let saveDirectory, try SafeDirectory.components(name).count == 1 else {
            throw ResourceError.rejected("save_write_receipt_directory_unavailable")
        }
        let bytes = try saveDirectory.read(name, limit: SaveEnvelope.maxFileBytes)
        guard let slot = try SaveEnvelope(bytes).slot else {
            throw ResourceError.rejected("save_write_receipt_slot_missing")
        }
        let state = try SaveEnvelope.decodeSlotState(bytes, inferSeed: true)
        let reader = try SaveReaderCursor(threadState: state)
        let prefix = try SaveStatePrefix(state: state, after: reader)
        let calVal = try prefix.locateCalVal(in: state)
        let arrays = try SaveVariableArrays.inspectCalVal(state: state, at: calVal)
        let engineOffset = arrays.indexed.nextDecodedOffset ?? arrays.nextDecodedOffset
        let engine = try SaveEngineState(state: state, at: engineOffset)
        guard engine.status == .verified else {
            throw ResourceError.rejected("save_write_receipt_state_unverified")
        }
        let thumbnail = try ResourceImage.decodeSaveThumbnail(bytes)?.image
        return .init(sha256: bytes.sha256Hex, byteCount: bytes.count,
            metadataLengths: slot.metadata.map(\.length),
            thumbnailSize: thumbnail.map { [$0.width, $0.height] },
            routineCount: reader.routines.count, decodedStateLength: state.count)
    }

    func systemLoadFrame() -> PlayerState? {
        guard var task = systemLoadTask,
              task.phase == .waitingForEvent || task.phase == .waiting else { return nil }
        // Render through the same layer resolver, with the task's object IDs and clock.
        // No suspension is possible while the primary machine is swapped out.
        swap(&machine, &task)
        defer {
            swap(&machine, &task)
            systemLoadTask = task
        }
        if ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_DISPLAY_CONFIGURATION"] == "1" {
            let controls = task.stopCallbackButtons.values
                .sorted { ($0.array, $0.index) < ($1.array, $1.index) }
                .map { "\($0.array)[\($0.index)]" }.joined(separator: ",")
            writeDisplayConfigurationTrace(
                "player_system_task_frame entry:\(systemLoadTaskEntryLabel ?? "nil") phase:\(task.phase.rawValue) stop_callback_buttons:\(task.stopCallbackButtons.count) controls:[\(controls)] title_buttons:\(task.titleButtons.count)")
        }
        return snapshot(isSystemLoadFrame: true,
                        isSystemSaveTask: systemLoadTaskEntryLabel == "@@!Save")
    }

    func takeSaveStreamChannelTransitions() -> ([StreamChannelTransition], Int) {
        machine.takeStreamChannelTransitions()
    }

    func activeSavePlayback(for identity: UUID, includingDirect: Bool) throws -> [UInt64: (source: ScriptLocation?, step: Int?)] {
        guard identity == playbackIdentity else { throw ResourceError.rejected("player_save_audio_session_changed") }
        let streams = machine.activeStreamPlaybackSnapshots
        return includingDirect ? streams.merging(machine.activeDirectPlaybackSnapshots) { stream, _ in stream } : streams
    }

    struct PrimarySaveSample: Sendable {
        let thumbnail: Data
        let streamPositions: [Int32: Int32]
        let streamPans: [Int32: ScriptMachine.SavedStreamPanSample]
        let streamVolumes: [Int32: ScriptMachine.SavedDelayedVolumeSample]
        let streamCurrentVolumes: [Int32: Int32]
        let streamRepeats: [Int32: ScriptMachine.SavedFiniteRepeatSample]
    }

    func writeThirdSlot(_ slot: ThirdSlot, frame: PlayerState, sample: PrimarySaveSample) throws {
        #if TITLE03_DESKTOP
        try Task.checkCancellation()
        guard thirdTitle, let saveDirectory, machine.windowSaveButton != nil,
              machine.currentStoryDialoguePosition != nil, machine.phase == .waitingForEvent,
              playbackIdentity == frame.playbackIdentity, machine.playbackStatus.steps == frame.status.steps,
              systemLoadTask == nil, !machine.isWaitingForStoryChoice else {
            throw ResourceError.rejected("third_save_position_unavailable")
        }
        var writer = machine
        writer.captureTitle03LocalResearchCheckpoint = true
        _ = writer.captureLocalCheckpointAtLiveSaveWait(
            streamPositions: sample.streamPositions, streamPans: sample.streamPans,
            streamVolumes: sample.streamVolumes, streamCurrentVolumes: sample.streamCurrentVolumes,
            streamRepeats: sample.streamRepeats)
        guard let data = writer.title03LocalResearchCheckpointCandidate else {
            let code = writer.title03LocalResearchCheckpointIssue?.prefix(280) ?? "unknown"
            throw ResourceError.rejected("third_slot_capture_failed:\(code)")
        }
        // Reject a candidate that the current engine cannot reconstruct.
        let (restored, _) = try machine.desktopStoryRestore(data)
        guard restored.currentStoryDialoguePosition == machine.currentStoryDialoguePosition else {
            throw ResourceError.rejected("third_slot_position_mismatch")
        }
        try Task.checkCancellation()
        let excerpt = machine.recentDialogueHistory.last.map { line in
            (line.speaker.isEmpty ? "" : "【" + line.speaker + "】") + line.text
        } ?? ""
        try slot.publish(data, preview: sample.thumbnail, caption: excerpt, directory: saveDirectory)
        FileHandle.standardError.write(Data("third_slot_written=\(slot.id) sha=\(data.sha256Hex)\n".utf8))
        #else
        throw ResourceError.rejected("third_only_desktop")
        #endif
    }

    func recordMacExceptionBackupSample(identity: UUID, steps: Int, sample: PrimarySaveSample) {
        guard identity == playbackIdentity, machine.phase == .waitingForEvent,
              machine.playbackStatus.steps == steps,
              lastSafeMacExceptionBackupMachine?.playbackStatus.steps == steps else { return }
        lastSafeMacExceptionBackupSample = (identity, steps, sample)
    }

    func completePrimarySave(identity: UUID, steps: Int,
                             capture: Result<PrimarySaveSample, ResourceError>) throws -> String? {
        try Task.checkCancellation()
        guard identity == playbackIdentity, steps == machine.playbackStatus.steps,
              let request = machine.primarySaveRequest else {
            throw ResourceError.rejected("player_primary_save_request_changed")
        }
        do {
            let sample: PrimarySaveSample
            if request.isMacExceptionBackup, case .failure = capture,
               let checkpoint = lastSafeMacExceptionBackupSample,
               checkpoint.identity == identity, checkpoint.steps == steps {
                sample = checkpoint.sample
                FileHandle.standardError.write(Data("player_mac_exception_backup_checkpoint_audio=1 steps=\(steps)\n".utf8))
            } else {
                sample = try capture.get()
            }
            try machine.publishPrimarySave(streamPositions: sample.streamPositions, streamPans: sample.streamPans,
                                           streamVolumes: sample.streamVolumes,
                                           streamCurrentVolumes: sample.streamCurrentVolumes,
                                           streamRepeats: sample.streamRepeats,
                                           thumbnail: sample.thumbnail)
        } catch {
            try machine.failPrimarySave(error)
        }
        let writeIssue = machine.lastSaveWriteIssue
        if let writeIssue,
           writeIssue.hasPrefix("save_committed_directory_sync_unconfirmed_errno_") ||
            writeIssue.hasPrefix("save_committed_transaction_cleanup_unconfirmed") {
            saveWriteWarning = writeIssue
        } else {
            saveWriteWarning = nil
        }
        if let writeIssue {
            FileHandle.standardError.write(Data("player_primary_save_issue=\(writeIssue) slot=\(request.name)\n".utf8))
        } else {
            let kind = request.needsThumbnail ? "player_primary_save_written" : "player_memory_checkpoint_captured"
            FileHandle.standardError.write(Data("\(kind)=\(request.name) steps=\(steps)\n".utf8))
        }
        return writeIssue
    }

    func registerSoundPlayback(_ id: UUID, channel: UInt64, source: ScriptLocation, identity: UUID) throws {
        guard identity == playbackIdentity, machine.soundPlaybackChannel == channel,
              machine.soundPlaybackRequest == source else {
            throw ResourceError.rejected("player_audio_registration_mismatch")
        }
        hostedAudioIDs[channel] = id
    }

    func pendingSoundPositionRequest() -> ScriptMachine.SoundPositionRequest? {
        machine.soundPositionRequest
    }

    func acknowledgeSoundPosition(_ position: Int32,
                                  for request: ScriptMachine.SoundPositionRequest) throws {
        try machine.acknowledgeSoundPosition(position, for: request)
    }

    func pendingSoundSeekRequest() -> ScriptMachine.SoundSeekRequest? {
        machine.soundSeekRequest
    }

    func acknowledgeSoundSeek(_ request: ScriptMachine.SoundSeekRequest) throws {
        try machine.acknowledgeSoundSeek(request)
    }

    func soundCompleted(_ id: UUID, playbackStartStep: Int, identity: UUID) {
        guard identity == playbackIdentity,
              let channel = hostedAudioIDs.first(where: { $0.value == id })?.key else { return }
        hostedAudioIDs.removeValue(forKey: channel)
        machine.acknowledgeSoundCompletion(channel: channel, playbackStartStep: playbackStartStep)
    }

    func soundControlCompleted(_ change: ScriptMachine.SoundControlChange, playbackID: UUID,
                               control: ScriptMachine.SoundControlKind, identity: UUID) {
        guard identity == playbackIdentity,
              let channel = hostedAudioIDs.first(where: { $0.value == playbackID })?.key else { return }
        _ = machine.acknowledgeSoundControlChange(change, channel: channel, kind: control)
    }

    func buttonAudio(_ source: ScriptLocation) throws -> Data {
        try Task.checkCancellation()
        if let cached = buttonAudioCache.value(for: source) { return cached }
        let data = try assets.read(source.sourceFile, limit: 1024 * 1024)
        guard source.byteOffset == 0, source.byteLength == data.count,
              data.sha256Hex == source.sourceSHA256, source.sourceSHA256 == source.rangeSHA256 else {
            throw ResourceError.rejected("player_button_audio_identity")
        }
        buttonAudioCache.insert(data, for: source, cost: data.count)
        return data
    }

    private func rasterPayload(_ source: ScriptLocation) throws -> Data {
        let data: Data
        let savePrefix = "save-slot/"
        if let embedded = machine.savedTextureBytes(source) {
            data = embedded
        } else if source.sourceFile.hasPrefix(savePrefix) {
            guard let saveDirectory else {
                throw ResourceError.rejected("save_thumbnail_directory_unavailable")
            }
            data = try saveDirectory.read(String(source.sourceFile.dropFirst(savePrefix.count)),
                                          limit: SaveEnvelope.maxFileBytes)
        } else {
            data = try assets.read(source.sourceFile)
        }
        guard data.sha256Hex == source.sourceSHA256,
              source.byteOffset >= 0, source.byteLength > 0, source.byteOffset <= data.count,
              source.byteLength <= data.count - source.byteOffset else {
            throw ResourceError.rejected("player_image_source_identity_or_range")
        }
        let payload = data.subdata(in: source.byteOffset..<(source.byteOffset + source.byteLength))
        guard payload.sha256Hex == source.rangeSHA256 else {
            throw ResourceError.rejected("player_image_range_identity")
        }
        return payload
    }

    private func loadButtonHoverMember(_ layer: ScriptMachine.StaticImageLayer, menuButtons: Set<UInt64>,
                                       confirmationButtons: [UInt64: Bool]) -> String? {
        switch layer.resource.sourceFile.lowercased().split(separator: "/").suffix(3).joined(separator: "/") {
        case "script/saveload/button_l.b" where menuButtons.contains(layer.id):
            return "戻る_on.png"
        case "script/dialog/button_yes.b" where confirmationButtons[layer.id] == true:
            return "確認_はい_on.png"
        case "script/dialog/button_no.b" where confirmationButtons[layer.id] == false:
            return "確認_いいえ_on.png"
        default:
            return nil
        }
    }

    private func staticRaster(_ source: ScriptLocation, selectedMember: Int32?, choiceHover: Bool? = nil,
                              blur: String? = nil) throws -> Raster {
        if let capture = systemCaptures[source] {
            return Raster(image: capture, isInterfaceBackgroundPreview: false)
        }
        let key = RasterKey(source: source, selectedMember: selectedMember, choiceHover: choiceHover, blur: blur)
        if let cached = rasterCache.value(for: key) { return try cached.get() }
        let payload = try rasterPayload(source)
        // Memoize unsupported recipes only after verifying the resource bytes.
        // Read, identity and decoder failures remain retryable.
        let result = Result {
            if thirdTitle, let blur, ["PNG", "DPNG"].contains(InventoryScanner.signature(payload)) {
                return try Raster(image: ThirdDesktop.filteredPNG(payload, descriptor: blur),
                                  isInterfaceBackgroundPreview: false)
            }
            if let blur, ["DPNG", "JPEG"].contains(InventoryScanner.signature(payload)) {
                let filtered = try ResourceImage.savedBlurRaster(payload, source: source, descriptor: blur)
                return Raster(image: filtered.raster.image, isInterfaceBackgroundPreview: false)
            }
            return try decodeRaster(payload, sourceFile: source.sourceFile, selectedMember: selectedMember, choiceHover: choiceHover)
        }
        let cost: Int
        switch result {
        case .success(let raster): cost = raster.image.bytesPerRow * raster.image.height
        case .failure(ResourceError.rejected(let reason)) where reason.hasPrefix("abmp_raster_")
            || reason == "choice_button_raster_recipe_missing" || reason == "theora_image_layer_playback_unsupported":
            cost = 0
        case .failure(let error):
            throw error
        }
        rasterCache.insert(result, for: key, cost: cost)
        return try result.get()
    }

    private static let titleButtonContainerDigest = "0f49b2d5f24def184da0c66b5facc9c4ee743e284fb4ef616d2fee6083ebdc77"
    private static let openingWhiteDigest = "f367f2617668806504ae0ee370797a2adf39ba5afc72b78631bc249a09dcbbee"
    private static let dialogueCursorDigest = "89f5846d3ab5b70e012456b625a27ddd9ae3146376651881b2d01082276e57e9"

    private static let openingBambooDigest = "e45b5d2102f9a311a035625a4b2448abbb86787e8e9b5835d3234c7295f27416"

    private func titleButtonLabelTexture(_ layer: ScriptMachine.StaticImageLayer) -> ScriptLocation? {
        // Interactivity ends as soon as the callback starts, but the title
        // sprites can still be drawn during a transition or in its backdrop.
        guard layer.resource.sourceSHA256 == Self.titleButtonContainerDigest else { return nil }
        return layer.boundTextureLocations[0]
    }

    private func titleHoverMark(_ container: ScriptLocation) -> CGImage? {
        let name = thirdTitle && [ThirdDesktop.titleButton, ThirdDesktop.extraButton].contains(container.sourceSHA256)
            ? "神タイトルFIX_ボタン_アニメ歯車回転.png" : "Mark.png"
        guard let member = try? recipe.member(container, name) else { return nil }
        let source = ScriptLocation(sourceFile: container.sourceFile, sourceSHA256: container.sourceSHA256,
                                    byteOffset: member.offset, byteLength: member.length,
                                    rangeSHA256: member.sha256, lineNumber: 1)
        return try? staticRaster(source, selectedMember: nil).image
    }
    private static let configurationVoiceCheckDigest = "db4cda561f0d14d721ee33960eda53b9c1840fb91cbfee8059a2ad88442edda5"

    private static let composedButtonRasterHashes: Set<String> = [
        titleButtonContainerDigest,
        configurationVoiceCheckDigest,
        "b5589cbe4ac3b1d21fa5e1ae94cdd3f8e94c3ed85080bdb7fec456ec81b492d6",
        "c2aefb35556c243767e41d161ae1e610bcef639d0b1f15f5d343e08029fbd61e",
        "030ca1235e047865d56449e19f1a2e84f9927494c328eee1a5e9ef6a6ea7549d",
        "6e3acebd1c0b2e1bb28c4c0d95c385de30fc7575bd464ebe46c34156ba96983b",
        "3d855062c122e29e105cedcc2a69320b8da35bfed7bc60fc4225d4b830f74909",
        "508b32bd4d6b346e428f85fbfe86c04a034dc7ec2670db8f687b2e8b984b085e",
        "9d5621a370cbb918d0d42c4a6cf1b7a178e3b5d2ec8ea6a89f3e6610e8481585",
        "75a550383a3f792015e602207c4be8a347124024a86230379cc5386e830d72bb",
        "36530ca22c42966814cb1c41a567f6c69fd86021ed7194023e80fcd0dfade34a",
        "c623b8529af2cffe0476d24c645b8036004c0f725e3f65925d2a4aff900d3016",
        // Config menu's fixed Button_l.b container binds its displayed states
        // through \\li; compose only the audited motion over those bound PNGs.
        "400cb4180e929809d3597d64f3264e1b12cf3dfa234683634115e7d027b9152e"
    ]

    private func buttonTextRasterIdentity(
        _ candidate: (layer: ScriptMachine.MessageTextLayer, leadingVerticalOffset: Int32)
    ) -> String {
        let runs = candidate.layer.runs.map { run -> [String: Any] in
            var row: [String: Any] = [
                "text": run.text,
                "width": run.width,
                "height": run.height,
                "colorARGB": run.colorARGB,
                "fontName": run.fontName ?? "",
                "estimatedTracking": run.estimatedTracking,
                "horizontalAdvance": run.horizontalAdvance ?? -1
            ]
            if let ruby = run.ruby {
                row["ruby"] = [
                    "text": ruby.text,
                    "fontName": ruby.fontName ?? "",
                    "width": ruby.width ?? -1,
                    "height": ruby.height ?? -1,
                    "colorARGB": ruby.colorARGB ?? 0
                ]
            }
            return row
        }
        let identity: [String: Any] = [
            "bounds": candidate.layer.canvasBounds ?? [],
            "margins": candidate.layer.surfaceMargins,
            "leadingVerticalOffset": candidate.leadingVerticalOffset,
            "runs": runs
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: identity, options: [.sortedKeys]) else {
            return Data((candidate.layer.text + ":" + String(candidate.leadingVerticalOffset)).utf8).sha256Hex
        }
        return data.sha256Hex
    }

    private func buttonTextSurfacePNG(
        _ candidate: (layer: ScriptMachine.MessageTextLayer, leadingVerticalOffset: Int32),
        textWidthLimit: Int? = nil
    ) throws -> (data: Data, notes: [String]) {
        guard let bounds = candidate.layer.canvasBounds, bounds.count == 4,
              candidate.layer.surfaceMargins.count == 2,
              candidate.layer.surfaceMargins.allSatisfy({ (0...256).contains($0) }),
              let width = Int(exactly: bounds[2] - bounds[0]),
              let height = Int(exactly: bounds[3] - bounds[1]),
              (1...4096).contains(width), (1...4096).contains(height),
              candidate.leadingVerticalOffset >= 0, candidate.leadingVerticalOffset < height else {
            throw ResourceError.rejected("player_button_text_surface_bounds")
        }
        let marginX = Int(candidate.layer.surfaceMargins[0])
        let marginY = Int(candidate.layer.surfaceMargins[1])
        let textWidth = min(width, max(1, textWidthLimit ?? width))
        let surfaceWidth = max(4, width) + 2 * marginX
        let surfaceHeight = max(4, height) + 2 * marginY
        guard surfaceWidth <= 4096, surfaceHeight <= 4096,
              let context = CGContext(data: nil, width: surfaceWidth, height: surfaceHeight,
                bitsPerComponent: 8, bytesPerRow: surfaceWidth * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ResourceError.rejected("player_button_text_surface_allocation")
        }
        // Rasterize at the script surface's full width to retain the complete label, then
        // scale it into the fitted soundmode face without changing the bound texture size.
        let text = try ResourceImage.textPreview(candidate.layer.unscaledSurface, width: width, height: height)
        context.clear(CGRect(x: 0, y: 0, width: surfaceWidth, height: surfaceHeight))
        context.draw(text.image, in: CGRect(x: marginX,
            y: surfaceHeight - marginY - height - Int(candidate.leadingVerticalOffset),
            width: textWidth, height: height))
        guard let image = context.makeImage(),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw ResourceError.rejected("player_button_text_surface_png")
        }
        return (png, text.notes)
    }

    /// Host raster candidate for the fixed album, memory, and title ABMP button layouts.
    /// Type-6 hit records are excluded; tiny anchor offsets and script text surfaces remain inferred host candidates.
    private func composedButtonRasterCandidate(_ layer: ScriptMachine.StaticImageLayer,
                                                timeOverride: Int32? = nil,
                                                memberOverride: Int32? = nil) throws -> Raster? {
        let motionTime = timeOverride ?? layer.motionElapsedTicks
        guard Self.composedButtonRasterHashes.contains(layer.resource.sourceSHA256),
              let member = memberOverride ?? layer.selectedMember, let time = motionTime,
              layer.boundRasterPreview == nil, !layer.playerNeedsTransform,
              layer.fractionalScalePercent == nil,
              !layer.hasExplicitAlignment || (layer.alignmentXPercent == 0 && layer.alignmentYPercent == 0) else {
            return nil
        }
        let titleButtonHasBoundImages = titleButtonLabelTexture(layer) != nil ||
            (machine.titleButtons[layer.id] != nil && !layer.boundTextureLocations.isEmpty)
        // Title selection buttons load route-specific CG/Memory/Sound/Back
        // sprites with `li`; the shared button container's default message
        // surface can otherwise replace every label with the Memory sprite.
        let buttonText = titleButtonHasBoundImages ? nil : machine.researchButtonTextLayer(layer.id)
        let textIdentity = buttonText.map(buttonTextRasterIdentity)
        let key = RasterKey(source: layer.resource, selectedMember: member,
                            choiceHover: nil, blur: nil, motionTime: time, objectID: layer.id,
                            buttonTextIdentity: textIdentity,
                            titleTextureBindings: titleButtonHasBoundImages ? layer.boundTextureLocations : [:])
        if let cached = rasterCache.value(for: key) { return try cached.get() }
        let result = Result {
            let payload = try rasterPayload(layer.resource)
            let fullTimeline = recipe.motionKeys(layer.resource, selectedMember: member, time: time)
            let partialTimeline = titleButtonHasBoundImages || layer.resource.sourceSHA256 == Self.configurationVoiceCheckDigest
                ? recipe.samplePartialMotion(layer.resource, selectedMember: member, time: time) : nil
            guard let keys = fullTimeline ?? partialTimeline else {
                throw ResourceError.rejected("button_motion_timeline_unavailable")
            }
            let activeTypes = keys.filter { $0.type != 0 }.map(\.type).sorted()
            guard activeTypes == [4, 6] || activeTypes == [4, 4, 6] else {
                throw ResourceError.rejected("button_motion_key_shape_unsupported")
            }
            let renderKeys = keys.filter { $0.type != 6 }
            guard let scoped = recipe.scopedTextureKeys(renderKeys), !scoped.isEmpty,
                  scoped.allSatisfy({ $0.states.isEmpty && $0.texture.type == 4 }) else {
                throw ResourceError.rejected("button_texture_scope_unsupported")
            }
            let textSlots = Set(scoped.compactMap { entry -> Int32? in
                guard let slot = entry.texture.texture_numbers?.first,
                      layer.boundTextureLocations[slot] == nil,
                      recipe.embeddedTexture(layer.resource, slot: slot)?.name.lowercased().hasPrefix("*messurface") == true else {
                    return nil
                }
                return slot
            })
            let background = scoped.filter { entry in
                guard let slot = entry.texture.texture_numbers?.first else { return false }
                return !textSlots.contains(slot)
            }
            guard !background.isEmpty else {
                throw ResourceError.rejected("button_texture_composition_no_background")
            }
            let referencedSlots = Set(scoped.compactMap { $0.texture.texture_numbers?.first })
            var boundTextures = try layer.boundTextureLocations.filter { referencedSlots.contains($0.key) && !textSlots.contains($0.key) }
                .mapValues(rasterPayload)
            var drawable = scoped
            if textSlots.count == 1, let slot = textSlots.first, let buttonText {
                // These fixed soundmode button resources carry a wider text surface than the
                // measured track face. Fit the complete label into the button without wrapping.
                let isSoundModeTrackButton = [
                    "030ca1235e047865d56449e19f1a2e84f9927494c328eee1a5e9ef6a6ea7549d", // button_l.b
                    "508b32bd4d6b346e428f85fbfe86c04a034dc7ec2670db8f687b2e8b984b085e"  // soundbutton.b
                ].contains(layer.resource.sourceSHA256)
                let textWidthLimit = isSoundModeTrackButton ? 220 : nil
                let textRaster = try buttonTextSurfacePNG(buttonText, textWidthLimit: textWidthLimit)
                boundTextures[slot] = textRaster.data
                let traceIdentity = "\(layer.id):\(textIdentity ?? "")"
                if tracedButtonTextSurfaceIdentities.insert(traceIdentity).inserted {
                    FileHandle.standardError.write(Data(
                        "player_button_text_surface_composed=1 layer=\(layer.id) source_sha256=\(layer.resource.sourceSHA256) surface_sha256=\(textRaster.data.sha256Hex) fitted_width=\(textWidthLimit.map(String.init) ?? "script") horizontal_fit=\(isSoundModeTrackButton) text_notes=\(textRaster.notes.joined(separator: ",")) leading_n_y=\(buttonText.leadingVerticalOffset)\n".utf8))
                }
            } else {
                drawable = textSlots.isEmpty ? scoped : background
            }
            let tinyAnchorCandidate = drawable.contains { entry in
                guard let slot = entry.texture.texture_numbers?.first, boundTextures[slot] == nil else { return false }
                return recipe.hasTinyAnchorOffsetCandidate(layer.resource, slot: slot)
            }
            let canvasWidth = 1024, canvasHeight = 576
            let origin = SIMD2(canvasWidth / 2, canvasHeight / 2)
            var canvas = Array(repeating: Array(repeating: SIMD4<UInt8>.zero, count: canvasWidth),
                               count: canvasHeight)
            guard try recipe.drawScopedTexturePreview(drawable, container: payload,
                boundTextures: boundTextures, origin: origin,
                hostScale: SIMD2(1, 1), anchorOverride: nil, layerOpacity: 255,
                allowTinyAnchorCandidate: tinyAnchorCandidate, canvas: &canvas) else {
                throw ResourceError.rejected("button_texture_composition_no_coverage")
            }
            var minX = canvasWidth, minY = canvasHeight, maxX = -1, maxY = -1
            for y in 0..<canvasHeight {
                for x in 0..<canvasWidth where canvas[y][x].w > 0 {
                    minX = min(minX, x); minY = min(minY, y)
                    maxX = max(maxX, x); maxY = max(maxY, y)
                }
            }
            guard minX > 0, minY > 0, maxX < canvasWidth - 1, maxY < canvasHeight - 1,
                  minX <= maxX, minY <= maxY else {
                throw ResourceError.rejected("button_texture_composition_bounds_unsupported")
            }
            let width = maxX - minX + 1, height = maxY - minY + 1
            let rgba = Data(canvas[minY...maxY].flatMap { row in
                row[minX...maxX].flatMap { [$0.x, $0.y, $0.z, $0.w] }
            })
            guard let provider = CGDataProvider(data: rgba as CFData),
                  let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue)],
                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else {
                throw ResourceError.rejected("button_texture_composition_image")
            }
            let dx = Int32(minX - origin.x), dy = Int32(minY - origin.y)
            return Raster(image: image, isInterfaceBackgroundPreview: false,
                          originOffset: SIMD2(dx, dy))
        }
        let cost: Int
        switch result {
        case .success(let raster): cost = raster.image.bytesPerRow * raster.image.height
        case .failure: cost = 0
        }
        rasterCache.insert(result, for: key, cost: cost)
        return try result.get()
    }

    private static let saveSlotFrameDigest =
        "95d1f278b398031e26ae93d5a7c40774979a79ce2012010e9708b99bc455c60d"
    private static let saveFooterButtonDigests: Set<String> = [
        "7e647f05361c5f4d828dc1c094ceb5da792c3d0f165d52fd2721ae45d775f7e4",
        "223df70710c923c12451f1e4a17681dd285147eb2e07c40d95ec26499005e62d"
    ]

    private func dialogButtonBaseRasterSource(_ layer: ScriptMachine.StaticImageLayer) -> ScriptLocation? {
        guard layer.selectedMember == 0 else { return nil }
        if Self.saveFooterButtonDigests.contains(layer.resource.sourceSHA256) {
            return layer.boundTextureLocations[0]
        }
        switch layer.resource.sourceSHA256 {
        case "400cb4180e929809d3597d64f3264e1b12cf3dfa234683634115e7d027b9152e",
             "02f7eb18b303fc76bf68c084933a8b8f18280965a91f899c16159ee704f1c7cd",
             "fbdc9326ec004de7c81fe0e38724ab16ec1564349a01543444d8773bddd35e7a",
             "fb2b39825a60370717f447cba91a1c08289c94f2d395cdf04f76020d552e3352":
            return layer.boundTextureLocations[0]
        default:
            return nil
        }
    }

    private func decodeRaster(_ payload: Data, sourceFile: String, selectedMember: Int32?, choiceHover: Bool?) throws -> Raster {
        if let choiceHover {
            let bytes = try recipe.choiceButtonPayload(payload, hovered: choiceHover)
            return Raster(image: try ResourceImage.decode(bytes).image, isInterfaceBackgroundPreview: false)
        }
        if payload.starts(with: Data("OggS".utf8)) {
            _ = try ScriptMovieHeader.theoraDimensions(payload)
            throw ResourceError.rejected("theora_image_layer_playback_unsupported")
        }
        let preview = try recipe.interfaceBackgroundPreview(payload, sourceFile: sourceFile)
        let bytes = try preview ?? recipe.staticRasterPayload(payload, sourceFile: sourceFile, selectedMember: selectedMember)
        return Raster(image: try ResourceImage.decode(bytes).image, isInterfaceBackgroundPreview: preview != nil)
    }

    private var samplesAcceleratedVisualWait: Bool {
        if skipAudioForChoiceProbe && hasActiveBoundMotion { return true }
        guard accelerated else { return false }
        #if TITLE03_DESKTOP
        if thirdTransition != nil, (try? machine.desktopTransition()) != nil { return true }
        if thirdTitle && machine.hasAdvancingImage(sourceSHA256: ThirdComposites.interlude) { return true }
        // A cut can move a background without starting any dissolve.
        if thirdTitle && thirdInsideStory && ThirdDesktop.check == "journey" { return true }
        #endif
        if machine.executedSteps == 0,
           restoredDisplay != nil || machine.staticImageLayers.contains(where: { $0.opacity > 0 }) { return true }
        if restoredDisplay != nil, machine.savedCaptureFade != nil { return true }
        let pendingOpacity = cutinSource == nil ? [] : machine.pendingOpacityImages
        guard !pendingOpacity.isEmpty || machine.hasAdvancingImage(sourceSHA256: Self.whiteFlashDigest) ||
            machine.hasAdvancingImage(sourceSHA256: Self.regularFlashDigest) ||
            machine.hasAdvancingImage(sourceSHA256: Self.layeredFlashDigest) ||
            machine.hasAdvancingImage(sourceSHA256: Self.additiveFlashDigest) else { return false }
        return machine.staticImageLayers.contains { layer in
            (layer.motionIsAdvancing && sampleWhiteFlash(layer) != nil) ||
                (cutinSource != nil && pendingOpacity.contains(layer.id) &&
                 layer.resource.sourceSHA256 == PlayerCutinSource.sha256)
        }
    }

    // Starting a decoder or composing the first rotated background can take
    // longer than the motion itself. Start that clock at first presentation.
    // Subsequent frames still include the cost of rendering in elapsed time.
    private func presentWaitFrame(from start: Double?,
            present: @MainActor @Sendable (PlayerState) -> Void) async -> Double? {
        thirdMotionOnset = false
        let frame = playbackSnapshot()
        let begins = thirdTitle && start != nil && thirdMotionOnset
        await present(frame)
        return begins ? ProcessInfo.processInfo.systemUptime : start
    }

    private func waitTicks(_ remaining: Int32, sampleAccelerated: Bool = false,
                           frameStart: Double? = nil) async throws -> Int32 {
        let ticks = min(remaining, machine.ticksUntilTimer ?? remaining)
        guard !accelerated else {
            #if TITLE03_DESKTOP
            if sampleAccelerated, thirdTransition != nil, let phase = try machine.desktopTransition() {
                // Sample quarter points during accelerated checks. Never
                // advance past the script's next wait or timer boundary.
                return min(ticks, max(1, phase.duration / 4), phase.duration - phase.elapsed)
            }
            if sampleAccelerated, thirdTitle, machine.hasAdvancingImage(sourceSHA256: ThirdComposites.interlude) {
                return min(ticks, 250)
            }
            if sampleAccelerated, thirdTitle && thirdInsideStory && ThirdDesktop.check == "journey" {
                let endpoint = machine.ticksUntilPlacementEndpoint ?? ticks
                return min(ticks, max(1, endpoint), 75)
            }
            #endif
            return sampleAccelerated ? min(16, ticks) : ticks
        }
        // Publish the known destination even when the enclosing script wait is longer.
        let opacityTicks = machine.ticksUntilOpacityEndpoint.map { min(16, $0) } ?? ticks
        let placementEndpoint = machine.ticksUntilPlacementEndpoint ?? ticks
        let placementTicks = machine.hasSampledPlacementTransition ? min(16, placementEndpoint) : placementEndpoint
        let motionTicks = frameStart != nil || hasActiveBoundMotion ? 16 : ticks
        let savedFadeTicks = machine.savedCaptureFade == nil ? ticks : 16
        let inputTicks = Self.startupWaitCanBeSkipped(machine.playbackStatus.currentLocation) ? 32 : ticks
        let frameTicks = min(ticks, placementTicks, opacityTicks, motionTicks, savedFadeTicks, inputTicks)
        if let frameStart {
            // The audited visual waits include time spent composing the frame.
            // Keep the wait bounded by the current script wait and timer.
            let remainingSleep = Double(frameTicks) / 1000 -
                (ProcessInfo.processInfo.systemUptime - frameStart)
            if remainingSleep > 0 {
                try await Task.sleep(for: .seconds(remainingSleep), tolerance: thirdTitle ? .milliseconds(1) : nil)
            }
            try Task.checkCancellation()
            let elapsed = (ProcessInfo.processInfo.systemUptime - frameStart) * 1000
            return Int32(min(Double(ticks), max(Double(frameTicks), elapsed.rounded())))
        }
        try await Task.sleep(for: .milliseconds(Int64(frameTicks)))
        return frameTicks
    }
}

struct PlayerLaunch: Sendable {
    static let homebrewDecoder = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")

    static func isDecoder(_ url: URL) -> Bool {
        url.lastPathComponent == "ffmpeg" &&
            (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true &&
            FileManager.default.isExecutableFile(atPath: url.path)
    }

    let assets: URL
    let replay: URL
    let game: URL
    let ffmpeg: URL
    let saveURL: URL?
    let resourceProvider: URL?
    let startAtTitle: Bool
    let advanceToDialogue: Bool
    let checkWindowView: Bool
    struct DialogueLogProbe: Sendable {
        enum Action: String, Sendable { case confirm, cancel, close }
        enum Navigation: Sendable { case pages(Int), wheel(Int32), drag(Int32) }
        let clicks: Int
        let checkpoint: String
        let action: Action
        let navigation: Navigation?
    }
    let dialogueLogProbe: DialogueLogProbe?
    let checkDialogueLoad: Bool
    let checkDialogueLoadStartupFailure: Bool
    let checkDialogueSaveWrite: Bool
    let checkMacExceptionBackup: Bool
    let checkQuickSave: Bool
    let checkQuickLoadConfirmation: Bool?
    let checkStartupBackupResponse: Bool?
    let checkTitleQuitResponse: Bool?
    enum WindowCloseProbe: String, Sendable {
        case title
        case prompt
        case failedRecovery = "failed-recovery"
    }
    let checkWindowClose: WindowCloseProbe?
    let checkApplicationQuit: WindowCloseProbe?
    let recoverAutosaveSlot: String?
    let checkAutosaveRecoveryResponse: Bool?
    let checkDialogueSaveOverwrite: Bool
    let checkTimedWaitSaveWrite: Bool
    let timedWaitSourceSlot: String?
    let checkDialogueSaveWriteClickCount: Int
    let checkCutinLoad: Bool
    let advanceToOpacity: Bool
    let checkAudioResume: Bool
    let advanceToChoice: Bool
    let checkChoiceCount: Int
    let checkChoiceTimer: Bool
    let openLoadMenu: Bool
    let checkLoadPage: Bool
    let checkLoadCancel: Bool
    let checkLoadEscape: Bool
    let checkLoadConfirmationSlot: String?
    let checkDialogueLoadUnavailableSlot: Bool
    let checkExperimentalSaveAdoption: Bool
    let checkDialogueSaveAdoption: Bool
    let researchLabelReadStatus: Bool
    let continueAfterSaveAdoptionClicks: Int
    let expectedLoadRecoveryCause: String?
    var checkLoadRecovery: Bool { expectedLoadRecoveryCause != nil }
    let replayRoute: Bool
    let realtimeRoute: Bool

    init?(arguments launchArguments: [String]) {
        var arguments = launchArguments
        let autosaveOptions = arguments.indices.filter { arguments[$0] == "--recover-autosave" }
        guard autosaveOptions.count <= 1 else { return nil }
        if let index = autosaveOptions.first {
            guard index + 1 < arguments.count, ScriptMachine.isPrimaryAutosaveSlotName(arguments[index + 1]) else { return nil }
            recoverAutosaveSlot = arguments[index + 1]
            arguments.removeSubrange(index...index + 1)
        } else {
            recoverAutosaveSlot = nil
        }
        let autosaveCheckPrefix = "--check-autosave-recovery="
        if let option = arguments.last, option.hasPrefix(autosaveCheckPrefix) {
            let answer = String(option.dropFirst(autosaveCheckPrefix.count))
            guard recoverAutosaveSlot != nil, ["yes", "no"].contains(answer) else { return nil }
            checkAutosaveRecoveryResponse = answer == "yes"
            arguments.removeLast()
        } else {
            checkAutosaveRecoveryResponse = nil
        }
        let labelReadOptions = arguments.filter { $0 == "--research-label-read-status" }
        guard labelReadOptions.count <= 1 else { return nil }
        researchLabelReadStatus = !labelReadOptions.isEmpty
        let macExceptionBackupOptions = arguments.filter { $0 == "--check-mac-exception-backup" }
        guard macExceptionBackupOptions.count <= 1 else { return nil }
        checkMacExceptionBackup = !macExceptionBackupOptions.isEmpty
        let saveWriteClickPrefix = "--check-dialogue-save-write-clicks="
        let saveWriteClickOptions = arguments.filter { $0.hasPrefix(saveWriteClickPrefix) }
        guard saveWriteClickOptions.count <= 1 else { return nil }
        let saveWriteClickCount: Int
        if let option = saveWriteClickOptions.first {
            guard let value = Int(option.dropFirst(saveWriteClickPrefix.count)), (0...64).contains(value) else {
                return nil
            }
            saveWriteClickCount = value
        } else {
            saveWriteClickCount = 0
        }
        let rejectDialogueSave = arguments.last?.hasPrefix("--check-dialogue-save-rejection=") == true
        let checkDialogueLoadFormalRestore =
            arguments.last?.hasPrefix("--check-dialogue-load-formal-restore=") == true
        checkDialogueLoadUnavailableSlot =
            arguments.last?.hasPrefix("--check-dialogue-load-unavailable-slot=") == true
        checkDialogueSaveOverwrite = arguments.last?.hasPrefix("--check-dialogue-save-overwrite=") == true
        checkDialogueSaveWrite = arguments.last?.hasPrefix("--check-dialogue-save-write=") == true ||
            checkDialogueSaveOverwrite
        checkQuickSave = arguments.last == "--check-quick-save"
        switch arguments.last {
        case "--check-quick-load": checkQuickLoadConfirmation = true
        case "--check-quick-load-cancel": checkQuickLoadConfirmation = false
        default: checkQuickLoadConfirmation = nil
        }
        checkTimedWaitSaveWrite = arguments.contains("--check-dialogue-save-at-timed-wait")
        guard !checkTimedWaitSaveWrite || checkDialogueSaveWrite else { return nil }
        let timedWaitSourcePrefix = "--check-timed-wait-source-slot="
        let timedWaitSources = arguments.filter { $0.hasPrefix(timedWaitSourcePrefix) }
        guard timedWaitSources.count <= 1 else { return nil }
        if let option = timedWaitSources.first {
            let slot = String(option.dropFirst(timedWaitSourcePrefix.count))
            guard checkTimedWaitSaveWrite, (try? SafeDirectory.components(slot))?.count == 1 else { return nil }
            timedWaitSourceSlot = slot
        } else {
            timedWaitSourceSlot = nil
        }
        guard saveWriteClickOptions.isEmpty || checkDialogueSaveWrite else { return nil }
        checkDialogueSaveWriteClickCount = saveWriteClickCount
        checkDialogueSaveAdoption = rejectDialogueSave ||
            arguments.last?.hasPrefix("--check-dialogue-save-adoption=") == true
        let startupBackupPrefix = "--check-startup-backup="
        if let option = arguments.last, option.hasPrefix(startupBackupPrefix) {
            let answer = String(option.dropFirst(startupBackupPrefix.count))
            guard ["yes", "no"].contains(answer) else { return nil }
            checkStartupBackupResponse = answer == "yes"
        } else {
            checkStartupBackupResponse = nil
        }
        let titleQuitPrefix = "--check-title-quit="
        if let option = arguments.last, option.hasPrefix(titleQuitPrefix) {
            let answer = String(option.dropFirst(titleQuitPrefix.count))
            guard ["yes", "no"].contains(answer) else { return nil }
            checkTitleQuitResponse = answer == "yes"
        } else {
            checkTitleQuitResponse = nil
        }
        let windowClosePrefix = "--check-window-close="
        if let option = arguments.last, option.hasPrefix(windowClosePrefix) {
            let stage = String(option.dropFirst(windowClosePrefix.count))
            guard let probe = WindowCloseProbe(rawValue: stage) else { return nil }
            checkWindowClose = probe
        } else {
            checkWindowClose = nil
        }
        let applicationQuitPrefix = "--check-application-quit="
        if let option = arguments.last, option.hasPrefix(applicationQuitPrefix) {
            guard let probe = WindowCloseProbe(rawValue: String(option.dropFirst(applicationQuitPrefix.count))) else { return nil }
            checkApplicationQuit = probe
        } else {
            checkApplicationQuit = nil
        }
        let continueClicksPrefix = "--continue-after-save-adoption-clicks="
        let continueClicksOptions = arguments.filter { $0.hasPrefix(continueClicksPrefix) }
        guard continueClicksOptions.count <= 1 else { return nil }
        if arguments.contains("--continue-after-save-adoption") && !continueClicksOptions.isEmpty { return nil }
        if arguments.contains("--continue-after-save-adoption") {
            continueAfterSaveAdoptionClicks = 1
        } else if let option = continueClicksOptions.first {
            guard let value = Int(option.dropFirst(continueClicksPrefix.count)), (1...16).contains(value) else {
                return nil
            }
            continueAfterSaveAdoptionClicks = value
        } else {
            continueAfterSaveAdoptionClicks = 0
        }
        guard continueAfterSaveAdoptionClicks == 0 || checkDialogueSaveAdoption ||
              checkStartupBackupResponse == true || checkAutosaveRecoveryResponse == true else { return nil }
        checkExperimentalSaveAdoption = checkDialogueSaveAdoption ||
            arguments.last?.hasPrefix("--check-experimental-save-adoption=") == true
        checkWindowView = arguments.last == "--check-window-view"
        let logProbePrefix = "--check-dialogue-log="
        if let option = arguments.last, option.hasPrefix(logProbePrefix) {
            let fields = option.dropFirst(logProbePrefix.count).split(separator: ",", omittingEmptySubsequences: false)
            guard (3...4).contains(fields.count), let clicks = Int(fields[0]), (1...64).contains(clicks),
                  (try? SafeDirectory.components(String(fields[1])))?.count == 1,
                  let action = DialogueLogProbe.Action(rawValue: String(fields[2])) else { return nil }
            let navigation: DialogueLogProbe.Navigation?
            let navigationField = fields.count == 4 ? fields[3] : "0"
            if navigationField.hasPrefix("wheel:") {
                let limit = ScriptMachine.maximumDialogueLogWheelDelta
                guard let delta = Int32(navigationField.dropFirst("wheel:".count)),
                      delta != 0, (-limit...limit).contains(delta) else { return nil }
                navigation = .wheel(delta)
            } else if navigationField.hasPrefix("drag:") {
                guard let y = Int32(navigationField.dropFirst("drag:".count)), (0..<720).contains(y) else { return nil }
                navigation = .drag(y)
            } else {
                guard let pages = Int(navigationField), (0...32).contains(pages) else { return nil }
                navigation = pages > 0 ? .pages(pages) : nil
            }
            dialogueLogProbe = .init(clicks: clicks, checkpoint: String(fields[1]), action: action, navigation: navigation)
        } else {
            dialogueLogProbe = nil
        }
        checkDialogueLoadStartupFailure = arguments.last == "--check-dialogue-load-startup-failure"
        checkCutinLoad = arguments.last == "--check-cutin-load"
        checkDialogueLoad = checkDialogueSaveAdoption || checkCutinLoad || checkDialogueLoadStartupFailure ||
            checkDialogueLoadFormalRestore || checkDialogueLoadUnavailableSlot ||
            arguments.last == "--check-dialogue-load" ||
            arguments.last?.hasPrefix("--check-dialogue-load-recovery=") == true
        advanceToDialogue = checkMacExceptionBackup || checkDialogueLoad || checkDialogueSaveWrite || checkQuickSave ||
            checkQuickLoadConfirmation != nil || checkWindowView || dialogueLogProbe != nil || arguments.last == "--advance-to-dialogue"
        advanceToOpacity = arguments.last == "--advance-to-opacity"
        checkAudioResume = arguments.last == "--check-audio-resume"
        switch arguments.last {
        case "--check-first-choice", "--check-choice-timer": checkChoiceCount = 1
        case "--check-second-choice": checkChoiceCount = 2
        case let option? where option.hasPrefix("--check-choices="):
            guard let count = Int(option.dropFirst("--check-choices=".count)),
                  (1...64).contains(count) else { return nil }
            checkChoiceCount = count
        default:
            checkChoiceCount = 0
        }
        checkChoiceTimer = arguments.last == "--check-choice-timer"
        advanceToChoice = checkChoiceTimer || checkChoiceCount > 0 || arguments.last == "--advance-to-choice"
        checkLoadPage = arguments.last == "--check-load-page"
        checkLoadEscape = arguments.last == "--check-load-escape"
        checkLoadCancel = checkLoadEscape || arguments.last == "--check-load-cancel"
        let confirmationPrefix: String
        if rejectDialogueSave {
            confirmationPrefix = "--check-dialogue-save-rejection="
            expectedLoadRecoveryCause = "saved_stream_seek_at_or_past_end"
        } else if checkDialogueSaveWrite {
            confirmationPrefix = checkDialogueSaveOverwrite
                ? "--check-dialogue-save-overwrite=" : "--check-dialogue-save-write="
            expectedLoadRecoveryCause = nil
        } else if checkExperimentalSaveAdoption {
            confirmationPrefix = checkDialogueSaveAdoption ? "--check-dialogue-save-adoption=" : "--check-experimental-save-adoption="
            expectedLoadRecoveryCause = nil
        } else if arguments.last?.hasPrefix("--check-load-version-mismatch=") == true {
            confirmationPrefix = "--check-load-version-mismatch="
            expectedLoadRecoveryCause = "save_reader_line_buffer_differs"
        } else if arguments.last?.hasPrefix("--check-load-recovery=") == true {
            confirmationPrefix = "--check-load-recovery="
            expectedLoadRecoveryCause = "save_restore_execution_state_unsupported"
        } else if checkDialogueLoadFormalRestore {
            confirmationPrefix = "--check-dialogue-load-formal-restore="
            expectedLoadRecoveryCause = "save_restore_execution_state_unsupported"
        } else if checkDialogueLoadUnavailableSlot {
            confirmationPrefix = "--check-dialogue-load-unavailable-slot="
            expectedLoadRecoveryCause = nil
        } else {
            confirmationPrefix = checkDialogueLoad ? "--check-dialogue-load-recovery=" : "--check-load-confirmation="
            expectedLoadRecoveryCause = nil
        }
        if let option = arguments.last, option.hasPrefix(confirmationPrefix) {
            let slot = String(option.dropFirst(confirmationPrefix.count))
            guard (try? SafeDirectory.components(slot))?.count == 1 else { return nil }
            checkLoadConfirmationSlot = slot
        } else {
            checkLoadConfirmationSlot = nil
        }
        openLoadMenu = timedWaitSourceSlot != nil || checkLoadCancel || checkLoadPage ||
            (!checkDialogueLoad && !checkDialogueSaveWrite && checkLoadConfirmationSlot != nil) ||
            arguments.last == "--open-load-menu"
        realtimeRoute = arguments.last == "--replay-route-realtime"
        replayRoute = realtimeRoute || arguments.last == "--replay-route"
        let startAtTitleOption = replayRoute || advanceToChoice || advanceToDialogue || advanceToOpacity ||
            checkAudioResume || checkDialogueLoad || checkMacExceptionBackup || arguments.last == "--start-at-title"
        if recoverAutosaveSlot != nil {
            if replayRoute {
                guard checkAutosaveRecoveryResponse == true, continueAfterSaveAdoptionClicks == 0 else { return nil }
            } else {
                guard !startAtTitleOption, !openLoadMenu, checkStartupBackupResponse == nil,
                      checkTitleQuitResponse == nil else { return nil }
            }
        }
        startAtTitle = startAtTitleOption || recoverAutosaveSlot != nil
        let pathArguments = arguments.filter {
            $0 != "--continue-after-save-adoption" && !$0.hasPrefix(continueClicksPrefix) &&
                !$0.hasPrefix(saveWriteClickPrefix) && $0 != "--check-dialogue-save-at-timed-wait" &&
                !$0.hasPrefix(timedWaitSourcePrefix) && $0 != "--research-label-read-status" &&
                !$0.hasPrefix(startupBackupPrefix) && !$0.hasPrefix(titleQuitPrefix) && !$0.hasPrefix(windowClosePrefix) &&
                !$0.hasPrefix(applicationQuitPrefix)
        }
        let pathPairs = startAtTitleOption || openLoadMenu ? Array(pathArguments.dropLast()) : pathArguments
        guard (6...12).contains(pathPairs.count), pathPairs.count.isMultiple(of: 2) else { return nil }
        let supportedPaths = Set(["--assets-dir", "--replay-dir", "--game-dir", "--ffmpeg", "--save-dir", "--resource-provider"])
        var paths: [String: URL] = [:]
        for index in stride(from: 0, to: pathPairs.count, by: 2) {
            guard supportedPaths.contains(pathPairs[index]), pathPairs[index + 1].hasPrefix("/"),
                  paths[pathPairs[index]] == nil else { return nil }
            paths[pathPairs[index]] = URL(fileURLWithPath: pathPairs[index + 1])
        }
        guard !(checkDialogueSaveWrite || checkQuickSave || checkQuickLoadConfirmation != nil || checkMacExceptionBackup ||
                checkStartupBackupResponse != nil || recoverAutosaveSlot != nil) || paths["--save-dir"] != nil else { return nil }
        let ffmpeg = paths["--ffmpeg"] ?? Self.homebrewDecoder
        guard let assets = paths["--assets-dir"], let replay = paths["--replay-dir"],
              let game = paths["--game-dir"], Self.isDecoder(ffmpeg) else { return nil }
        self.assets = assets
        self.replay = replay
        self.game = game
        self.ffmpeg = ffmpeg
        saveURL = paths["--save-dir"]
        resourceProvider = paths["--resource-provider"]
        if let resourceProvider, !FileManager.default.isExecutableFile(atPath: resourceProvider.path) { return nil }
    }
}

struct PlayerWindow: View {
    var launch: PlayerLaunch? = nil
    let applicationExit: PlayerApplicationExit
    @AppStorage("player.masterVolume") private var masterVolume: Double = 1
    @AppStorage("player.isMuted") private var isMuted = false
    @State private var showingDiagnostics = false
    private struct ReplayConfiguration {
        let assets: SafeDirectory
        let replay: URL
        let game: URL
        let ffmpeg: URL
        let resolvedDecoder: URL
        let saveURL: URL?
    }
    @State private var currentReplay: ReplayConfiguration?
    @State private var failedReplay: ReplayConfiguration?
    @State private var saveImportIssues: [String] = []
    @AppStorage("player.lastLaunchPaths") private var lastLaunchPaths: Data = Data()
    @State private var launched = false
    @State private var thirdCheckFinishing = false
    @State private var thirdShelf: ThirdShelf?
    @State private var thirdPage = 0
    @State private var thirdNotice: String?
    @State private var thirdTestStage = 0
    @State private var thirdClickWaits = 0
    @State private var thirdLastClickStep: Int?
    @State private var thirdMusicStage = 0
    @State private var thirdExtraPage = 0
    @State private var thirdMusicFirst: String?
    @State private var thirdMusicVolume: Int32?
    @State private var thirdRevealTapped = false
    @State private var thirdWheelTime: TimeInterval = 0
    @State private var thirdWheelEvent: TimeInterval = 0
    @State private var thirdWheelDelta: Int32 = 0
    @State private var thirdControlHeld = false
    @State private var thirdKeySelection: UInt64?
    @State private var startedFromLaunch = false
    @State private var namedAutosaveRouteAdopted = false
    @State private var requestedLaunchAutosave = false
    @State private var reportedRouteReturn = false
    @State private var startedDialogueLoadProbe = false
    @State private var startedDialogueLogProbe = false
    @State private var pendingLogWheel: Int32 = 0
    @State private var pendingLogDrag: Int32?
    @State private var titlePointerOnRight: Bool?
    @State private var launchClicks = 0
    @State private var observedOpacity = false
    @State private var loggedLayerIssues: Set<String> = []
    @State private var loggedLayerTraceSteps: Set<Int> = []
    @State private var loggedCenterTextAlphas: Set<UInt8> = []
    @State private var choiceCursor = 0
    @State private var session: PlayerSession?
    @State private var history: [ScriptMachine.DialogueHistoryLine] = []
    @State private var showingHistory = false
    @State private var work: Task<Void, Never>?
    @State private var idleVisuals: Task<Void, Never>?
    @State private var workID: UUID?
    @State private var runningIdleTimer = false
    @State private var choiceDuringTimer: (handle: UInt64, index: Int32)?
    @State private var inputDuringIdleTimer: PlayerSession.Input?
    @State private var acceptsTimedWindowControl = false
    @State private var pendingWindowControlDuringTimedWait: PlayerSession.Input?
    @State private var timedWaitSaveProbeTriggered = false
    @State private var dialogueSaveProbeCompleted = false
    @State private var state: PlayerState?
    @State private var issue: String?
    @State private var hoveredButton: UInt64?
    @State private var canvasPointer: CGPoint?
    @State private var soundBarSliderDrafts: [UInt64: Double] = [:]
    @FocusState private var loadMenuFocused: Bool
    @State private var buttonAudioTask: Task<Void, Never>?
    @State private var buttonAudioPlayer: AVAudioPlayer?
    @State private var buttonAudioCompletion: PlayerAudioCompletion?
    @State private var video: AVPlayer?
    @State private var cutinVideo: AVPlayer?
    @State private var cutinPausedForLoad = false
    @State private var cutinObservedOpacity: UInt8?
    @State private var cutinMovie: PlayerMovie?
    @State private var cutinIdentity: String?
    @State private var cutinWork: Task<Void, Never>?
    @State private var cutinStatus: NSKeyValueObservation?
    @State private var cutinFailure: String?
    @State private var videoPaused = false
    @State private var pendingMovieCompletion: Int32?
    @State private var videoStatus: NSKeyValueObservation?
    @State private var displayedPlaybackIdentity: UUID?
    @State private var audio: [UInt64: AVAudioPlayer] = [:]
    @State private var audioSources: [UInt64: ScriptLocation] = [:]
    @State private var audioPlaybackSteps: [UInt64: Int] = [:]
    @State private var audioCompletions: [UInt64: PlayerAudioCompletion] = [:]
    @State private var audioGains: [UInt64: Float] = [:]
    @State private var busLevels: [Int32: Int32] = [:]
    @State private var channelTypes: [UInt64: Int32] = [:]
    @State private var buttonGain: Float = 1
    private enum SoundControl: Hashable { case volume, pan }
    private struct SoundFade: Hashable {
        let channel: UInt64
        let control: SoundControl
    }
    private struct RunningSoundFade {
        let change: ScriptMachine.SoundControlChange
        let playbackStep: Int?
        let task: Task<Void, Never>
        let issuedAt: ContinuousClock.Instant
        let delayedVolumeBaselineGain: Float?
        var delayedControlStarted = false
    }
    @State private var soundFades: [SoundFade: RunningSoundFade] = [:]

    private var playerMenuContext: PlayerMenuContext {
        var titleItems: [PlayerMenuItem] = []
        var playbackItems: [PlayerMenuItem] = []
        var loadPages: [PlayerMenuItem] = []
        if thirdShelf != nil {
            playbackItems.append(.init(id: "player.thirdShelfBack", title: "返回游戏", enabled: true) {
                thirdShelf = nil
            })
            return .init(titleItems: [], playbackItems: playbackItems, loadPages: [])
        }
        if let frame = state {
            if let start = frame.titleStartButton {
                titleItems.append(.init(id: "player.start", title: "开始游戏", enabled: work == nil) {
                    playButtonAudio(frame.buttonSounds[start]?[1])
                    send(.start)
                })
            }
            let buttons = frame.titleButtons.sorted { $0.value < $1.value }
            for (handle, index) in buttons where handle != frame.titleStartButton {
                guard let label = frame.titleButtonLabels[handle] else { continue }
                titleItems.append(.init(id: "player.titleMenu.item.\(index)", title: label,
                                        enabled: work == nil || runningIdleTimer) {
                    let bounds = frame.layers.first { $0.id == handle }?.bounds
                    let x = Int32(clamping: Int((bounds?.midX ?? 0).rounded()))
                    let y = Int32(clamping: Int((bounds?.midY ?? 0).rounded()))
                    traceDisplayConfigurationEvent("player_title_menu_selection=\(label) index:\(index) pointer:\(x),\(y)")
                    playButtonAudio(frame.buttonSounds[handle]?[1])
                    send(.canvasClick(x: x, y: y, titleButton: index))
                })
            }
            if let handle = frame.windowSaveButton {
                playbackItems.append(.init(id: "player.windowSaveButton", title: "保存存档", enabled: work == nil) {
                    sendWindowTask(.save, handle: handle, from: frame)
                })
            }
            if let handle = frame.windowLoadButton {
                playbackItems.append(.init(id: "player.windowLoadButton", title: "读取存档", enabled: work == nil) {
                    sendWindowTask(.load, handle: handle, from: frame)
                })
            }
            if !frame.dialogueWindowHidden, !frame.isSystemLoadFrame {
                for layer in frame.layers where layer.isUpperDialogueMenu && layer.opacity > 0 {
                    if layer.isUpperScreenToggle {
                        playbackItems.append(.init(id: "player.upperScreenToggle",
                                                   title: "窗口与全屏切换", enabled: work == nil) {
                            NSApp.keyWindow?.toggleFullScreen(nil)
                        })
                    } else if let target = frame.stopCallbackButtons[layer.id], target.array == "uppermenu_button",
                              (0...1).contains(target.index) {
                        let title = target.index == 0 ? "退出游戏" : "返回标题"
                        playbackItems.append(.init(id: "player.upperMenu.\(target.index)",
                                                   title: title, enabled: work == nil) {
                            playButtonAudio(frame.buttonSounds[layer.id]?[1])
                            send(.scriptButtonClick(x: Int32(layer.bounds.midX), y: Int32(layer.bounds.midY),
                                                    array: target.array, index: target.index))
                        })
                    }
                }
            }
            if frame.dialogueFastForwardActive {
                playbackItems.append(.init(id: "player.stopFastForward", title: "停止快进", enabled: true) {
                    Task { await session?.stopDialogueFastForward() }
                })
            }
            if frame.isSystemLoadFrame, !frame.isWaitingForLoadConfirmation {
                if let cancel = frame.layers.first(where: { frame.loadCancelButton == $0.id }) {
                    playbackItems.append(.init(id: "player.load.back", title: "返回标题", enabled: work == nil) {
                        playButtonAudio(frame.buttonSounds[cancel.id]?[1])
                        send(.loadMenuButton(cancel.id, x: Int32(cancel.bounds.midX), y: Int32(cancel.bounds.midY)))
                    })
                }
                loadPages = frame.loadPageIndices.sorted { ($0.value, $0.key) < ($1.value, $1.key) }.compactMap { page in
                    let point = frame.layers.first(where: { $0.id == page.key }).map {
                        CGPoint(x: $0.bounds.midX, y: $0.bounds.midY)
                    } ?? frame.loadPageButtonPoints[page.key]
                    guard let point else { return nil }
                    return .init(id: "player.load.page.\(page.value)", title: "第 \(Int64(page.value) + 1) 页",
                                 enabled: work == nil, isSelected: frame.checkedLoadPageButtons.contains(page.key)) {
                        playButtonAudio(frame.buttonSounds[page.key]?[1])
                        send(.loadMenuButton(page.key, x: Int32(point.x), y: Int32(point.y)))
                    }
                }
            }
        }
        playbackItems.append(.init(id: "player.history", title: "对话记录",
                                   enabled: work == nil && session != nil && video == nil, perform: openHistory))
        if let video {
            playbackItems.append(.init(id: "player.movie", title: videoPaused ? "继续影片" : "暂停影片", enabled: true) {
                if videoPaused { video.play() } else { video.pause() }
                videoPaused.toggle()
            })
        }
        playbackItems.append(.init(id: "player.diagnostics", title: "运行诊断", enabled: state != nil) {
            showingDiagnostics = true
        })
        if !ThirdDesktop.bundled {
            playbackItems.append(.init(id: "player.stop", title: "停止试玩",
                                       enabled: work != nil || session != nil, perform: stopSession))
        }
        return .init(titleItems: titleItems, playbackItems: playbackItems, loadPages: loadPages)
    }

    var body: some View {
        VStack(spacing: 8) {
            if session == nil && !ThirdDesktop.bundled {
                Text("万華鏡").font(.largeTitle)
                Text("原生试玩 · 开发中").foregroundStyle(.secondary)
                if launch == nil, !lastLaunchPaths.isEmpty {
                    Button("打开上次试玩配置", action: reopenLastReplay)
                        .disabled(work != nil)
                }
                Menu("载入本地回放配置") {
                    Button("选择回放配置…") { chooseReplay() }
                    Button("选择回放配置及存档读写目录…") { chooseReplay(includeSaves: true) }
                }
                .disabled(work != nil)
            }
            if state == nil, work != nil {
                ProgressView("正在载入游戏…")
                    .controlSize(.small)
            }
            if let state {
                let result = state.status
                if video != nil || cutinVideo != nil || !state.layers.isEmpty || state.messageLayers.contains(where: { $0.canvasBounds != nil }) {
                    // The movie placement profile treats the third operand as its layer priority.
                    let movieOrder: (Int32, UInt64)? = video != nil
                        ? state.movieRequest?.placement.last.map { ($0, 0) }
                        : (cutinVideo == nil ? nil : state.cutin.map { ($0.priority, $0.id) })
                    GeometryReader { canvasGeometry in
                        let bounds = PlayerViewport(canvasGeometry.size).canvasBounds
                        sceneCanvas(state) { priority, id in
                            movieOrder.map { (priority, id) < $0 } ?? true
                        }
                        .frame(width: bounds.width, height: bounds.height)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(maxHeight: .infinity)
                    .layoutPriority(1)
                    .background(.black)
                    .background {
                        if state.isDialogueLogFrame || state.dialogueWindowHidden || state.dialogueAutoActive ||
                            state.dialogueFastForwardActive || (ThirdDesktop.bundled && (state.windowViewButton != nil || thirdControlHeld)) {
                            let dragTarget = state.dialogueLogScrollbar.flatMap { bar -> PlayerCanvasPointerInput.DragTarget? in
                                guard !bar.locked, bar.maximum > 0 else { return nil }
                                let track = CGRect(x: Int(bar.x), y: Int(bar.y),
                                    width: Int(ScriptMachine.DialogueLogScrollbar.trackWidth),
                                    height: Int(ScriptMachine.DialogueLogScrollbar.trackHeight))
                                guard let thumb = state.layers.first(where: { $0.id == PlayerLayer.logScrollbarThumbID }) else { return nil }
                                return .init(track: track, thumb: thumb.bounds)
                            }
                            PlayerCanvasPointerInput(dragTarget: dragTarget,
                                onWheel: state.isDialogueLogFrame ? { send(.scrollDialogueLog($0)) } :
                                    (ThirdDesktop.bundled ? { thirdWheel($0, frame: state) } : nil),
                                onDrag: state.isDialogueLogFrame ? { send(.dragDialogueLogScrollbar($0)) } : nil,
                                onRestoreDialogue: (state.dialogueWindowHidden || state.dialogueAutoActive) && !state.isSystemLoadFrame
                                    ? { send(.restoreDialogueWindow) } : (ThirdDesktop.bundled && state.windowViewButton != nil
                                        ? { toggleThirdText(state) } : nil),
                                stopFastForwardTarget: state.layers.first(where: { $0.isFastForwardButton })?.bounds,
                                onStopFastForward: state.dialogueFastForwardActive
                                    ? { Task { await session?.stopDialogueFastForward() } } : nil,
                                onControl: ThirdDesktop.bundled && ThirdDesktop.check == nil
                                    ? { handleThirdControl($0) } : nil)
                                    .allowsHitTesting(false)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if let video, let request = state.movieRequest, request.size.0 > 0, request.size.1 > 0 {
                            canvasVideo(video, bounds: CGRect(
                                x: CGFloat(request.placement[0]), y: CGFloat(request.placement[1]),
                                width: CGFloat(request.size.0), height: CGFloat(request.size.1)))
                        } else if !state.isSystemLoadFrame, let cutinVideo, let cutin = state.cutin {
                            canvasVideo(cutinVideo, bounds: cutin.bounds, opacity: Double(cutin.opacity) / 255, traceCutin: launch != nil)
                        }
                    }
                    .overlay {
                        if let movieOrder {
                            sceneCanvas(state) { ($0, $1) >= movieOrder }
                                .allowsHitTesting(false)
                        }
                    }
                    .clipped()
                    .overlay {
                        if let session, (result.phase == .waiting &&
                            PlayerSession.startupWaitCanBeSkipped(result.currentLocation)) ||
                            (video != nil && state.movieRequest?.resource.sourceSHA256 == PlayerSession.makerLogoMovieDigest) {
                            Color.clear.contentShape(Rectangle())
                                .onTapGesture {
                                    if let item = video?.currentItem {
                                        if ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_STARTUP_TIMING"] == "1" {
                                            FileHandle.standardError.write(Data("player_startup_skip source=makerlogo_movie\n".utf8))
                                        }
                                        finishMoviePlayback(item)
                                    } else {
                                        Task { await session.requestStartupSkip(steps: result.steps) }
                                    }
                                }
                        }
                    }
                    .overlay {
                        if result.phase == .waitingForEvent || state.waitingForClick,
                           work == nil || state.isSystemLoadFrame ||
                                (runningIdleTimer && (state.waitingForChoice || result.phase == .waitingForEvent)) {
                            GeometryReader { geometry in
                                Color.clear.contentShape(Rectangle())
                                    .accessibilityRepresentation {
                                        let menuHandles = state.systemTaskSlotAccessibilityLabels.keys.sorted()
                                        GeometryReader { accessibilityGeometry in
                                            ZStack {
                                                if let handle = state.windowLoadButton {
                                                    Button("读取存档") {
                                                        sendWindowTask(.load, handle: handle, from: state)
                                                    }
                                                    .accessibilityLabel(Text("读取存档"))
                                                    .accessibilityIdentifier("player.windowLoadButton")
                                                }
                                                if let handle = state.windowSaveButton {
                                                    Button("保存存档") {
                                                        sendWindowTask(.save, handle: handle, from: state)
                                                    }
                                                    .accessibilityIdentifier("player.windowSaveButton")
                                                }
                                                if !state.dialogueWindowHidden, let handle = state.windowViewButton {
                                                    Button("隐藏对白") {
                                                        playButtonAudio(state.buttonSounds[handle]?[1])
                                                        send(.windowViewButton(handle))
                                                    }
                                                    .accessibilityIdentifier("player.windowViewButton")
                                                }
                                                ForEach(Array(menuHandles.enumerated()), id: \.element) { item in
                                                    let handle = item.element
                                                    let label = state.systemTaskSlotAccessibilityLabels[handle] ??
                                                        "\(state.saveMenuButtons.contains(handle) ? "保存" : "读取")存档槽 \(item.offset + 1)"
                                                    if let layer = state.layers.last(where: { $0.id == handle }) {
                                                        let bounds = PlayerViewport(accessibilityGeometry.size).displayRect(layer.bounds)
                                                        Button(label) {
                                                            guard layer.containsInteractivePoint(CGPoint(x: layer.bounds.midX,
                                                                                                        y: layer.bounds.midY)) else { return }
                                                            playButtonAudio(state.buttonSounds[handle]?[1])
                                                            send(.loadMenuButton(handle, x: Int32(layer.bounds.midX),
                                                                                 y: Int32(layer.bounds.midY)))
                                                        }
                                                        .accessibilityLabel(Text(label))
                                                        .accessibilityIdentifier("player.systemTaskMenuButton.\(handle)")
                                                        .frame(width: bounds.width, height: bounds.height)
                                                        .position(x: bounds.midX, y: bounds.midY)
                                                    }
                                                }
                                                ForEach(state.soundmodeBarControls) { bar in
                                                    let label = barLabel(bar.callbackName)
                                                    let bounds = PlayerViewport(accessibilityGeometry.size).displayRect(PlayerBarLayout(bar).hitRect)
                                                    Slider(value: soundBarSliderBinding(bar), in: 0...Double(bar.maximum),
                                                           onEditingChanged: { editing in
                                                        if !editing { commitSoundBarSlider(bar) }
                                                    }) {
                                                        Text(label)
                                                    }
                                                    .accessibilityLabel(Text(label))
                                                    .accessibilityIdentifier("player.soundmodeBar.\(bar.handle)")
                                                    .disabled(work != nil || bar.locked || bar.maximum <= 0)
                                                    .frame(width: max(1, bounds.width), height: max(24, bounds.height))
                                                    .position(x: bounds.midX, y: bounds.midY)
                                                }
                                            }
                                        }
                                    }
                                    .overlay {
                                        GeometryReader { hitGeometry in
                                            let canvasBounds = CGRect(x: 0, y: 0,
                                                width: PlayerViewport.width, height: PlayerViewport.height)
                                            if ThirdDesktop.bundled, state.waitingForChoice {
                                                thirdChoiceTargets(state, viewport: PlayerViewport(hitGeometry.size))
                                            }
                                            if upperDialogueMenuVisible(state),
                                               let layer = state.layers.first(where: { $0.isUpperScreenToggle && $0.opacity > 0 }) {
                                                let bounds = PlayerViewport(hitGeometry.size).displayRect(layer.bounds)
                                                Button {
                                                    playButtonAudio(state.buttonSounds[layer.id]?[1])
                                                    NSApp.keyWindow?.toggleFullScreen(nil)
                                                } label: {
                                                    Color.clear.contentShape(Rectangle())
                                                }
                                                .buttonStyle(.plain)
                                                .accessibilityLabel("窗口与全屏切换")
                                                .accessibilityIdentifier("player.upperScreenToggle")
                                                .frame(width: bounds.width, height: bounds.height)
                                                .position(x: bounds.midX, y: bounds.midY)
                                            }
                                            ForEach(state.soundmodeBarControls.filter {
                                                !$0.locked && ($0.knob != nil || (ThirdDesktop.bundled && $0.progress != nil))
                                            }) { bar in
                                                let layout = PlayerBarLayout(bar)
                                                let bounds = PlayerViewport(hitGeometry.size).displayRect(layout.hitRect)
                                                Color.clear
                                                    .contentShape(Rectangle())
                                                    .gesture(DragGesture(minimumDistance: 0).onEnded { event in
                                                        guard bounds.width > 0, event.location.x.isFinite else { return }
                                                        guard let value = layout.value(at: event.location.x / bounds.width),
                                                            value != bar.value else { return }
                                                        send(.scriptBarValueChange(handle: bar.handle, value: value))
                                                    })
                                                    .accessibilityHidden(true)
                                                    .frame(width: bounds.width, height: bounds.height)
                                                    .position(x: bounds.midX, y: bounds.midY)
                                            }
                                            ForEach(state.stopCallbackButtons.keys.sorted(), id: \.self) { handle in
                                                if let target = state.stopCallbackButtons[handle],
                                                   let layer = state.layers.last(where: { $0.id == handle }),
                                                   layer.opacity > 0,
                                                   !state.dialogueWindowHidden || !layer.isWindowControl,
                                                   !layer.isUpperDialogueMenu || upperDialogueMenuVisible(state) {
                                                    let hitBounds = layer.bounds.intersection(canvasBounds)
                                                    if !hitBounds.isNull, !hitBounds.isEmpty {
                                                        let bounds = PlayerViewport(hitGeometry.size).displayRect(hitBounds)
                                                        let label: String = {
                                                            if let title = state.titleButtonLabels[handle] { return title }
                                                            switch target.array {
                                                            case "screenbutton": return target.index == 1 ? "全屏模式" : "窗口模式"
                                                            case "qualitybutton": return target.index == 1 ? "高画质" : "低画质"
                                                            case "thumbutton": return "CG 缩略图 \(target.index + 1)"
                                                            case "viewbutton": return "查看器按钮 \(target.index + 1)"
                                                            case "pagebutton": return "CG 页面按钮 \(target.index + 1)"
                                                            case "textskipbutton": return target.index == 1 ? "仅快进已读文字" : "快进全部文字"
                                                            case "sysbutton":
                                                                switch target.index {
                                                                case 2: return "自动模式"
                                                                case 3: return "快进"
                                                                case 8: return "设置"
                                                                default: break
                                                                }
                                                                return "界面按钮 \(target.index + 1)"
                                                            case "uppermenu_button":
                                                                switch target.index {
                                                                case 0: return "退出游戏"
                                                                case 1: return "返回标题"
                                                                default: return "窗口与全屏切换"
                                                                }
                                                            default: return "界面按钮 \(target.index + 1)"
                                                            }
                                                        }()
                                                        Button {
                                                            let x = Int32(clamping: Int(hitBounds.midX.rounded()))
                                                            let y = Int32(clamping: Int(hitBounds.midY.rounded()))
                                                            guard layer.containsInteractivePoint(CGPoint(x: CGFloat(x), y: CGFloat(y))) else { return }
                                                            if ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_DISPLAY_CONFIGURATION"] == "1" {
                                                                FileHandle.standardError.write(Data(
                                                                    "player_script_button_control_action=array:\(target.array) index:\(target.index) pointer:\(x),\(y)\n".utf8))
                                                            }
                                                            playButtonAudio(state.buttonSounds[handle]?[1])
                                                            send(.scriptButtonClick(x: x, y: y,
                                                                array: target.array, index: target.index))
                                                        } label: {
                                                            Color.clear.contentShape(Rectangle())
                                                        }
                                                        .buttonStyle(.plain)
                                                        .accessibilityLabel(Text(label))
                                                        .accessibilityIdentifier("player.scriptStopButton.\(target.array).\(target.index)")
                                                        .frame(width: max(1, bounds.width), height: max(1, bounds.height))
                                                        .position(x: bounds.midX, y: bounds.midY)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    .onContinuousHover { phase in
                                        switch phase {
                                        case .active(let point):
                                            updatePointer(PlayerViewport(geometry.size).canvasPoint(point), state: state)
                                        case .ended:
                                            updatePointer(nil, state: state)
                                        }
                                    }
                                    .onDisappear {
                                        canvasPointer = nil
                                        hoveredButton = nil
                                    }
                                    .focusable(ThirdDesktop.bundled || state.acceptsLoadEscape || state.canOpenDialogueLog)
                                    .focused($loadMenuFocused)
                                    .onChange(of: ThirdDesktop.bundled || state.acceptsLoadEscape || state.canOpenDialogueLog,
                                              initial: true) { _, active in
                                        loadMenuFocused = active
                                    }
                                    .onKeyPress(keys: [.return, .space, .leftArrow, .rightArrow]) { press in
                                        handleThirdKey(press.key, frame: state) ? .handled : .ignored
                                    }
                                    .onKeyPress(.tab) {
                                        guard state.canOpenDialogueLog else { return .ignored }
                                        send(.openDialogueLog(playback: state.playbackIdentity, steps: state.status.steps))
                                        return .handled
                                    }
                                    .onKeyPress(keys: [.upArrow, .downArrow, .pageUp, .pageDown]) { press in
                                        if !state.isDialogueLogFrame {
                                            return handleThirdKey(press.key, frame: state) ? .handled : .ignored
                                        }
                                        let navigation: ScriptMachine.DialogueLogNavigation
                                        switch press.key {
                                        case .upArrow: navigation = .up
                                        case .downArrow: navigation = .down
                                        case .pageUp: navigation = .pageUp
                                        case .pageDown: navigation = .pageDown
                                        default: return .ignored
                                        }
                                        send(.navigateDialogueLog(navigation))
                                        return .handled
                                    }
                                    .onKeyPress(.escape) {
                                        if handleThirdKey(.escape, frame: state) { return .handled }
                                        guard state.acceptsLoadEscape else { return .ignored }
                                        send(state.isWaitingForLoadConfirmation ? .loadConfirmation(false) : .loadMenuEscape)
                                        return .handled
                                    }
                                    .gesture(SpatialTapGesture().onEnded { event in
                                        guard let point = PlayerViewport(geometry.size).canvasPoint(event.location) else { return }
                                        if state.isWaitingForLoadConfirmation {
                                            if let button = state.layers.last(where: {
                                                state.loadConfirmationButtons[$0.id] != nil && $0.containsInteractivePoint(point)
                                            }), let accept = state.loadConfirmationButtons[button.id] {
                                                playButtonAudio(state.buttonSounds[button.id]?[1])
                                                send(.loadConfirmation(accept))
                                            }
                                            return
                                        }
                                        if state.isSystemLoadFrame {
                                            if let button = state.layers.last(where: {
                                                state.systemTaskMenuButtons.contains($0.id) && $0.containsInteractivePoint(point)
                                            }) {
                                                playButtonAudio(state.buttonSounds[button.id]?[1])
                                                send(.loadMenuButton(button.id, x: Int32(point.x), y: Int32(point.y)))
                                            }
                                            return
                                        }
                                        if state.dialogueWindowHidden {
                                            send(.canvasClick(x: Int32(point.x), y: Int32(point.y), titleButton: nil))
                                            return
                                        }
                                        if state.waitingForChoice {
                                            if let button = state.layers.last(where: {
                                                state.choiceButtons[$0.id] != nil && $0.containsInteractivePoint(point)
                                            }), let choice = state.choiceButtons[button.id] {
                                                playButtonAudio(state.buttonSounds[button.id]?[1])
                                                send(.choice(choice))
                                            }
                                            return
                                        }
                                        if upperDialogueMenuVisible(state), state.layers.contains(where: {
                                            $0.isUpperScreenToggle && $0.opacity > 0 && $0.containsInteractivePoint(point)
                                        }) { return }
                                        // These three controls have dedicated host routes. Other
                                        // window buttons use the script callback hit areas above.
                                        if let control = state.layers.last(where: {
                                            ($0.id == state.windowViewButton || $0.id == state.windowLoadButton ||
                                                $0.id == state.windowSaveButton) && $0.containsInteractivePoint(point)
                                        }) {
                                            if control.id == state.windowViewButton {
                                                playButtonAudio(state.buttonSounds[control.id]?[1])
                                                send(.windowViewButton(control.id))
                                            } else if control.id == state.windowLoadButton {
                                                sendWindowTask(.load, handle: control.id, from: state)
                                            } else if control.id == state.windowSaveButton {
                                                sendWindowTask(.save, handle: control.id, from: state)
                                            }
                                            return
                                        }
                                        let button = state.layers.last {
                                            state.titleButtons[$0.id] != nil && $0.containsInteractivePoint(point)
                                        }
                                        let index = button.flatMap { state.titleButtons[$0.id] }
                                        if let button, let index {
                                            playButtonAudio(state.buttonSounds[button.id]?[1])
                                            send(.canvasClick(x: Int32(point.x), y: Int32(point.y), titleButton: index))
                                            return
                                        }
                                        if state.layers.contains(where: {
                                            state.stopCallbackButtons[$0.id] != nil && $0.containsInteractivePoint(point) &&
                                                (!$0.isUpperDialogueMenu || upperDialogueMenuVisible(state))
                                        }) {
                                            // A real transparent SwiftUI button sits over each callback hit region.
                                            // Do not also dispatch the canvas fallback for the same tap.
                                            if ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_DISPLAY_CONFIGURATION"] == "1" {
                                                FileHandle.standardError.write(Data(
                                                    "player_canvas_tap_hit_script_button=1 pointer:\(Int32(point.x)),\(Int32(point.y))\n".utf8))
                                            }
                                            return
                                        }
                                        guard state.titleButtons.isEmpty else { return }
                                        send(.canvasClick(x: Int32(point.x), y: Int32(point.y), titleButton: nil))
                                    })
                            }
                        }
                    }
                    .overlay {
                        if state.canCompleteText, let session {
                            Button {
                                Task { await session.completeThirdDialogue(step: result.steps) }
                            } label: { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                            .keyboardShortcut(.return, modifiers: [])
                            .accessibilityLabel("显示整句对白")
                        }
                    }
                }
                let unpositioned = state.dialogueWindowHidden ? [] : state.messageLayers.filter { $0.isVisible && $0.canvasBounds == nil }.map(\.text)
                if !unpositioned.isEmpty {
                    ScrollView {
                        Text(unpositioned.joined(separator: "\n"))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 220)
                }
                if state.isWaitingForLoadConfirmation {
                    HStack {
                        Button(state.isWaitingForTitleResetConfirmation ? "返回标题" :
                            state.isWaitingForTitleQuitConfirmation ? "退出" :
                            (state.isWaitingForSaveDeletionConfirmation ? "删除此存档" :
                                (state.isSystemSaveTask ? "覆盖此存档" : "读取此存档"))) {
                            send(.loadConfirmation(true))
                        }
                        Button(state.isWaitingForTitleResetConfirmation ? "取消" :
                            state.isWaitingForTitleQuitConfirmation ? "取消退出" :
                            (state.isWaitingForSaveDeletionConfirmation ? "取消删除" :
                                (state.isSystemSaveTask ? "取消保存" : "取消读取"))) {
                            send(.loadConfirmation(false))
                        }
                    }
                    .disabled(work != nil)
                }
                if !ThirdDesktop.bundled, !state.isSystemLoadFrame, !state.choices.isEmpty {
                    HStack {
                        ForEach(state.choices, id: \.self) { choice in
                            Button(state.choiceText[choice] ?? "选项 \(choice + 1)") {
                                if let handle = state.choiceButtons.first(where: { $0.value == choice })?.key {
                                    playButtonAudio(state.buttonSounds[handle]?[1])
                                }
                                send(.choice(choice))
                            }
                            .keyboardShortcut(KeyEquivalent(Character(String(choice + 1))), modifiers: [])
                        }
                    }.disabled(work != nil)
                } else if !ThirdDesktop.bundled && !state.waitingForChoice && state.titleButtons.isEmpty && state.stopCallbackButtons.isEmpty &&
                            (result.phase == .waitingForEvent || state.waitingForClick) {
                    Button(state.dialogueWindowHidden ? "恢复对话窗口" : "继续") { send(.click) }
                        .keyboardShortcut(ThirdDesktop.bundled ? .return : .space, modifiers: [])
                        .disabled(work != nil)
                }
                if let reason = result.stopReason { Text(Self.playbackMessage(reason)).foregroundStyle(.orange) }
            }
            if !saveImportIssues.isEmpty {
                DisclosureGroup("存档导入提示") {
                    ScrollView {
                        Text(saveImportIssues.joined(separator: "\n"))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 100)
                }
                .font(.caption)
                .foregroundStyle(.orange)
            }
            if let issue {
                Text(issue).foregroundStyle(.orange).textSelection(.enabled)
                if let failedReplay {
                    Button("重试本次配置") {
                        openReplay(assets: failedReplay.assets, replayURL: failedReplay.replay,
                                   gameURL: failedReplay.game, ffmpeg: failedReplay.ffmpeg, saveURL: failedReplay.saveURL)
                    }
                    .disabled(work != nil)
                }
            }
        }
        .padding(ThirdDesktop.bundled ? 0 : 8)
        .overlay(alignment: .top) {
            if let thirdNotice {
                Text(thirdNotice).font(.callout.weight(.medium)).padding(.horizontal, 18).padding(.vertical, 9)
                    .background(.regularMaterial, in: Capsule()).padding(.top, 18)
                    .allowsHitTesting(false)
            }
        }
        .disabled(thirdShelf != nil)
        .overlay {
            if let shelf = thirdShelf {
                ThirdSlotsView(shelf: shelf,
                    pick: { chooseThirdSlot($0, shelf: shelf) },
                    page: { switchThirdPage($0, for: shelf) },
                    sound: { location in
                        playButtonAudio(location.map { PlayerMenuSound(source: $0, level: state?.buses.system ?? 256) })
                    },
                    dismiss: { thirdShelf = nil })
            }
        }
        .focusedSceneValue(\.playerMenu, playerMenuContext)
        .sheet(isPresented: $showingDiagnostics) {
            if let state {
                VStack(alignment: .leading, spacing: 10) {
                    LabeledContent("脚本步数", value: state.status.steps.formatted())
                    LabeledContent("运行状态", value: state.status.phase.rawValue)
                    if let location = state.status.currentLocation {
                        Text("\(location.sourceFile) · 第 \(location.lineNumber) 行").textSelection(.enabled)
                    }
                    if !state.unavailableLayers.isEmpty {
                        ScrollView {
                            Text(state.unavailableLayers.joined(separator: "\n"))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 180)
                    }
                    Button("关闭") { showingDiagnostics = false }
                }
                .padding(20)
                .frame(width: 400)
            }
        }
        .frame(minWidth: 640, minHeight: 400)
        .task {
            guard let launch, !launched else { return }
            launched = true
            do {
                let assets = try SafeDirectory(launch.assets)
                openReplay(assets: assets, replayURL: launch.replay, gameURL: launch.game, ffmpeg: launch.ffmpeg, saveURL: launch.saveURL)
            } catch {
                issue = String(describing: error)
                FileHandle.standardError.write(Data("player_error=\(String(describing: error))\n".utf8))
            }
        }
        .sheet(isPresented: $showingHistory, onDismiss: { history = [] }) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("对话记录").font(.title2)
                    Spacer()
                    Button("关闭") { showingHistory = false }.keyboardShortcut(.cancelAction)
                }
                if history.isEmpty {
                    ContentUnavailableView("暂无对话记录", systemImage: "text.bubble")
                } else {
                    List(Array(history.reversed().enumerated()), id: \.offset) { _, entry in
                        VStack(alignment: .leading, spacing: 4) {
                            if !entry.speaker.isEmpty {
                                Text(entry.speaker).font(.headline)
                            }
                            Text(entry.text).textSelection(.enabled)
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .padding(20)
            .frame(minWidth: 480, minHeight: 380)
        }
        .background {
            PlayerWindowCloseHook(applicationExit: applicationExit,
                                  managedSaveRoot: currentReplay?.saveURL?.resolvingSymlinksInPath().standardizedFileURL.path.lowercased(),
                                  probeClose: shouldProbeExit(launch?.checkWindowClose),
                                  probeApplicationQuit: shouldProbeExit(launch?.checkApplicationQuit),
                                  prepareClose: prepareWindowClose,
                                  displayConfigurationRequest: state?.displayConfigurationHostRequest,
                                  displayConfigurationApplied: { revision, fullScreenValue, refreshed in
                                      guard let session else { return }
                                      Task { @MainActor in
                                          do {
                                              state = try await session.acknowledgeDisplayConfigurationHost(
                                                  revision: revision, fullScreenValue: fullScreenValue,
                                                  refreshed: refreshed)
                                          } catch {
                                              issue = "显示配置宿主应用失败 · \(Self.playbackMessage(String(describing: error)))"
                                          }
                                      }
                                  })
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onDisappear {
            stopSession()
            launched = false
        }
        .onChange(of: masterVolume) { _, _ in applyMasterVolume() }
        .onChange(of: isMuted) { _, _ in applyMasterVolume() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            if thirdControlHeld { handleThirdControl(false) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime).receive(on: DispatchQueue.main)) { notification in
            guard let item = notification.object as? AVPlayerItem else { return }
            let error = notification.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
            if item === video?.currentItem {
                failVideo(error?.localizedDescription ?? "影片播放未能完成")
            } else if item === cutinVideo?.currentItem {
                failCutin(error?.localizedDescription ?? "演出视频播放未能完成")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime).receive(on: DispatchQueue.main)) { notification in
            if let item = notification.object as? AVPlayerItem { finishMoviePlayback(item) }
        }
    }

    private func finishMoviePlayback(_ item: AVPlayerItem) {
        if item === cutinVideo?.currentItem, ThirdDesktop.bundled,
           cutinIdentity == ThirdDesktop.storyMovie, state?.cutin != nil {
            // The story's 30,000 ms track jumps back to its initial draw key.
            cutinVideo?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            if !cutinPausedForLoad { cutinVideo?.play() }
            return
        }
            guard item === video?.currentItem, let movie = state?.movie else { return }
            let seconds = item.duration.seconds
            guard seconds.isFinite, seconds > 0, seconds <= PlayerMovie.maximumDuration else {
                failVideo("影片时长无法确认")
                return
            }
            clearVideo()
            movie.remove()
            let duration = max(1, Int32(seconds * 1000))
            if launch != nil, let source = state?.movieRequest?.resource {
                FileHandle.standardError.write(Data("player_movie_finished=\(source.sourceSHA256) duration_ms=\(duration)\n".utf8))
            }
            if work == nil {
                send(.movieFinished(duration))
            } else {
                pendingMovieCompletion = duration
            }
    }

    private func updateHoveredButton(_ point: CGPoint?, state: PlayerState) {
        let hovered = (state.dialogueWindowHidden ? nil : point).flatMap { location in
            state.layers.last {
                (!state.isSystemLoadFrame || (state.isWaitingForLoadConfirmation
                    ? state.loadConfirmationButtons[$0.id] != nil : (state.systemTaskMenuButtons.contains($0.id) ||
                     ThirdDesktop.bundled && state.stopCallbackButtons[$0.id] != nil))) &&
                    (!$0.isUpperDialogueMenu || upperDialogueMenuVisible(state)) &&
                    ($0.hoverImage != nil || state.buttonSounds[$0.id] != nil) && $0.containsInteractivePoint(location)
            }?.id
        }
        if ThirdDesktop.bundled, let selected = thirdKeySelection,
           state.layers.contains(where: { $0.id == selected }) { return }
        if hovered != hoveredButton {
            hoveredButton = hovered
            if let hovered { playButtonAudio(state.buttonSounds[hovered]?[0]) }
        }
    }

    private func upperDialogueMenuVisible(_ state: PlayerState) -> Bool {
        guard let point = canvasPointer, (0..<100).contains(point.y) else { return false }
        return !state.dialogueWindowHidden && !state.isSystemLoadFrame &&
            state.messageLayers.contains { $0.isVisible && $0.canvasBounds != nil }
    }

    private func updatePointer(_ point: CGPoint?, state: PlayerState) {
        canvasPointer = point
        thirdKeySelection = nil
        updateHoveredButton(point, state: state)
        guard state.canStartFromTitle else { return }
        let x = Int32(point?.x ?? 0)
        let y = Int32(point?.y ?? 0)
        // Match the title script's two thresholds, retaining the current state between them.
        guard x > 980 || x < 930 else { return }
        let onRight = x > 980
        guard titlePointerOnRight != onRight, work == nil else { return }
        titlePointerOnRight = onRight
        send(.titlePointer(x: x, y: y))
    }

    private func toggleThirdText(_ frame: PlayerState) {
        guard ThirdDesktop.bundled, thirdShelf == nil, !showingHistory, !frame.isSystemLoadFrame else { return }
        if frame.dialogueWindowHidden || frame.dialogueAutoActive { send(.restoreDialogueWindow) }
        else if let handle = frame.windowViewButton { send(.windowViewButton(handle)) }
    }

    @ViewBuilder
    private func thirdChoiceTargets(_ frame: PlayerState, viewport: PlayerViewport) -> some View {
        ForEach(frame.choices, id: \.self) { option in
            if let label = frame.choiceText[option],
               let id = frame.visibleChoiceButtons.first(where: { $0.value == option })?.key,
               let view = frame.layers.first(where: { $0.id == id && $0.thirdChoice && $0.opacity > 0 }) {
                let rect = viewport.displayRect(view.hitArea)
                Button {
                    playButtonAudio(frame.buttonSounds[id]?[1])
                    send(.choice(option))
                } label: {
                    Color.clear.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(KeyEquivalent(Character(String(option + 1))), modifiers: [])
                .accessibilityLabel(Text(label))
                .accessibilityIdentifier("player.thirdChoice.\(option)")
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
            }
        }
    }

    private func thirdSkipInput(_ frame: PlayerState) -> PlayerSession.Input? {
        // Only the script's currently selectable SysButton[3] may start
        // skipping. In read-only mode the first unread stop blocks Ctrl.
        guard !frame.isSystemLoadFrame, !frame.waitingForChoice, !frame.textInProgress,
              !frame.dialogueWindowHidden, !frame.dialogueAutoActive, !frame.dialogueFastForwardActive,
              let button = frame.stopCallbackButtons.first(where: { $0.value.array == "sysbutton" && $0.value.index == 3 }),
              let layer = frame.layers.first(where: { $0.id == button.key && $0.isFastForwardButton && $0.opacity > 0 })
        else { return nil }
        return .scriptButtonClick(x: Int32(layer.bounds.midX), y: Int32(layer.bounds.midY),
                                  array: button.value.array, index: button.value.index)
    }

    private func handleThirdControl(_ pressed: Bool) {
        guard pressed != thirdControlHeld else { return }
        if pressed {
            guard let state, work == nil || runningIdleTimer, thirdShelf == nil, !showingHistory,
                  !showingDiagnostics, video == nil, let input = thirdSkipInput(state) else { return }
            thirdControlHeld = true
            send(input)
        } else {
            thirdControlHeld = false
            if let session {
                Task {
                    await session.stopDialogueFastForward()
                    guard self.session === session, !thirdControlHeld else { return }
                    state?.dialogueFastForwardActive = false
                }
            }
        }
    }

    private func thirdWheel(_ amount: Int32, frame: PlayerState) {
        guard ThirdDesktop.bundled, !frame.isSystemLoadFrame, !frame.waitingForChoice, !frame.textInProgress,
              !showingHistory, !showingDiagnostics, thirdShelf == nil, video == nil, work == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // A trackpad sends a burst of small deltas before a single action.
        // Reset an idle gesture independently of the action cooldown.
        if now - thirdWheelEvent > 0.55 || (amount > 0) != (thirdWheelDelta > 0) { thirdWheelDelta = 0 }
        thirdWheelEvent = now
        guard now - thirdWheelTime > 0.22 else { return }
        thirdWheelDelta = Int32(clamping: Int64(thirdWheelDelta) + Int64(amount))
        guard abs(Int64(thirdWheelDelta)) >= 18 else { return }
        thirdWheelTime = now
        thirdWheelDelta = 0
        if amount > 0, frame.canOpenDialogueLog {
            send(.openDialogueLog(playback: frame.playbackIdentity, steps: frame.status.steps))
        } else if amount > 0 { openHistory() }
        else { send(.click) }
    }

    private func handleThirdKey(_ key: KeyEquivalent, frame: PlayerState) -> Bool {
        guard ThirdDesktop.bundled, thirdShelf == nil, !showingHistory, !showingDiagnostics,
              video == nil, !frame.isTerminal, !frame.isDialogueLogFrame else { return false }
        if key == .return, frame.canCompleteText, let session {
            Task { await session.completeThirdDialogue(step: frame.status.steps) }
            return true
        }
        guard !frame.textInProgress, work == nil || runningIdleTimer else { return false }
        if key == .return, frame.waitingForClick {
            send(.click)
            return true
        }
        if key == .space {
            guard !frame.isSystemLoadFrame, frame.windowViewButton != nil || frame.dialogueWindowHidden else { return false }
            toggleThirdText(frame)
            return true
        }
        if key == .escape {
            let isExtra = frame.status.currentLocation?.sourceFile.lowercased().contains("mode/main.s") == true
            let binding = frame.isSystemLoadFrame || isExtra ? ("button", Int32(0)) : ("sysbutton", Int32(8))
            if let back = frame.titleButtonLabels.first(where: { $0.value == "返回" }),
               let index = frame.titleButtons[back.key],
               let view = frame.layers.first(where: { $0.id == back.key }) {
                send(.canvasClick(x: Int32(view.bounds.midX), y: Int32(view.bounds.midY), titleButton: index))
                return true
            }
            if frame.isSystemLoadFrame && frame.soundmodeBarControls.isEmpty { return false }
            if !frame.isSystemLoadFrame && frame.canStartFromTitle {
                guard let button = frame.titleButtonLabels.first(where: { $0.value == "设置" }),
                      let index = frame.titleButtons[button.key],
                      let view = frame.layers.first(where: { $0.id == button.key }) else { return false }
                send(.canvasClick(x: Int32(view.bounds.midX), y: Int32(view.bounds.midY), titleButton: index))
                return true
            }
            guard let button = frame.stopCallbackButtons.first(where: {
                $0.value.array.lowercased() == binding.0 && $0.value.index == binding.1
            }), let view = frame.layers.first(where: { $0.id == button.key }) else { return false }
            playButtonAudio(frame.buttonSounds[button.key]?[1])
            send(.scriptButtonClick(x: Int32(view.bounds.midX), y: Int32(view.bounds.midY),
                                    array: button.value.array, index: button.value.index))
            return true
        }
        guard !frame.isSystemLoadFrame else { return false }
        let identifiers: [UInt64]
        if !frame.titleButtons.isEmpty {
            identifiers = frame.titleButtons.sorted { $0.value < $1.value }.map(\.key)
        } else if frame.waitingForChoice {
            identifiers = frame.choiceButtons.sorted { $0.value < $1.value }.map(\.key)
        } else {
            let visible = CGRect(x: 0, y: 0, width: 1280, height: 720)
            identifiers = frame.layers.filter { layer in
                layer.opacity > 0 && visible.intersects(layer.bounds) && !layer.isUpperDialogueMenu &&
                    (frame.stopCallbackButtons[layer.id] != nil || layer.id == frame.windowViewButton ||
                     layer.id == frame.windowSaveButton || layer.id == frame.windowLoadButton)
            }.sorted { $0.bounds.midX < $1.bounds.midX }.map(\.id)
        }
        if key == .return {
            let preferred = thirdKeySelection ?? (!frame.titleButtons.isEmpty || frame.waitingForChoice ? identifiers.first : nil)
            if let id = preferred, identifiers.contains(id), let layer = frame.layers.first(where: { $0.id == id }) {
                let x = Int32(layer.bounds.midX), y = Int32(layer.bounds.midY)
                if let index = frame.titleButtons[id] { send(.canvasClick(x: x, y: y, titleButton: index)) }
                else if let index = frame.choiceButtons[id] { send(.choice(index)) }
                else if id == frame.windowViewButton { toggleThirdText(frame) }
                else if id == frame.windowLoadButton { sendWindowTask(.load, handle: id, from: frame) }
                else if id == frame.windowSaveButton { sendWindowTask(.save, handle: id, from: frame) }
                else if let target = frame.stopCallbackButtons[id] {
                    send(.scriptButtonClick(x: x, y: y, array: target.array, index: target.index))
                } else { return false }
                thirdKeySelection = nil
                return true
            }
            guard frame.status.phase == .waitingForEvent, !frame.waitingForChoice, !frame.canStartFromTitle else { return false }
            send(.click)
            return true
        }
        guard [.leftArrow, .rightArrow, .upArrow, .downArrow].contains(key), !identifiers.isEmpty else { return false }
        let previous = key == .upArrow || key == .leftArrow
        let move = previous ? -1 : 1
        let origin = thirdKeySelection.flatMap { identifiers.firstIndex(of: $0) } ?? (previous ? 0 : -1)
        let id = identifiers[(origin + move + identifiers.count) % identifiers.count]
        thirdKeySelection = id
        hoveredButton = id
        playButtonAudio(frame.buttonSounds[id]?[0])
        return true
    }

    private func playButtonAudio(_ sound: PlayerMenuSound?) {
        guard let sound, let session else { return }
        let source = sound.source
        buttonAudioTask?.cancel()
        buttonAudioTask = Task {
            do {
                let bytes = try await session.buttonAudio(source)
                try Task.checkCancellation()
                let player = try AVAudioPlayer(data: bytes)
                buttonGain = normalizedVolume(sound.level)
                player.volume = masterGain * buttonGain
                let completion = PlayerAudioCompletion { identity, error in
                    guard let current = buttonAudioPlayer, ObjectIdentifier(current) == identity else { return }
                    current.stop()
                    buttonAudioPlayer = nil
                    buttonAudioCompletion = nil
                    if let error { issue = "按钮音效 · \(error)" }
                }
                player.delegate = completion
                guard player.play() else { throw ResourceError.rejected("player_button_audio_start_failed") }
                buttonAudioPlayer?.stop()
                buttonAudioPlayer = player
                buttonAudioCompletion = completion
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.session === session else { return }
                issue = "按钮音效 · \(error)"
            }
        }
    }

    private func showThirdSlots(writing: Bool, frame: PlayerState) {
        guard ThirdDesktop.bundled, work == nil || runningIdleTimer,
              let folder = currentReplay?.saveURL, !frame.isSystemLoadFrame,
              !frame.waitingForChoice, frame.status.phase == .waitingForEvent,
              writing ? frame.windowSaveButton != nil : frame.canStartFromTitle || frame.windowLoadButton != nil
        else { return }
        do {
            guard let art = session?.thirdMenuArt else { throw ResourceError.rejected("third_menu_art") }
            let directory = try SafeDirectory(folder)
            thirdShelf = ThirdShelf(writing: writing, directory: directory, art: art,
                                    identity: frame.playbackIdentity, steps: frame.status.steps, page: thirdPage,
                                    slots: try ThirdSlot.inventory(directory, page: thirdPage))
        } catch {
            issue = "无法读取本机存档目录。"
        }
    }

    private func switchThirdPage(_ index: Int, for shelf: ThirdShelf) {
        guard thirdShelf?.id == shelf.id, index != shelf.page, (0..<ThirdSlot.pages).contains(index) else { return }
        do {
            var next = shelf
            next.page = index
            next.slots = try ThirdSlot.inventory(shelf.directory, page: index)
            thirdPage = index
            thirdShelf = next
        } catch {
            thirdShelf = nil
            issue = "无法读取本机存档目录。"
        }
    }

    private func saveThird(_ slot: ThirdSlot, in session: PlayerSession, frame: PlayerState) async throws {
        let image = try captureScenePNG(frame, through: Int32.max, showPointerHover: false)
        let jpeg = try encodeCaptureThumbnail(image, width: 320, height: 180)
        let sample = try await sampledLiveStreamCheckpoint(in: session, identity: frame.playbackIdentity,
                                                           includingDirect: true)
        try await session.writeThirdSlot(slot, frame: frame,
            sample: .init(thumbnail: jpeg, streamPositions: sample.positions,
                          streamPans: sampledStreamPansForSave(), streamVolumes: sampledStreamVolumesForSave(),
                          streamCurrentVolumes: sample.currentVolumes, streamRepeats: sample.repeats))
    }

    private func chooseThirdSlot(_ slot: ThirdSlot, shelf: ThirdShelf) {
        thirdShelf = nil
        guard let session, let frame = state, work == nil,
              frame.playbackIdentity == shelf.identity, frame.status.steps == shelf.steps else {
            issue = "当前场景已变化，请重新选择存档。"
            return
        }
        if !shelf.writing {
            send(.thirdRestore(slot))
            return
        }
        idleVisuals?.cancel()
        let id = UUID()
        workID = id
        work = Task {
            defer { finishWork(id) }
            do {
                try await saveThird(slot, in: session, frame: frame)
                let confirmation = "已保存到本机存档 " + String(format: "%02d",slot.id)
                thirdNotice = confirmation
                Task {
                    try? await Task.sleep(for: .seconds(2))
                    if thirdNotice == confirmation { thirdNotice = nil }
                }
            } catch {
                issue = "此处无法保存，请在下一句对白重试。"
                FileHandle.standardError.write(Data("third_save_failed=\(error)\n".utf8))
            }
        }
    }

    private func sendWindowTask(_ task: PlayerSession.WindowTask, handle: UInt64, from frame: PlayerState) {
        guard let state, !state.isSystemLoadFrame, state.playbackIdentity == frame.playbackIdentity,
              state.status.steps == frame.status.steps, state.status.phase == frame.status.phase else { return }
        switch task {
        case .save: guard state.windowSaveButton == handle else { return }
        case .load: guard state.windowLoadButton == handle else { return }
        }
        playButtonAudio(state.buttonSounds[handle]?[1])
        if ThirdDesktop.bundled {
            switch task {
            case .save: showThirdSlots(writing: true, frame: frame)
            case .load: showThirdSlots(writing: false, frame: frame)
            }
            return
        }
        send(frame.windowTaskInput(task, handle: handle))
    }

    private func barLabel(_ callback: String) -> String {
        switch callback {
        case "@@!seek": "音乐进度"
        case "@@!volume": "音乐音量"
        case "@@!mastervolume": "全局音量"
        case "@@!bgmvolume": "BGM 音量"
        case "@@!voicevolume": "语音音量"
        case "@@!sevolume": "音效音量"
        case "@@!syssevolume": "系统音效音量"
        case "@@!movievolume": "动画音量"
        case "@@!windowalpha": "对话窗口不透明度"
        case "@@!textspeed": "文本显示速度"
        case "@@!autospeed": "自动翻页速度"
        default: "滑杆"
        }
    }

    private func soundBarSliderBinding(_ bar: ScriptMachine.SoundmodeBarControl) -> Binding<Double> {
        Binding(get: { soundBarSliderDrafts[bar.handle] ?? Double(bar.value) },
                set: { soundBarSliderDrafts[bar.handle] = $0 })
    }

    private func traceDisplayConfigurationEvent(_ message: String) {
        writeDisplayConfigurationTrace(message)
    }

    private func commitSoundBarSlider(_ bar: ScriptMachine.SoundmodeBarControl) {
        let raw = soundBarSliderDrafts.removeValue(forKey: bar.handle) ?? Double(bar.value)
        guard raw.isFinite, let value = Int32(exactly: raw.rounded(.toNearestOrEven)), value != bar.value else { return }
        send(.scriptBarValueChange(handle: bar.handle, value: value))
    }

    private func send(_ input: PlayerSession.Input) {
        if ThirdDesktop.bundled, let frame = state {
            if thirdShelf != nil { return }
            if case .canvasClick(_, _, let index?) = input, frame.canStartFromTitle,
               let id = frame.titleButtons.first(where: { $0.value == index })?.key,
               frame.titleButtonLabels[id] == "读取存档" {
                showThirdSlots(writing: false, frame: frame)
                return
            }
        }
        let traceDisplayConfiguration = ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_DISPLAY_CONFIGURATION"] == "1"
        if traceDisplayConfiguration, case .scriptButtonClick(let x, let y, let array, let index) = input {
            traceDisplayConfigurationEvent(
                "player_script_button_send=\(array):\(index) pointer:\(x),\(y) session:\(session != nil) history:\(showingHistory) work:\(work != nil) idle:\(runningIdleTimer) phase:\(state?.status.phase.rawValue ?? "nil")")
        }
        if traceDisplayConfiguration, case .canvasClick(let x, let y, let titleButton) = input {
            let location = state?.status.currentLocation
            traceDisplayConfigurationEvent(
                "player_canvas_click_send=\(x),\(y) title_button:\(titleButton.map(String.init) ?? "nil") session:\(session != nil) work:\(work != nil) idle:\(runningIdleTimer) location:\(location?.sourceFile ?? "nil"):\(location?.lineNumber ?? 0) phase:\(state?.status.phase.rawValue ?? "nil")")
        }
        guard let session, !showingHistory else { return }
        if let work {
            if (runningIdleTimer || (state?.isSystemLoadFrame == true && state?.status.phase == .waitingForEvent)),
               inputDuringIdleTimer == nil {
                switch input {
                case .scriptButtonClick, .scriptBarValueChange, .canvasClick, .windowViewButton, .restoreDialogueWindow, .windowTask,
                     .loadMenuButton, .loadConfirmation, .loadMenuEscape:
                    inputDuringIdleTimer = input
                    if traceDisplayConfiguration, case .canvasClick(let x, let y, let titleButton) = input {
                        traceDisplayConfigurationEvent(
                            "player_canvas_click_queued=\(x),\(y) title_button:\(titleButton.map(String.init) ?? "nil")")
                    }
                    if traceDisplayConfiguration, case .scriptButtonClick(let x, let y, let array, let index) = input {
                        FileHandle.standardError.write(Data(
                            "player_script_button_queued=\(array):\(index) pointer:\(x),\(y)\n".utf8))
                    }
                    work.cancel()
                default:
                    break
                }
            }
            if case .scrollDialogueLog(let delta) = input, state?.isDialogueLogFrame == true {
                let limit = ScriptMachine.maximumDialogueLogWheelDelta
                pendingLogWheel = max(-limit, min(limit, pendingLogWheel + delta))
            }
            if case .dragDialogueLogScrollbar(let y) = input, state?.isDialogueLogFrame == true {
                pendingLogDrag = y
            }
            if acceptsTimedWindowControl, case .windowTask(_, _, let playback, let steps, .waiting) = input,
               state?.playbackIdentity == playback, state?.status.steps == steps {
                pendingWindowControlDuringTimedWait = input
                acceptsTimedWindowControl = false
                work.cancel()
            }
            if runningIdleTimer, choiceDuringTimer == nil, case .choice(let index) = input,
               state?.waitingForChoice == true,
               let handle = state?.choiceButtons.first(where: { $0.value == index })?.key {
                choiceDuringTimer = (handle, index)
            }
            return
        }
        switch input {
        case .loadConfirmation:
            guard state?.isWaitingForLoadConfirmation == true else { return }
        case .loadMenuButton, .loadMenuEscape:
            guard state?.isSystemLoadFrame == true else { return }
        case .scriptBarValueChange(let handle, _):
            guard state?.soundmodeBarControls.contains(where: { $0.handle == handle }) == true,
                  state?.isWaitingForStartupBackupConfirmation != true else { return }
        case .canvasClick:
            guard state?.isWaitingForStartupBackupConfirmation != true else { return }
        case .scriptButtonClick(_, _, let array, let index):
            guard state?.isWaitingForStartupBackupConfirmation != true,
                  state?.stopCallbackButtons.values.contains(where: {
                      $0.index == index && $0.array.caseInsensitiveCompare(array) == .orderedSame
                  }) == true else { return }
        case .navigateDialogueLog, .scrollDialogueLog, .dragDialogueLogScrollbar:
            guard state?.isDialogueLogFrame == true else { return }
        default:
            guard state?.isSystemLoadFrame != true, state?.isWaitingForStartupBackupConfirmation != true else { return }
        }
        idleVisuals?.cancel()
        switch input {
        case .timerTick, .dialogueClock, .thirdMusicClock:
            runningIdleTimer = true
        default:
            issue = nil
        }
        let id = UUID()
        workID = id
        work = Task {
            defer { finishWork(id) }
            do {
                try await driveWithSaveRecovery(session, input: input)
                if traceDisplayConfiguration, case .canvasClick(let x, let y, let titleButton) = input {
                    let location = state?.status.currentLocation
                    let request = state?.displayConfigurationHostRequest
                    traceDisplayConfigurationEvent(
                        "player_canvas_click_complete=\(x),\(y) title_button:\(titleButton.map(String.init) ?? "nil") location:\(location?.sourceFile ?? "nil"):\(location?.lineNumber ?? 0) phase:\(state?.status.phase.rawValue ?? "nil") request:\(request.map { "revision:\($0.revision) fullscreen:\($0.fullScreen.map(String.init) ?? "nil") interlace:\($0.interlace.map(String.init) ?? "nil") refresh:\($0.refreshRequested)" } ?? "none")")
                }
            } catch is CancellationError {
                if workID == id, pendingWindowControlDuringTimedWait == nil,
                   inputDuringIdleTimer == nil { stopSession() }
            } catch {
                guard workID == id else { return }
                failPlayback(String(describing: error))
            }
        }
    }

    private func driveWithSaveRecovery(_ session: PlayerSession, input: PlayerSession.Input) async throws {
        do {
            try await drive(session, input: input)
        } catch {
            try Task.checkCancellation()
            let titleQuit = await session.isTitleQuitTask
            let dialogueLog = await session.isDialogueLogTask
            if ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_DISPLAY_CONFIGURATION"] == "1",
               case .canvasClick(_, _, let titleButton) = input {
                traceDisplayConfigurationEvent(
                    "player_canvas_click_recovered title_button:\(titleButton.map(String.init) ?? "nil") error:\(String(describing: error)) title_quit:\(titleQuit) dialogue_log:\(dialogueLog)")
            }
            guard await session.recoverFailedSaveLoad() else { throw error }
            if launch?.checkLoadRecovery == true || launch?.checkExperimentalSaveAdoption == true ||
                launch?.timedWaitSourceSlot != nil || launch?.checkQuickLoadConfirmation != nil ||
                launch?.checkAutosaveRecoveryResponse != nil || (launch != nil && dialogueLog) {
                FileHandle.standardError.write(Data("player_load_recovery_cause=\(error)\n".utf8))
            }
            try Task.checkCancellation()
            try await drive(session)
            try Task.checkCancellation()
            let reason = Self.playbackMessage(String(describing: error))
            if state?.isTerminal == false {
                let message = titleQuit ? "退出失败，已返回标题。" :
                    (dialogueLog ? "回跳失败，已返回游戏。" : "读取存档失败，已返回游戏。")
                issue = "\(message)\n\(reason)"
                if ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_DISPLAY_CONFIGURATION"] == "1",
                   case .canvasClick(_, _, let titleButton) = input {
                    let location = state?.status.currentLocation
                    traceDisplayConfigurationEvent(
                        "player_canvas_click_recovery_return title_button:\(titleButton.map(String.init) ?? "nil") location:\(location?.sourceFile ?? "nil"):\(location?.lineNumber ?? 0) issue:\(reason)")
                }
                if titleQuit {
                    FileHandle.standardError.write(Data("player_title_quit_recovered=1 cause=\(error)\n".utf8))
                }
            } else if issue == nil {
                issue = reason
            }
        }
    }

    private func finishWork(_ id: UUID) {
        guard workID == id else { return }
        work = nil
        workID = nil
        runningIdleTimer = false
        let queuedInput = inputDuringIdleTimer
        inputDuringIdleTimer = nil
        acceptsTimedWindowControl = false
        let queuedChoice = choiceDuringTimer
        choiceDuringTimer = nil
        let queuedWindowControl = pendingWindowControlDuringTimedWait
        pendingWindowControlDuringTimedWait = nil
        let wheel = pendingLogWheel
        let drag = pendingLogDrag
        pendingLogWheel = 0
        pendingLogDrag = nil
        guard state?.isTerminal != true else { return }
        if let queuedWindowControl, state?.isSystemLoadFrame != true {
            send(queuedWindowControl)
            return
        }
        if let queuedInput, state?.status.phase == .waitingForEvent || state?.waitingForClick == true {
            if ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_DISPLAY_CONFIGURATION"] == "1",
               case .scriptButtonClick(let x, let y, let array, let index) = queuedInput {
                FileHandle.standardError.write(Data(
                    "player_script_button_replayed=\(array):\(index) pointer:\(x),\(y) phase:\(state?.status.phase.rawValue ?? "nil")\n".utf8))
            }
            send(queuedInput)
            return
        }
        if let queuedChoice, !showingHistory, state?.waitingForChoice == true,
           state?.choiceButtons[queuedChoice.handle] == queuedChoice.index {
            send(.choice(queuedChoice.index))
            return
        }
        if let drag, state?.isDialogueLogFrame == true {
            send(.dragDialogueLogScrollbar(drag))
            return
        }
        if wheel != 0, state?.isDialogueLogFrame == true {
            send(.scrollDialogueLog(wheel))
            return
        }
        if let duration = pendingMovieCompletion {
            pendingMovieCompletion = nil
            send(.movieFinished(duration))
        } else if let session, video == nil {
            idleVisuals?.cancel()
            if ThirdDesktop.bundled, let frame = state, !frame.isSystemLoadFrame,
               frame.soundmodeBarControls.contains(where: { $0.callbackName == "@@!seek" && !$0.locked }) {
                idleVisuals = Task {
                    do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
                    guard self.session === session, work == nil, state?.status.steps == frame.status.steps else { return }
                    let point = canvasPointer ?? CGPoint(x: -1, y: -1)
                    send(.thirdMusicClock(x: Int32(point.x), y: Int32(point.y)))
                }
                return
            }
            idleVisuals = Task {
                let clock = ContinuousClock()
                var lastTick = clock.now
                var loggedFrames = 0
                var loggedSceneFrames = 0
                var loggedMotionFrames = 0
                var dialogueTicks: Int32 = 0
                while !Task.isCancelled {
                    do {
                        if state?.canStartFromTitle == true || ThirdDesktop.bundled {
                            try await clock.sleep(until: lastTick.advanced(by: .milliseconds(16)),
                                                  tolerance: ThirdDesktop.bundled ? .milliseconds(1) : nil)
                        } else {
                            try await Task.sleep(for: .milliseconds(16))
                        }
                    }
                    catch { return }
                    let elapsed = min(lastTick.duration(to: clock.now), .milliseconds(Int64(Int32.max)))
                    let parts = elapsed.components
                    let ticks = Int32(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)
                    lastTick = lastTick.advanced(by: .milliseconds(Int64(ticks)))
                    guard let values = await session.advanceIdleVisuals(ticks: ticks, cutinID: state?.cutin?.id),
                          !Task.isCancelled, self.session === session, work == nil else { return }
                    guard var next = state else { return }
                    if ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_IMOAVI_FRAME_TICKS"] != nil,
                       loggedSceneFrames < 16 {
                        for frame in values.timedImageLayers where loggedSceneFrames < 16 {
                            guard let index = frame.noiseMovieFrameIndex,
                                  next.layers.first(where: { $0.id == frame.id })?.noiseMovieFrameIndex != index else { continue }
                            FileHandle.standardError.write(Data("player_idle_imoavi_frame=\(index) id=\(frame.id)\n".utf8))
                            loggedSceneFrames += 1
                        }
                    }
                    let refreshedTitleLayers = Set(values.timedImageLayers.compactMap { frame in
                        frame.titleSceneTick == nil ? nil : frame.id
                    })
                    next.layers.removeAll { layer in
                        if layer.id == PlayerLayer.thirdTransitionID { return true }
                        if layer.titleSceneTick != nil, refreshedTitleLayers.contains(layer.id) {
                            return true
                        }
                        if layer.thirdAngle != nil || layer.thirdDraws != nil { return true }
                        if layer.noiseMovieFrameIndex != nil || layer.portraitTransfer != nil || layer.isScreenParticleOverlay {
                            return true
                        }
                        if layer.id == PlayerLayer.savedCaptureID { return values.savedCaptureOpacity == nil }
                        if layer.id == PlayerLayer.openingWhiteOverlapID { return values.openingOverlapOpacity == nil }
                        if values.layers[layer.id] == nil {
                            if launch != nil {
                                FileHandle.standardError.write(Data("player_idle_layer_removed=\(layer.id)\n".utf8))
                            }
                            return true
                        }
                        return values.expiredTextEffects.contains(layer.id) ||
                            (layer.isWhiteFlash && values.whiteFlashes[layer.id] == nil)
                    }
                    for index in next.layers.indices {
                        if next.layers[index].id == PlayerLayer.savedCaptureID,
                           let opacity = values.savedCaptureOpacity {
                            next.layers[index].opacity = opacity
                            continue
                        }
                        if next.layers[index].id == PlayerLayer.openingWhiteOverlapID,
                           let opacity = values.openingOverlapOpacity {
                            next.layers[index].opacity = opacity
                            continue
                        }
                        guard let layer = values.layers[next.layers[index].id] else { continue }
                        next.layers[index].cameraTransform = values.transforms[layer.id] ?? .identity
                        next.layers[index].objectRoll = values.rolls[layer.id] ?? 0
                        if next.layers[index].isAdditiveParticleOverlay {
                            next.layers[index].priority = layer.priority
                            continue
                        }
                        if let frame = values.sceneFrames[layer.id], next.layers[index].image !== frame {
                            next.layers[index].image = frame
                            if launch != nil, loggedSceneFrames < 16 {
                                FileHandle.standardError.write(Data("player_idle_scene_frame=\(layer.id) ticks=\(layer.motionElapsedTicks ?? 0)\n".utf8))
                                loggedSceneFrames += 1
                            }
                        }
                        let motion = values.motions[layer.id]
                        let offset = motion?.offset ?? .zero
                        let previousFilter = next.layers[index].textureFilter
                        next.layers[index].textureFilter = layer.textureFilter ?? motion?.sampling
                        if launch != nil, loggedMotionFrames < 96,
                           next.layers[index].motionOffset != offset || previousFilter != next.layers[index].textureFilter,
                           let ticks = layer.motionElapsedTicks, let action = layer.selectedMember {
                            FileHandle.standardError.write(Data("player_idle_bound_motion=\(layer.id) action=\(action) ticks=\(ticks) x=\(offset.x) y=\(offset.y) sampling=\(next.layers[index].textureFilter ?? -1)\n".utf8))
                            loggedMotionFrames += 1
                        }
                        next.layers[index].motionOffset = offset
                        if let previous = next.layers[index].dialogueFrameTextures {
                            let textures = values.dialogueFrames[layer.id] ?? []
                            next.layers[index].dialogueFrameTextures = textures
                            if launch != nil, previous.count != textures.count {
                                FileHandle.standardError.write(Data(
                                    "player_idle_dialogue_frame=\(layer.id) ticks=\(layer.motionElapsedTicks ?? 0) textures=\(textures.count)\n".utf8))
                            }
                        }
                        next.layers[index].opacity = values.whiteFlashes[layer.id] ?? layer.opacity
                        if layer.priority == 1550, let animation = values.windowAnimation,
                           next.layers[index].isWindowControl {
                            next.layers[index].motionOffset.y += animation.y
                            next.layers[index].opacity = UInt8(Int(layer.opacity) * Int(animation.alpha) / 255)
                        }
                        next.layers[index].x = layer.x
                        next.layers[index].y = layer.y
                        next.layers[index].priority = layer.priority
                        if next.layers[index].isDialogBlack {
                            // Keep the procedural geometry while its draw key is inactive.
                            next.layers[index].opacity = values.dialogBlackAlphas[layer.id] ?? 0
                        } else if !next.layers[index].isWhiteFlash {
                            next.layers[index].scaleXPercent = layer.scaleXPercent
                            next.layers[index].scaleYPercent = layer.scaleYPercent
                        }
                    }
                    next.layers.append(contentsOf: values.timedImageLayers)
                    next.layers.sort { ($0.priority, $0.id) < ($1.priority, $1.id) }
                    // The idle frame still carries the previous message surfaces.
                    // Keep a removed backing layer hidden until a full snapshot replaces them.
                    var fullTextAlphas = values.fullTextAlphas
                    for id in next.fullTextAlphas.keys where values.layers[id] == nil {
                        fullTextAlphas[id] = 0
                    }
                    if launch != nil, ProcessInfo.processInfo.environment["MANGEKYOU_PLAYER_LAYER_TRACE"] == "1" {
                        for (id, alpha) in fullTextAlphas where next.fullTextAlphas[id] != alpha {
                            guard let layer = values.layers[id],
                                  layer.resource.sourceSHA256 == PlayerSession.centerTextDigest else { continue }
                            FileHandle.standardError.write(Data(
                                "player_idle_center_text id=\(id) action=\(layer.selectedMember ?? -1) ticks=\(layer.motionElapsedTicks ?? -1) messageSurfaceAlpha=\(alpha)\n".utf8))
                        }
                    }
                    next.fullTextAlphas = fullTextAlphas
                    next.centerTextMasks = values.centerTextMasks
                    next.pendingOpacityImages = values.pendingOpacity
                    for detail in values.sceneIssues where !next.unavailableLayers.contains(detail) {
                        next.unavailableLayers.append(detail)
                        next.unimplementedAnimationCount += 1
                    }
                    next.cutin = values.cutin
                    state = next
                    updateHoveredButton(canvasPointer, state: next)
                    updateCutin(next)
                    if values.timerDue, !showingHistory {
                        send(.timerTick)
                        return
                    }
                    if values.automaticDialogue, !showingHistory {
                        dialogueTicks += min(ticks, 250)
                        if dialogueTicks >= 50 {
                            send(.dialogueClock(dialogueTicks))
                            return
                        }
                    } else {
                        dialogueTicks = 0
                    }
                    if launch?.advanceToOpacity == true, loggedFrames < 256 {
                        let translucent = next.layers.filter { (1..<255).contains($0.opacity) }.count
                        let transparent = next.layers.filter { $0.opacity == 0 }.count
                        FileHandle.standardError.write(Data("player_idle_opacity_ticks=\(ticks) translucent_layers=\(translucent) transparent_layers=\(transparent)\n".utf8))
                        loggedFrames += 1
                    }
                }
            }
        }
    }

    private func clearVideo() {
        videoStatus?.invalidate()
        videoStatus = nil
        video?.pause()
        video?.replaceCurrentItem(with: nil)
        video = nil
        videoPaused = false
    }

    private func clearCutin() {
        cutinWork?.cancel()
        cutinWork = nil
        stopCutinVideo()
        cutinMovie?.remove()
        cutinMovie = nil
        cutinIdentity = nil
        cutinFailure = nil
    }

    private func stopCutinVideo() {
        cutinStatus?.invalidate()
        cutinStatus = nil
        if launch != nil, let player = cutinVideo {
            let position = player.currentTime().seconds
            if position.isFinite {
                FileHandle.standardError.write(Data("player_cutin_stop_seconds=\(position)\n".utf8))
            }
        }
        cutinVideo?.pause()
        cutinVideo?.replaceCurrentItem(with: nil)
        cutinVideo = nil
        cutinPausedForLoad = false
        cutinObservedOpacity = nil
    }

    private func failCutin(_ reason: String) {
        clearCutin()
        cutinFailure = "演出视频载入失败 · \(reason)"
        if state?.cutin != nil { issue = cutinFailure }
        if launch != nil { FileHandle.standardError.write(Data("player_cutin_error=\(reason)\n".utf8)) }
    }

    private func pauseCutinForLoad(_ player: AVPlayer) {
        guard player.timeControlStatus != .paused else { return }
        player.pause()
        cutinPausedForLoad = true
    }

    private func updateCutin(_ next: PlayerState) {
        if next.isSystemLoadFrame {
            if let cutinVideo { pauseCutinForLoad(cutinVideo) }
            return
        }
        // A cached clip belongs to the embedded member, not to the app.
        // The opening and the story use different Oggs in separate containers.
        if cutinIdentity != next.cutinSource?.range.sha256 {
            clearCutin()
            cutinIdentity = next.cutinSource?.range.sha256
        }
        if let cutinFailure {
            if next.cutin != nil { issue = cutinFailure }
            return
        }
        if next.cutin == nil || next.movie != nil {
            stopCutinVideo()
        } else if cutinVideo == nil, let movie = cutinMovie {
            let item = AVPlayerItem(url: movie.url)
            let player = AVPlayer(playerItem: item)
            let thirdIntro = ThirdDesktop.bundled && next.cutinSource?.range.sha256 == ThirdDesktop.introMovie
            // These are image layers, not movie commands. Title/main.s
            // starts the carriage, wind and BGM on its own channels.
            // The embedded track overlaps the carriage cue. Follow the
            // script mixer, as on the standalone carriage texture.
            player.isMuted = true
            if thirdIntro, ThirdDesktop.check != nil {
                let cue = audioSources.values.contains {
                    $0.sourceSHA256 == "f90e185aa901ed3fadde928c63ebf68f3af553ec769fcbacc3509adb26663c12"
                }
                FileHandle.standardError.write(Data("third_title_audio=script carriage=\(cue) embeddedMuted=\(player.isMuted)\n".utf8))
            }
            cutinVideo = player
            let identity = ObjectIdentifier(item)
            cutinStatus = item.observe(\.status, options: [.initial, .new]) { item, _ in
                guard item.status == .failed else { return }
                let reason = item.error?.localizedDescription ?? "影片无法载入"
                Task { @MainActor in
                    guard let current = cutinVideo?.currentItem, ObjectIdentifier(current) == identity else { return }
                    failCutin(reason)
                }
            }
            if ThirdDesktop.bundled, let elapsed = next.cutin?.elapsed, elapsed > 42 {
                let tick = thirdIntro ? min(elapsed, 8041) : elapsed % 30000
                player.seek(to: CMTime(value: Int64(tick), timescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero)
            }
            player.play()
            if launch != nil { FileHandle.standardError.write(Data("player_cutin_started=1\n".utf8)) }
            if ThirdDesktop.check != nil, let key = cutinIdentity {
                FileHandle.standardError.write(Data("third_clip=\(key) playhead=\(next.cutin?.elapsed ?? 0) muted=\(player.isMuted)\n".utf8))
            }
        }
        if cutinPausedForLoad {
            cutinVideo?.play()
            cutinPausedForLoad = false
        }
        if launch != nil, cutinVideo != nil, let opacity = next.cutin?.opacity,
           opacity != cutinObservedOpacity {
            cutinObservedOpacity = opacity
            FileHandle.standardError.write(Data("player_cutin_opacity=\(opacity)\n".utf8))
        }
        guard cutinWork == nil, cutinMovie == nil,
              let source = next.cutinSource, let replay = currentReplay else {
            return
        }
        cutinWork = Task {
            do {
                let conversion = Task.detached {
                    try await PlayerMovie.prepare(resource: source.resource, assets: replay.assets,
                        ffmpeg: replay.resolvedDecoder, embeddedRange: source.range)
                }
                let movie = try await withTaskCancellationHandler {
                    try await conversion.value
                } onCancel: {
                    conversion.cancel()
                }
                guard !Task.isCancelled, let latest = state, cutinIdentity == source.range.sha256 else {
                    movie.remove()
                    return
                }
                cutinMovie = movie
                if launch != nil {
                    let visible = latest.cutin == nil ? 0 : 1
                    FileHandle.standardError.write(Data("player_cutin_prepared visible=\(visible)\n".utf8))
                }
                updateCutin(latest)
            } catch {
                guard !Task.isCancelled else { return }
                failCutin(String(describing: error))
            }
        }
    }

    private func failVideo(_ reason: String) {
        failPlayback(reason, diagnostic: "movie_playback_failed")
    }

    nonisolated private static let playbackErrorMessages: [String: String] = [
        "script_error": "原版脚本报告错误。",
        "system_data_changed_since_session_load": "系统数据在本次会话读取后发生了变化。重新载入回放配置后再保存。",
        "player_media_source_changed": "媒体文件和资源清单不一致，请检查导入的资源副本。",
        "player_media_converter_launch_failed": "无法启动 ffmpeg，请检查选择的程序是否可执行。",
        "player_media_conversion_failed": "音轨转码失败。",
        "player_video_conversion_failed": "影片的硬件和软件编码均失败。",
        "player_media_conversion_timeout": "媒体转码超时。",
        "player_media_output_missing": "转码程序没有生成媒体文件。",
        "player_media_output_empty": "转码程序生成了空文件。",
        "player_media_output_limit": "转码文件达到大小上限。",
        "player_media_duration_invalid": "无法确认媒体时长。",
        "player_media_duration_limit": "媒体时长超过 10 分钟上限。",
        "player_resource_copy_not_in_replay": "试玩配置缺少脚本请求的资源记录。",
        "game_thread_image_capture_required": "此画面需要从主游戏画布生成快照。",
        "player_replay_file_read_failed": "无法读取试玩配置文件，请检查所选回放目录。",
        "player_replay_file_invalid": "试玩配置文件格式无效，请重新生成回放配置。",
        "player_catalog_identity_mismatch": "资源目录清单与试玩摘要不匹配。",
        "save_envelope_size": "存档文件大小超出支持范围。",
        "save_envelope_magic": "文件头无法识别为受支持的存档格式。",
        "save_envelope_length": "存档记录的长度与文件内容不一致。",
        "save_envelope_checksum": "存档校验失败，文件可能不完整或已损坏。",
        "saved_audio_restore_incomplete": "当前播放器无法恢复存档中的全部音频状态。",
        "saved_audio_prepare_failed": "无法准备存档中的音频。",
        "saved_initial_layer_unavailable": "无法绘制存档恢复后的初始画面。",
        "save_restore_slot_changed": "存档文件在打开菜单后发生了变化，请重新打开读档菜单。",
        "save_reader_line_buffer_differs": "存档中的脚本行与当前资源版本不一致。",
        "saved_return_frame_limit": "存档中的调用层数超过当前播放器支持的范围。",
        "saved_return_block_unavailable": "存档缺少当前播放器可识别的脚本返回记录。",
        "saved_return_not_command_boundary": "存档中的返回位置无法对应到当前脚本的指令边界。",
        "save_command_boundary_missing": "存档中的剧情位置无法对应到当前脚本的指令边界。",
        "system_task_bootstrap_waiting": "读档脚本未生成可操作的菜单画面。",
        "save_restore_execution_state_unsupported": "已读取存档，但当前版本尚不能恢复其中的剧情执行状态。",
        "saved_stream_seek_at_or_past_end": "存档记录的音频播放位置已超出当前音频范围。",
        "save_header_template_exe_identity": "变换存档需要已核验的第四作原版 EXE 才能校验。",
        "save_header_verification_mismatch": "存档头与已核验的第四作格式不匹配。",
        "player_configuration_identity_mismatch": "原版配置文件与试玩摘要不匹配。",
        "player_startup_reference_required": "回放清单缺少启动脚本。",
        "player_startup_identity_mismatch": "启动脚本与回放清单不匹配。"
    ]

    private func failPlayback(_ reason: String, diagnostic: String? = nil) {
        let retry = currentReplay
        stopSession()
        failedReplay = retry
        issue = Self.playbackMessage(reason)
        if launch != nil {
            FileHandle.standardError.write(Data("player_error=\(diagnostic ?? reason)\n".utf8))
            if ThirdDesktop.check != nil { DispatchQueue.main.async { NSApp.terminate(nil) } }
        }
    }

    nonisolated fileprivate static func playbackMessage(_ reason: String) -> String {
        let code = reason.split(separator: ":", maxSplits: 1).first.map(String.init) ?? reason
        guard let explanation = playbackErrorMessages[code] else { return reason }
        return "\(explanation)\n\(reason)"
    }

    private var masterGain: Float { ThirdDesktop.check != nil || isMuted || launch?.dialogueLogProbe != nil ? 0 : Float(min(1, max(0, masterVolume))) }

    private func applyMasterVolume() {
        let master = masterGain
        if let buttonAudioPlayer, buttonAudioPlayer.volume != master * buttonGain {
            buttonAudioPlayer.volume = master * buttonGain
        }
        if let video {
            let volume = normalizedVolume(state?.movieRequest?.volume ?? 256) * master
            if video.volume != volume { video.volume = volume }
        }
        for (channel, player) in audio {
            let volume = audibleLevel(audioGains[channel] ?? 1, channel: channel, master: master)
            if player.volume != volume { player.volume = volume }
        }
    }

    private func categoryLevel(_ channel: UInt64) -> Float {
        normalizedVolume(busLevels[channelTypes[channel] ?? 0] ?? 256)
    }

    private func audibleLevel(_ envelope: Float, channel: UInt64, master: Float) -> Float {
        min(1, max(0, envelope * categoryLevel(channel) * master))
    }

    private func normalizedVolume(_ value: Int32) -> Float {
        Float(min(256, max(0, value))) / 256
    }

    private func normalizedPan(_ value: Int32) -> Float {
        // The native stream setter at 0x5a10be clamps to ±256.
        Float(min(256, max(-256, value))) / 256
    }

    private func openHistory() {
        guard let session, work == nil, video == nil, !showingHistory else { return }
        Task {
            let entries = await session.dialogueHistory()
            guard self.session === session, work == nil, video == nil, !showingHistory else { return }
            history = entries
            showingHistory = true
        }
    }

    private func stopSession() {
        thirdControlHeld = false
        idleVisuals?.cancel()
        idleVisuals = nil
        currentReplay = nil
        failedReplay = nil
        saveImportIssues = []
        showingHistory = false
        history = []
        workID = nil
        runningIdleTimer = false
        choiceDuringTimer = nil
        inputDuringIdleTimer = nil
        acceptsTimedWindowControl = false
        pendingWindowControlDuringTimedWait = nil
        pendingLogWheel = 0
        pendingLogDrag = nil
        timedWaitSaveProbeTriggered = false
        dialogueSaveProbeCompleted = false
        pendingMovieCompletion = nil
        work?.cancel()
        work = nil
        clearVideo()
        clearCutin()
        stopAudio()
        state?.movie?.remove()
        state = nil
        displayedPlaybackIdentity = nil
        session = nil
    }

    private func shouldProbeExit(_ probe: PlayerLaunch.WindowCloseProbe?) -> Bool {
        guard work == nil, let state, let probe else { return false }
        return probe == .prompt ? state.isWaitingForStartupBackupConfirmation : state.canStartFromTitle
    }

    private func prepareWindowClose(_ origin: PlayerWindowCloseHook.Origin) -> Task<Void, Never>? {
        let label = "player_\(origin.rawValue)_cleanup"
        guard let session, let state, currentReplay?.saveURL != nil,
              work == nil, !state.isSystemLoadFrame, !state.isWaitingForLoadConfirmation,
              state.status.phase == .waiting || state.status.phase == .waitingForEvent else {
            if launch?.checkWindowClose != nil || launch?.checkApplicationQuit != nil {
                FileHandle.standardError.write(Data("\(label)_skipped=1\n".utf8))
            }
            return nil
        }
        idleVisuals?.cancel()
        idleVisuals = nil
        workID = UUID()
        let identity = state.playbackIdentity
        let steps = state.status.steps
        let cleanup = Task.detached(priority: .userInitiated) {
            do {
                let warning = try await session.cleanShutdownForWindowClose(identity: identity, steps: steps)
                FileHandle.standardError.write(Data("\(label)_finished=1 issue=\(warning ?? "-")\n".utf8))
            } catch {
                FileHandle.standardError.write(Data("\(label)_failed=\(error)\n".utf8))
            }
        }
        work = cleanup
        return cleanup
    }

    private func stopAudio() {
        buttonAudioTask?.cancel()
        buttonAudioTask = nil
        buttonAudioPlayer?.stop()
        buttonAudioPlayer = nil
        buttonAudioCompletion = nil
        hoveredButton = nil
        for (channel, player) in audio {
            if let completion = audioCompletions[channel] { completion.repeats.stop(player) }
            else { player.stop() }
        }
        audio.removeAll()
        audioSources.removeAll()
        audioPlaybackSteps.removeAll()
        audioCompletions.removeAll()
        audioGains.removeAll()
        channelTypes.removeAll()
        busLevels.removeAll()
        for fade in soundFades.values { fade.task.cancel() }
        soundFades.removeAll()
    }

    private func verifySaveAdoptionPlayback(in session: PlayerSession) async throws {
        guard let restored = state, !restored.isSystemLoadFrame, !restored.canStartFromTitle,
              !restored.isTerminal, restored.status.currentLocation != nil, issue == nil else {
            throw ResourceError.rejected("player_experimental_save_adoption_probe_failed")
        }
        let positions = try await sampledLiveStreamPositions(in: session, identity: restored.playbackIdentity)
        FileHandle.standardError.write(Data("player_save_stream_samples=\(positions.count)\n".utf8))
        FileHandle.standardError.write(Data("player_experimental_save_playback phase=\(restored.status.phase) steps=\(restored.status.steps) call_depth=\(restored.status.callDepth) call_depth_minimum=\(restored.status.callDepthMinimum) source=\(restored.status.currentLocation?.sourceFile ?? "-") line=\(restored.status.currentLocation?.lineNumber ?? 0) layers=\(restored.layers.count)\n".utf8))
    }

    private func verifySaveAdoptionContinuation(in session: PlayerSession, clicks clickCount: Int) async throws {
        guard clickCount > 0 else { return }
        for clickIndex in 1...clickCount {
            guard let before = state else {
                throw ResourceError.rejected("player_save_adoption_continuation_state_missing")
            }
            try await drive(session, input: .click)
            guard let after = state, !after.isTerminal,
                  after.status.phase == .waitingForEvent,
                  after.status.steps > before.status.steps else {
                throw ResourceError.rejected("player_save_adoption_continuation_failed:click=\(clickIndex)")
            }
            let beforeText = Data(before.messages.joined(separator: "\n").utf8).sha256Hex
            let afterText = Data(after.messages.joined(separator: "\n").utf8).sha256Hex
            let changed = before.messages != after.messages ||
                before.status.currentLocation != after.status.currentLocation ||
                before.choices != after.choices
            FileHandle.standardError.write(Data(
                "player_experimental_save_continuation=1 click=\(clickIndex)/\(clickCount) steps_delta=\(after.status.steps - before.status.steps) call_depth_before=\(before.status.callDepth) call_depth_minimum=\(after.status.callDepthMinimum) call_depth_after=\(after.status.callDepth) source=\(after.status.currentLocation?.sourceFile ?? "-") line=\(after.status.currentLocation?.lineNumber ?? 0) message_sha256_before=\(beforeText) message_sha256_after=\(afterText) event_state_changed=\(changed)\n".utf8))
            try await verifySaveAdoptionPlayback(in: session)
        }
    }

    private func sampledLiveStreamPositions(in session: PlayerSession, identity: UUID,
                                            includingDirect: Bool = false) async throws -> [Int32: Int32] {
        try await sampledLiveStreamCheckpoint(in: session, identity: identity, includingDirect: includingDirect,
                                              captureRepeats: false).positions
    }

    private func sampledLiveStreamCheckpoint(in session: PlayerSession, identity: UUID,
                                             includingDirect: Bool = false, captureRepeats: Bool = true,
                                             retryBudget: Duration = .milliseconds(50)) async throws
        -> (positions: [Int32: Int32], currentVolumes: [Int32: Int32],
            repeats: [Int32: ScriptMachine.SavedFiniteRepeatSample]) {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: retryBudget)
        var attempts = 0
        while true {
            let streams = try await session.activeSavePlayback(for: identity, includingDirect: includingDirect)
            do {
                guard streams.allSatisfy({ audioSources[$0.key] == $0.value.source && audioPlaybackSteps[$0.key] == $0.value.step }) else {
                    throw ResourceError.rejected("player_stream_sample_identity_mismatch")
                }
                var positions: [Int32: Int32] = [:]
                var currentVolumes: [Int32: Int32] = [:]
                var repeats: [Int32: ScriptMachine.SavedFiniteRepeatSample] = [:]
                for (handle, playback) in streams {
                    guard let index = ScriptMachine.streamSaveChannelIndex(handle) else { continue }
                    guard let player = audio[handle] else {
                        throw ResourceError.rejected("player_stream_sample_channel_unavailable")
                    }
                    let normalizedVolume = Double(player.volume)
                    guard normalizedVolume.isFinite, (0...1).contains(normalizedVolume) else {
                        throw ResourceError.rejected("player_stream_sample_outside_profile")
                    }
                    currentVolumes[index] = Int32((normalizedVolume * 256).rounded(.toNearestOrEven))
                    if captureRepeats, let counter = audioCompletions[handle]?.repeats, counter.configuredRepeats > 0 {
                        guard let step = playback.step, let checkpoint = counter.checkpoint(player),
                              let sample = ScriptMachine.SavedFiniteRepeatSample(playbackStep: step,
                                  requested: checkpoint.requested, remaining: checkpoint.remaining,
                                  positionSeconds: checkpoint.seconds) else {
                            throw ResourceError.rejected("player_stream_sample_outside_profile")
                        }
                        positions[index] = sample.positionMilliseconds
                        repeats[index] = sample
                    } else {
                        positions[index] = try sampledStreamPosition(player).milliseconds
                    }
                }
                if attempts > 0, launch != nil {
                    FileHandle.standardError.write(Data("player_save_stream_samples_retried=\(attempts) live=\(positions.count)\n".utf8))
                }
                return (positions, currentVolumes, repeats)
            } catch ResourceError.rejected(let reason) where ["player_stream_sample_identity_mismatch",
                "player_stream_sample_channel_unavailable", "player_stream_sample_outside_profile"].contains(reason) {
                guard clock.now < deadline else { throw ResourceError.rejected(reason) }
                // The main actor can remove a finished player before its
                // completion receipt reaches the session actor.
                attempts += 1
                try await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    private func sampledStreamPositions(for handles: Set<UInt64>) throws -> [Int32: Int32] {
        var positions: [Int32: Int32] = [:]
        for handle in handles {
            guard let channel = ScriptMachine.streamSaveChannelIndex(handle) else { continue }
            guard let player = audio[handle], audioSources[handle] != nil else {
                throw ResourceError.rejected("player_stream_sample_channel_unavailable")
            }
            positions[channel] = try sampledStreamPosition(player).milliseconds
        }
        return positions
    }

    private func sampledStreamPansForSave() -> [Int32: ScriptMachine.SavedStreamPanSample] {
        let now = ContinuousClock().now
        var samples: [Int32: ScriptMachine.SavedStreamPanSample] = [:]
        for (key, fade) in soundFades where key.control == .pan {
            guard let index = ScriptMachine.streamSaveChannelIndex(key.channel), let step = fade.playbackStep,
                  audioPlaybackSteps[key.channel] == step, let player = audio[key.channel], player.isPlaying else { continue }
            samples[index] = .init(playbackStep: step, controlToken: fade.change.token,
                normalizedPan: player.pan, delay: fade.change.delay,
                elapsedMilliseconds: fade.issuedAt.duration(to: now) / .milliseconds(1), started: fade.delayedControlStarted)
        }
        return samples
    }

    private func sampledCurrentStreamVolumesForSave() -> [Int32: Int32] {
        var samples: [Int32: Int32] = [:]
        for (channel, player) in audio {
            guard let index = ScriptMachine.streamSaveChannelIndex(channel), player.isPlaying,
                  audioSources[channel] != nil, audioPlaybackSteps[channel] != nil else { continue }
            let normalizedVolume = Double(player.volume)
            guard normalizedVolume.isFinite, (0...1).contains(normalizedVolume) else { continue }
            samples[index] = Int32((normalizedVolume * 256).rounded(.toNearestOrEven))
        }
        return samples
    }

    private func sampledStreamVolumesForSave() -> [Int32: ScriptMachine.SavedDelayedVolumeSample] {
        let now = ContinuousClock().now
        var samples: [Int32: ScriptMachine.SavedDelayedVolumeSample] = [:]
        for (key, fade) in soundFades where key.control == .volume && fade.change.delay > 0 {
            guard let index = ScriptMachine.streamSaveChannelIndex(key.channel), let step = fade.playbackStep,
                  audioPlaybackSteps[key.channel] == step, audio[key.channel]?.isPlaying == true else { continue }
            samples[index] = .init(playbackStep: step, change: fade.change,
                elapsedMilliseconds: fade.issuedAt.duration(to: now) / .milliseconds(1),
                baselineGain: fade.delayedVolumeBaselineGain, started: fade.delayedControlStarted)
        }
        return samples
    }

    private func sampledStreamRepeatsForSave() -> [Int32: ScriptMachine.SavedFiniteRepeatSample] {
        var samples: [Int32: ScriptMachine.SavedFiniteRepeatSample] = [:]
        for (channel, player) in audio {
            guard let index = ScriptMachine.streamSaveChannelIndex(channel), let step = audioPlaybackSteps[channel],
                  let checkpoint = audioCompletions[channel]?.repeats.checkpoint(player) else { continue }
            samples[index] = .init(playbackStep: step, requested: checkpoint.requested,
                remaining: checkpoint.remaining, positionSeconds: checkpoint.seconds)
        }
        return samples
    }

    private func sampledStreamPosition(_ player: AVAudioPlayer) throws -> (seconds: Double, milliseconds: Int32) {
        let position = player.currentTime
        let duration = player.duration
        // AVAudioPlayer can report the exact endpoint while it is still
        // playing. The stored millisecond must remain a valid seek on load.
        let lastMillisecond = (duration * 1000).rounded(.up) - 1
        guard player.isPlaying, duration.isFinite, position >= 0, position <= duration,
              let milliseconds = Int32(exactly: min((position * 1000).rounded(.down), lastMillisecond)),
              milliseconds >= 0 else {
            throw ResourceError.rejected("player_stream_sample_outside_profile")
        }
        return (position, milliseconds)
    }

    private func thirdTitleInput(_ frame: PlayerState, label: String) throws -> PlayerSession.Input {
        guard let button = frame.titleButtonLabels.first(where: { $0.value == label }),
              let index = frame.titleButtons[button.key],
              let view = frame.layers.first(where: { $0.id == button.key }),
              !view.bounds.isEmpty && view.bounds.intersects(CGRect(x: 0, y: 0, width: 1280, height: 720)) else {
            throw ResourceError.rejected("third_menu_label_unavailable")
        }
        return .canvasClick(x: Int32(view.bounds.midX), y: Int32(view.bounds.midY), titleButton: index)
    }

    private func checkThirdMusic(_ frame: PlayerState) throws -> PlayerSession.Input? {
        let bars = frame.soundmodeBarControls
        guard let seek = bars.first(where: { $0.callbackName == "@@!seek" }),
              let volume = bars.first(where: { $0.callbackName == "@@!volume" }),
              volume.maximum == 100, !volume.locked,
              [seek, volume].allSatisfy({ bar in frame.layers.contains { $0.id == bar.handle } }) else {
            throw ResourceError.rejected("third_music_controls_missing_\(bars.count)")
        }
        func click(_ name: String, _ index: Int32) throws -> PlayerSession.Input {
            guard let button = frame.stopCallbackButtons.first(where: {
                $0.value.array == name && $0.value.index == index
            }), let view = frame.layers.first(where: { $0.id == button.key }), view.opacity > 0,
                CGRect(x: 0, y: 0, width: 1280, height: 720).contains(CGPoint(x: view.bounds.midX, y: view.bounds.midY))
            else { throw ResourceError.rejected("third_music_button_\(name)_\(index)") }
            return .scriptButtonClick(x: Int32(view.bounds.midX), y: Int32(view.bounds.midY), array: name, index: index)
        }
        defer { thirdMusicStage += 1 }
        if thirdMusicStage == 0 {
            guard seek.locked else { throw ResourceError.rejected("third_music_initial_seek") }
            thirdMusicVolume = volume.value
            return try click("soundbutton", 0)
        }
        guard let (channel, _) = channelTypes.first(where: { $0.value == 5 }),
              let player = audio[channel], player.isPlaying, player.volume == 0,
              let source = audioSources[channel], let original = thirdMusicVolume, !seek.locked,
              seek.maximum > 5000 else { throw ResourceError.rejected("third_music_playback_\(thirdMusicStage)") }
        let position = try sampledStreamPosition(player).milliseconds
        let level = busLevels[5] ?? -1
        let event = "third_music_test=\(thirdMusicStage) source=\(source.rangeSHA256) position=\(position) seek=\(seek.value) duration=\(seek.maximum) level=\(level) slider=\(volume.value)\n"
        FileHandle.standardError.write(Data(event.utf8))
        switch thirdMusicStage {
        case 1:
            thirdMusicFirst = source.rangeSHA256
            return .scriptBarValueChange(handle: volume.handle, value: original == 50 ? 40 : 50)
        case 2:
            guard volume.value != original else { throw ResourceError.rejected("third_music_volume_unchanged") }
            return .scriptBarValueChange(handle: volume.handle, value: original)
        case 3:
            guard volume.value == original else { throw ResourceError.rejected("third_music_volume_restore") }
            return .scriptBarValueChange(handle: seek.handle, value: seek.maximum / 2)
        case 4...7:
            let bounds = PlayerBarLayout(seek).hitRect
            return .thirdMusicClock(x: Int32(bounds.midX), y: Int32(bounds.midY))
        case 8:
            guard abs(Int64(position) - Int64(seek.maximum / 2)) < 4000,
                  abs(Int64(seek.value) - Int64(position)) < 1800 else {
                throw ResourceError.rejected("third_music_playhead_difference")
            }
            return try click("controlbutton", 2)
        case 9:
            guard source.rangeSHA256 != thirdMusicFirst else { throw ResourceError.rejected("third_music_next") }
            return try click("controlbutton", 0)
        case 10:
            guard source.rangeSHA256 == thirdMusicFirst else { throw ResourceError.rejected("third_music_previous") }
            return nil
        default: throw ResourceError.rejected("third_music_navigation_limit")
        }
    }

    private func checkExtraInput(_ frame: PlayerState, mode: String, label: String) throws -> PlayerSession.Input? {
        if mode == "sound", thirdTestStage == 2, let input = try checkThirdMusic(frame) { return input }
        if mode != "sound", thirdTestStage == 2 {
            let pages = frame.stopCallbackButtons.filter { $0.value.array == "pagebutton" }
            let count = mode == "album" ? 3 : 2
            let expected = thirdExtraPage % count
            guard pages.count == count, let current = pages.first(where: { $0.value.index == Int32(expected) }),
                  frame.checkedLoadPageButtons.contains(current.key) else {
                throw ResourceError.rejected("third_extra_page_\(expected)_available_\(pages.count)")
            }
            FileHandle.standardError.write(Data("third_page=\(mode) index=\(expected) buttons=\(pages.count)\n".utf8))
            if thirdExtraPage < count {
                let index = Int32((thirdExtraPage+1) % count)
                guard let key = pages.first(where: { $0.value.index == index })?.key,
                      let view = frame.layers.first(where: { $0.id == key && $0.opacity > 0 }) else {
                    throw ResourceError.rejected("third_extra_page_not_visible")
                }
                thirdExtraPage += 1
                return .scriptButtonClick(x: Int32(view.bounds.midX), y: Int32(view.bounds.midY),
                                          array: "pagebutton", index: index)
            }
        }
        defer { thirdTestStage += 1 }
        guard thirdTestStage <= 4 else { throw ResourceError.rejected("third_extra_navigation_limit") }
        switch thirdTestStage {
        case 0: return try thirdTitleInput(frame, label: "相册")
        case 1:
            guard Set(frame.titleButtonLabels.values).isSuperset(of: Set(ThirdDesktop.extraChecks.values)) else {
                throw ResourceError.rejected("third_extra_modes_missing")
            }
            return try thirdTitleInput(frame, label: label)
        case 2:
            guard let location = frame.status.currentLocation,
                  location.sourceFile.lowercased().contains("/\(mode)mode/"),
                  let back = frame.stopCallbackButtons.first(where: { $0.value.array.lowercased() == "button" && $0.value.index == 0 }),
                  let view = frame.layers.first(where: { $0.id == back.key }),
                  view.containsInteractivePoint(CGPoint(x: 1210, y: 695)) else {
                throw ResourceError.rejected("third_extra_return_unavailable")
            }
            let visible = NSApp.windows.contains { $0.isVisible && $0.frame.width > 500 }
            let event = "third_extra=\(mode) layers=\(frame.layers.count) buttons=\(frame.stopCallbackButtons.count) visible=\(visible)\n"
            FileHandle.standardError.write(Data(event.utf8))
            return .scriptButtonClick(x: Int32(view.bounds.midX), y: Int32(view.bounds.midY),
                                      array: back.value.array, index: back.value.index)
        case 3 where !frame.canStartFromTitle:
            return try thirdTitleInput(frame, label: "返回")
        default:
            guard frame.canStartFromTitle else { throw ResourceError.rejected("third_extra_return_failed") }
            FileHandle.standardError.write(Data("third_extra_returned=1\n".utf8))
            thirdCheckFinishing = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { NSApp.terminate(nil) }
            return nil
        }
    }

    private func checkThirdConfiguration(_ frame: PlayerState, session: PlayerSession) async throws {
        thirdCheckFinishing = true
        let bars = frame.soundmodeBarControls
        FileHandle.standardError.write(Data("third_config_bars=\(bars.count)\n".utf8))
        try await Task.sleep(for: .milliseconds(550))
        ThirdDesktop.inspectWindow("config")
        let originalMusic = frame.buses.levels[0]
        guard bars.count == 9, Set(bars.map(\.callbackName)).count == 9 else {
            throw ResourceError.rejected("third_config_slider_missing")
        }
        for control in bars {
            let layout = PlayerBarLayout(control)
            guard !control.locked, control.maximum == 20, control.knob != nil else {
                throw ResourceError.rejected("third_config_slider_profile")
            }
            for value in 0...control.maximum {
                let x = CGFloat(layout.knob(at: value).x + 16) - layout.hitRect.minX
                guard layout.value(at: x / layout.hitRect.width) == value else {
                    throw ResourceError.rejected("third_config_slider_geometry")
                }
            }
            let temporary = control.value == 0 ? 1 : control.value - 1
            for value in [temporary, control.value] {
                try await drive(session, input: .scriptBarValueChange(handle: control.handle, value: value))
                guard let current = state, current.isSystemLoadFrame,
                      current.soundmodeBarControls.first(where: { $0.handle == control.handle })?.value == value else {
                    throw ResourceError.rejected("third_config_slider_mismatch")
                }
                if control.callbackName == "@@!bgmvolume" {
                    let changed = current.buses.levels[0] ?? -1
                    let record = "third_music_slider=\(value) initial=\(originalMusic ?? -1) script=\(changed) host=\(busLevels[0] ?? -1)\n"
                    FileHandle.standardError.write(Data(record.utf8))
                }
                if control.callbackName == "@@!windowalpha" {
                    let alpha = UInt8(value * 255 / control.maximum)
                    let matches = current.layers.filter { layer in
                        guard let textures = layer.dialogueFrameTextures, textures.count == 3,
                              layer.messageSurfaceOrigin != nil else { return false }
                        return textures[0].alpha == 255 && textures[1].alpha == alpha && textures[2].alpha == 255
                    }
                    guard matches.count == 2 else { throw ResourceError.rejected("third_config_preview_alpha") }
                    FileHandle.standardError.write(Data("third_config_preview=\(alpha) surfaces=\(matches.count)\n".utf8))
                }
            }
            FileHandle.standardError.write(Data("third_config_checked=\(control.callbackName) positions=21 restored=\(control.value)\n".utf8))
        }
        guard state?.soundmodeBarControls.map(\.value) == bars.map(\.value) else {
            throw ResourceError.rejected("third_config_slider_restore_mismatch")
        }
        FileHandle.standardError.write(Data("third_config_slider_restored=1\n".utf8))
        // The original Return button is centered in the lower right. Match
        // a rendered and interactable script control before sending a click.
        let point = CGPoint(x: 1210, y: 695)
        guard let current = state, let layer = current.layers.last(where: {
            current.stopCallbackButtons[$0.id] != nil && $0.containsInteractivePoint(point)
        }), let target = current.stopCallbackButtons[layer.id] else {
            throw ResourceError.rejected("third_config_return_missing")
        }
        try await drive(session, input: .scriptButtonClick(x: Int32(layer.bounds.midX), y: Int32(layer.bounds.midY),
                                                          array: target.array, index: target.index))
        guard let title = state, !title.isSystemLoadFrame, title.canStartFromTitle else {
            throw ResourceError.rejected("third_config_return_failed")
        }
        FileHandle.standardError.write(Data("third_config_returned=1\n".utf8))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { NSApp.terminate(nil) }
    }

    private func drive(_ session: PlayerSession, input: PlayerSession.Input? = nil) async throws {
        if launch?.checkDialogueSaveWrite == true, !dialogueSaveProbeCompleted,
           launch?.checkDialogueSaveOverwrite != true,
           let slot = launch?.checkLoadConfirmationSlot {
            try await session.requireSaveSlotAbsent(named: slot)
        }
        var pending = input
        var choiceAwaitingReceipt: Int32?
        var beforeDialogueLoad: PlayerState?
        var beforeQuickSave: PlayerState?
        var beforeQuickLoad: PlayerState?
        let quickLoadConfirmation: Bool?
        if case .loadConfirmation = input { quickLoadConfirmation = nil }
        else { quickLoadConfirmation = launch?.checkQuickLoadConfirmation ?? launch?.checkAutosaveRecoveryResponse }
        var saveWriteProbeStarted = false
        var saveWriteDialogueClicksRemaining = launch?.checkDialogueSaveWriteClickCount ?? 0
        var timedWaitSaveProbeAdvanceCount = 0
        var visibleCutinWaits = 0
        var readyCutinWaits = 0
        var selectableCutinWaits = 0
        var dialogueLoadLoopingAudio: [UInt64: AVAudioPlayer] = [:]
        var checkedAudioResume = false
        var reopeningLoadMenu = false
        var adoptedMovieClickStep: Int?
        var startupBackupProbeChoiceUsed = false
        var startupBackupProbeClicks = 0
        var startupBackupProbePriorStep: Int?
        var macExceptionBackupProbeTriggered = false
        var saveCheckStreamTransitions: [StreamChannelTransition] = []
        var saveCheckStreamTransitionsOmitted = 0
        func recordSaveStreamState(_ state: PlayerState) {
            if launch?.checkDialogueSaveWrite == true {
                let live = state.activeSoundChannels.compactMap(ScriptMachine.streamSaveChannelIndex).sorted()
                let hosted = audio.keys.compactMap(ScriptMachine.streamSaveChannelIndex).sorted()
                FileHandle.standardError.write(Data(
                    "player_save_stream_state phase=\(state.status.phase) steps=\(state.status.steps) depth=\(state.status.callDepth) line=\(state.status.currentLocation?.lineNumber ?? 0) live=\(live) host=\(hosted) request_channel=\(state.soundChannel.flatMap(ScriptMachine.streamSaveChannelIndex).map(String.init) ?? "-")\n".utf8))
            }
        }
        func recordStreamTransitions() async throws {
            let (transitions, omitted) = await session.takeSaveStreamChannelTransitions()
            guard omitted == 0 else {
                throw ResourceError.rejected("player_stream_transition_history_incomplete")
            }
            if launch?.checkDialogueSaveWrite == true {
                let remaining = max(0, 4096 - saveCheckStreamTransitions.count)
                if remaining > 0 {
                    saveCheckStreamTransitions.append(contentsOf: transitions.prefix(remaining))
                }
                saveCheckStreamTransitionsOmitted += max(0, transitions.count - remaining)
            }
        }
        let captureCheckpointScene: @MainActor @Sendable (PlayerState, Int32) throws -> Data = { scene, priority in
            try captureScenePNG(scene, through: priority, showPointerHover: false)
        }
        func run(input: PlayerSession.Input? = nil, streamPositions: [Int32: Int32] = [:],
                 streamPans: [Int32: ScriptMachine.SavedStreamPanSample] = [:],
                 streamVolumes: [Int32: ScriptMachine.SavedDelayedVolumeSample] = [:],
                 streamCurrentVolumes: [Int32: Int32]? = nil,
                 streamRepeats: [Int32: ScriptMachine.SavedFiniteRepeatSample] = [:]) async throws -> PlayerState {
            defer {
                if self.session === session { acceptsTimedWindowControl = false }
            }
            return try await session.run(input: input, streamPositions: streamPositions, streamPans: streamPans,
                streamVolumes: streamVolumes,
                streamCurrentVolumes: streamCurrentVolumes ?? sampledCurrentStreamVolumesForSave(),
                streamRepeats: streamRepeats,
                presentTimedFrame: presentTimedFrame, captureScene: captureCheckpointScene, exchangeStreams: exchangeStreams)
        }
        while true {
            let positions: [Int32: Int32]
            if let current = state, current.isSystemSaveTask {
                positions = (try? await sampledLiveStreamPositions(in: session, identity: current.playbackIdentity)) ?? [:]
            } else {
                positions = (try? sampledStreamPositions(for: Set(audio.keys))) ?? [:]
            }
            try Task.checkCancellation()
            if case .choice(let selectedIndex) = pending {
                choiceAwaitingReceipt = selectedIndex
            }
            var next = try await run(input: pending,
                streamPositions: positions,
                streamPans: sampledStreamPansForSave(), streamVolumes: sampledStreamVolumesForSave(),
                streamRepeats: sampledStreamRepeatsForSave())
            try await recordStreamTransitions()
            recordSaveStreamState(next)
            if Task.isCancelled {
                next.movie?.remove()
                throw CancellationError()
            }
            if next.status.phase == .waitingForSoundPosition {
                guard let request = await session.pendingSoundPositionRequest(),
                      let player = audio[request.channel],
                      audioSources[request.channel] == request.source,
                      audioPlaybackSteps[request.channel] == request.playbackStep else {
                    throw ResourceError.rejected("player_sound_position_identity_mismatch")
                }
                let position = try sampledStreamPosition(player).milliseconds
                try await session.acknowledgeSoundPosition(position, for: request)
                pending = nil
                continue
            }
            if next.status.phase == .waitingForSoundSeek {
                guard let request = await session.pendingSoundSeekRequest(),
                      let player = audio[request.channel],
                      audioSources[request.channel] == request.source,
                      audioPlaybackSteps[request.channel] == request.playbackStep else {
                    throw ResourceError.rejected("player_sound_seek_identity_mismatch")
                }
                seek(player, to: request.milliseconds)
                let actual = Int32((player.currentTime * 1000).rounded(.down))
                guard actual >= 0, abs(Int64(actual) - Int64(request.milliseconds)) <= 100 else {
                    throw ResourceError.rejected("player_sound_seek_unacknowledged")
                }
                try await session.acknowledgeSoundSeek(request)
                pending = nil
                continue
            }
            if next.isSystemLoadFrame {
                if launch != nil {
                    func hitRegions(_ handles: Set<UInt64>) -> String {
                        next.layers.filter { handles.contains($0.id) }.map { layer in
                            "\(layer.id):\(Int(layer.bounds.minX)),\(Int(layer.bounds.minY)),\(Int(layer.bounds.maxX)),\(Int(layer.bounds.maxY))"
                        }.joined(separator: ";")
                    }
                    FileHandle.standardError.write(Data(
                        "player_system_task_hit_regions load=[\(hitRegions(next.loadMenuButtons))] save=[\(hitRegions(next.saveMenuButtons))] log=[\(hitRegions(next.dialogueLogButtons))]\n".utf8))
                    FileHandle.standardError.write(Data(
                        "player_system_task_navigation page_indices=\(next.loadPageIndices.values.sorted()) accessible_slots=\(next.systemTaskSlotAccessibilityLabels.count)\n".utf8))
                }
                show(next)
                return
            }
            synchronizePlaybackIdentity(next)
            while let source = next.soundSource, let channel = next.soundChannel {
                if launch?.checkDialogueSaveWrite == true {
                    FileHandle.standardError.write(Data(
                        "player_save_audio_request channel=\(ScriptMachine.streamSaveChannelIndex(channel) ?? -1) kind=\(ScriptMachine.streamSaveChannelIndex(channel) == nil ? "direct" : "stream") source_sha256=\(source.rangeSHA256) preserve=\(next.soundPreservesPosition)\n".utf8))
                }
                let current = audio[channel]
                let reuse = next.soundPreservesPosition && current?.isPlaying == true &&
                    audioSources[channel] == source
                let prepared = await session.takePreparedSaveAudio(channel: channel, source: source,
                                                                   identity: next.playbackIdentity)
                if Task.isCancelled {
                    prepared?.stop()
                    throw CancellationError()
                }
                let player: AVAudioPlayer
                let completion: PlayerAudioCompletion
                if let prepared {
                    player = prepared.player
                    completion = prepared.completion
                } else if reuse, let current, let currentCompletion = audioCompletions[channel] {
                    player = current
                    completion = currentCompletion
                } else {
                    guard !reuse else { throw ResourceError.rejected("player_stream_completion_unavailable") }
                    let sound = try await session.convertedAudio(source)
                    try Task.checkCancellation()
                    player = try AVAudioPlayer(data: sound)
                    completion = PlayerAudioCompletion()
                }
                let playbackIdentity = next.playbackIdentity
                let playbackID = completion.playbackID
                if !reuse {
                    try await session.registerSoundPlayback(playbackID, channel: channel, source: source, identity: playbackIdentity)
                    try Task.checkCancellation()
                }
                applySoundState(next, excludingSeekFor: channel)
                let previousTime = player.currentTime
                let gain: Float
                if reuse {
                    gain = audioGains[channel] ?? 1
                } else {
                    try PlayerMovie.validateDuration(player.duration)
                    player.pan = normalizedPan(next.immediateSoundPans[channel] ?? 0)
                    gain = normalizedVolume(next.soundInitialVolume ?? next.immediateSoundVolumes[channel] ?? 256)
                    player.volume = audibleLevel(gain, channel: channel, master: masterGain)
                }
                if prepared == nil, let seconds = next.soundSeekSeconds[channel] {
                    seek(player, toSeconds: seconds)
                } else if prepared == nil, let position = next.soundSeeks[channel] {
                    seek(player, to: position)
                }
                let playbackStartStep = (reuse ? audioPlaybackSteps[channel] : nil) ?? next.status.steps
                completion.channel = channel
                completion.update { [weak completion] identity, error in
                    guard let channel = completion?.channel,
                          let current = audio[channel], ObjectIdentifier(current) == identity,
                          audioPlaybackSteps[channel] == playbackStartStep else { return }
                    removeAudio(channel: channel)
                    if let error {
                        issue = "音频播放 · \(error)"
                        if ThirdDesktop.check != nil {
                            FileHandle.standardError.write(Data("player_audio_error=completion channel=\(channel)\n".utf8))
                        }
                    }
                    Task { await session.soundCompleted(playbackID, playbackStartStep: playbackStartStep, identity: playbackIdentity) }
                }
                player.delegate = completion
                if prepared == nil { completion.repeats.configure(next.soundRepeatCount, player: player) }
                guard prepared != nil || reuse || player.play() else { throw ResourceError.rejected("player_audio_start_failed") }
                if launch?.checkExperimentalSaveAdoption == true,
                   let position = next.soundSeeks[channel] ?? next.soundSeekSeconds[channel].map({
                       Int32(($0 * 1000).rounded(.toNearestOrEven))
                   }) {
                    let requestedSeconds = next.soundSeekSeconds[channel] ?? Double(position) / 1000
                    guard let sampled = try? sampledStreamPosition(player),
                          let savedChannel = ScriptMachine.streamSaveChannelIndex(channel),
                          abs(Int64(sampled.milliseconds) - Int64(position)) <= 100 else {
                        if !reuse { completion.repeats.stop(player) }
                        throw ResourceError.rejected("player_save_stream_position_probe_failed")
                    }
                    FileHandle.standardError.write(Data("player_save_stream_started seek_seconds=\(requestedSeconds) seek_ms=\(position) actual_seconds=\(sampled.seconds) sampled_ms=\(sampled.milliseconds) save_channel=\(savedChannel) playing=true initial_gain=\(gain) target=\(next.soundVolumeChanges[channel]?.target ?? -1) fade_ms=\(next.soundVolumeChanges[channel]?.duration ?? 0) pan=\(player.pan)\n".utf8))
                }
                if launch?.checkExperimentalSaveAdoption == true, next.status.steps == 0,
                   next.soundSeeks[channel] == nil, next.soundSeekSeconds[channel] == nil {
                    FileHandle.standardError.write(Data("player_save_direct_started loops=\(completion.repeats.configuredRepeats) playing=\(player.isPlaying) gain=\(gain)\n".utf8))
                }
                if !reuse {
                    cancelSoundFades(channel: channel)
                    if let current, let oldCompletion = audioCompletions[channel] {
                        oldCompletion.channel = nil
                        oldCompletion.repeats.stop(current)
                    } else { current?.stop() }
                }
                audio[channel] = player
                audioSources[channel] = source
                audioPlaybackSteps[channel] = playbackStartStep
                audioCompletions[channel] = completion
                audioGains[channel] = gain
                if ThirdDesktop.check != nil {
                    let bus = channelTypes[channel] ?? -1
                    let level = busLevels[bus] ?? -1
                    let mix = audibleLevel(gain, channel: channel, master: 1)
                    let duration = Int((player.duration * 1000).rounded())
                    let log = "third_audio_start=\(source.rangeSHA256) channel=\(channel) steps=\(next.status.steps) bus=\(bus) level=\(level) envelope=\(gain) premute=\(mix) volume=\(player.volume) duration=\(duration) repeats=\(next.soundRepeatCount) playing=\(player.isPlaying)\n"
                    FileHandle.standardError.write(Data(log.utf8))
                }
                if launch?.checkDialogueSaveWrite == true {
                    FileHandle.standardError.write(Data(
                        "player_save_audio_host_started channel=\(ScriptMachine.streamSaveChannelIndex(channel) ?? -1) playing=\(player.isPlaying) audio_key_count=\(audio.count)\n".utf8))
                }
                if launch?.replayRoute == true, !reuse {
                    FileHandle.standardError.write(Data(
                        "player_route_audio_started channel=\(channel) sha256=\(source.rangeSHA256) loops=\(completion.repeats.configuredRepeats) steps=\(playbackStartStep) preserve_requested=\(next.soundPreservesPosition)\n".utf8))
                }
                if let change = next.soundVolumeChanges[channel] {
                    applySoundChange(change, channel: channel, control: .volume, identity: playbackIdentity)
                }
                if let change = next.soundPanChanges[channel] {
                    applySoundChange(change, channel: channel, control: .pan, identity: playbackIdentity)
                }
                if launch?.checkAudioResume == true, reuse, previousTime > 0.02,
                   next.soundSeeks[channel] == nil, player.currentTime >= previousTime {
                    checkedAudioResume = true
                    FileHandle.standardError.write(Data("player_audio_resume_verified=1 steps=\(next.status.steps)\n".utf8))
                }
                if prepared != nil, !player.isPlaying {
                    // A short sound may finish while still muted, before its delegate is attached.
                    removeAudio(channel: channel)
                    await session.soundCompleted(playbackID, playbackStartStep: playbackStartStep,
                                                 identity: playbackIdentity)
                }
                let durationMilliseconds: Int32?
                if ScriptMachine.streamSaveChannelIndex(channel) != nil,
                   player.duration.isFinite, player.duration > 0 {
                    let milliseconds = (player.duration * 1000).rounded(.down)
                    durationMilliseconds = milliseconds > 0 ? Int32(exactly: milliseconds) : nil
                } else {
                    durationMilliseconds = nil
                }
                next = try await run(input: .soundStarted(durationMilliseconds: durationMilliseconds),
                    streamPositions: (try? sampledStreamPositions(for: Set(audio.keys))) ?? [:])
                try await recordStreamTransitions()
                recordSaveStreamState(next)
                if Task.isCancelled {
                    next.movie?.remove()
                    throw CancellationError()
                }
            }
            if next.status.phase == .waitingForSoundPosition || next.status.phase == .waitingForSoundSeek {
                pending = nil
                continue
            }
            applySoundState(next)
            if currentReplay?.saveURL != nil, next.status.phase == .waitingForEvent,
               !next.isSystemLoadFrame, !next.isTerminal,
               let streams = try? await sampledLiveStreamCheckpoint(in: session, identity: next.playbackIdentity,
                                                                    includingDirect: true, retryBudget: .zero) {
                await session.recordMacExceptionBackupSample(identity: next.playbackIdentity, steps: next.status.steps,
                    sample: .init(thumbnail: Data(), streamPositions: streams.positions,
                                  streamPans: sampledStreamPansForSave(), streamVolumes: sampledStreamVolumesForSave(),
                                  streamCurrentVolumes: streams.currentVolumes,
                                  streamRepeats: streams.repeats))
            }
            if launch?.checkMacExceptionBackup == true, !macExceptionBackupProbeTriggered,
               startedFromLaunch, next.status.phase == .waitingForEvent, !next.canStartFromTitle,
               !next.isTerminal, !next.waitingForChoice, !next.messages.isEmpty {
                macExceptionBackupProbeTriggered = true
                if ProcessInfo.processInfo.environment["MANGEKYOU_TEST_EXCEPTION_STALE_AUDIO"] == "1",
                   let channel = audioPlaybackSteps.keys.sorted().first(where: {
                       ScriptMachine.streamSaveChannelIndex($0) != nil
                   }) {
                    audioPlaybackSteps.removeValue(forKey: channel)
                    FileHandle.standardError.write(Data("player_mac_exception_backup_probe_stale_audio=1\n".utf8))
                }
                try await session.injectMacExceptionBackupFailureForTesting()
                FileHandle.standardError.write(Data(
                    "player_mac_exception_backup_probe_injected=1 steps=\(next.status.steps)\n".utf8))
                pending = nil
                continue
            }
            show(next)
            if ThirdDesktop.check == "journey", startedFromLaunch, next.waitingForClick,
               !next.waitingForChoice, !next.isSystemLoadFrame, !thirdCheckFinishing {
                guard let whereAt = next.status.currentLocation, thirdLastClickStep != next.status.steps else {
                    throw ResourceError.rejected("third_unrecognized_indefinite_wait")
                }
                // The same non-dialogue click that Fast03 counts in its input
                // budget. No text is committed and no choice is consumed.
                thirdLastClickStep = next.status.steps
                thirdClickWaits += 1
                let event = "third_click_wait=\(thirdClickWaits) after=\(thirdTestStage) source=\(whereAt.sourceSHA256) line=\(whereAt.lineNumber)\n"
                FileHandle.standardError.write(Data(event.utf8))
                try await Task.sleep(for: .milliseconds(ThirdDesktop.timedJourney ? 300 : 12))
                pending = .canvasClick(x: 640, y: 640, titleButton: nil)
                continue
            }
            if let check = ThirdDesktop.check, !thirdCheckFinishing,
               next.status.phase == .waitingForEvent, let folder = currentReplay?.saveURL {
                if let label = ThirdDesktop.extraChecks[check] {
                    do {
                        try await Task.sleep(for: .milliseconds(280))
                        if let input = try checkExtraInput(next, mode: check, label: label) {
                            pending = input
                            continue
                        }
                    } catch {
                        FileHandle.standardError.write(Data("player_error=\(error)\n".utf8))
                        DispatchQueue.main.async { NSApp.terminate(nil) }
                    }
                    return
                }
                if ["walk", "live", "config", "journey", "reveal", "history"].contains(check), next.canStartFromTitle, !startedFromLaunch {
                    let target = check == "config" ? next.titleButtonLabels.first { $0.value == "设置" }?.key
                        : next.titleStartButton
                    guard let id = target, let index = next.titleButtons[id],
                          let button = next.layers.first(where: { $0.id == id }) else {
                        throw ResourceError.rejected("third_title_control_missing")
                    }
                    startedFromLaunch = true
                    let point = button.bounds
                    guard point.width > 0, point.height > 0 else { throw ResourceError.rejected("third_start_hit_area") }
                    pending = .canvasClick(x: Int32(point.midX), y: Int32(point.midY), titleButton: index)
                    continue
                }
                if check == "history", startedFromLaunch, !next.canStartFromTitle, !next.isSystemLoadFrame,
                   !next.waitingForChoice, !next.messages.isEmpty {
                    thirdTestStage += 1
                    if thirdTestStage < 32 {
                        pending = .canvasClick(x: 640, y: 640, titleButton: nil)
                    } else {
                        guard thirdTestStage == 32, next.canOpenDialogueLog else {
                            throw ResourceError.rejected("third_history_shortcut_unavailable")
                        }
                        pending = .openDialogueLog(playback: next.playbackIdentity, steps: next.status.steps)
                    }
                    continue
                }
                if check == "controls", startedFromLaunch, !next.canStartFromTitle, !next.waitingForChoice {
                    if thirdTestStage == 0, let handle = next.windowViewButton {
                        thirdTestStage = 1
                        pending = .windowViewButton(handle)
                        continue
                    } else if thirdTestStage == 1 && next.dialogueWindowHidden {
                        thirdTestStage = 2
                        pending = .restoreDialogueWindow
                        continue
                    } else if thirdTestStage == 2 && !next.dialogueWindowHidden && !next.messages.isEmpty {
                        thirdTestStage = 3
                        pending = .click
                        continue
                    } else if (thirdTestStage == 3 || thirdTestStage == 4) && !next.messages.isEmpty {
                        let active = thirdTestStage == 4
                        guard next.dialogueAutoActive == active,
                              let target = next.stopCallbackButtons.first(where: {
                                  $0.value.array == "sysbutton" && $0.value.index == 2
                              }), let view = next.layers.first(where: { $0.id == target.key && $0.opacity > 0 }) else {
                            throw ResourceError.rejected("third_autoplay_button_\(thirdTestStage)")
                        }
                        thirdTestStage += 1
                        pending = .scriptButtonClick(x: Int32(view.bounds.midX), y: Int32(view.bounds.midY),
                                                     array: target.value.array, index: target.value.index)
                        continue
                    } else if thirdTestStage == 5 && !next.messages.isEmpty && !next.dialogueAutoActive {
                        FileHandle.standardError.write(Data("third_auto=started_and_stopped\n".utf8))
                        thirdCheckFinishing = true
                        canvasPointer = CGPoint(x: 960, y: 48)
                        FileHandle.standardError.write(Data("third_controls=hidden_restored_advanced\n".utf8))
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                            canvasPointer = CGPoint(x: 960, y: 48)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { ThirdDesktop.inspectWindow("controls") }
                        }
                        return
                    }
                    throw ResourceError.rejected("third_dialogue_control_unavailable")
                }
                if check == "journey", startedFromLaunch, next.canStartFromTitle {
                    try await session.recordThirdEndpoint()
                    thirdCheckFinishing = true
                    ThirdDesktop.finishJourney(count: thirdTestStage, choices: choiceCursor, returned: true)
                    return
                }
                if check == "journey", startedFromLaunch, next.waitingForChoice {
                    guard ThirdDesktop.journeyChoices.indices.contains(choiceCursor) else {
                        throw ResourceError.rejected("third_journey_no_input")
                    }
                    let item = ThirdDesktop.journeyChoices[choiceCursor]
                    guard next.choices.contains(item) else { throw ResourceError.rejected("third_journey_choice_unavailable") }
                    let visible = next.layers.filter { $0.thirdChoice && $0.opacity > 0 && next.visibleChoiceButtons[$0.id] != nil }
                    let canvas = CGRect(x: 0, y: 0, width: 1280, height: 720)
                    guard visible.count == next.choices.count,
                          visible.allSatisfy({ layer in
                              guard let index = next.visibleChoiceButtons[layer.id], let text = next.choiceText[index] else { return false }
                              let rect = layer.hitArea
                              return !text.isEmpty && layer.hoverImage != nil && canvas.contains(rect) &&
                                  rect.midX == 640 && rect.width == 570 && rect.height == 50
                          }),
                          let selected = visible.first(where: { next.visibleChoiceButtons[$0.id] == item }) else {
                        throw ResourceError.rejected("third_choice_not_on_canvas")
                    }
                    let hit = CGPoint(x: selected.hitArea.midX, y: selected.hitArea.midY)
                    let matches = visible.filter { $0.containsInteractivePoint(hit) }
                    guard matches.count == 1, matches.first?.id == selected.id else {
                        throw ResourceError.rejected("third_choice_hit_collision")
                    }
                    let position = "third_choice_hit=\(item) x=\(Int(hit.x)) y=\(Int(hit.y)) visible=\(visible.count)\n"
                    FileHandle.standardError.write(Data(position.utf8))
                    let trace = "third_choice=\(item) index=\(choiceCursor) at=\(thirdTestStage) options=\(next.choices.count)\n"
                    FileHandle.standardError.write(Data(trace.utf8))
                    choiceCursor += 1
                    pending = .choice(item)
                    continue
                }
                if startedFromLaunch, !next.canStartFromTitle, !next.waitingForChoice, !next.messages.isEmpty,
                   check == "walk" || check == "live" || check == "shelf" || check == "journey" || check == "reveal" {
                    thirdTestStage += 1
                    let hash = Data(next.messages.joined(separator: "\n").utf8).sha256Hex
                    let history = await session.dialogueHistory()
                    let line = history.last.map { Data($0.text.utf8).sha256Hex } ?? "-"
                    let trace = "third_dialogue=\(thirdTestStage) sha256=\(hash) audio=\(audio.count) history=\(history.count) text=\(line)\n"
                    FileHandle.standardError.write(Data(trace.utf8))
                    if ThirdDesktop.timedJourney {
                        try await session.waitForThirdVoice(present: presentTimedFrame)
                    }
                    // Check one non-interactive manual plate only after
                    // reaching its actual script line through the first choice.
                    if check == "journey", thirdTestStage == 907,
                       line == "4e1513c844c8471ae3b6ba714ad96f248fbc105dc822093dbd36fb674de6a45c" {
                        FileHandle.standardError.write(Data("third_skip_available=\(thirdSkipInput(next) != nil)\n".utf8))
                        canvasPointer = nil
                        hoveredButton = nil
                        try await Task.sleep(for: .milliseconds(400))
                        ThirdDesktop.inspectWindow(check)
                    }
                    if check == "journey" && thirdTestStage >= ThirdDesktop.journeyLimit {
                        thirdCheckFinishing = true
                        ThirdDesktop.finishJourney(count: thirdTestStage, choices: choiceCursor, returned: false)
                        return
                    }
                    if check == "journey" || thirdTestStage < (check == "shelf" ? 2 : (check == "reveal" ? 3 : 32)) {
                        try await Task.sleep(for: .milliseconds(check == "live" ? 600 : (check == "journey" ? 12 : 30)))
                        pending = .canvasClick(x: 640, y: 640, titleButton: nil)
                        continue
                    }
                    thirdCheckFinishing = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        if check == "shelf", let current = state {
                            showThirdSlots(writing: true, frame: current)
                            if let original = thirdShelf {
                                switchThirdPage(ThirdSlot.pages - 1, for: original)
                                if let last = thirdShelf, last.slots.last?.id == ThirdSlot.count {
                                    switchThirdPage(0, for: last)
                                    if thirdShelf?.slots.first?.id == 1 {
                                        FileHandle.standardError.write(Data("third_pages=15 slots=120 restored=1\n".utf8))
                                    }
                                }
                            }
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                                guard thirdShelf != nil else {
                                    FileHandle.standardError.write(Data("third_window_missing=1\n".utf8))
                                    NSApp.terminate(nil)
                                    return
                                }
                                ThirdDesktop.inspectWindow(check)
                                thirdShelf = nil
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { NSApp.terminate(nil) }
                            }
                        } else { ThirdDesktop.inspectWindow(check) }
                    }
                    return
                }
                if check == "restore", next.canStartFromTitle, thirdTestStage == 0 {
                    let slot = try ThirdSlot.testSelection(SafeDirectory(folder))
                    startedFromLaunch = true
                    thirdTestStage = 1
                    pending = .thirdRestore(slot)
                    continue
                }
                if startedFromLaunch, !next.canStartFromTitle, !next.waitingForChoice, !next.messages.isEmpty,
                   check == "save" || check == "restore" {
                    if check == "save", thirdTestStage < 1 {
                        thirdTestStage += 1
                        pending = .click
                        continue
                    }
                    let body = Data(next.messages.joined(separator: "\n").utf8).sha256Hex
                    FileHandle.standardError.write(Data("third_slot_stage=\(thirdTestStage) digest=\(body)\n".utf8))
                    if check == "save" {
                        let slot = try ThirdSlot.testSelection(SafeDirectory(folder))
                        guard slot.expected == nil else { throw ResourceError.rejected("third_test_expected_empty") }
                        try await saveThird(slot, in: session, frame: next)
                    } else if thirdTestStage == 1 {
                        thirdTestStage += 1
                        pending = .click
                        continue
                    }
                    thirdCheckFinishing = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        if check == "save", ThirdSlot.testIndex == ThirdSlot.count, let current = state {
                            thirdPage = ThirdSlot.pages - 1
                            showThirdSlots(writing: false, frame: current)
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                                guard let slot = thirdShelf?.slots.last, slot.id == ThirdSlot.count,
                                      slot.expected != nil, let preview = slot.thumbnail, NSImage(data: preview) != nil else {
                                    FileHandle.standardError.write(Data("player_error=third_saved_thumbnail_missing\n".utf8))
                                    NSApp.terminate(nil)
                                    return
                                }
                                FileHandle.standardError.write(Data("third_saved_thumbnail=120 page=15\n".utf8))
                                ThirdDesktop.inspectWindow(check)
                            }
                        } else { ThirdDesktop.inspectWindow(check) }
                    }
                    return
                }
            }
            if next.titleQuitCompleted {
                if let reason = next.titleQuitCleanupIssue {
                    issue = "退出清理报告了问题。\n\(Self.playbackMessage(reason))"
                } else {
                    // Let the current input handler finish before AppKit requests termination.
                    DispatchQueue.main.async { NSApp.terminate(nil) }
                }
                return
            }
            let exitProbe = launch?.checkWindowClose ?? launch?.checkApplicationQuit
            if (launch?.checkTitleQuitResponse != nil || launch?.recoverAutosaveSlot != nil ||
                (exitProbe != nil && exitProbe != .prompt)),
               next.isWaitingForStartupBackupConfirmation {
                pending = .loadConfirmation(exitProbe == .failedRecovery)
                continue
            }
            if next.canStartFromTitle, let reason = await session.takeStartupBackupRecoveryIssue() {
                issue = "无法恢复异常备份，已继续启动。\n\(Self.playbackMessage(reason))"
            }
            if let launch, let accept = launch.checkStartupBackupResponse {
                // Startup can finish a movie in a separate drive invocation.
                let answered = await session.startupBackupAnswer == accept
                if next.isWaitingForStartupBackupConfirmation, !answered {
                    guard Set(next.loadConfirmationButtons.values) == [true, false] else {
                        throw ResourceError.rejected("player_startup_backup_dialog_unavailable")
                    }
                    pending = .loadConfirmation(accept)
                    continue
                }
                if next.canStartFromTitle {
                    guard answered, !accept || issue != nil else {
                        throw ResourceError.rejected("player_startup_backup_confirmation_not_reached")
                    }
                    FileHandle.standardError.write(Data("player_startup_backup_probe=title answer=\(accept) steps=\(next.status.steps)\n".utf8))
                    return
                }
                if answered, accept, next.waitingForChoice, !startupBackupProbeChoiceUsed,
                   let choice = session.replayChoices.first, next.choices.contains(choice) {
                    startupBackupProbeChoiceUsed = true
                    pending = .choice(choice)
                    continue
                }
                if answered, accept, !next.isTerminal, !next.waitingForChoice, !next.messages.isEmpty,
                   (next.waitingForClick || next.status.phase == .waitingForEvent) {
                    if let previous = startupBackupProbePriorStep, next.status.steps <= previous {
                        throw ResourceError.rejected("player_startup_backup_dialogue_did_not_advance")
                    }
                    if startupBackupProbeClicks < launch.continueAfterSaveAdoptionClicks {
                        startupBackupProbeClicks += 1
                        startupBackupProbePriorStep = next.status.steps
                        pending = .click
                        continue
                    }
                    try await verifySaveAdoptionPlayback(in: session)
                    FileHandle.standardError.write(Data("player_startup_backup_probe=story clicks=\(startupBackupProbeClicks) steps=\(next.status.steps)\n".utf8))
                    return
                }
            }
            if let priority = next.primarySavePriority {
                let capture: Result<PlayerSession.PrimarySaveSample, ResourceError>
                do {
                    let thumbnail: Data
                    if next.primarySaveNeedsThumbnail {
                        guard next.unavailableLayerCount == 0 else {
                            throw ResourceError.rejected("game_thread_scene_capture_incomplete")
                        }
                        let scene = try await saveCaptureScene(next, through: priority, holdCutin: false)
                        let png = try captureScenePNG(scene, through: priority)
                        thumbnail = try ResourceImage.encodeSaveThumbnailJPEG(ResourceImage.decode(png).image)
                    } else {
                        thumbnail = Data()
                    }
                    let streams = try await sampledLiveStreamCheckpoint(in: session, identity: next.playbackIdentity,
                                                                        includingDirect: true)
                    if launch != nil, !streams.repeats.isEmpty {
                        FileHandle.standardError.write(Data(
                            "player_primary_save_repeat_samples=\(streams.repeats.count) steps=\(next.status.steps)\n".utf8))
                    }
                    capture = .success(.init(thumbnail: thumbnail, streamPositions: streams.positions,
                                             streamPans: sampledStreamPansForSave(), streamVolumes: sampledStreamVolumesForSave(),
                                             streamCurrentVolumes: streams.currentVolumes,
                                             streamRepeats: streams.repeats))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    capture = .failure(.rejected(String(describing: error)))
                }
                let saveIssue = try await session.completePrimarySave(identity: next.playbackIdentity,
                                                                       steps: next.status.steps, capture: capture)
                if !next.primarySaveIsMemoryCheckpoint {
                    if let saveIssue, !saveIssue.hasPrefix("save_committed_") {
                        issue = "自动保存失败。\n\(Self.playbackMessage(saveIssue))"
                    } else if issue?.hasPrefix("自动保存失败。") == true {
                        issue = nil
                    }
                }
                pending = nil
                continue
            }
            if launch?.checkQuickSave == true, next.systemTaskRequest == nil {
                if let before = beforeQuickSave {
                    let receipt = try await session.saveSlotWriteReceipt(named: "SelectSaveData.svd")
                    guard next.playbackIdentity == before.playbackIdentity, !next.isTerminal,
                          next.status.phase == before.status.phase, next.status.steps == before.status.steps,
                          receipt.thumbnailSize == [160, 90] else {
                        throw ResourceError.rejected("player_quick_save_probe_failed")
                    }
                    FileHandle.standardError.write(Data("player_quick_save_resumed=1 steps=\(next.status.steps) sha256=\(receipt.sha256)\n".utf8))
                    return
                }
                if next.windowSaveButton != nil, next.status.phase == .waitingForEvent, !next.messages.isEmpty {
                    beforeQuickSave = next
                    pending = .quickSave
                    continue
                }
            }
            if let slot = launch?.recoverAutosaveSlot, startedFromLaunch, !requestedLaunchAutosave,
               !next.canStartFromTitle, next.canDispatchQuickLoad {
                requestedLaunchAutosave = true
                beforeQuickLoad = next
                pending = .recoverAutosave(slot)
                continue
            }
            if launch?.checkQuickLoadConfirmation != nil, quickLoadConfirmation != nil, next.systemTaskRequest == nil {
                if let before = beforeQuickLoad {
                    guard next.playbackIdentity == before.playbackIdentity, !next.isTerminal,
                          next.status.phase == before.status.phase, next.status.steps == before.status.steps else {
                        throw ResourceError.rejected("player_quick_load_return_failed")
                    }
                    FileHandle.standardError.write(Data("player_quick_load_returned_without_confirmation=1 steps=\(next.status.steps)\n".utf8))
                    return
                }
                if next.windowLoadButton != nil, next.status.phase == .waitingForEvent, !next.messages.isEmpty {
                    beforeQuickLoad = next
                    pending = .quickLoad
                    continue
                }
            }
            if let before = adoptedMovieClickStep {
                guard next.status.steps > before, !next.isTerminal else {
                    throw ResourceError.rejected("player_experimental_save_movie_click_failed")
                }
                FileHandle.standardError.write(Data("player_experimental_save_movie_click=1 before=\(before) after=\(next.status.steps) phase=\(next.status.phase) layers=\(next.layers.count)\n".utf8))
                return
            }
            if launch?.checkExperimentalSaveAdoption == true, startedFromLaunch,
               case .movieFinished = pending, !next.waitingForChoice,
               next.waitingForClick || next.status.phase == .waitingForEvent {
                adoptedMovieClickStep = next.status.steps
                pending = .click
                continue
            }
            if let task = next.systemTaskRequest {
                if launch != nil {
                    FileHandle.standardError.write(Data("player_system_task_requested=\(task.entryLabel) line=\(task.source.lineNumber)\n".utf8))
                }
                do {
                    let saveTask = ["@@!save", "@@!quicksave"].contains(task.entryLabel.lowercased())
                    let liveCheckpoint = saveTask
                        ? try? await sampledLiveStreamCheckpoint(in: session, identity: next.playbackIdentity)
                        : nil
                    let positions = saveTask
                        ? (liveCheckpoint?.positions ?? [:])
                        : ((try? sampledStreamPositions(for: Set(audio.keys))) ?? [:])
                    let currentVolumes = liveCheckpoint?.currentVolumes ?? sampledCurrentStreamVolumesForSave()
                    try Task.checkCancellation()
                    var status = try await session.startSystemLoadTask(
                        streamPositions: positions,
                        streamPans: sampledStreamPansForSave(), streamVolumes: sampledStreamVolumesForSave(),
                        streamCurrentVolumes: currentVolumes,
                        streamRepeats: sampledStreamRepeatsForSave())
                    if let priority = status.capturePriority {
                        let capturedState = try await saveCaptureScene(next, through: priority, holdCutin: true)
                        let data = try captureScenePNG(capturedState, through: priority)
                        if launch?.checkDialogueSaveAdoption == true, let slot = launch?.checkLoadConfirmationSlot {
                            let thumbnail = try encodeCaptureThumbnail(data, width: 160, height: 90)
                            let rewritten = try await session.probeSaveThumbnailReplacement(slot: slot, jpeg: thumbnail)
                            guard let decoded = try ResourceImage.decodeSaveThumbnail(rewritten)?.image else {
                                throw ResourceError.rejected("game_thread_thumbnail_encode_failed")
                            }
                            guard decoded.width == 160, decoded.height == 90 else {
                                throw ResourceError.rejected("game_thread_thumbnail_size_mismatch")
                            }
                            FileHandle.standardError.write(Data("player_capture_thumbnail=160x90 jpeg_bytes=\(thumbnail.count) state_preserved=true\n".utf8))
                        }
                        status = try await session.supplySystemCapture(data)
                        if launch != nil {
                            let frameTextures = capturedState.layers.lazy
                                .filter { $0.priority <= priority && $0.opacity > 0 }
                                .reduce(0) { $0 + ($1.dialogueFrameTextures?.count ?? 0) }
                            FileHandle.standardError.write(Data(
                                "player_system_capture_supplied=1 priority=\(priority) dialogue_frame_textures=\(frameTextures)\n".utf8))
                        }
                    }
                    status = try await session.runSystemLoadWaits(status, presentTimedFrame: presentTimedFrame,
                                                                 captureScene: captureCheckpointScene)
                    try Task.checkCancellation()
                    if try await session.finishCompletedSystemLoadTask() {
                        pending = nil
                        continue
                    }
                    let reason = status.reason ?? "system_task_bootstrap_waiting"
                    if let frame = await session.systemLoadFrame() {
                        try Task.checkCancellation()
                        show(frame)
                        issue = nil
                        if ThirdDesktop.check == "config", task.entryLabel.lowercased() == "@@!config" {
                            do { try await checkThirdConfiguration(frame, session: session) }
                            catch {
                                FileHandle.standardError.write(Data("player_error=\(error)\n".utf8))
                                DispatchQueue.main.async { NSApp.terminate(nil) }
                            }
                            return
                        }
                        if ThirdDesktop.check == "history", task.entryLabel.lowercased() == "@@!log", !thirdCheckFinishing {
                            thirdCheckFinishing = true
                            guard frame.isDialogueLogFrame, frame.layers.count > 1 else {
                                throw ResourceError.rejected("third_history_missing")
                            }
                            let entries = await session.dialogueHistory()
                            let base = frame.dialogueLogScrollbar?.value ?? -1
                            let visible = NSApp.windows.contains { $0.isVisible && $0.frame.width > 500 }
                            let open = "third_history=\(entries.count) layers=\(frame.layers.count) buttons=\(frame.dialogueLogButtons.count) bar=\(base) visible=\(visible)\n"
                            FileHandle.standardError.write(Data(open.utf8))
                            try await Task.sleep(for: .milliseconds(300))
                            try await drive(session, input: .scrollDialogueLog(120))
                            guard let older = state, older.isDialogueLogFrame else {
                                throw ResourceError.rejected("third_history_scroll")
                            }
                            let up = older.dialogueLogScrollbar?.value ?? -1
                            try await drive(session, input: .scrollDialogueLog(-120))
                            guard let recent = state, recent.isDialogueLogFrame else {
                                throw ResourceError.rejected("third_history_down")
                            }
                            let down = recent.dialogueLogScrollbar?.value ?? -1
                            FileHandle.standardError.write(Data("third_history_scroll=\(up) restored=\(down)\n".utf8))
                            try await drive(session, input: .navigateDialogueLog(.pageUp))
                            guard state?.dialogueLogScrollbar?.value == base - 4 else {
                                throw ResourceError.rejected("third_history_page_up")
                            }
                            try await drive(session, input: .navigateDialogueLog(.pageDown))
                            guard let latest = state, latest.dialogueLogScrollbar?.value == base,
                                  let button = latest.layers.first(where: {
                                      latest.dialogueLogButtons.contains($0.id) && $0.image.width == 32 &&
                                      $0.image.height == 32 && $0.opacity > 0
                                  }) else { throw ResourceError.rejected("third_history_voice_button") }
                            try await drive(session, input: .loadMenuButton(button.id, x: Int32(button.bounds.midX),
                                                                          y: Int32(button.bounds.midY)))
                            guard state?.isDialogueLogFrame == true else {
                                throw ResourceError.rejected("third_history_voice_return")
                            }
                            try await Task.sleep(for: .milliseconds(450))
                            try await drive(session, input: .loadMenuEscape)
                            let after = await session.dialogueHistory()
                            guard let resumed = state, !resumed.isSystemLoadFrame, !resumed.isTerminal,
                                  resumed.playbackIdentity == next.playbackIdentity, entries.count == 32,
                                  entries.map(\.text) == after.map(\.text) else {
                                throw ResourceError.rejected("third_history_return")
                            }
                            FileHandle.standardError.write(Data("third_history_returned=1\n".utf8))
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { NSApp.terminate(nil) }
                            return
                        }
                        if let probe = launch?.dialogueLogProbe, frame.isDialogueLogFrame, !startedDialogueLogProbe {
                            startedDialogueLogProbe = true
                            if probe.action != .close {
                                let canvas = CGRect(x: 0, y: 0, width: PlayerViewport.width, height: PlayerViewport.height)
                                guard let initialHandle = try await session.logJumpButton(named: probe.checkpoint),
                                      let initialLayer = frame.layers.last(where: { $0.id == initialHandle }) else {
                                    throw ResourceError.rejected("player_log_probe_checkpoint_unavailable")
                                }
                                switch probe.navigation {
                                case .pages(let count):
                                    for _ in 0..<count { try await drive(session, input: .navigateDialogueLog(.pageUp)) }
                                case .wheel(let delta):
                                    try await drive(session, input: .scrollDialogueLog(delta))
                                case .drag(let y):
                                    guard let previous = frame.dialogueLogScrollbar else {
                                        throw ResourceError.rejected("player_log_probe_scrollbar_not_drawn")
                                    }
                                    try await drive(session, input: .dragDialogueLogScrollbar(y))
                                    guard let moved = state?.dialogueLogScrollbar, moved.value != previous.value,
                                          moved.knobOffset != previous.knobOffset else {
                                        throw ResourceError.rejected("player_log_probe_scrollbar_not_moved")
                                    }
                                    FileHandle.standardError.write(Data("player_log_scrollbar values=\(previous.value),\(moved.value) knobs=\(previous.knobOffset),\(moved.knobOffset)\n".utf8))
                                case nil:
                                    break
                                }
                                guard let handle = try await session.logJumpButton(named: probe.checkpoint),
                                      let layer = state?.layers.last(where: { $0.id == handle && $0.opacity > 0 }),
                                      canvas.contains(CGPoint(x: layer.bounds.midX, y: layer.bounds.midY)),
                                      layer.containsInteractivePoint(CGPoint(x: layer.bounds.midX, y: layer.bounds.midY)) else {
                                    throw ResourceError.rejected("player_log_probe_checkpoint_unavailable")
                                }
                                if let navigation = probe.navigation {
                                    guard !canvas.contains(CGPoint(x: initialLayer.bounds.midX, y: initialLayer.bounds.midY)) else {
                                        throw ResourceError.rejected("player_log_probe_checkpoint_already_visible")
                                    }
                                    let event: String
                                    switch navigation {
                                    case .pages(let count): event = "player_log_navigation=\(count)"
                                    case .wheel(let delta): event = "player_log_wheel=\(delta)"
                                    case .drag(let y): event = "player_log_drag=\(y)"
                                    }
                                    FileHandle.standardError.write(Data("\(event) before_y=\(Int(initialLayer.bounds.midY)) after_y=\(Int(layer.bounds.midY))\n".utf8))
                                }
                                try await drive(session, input: .loadMenuButton(handle, x: Int32(layer.bounds.midX), y: Int32(layer.bounds.midY)))
                                guard state?.isWaitingForLoadConfirmation == true else {
                                    throw ResourceError.rejected("player_log_probe_confirmation_unavailable")
                                }
                                try await drive(session, input: .loadConfirmation(probe.action == .confirm))
                            }
                            if probe.action == .confirm {
                                guard let resumed = state, !resumed.isSystemLoadFrame, !resumed.isTerminal,
                                      resumed.playbackIdentity != next.playbackIdentity else {
                                    throw ResourceError.rejected("player_log_probe_resume_failed")
                                }
                                try await drive(session, input: .click)
                                try await drive(session, input: .click)
                                guard let continued = state, !continued.isTerminal, continued.status.steps > resumed.status.steps,
                                      continued.canOpenDialogueLog else {
                                    throw ResourceError.rejected("player_log_probe_continue_failed")
                                }
                                try await drive(session, input: .openDialogueLog(playback: continued.playbackIdentity,
                                                                                 steps: continued.status.steps))
                                guard state?.isDialogueLogFrame == true else {
                                    throw ResourceError.rejected("player_log_probe_reopen_failed")
                                }
                                try await drive(session, input: .loadMenuEscape)
                                guard let returned = state, !returned.isSystemLoadFrame, !returned.isTerminal,
                                      returned.playbackIdentity == continued.playbackIdentity else {
                                    throw ResourceError.rejected("player_log_probe_reopen_close_failed")
                                }
                                FileHandle.standardError.write(Data("player_log_probe=confirm checkpoint=\(probe.checkpoint) resumed=\(resumed.status.steps) continued=\(continued.status.steps) reopened=1\n".utf8))
                            } else {
                                guard state?.isDialogueLogFrame == true else {
                                    throw ResourceError.rejected("player_log_probe_cancel_failed")
                                }
                                try await drive(session, input: .loadMenuEscape)
                                guard let resumed = state, !resumed.isSystemLoadFrame, !resumed.isTerminal,
                                      resumed.playbackIdentity == next.playbackIdentity else {
                                    throw ResourceError.rejected("player_log_probe_close_failed")
                                }
                                FileHandle.standardError.write(Data("player_log_probe=\(probe.action.rawValue) resumed=\(resumed.status.steps)\n".utf8))
                            }
                            return
                        }
                        if let slot = launch?.recoverAutosaveSlot, frame.isWaitingForLoadConfirmation {
                            FileHandle.standardError.write(Data("player_named_autosave_confirmation=\(slot)\n".utf8))
                        }
                        if let accept = launch?.checkTitleQuitResponse, frame.isWaitingForTitleQuitConfirmation {
                            guard Set(frame.loadConfirmationButtons.values) == [true, false] else {
                                throw ResourceError.rejected("player_title_quit_confirmation_unavailable")
                            }
                            try await driveWithSaveRecovery(session, input: .loadConfirmation(accept))
                            guard let returned = state, returned.titleQuitCompleted || returned.canStartFromTitle else {
                                throw ResourceError.rejected("player_title_quit_probe_incomplete")
                            }
                            let outcome = returned.titleQuitCompleted ? "finished" : "title"
                            FileHandle.standardError.write(Data("player_title_quit_probe=\(outcome) answer=\(accept) steps=\(returned.status.steps)\n".utf8))
                            return
                        }
                        if let accept = quickLoadConfirmation, let before = beforeQuickLoad {
                            guard frame.isWaitingForLoadConfirmation else {
                                throw ResourceError.rejected("player_quick_load_confirmation_unavailable")
                            }
                            if accept {
                                try await driveWithSaveRecovery(session, input: .loadConfirmation(true))
                                try await verifySaveAdoptionPlayback(in: session)
                                guard state?.playbackIdentity != before.playbackIdentity else {
                                    throw ResourceError.rejected("player_quick_load_adoption_failed")
                                }
                                if let slot = launch?.recoverAutosaveSlot {
                                    if launch?.replayRoute == true {
                                        namedAutosaveRouteAdopted = true
                                        FileHandle.standardError.write(Data("player_named_autosave_route_adopted=\(slot)\n".utf8))
                                        pending = nil
                                        continue
                                    }
                                    if let restored = state, restored.waitingForChoice {
                                        guard let choice = session.replayChoices.first, restored.choices.contains(choice) else {
                                            throw ResourceError.rejected("player_replay_choice_unavailable")
                                        }
                                        try await drive(session, input: .choice(choice))
                                        FileHandle.standardError.write(Data("player_named_autosave_choice=\(choice)\n".utf8))
                                    }
                                    try await verifySaveAdoptionContinuation(in: session,
                                                                             clicks: launch?.continueAfterSaveAdoptionClicks ?? 0)
                                    FileHandle.standardError.write(Data("player_named_autosave_adopted=\(slot)\n".utf8))
                                } else {
                                    FileHandle.standardError.write(Data("player_quick_load_adopted=1\n".utf8))
                                }
                            } else {
                                let returned = try await run(input: .loadConfirmation(false))
                                guard !returned.isSystemLoadFrame, returned.playbackIdentity == before.playbackIdentity,
                                      returned.status.phase == before.status.phase, returned.status.steps == before.status.steps else {
                                    throw ResourceError.rejected("player_quick_load_cancel_failed")
                                }
                                applySoundState(returned)
                                show(returned)
                                if let slot = launch?.recoverAutosaveSlot {
                                    FileHandle.standardError.write(Data("player_named_autosave_cancelled=\(slot) steps=\(returned.status.steps)\n".utf8))
                                } else {
                                    FileHandle.standardError.write(Data("player_quick_load_cancelled=1 steps=\(returned.status.steps)\n".utf8))
                                }
                            }
                            return
                        }
                        if launch?.checkDialogueSaveWrite == true, !dialogueSaveProbeCompleted, frame.isSystemSaveTask {
                            guard let slot = launch?.checkLoadConfirmationSlot,
                                  frame.isSystemLoadFrame, frame.saveMenuButtons.count > 0,
                                  let handle = try await session.saveSlotButton(named: slot),
                                  frame.saveMenuButtons.contains(handle),
                                  let layer = frame.layers.first(where: { $0.id == handle }) else {
                                throw ResourceError.rejected("dialogue_save_probe_slot_button_unavailable")
                            }
                            // A normal fresh-slot check waits for controls to settle. The overwrite
                            // probe uses a quick confirmation so short looping tracks stay sampleable.
                            let menuDwellMilliseconds = launch?.checkDialogueSaveOverwrite == true ? 100 : 2500
                            try await Task.sleep(for: .milliseconds(menuDwellMilliseconds))
                            let streamPositions = try await sampledLiveStreamPositions(in: session, identity: next.playbackIdentity)
                            FileHandle.standardError.write(Data(
                                "player_dialogue_save_stream_positions=\(streamPositions.keys.sorted())\n".utf8))
                            var saved = try await run(input: .loadMenuButton(handle,
                                x: Int32(layer.bounds.midX), y: Int32(layer.bounds.midY)),
                                streamPositions: streamPositions, streamPans: sampledStreamPansForSave(),
                                streamVolumes: sampledStreamVolumesForSave(),
                                streamRepeats: sampledStreamRepeatsForSave())
                            show(saved)
                            if saved.isWaitingForLoadConfirmation {
                                let confirmationPositions = try await sampledLiveStreamPositions(in: session, identity: next.playbackIdentity)
                                FileHandle.standardError.write(Data(
                                    "player_dialogue_save_confirmation_positions=\(confirmationPositions.keys.sorted())\n".utf8))
                                saved = try await run(input: .loadConfirmation(true),
                                    streamPositions: confirmationPositions, streamPans: sampledStreamPansForSave(),
                                    streamVolumes: sampledStreamVolumesForSave(),
                                    streamRepeats: sampledStreamRepeatsForSave())
                                show(saved)
                            }
                            let receipt = try await session.saveSlotWriteReceipt(named: slot)
                            guard receipt.thumbnailSize == [160, 90], receipt.metadataLengths.count == 8,
                                  !saved.isTerminal else {
                                throw ResourceError.rejected("dialogue_save_probe_receipt_invalid")
                            }
                            let dialogueHistory = await session.dialogueHistory()
                            let dialogueHistoryCount = dialogueHistory.count
                            let dialogueHistoryLengths = dialogueHistory.suffix(8).map {
                                "\($0.speaker.utf16.count):\($0.text.utf16.count)"
                            }
                            FileHandle.standardError.write(Data(
                                "player_dialogue_save_written=1 overwrite=\(launch?.checkDialogueSaveOverwrite == true) bytes=\(receipt.byteCount) sha256=\(receipt.sha256) thumbnail=\(receipt.thumbnailSize ?? []) metadata_lengths=\(receipt.metadataLengths) dialogue_history_count=\(dialogueHistoryCount) dialogue_history_lengths=\(dialogueHistoryLengths) routines=\(receipt.routineCount) state_bytes=\(receipt.decodedStateLength)\n".utf8))
                            if launch?.timedWaitSourceSlot != nil {
                                let resumed = try await run(input: .loadMenuEscape,
                                    streamPositions: (try? sampledStreamPositions(for: Set(audio.keys))) ?? [:])
                                guard !resumed.isSystemLoadFrame, resumed.playbackIdentity == next.playbackIdentity,
                                      resumed.waitingForChoice, !resumed.choices.isEmpty else {
                                    throw ResourceError.rejected("player_timed_save_menu_resume_failed")
                                }
                                show(resumed)
                                FileHandle.standardError.write(Data("player_timed_save_menu_resumed=1 choices=\(resumed.choices.count)\n".utf8))
                            }
                            dialogueSaveProbeCompleted = true
                            return
                        } else if let before = beforeDialogueLoad {
                            guard launch?.checkDialogueLoadStartupFailure != true else {
                                throw ResourceError.rejected("player_dialogue_load_probe_expected_startup_failure")
                            }
                            if launch?.checkDialogueLoadUnavailableSlot == true {
                                guard let slot = launch?.checkLoadConfirmationSlot,
                                      frame.isSystemLoadFrame, !frame.loadMenuButtons.isEmpty,
                                      try await session.loadSlotButton(named: slot) == nil else {
                                    throw ResourceError.rejected("player_invalid_save_slot_was_selectable")
                                }
                                let returned = try await run(input: .loadMenuEscape,
                                    streamPositions: (try? sampledStreamPositions(for: Set(audio.keys))) ?? [:])
                                applySoundState(returned)
                                show(returned)
                                guard !returned.isSystemLoadFrame,
                                      returned.status.phase == .waitingForEvent,
                                      returned.playbackIdentity == before.playbackIdentity,
                                      returned.status.steps == before.status.steps,
                                      returned.messages == before.messages,
                                      dialogueLoadLoopingAudio.allSatisfy({ audio[$0.key] === $0.value }) else {
                                    throw ResourceError.rejected("player_invalid_slot_session_not_preserved")
                                }
                                FileHandle.standardError.write(Data(
                                    "player_dialogue_load_invalid_slot=1 name=\(slot) session_preserved=1 steps=\(returned.status.steps) loops=\(dialogueLoadLoopingAudio.count)\n".utf8))
                                return
                            }
                            let suspendedCutin = cutinVideo
                            let suspendedTime = suspendedCutin?.currentTime()
                            let restored: PlayerState
                            if let slot = launch?.checkLoadConfirmationSlot {
                                guard let handle = try await session.loadSlotButton(named: slot),
                                      let layer = frame.layers.first(where: { $0.id == handle }) else {
                                    throw ResourceError.rejected("load_confirmation_probe_slot_unavailable")
                                }
                                let dialog = try await run(input: .loadMenuButton(handle,
                                    x: Int32(layer.bounds.midX), y: Int32(layer.bounds.midY)),
                                    streamPositions: (try? sampledStreamPositions(for: Set(audio.keys))) ?? [:])
                                show(dialog)
                                guard dialog.isWaitingForLoadConfirmation else {
                                    throw ResourceError.rejected("load_confirmation_probe_dialog_unavailable")
                                }
                                try await driveWithSaveRecovery(session, input: .loadConfirmation(true))
                                if launch?.checkDialogueSaveAdoption == true, launch?.expectedLoadRecoveryCause == nil {
                                    try await verifySaveAdoptionPlayback(in: session)
                                    try await verifySaveAdoptionContinuation(in: session,
                                                                             clicks: launch?.continueAfterSaveAdoptionClicks ?? 0)
                                    return
                                }
                                let expected = launch?.expectedLoadRecoveryCause ?? "save_restore_execution_state_unsupported"
                                guard let recovered = state,
                                      issue?.components(separatedBy: "\n").last == expected else {
                                    throw ResourceError.rejected("load_recovery_probe_unexpected_failure: \(issue?.components(separatedBy: "\n").last ?? "missing_cause")")
                                }
                                restored = recovered
                            } else {
                                restored = try await run(input: .loadMenuEscape,
                                    streamPositions: (try? sampledStreamPositions(for: Set(audio.keys))) ?? [:])
                                show(restored)
                            }
                            guard frame.isSystemLoadFrame, !frame.loadMenuButtons.isEmpty,
                                  !restored.isSystemLoadFrame, restored.status.phase == .waitingForEvent,
                                  restored.playbackIdentity == before.playbackIdentity,
                                  restored.status.steps == before.status.steps, restored.messages == before.messages else {
                                throw ResourceError.rejected("player_dialogue_load_probe_failed")
                            }
                            if launch?.checkCutinLoad == true {
                                guard let suspendedCutin, let suspendedTime, cutinVideo === suspendedCutin,
                                      abs(CMTimeSubtract(suspendedCutin.currentTime(), suspendedTime).seconds) <= 0.1 else {
                                    throw ResourceError.rejected("player_cutin_load_probe_position_lost")
                                }
                            }
                            guard dialogueLoadLoopingAudio.allSatisfy({ audio[$0.key] === $0.value }) else {
                                throw ResourceError.rejected("player_dialogue_load_probe_audio_replaced")
                            }
                            let continued = try await run(input: .click,
                                streamPositions: (try? sampledStreamPositions(for: Set(audio.keys))) ?? [:])
                            show(continued)
                            guard continued.status.steps > restored.status.steps, !continued.isTerminal,
                                  !continued.isSystemLoadFrame else {
                                throw ResourceError.rejected("player_dialogue_load_probe_continuation_failed")
                            }
                            FileHandle.standardError.write(Data("player_dialogue_load_restored=1 steps=\(restored.status.steps) continued_steps=\(continued.status.steps) preserved_loops=\(dialogueLoadLoopingAudio.count)\n".utf8))
                            return
                        } else if reopeningLoadMenu {
                            guard frame.isSystemLoadFrame, !frame.loadMenuButtons.isEmpty else {
                                throw ResourceError.rejected("load_menu_reopen_buttons_unavailable")
                            }
                            FileHandle.standardError.write(Data("player_load_reopened steps=\(frame.status.steps) buttons=\(frame.loadMenuButtons.count)\n".utf8))
                        } else if let slot = launch?.timedWaitSourceSlot ?? launch?.checkLoadConfirmationSlot {
                            guard let handle = try await session.loadSlotButton(named: slot),
                                  let layer = frame.layers.first(where: { $0.id == handle }) else {
                                throw ResourceError.rejected("load_confirmation_probe_slot_unavailable")
                            }
                            let dialog = try await run(input: .loadMenuButton(handle,
                                x: Int32(layer.bounds.midX), y: Int32(layer.bounds.midY)),
                                streamPositions: (try? sampledStreamPositions(for: Set(audio.keys))) ?? [:])
                            try Task.checkCancellation()
                            show(dialog)
                            guard dialog.isWaitingForLoadConfirmation,
                                  Set(dialog.loadConfirmationButtons.values) == [true, false] else {
                                throw ResourceError.rejected("load_confirmation_probe_dialog_unavailable")
                            }
                            if launch?.timedWaitSourceSlot != nil {
                                try await driveWithSaveRecovery(session, input: .loadConfirmation(true))
                                throw ResourceError.rejected("player_timed_wait_source_did_not_reach_save: \(issue ?? "-")")
                            }
                            if launch?.checkExperimentalSaveAdoption == true {
                                for id in dialog.loadConfirmationButtons.keys {
                                    guard let button = dialog.layers.first(where: { $0.id == id }),
                                          button.hoverImage != nil else {
                                        throw ResourceError.rejected("load_confirmation_probe_hover_image_unavailable")
                                    }
                                    updateHoveredButton(CGPoint(x: button.bounds.midX, y: button.bounds.midY), state: dialog)
                                    guard hoveredButton == id else {
                                        throw ResourceError.rejected("load_confirmation_probe_hover_hit_failed")
                                    }
                                }
                                updateHoveredButton(nil, state: dialog)
                                try await driveWithSaveRecovery(session, input: .loadConfirmation(true))
                                try await verifySaveAdoptionPlayback(in: session)
                                return
                            }
                            if let cause = launch?.expectedLoadRecoveryCause {
                                try await driveWithSaveRecovery(session, input: .loadConfirmation(true))
                                guard state?.canStartFromTitle == true, state?.isSystemLoadFrame == false else {
                                    throw ResourceError.rejected("load_recovery_probe_title_not_restored")
                                }
                                guard issue?.components(separatedBy: "\n").last == cause else {
                                    throw ResourceError.rejected("load_recovery_probe_unexpected_failure: \(issue?.components(separatedBy: "\n").last ?? "missing_cause")")
                                }
                                FileHandle.standardError.write(Data("player_load_recovery_verified=1 cause=\(cause)\n".utf8))
                                return
                            }
                            let result = try await run(input: .loadConfirmation(false),
                                streamPositions: (try? sampledStreamPositions(for: Set(audio.keys))) ?? [:])
                            try Task.checkCancellation()
                            show(result)
                            guard result.isSystemLoadFrame, !result.isWaitingForLoadConfirmation,
                                  let reopenedHandle = try await session.loadSlotButton(named: slot),
                                  result.loadMenuButtons.contains(reopenedHandle),
                                  let reopenedLayer = result.layers.first(where: { $0.id == reopenedHandle }) else {
                                throw ResourceError.rejected("load_confirmation_probe_list_not_restored")
                            }
                            let reopened = try await run(input: .loadMenuButton(reopenedHandle,
                                x: Int32(reopenedLayer.bounds.midX), y: Int32(reopenedLayer.bounds.midY)),
                                streamPositions: (try? sampledStreamPositions(for: Set(audio.keys))) ?? [:])
                            guard reopened.isWaitingForLoadConfirmation else {
                                throw ResourceError.rejected("load_confirmation_probe_slot_not_reopened")
                            }
                            let returned = try await run(input: .loadConfirmation(false),
                                streamPositions: (try? sampledStreamPositions(for: Set(audio.keys))) ?? [:])
                            try Task.checkCancellation()
                            guard returned.isSystemLoadFrame, !returned.isWaitingForLoadConfirmation else {
                                throw ResourceError.rejected("load_confirmation_probe_list_not_restored")
                            }
                            show(returned)
                            FileHandle.standardError.write(Data("player_load_confirmation_cancelled=1\n".utf8))
                        } else if let launch, launch.checkLoadPage || launch.checkLoadCancel {
                            if launch.checkLoadPage {
                                FileHandle.standardError.write(Data(
                                    "player_load_page_inventory menu_buttons=\(frame.loadMenuButtons.count) page_count=\(frame.loadPageIndices.count) page_indices=\(frame.loadPageIndices.values.sorted()) checked=\(frame.checkedLoadPageButtons.count) slots=\(frame.systemTaskSlotAccessibilityLabels.count)\n".utf8))
                            }
                            let buttonHandle = launch.checkLoadCancel
                                ? frame.loadCancelButton
                                : frame.loadPageIndices.first(where: { $0.value == 1 })?.key
                            guard let buttonHandle, frame.loadMenuButtons.contains(buttonHandle) else {
                                throw ResourceError.rejected("load_menu_probe_button_unavailable")
                            }
                            let button = frame.layers.first(where: { $0.id == buttonHandle })
                            if launch.checkLoadCancel, !launch.checkLoadEscape,
                               button?.hoverImage == nil {
                                throw ResourceError.rejected("load_menu_cancel_hover_raster_missing")
                            }
                            let point: CGPoint
                            if let button {
                                point = CGPoint(x: button.bounds.midX, y: button.bounds.midY)
                            } else if !launch.checkLoadCancel,
                                      let rawPoint = frame.loadPageButtonPoints[buttonHandle] {
                                point = rawPoint
                            } else {
                                throw ResourceError.rejected("load_menu_probe_button_geometry_unavailable")
                            }
                            let input: PlayerSession.Input = launch.checkLoadEscape ? .loadMenuEscape :
                                .loadMenuButton(buttonHandle, x: Int32(point.x), y: Int32(point.y))
                            let result = try await run(input: input,
                                streamPositions: (try? sampledStreamPositions(for: Set(audio.keys))) ?? [:])
                            try Task.checkCancellation()
                            if launch.checkLoadPage {
                                guard frame.checkedLoadPageButtons.count == 1,
                                      !frame.checkedLoadPageButtons.contains(buttonHandle),
                                      result.checkedLoadPageButtons == [buttonHandle] else {
                                    throw ResourceError.rejected("load_page_probe_checked_state_missing")
                                }
                                if let button, button.hoverImage != nil,
                                   let selected = result.layers.first(where: { $0.id == buttonHandle }),
                                   selected.hoverImage == nil {
                                    FileHandle.standardError.write(Data("player_load_page_checked_visual=1\n".utf8))
                                } else {
                                    FileHandle.standardError.write(Data("player_load_page_checked_visual=not_rendered_menu_fallback=1\n".utf8))
                                }
                            }
                            show(result)
                            let probe = launch.checkLoadEscape ? "escape" : (launch.checkLoadCancel ? "cancel" : "page")
                            FileHandle.standardError.write(Data("player_load_\(probe)_probe title=\(result.canStartFromTitle) steps=\(result.status.steps) phase=\(result.status.phase)\n".utf8))
                            if launch.checkLoadCancel {
                                guard !result.isSystemLoadFrame, result.canStartFromTitle,
                                      let handle = result.titleButtonLabels.first(where: { $0.value == "读取存档" })?.key,
                                      let index = result.titleButtons[handle],
                                      let layer = result.layers.first(where: { $0.id == handle }) else {
                                    throw ResourceError.rejected("load_menu_reopen_title_unavailable")
                                }
                                reopeningLoadMenu = true
                                pending = .canvasClick(x: Int32(layer.bounds.midX), y: Int32(layer.bounds.midY), titleButton: index)
                                continue
                            }
                        }
                        if launch != nil {
                            let loadMenuHitRegions = frame.layers.filter {
                                frame.loadMenuButtons.contains($0.id) || frame.dialogueLogButtons.contains($0.id)
                            }.map { layer in
                                "\(layer.id):\(Int(layer.bounds.minX)),\(Int(layer.bounds.minY)),\(Int(layer.bounds.maxX)),\(Int(layer.bounds.maxY))"
                            }.joined(separator: ";")
                            FileHandle.standardError.write(Data("player_system_task_frame layers=\(frame.layers.count) messages=\(frame.messageLayers.count) save_thumbnails=\(frame.visibleSaveThumbnails) load_menu_hit_regions=[\(loadMenuHitRegions)]\n".utf8))
                        }
                    } else {
                        throw ResourceError.rejected(reason)
                    }
                    if launch != nil {
                        FileHandle.standardError.write(Data("player_system_task_bootstrap steps=\(status.steps) reason=\(reason) source=\(status.location?.sourceFile ?? "-") line=\(status.location?.lineNumber ?? 0) offset=\(status.location?.byteOffset ?? 0)\n".utf8))
                    }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    let failedAt = await session.failedSystemLoadLocation()
                    let saveWriteIssue = await session.failedSystemLoadSaveWriteIssue()
                    let moduleCandidates = await session.failedSystemLoadModuleCandidates()
                    if ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_DISPLAY_CONFIGURATION"] == "1" {
                        let candidates = moduleCandidates.map {
                            "\($0.logicalPath)=\($0.sourceFile)#\($0.sourceSHA256)"
                        }.joined(separator: ",")
                        writeDisplayConfigurationTrace(
                            "player_system_task_recovered entry:\(task.entryLabel) error:\(String(describing: error)) failed_at:\(failedAt?.sourceFile ?? "nil"):\(failedAt?.lineNumber ?? 0):\(failedAt?.byteOffset ?? 0) candidates:[\(candidates)]")
                    }
                    let recovered = await session.recoverFailedSaveLoad()
                    let reason = Self.playbackMessage(String(describing: error))
                    if recovered {
                        try Task.checkCancellation()
                        let restored = try await run(
                            streamPositions: (try? sampledStreamPositions(for: Set(audio.keys))) ?? [:])
                        applySoundState(restored)
                        show(restored)
                        let saving = ["@@!save", "@@!quicksave"].contains(task.entryLabel.lowercased())
                        let log = task.entryLabel.lowercased() == "@@!log"
                        let message: String
                        switch task.entryLabel.lowercased() {
                        case "@@!quit": message = "无法启动退出，已恢复游戏画面。"
                        case "@@!reset": message = "无法返回标题，已恢复游戏画面。"
                        case "@@!config": message = "无法打开设置，已恢复游戏画面。"
                        default:
                            message = saving ? "保存失败，已返回游戏。" :
                                (log ? "无法打开日志，已返回游戏。" : "无法打开读档菜单，已返回游戏。")
                        }
                        issue = restored.isTerminal ? reason : "\(message)\n\(reason)"
                        if launch != nil {
                            FileHandle.standardError.write(Data("player_load_startup_recovered phase=\(restored.status.phase) steps=\(restored.status.steps) cause=\(error) failed_at=\(failedAt?.sourceFile ?? "-"):\(failedAt?.lineNumber ?? 0):\(failedAt?.byteOffset ?? 0) save_write_issue=\(saveWriteIssue ?? "-")\n".utf8))
                            if ThirdDesktop.check != nil {
                                FileHandle.standardError.write(Data("player_error=third_system_task_returned_after_failure\n".utf8))
                                DispatchQueue.main.async { NSApp.terminate(nil) }
                            }
                            if !moduleCandidates.isEmpty {
                                let candidates = moduleCandidates.map {
                                    "\($0.logicalPath)|\($0.sourceFile)|\($0.sourceSHA256)"
                                }.joined(separator: ";")
                                FileHandle.standardError.write(Data("player_load_module_candidates=\(candidates)\n".utf8))
                            }
                        }
                        if launch?.checkDialogueLoadStartupFailure == true, let before = beforeDialogueLoad {
                            guard String(describing: error) == "module_not_in_catalog",
                                  restored.status.phase == .waitingForEvent,
                                  restored.status.steps == before.status.steps,
                                  restored.messages == before.messages,
                                  issue?.hasPrefix("无法打开读档菜单，已返回游戏。") == true,
                                  issue?.components(separatedBy: "\n").last == "module_not_in_catalog" else {
                                throw ResourceError.rejected("player_dialogue_load_startup_recovery_probe_failed")
                            }
                            let continued = try await run(input: .click,
                                streamPositions: (try? sampledStreamPositions(for: Set(audio.keys))) ?? [:])
                            show(continued)
                            guard continued.status.steps > restored.status.steps, !continued.isTerminal else {
                                throw ResourceError.rejected("player_dialogue_load_probe_continuation_failed")
                            }
                            FileHandle.standardError.write(Data("player_dialogue_load_startup_recovered=1 continued_steps=\(continued.status.steps)\n".utf8))
                        }
                    } else {
                        issue = reason
                    }
                    if launch?.checkLoadConfirmationSlot != nil {
                        FileHandle.standardError.write(Data("player_load_confirmation_probe_error=\(error)\n".utf8))
                    }
                    if launch?.checkQuickSave == true || quickLoadConfirmation != nil { throw error }
                    if let launch, launch.checkLoadPage || launch.checkLoadCancel {
                        let probe = launch.checkLoadEscape ? "escape" : (launch.checkLoadCancel ? "cancel" : "page")
                        FileHandle.standardError.write(Data("player_load_\(probe)_probe_error=\(error)\n".utf8))
                    }
                }
                return
            }
            if launch?.checkChoiceTimer == true, choiceCursor == 0, next.waitingForChoice, !next.choices.isEmpty {
                var updated = next
                var deadlines: [Int32] = []
                for _ in 0..<3 {
                    deadlines.append(try await session.reachChoiceTimerDeadline())
                    let previousSteps = updated.status.steps
                    updated = try await run(input: .timerTick,
                        streamPositions: (try? sampledStreamPositions(for: Set(audio.keys))) ?? [:])
                    show(updated)
                    guard updated.waitingForChoice, updated.choiceButtons == next.choiceButtons,
                          updated.status.steps > previousSteps else {
                        throw ResourceError.rejected("player_choice_timer_probe_failed")
                    }
                }
                guard let choice = session.replayChoices.first, updated.choices.contains(choice) else {
                    throw ResourceError.rejected("player_replay_choice_unavailable")
                }
                FileHandle.standardError.write(Data("player_choice_timer_verified=1 deadlines=\(deadlines) choices=\(updated.choices.count)\n".utf8))
                choiceCursor = 1
                pending = .choice(choice)
                continue
            }
            if checkedAudioResume { return }
            if let launch, let selectedIndex = choiceAwaitingReceipt, launch.replayRoute || launch.checkChoiceCount > 0 {
                guard next.status.phase != .stopped, launch.replayRoute || !next.waitingForChoice else {
                    throw ResourceError.rejected("player_choice_probe_failed")
                }
                let marker = choiceCursor == 1 ? "player_first_choice_resolved=1" : "player_choices_resolved=\(choiceCursor)"
                FileHandle.standardError.write(Data("\(marker) steps=\(next.status.steps) selected_index=\(selectedIndex)\n".utf8))
                choiceAwaitingReceipt = nil
                if launch.checkChoiceCount > 0, choiceCursor >= launch.checkChoiceCount { return }
            }
            let drivesReplay = launch?.replayRoute == true &&
                (launch?.recoverAutosaveSlot == nil || namedAutosaveRouteAdopted)
            if drivesReplay, startedFromLaunch, next.canStartFromTitle {
                if namedAutosaveRouteAdopted, choiceCursor != session.replayChoices.count {
                    throw ResourceError.rejected("player_autosave_route_choices_not_consumed")
                }
                guard !reportedRouteReturn else { return }
                reportedRouteReturn = true
                FileHandle.standardError.write(Data("player_route_returned_to_title choices=\(choiceCursor) steps=\(next.status.steps)\n".utf8))
                return
            }
            if launch?.checkCutinLoad == true, next.status.phase == .waitingForEvent,
               (next.cutin?.opacity ?? 0) > 0 {
                visibleCutinWaits += 1
                if cutinVideo?.currentItem?.status == .readyToPlay { readyCutinWaits += 1 }
                if let handle = next.windowLoadButton,
                   next.layers.contains(where: { $0.id == handle && $0.opacity > 0 }) {
                    selectableCutinWaits += 1
                }
            }
            if launch?.checkDialogueLoad == true, !startedDialogueLoadProbe, !next.messages.isEmpty,
               launch?.checkCutinLoad != true || ((next.cutin?.opacity ?? 0) > 0 && cutinVideo?.currentItem?.status == .readyToPlay),
               let handle = next.windowLoadButton,
               next.layers.contains(where: { $0.id == handle && $0.opacity > 0 }) {
                startedDialogueLoadProbe = true
                beforeDialogueLoad = next
                dialogueLoadLoopingAudio = audio.filter { $0.value.numberOfLoops < 0 && $0.value.isPlaying }
                pending = next.windowTaskInput(.load, handle: handle)
                continue
            }
            if launch?.checkDialogueSaveWrite == true, !dialogueSaveProbeCompleted, launch?.checkTimedWaitSaveWrite != true,
               !saveWriteProbeStarted,
               !next.messages.isEmpty, let handle = next.windowSaveButton {
                if saveWriteDialogueClicksRemaining > 0 {
                    saveWriteDialogueClicksRemaining -= 1
                    pending = .click
                    continue
                }
                saveWriteProbeStarted = true
                let activeStreams = next.activeSoundChannels.compactMap(ScriptMachine.streamSaveChannelIndex).sorted()
                let hostStreams = audio.keys.compactMap(ScriptMachine.streamSaveChannelIndex).sorted()
                let hostState = audio.compactMap { channel, player -> String? in
                    guard let stream = ScriptMachine.streamSaveChannelIndex(channel) else { return nil }
                    return "\(stream):playing=\(player.isPlaying):position=\(player.currentTime):duration=\(player.duration)"
                }.sorted()
                let saveButtonBounds = next.layers.first(where: { $0.id == handle })?.bounds
                let saveButtonRegion = saveButtonBounds.map {
                    "\(Int($0.minX)),\(Int($0.minY)),\(Int($0.maxX)),\(Int($0.maxY))"
                } ?? "unavailable"
                FileHandle.standardError.write(Data(
                    "player_window_save_dispatched=1 steps=\(next.status.steps) dialogue_clicks=\(launch?.checkDialogueSaveWriteClickCount ?? 0) save_button_region=\(saveButtonRegion) active_streams=\(activeStreams) host_streams=\(hostStreams) host_state=\(hostState)\n".utf8))
                for transition in saveCheckStreamTransitions {
                    FileHandle.standardError.write(Data(
                        "player_save_stream_transition step=\(transition.step) source=\(transition.location.sourceFile) line=\(transition.location.lineNumber) action=\(transition.action) before=\(transition.before) after=\(transition.after)\n".utf8))
                }
                if saveCheckStreamTransitionsOmitted > 0 {
                    FileHandle.standardError.write(Data("player_save_stream_transition_omitted=\(saveCheckStreamTransitionsOmitted)\n".utf8))
                }
                pending = next.windowTaskInput(.save, handle: handle)
                continue
            }
            if launch?.checkTimedWaitSaveWrite == true, !timedWaitSaveProbeTriggered,
               next.status.phase == .waitingForEvent, !next.waitingForChoice,
               !next.messages.isEmpty, next.windowSaveButton != nil {
                guard timedWaitSaveProbeAdvanceCount < 256 else {
                    throw ResourceError.rejected("timed_wait_save_probe_click_limit")
                }
                timedWaitSaveProbeAdvanceCount += 1
                pending = .click
                continue
            }
            if launch?.checkTimedWaitSaveWrite == true, !timedWaitSaveProbeTriggered,
               next.waitingForChoice {
                throw ResourceError.rejected("timed_wait_save_probe_choice_before_timer")
            }
            if launch?.checkWindowView == true, !next.messages.isEmpty,
               let handle = next.windowViewButton,
               next.layers.contains(where: { $0.id == handle && $0.opacity > 0 }) {
                let hidden = try await run(input: .windowViewButton(handle),
                    streamPositions: (try? sampledStreamPositions(for: Set(audio.keys))) ?? [:])
                show(hidden)
                let restored = try await run(input: .click,
                    streamPositions: (try? sampledStreamPositions(for: Set(audio.keys))) ?? [:])
                show(restored)
                guard hidden.dialogueWindowHidden, !restored.dialogueWindowHidden,
                      restored.status.steps == hidden.status.steps,
                      restored.messages == next.messages else {
                    throw ResourceError.rejected("player_window_view_probe_failed")
                }
                FileHandle.standardError.write(Data("player_window_view_restored=1\n".utf8))
                return
            }
            if let probe = launch?.dialogueLogProbe, startedFromLaunch, !startedDialogueLogProbe, launchClicks >= probe.clicks,
               next.canOpenDialogueLog {
                pending = .openDialogueLog(playback: next.playbackIdentity, steps: next.status.steps)
                continue
            }
            if launch?.advanceToDialogue == true, launch?.checkCutinLoad != true, !next.messages.isEmpty {
                let count = await session.dialogueHistory().count
                try Task.checkCancellation()
                FileHandle.standardError.write(Data("player_dialogue_history_count=\(count)\n".utf8))
            }
            if let launch, (launch.startAtTitle || launch.openLoadMenu || launch.checkTitleQuitResponse != nil), next.canStartFromTitle,
               !startedFromLaunch, titlePointerOnRight != true {
                titlePointerOnRight = true
                pending = .titlePointer(x: 1100, y: 360)
            } else if launch?.checkTitleQuitResponse != nil, next.canStartFromTitle, !startedFromLaunch {
                guard let handle = next.titleButtonLabels.first(where: { $0.value == "退出" })?.key,
                      let index = next.titleButtons[handle] else {
                    throw ResourceError.rejected("player_title_quit_button_unavailable")
                }
                startedFromLaunch = true
                let bounds = next.layers.first(where: { $0.id == handle })?.bounds
                pending = .canvasClick(x: Int32(clamping: Int((bounds?.midX ?? 0).rounded())),
                                       y: Int32(clamping: Int((bounds?.midY ?? 0).rounded())), titleButton: index)
            } else if launch?.openLoadMenu == true, next.canStartFromTitle, !startedFromLaunch {
                guard let handle = next.titleButtonLabels.first(where: { $0.value == "读取存档" })?.key,
                      let index = next.titleButtons[handle] else {
                    throw ResourceError.rejected("player_title_load_button_unavailable")
                }
                startedFromLaunch = true
                let bounds = next.layers.first { $0.id == handle }?.bounds
                pending = .canvasClick(x: Int32(clamping: Int((bounds?.midX ?? 0).rounded())),
                                       y: Int32(clamping: Int((bounds?.midY ?? 0).rounded())), titleButton: index)
                FileHandle.standardError.write(Data("player_title_load_dispatched=1\n".utf8))
            } else if launch?.startAtTitle == true, next.canStartFromTitle, !startedFromLaunch {
                startedFromLaunch = true
                pending = .start
            } else if !next.choices.isEmpty,
                      drivesReplay || (launch?.checkChoiceCount ?? 0) > 0 ||
                      (launch?.advanceToOpacity == true && !observedOpacity) || launch?.checkAudioResume == true {
                guard choiceCursor < session.replayChoices.count else {
                    if launch?.replayRoute == true {
                        throw ResourceError.rejected("player_replay_choices_exhausted: \(choiceCursor) choices, step \(next.status.steps)")
                    }
                    return
                }
                let choice = session.replayChoices[choiceCursor]
                guard next.choices.contains(choice) else {
                    throw ResourceError.rejected("player_replay_choice_unavailable")
                }
                choiceCursor += 1
                pending = .choice(choice)
            } else if startedFromLaunch, next.status.phase == .waitingForEvent,
                      !next.canStartFromTitle, !next.waitingForChoice,
                      (drivesReplay && launchClicks < 24000 ||
                       launch?.dialogueLogProbe.map { launchClicks < $0.clicks } == true ||
                       launch?.advanceToChoice == true && launchClicks < ((launch?.checkChoiceCount ?? 0) > 0 ? 24000 : 4000) ||
                       launch?.checkCutinLoad == true && !startedDialogueLoadProbe && launchClicks < 300 ||
                       launch?.advanceToDialogue == true && next.messages.isEmpty && launchClicks < 24 ||
                       launch?.checkAudioResume == true && launchClicks < 4000 ||
                       launch?.advanceToOpacity == true && !observedOpacity && launchClicks < 24000) {
                launchClicks += 1
                pending = .click
            } else if startedFromLaunch, launch?.checkCutinLoad == true, !startedDialogueLoadProbe, launchClicks >= 300 {
                throw ResourceError.rejected("player_cutin_load_probe_no_target: visible=\(visibleCutinWaits) ready=\(readyCutinWaits) selectable=\(selectableCutinWaits)")
            } else if startedFromLaunch, drivesReplay, launchClicks >= 24000,
                      next.status.phase == .waitingForEvent, !next.waitingForChoice {
                throw ResourceError.rejected("player_replay_click_limit: \(launchClicks) clicks, step \(next.status.steps)")
            } else {
                return
            }
        }
    }

    nonisolated private func dialogueFont(_ name: String?, size: CGFloat) -> NSFont {
        if ThirdDesktop.bundled, name == "黑体" || name == "ＭＳ 明朝" || name == nil,
           let font = NSFont(name: "HiraMinProN-W3", size: size) { return font }
        if let name, !name.isEmpty {
            if let installed = NSFont(name: name, size: size) { return installed }
            let substitute: String?
            switch name.applyingTransform(.fullwidthToHalfwidth, reverse: false) {
            case "MS 明朝": substitute = "HiraMinProN-W3"
            case "MS ｺﾞｼｯｸ": substitute = "HiraKakuProN-W3"
            default: substitute = nil
            }
            if let substitute, let font = NSFont(name: substitute, size: size) { return font }
        }
        return NSFont.systemFont(ofSize: size)
    }

    nonisolated private func dialogueFont(_ name: String?, size: CGFloat, supporting text: String) -> NSFont {
        let base = dialogueFont(name, size: size)
        guard !text.isEmpty else { return base }
        let length = (text as NSString).length
        return CTFontCreateForString(base as CTFont, text as CFString,
                                     CFRange(location: 0, length: length)) as NSFont
    }

    nonisolated private func appendDialogueText(_ value: String, to output: NSMutableAttributedString,
                                                baseFont: NSFont, size: CGFloat, widthScale: CGFloat,
                                                color: NSColor) {
        let source = value as NSString
        var location = 0
        while location < source.length {
            let range = source.rangeOfComposedCharacterSequence(at: location)
            let fallback = CTFontCreateForString(baseFont as CTFont, value as CFString,
                CFRange(location: range.location, length: range.length))
            var matrix = CGAffineTransform(scaleX: widthScale, y: 1)
            let font = CTFontCreateCopyWithAttributes(fallback, size, &matrix, nil)
            output.append(NSAttributedString(string: source.substring(with: range), attributes: [
                .font: font,
                .foregroundColor: color
            ]))
            location = NSMaxRange(range)
        }
    }

    nonisolated private func dialogueColor(_ argb: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((argb >> 16) & 255) / 255,
                green: CGFloat((argb >> 8) & 255) / 255,
                blue: CGFloat(argb & 255) / 255, alpha: CGFloat(argb >> 24) / 255)
    }

    nonisolated private func messageGeometry(_ layer: ScriptMachine.MessageTextLayer, background: PlayerLayer?,
                                 viewport: PlayerViewport) -> (frame: CGRect, transform: CGAffineTransform)? {
        let scaleX = CGFloat(background?.scaleXPercent ?? layer.scaleXPercent) / 100
        let scaleY = CGFloat(background?.scaleYPercent ?? layer.scaleYPercent) / 100
        guard let bounds = layer.canvasBounds, scaleX != 0, scaleY != 0 else { return nil }
        // Idle visual updates move the raster while message bounds retain their snapshot origin.
        let offsetX = background.map { ($0.messageSurfaceOrigin?.x ?? $0.bounds.minX) - CGFloat(layer.x) } ?? 0
        let offsetY = background.map { ($0.messageSurfaceOrigin?.y ?? $0.bounds.minY) - CGFloat(layer.y) } ?? 0
        let frame = viewport.displayRect(CGRect(x: CGFloat(bounds[0]) + offsetX, y: CGFloat(bounds[1]) + offsetY,
            width: CGFloat(bounds[2] - bounds[0]), height: CGFloat(bounds[3] - bounds[1])))
        guard !frame.isEmpty else { return nil }
        let anchor = CGRect(x: CGFloat(layer.x), y: CGFloat(layer.y), width: 0, height: 0)
        let backgroundFrame = viewport.displayRect(background?.bounds ?? anchor)
        let origin = CGPoint(x: scaleX < 0 ? backgroundFrame.maxX : backgroundFrame.minX,
                             y: scaleY < 0 ? backgroundFrame.maxY : backgroundFrame.minY)
        let transform = CGAffineTransform(translationX: origin.x, y: origin.y)
            .scaledBy(x: scaleX, y: scaleY)
            .translatedBy(x: -backgroundFrame.minX, y: -backgroundFrame.minY)
        return (frame, transform)
    }

    private func canvasVideo(_ player: AVPlayer, bounds: CGRect, opacity: Double = 1, traceCutin: Bool = false) -> some View {
        GeometryReader { geometry in
            let frame = PlayerViewport(geometry.size).displayRect(bounds)
            PlayerVideoView(player: player, traceCutin: traceCutin)
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
                .opacity(opacity)
        }
        .clipShape(PlayerCanvasClip())
        .allowsHitTesting(false)
    }

    private func encodeCaptureThumbnail(_ png: Data, width: Int, height: Int) throws -> Data {
        let capture = try ResourceImage.decode(png).image
        guard (1...512).contains(width), (1...512).contains(height),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                  bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw ResourceError.rejected("game_thread_thumbnail_context_unavailable")
        }
        context.interpolationQuality = .high
        context.draw(capture, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage(),
              let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [:]) else {
            throw ResourceError.rejected("game_thread_thumbnail_encode_failed")
        }
        return jpeg
    }

    private func saveCaptureScene(_ next: PlayerState, through priority: Int32, holdCutin: Bool) async throws -> PlayerState {
        try Task.checkCancellation()
        let canvasBounds = CGRect(x: 0, y: 0, width: PlayerViewport.width, height: PlayerViewport.height)
        guard next.movie == nil else {
            throw ResourceError.rejected("game_thread_video_capture_unsupported")
        }
        var capturedState = next
        if let cutin = next.cutin, cutin.priority <= priority, cutin.opacity > 0,
           cutin.bounds.intersects(canvasBounds) {
            guard let player = cutinVideo, let item = player.currentItem, item.status == .readyToPlay,
                  player.currentTime().seconds.isFinite else {
                throw ResourceError.rejected("game_thread_cutin_frame_unavailable")
            }
            if holdCutin { pauseCutinForLoad(player) }
            let requested = player.currentTime()
            let (frame, actual) = try await PlayerMovie.captureFrame(in: item.asset, at: requested)
            guard cutinVideo === player, player.currentItem === item else {
                throw ResourceError.rejected("game_thread_cutin_frame_source_changed")
            }
            guard frame.width == Int(cutin.bounds.width), frame.height == Int(cutin.bounds.height) else {
                throw ResourceError.rejected("game_thread_cutin_frame_size_mismatch")
            }
            capturedState.layers.append(PlayerLayer(id: cutin.id, image: frame, hoverImage: nil,
                x: Int32(cutin.bounds.minX), y: Int32(cutin.bounds.minY), priority: cutin.priority,
                opacity: cutin.opacity, scaleXPercent: 100, scaleYPercent: 100,
                alignmentXPercent: 0, alignmentYPercent: 0, textureFilter: nil,
                usesVolumeButtonOffsets: false, isWindowControl: false))
            capturedState.layers.sort { ($0.priority, $0.id) < ($1.priority, $1.id) }
            if launch?.checkCutinLoad == true {
                FileHandle.standardError.write(Data("player_cutin_capture_frame=\(actual.seconds) requested=\(requested.seconds)\n".utf8))
            }
        }
        return capturedState
    }

    private func captureScenePNG(_ state: PlayerState, through priority: Int32, showPointerHover: Bool = true) throws -> Data {
        let capture = ImageRenderer(content: sceneFrameCanvas(state, showPointerHover: showPointerHover, cursorUptime: 0) { layerPriority, _ in
            layerPriority <= priority
        }
        .frame(width: PlayerViewport.width, height: PlayerViewport.height)
        .background(.black))
        guard let image = capture.cgImage,
              image.width == Int(PlayerViewport.width), image.height == Int(PlayerViewport.height),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw ResourceError.rejected("game_thread_image_capture_render_failed")
        }
        return data
    }

    private func sceneCenterSRGB(_ png: Data) -> String? {
        guard let image = NSBitmapImageRep(data: png)?.cgImage,
              let pixel = image.cropping(to: CGRect(x: image.width / 2, y: image.height / 2, width: 1, height: 1)),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: space, bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = context.data else { return nil }
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let channels = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: 3)
        return channels.map(String.init).joined(separator: ",")
    }

    @ViewBuilder
    private func sceneCanvas(_ state: PlayerState,
                             includes: @escaping (Int32, UInt64) -> Bool) -> some View {
        if !state.dialogueWindowHidden && state.layers.contains(where: {
            $0.isDialogueCursor && $0.opacity > 0 && includes($0.priority, $0.id)
        }) {
            // The wait marker follows display time even while the script's
            // placement clock is paused or an automatic callback is running.
            TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { _ in
                sceneFrameCanvas(state, showPointerHover: true, cursorUptime: ProcessInfo.processInfo.systemUptime,
                                 includes: includes)
            }
        } else {
            sceneFrameCanvas(state, showPointerHover: true, cursorUptime: 0, includes: includes)
        }
    }

    private func sceneFrameCanvas(_ state: PlayerState, showPointerHover: Bool, cursorUptime: TimeInterval,
                             includes: @escaping (Int32, UInt64) -> Bool) -> some View {
        let hoveredButton = showPointerHover ? self.hoveredButton : nil
        let showUpperDialogueMenu = showPointerHover && upperDialogueMenuVisible(state)
        let traceTitleCanvas = ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_TITLE_CANVAS"] == "1"
        let traceDialogueCanvas = ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_DIALOGUE_CANVAS"] == "1"
        return Canvas { canvas, size in
            let viewport = PlayerViewport(size)
            var context = canvas
            context.clip(to: Path(viewport.canvasBounds))
            let descendingAlbumViewerOrder =
                state.status.currentLocation?.sourceFile.lowercased().hasSuffix("/script/albummode/viewfunction.s") == true
            let dialogueLayers = state.dialogueWindowHidden ? [] : state.messageLayers
            let messages = dialogueLayers.compactMap { layer
                -> (priority: Int32, layer: ScriptMachine.MessageTextLayer)? in
                guard let priority = layer.priority, includes(priority, layer.id) else { return nil }
                return (priority, layer)
            }.sorted {
                let lhs = ($0.priority, $0.layer.id)
                let rhs = ($1.priority, $1.layer.id)
                return descendingAlbumViewerOrder ? lhs > rhs : lhs < rhs
            }
            let backgrounds = messages.isEmpty ? [:] : Dictionary(
                state.layers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
            )
            var nextMessage = 0
            var dialogueEnd: CGPoint?
            func drawMessage(_ layer: ScriptMachine.MessageTextLayer) {
                let background = backgrounds[layer.id]
                // A message and its raster can share the same script image object.
                let opacity = state.fullTextAlphas[layer.id] ?? background?.opacity ?? 255
                guard opacity > 0, let geometry = messageGeometry(layer, background: background, viewport: viewport) else { return }
                // In the V5 dialogue frame the text box starts above the
                // first baseline. The shipped layout reserves room for
                // readings. Keep the name and center-text origins separate.
                let body = ThirdDesktop.bundled && layer.priority == 1100 && background?.messageSurfaceOrigin != nil
                let name = ThirdDesktop.bundled && layer.priority == 1105
                let frame: CGRect
                if body { frame = geometry.frame.offsetBy(dx: 3 * viewport.scale, dy: 10 * viewport.scale) }
                else if name { frame = geometry.frame.offsetBy(dx: 2 * viewport.scale, dy: 2 * viewport.scale) }
                else { frame = geometry.frame }
                let text = NSMutableAttributedString()
                let legacyText = ThirdDesktop.bundled && (layer.priority == 1100 || layer.priority == 1105)
                let previewText = ThirdDesktop.bundled && state.isSystemLoadFrame &&
                    layer.x == 356 && (layer.y == 225 || layer.y == 491)
                let wrapName = legacyText && layer.priority == 1105 && layer.runs.count == 1 &&
                    !layer.text.isEmpty && !layer.text.hasPrefix("【")
                for run in layer.runs {
                    if let advance = run.horizontalAdvance {
                        var callbacks = CTRunDelegateCallbacks(version: kCTRunDelegateVersion1,
                            dealloc: { $0.deallocate() }, getAscent: { _ in 0 }, getDescent: { _ in 0 },
                            getWidth: { $0.load(as: CGFloat.self) })
                        let width = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<CGFloat>.size,
                                                                     alignment: MemoryLayout<CGFloat>.alignment)
                        width.storeBytes(of: CGFloat(advance) * viewport.scale, as: CGFloat.self)
                        if let delegate = CTRunDelegateCreate(&callbacks, width) {
                            text.append(NSAttributedString(string: "\u{fffc}", attributes: [
                                NSAttributedString.Key(kCTRunDelegateAttributeName as String): delegate
                            ]))
                        } else {
                            width.deallocate()
                        }
                        continue
                    }
                    let pointSize = previewText ? min(CGFloat(run.height), 20) : CGFloat(run.height)
                    let fontSize = max(1, pointSize * viewport.scale)
                    let baseFont = dialogueFont(run.fontName, size: fontSize)
                    let widthScale = CGFloat(run.width) / CGFloat(run.height)
                    let color = dialogueColor(run.colorARGB)
                    if let reading = run.ruby, !reading.text.isEmpty {
                        let readingSize = reading.height.map { max(1, CGFloat($0) * viewport.scale) } ?? fontSize / 2
                        let readingBase = dialogueFont(reading.fontName ?? run.fontName, size: readingSize)
                        let ratio = reading.width.flatMap { width in reading.height.map { CGFloat(width) / CGFloat($0) } } ?? 1
                        var readingMatrix = CGAffineTransform(scaleX: ratio, y: 1)
                        let readingFallback = CTFontCreateForString(readingBase as CTFont, reading.text as CFString,
                            CFRange(location: 0, length: (reading.text as NSString).length))
                        let readingFont = CTFontCreateCopyWithAttributes(readingFallback, readingSize, &readingMatrix, nil)
                        let ruby = CTRubyAnnotationCreateWithAttributes(
                            .center, .auto, .before, reading.text as CFString,
                            [kCTFontAttributeName: readingFont,
                             kCTForegroundColorAttributeName: dialogueColor(reading.colorARGB ?? run.colorARGB).cgColor] as CFDictionary)
                        let fallback = CTFontCreateForString(baseFont as CTFont, run.text as CFString,
                            CFRange(location: 0, length: (run.text as NSString).length))
                        var matrix = CGAffineTransform(scaleX: widthScale, y: 1)
                        let font = CTFontCreateCopyWithAttributes(fallback, fontSize, &matrix, nil)
                        let attributes: [NSAttributedString.Key: Any] = [
                            .font: font, .foregroundColor: color,
                            NSAttributedString.Key(kCTRubyAnnotationAttributeName as String): ruby
                        ]
                        text.append(NSAttributedString(string: run.text, attributes: attributes))
                    } else {
                        let value = wrapName ? "【" + run.text + "】" : run.text
                        appendDialogueText(value, to: text, baseFont: baseFont, size: fontSize,
                                           widthScale: widthScale, color: color)
                    }
                }
                let typesetter = CTFramesetterCreateWithAttributedString(text)
                let path = CGPath(rect: CGRect(origin: .zero, size: frame.size), transform: nil)
                let textFrame = CTFramesetterCreateFrame(typesetter, CFRange(), path, nil)
                let border: CTFrame?
                if (legacyText || previewText) && text.length > 0 {
                    let outlines = NSMutableAttributedString(attributedString: text)
                    outlines.addAttributes([.strokeColor: NSColor.black, .strokeWidth: legacyText ? 12.0 : 9.0],
                                           range: NSRange(location: 0, length: outlines.length))
                    border = CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(outlines), CFRange(), path, nil)
                } else { border = nil }
                if background?.messageSurfaceOrigin != nil, text.length > 0,
                   let lines = CTFrameGetLines(textFrame) as? [CTLine], let lastLine = lines.last {
                    var baseline = CGPoint.zero
                    CTFrameGetLineOrigins(textFrame, CFRange(location: lines.count - 1, length: 1), &baseline)
                    let lineWidth = CTLineGetTypographicBounds(lastLine, nil, nil, nil)
                    dialogueEnd = CGPoint(x: frame.minX + baseline.x + lineWidth,
                                          y: frame.maxY - baseline.y).applying(geometry.transform)
                }
                context.withCGContext { graphics in
                    graphics.saveGState()
                    defer { graphics.restoreGState() }
                    graphics.concatenate(geometry.transform)
                    graphics.setAlpha(CGFloat(opacity) / 255)
                    graphics.clip(to: frame)
                    graphics.translateBy(x: frame.minX, y: frame.maxY)
                    graphics.scaleBy(x: 1, y: -1)
                    let marginX = CGFloat(layer.surfaceMargins[0]) * viewport.scale
                    let marginY = CGFloat(layer.surfaceMargins[1]) * viewport.scale
                    let surfaceSize = CGSize(width: max(4 * viewport.scale, frame.width) + 2 * marginX,
                                             height: max(4 * viewport.scale, frame.height) + 2 * marginY)
                    if let mask = state.centerTextMasks[layer.id] {
                        graphics.clip(to: CGRect(origin: CGPoint(x: -marginX, y: -marginY), size: surfaceSize), mask: mask)
                    }
                    // The surface offset is cancelled when projecting the text area back to the canvas.
                    if surfaceSize.width > 0, surfaceSize.height > 0,
                       surfaceSize.width <= 4096, surfaceSize.height <= 4096,
                       let surface = CGLayer(graphics, size: surfaceSize, auxiliaryInfo: nil),
                       let surfaceContext = surface.context {
                        surfaceContext.translateBy(x: marginX, y: marginY)
                        surfaceContext.textMatrix = .identity
                        if let border { CTFrameDraw(border, surfaceContext) }
                        CTFrameDraw(textFrame, surfaceContext)
                        graphics.draw(surface, at: CGPoint(x: -marginX, y: -marginY))
                    } else {
                        graphics.textMatrix = .identity
                        if let border { CTFrameDraw(border, graphics) }
                        CTFrameDraw(textFrame, graphics)
                    }
                }
                if traceDialogueCanvas, layer.canvasBounds != nil, text.length > 0,
                   frame.intersects(viewport.canvasBounds), CFArrayGetCount(CTFrameGetLines(textFrame)) > 0 {
                    let uptime = ProcessInfo.processInfo.systemUptime
                    let overlap = state.layers.first { $0.id == PlayerLayer.openingWhiteOverlapID }?.opacity ?? 0
                    FileHandle.standardError.write(Data(
                        "player_dialogue_canvas id=\(layer.id) steps=\(state.status.steps) alpha=\(opacity) uptime=\(uptime) opening_overlap=\(overlap) bounds=\(layer.canvasBounds ?? []) origin=\(layer.x),\(layer.y) directives=\(layer.unhandledDirectives.joined(separator: ","))\n".utf8))
                }
            }
            let dialogueIDs = Set(state.messageLayers.map(\.id))
            let albumViewerLayers: [PlayerLayer]
            if descendingAlbumViewerOrder {
                // The bounded CLI gallery candidate applies descending scene depth in this viewer.
                albumViewerLayers = state.layers.sorted {
                    if $0.priority == $1.priority { return $0.id < $1.id }
                    return $0.priority > $1.priority
                }
            } else {
                albumViewerLayers = state.layers
            }
            for layer in albumViewerLayers where includes(layer.priority, layer.id) {
                if layer.isUpperDialogueMenu && !showUpperDialogueMenu { continue }
                if state.textInProgress && layer.isDialogueCursor { continue }
                if state.dialogueWindowHidden &&
                    (layer.isWindowControl || layer.isDialogueCursor || dialogueIDs.contains(layer.id)) { continue }
                // Draw the message just above its own background, before later peers.
                while !descendingAlbumViewerOrder, nextMessage < messages.count,
                      (messages[nextMessage].priority, messages[nextMessage].layer.id) < (layer.priority, layer.id) {
                    drawMessage(messages[nextMessage].layer)
                    nextMessage += 1
                }
                if let parts = layer.thirdDraws {
                    for part in parts where part.alpha > 0 {
                        var pass = context
                        pass.opacity = Double(part.alpha) * Double(layer.opacity) / (255 * 255)
                        switch part.blend {
                        case .add: pass.blendMode = .plusLighter
                        case .invert: pass.blendMode = .difference
                        case .multiply: pass.blendMode = .multiply
                        case .normal: break
                        }
                        let bounds = viewport.displayRect(part.rect.applying(layer.cameraTransform))
                        if part.mirrored {
                            pass.translateBy(x: bounds.midX, y: bounds.midY)
                            pass.scaleBy(x: -1, y: 1)
                            pass.translateBy(x: -bounds.midX, y: -bounds.midY)
                        }
                        pass.draw(Image(decorative: part.image, scale: 1), in: bounds)
                    }
                    continue
                }
                if let textures = layer.dialogueFrameTextures {
                    for texture in textures {
                        var textureContext = context
                        let alpha = (Int(texture.alpha) * Int(layer.opacity) + 127) / 255
                        textureContext.opacity = Double(alpha) / 255
                        textureContext.draw(Image(decorative: texture.image, scale: 1).interpolation(.none),
                                            in: viewport.displayRect(texture.bounds))
                    }
                    continue
                }
                let isHovered = layer.id == hoveredButton && layer.hoverImage != nil
                let raster = isHovered ? (layer.hoverImage ?? layer.image) : layer.image
                // 0x54fe9c and 0x5345e0 select fractional sampling for filter 2.
                let rasterImage = Image(decorative: raster, scale: 1)
                let image: Image
                switch layer.textureFilter {
                case 1: image = rasterImage.interpolation(.none)
                case 2: image = rasterImage.interpolation(.low)
                default: image = rasterImage
                }
                // Button_s type-4 raster positions differ from the type-6 hit rectangle.
                let textureOffset: CGFloat = layer.usesVolumeButtonOffsets ? (isHovered ? 3 : 5) : 0
                let bounds = layer.bounds(for: raster, textureOffset: textureOffset)
                guard !bounds.isEmpty else { continue }
                var layerContext = context
                if layer.isAdditiveParticleOverlay || layer.isAdditiveFlash { layerContext.blendMode = .plusLighter }
                if layer.isScreenParticleOverlay { layerContext.blendMode = .screen }
                layerContext.opacity = Double(layer.opacity) / 255
                if layer.isLockedTitleLabel {
                    // Button.b's *OnLockEnable settles at 63, also the
                    // constant opacity of its *OnLockOffMouse action.
                    layerContext.opacity *= 63.0 / 255.0
                }
                var frame = viewport.displayRect(bounds)
                if layer.objectRoll != 0 {
                    let pivotX = frame.minX + frame.width * CGFloat(layer.alignmentXPercent) / 100
                    let pivotY = frame.minY + frame.height * CGFloat(layer.alignmentYPercent) / 100
                    layerContext.translateBy(x: pivotX, y: pivotY)
                    layerContext.rotate(by: .degrees(layer.objectRoll))
                    layerContext.translateBy(x: -pivotX, y: -pivotY)
                }
                if let degrees = layer.thirdAngle, degrees != 0 {
                    layerContext.translateBy(x: frame.midX, y: frame.midY)
                    layerContext.rotate(by: .degrees(degrees))
                    layerContext.translateBy(x: -frame.midX, y: -frame.midY)
                }
                if layer.isDialogueCursor {
                    // Click and Auto use the authored 75% texture scale.
                    frame = frame.insetBy(dx: frame.width / 8, dy: frame.height / 8)
                }
                if layer.isDialogueCursor && ThirdDesktop.bundled {
                    // In V5 the script already computes the pen position.
                    frame.origin = CGPoint(x: frame.minX - frame.width / 2, y: frame.minY - frame.height / 2)
                    let t = cursorUptime.truncatingRemainder(dividingBy: 2)
                    let size = CGFloat(0.5 + 0.5 * min(t, 2 - t)) * 48 * viewport.scale
                    let rect = CGRect(x: frame.minX + frame.width / 2 - size / 2,
                                      y: frame.minY + frame.height / 2 - size / 2, width: size, height: size)
                    for spin in [180.0, 360.0] {
                        var cursor = layerContext
                        cursor.translateBy(x: rect.midX, y: rect.midY)
                        cursor.rotate(by: .degrees(t * spin))
                        cursor.translateBy(x: -rect.midX, y: -rect.midY)
                        cursor.blendMode = .plusLighter
                        if state.dialogueAutoActive { cursor.addFilter(.hueRotation(.degrees(75))) }
                        cursor.draw(image, in: rect)
                    }
                    continue
                }
                if layer.isDialogueCursor, let dialogueEnd {
                    frame.origin = CGPoint(x: dialogueEnd.x + 4 * viewport.scale,
                                           y: dialogueEnd.y - frame.height * 0.5)
                }
                if layer.isDialogueCursor {
                    let period = 0.75
                    let angle = -360 * cursorUptime.truncatingRemainder(dividingBy: period) / period
                    layerContext.translateBy(x: frame.midX, y: frame.midY)
                    layerContext.rotate(by: .degrees(angle))
                    layerContext.translateBy(x: -frame.midX, y: -frame.midY)
                    if state.dialogueAutoActive { layerContext.addFilter(.hueRotation(.degrees(75))) }
                }
                if layer.scaleXPercent < 0 || layer.scaleYPercent < 0 {
                    // Keep the current 2D anchor while reflecting the raster within its frame.
                    layerContext.translateBy(x: frame.midX, y: frame.midY)
                    layerContext.scaleBy(x: layer.scaleXPercent < 0 ? -1 : 1,
                                         y: layer.scaleYPercent < 0 ? -1 : 1)
                    layerContext.translateBy(x: -frame.midX, y: -frame.midY)
                }
                layerContext.draw(image, in: frame)
                if isHovered, state.titleButtons[layer.id] != nil, let mark = layer.titleHoverMark {
                    let cx = ThirdDesktop.bundled ? frame.midX + layer.titleMarkX * viewport.scale : frame.minX - 30 * viewport.scale
                    let center = CGPoint(x: cx, y: frame.midY)
                    let width = CGFloat(mark.width) * viewport.scale
                    let height = CGFloat(mark.height) * viewport.scale
                    var markerContext = context
                    markerContext.opacity = layerContext.opacity
                    markerContext.translateBy(x: center.x, y: center.y)
                    let period = ThirdDesktop.bundled ? 4.0 : 3.0
                    let elapsed = ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: period)
                    markerContext.rotate(by: .degrees(elapsed * 360 / period))
                    markerContext.draw(Image(decorative: mark, scale: 1),
                                       in: CGRect(x: -width / 2, y: -height / 2, width: width, height: height))
                }
                if traceTitleCanvas, let tick = layer.titleSceneTick {
                    let uptime = ProcessInfo.processInfo.systemUptime
                    FileHandle.standardError.write(Data("player_title_canvas tick=\(tick) uptime=\(uptime)\n".utf8))
                }
                if let index = state.visibleChoiceButtons[layer.id], let label = state.choiceText[index] {
                    let size = state.choiceTextSizes[layer.id]
                    let width = min(frame.width, size.map { $0.width * viewport.scale } ?? frame.width)
                    let height = min(frame.height, size.map { $0.height * viewport.scale } ?? frame.height)
                    let textFrame = CGRect(x: frame.midX - width / 2, y: frame.midY - height / 2,
                                           width: width, height: height)
                    var labelContext = context
                    labelContext.opacity = layerContext.opacity
                    labelContext.clip(to: Path(textFrame))
                    let style = state.choiceTextStyles[layer.id]
                    let font = dialogueFont(style?.fontName,
                        size: max(1, CGFloat(style?.height ?? 24) * viewport.scale), supporting: label)
                    let color = dialogueColor(style?.colorARGB ?? 0xffff_ffff)
                    labelContext.draw(Text(label).font(Font(font)).foregroundColor(Color(nsColor: color)), in: textFrame)
                }
            }
            for message in messages.dropFirst(nextMessage) { drawMessage(message.layer) }
        }
    }

    private func seek(_ player: AVAudioPlayer, to milliseconds: Int32) {
        // 0x5a14d8 divides the stream seek operand by 1000.
        player.currentTime = min(player.duration, Double(max(0, milliseconds)) / 1000)
        if launch?.checkAudioResume == true {
            FileHandle.standardError.write(Data(
                "player_audio_seek requested_ms=\(milliseconds) actual_seconds=\(player.currentTime)\n".utf8))
        }
    }

    private func seek(_ player: AVAudioPlayer, toSeconds seconds: Double) {
        player.currentTime = min(player.duration, max(0, seconds))
        if launch?.checkAudioResume == true {
            FileHandle.standardError.write(Data(
                "player_audio_seek requested_seconds=\(seconds) actual_seconds=\(player.currentTime)\n".utf8))
        }
    }

    private func applySoundSeeks(_ next: PlayerState, excluding replacement: UInt64? = nil) {
        for (channel, seconds) in next.soundSeekSeconds where channel != replacement {
            if let player = audio[channel] { seek(player, toSeconds: seconds) }
        }
        for (channel, position) in next.soundSeeks where channel != replacement {
            if next.soundSeekSeconds[channel] == nil, let player = audio[channel] {
                seek(player, to: position)
            }
        }
    }

    private func exchangeStreams(_ request: ScriptMachine.SoundSwapRequest, previousIDs: [UInt64: UUID],
                                 transition: StreamChannelTransition?) throws {
        let first = request.first, second = request.second
        for channel in [first, second] {
            if let completion = audioCompletions[channel], completion.playbackID != previousIDs[channel] {
                throw ResourceError.rejected("player_stream_swap_identity_mismatch")
            }
        }
        let hostBefore = audio.keys.compactMap(ScriptMachine.streamSaveChannelIndex).sorted()
        var transferred = 0
        if first != second {
            func exchange<Key, Value>(_ values: inout [Key: Value], _ first: Key, _ second: Key) {
                let formerFirst = values[first]
                values[first] = values[second]
                values[second] = formerFirst
            }
            exchange(&audio, first, second)
            exchange(&audioSources, first, second)
            exchange(&audioPlaybackSteps, first, second)
            exchange(&audioCompletions, first, second)
            exchange(&audioGains, first, second)
            exchange(&channelTypes, first, second)
            for control in [SoundControl.volume, .pan] {
                let from = SoundFade(channel: first, control: control)
                let to = SoundFade(channel: second, control: control)
                transferred += [soundFades[from], soundFades[to]].compactMap { $0 }.count
                exchange(&soundFades, from, to)
            }
            audioCompletions[first]?.channel = first
            audioCompletions[second]?.channel = second
        }
        if launch?.checkDialogueSaveWrite == true, let transition {
            let hostAfter = audio.keys.compactMap(ScriptMachine.streamSaveChannelIndex).sorted()
            FileHandle.standardError.write(Data(
                "player_save_stream_transition_applied step=\(transition.step) source=\(transition.location.sourceFile) line=\(transition.location.lineNumber) first=\(ScriptMachine.streamSaveChannelIndex(first) ?? -1) second=\(ScriptMachine.streamSaveChannelIndex(second) ?? -1) host_before=\(hostBefore) host_after=\(hostAfter) transferred_controls=\(transferred)\n".utf8))
        }
    }

    private func removeAudio(channel: UInt64) {
        if launch?.replayRoute == true, let source = audioSources[channel] {
            FileHandle.standardError.write(Data(
                "player_route_audio_removed channel=\(channel) sha256=\(source.rangeSHA256)\n".utf8))
        }
        let completion = audioCompletions.removeValue(forKey: channel)
        completion?.channel = nil
        if let player = audio.removeValue(forKey: channel) {
            if let completion { completion.repeats.stop(player) }
            else { player.stop() }
        }
        audioSources.removeValue(forKey: channel)
        audioPlaybackSteps.removeValue(forKey: channel)
        audioGains.removeValue(forKey: channel)
        channelTypes.removeValue(forKey: channel)
        cancelSoundFades(channel: channel)
    }

    private func applySoundState(_ next: PlayerState, excludingSeekFor replacement: UInt64? = nil) {
        if next.isTerminal {
            stopAudio()
            return
        }
        for channel in Set(audio.keys).subtracting(next.activeSoundChannels) {
            removeAudio(channel: channel)
        }
        channelTypes = next.buses.channels
        busLevels = next.buses.levels
        for (channel, volume) in next.immediateSoundVolumes where audio[channel] != nil {
            audioGains[channel] = normalizedVolume(volume)
        }
        for (channel, pan) in next.immediateSoundPans {
            audio[channel]?.pan = normalizedPan(pan)
        }
        for (channel, change) in next.soundVolumeChanges where channel != replacement {
            applySoundChange(change, channel: channel, control: .volume, identity: next.playbackIdentity)
        }
        for (channel, change) in next.soundPanChanges where channel != replacement {
            applySoundChange(change, channel: channel, control: .pan, identity: next.playbackIdentity)
        }
        applySoundSeeks(next, excluding: replacement)
        applyMasterVolume()
    }

    private func cancelSoundFades(channel: UInt64) {
        soundFades.removeValue(forKey: SoundFade(channel: channel, control: .volume))?.task.cancel()
        soundFades.removeValue(forKey: SoundFade(channel: channel, control: .pan))?.task.cancel()
    }

    private func applySoundChange(_ change: ScriptMachine.SoundControlChange, channel: UInt64,
                                  control: SoundControl, identity: UUID) {
        let key = SoundFade(channel: channel, control: control)
        let previous = soundFades.removeValue(forKey: key)
        previous?.task.cancel()
        guard let player = audio[channel], let completion = audioCompletions[channel] else { return }
        let playbackID = completion.playbackID
        let target = control == .volume ? normalizedVolume(change.target) : normalizedPan(change.target)
        func apply(_ value: Float, channel: UInt64) {
            switch control {
            case .volume:
                audioGains[channel] = value
                player.volume = audibleLevel(value, channel: channel, master: masterGain)
            case .pan:
                player.pan = value
            }
        }
        let stationaryPan = control == .pan && change.delay == 0 &&
            (-256...256).contains(change.target) && player.pan == target
        guard !stationaryPan && (change.delay > 0 || change.duration > 0) else {
            apply(target, channel: channel)
            if let session {
                let kind: ScriptMachine.SoundControlKind = control == .volume ? .volume : .pan
                Task { await session.soundControlCompleted(change, playbackID: playbackID, control: kind, identity: identity) }
            }
            return
        }
        let issuedAt = ContinuousClock().now
        let volumeBaseline: Float? = control == .volume && change.delay > 0
            ? (change.savedVolumeRampTarget.map { Float($0) / 256 } ?? (previous == nil ? audioGains[channel] : nil)) : nil
        let fadeTask = Task { @MainActor in
            do {
                let delay = Duration.milliseconds(Int64(change.delay))
                let startsAfterDelay = change.savedVolumeRampTarget == nil
                if startsAfterDelay { try await Task.sleep(for: delay) }
                guard let current = completion.channel, audio[current] === player else { return }
                let start = control == .volume ? (audioGains[current] ?? 1) : player.pan
                let clock = ContinuousClock()
                let startTime = clock.now
                while true {
                    try Task.checkCancellation()
                    guard let current = completion.channel, audio[current] === player else { return }
                    let currentKey = SoundFade(channel: current, control: control)
                    guard soundFades[currentKey]?.change.token == change.token else { return }
                    let elapsed = startTime.duration(to: clock.now) + (startsAfterDelay ? delay : .zero)
                    let sample = change.sample(initial: start, target: target,
                                               elapsedMilliseconds: elapsed / .milliseconds(1))
                    apply(sample.value, channel: current)
                    if change.delay > 0, elapsed >= delay,
                       soundFades[currentKey]?.delayedControlStarted == false {
                        soundFades[currentKey]?.delayedControlStarted = true
                    }
                    if sample.completed { break }
                    if elapsed >= .milliseconds(2000), elapsed < delay {
                        try await Task.sleep(for: delay - elapsed)
                    } else {
                        try await Task.sleep(for: .milliseconds(16))
                    }
                }
                if let session {
                    let kind: ScriptMachine.SoundControlKind = control == .volume ? .volume : .pan
                    await session.soundControlCompleted(change, playbackID: playbackID, control: kind, identity: identity)
                }
                if let current = completion.channel {
                    let currentKey = SoundFade(channel: current, control: control)
                    if soundFades[currentKey]?.change.token == change.token { soundFades.removeValue(forKey: currentKey) }
                }
            } catch {
                return
            }
        }
        soundFades[key] = .init(change: change, playbackStep: audioPlaybackSteps[channel], task: fadeTask,
                               issuedAt: issuedAt, delayedVolumeBaselineGain: volumeBaseline)
    }

    private func synchronizePlaybackIdentity(_ next: PlayerState) {
        guard displayedPlaybackIdentity != next.playbackIdentity else { return }
        if displayedPlaybackIdentity != nil {
            titlePointerOnRight = nil
            hoveredButton = nil
            let stoppedChannels = audio.count
            stopAudio()
            clearCutin()
            if launch?.checkExperimentalSaveAdoption == true {
                FileHandle.standardError.write(Data("player_save_previous_media_cleared channels=\(stoppedChannels)\n".utf8))
            }
        }
        displayedPlaybackIdentity = next.playbackIdentity
    }

    private func presentTimedFrame(_ next: PlayerState) {
        guard !Task.isCancelled else { return }
        if !next.isSystemLoadFrame {
            synchronizePlaybackIdentity(next)
            applySoundState(next)
        }
        show(next)
        if ThirdDesktop.check == "reveal", next.canCompleteText, !thirdRevealTapped,
           thirdTestStage >= 1, let session {
            thirdRevealTapped = true
            Task { await session.completeThirdDialogue(step: next.status.steps) }
        }
        // Only a freshly presented finite wait can be interrupted. The
        // same frame can stay visible as the requested system task starts.
        acceptsTimedWindowControl = !next.isSystemLoadFrame && (next.timedWaitRemaining ?? 0) > 0
        if launch?.checkTimedWaitSaveWrite == true, !timedWaitSaveProbeTriggered,
           next.status.phase == .waiting, let remaining = next.timedWaitRemaining, remaining > 0,
           let handle = next.windowSaveButton {
            timedWaitSaveProbeTriggered = true
            FileHandle.standardError.write(Data(
                "player_timed_wait_save_input=1 remaining=\(remaining) source=\(next.status.currentLocation?.sourceFile ?? "-") line=\(next.status.currentLocation?.lineNumber ?? 0)\n".utf8))
            send(next.windowTaskInput(.save, handle: handle))
        }
    }

    private func show(_ next: PlayerState) {
        state = next
        if ThirdDesktop.bundled && next.isSystemLoadFrame && next.buses.levels != busLevels {
            // The system task owns the active sliders. Keep the suspended
            // story's channel bindings, and refresh only its volume buses.
            busLevels = next.buses.levels
            applyMasterVolume()
        }
        if ThirdDesktop.check != nil && next.status.phase == .stopped {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { NSApp.terminate(nil) }
        }
        if let warning = next.saveWriteWarning {
            issue = "存档内容已更新，但目录持久性同步未确认；断电后是否保留新档尚不确定。\n\(warning)"
        } else if issue?.hasPrefix("存档内容已更新，但目录持久性同步未确认；") == true {
            issue = nil
        }
        if let reason = next.status.stopReason, reason.hasPrefix("mac_exception_backup_written:") {
            let cause = String(reason.dropFirst("mac_exception_backup_written:".count).drop(while: { $0 == " " }))
            issue = "脚本运行失败，Mac 安全扩展已写入 ExceptionBackup.svd。\n\(Self.playbackMessage(cause))"
        } else if let reason = next.status.stopReason, reason.hasPrefix("mac_exception_backup_failed:") {
            let detail = String(reason.dropFirst("mac_exception_backup_failed:".count).drop(while: { $0 == " " }))
            issue = "脚本运行失败，未能写入 Mac 异常恢复存档。\n\(Self.playbackMessage(detail))"
        }
        if next.isTerminal {
            idleVisuals?.cancel()
            idleVisuals = nil
            pendingMovieCompletion = nil
            clearVideo()
            clearCutin()
            next.movie?.remove()
            if launch != nil {
                FileHandle.standardError.write(Data("player_terminal_media_cleared=1\n".utf8))
            }
        } else {
            updateCutin(next)
        }
        if launch != nil, ThirdDesktop.shouldLog(step: next.status.steps, issue: next.isTerminal ||
            next.status.stopReason != nil || !next.unavailableLayers.isEmpty || !next.unavailableLayerFailures.isEmpty) {
            let canvas = CGRect(x: 0, y: 0, width: PlayerViewport.width, height: PlayerViewport.height)
            let positioned = next.messageLayers.filter { $0.canvasBounds != nil }.count
            let viewport = PlayerViewport(canvas.size)
            let messagesOnCanvas = next.messageLayers.filter { message in
                let background = next.layers.first { $0.id == message.id }
                guard let geometry = messageGeometry(message, background: background, viewport: viewport) else { return false }
                return geometry.frame.applying(geometry.transform).intersects(canvas)
            }.count
            if let check = ThirdDesktop.check {
                if !thirdCheckFinishing, next.status.phase == .waitingForEvent,
                   (check == "title" && next.canStartFromTitle ||
                    check == "story" && !next.canStartFromTitle && messagesOnCanvas > 0) {
                    thirdCheckFinishing = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        ThirdDesktop.inspectWindow(check)
                    }
                }
                if check == "journey" || check == "story" || check == "config" || check == "walk" {
                    for layer in next.messageLayers where layer.isVisible && !layer.runs.isEmpty {
                        guard let r = layer.runs.first else { continue }
                        let line = "third_text_surface=\(layer.id) z=\(layer.priority ?? 0) origin=\(layer.x),\(layer.y) size=\(r.width),\(r.height) tint=\(r.colorARGB) width=\(r.estimatedTracking) utf16=\(layer.text.utf16.count)\n"
                        FileHandle.standardError.write(Data(line.utf8))
                    }
                }
                let fields = ["third_frame=\(next.status.steps)", "phase=\(next.status.phase.rawValue)",
                              "title=\(next.canStartFromTitle)", "messages=\(messagesOnCanvas)",
                              "layers=\(next.layers.count)", "missing=\(next.unavailableLayers.count)",
                              "hidden=\(next.dialogueWindowHidden)", "scene=\(next.status.currentLocation?.lineNumber ?? 0)"]
                FileHandle.standardError.write(Data((fields.joined(separator: " ") + "\n").utf8))
            }
            let transparent = next.layers.filter { $0.opacity == 0 }.count
            let translucent = next.layers.filter { (1..<255).contains($0.opacity) }.count
            let animatedLayers = next.layers.filter {
                next.pendingOpacityImages.contains($0.id) && !$0.bounds.isEmpty && $0.bounds.intersects(canvas)
            }
            let animatedOnCanvas = animatedLayers.count
            if launch?.advanceToOpacity == true, !observedOpacity, !animatedLayers.isEmpty {
                observedOpacity = true
                let ids = animatedLayers.map { String($0.id) }.joined(separator: ",")
                FileHandle.standardError.write(Data("player_opacity_target_layers=\(ids) steps=\(next.status.steps)\n".utf8))
                if let issues = try? JSONEncoder().encode(next.unavailableLayers) {
                    FileHandle.standardError.write(Data("player_opacity_target_issues=".utf8) + issues + Data([10]))
                }
            }
            if next.layers.contains(where: { ($0.dialogueFrameTextures?.count ?? 0) > 1 }) {
                FileHandle.standardError.write(Data("player_dialogue_frame_composited=1 steps=\(next.status.steps)\n".utf8))
            }
            let onCanvas = next.layers.filter { $0.opacity > 0 && !$0.bounds.isEmpty && $0.bounds.intersects(canvas) }.count
            let maxMotionTicks = next.maxMotionTicks
            let displacedLayers = next.layers.filter { $0.motionOffset != .zero && $0.bounds.intersects(canvas) }.count
            if launch?.checkExperimentalSaveAdoption == true, next.status.steps == 0 {
                let bound = next.layers.flatMap { $0.dialogueFrameTextures ?? [] }.filter(\.usesBoundSource).count
                if bound > 0 {
                    FileHandle.standardError.write(Data("player_saved_frame_bound_textures=\(bound)\n".utf8))
                }
            }
            let milestone = "player_phase=\(next.status.phase.rawValue) steps=\(next.status.steps) motion_elapsed_max=\(maxMotionTicks) displaced_layers=\(displacedLayers) title=\(next.canStartFromTitle) movie=\(next.movie != nil) messages=\(next.messages.count) positioned_messages=\(positioned) message_bounds_on_canvas=\(messagesOnCanvas) layers=\(next.layers.count) missing_layers=\(next.unavailableLayerCount) unsupported_animation_layers=\(next.unimplementedAnimationCount) drawable_layers=\(onCanvas) transparent_layers=\(transparent) translucent_layers=\(translucent) opacity_pending=\(next.pendingOpacityImages.count) opacity_on_canvas=\(animatedOnCanvas) choices=\(next.choices.count) choice_labels=\(next.choiceText.count) audio_cache_hits=\(next.audioCacheHits) audio_conversions=\(next.audioConversions)\n"
            FileHandle.standardError.write(Data(milestone.utf8))
            if !next.layerDiagnostics.isEmpty, loggedLayerTraceSteps.insert(next.status.steps).inserted {
                for detail in next.layerDiagnostics {
                    FileHandle.standardError.write(Data("player_layer_trace steps=\(next.status.steps) \(detail)\n".utf8))
                }
            }
            for detail in next.layerDiagnostics {
                guard let field = detail.split(separator: " ").last, field.hasPrefix("messageSurfaceAlpha="),
                      let alpha = UInt8(field.dropFirst("messageSurfaceAlpha=".count)),
                      loggedCenterTextAlphas.insert(alpha).inserted else { continue }
                FileHandle.standardError.write(Data("player_center_text_sample steps=\(next.status.steps) \(detail)\n".utf8))
            }
            if let flash = next.layers.first(where: { $0.isWhiteFlash && $0.bounds.intersects(canvas) }) {
                FileHandle.standardError.write(Data("player_white_flash_layer=\(flash.id) steps=\(next.status.steps)\n".utf8))
                if ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_FLASH_PIXEL_STEP"] == String(next.status.steps) {
                    let capture = try? captureScenePNG(next, through: flash.priority, showPointerHover: false)
                    if let rgb = capture.flatMap(sceneCenterSRGB) {
                        FileHandle.standardError.write(Data("player_flash_canvas_rgb=\(rgb) steps=\(next.status.steps)\n".utf8))
                    } else {
                        FileHandle.standardError.write(Data("player_flash_canvas_rgb_unavailable steps=\(next.status.steps)\n".utf8))
                    }
                }
            }
            if let particles = next.layers.first(where: { $0.isAdditiveParticleOverlay }) {
                FileHandle.standardError.write(Data("player_glitter_overlay=\(particles.id) steps=\(next.status.steps)\n".utf8))
            }
            if let particles = next.layers.first(where: { $0.isScreenParticleOverlay }) {
                FileHandle.standardError.write(Data("player_screen_particle_overlay=\(particles.id) steps=\(next.status.steps)\n".utf8))
            }
            if let traceTicks = ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_IMOAVI_FRAME_TICKS"].flatMap(Int32.init),
               let noise = next.layers.first(where: { $0.noiseMovieTicks == traceTicks }), let frame = noise.noiseMovieFrameIndex {
                FileHandle.standardError.write(Data(
                    "player_imoavi_frame=\(frame) ticks=\(traceTicks) opacity=\(noise.opacity) additive=\(noise.isAdditiveFlash) steps=\(next.status.steps)\n".utf8))
                if let png = try? captureScenePNG(next, through: noise.priority, showPointerHover: false),
                   let rgb = sceneCenterSRGB(png) {
                    FileHandle.standardError.write(Data("player_imoavi_canvas_rgb=\(rgb) steps=\(next.status.steps)\n".utf8))
                }
            }
            if !next.choiceButtons.isEmpty {
                let visible = next.layers.filter { next.choiceButtons[$0.id] != nil }.count
                FileHandle.standardError.write(Data("player_choice_canvas_layers=\(visible)\n".utf8))
            }
            let newLayerIssues = next.unavailableLayers.filter { detail in
                // Retain the first observed clock in the log, but deduplicate
                // later samples of the same key types and failure.
                let key = detail.replacingOccurrences(of: " · (?:宿主时钟|动作时钟) -?[0-9]+(?= ·|$)", with: "",
                                                      options: .regularExpression)
                return loggedLayerIssues.insert(key).inserted
            }
            if !newLayerIssues.isEmpty, let paths = try? JSONEncoder().encode(newLayerIssues.sorted()) {
                FileHandle.standardError.write(Data("player_missing_layers=".utf8) + paths + Data([10]))
            }
            if let reason = next.status.stopReason {
                let line = next.status.currentLocation?.lineNumber ?? 0
                FileHandle.standardError.write(Data("player_stop=\(reason) line=\(line)\n".utf8))
            }
        }
        if !next.isTerminal, let movie = next.movie {
            clearVideo()
            let item = AVPlayerItem(url: movie.url)
            let player = AVPlayer(playerItem: item)
            // The original PCM mixer scales the movie operand in units of 1/256.
            player.volume = normalizedVolume(next.movieRequest?.volume ?? 256) * masterGain
            video = player
            let identity = ObjectIdentifier(item)
            videoStatus = item.observe(\.status, options: [.initial, .new]) { item, _ in
                guard item.status == .failed else { return }
                let reason = item.error?.localizedDescription ?? "影片无法载入"
                Task { @MainActor in
                    guard let current = video?.currentItem, ObjectIdentifier(current) == identity else { return }
                    failVideo(reason)
                }
            }
            player.play()
            if launch != nil, let source = next.movieRequest?.resource {
                FileHandle.standardError.write(Data("player_movie_started=\(source.sourceSHA256) steps=\(next.status.steps)\n".utf8))
            }
        }
    }

    private var savedReplayLaunch: PlayerLaunch? {
        guard let arguments = try? JSONDecoder().decode([String].self, from: lastLaunchPaths) else { return nil }
        return PlayerLaunch(arguments: arguments)
    }

    private func reopenLastReplay() {
        guard work == nil else { return }
        guard let saved = savedReplayLaunch else {
            issue = "上次的试玩配置已失效，请重新选择目录。"
            return
        }
        do {
            let assets = try SafeDirectory(saved.assets)
            openReplay(assets: assets, replayURL: saved.replay, gameURL: saved.game, ffmpeg: saved.ffmpeg, saveURL: saved.saveURL)
        } catch {
            issue = String(describing: error)
        }
    }

    private func chooseReplay(includeSaves: Bool = false) {
        guard work == nil else { return }
        let saved = savedReplayLaunch
        let assetsPanel = NSOpenPanel()
        assetsPanel.title = "选择已准备的本地资源副本目录"
        assetsPanel.directoryURL = currentReplay?.assets.root ?? saved?.assets
        assetsPanel.canChooseDirectories = true
        assetsPanel.canChooseFiles = false
        assetsPanel.allowsMultipleSelection = false
        guard assetsPanel.runModal() == .OK, let assetsURL = assetsPanel.url else { return }
        let assets: SafeDirectory
        do {
            assets = try SafeDirectory(assetsURL)
        } catch {
            issue = String(describing: error)
            return
        }
        let panel = NSOpenPanel()
        panel.title = "选择包含资源清单和回放摘要的目录"
        panel.directoryURL = currentReplay?.replay ?? saved?.replay
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let gamePanel = NSOpenPanel()
        gamePanel.title = "选择对应的原版游戏目录"
        gamePanel.directoryURL = currentReplay?.game ?? saved?.game
        gamePanel.canChooseDirectories = true
        gamePanel.canChooseFiles = false
        gamePanel.allowsMultipleSelection = false
        guard gamePanel.runModal() == .OK, let gameURL = gamePanel.url else { return }
        guard let ffmpeg = chooseDecoder(preferred: currentReplay?.ffmpeg ?? saved?.ffmpeg) else { return }
        var saveURL: URL?
        if includeSaves {
            let savePanel = NSOpenPanel()
            savePanel.title = "选择与游戏目录分开的存档读写目录"
            savePanel.directoryURL = currentReplay?.saveURL ?? saved?.saveURL
            savePanel.canChooseDirectories = true
            savePanel.canChooseFiles = false
            savePanel.allowsMultipleSelection = false
            guard savePanel.runModal() == .OK, let selected = savePanel.url else { return }
            saveURL = selected
        }
        openReplay(assets: assets, replayURL: url, gameURL: gameURL, ffmpeg: ffmpeg, saveURL: saveURL)
    }

    private func chooseDecoder(preferred: URL?) -> URL? {
        if let preferred, PlayerLaunch.isDecoder(preferred) { return preferred }
        let homebrew = PlayerLaunch.homebrewDecoder
        if PlayerLaunch.isDecoder(homebrew) { return homebrew }

        let panel = NSOpenPanel()
        panel.title = "选择本机 ffmpeg 可执行文件"
        panel.directoryURL = preferred?.deletingLastPathComponent()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard PlayerLaunch.isDecoder(url) else {
            issue = "请选择名为 ffmpeg 的本机可执行文件。"
            return nil
        }
        return url
    }

    private func openReplay(assets: SafeDirectory, replayURL: URL, gameURL: URL, ffmpeg: URL, saveURL: URL? = nil) {
        let decoder = ffmpeg.resolvingSymlinksInPath().standardizedFileURL
        let readOnlyRoots = [assets.root, replayURL, gameURL].map {
            $0.resolvingSymlinksInPath().standardizedFileURL
        }
        if let saveURL {
            let saveRoot = saveURL.resolvingSymlinksInPath().standardizedFileURL.pathComponents.map { $0.lowercased() }
            let overlapsReadOnlyInput = readOnlyRoots.contains { root in
                let input = root.pathComponents.map { $0.lowercased() }
                return saveRoot.starts(with: input) || input.starts(with: saveRoot)
            }
            guard !overlapsReadOnlyInput else {
                issue = "存档读写目录必须与游戏、资源副本和回放目录分开，原版输入目录保持只读。"
                if launch != nil {
                    FileHandle.standardError.write(Data("player_error=player_save_directory_overlaps_input\n".utf8))
                }
                return
            }
        }
        let inputRoots = readOnlyRoots + (saveURL.map { [$0.resolvingSymlinksInPath().standardizedFileURL] } ?? [])
        guard PlayerLaunch.isDecoder(ffmpeg), !inputRoots.contains(where: { root in
            decoder.pathComponents.starts(with: root.resolvingSymlinksInPath().standardizedFileURL.pathComponents)
        }) else {
            issue = "请选择位于游戏、回放、资源副本和存档目录之外的 ffmpeg 可执行文件。"
            if launch != nil {
                FileHandle.standardError.write(Data("player_error=player_decoder_invalid_or_inside_input\n".utf8))
            }
            return
        }
        idleVisuals?.cancel()
        idleVisuals = nil
        let configuration = ReplayConfiguration(assets: assets, replay: replayURL, game: gameURL, ffmpeg: ffmpeg, resolvedDecoder: decoder, saveURL: saveURL)
        failedReplay = nil
        issue = nil
        let id = UUID()
        workID = id
        work = Task {
            defer { finishWork(id) }
            let skipAudioForChoiceProbe = launch?.advanceToChoice == true
            let accelerated = (ThirdDesktop.bundled && ThirdDesktop.check != nil && !ThirdDesktop.timedJourney &&
                ThirdDesktop.check != "live" && ThirdDesktop.check != "reveal" && ThirdDesktop.check != "controls") ||
                skipAudioForChoiceProbe || launch?.checkLoadRecovery == true || launch?.checkDialogueLoad == true ||
                launch?.checkExperimentalSaveAdoption == true || launch?.checkQuickSave == true ||
                launch?.checkQuickLoadConfirmation != nil || launch?.checkStartupBackupResponse != nil ||
                launch?.checkTitleQuitResponse != nil || launch?.checkAutosaveRecoveryResponse != nil ||
                launch?.checkWindowClose != nil ||
                launch?.checkMacExceptionBackup == true ||
                launch?.checkApplicationQuit != nil ||
                (launch?.replayRoute == true && launch?.realtimeRoute != true)
            // These explicit fault probes exercise the legacy rollback boundary.
            let allowSaveAdoption = launch?.checkDialogueSaveAdoption == true || (launch?.checkLoadRecovery != true &&
                !(launch?.checkDialogueLoad == true && launch?.checkLoadConfirmationSlot != nil))
            var installed = false
            do {
                let opening = Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    return try PlayerSession(assets: assets, replayDirectory: replayURL, gameDirectory: gameURL, ffmpeg: decoder, saveURL: saveURL, accelerated: accelerated,
                                             skipAudioForChoiceProbe: skipAudioForChoiceProbe,
                                             allowSaveAdoption: allowSaveAdoption,
                                             allowLabelHistoryCandidate: allowSaveAdoption ||
                                                 launch?.researchLabelReadStatus == true,
                                             recoverAutosaveSlot: launch?.recoverAutosaveSlot,
                                             resourceProvider: launch?.resourceProvider)
                }
                let opened = try await withTaskCancellationHandler {
                    try await opening.value
                } onCancel: {
                    opening.cancel()
                }
                try Task.checkCancellation()
                if let count = launch?.checkChoiceCount, count > opened.replayChoices.count {
                    throw ResourceError.rejected("player_choice_probe_plan_too_short")
                }
                currentReplay = configuration
                installed = true
                pendingMovieCompletion = nil
                clearVideo()
                clearCutin()
                stopAudio()
                state?.movie?.remove()
                state = nil
                showingHistory = false
                history = []
                startedFromLaunch = false
                namedAutosaveRouteAdopted = false
                requestedLaunchAutosave = false
                reportedRouteReturn = false
                timedWaitSaveProbeTriggered = false
                dialogueSaveProbeCompleted = false
                startedDialogueLoadProbe = false
                startedDialogueLogProbe = false
                titlePointerOnRight = nil
                launchClicks = 0
                observedOpacity = false
                loggedLayerIssues.removeAll()
                choiceCursor = 0
                session = opened
                saveImportIssues = opened.saveImportIssues
                if launch != nil, !saveImportIssues.isEmpty {
                    FileHandle.standardError.write(Data("player_save_import_issues=\(saveImportIssues.count)\n".utf8))
                }
                try await drive(opened)
                try Task.checkCancellation()
                if launch == nil, issue == nil, state?.status.phase != .stopped {
                    var arguments = [
                        "--assets-dir", assets.root.path, "--replay-dir", replayURL.path,
                        "--game-dir", gameURL.path, "--ffmpeg", ffmpeg.path
                    ]
                    if let saveURL { arguments += ["--save-dir", saveURL.path] }
                    if let saved = try? JSONEncoder().encode(arguments) { lastLaunchPaths = saved }
                }
            } catch is CancellationError {
                if workID == id, pendingWindowControlDuringTimedWait == nil,
                   inputDuringIdleTimer == nil { stopSession() }
            } catch {
                guard workID == id else { return }
                let reason = String(describing: error)
                if installed {
                    failPlayback(reason)
                } else {
                    failedReplay = configuration
                    issue = Self.playbackMessage(reason)
                    if launch != nil {
                        FileHandle.standardError.write(Data("player_error=\(reason)\n".utf8))
                    }
                }
            }
        }
    }
}
