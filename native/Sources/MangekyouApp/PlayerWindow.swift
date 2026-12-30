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
        let cutin = traceCutin
        if cutin || FifthRoute.selected != nil {
            context.coordinator.readiness = view.observe(\.isReadyForDisplay, options: [.initial, .new]) { _, change in
                guard change.newValue == true else { return }
                if cutin { FileHandle.standardError.write(Data("player_cutin_first_frame_ready=1\n".utf8)) }
                if FifthRoute.selected != nil { FifthRoute.record("videoReady",["cutin":cutin]) }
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

    func projection(_ camera: V11CameraSaveState.RenderSample?, for priority: Int32?) -> CGAffineTransform {
        guard let camera, let priority, camera.lowerPriority <= priority, priority <= camera.upperPriority,
              camera.forward.count == 6, camera.forward.allSatisfy({ $0.isFinite }) else { return .identity }
        let m = camera.forward.map { CGFloat($0) }
        return CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3],
            tx: origin.x + scale * m[4] - m[0] * origin.x - m[2] * origin.y,
            ty: origin.y + scale * m[5] - m[1] * origin.x - m[3] * origin.y)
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
    let onSecondaryClick: (() -> Void)?
    let onDialogueTab: (() -> Void)?
    let stopFastForwardTarget: CGRect?
    let onStopFastForward: (() -> Void)?

    func makeNSView(context: Context) -> PointerView { PointerView(frame: .zero) }

    func updateNSView(_ view: PointerView, context: Context) {
        view.dragTarget = dragTarget
        view.onWheel = onWheel
        view.onDrag = onDrag
        view.onSecondaryClick = onSecondaryClick
        view.onDialogueTab = onDialogueTab
        view.stopFastForwardTarget = stopFastForwardTarget
        view.onStopFastForward = onStopFastForward
    }

    static func dismantleNSView(_ view: PointerView, coordinator: ()) { view.detach() }

    final class PointerView: NSView {
        override var isFlipped: Bool { true }
        var onWheel: ((Int32) -> Void)?
        var onDrag: ((Int32) -> Void)?
        var onSecondaryClick: (() -> Void)?
        var onDialogueTab: (() -> Void)?
        var stopFastForwardTarget: CGRect?
        var onStopFastForward: (() -> Void)?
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
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseUp, .keyDown]) { [weak self] event in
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
            guard let window, event.window === window else {
                if event.type == .leftMouseUp { dragging = false; lastDragY = nil }
                return false
            }
            // AppKit can route Tab to focus traversal after a saved scene
            // replaces the view. Bind only plain Tab in this game's window
            // while the story/log shortcut is active. Leave sheets alone.
            if event.type == .keyDown {
                guard let onDialogueTab, event.charactersIgnoringModifiers == "\t",
                      event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
                      window.attachedSheet == nil, !(window.firstResponder is NSTextView) else { return false }
                if !event.isARepeat { onDialogueTab() }
                return true
            }
            let position = convert(event.locationInWindow, from: nil)
            let viewport = PlayerViewport(bounds.size)
            if event.type == .rightMouseUp {
                guard let onSecondaryClick, visibleRect.contains(position),
                      viewport.canvasPoint(position) != nil else { return false }
                onSecondaryClick()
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
    var rotation: Double = 0
    var beforePetals = false
}

private struct PlayerLayer: Sendable, Identifiable {
    static let savedCaptureID = UInt64.max
    static let openingWhiteOverlapID = UInt64.max - 2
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
    var generatorOffset: CGPoint = .zero
    var sampledScale: SIMD2<Float>? = nil
    var isSampledPortrait = false
    var fifthDraws: [FifthDraw]? = nil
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
    var isSecondMotion = false
    var secondTitleButton = false
    var noiseMovieFrameIndex: Int? = nil
    var noiseMovieTicks: Int32? = nil
    var linearNoise: FifthLinearLight? = nil
    var portraitTransfer: UInt8? = nil
    var dialogueFrameTextures: [DialogueFrameTexture]? = nil
    var titleSceneTick: Int32? = nil
    var isLockedTitleLabel = false
    var isUpperDialogueMenu = false
    var isUpperScreenToggle = false
    var isFastForwardButton = false
    var messageSurfaceOrigin: CGPoint? = nil
    var isDialogueCursor = false
    var firstPetals: FirstTitlePetals?
    var firstCrossfade: (other: CGImage, transfer: UInt8)?
    var firstTimed = false
    var firstThumbnail: (rest: CGImage, hover: CGImage, frameOffset: CGPoint, artOffset: CGPoint)?
    var firstCaption: CGImage?
    var firstHitSize: CGSize?
    var titleHoverMark: CGImage?
    var firstSelection = false
    var firstTitleHit = false
    var firstTitleEntering = false
    var fifthSelection = false
    var secondSelection = false
    var groupedSelection: Bool { secondSelection || fifthSelection }
    var choiceTransition: ChoiceGroupMotion? = nil

    var bounds: CGRect {
        if let firstHitSize { return CGRect(origin: CGPoint(x: Int(x), y: Int(y)), size: firstHitSize) }
        if let draws = fifthDraws { return draws.reduce(CGRect.null) { $0.union($1.rect) } }
        if let textures = dialogueFrameTextures { return textures.first?.bounds ?? .zero }
        return bounds(for: image)
    }

    func containsInteractivePoint(_ point: CGPoint) -> Bool {
        guard opacity > 0, choiceTransition?.alpha != 0, !firstTitleEntering else { return false }
        if firstTitleHit {
            // The title button's type-6 key is 120 × 32, centered on placement.
            return CGRect(x: CGFloat(x) - 60, y: CGFloat(y) - 16, width: 120, height: 32).contains(point)
        }
        // SelectButton.b: the type-6 hit key is 570 × 50 inside 576 × 64.
        let box = bounds
        if firstSelection { return box.insetBy(dx: box.width * 6 / 576, dy: box.height * 10 / 64).contains(point) }
        if secondTitleButton {
            return CGRect(x: box.midX - 80, y: box.midY - 20, width: 160, height: 40).contains(point)
        }
        return fifthSelection
            ? box.insetBy(dx:box.width * 3 / 576,dy:box.height * 7 / 64).contains(point)
            : box.contains(point)
    }


    func bounds(for raster: CGImage, textureOffset: CGFloat = 0) -> CGRect {
        let sx = sampledScale.map { CGFloat($0.x) } ?? CGFloat(scaleXPercent)
        let sy = sampledScale.map { CGFloat($0.y) } ?? CGFloat(scaleYPercent)
        let width = CGFloat(raster.width) * abs(sx) / 100
        let height = CGFloat(raster.height) * abs(sy) / 100
        let box = CGRect(x: CGFloat(x) + generatorOffset.x + motionOffset.x + textureOffset - (width * CGFloat(alignmentXPercent) / 100).rounded(),
                         y: CGFloat(y) + generatorOffset.y + motionOffset.y + textureOffset - (height * CGFloat(alignmentYPercent) / 100).rounded(),
                         width: width, height: height)
        return choiceTransition?.transform(box) ?? box
    }
}

private struct PlayerCutinSource: Sendable {
    static let sha256 = "06e44e46d8ba357eb49f61bfca45c320aa0f281f3ec3656e1717f648edc13050"
    let resource: ScriptLocation
    let range: (offset: Int, length: Int, sha256: String)
}

private struct PlayerCutin: Sendable {
    let id: UInt64
    let priority: Int32
    let bounds: CGRect
    let opacity: UInt8
}

private struct PlayerState: Sendable {
    // Different presentations can share the interpreter's step, especially
    // during text reveal and menu animation. Identify the actual snapshot.
    let presentationStamp: UInt64 = FifthRoute.selected == nil && !FirstLocalLaunch.isChecking
        ? 0 : DispatchTime.now().uptimeNanoseconds
    let first: Bool
    let firstChinese: Bool
    let second: Bool
    let secondChinese: Bool
    var hasGameControls: Bool { first || second || fifth }
    let firstMenuKeys: ScriptMachine.FirstMenuKeys?
    let firstAlbumViewer: Bool
    let canHideFirstWindow: Bool
    let canOpenFirstConfig: Bool
    let sceneAudio: FirstSceneAudio?
    let fifth: Bool
    let fifthFont: String?
    let reducedResolution: Bool
    var camera: V11CameraSaveState.RenderSample?
    let textInput: ScriptMachine.TextInputRequest?
    let playbackIdentity: UUID
    let cutinSource: PlayerCutinSource?
    var cutin: PlayerCutin?
    let status: (phase: ScriptMachinePhase, steps: Int, stopReason: String?, currentLocation: ScriptLocation?, callDepth: Int, callDepthMinimum: Int)
    var isTerminal: Bool { status.phase == .stopped || status.phase == .finished }
    let buttonSounds: [UInt64: [Int32: PlayerButtonAudio]]
    let channelMix: [UInt64: Int32]
    let channelFilter: FifthAudioFilter
    let choiceButtons: [UInt64: Int32]
    let visibleChoiceButtons: [UInt64: Int32]
    var choices: [Int32] { choiceButtons.values.sorted() }
    let choiceText: [Int32: String]
    let choiceTextSizes: [UInt64: CGSize]
    let choiceTextStyles: [UInt64: ScriptMachine.ChoiceTextStyle]
    let waitingForChoice: Bool
    let secondCanAdvance: Bool
    let secondOnlyRead: Bool
    let secondAutoAvailable: Bool
    let windowViewButton: UInt64?
    let windowLoadButton: UInt64?
    let windowSaveButton: UInt64?
    let dialogueWindowHidden: Bool
    let dialogueAutoActive: Bool
    let dialogueFastForwardActive: Bool
    let isSystemLoadFrame: Bool
    let isSystemSaveTask: Bool
    let loadConfirmationButtons: [UInt64: Bool]
    let isWaitingForLoadConfirmation: Bool
    let isWaitingForStartupBackupConfirmation: Bool
    let isWaitingForTitleQuitConfirmation: Bool
    let isWaitingForTitleResetConfirmation: Bool
    let isWaitingForFirstDefaultsConfirmation: Bool
    let titleQuitCompleted: Bool
    let titleQuitCleanupIssue: String?
    let displayConfigurationHostRequest: DisplayConfigurationHostRequest?
    let isWaitingForSaveDeletionConfirmation: Bool
    let visibleSaveThumbnails: Int
    let loadMenuButtons: Set<UInt64>
    let saveMenuButtons: Set<UInt64>
    let dialogueLogButtons: Set<UInt64>
    let isDialogueLogFrame: Bool
    let dialogueLogScrollbar: ScriptMachine.DialogueLogScrollbar?
    let canOpenDialogueLog: Bool
    let systemTaskSlotAccessibilityLabels: [UInt64: String]
    let saveWriteWarning: String?
    var systemTaskMenuButtons: Set<UInt64> { loadMenuButtons.union(saveMenuButtons).union(dialogueLogButtons) }
    // Both first-title save layouts initialize NoText and MessageText with
    // these cell sizes. Clearing an empty slot removes the inline size tags.
    // The default 24 pt Chinese font then yields zero lines in the 32 px box.
    func firstSlotTextSize(_ layer: ScriptMachine.MessageTextLayer) -> (width: Int32, height: Int32)? {
        guard first, isSystemLoadFrame, !loadPageIndices.isEmpty, layer.priority == 110,
              let bounds = layer.canvasBounds, bounds.count == 4, bounds[3] - bounds[1] == 32 else { return nil }
        switch bounds[2] - bounds[0] {
        case 400: return (16, 14)
        case 600: return (18, 18)
        default: return nil
        }
    }

    var acceptsLoadEscape: Bool { isWaitingForLoadConfirmation || isDialogueLogFrame || !systemTaskMenuButtons.isEmpty }
    var firstMenuCancel: PlayerSession.Input? {
        guard first, status.phase == .waitingForEvent else { return nil }
        if isWaitingForLoadConfirmation { return .loadConfirmation(false) }
        if acceptsLoadEscape { return .loadMenuEscape }
        if firstAlbumViewer { return .albumViewerKey(0x1001b) }
        guard let page = status.currentLocation?.sourceSHA256 else { return nil }
        if isSystemLoadFrame {
            return page == ScriptMachine.firstConfigurationPage ? .firstMenuEscape : nil
        }
        return [ScriptMachine.firstAlbumPage, ScriptMachine.firstReplayPage,
                ScriptMachine.firstMusicPage].contains(page) ? .firstMenuEscape : nil
    }
    func interactiveTrack(_ bar: ScriptMachine.SoundmodeBarControl) -> CGRect {
        if fifth || second, bar.knob != nil, let track = layers.first(where: { $0.id == bar.handle }) {
            return track.bounds
        }
        return CGRect(x:Int(bar.origin.x),y:Int(bar.origin.y),width:Int(bar.trackSize.x),height:Int(bar.trackSize.y))
    }
    var fifthTitleMenu: Bool {
        fifth && !titleButtons.isEmpty && status.currentLocation?.sourceSHA256 == FifthTitleScene.script
    }
    var musicRoom: Bool {
        status.phase == .waitingForEvent && !soundmodeBarControls.isEmpty &&
            ((fifth && status.currentLocation?.sourceSHA256 == FifthTitleScene.music) ||
             (first && status.currentLocation?.sourceSHA256 == ScriptMachine.firstMusicPage) ||
             (second && status.currentLocation?.sourceSHA256 == SecondTitleProfile.musicSHA))
    }
    var albumViewer: Bool {
        (fifth && status.currentLocation?.sourceSHA256 ==
            "bd2f6bd7af440ce72de0a34f11f1b6495279ca138dd1a246aa58f52e2bb84ad8" &&
            status.currentLocation?.lineNumber == 199) ||
        (second && status.currentLocation?.sourceSHA256 == SecondTitleProfile.viewerSHA &&
            status.currentLocation?.lineNumber == 183)
    }
    var dialogOnCanvas: Bool {
        guard hasGameControls, isWaitingForLoadConfirmation, loadConfirmationButtons.count == 2 else { return false }
        return loadConfirmationButtons.keys.allSatisfy { id in
            layers.contains { $0.id == id && $0.opacity != 0 && $0.bounds.intersects(CGRect(x: 0, y: 0, width: 1280, height: 720)) }
        }
    }
    var choicesOnCanvas: Bool {
        guard hasGameControls, !choices.isEmpty else { return false }
        return choices.allSatisfy { choice in
            choiceText[choice]?.isEmpty == false && layers.contains {
                choiceButtons[$0.id] == choice && $0.opacity != 0 && $0.bounds.intersects(CGRect(x: 0, y: 0, width: 1280, height: 720))
            }
        }
    }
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
    var canRevealLine = false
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
    let canDispatchQuickSave: Bool
    let canDispatchQuickLoad: Bool
    let hasQuickSlot: Bool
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

private extension PlayerState {
    // Use the same handle, hit test and dispatch path as a mouse click. A
    // stale key selection cannot activate a hidden or locked control.
    func firstKeyAction(_ handle: UInt64) -> PlayerSession.Input? {
        guard firstMenuKeys?.order[handle] != nil,
              let layer = layers.last(where: { $0.id == handle }), !layer.isUpperDialogueMenu else { return nil }
        let pt = CGPoint(x: layer.bounds.midX, y: layer.bounds.midY)
        guard CGRect(x: 0, y: 0, width: 1280, height: 720).contains(pt), layer.containsInteractivePoint(pt)
        else { return nil }
        let x = Int32(pt.x.rounded()), y = Int32(pt.y.rounded())
        if isWaitingForLoadConfirmation { return loadConfirmationButtons[handle].map(PlayerSession.Input.loadConfirmation) }
        if let index = choiceButtons[handle] { return .choice(index) }
        if let index = titleButtons[handle] { return .canvasClick(x: x, y: y, titleButton: index) }
        if systemTaskMenuButtons.contains(handle) { return .loadMenuButton(handle, x: x, y: y) }
        if handle == windowSaveButton { return windowTaskInput(.save,handle:handle) }
        if handle == windowLoadButton { return windowTaskInput(.load,handle:handle) }
        guard let button = stopCallbackButtons[handle] else { return nil }
        return .scriptButtonClick(x: x, y: y, array: button.array, index: button.index)
    }

    func firstKeyTarget(_ key: Int32, from current: UInt64?) -> UInt64? {
        guard let keys = firstMenuKeys, let step = keys.movement[key] else { return nil }
        let targets = keys.order.filter { firstKeyAction($0.key) != nil }
            .sorted { ($0.value, $0.key) < ($1.value, $1.key) }
        guard let current, let i = targets.firstIndex(where: { $0.key == current }) else {
            return step > 0 ? targets.first?.key : targets.last?.key
        }
        // SelectTab100 moves between rows. Keep the column when possible,
        // including when the next row contains locked gallery thumbnails.
        if abs(step) == 100 {
            let row = targets[i].value / 100
            let rows = Set(targets.map { $0.value / 100 }).sorted()
            if rows.count > 1, let r = rows.firstIndex(of: row) {
                let target = rows[(r + rows.count + step.signum()) % rows.count]
                let col = targets[i].value % 100
                return targets.filter { $0.value / 100 == target }
                    .min { abs($0.value % 100 - col) < abs($1.value % 100 - col) }?.key
            }
        }
        return targets[(i + targets.count + step.signum()) % targets.count].key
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
    #if TITLE05_DESKTOP || TITLE01_DESKTOP || TITLE02_DESKTOP
    nonisolated var unownedExecutor: UnownedSerialExecutor {
        FifthPlayerExecutor.shared.asUnownedSerialExecutor()
    }
    #endif

    fileprivate static func startupWaitCanBeSkipped(_ location: ScriptLocation?) -> Bool {
        guard let location else { return false }
        if location.sourceSHA256 == SecondTitleProfile.titleSHA256 { return location.lineNumber == 24 }
        if location.sourceSHA256 == SecondLocalLaunch.cautionScript { return location.lineNumber == 29 }
        switch (location.sourceFile, location.lineNumber) {
        case ("data8.pack/script/caution/main.s", 29), ("data8.pack/script/title/main.s", 26),
             ("data7.pack/script/caution/main.s", 29), ("data7.pack/script/title/main.s", 27),
             ("data7.pack/script/title/main.s", 32):
            return true
        default:
            return false
        }
    }

    fileprivate static let makerLogoMovieDigest =
        "625776718ddb6f924876016ca263485f4681036df38703fc5e8120ec2dab17e7"

    private var lastVoiceReceipt: [UInt64: Int] = [:]
    private var routeTiming = FifthRouteTiming()
    private var routeClockAnchor: UInt64?
    private var routeWaitStep: Int?

    private func routeQuantum(_ maximum: Int32, source: String) async throws -> Int32 {
        guard maximum > 0 else { return 0 }
        let step = machine.playbackStatus.steps
        let quantum = min(16, maximum)
        let now = DispatchTime.now().uptimeNanoseconds
        let start = routeWaitStep == step ? routeClockAnchor ?? now : now
        let target = start + UInt64(quantum) * 1_000_000
        if now < target { try await Task.sleep(nanoseconds: target - now) }
        else { await Task.yield() }
        try routeTiming.record(kind: source, anchor: start, ticks: quantum)
        routeWaitStep = step
        routeClockAnchor = target
        return quantum
    }

    func noteRouteTitle(stage: String) throws {
        if let plan = FifthRoute.selected {
            routeTiming.report()
            try plan.title(machine, stage: stage)
        }
    }

    /// A click at a manual text stop can be withheld until the actual voice
    /// player sends its completion. The separate script voice wait always
    /// resumes through its own callback, without a simulated click.
    private func awaitSpokenLine(_ index: Int32, kind: String,
        present: @MainActor @Sendable (PlayerState) -> Void) async throws {
        guard let (channel, playback) = machine.activeStreamPlaybackSnapshots.first(where: {
            ScriptMachine.streamSaveChannelIndex($0.key) == index
        }) else { return }
        guard (0..<32).contains(index), let source = playback.source, let step = playback.step,
              let instance = hostedAudioIDs[channel],
              machine.researchActiveAudioSnapshots.contains(where: {
                  $0.index == index && $0.source == source && $0.playbackStartStep == step && $0.loopRequest == 0
              }) else { throw ResourceError.rejected("fifth_voice_instance_unavailable") }
        let start = DispatchTime.now().uptimeNanoseconds
        var ticks: Int32 = 0
        var presented = false
        while let active = machine.activeStreamPlaybackSnapshots[channel] {
            guard active.source == source, active.step == step, hostedAudioIDs[channel] == instance else {
                throw ResourceError.rejected("fifth_voice_identity_changed")
            }
            try Task.checkCancellation()
            let target = min(16, machine.ticksUntilTimer ?? 16)
            guard target > 0, ticks < 600_000 else { throw ResourceError.rejected("fifth_voice_time_limit") }
            if !accelerated && (!presented || hasActiveBoundMotion || machine.ticksUntilPlacementEndpoint != nil ||
                    machine.ticksUntilOpacityEndpoint != nil || machine.savedCaptureFade != nil) {
                await present(playbackSnapshot())
                presented = true
            }
            let now = DispatchTime.now().uptimeNanoseconds
            let due = start + UInt64(ticks + target) * 1_000_000
            if due > now { try await Task.sleep(nanoseconds: due - now) }
            else { await Task.yield() }
            if FifthRoute.selected?.stage == "strict" {
                try routeTiming.record(kind: kind, anchor: start + UInt64(ticks) * 1_000_000, ticks: target)
            }
            try machine.advancePlacementClock(ticks: target)
            ticks += target
        }
        guard lastVoiceReceipt[channel] == step else {
            throw ResourceError.rejected("fifth_voice_completion_not_observed")
        }
        FifthRoute.record("voiceEnd",["step":step,"channel":index,"source":source.sourceSHA256,
            "kind":kind,"wait":ticks, "wall":(DispatchTime.now().uptimeNanoseconds-start)/1_000_000])
    }

    private var textWaitStep: Int?
    private var revealStep: Int?

    func revealCurrentLine(step: Int) {
        if textWaitStep == step { revealStep = step }
    }

    private func showPendingDialogue(_ text: FifthTextPresentation,
        present: @MainActor @Sendable (PlayerState) -> Void) async throws {
        let step = machine.playbackStatus.steps
        textWaitStep = text.canComplete ? step : nil
        revealStep = nil
        defer { textWaitStep = nil; revealStep = nil }
        let clock = ContinuousClock()
        let start = clock.now
        var elapsed: Int32 = 0
        while elapsed < text.duration && revealStep != step {
            try Task.checkCancellation()
            var frame = await playbackSnapshot()
            frame.messageLayers = text.display(over: frame.messageLayers, elapsed: elapsed)
            frame.canRevealLine = text.canComplete
            await present(frame)
            let target = min(text.duration, elapsed + 16)
            try await clock.sleep(until: start.advanced(by: .milliseconds(Int64(target))))
            let measured = start.duration(to: clock.now) / .milliseconds(1)
            let now: Int32
            if FifthRoute.selected?.stage == "strict" {
                let anchor = start.advanced(by: .milliseconds(Int64(elapsed)))
                try routeTiming.record(kind: "text", gap: anchor.duration(to: clock.now) / .milliseconds(1),
                                       ticks: target - elapsed)
                now = target
            } else { now = Int32(min(Double(text.duration), max(measured.rounded(), Double(target)))) }
            try machine.advancePlacementClock(ticks: now - elapsed)
            elapsed = now
        }
        #if TITLE05_CHECKS
        FileHandle.standardError.write(Data("audit_text=1 step=\(step) interval=\(text.interval) elapsed=\(elapsed) duration=\(text.duration) tapped=\(revealStep == step)\n".utf8))
        #endif
    }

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
        case chooseFont(String?)
        case submitText(String, Bool)
        case albumViewerKey(Int32)
        case musicRefresh(x: Int32, y: Int32)
        case albumPointer(x: Int32, y: Int32)
        case click
        case timerTick
        case dialogueClock(Int32)
        case secondAuto
        case canvasClick(x: Int32, y: Int32, titleButton: Int32?)
        case scriptButtonClick(x: Int32, y: Int32, array: String, index: Int32)
        case scriptBarValueChange(handle: UInt64, value: Int32)
        case loadMenuButton(UInt64, x: Int32, y: Int32)
        case loadConfirmation(Bool)
        case loadMenuEscape
        case firstMenuEscape
        case navigateDialogueLog(ScriptMachine.DialogueLogNavigation)
        case scrollDialogueLog(Int32)
        case dragDialogueLogScrollbar(Int32)
        case choice(Int32)
        case windowViewButton(UInt64)
        case toggleFirstWindow
        case restoreDialogueWindow
        case openDialogueLog(playback: UUID, steps: Int)
        case windowTask(WindowTask, handle: UInt64, playback: UUID, steps: Int, phase: ScriptMachinePhase)
        case quickSave
        case quickLoad
        case recoverAutosave(String)
    }
    private var machine: ScriptMachine
    private var titleCheckpoint: ScriptMachine?
    private var firstStartup: ScriptMachine?
    private var pendingFirstInputCheck = false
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
    private weak var fifthSampler: FifthSaveAudio?
    private var activeExtents = FifthSaveAudio.Extents()
    private var streamPositionsForSave: [Int32: Int32] = [:]
    private var streamPansForSave: [Int32: ScriptMachine.SavedStreamPanSample] = [:]
    private var streamVolumesForSave: [Int32: ScriptMachine.SavedDelayedVolumeSample] = [:]
    private var streamRepeatsForSave: [Int32: ScriptMachine.SavedFiniteRepeatSample] = [:]
    private let saveDirectory: SafeDirectory?
    private let configurationDirectory: SafeDirectory?
    private var configurationDigest: String?
    let configurationRestoreIssue: String?
    private var saveWriteWarning: String?
    private var restoredDisplay: CGImage?
    private var systemCaptures: [ScriptLocation: CGImage] = [:]
    private var systemCaptureThumbnail: Data?
    private let assets: SafeDirectory
    private let firstTitle: Bool
    private let firstTranslation: FirstChinesePatch?
    private var seenChineseRasters = Set<String>()
    private let fifthTitle: FifthTitle?
    private let secondTitle: Bool
    private let secondClips: [String:SecondClip]
    private var autoAnchor: ScriptLocation?
    private let chinese: SecondLocalization?
    private var preferencesSHA: String?
    private let recipe: ScriptImageRecipe
    private let cutinSource: PlayerCutinSource?
    private let ffmpeg: URL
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
        let imageFilter: String?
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
        let movie: PlayerMovie?
        let asset: AVURLAsset?
        let frames: Int64
        var original: FifthSceneStream? = nil
        func close() {
            original?.stop()
            movie?.remove()
        }
        var lastIndex: Int64? = nil
        var lastImage: CGImage? = nil

        mutating func frame(at index: Int64) async throws -> CGImage {
            guard (0..<frames).contains(index) else {
                throw ResourceError.rejected("scene_video_frame_index_out_of_bounds")
            }
            if lastIndex == index, let lastImage { return lastImage }
            if let original {
                let decoded = try original.frame(at:index)
                lastImage = decoded
                lastIndex = index
                return decoded
            }
            guard let asset else { throw ResourceError.rejected("scene_decoder_missing") }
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
    private var sceneVideoOrder: [ScriptLocation] = []
    private var firstSceneAudio: FirstSceneAudio?
    private var firstTrackCaptions: [UInt64: (text: String, image: CGImage)] = [:]
    private var activeSceneVideos: [UInt64: ScriptLocation] = [:]
    private var sceneVideoCycles: [UInt64: Int64] = [:]
    private var sceneVideoFailures: [ScriptLocation: String] = [:]

    deinit {
        if let pending = preparingButterflies {
            pending.cancel()
            Task.detached { (try? await pending.value)?.close() }
        }
        fifthVideo?.close()
        for video in sceneVideos.values { video.close() }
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

        let profile: String?
        let first_chinese_sha256: String?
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
         recoverAutosaveSlot: String? = nil, resourceProvider: URL? = nil, simplifiedChinese: Bool = false) throws {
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
        let catalogData = try readReplay("combined-catalog.json", limit: 32 * 1024 * 1024)
        let summaryData = try readReplay("summary.json", limit: 32 * 1024 * 1024)
        let selection = try decodeReplay(ReplaySelection.self, data: summaryData, name: "summary.json")
        guard selection.story_choices.count <= 64,
              selection.story_choices.allSatisfy({ (0..<6).contains($0) }) else {
            throw ResourceError.rejected("player_replay_choice_limit")
        }
        replayChoices = FifthRoute.selected?.choices ?? selection.story_choices
        guard catalogData.sha256Hex == selection.corpus_report_sha256 else {
            throw ResourceError.rejected("player_catalog_identity_mismatch")
        }
        try Task.checkCancellation()
        let file = try decodeReplay(ScriptCatalogFile.self, data: catalogData, name: "combined-catalog.json")
        let receipts: [Data: ScriptModuleReference]
        if let images = selection.image_resources, let audio = selection.audio_resources,
           let waves = selection.wave_resources {
            var all = images + audio + waves
            if selection.profile == SecondLocalLaunch.profile {
                struct AlbumAssets: Decodable { let additions: [ScriptModuleReference] }
                let dir = try SafeDirectory(replay.root.deletingLastPathComponent().appendingPathComponent("gallery-02"))
                let extra = try dir.read("gallery.json",limit:512*1024)
                guard extra.sha256Hex == "037d822b1804f32487c61ce438a50da51599ecfd199d96d0aaca6de456fb8347"
                    else { throw ResourceError.rejected("second_gallery_profile") }
                all += try decoder.decode(AlbumAssets.self,from:extra).additions
            }
            receipts = try Self.resourceReceipts(all)
        } else {
            guard let attempt = selection.attempts.last?.attempt, (0...128).contains(attempt) else {
                throw ResourceError.rejected("player_replay_attempt_missing")
            }
            try Task.checkCancellation()
            let log = try readReplay(String(format: "attempt-%02d-stderr.log", attempt), limit: 32 * 1024 * 1024)
            receipts = try Self.resourceReceipts(Self.legacyReceiptEntries(log, decoder: decoder))
        }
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
        let firstChinese = selection.profile == FirstChinesePatch.profile
        let firstTitle = selection.profile == "title01-jp-v1" || firstChinese
        self.firstTitle = firstTitle
        if firstTitle {
            guard configurationData.sha256Hex == "7b4c68ccc67cbb52f93f45c0bffa7b6f10d3642a9e5977ce785c14b97c3919ad",
                  file.items.contains(where: {
                      $0.sourceFile == "data0.pack/startup.s" &&
                      $0.sourceSHA256 == "754a343bd5dd17442d38ad8d5ad358af026eceb87d0d8205e825834edfa55c7c"
                  }), resourceProvider == nil else {
                throw ResourceError.rejected("first_title_profile_mismatch")
            }
        }
        let configuration = try ScriptTable(data: configurationData, relativePath: configurationPath)
        try Task.checkCancellation()
        var catalog = try ScriptModuleCatalog(entries: file.items, indexedResourceNames: file.indexedResourceNames)
        if firstChinese {
            guard selection.first_chinese_sha256 == FirstChinesePatch.mapDigest else {
                throw ResourceError.rejected("first_chinese_profile_required")
            }
            let patch = try FirstChinesePatch(
                index: readReplay("first-zh.json", limit: 2 * 1024 * 1024),
                archive: game.read("GameData/data8.pack", limit: 16 * 1024 * 1024),
                catalogSHA256: catalogData.sha256Hex)
            catalog.firstChinese = patch
            firstTranslation = patch
        } else {
            firstTranslation = nil
        }
        if firstTitle && FirstLocalLaunch.isChecking {
            writeDisplayConfigurationTrace("player_first_language=\(firstChinese ? "zh" : "jp") bank=\(saveURL?.lastPathComponent ?? "-")")
        }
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
        let recipeData = try readReplay("image-recipe.json", limit: 4 * 1024 * 1024)
        let second = selection.profile == SecondLocalLaunch.profile
        guard !SecondLocalLaunch.isBundled || second else { throw ResourceError.rejected("second_player_profile") }
        if second {
            guard resourceProvider == nil, !FirstLocalLaunch.isBundled, !FifthLocalLaunch.isBundled else {
                throw ResourceError.rejected("second_player_external_provider")
            }
            try SecondLocalLaunch.verify(catalog: catalogData, summary: summaryData, recipe: recipeData,
                                         game: game, configuration: configurationData, decoder: ffmpeg)
        }
        let secondLanguage = second ? try SecondLocalLaunch.language(at: saveURL) : .japanese
        let language = second && secondLanguage == .chinese ? try SecondLocalization(game:game,
            profile:SafeDirectory(replay.root.deletingLastPathComponent().appendingPathComponent("localization-103"))) : nil
        self.chinese = language
        secondTitle = second
        secondClips = second ? try SecondClip.load(from: replay.root.deletingLastPathComponent()) : [:]
        let fifth: FifthTitle?
        if selection.profile == FifthTitle.profileID {
            guard resourceProvider == nil else { throw ResourceError.rejected("fifth_external_provider") }
            fifth = try FifthTitle(replay: replay, game: game, catalog: catalogData, summary: summaryData,
                                   recipe: recipeData, decoder: ffmpeg, index: &catalog, assets: assets,
                                   simplifiedChinese: simplifiedChinese)
        } else {
            guard !simplifiedChinese else { throw ResourceError.rejected("fifth_chinese_story_profile") }
            fifth = nil
        }
        self.fifthTitle = fifth
        if let gate = FifthRoute.selected {
            guard fifth != nil, !skipAudioForChoiceProbe, accelerated == (gate.scout || gate.stage == "compare") else {
                throw ResourceError.rejected("fifth_route_invalid_mode")
            }
            FifthRoute.record("launch", ["route":gate.name, "mode":gate.stage, "accelerated":accelerated,
                "catalog":catalogData.sha256Hex, "recipe":recipeData.sha256Hex, "profile":summaryData.sha256Hex])
        }
        let imageRecipe = try decodeReplay(ScriptImageRecipe.self, data: recipeData, name: "image-recipe.json")
        recipe = imageRecipe
        cutinSource = file.items.first { $0.sourceSHA256 == PlayerCutinSource.sha256 }.flatMap { reference in
            let resource = reference.wholeFileLocation(byteLength: 22_228_430)
            return (try? imageRecipe.member(resource, "万華鏡.ogv")).map {
                PlayerCutinSource(resource: resource, range: $0)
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
        let fallback: (@Sendable (ScriptModuleReference) throws -> Data)?
        if let fifth {
            fallback = { entry in try fifth.additional(entry.sourceFile, sha256: entry.sourceSHA256) }
        } else {
            fallback = nil
        }
        var repository = try ScriptRepository(directory: assets, catalog: catalog,
                                              materializePinnedResource: { reference in
            try provider?.materialize(reference, in: assets)
        }, loadPinnedResourceData: fallback) { logical in
            guard let entry = receipts[try ScriptModuleCatalog.key(logical)] else {
                throw ResourceError.rejected("player_resource_copy_not_in_replay: \(logical)")
            }
            if let provider, (try? assets.withFile(entry.sourceFile) { _, _ in true }) != true,
               try provider.load(logical) != entry {
                throw ResourceError.rejected("player_resource_provider_receipt_mismatch")
            }
            return entry
        }
        repository.secondLocalization = language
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
            imageExtendedValues: recipe.extendedValues, imageMotionNames: recipe.motionNames, imageMemoLines: recipe.memoLines,
            imageLayerFlags: recipe.motionLayerFlags,
            imageLayerClockAdvance: { resource, member, times, auxiliary, delta in
                guard let advanced = imageRecipe.advanceSavedLayerClockCandidate(resource, selectedMember: member,
                    layerTimes: times, auxiliary: auxiliary, delta: delta) else { return nil }
                return advanced
            },
            saveTextureJPEGEncoder: ResourceImage.jpegRepresentation,
            retainFullTrace: false)
        if fifth == nil && (!firstTitle || saveURL != nil) {
            do {
                let directory: SafeDirectory
                if second {
                    guard let saveDirectory else { throw ResourceError.rejected("second_settings_missing_bank") }
                    directory = try saveDirectory.ensureSubdirectory("SecondTitleConfiguration")
                } else if firstTitle, let saveDirectory {
                    directory = try saveDirectory.ensureSubdirectory("FirstTitleConfiguration")
                } else {
                    directory = try Self.openConfigurationDirectory(saveDirectory: saveDirectory,
                        readOnlyRoots: [assets.root, replayDirectory, gameDirectory])
                }
                configurationDigest = try machine.restoreDesktopConfiguration(from: directory)
                configurationDirectory = directory
                configurationRestoreIssue = nil
            } catch {
                configurationDirectory = nil
                configurationRestoreIssue = String(describing: error)
            }
        } else {
            configurationDirectory = nil
            configurationRestoreIssue = nil
        }
        if firstTitle || second || fifth != nil {
            try machine.configureHeadlessDirectSound(channelCount: 15, lockMilliseconds: 50)
        } else if let directSoundSettings {
            try machine.configureDirectSoundHost(channelCount: directSoundSettings.channelCount,
                                                 lockMilliseconds: directSoundSettings.lockMilliseconds)
            FileHandle.standardError.write(Data("player_direct_sound_configured=1 channels=\(directSoundSettings.channelCount) lock_ms=\(directSoundSettings.lockMilliseconds)\n".utf8))
        } else {
            FileHandle.standardError.write(Data("player_direct_sound_configured=0 reason=selected_game_settings_unavailable\n".utf8))
        }
        if let route = FifthRoute.selected {
            machine.captureSourceVisits = true
            // R348 checks the K epilogue inside its chapter. The other
            // three ending markers live in the common scenario dispatcher.
            machine.coverageSourceFile = route.name == "K"
                ? "data8.pack/scenario/本編/k22_01.s" : "data6.pack/scenario/root.s"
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
        if firstTitle || second {
            machine.listNameLocale = Locale(identifier: "ja_JP")
            machine.allowLabelHistoryCandidate = true
            machine.allowLabelProgressCandidate = true
            machine.allowImageFileLogCandidate = true
            machine.allowAudioFileLogCandidate = true
            if firstTitle { machine.initializeFreshFileLogLockIfUnset() }
            if second {
                machine.allowLiveSoundFilterHandoff = true
                machine.allowResearchSkipFrameCandidate = true
                machine.allowLiveSoundFilterChainHandoff = true
            }
            machine.enableDeterministicSaveTextureCache()
            try machine.supplyInitialPointerSample((640, 360))
        }
        try fifth?.configure(&machine, assets: assets)
        if let directory = saveDirectory {
            let executable = firstTitle ? "美少女万華鏡－１－.exe" :
                second ? SecondLocalLaunch.executable : (fifth == nil ? "美少女万華鏡４.exe" : FifthTitle.executable)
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
            let systemDataEntries = inspected.filter { $0.status == .verified && $0.envelope?.kind == "system" }
            let systemDataNames = Set(systemDataEntries.map(\.name))
            if systemDataEntries.count > 1 {
                issues.append("多个系统数据文件，无法确定应导入哪一个")
            } else if let systemDataEntry = systemDataEntries.first, let importedSystem {
                do {
                    let bytes = try importedSystem.get()
                    let template = try SaveSystemData.headerTemplate(from: game, executable: executable)
                    let source = try SaveSystemData(data: bytes, headerTemplate: template)
                    _ = try machine.stageSystemDataScalars(source, reloadName: fifth == nil && !firstTitle ? nil : systemDataEntry.name)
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
                                             verifyUntransformedHeaders: false, writeHeaderVersion: fifth == nil ? 10 : 11)
            machine.allowPrimarySave = headerTemplate != nil && !skipAudioForChoiceProbe
            #if TITLE05_DESKTOP
            if fifth != nil {
                preferencesSHA = try machine.restoreFifthPreferences(from: directory)
            }
            #endif
        } else {
            saveImportIssues = []
        }
        if firstTitle { firstStartup = machine }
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

    func run(input: Input? = nil, streamPositions: [Int32: Int32] = [:],
             streamPans: [Int32: ScriptMachine.SavedStreamPanSample] = [:],
             streamVolumes: [Int32: ScriptMachine.SavedDelayedVolumeSample] = [:],
             streamRepeats: [Int32: ScriptMachine.SavedFiniteRepeatSample] = [:],
             fifthSampler: FifthSaveAudio,
             pauseStoryVoice: @MainActor @Sendable (UInt64) -> Void,
             presentTimedFrame: @MainActor @Sendable (PlayerState) -> Void,
             captureScene: @MainActor @Sendable (PlayerState, Int32) throws -> Data,
             updateFilter: @MainActor @Sendable (ScriptMachine.SoundFilterRequest, UUID, Data) throws -> Void,
             exchangeStreams: @MainActor @Sendable (ScriptMachine.SoundSwapRequest, [UInt64: UUID], StreamChannelTransition?) throws -> Void) async throws -> PlayerState {
        streamPositionsForSave = streamPositions
        streamPansForSave = streamPans
        streamVolumesForSave = streamVolumes
        streamRepeatsForSave = streamRepeats
        self.fifthSampler = fifthSampler
        machine.beginCallDepthProbe()
        switch input {
        case .loadConfirmation(let accept) where machine.isWaitingForStartupBackupConfirmation:
            guard try machine.dispatchLoadConfirmation(accept: accept) else {
                throw ResourceError.rejected("startup_backup_confirmation_unavailable")
            }
            startupBackupAnswer = accept
            FileHandle.standardError.write(Data("player_startup_backup_answer=\(accept ? "yes" : "no")\n".utf8))
        case .firstMenuEscape where systemLoadTask == nil:
            try machine.dispatchFirstMenuEscape()
        case .loadMenuButton, .loadMenuEscape, .firstMenuEscape, .loadConfirmation, .navigateDialogueLog, .scrollDialogueLog, .dragDialogueLogScrollbar:
            guard var task = systemLoadTask else {
                throw ResourceError.rejected("system_load_task_required")
            }
            if case .firstMenuEscape = input {
                try task.dispatchFirstMenuEscape()
            } else if case .loadMenuButton(let handle, let x, let y) = input {
                try task.dispatchSystemTaskMenuButton(handle, x: x, y: y)
            } else if case .navigateDialogueLog(let navigation) = input {
                try task.dispatchDialogueLogNavigation(navigation)
            } else if case .scrollDialogueLog(let delta) = input {
                try task.dispatchDialogueLogWheel(delta)
            } else if case .dragDialogueLogScrollbar(let y) = input {
                try task.dispatchDialogueLogScrollbar(y: y)
            } else if case .loadConfirmation(let accept) = input {
                guard try task.dispatchLoadConfirmation(accept: accept) else {
                    throw ResourceError.rejected("load_confirmation_not_waiting")
                }
            } else {
                try task.dispatchLoadMenuEscape()
            }
            let initial = try advanceSystemLoadTask(task)
            let status = try await runSystemLoadWaits(initial, presentTimedFrame: presentTimedFrame,
                                                      captureScene: captureScene, pauseStoryVoice: pauseStoryVoice)
            if machine.retainExperimentalSaveCandidate,
               case .loadConfirmation(true) = input,
               let task = systemLoadTask, task.stopReason == "save_restore_candidate_ready" {
                let assets = assets, decoder = ffmpeg
                var restored = machine
                let audio = try restored.adoptExperimentalSaveCandidate(from: task) {
                    try PlayerMovie.savedDirectBufferBytes($0, assets: assets, ffmpeg: decoder)
                }
                try await adoptPlayback(restored, audio: audio, capturedDisplay: task.savedCapturedDisplay)
                pendingFirstInputCheck = firstTitle && FirstLocalLaunch.isChecking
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
            if firstTitle || secondTitle {
                guard let button = machine.titleStartButton, let index = machine.titleButtons[button],
                      let layer = machine.staticImageLayers.first(where: { $0.id == button }) else {
                    throw ResourceError.rejected(firstTitle ? "first_title_start_unavailable" : "second_player_start_missing")
                }
                try machine.dispatchStopCallback(pointer: (layer.x, layer.y), buttonIndex: index,
                                                 buttonArray: machine.titleButtonArrayName, click: true)
            } else {
                try machine.dispatchStopCallback(pointer: fifthTitle == nil ? (1100, 360) : (640, 604), buttonIndex: 0)
            }
        case .chooseFont(let name):
            if firstTitle || secondTitle {
                guard var task = systemLoadTask else { throw ResourceError.rejected("font_menu_not_active") }
                if firstTitle { try task.chooseFirstDialogueFont(name) }
                else { try task.chooseSecondDialogueFont(name) }
                systemLoadTask = task
                guard let frame = systemLoadFrame() else { throw ResourceError.rejected("font_preview") }
                return frame
            }
            #if TITLE05_DESKTOP
            guard fifthTitle != nil, var task = systemLoadTask else {
                throw ResourceError.rejected("fifth_font_menu_not_active")
            }
            try task.chooseFifthDialogueFont(name)
            systemLoadTask = task
            guard let frame = systemLoadFrame() else { throw ResourceError.rejected("fifth_font_preview") }
            return frame
            #else
            throw ResourceError.rejected("fifth_native_font_dialog_unavailable")
            #endif
        case .albumPointer(let x, let y):
            guard firstTitle, systemLoadTask == nil, machine.isFirstAlbumViewer else { return snapshot() }
            try machine.dispatchStopCallback(pointer: (x, y))
        case .musicRefresh(let x, let y):
            let script = machine.playbackStatus.currentLocation?.sourceSHA256
            guard machine.phase == .waitingForEvent,
                  script == FifthTitleScene.music || (secondTitle && script == SecondTitleProfile.musicSHA) || (firstTitle && script == ScriptMachine.firstMusicPage),
                  systemLoadTask == nil else { return snapshot() }
            try machine.dispatchStopCallback(pointer: (x, y))
        case .albumViewerKey(let key):
            if firstTitle, machine.isFirstAlbumViewer, key == 0x400f0 || key == 0x400f1 {
                let button: Int32 = key == 0x400f0 ? 0 : 3
                guard let handle = machine.stopCallbackUserInputButtons.first(where: {
                    $0.value.array == "viewbutton" && $0.value.index == button
                })?.key, let layer = machine.staticImageLayers.first(where: { $0.id == handle }),
                machine.isVisibleInActiveOutputMask(handle) else { throw ResourceError.rejected("album_navigation_unavailable") }
                try machine.dispatchStopCallback(pointer:(layer.x,layer.y),buttonIndex:button,buttonArray:"ViewButton")
            } else { try machine.dispatchAlbumViewerKey(key) }
        case .submitText(let text, let confirmed):
            try machine.supplyTextInput(text, confirmed: confirmed)
        case .titlePointer(let x, let y):
            try machine.dispatchStopCallback(pointer: (x, y))
        case .scriptBarValueChange(let handle, let value):
            if var task = systemLoadTask {
                let callback = task.soundmodeBarControls.first(where: { $0.handle == handle })?.callbackName
                try task.dispatchSoundmodeBarValueChange(handle: handle, value: value)
                let initial = try advanceSystemLoadTask(task)
                let status = try await runSystemLoadWaits(initial,
                    presentTimedFrame: presentTimedFrame, captureScene: captureScene, pauseStoryVoice: pauseStoryVoice)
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
            if secondTitle, machine.isDialogueAutoActive {
                machine.cancelDialogueAuto()
                autoAnchor = nil
                break
            }
            if FifthRoute.selected?.stage == "strict", machine.isResearchMessageAutoWait,
               machine.researchMessageWaitPlayMode == 0, machine.researchCurrentStoryDialoguePosition != nil,
               let index = try? machine.value(named: "#VoicePlaySoundChannel").integer {
                try await awaitSpokenLine(index, kind: "click", present: presentTimedFrame)
            }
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
                    presentTimedFrame: presentTimedFrame, captureScene: captureScene, pauseStoryVoice: pauseStoryVoice)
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
                if secondTitle, titleButton == nil, machine.isDialogueAutoActive {
                    machine.cancelDialogueAuto()
                    autoAnchor = nil
                    break
                }
                if titleButton == nil { acknowledgeVisibleDialogue() }
                try machine.dispatchStopCallback(pointer: (x, y),
                                                 buttonIndex: titleButton, buttonArray: machine.titleButtonArrayName, click: true)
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
                    presentTimedFrame: presentTimedFrame, captureScene: captureScene, pauseStoryVoice: pauseStoryVoice)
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
        case .toggleFirstWindow:
            guard firstTitle, systemLoadTask == nil else { return snapshot() }
            if machine.isDialogueWindowHidden { machine.restoreDialogueWindow() }
            else if machine.firstCanHideWindow { try machine.hideFirstDialogueWindow() }
            return snapshot()
        case .restoreDialogueWindow:
            machine.restoreDialogueWindow()
            machine.cancelDialogueAuto()
        case .secondAuto:
            guard secondTitle, let handle = machine.researchWindowAutoButton else {
                throw ResourceError.rejected("second_auto_control_not_ready")
            }
            autoAnchor = nil
            try machine.dispatchResearchWindowAutoButton(handle)
        case .dialogueClock(let ticks):
            if secondTitle && machine.isDialogueAutoActive && machine.isResearchMessageAutoWait {
                let position = machine.researchCurrentStoryDialoguePosition
                let fresh = autoAnchor == nil || autoAnchor != position
                if fresh { acknowledgeVisibleDialogue() }
                autoAnchor = position
                try machine.advanceSecondAuto(ticks:ticks,newLine:fresh)
            } else if isAutomaticDialogueWait {
                let elapsed = try machine.sampleLiveDialogueSkipClock(ticks: ticks)
                try machine.dispatchStopCallback(elapsedTicks: elapsed)
            }
        case .openDialogueLog(let playback, let steps):
            if playback == playbackIdentity, steps == machine.playbackStatus.steps,
               machine.canDispatchDialogueLogShortcut(keyCode: Self.dialogueLogKey) {
                try machine.dispatchDialogueLogShortcut(keyCode: Self.dialogueLogKey)
            }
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
        }
        var sampledPreviousWait = false
        let traceStartup = ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_STARTUP_TIMING"] == "1"
        var tracedWait: ScriptLocation?
        while true {
            if machine.phase == .waitingForFrame {
                if !accelerated { await presentTimedFrame(playbackSnapshot()) }
                if FifthRoute.selected?.stage == "strict" {
                    _ = try await routeQuantum(16, source: "draw")
                } else { try await Task.sleep(for: .milliseconds(16)) }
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
            if let request = machine.soundFilterRequest, fifthTitle != nil {
                guard let id = hostedAudioIDs[request.channel],
                      ScriptMachine.streamSaveChannelIndex(request.channel) != nil,
                      !machine.researchHasPendingSoundChanges(channel: request.channel) else {
                    throw ResourceError.rejected("player_filter_handoff_missing_channel")
                }
                let bytes = try convertedAudio(request.source, filter: FifthAudioFilter(volume: request.updated))
                try Task.checkCancellation()
                try await updateFilter(request, id, bytes)
                try machine.acknowledgeSoundFilter(request)
                continue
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
                if FifthRoute.selected != nil {
                    FifthRoute.record("swap", ["step":machine.playbackStatus.steps,"first":String(request.first),
                        "second":String(request.second), "active":machine.activeStreamPlaybackSnapshots.count])
                }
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
                try machine.run(stepQuota: 10_000)
                if let before {
                    let after = machine.playbackStatus
                    let milliseconds = (ProcessInfo.processInfo.systemUptime - started) * 1000
                    if milliseconds >= 5 {
                        let source = before.currentLocation?.sourceFile ?? "-"
                        FileHandle.standardError.write(Data(
                            "player_script_run ms=\(milliseconds) steps=\(after.steps - before.steps) source=\(source) line=\(before.currentLocation?.lineNumber ?? 0)\n".utf8))
                    }
                }
                // swapChannels commits the script pointers in run(). Do not
                // admit a completion between that commit and the matching
                // exchange of hostedAudioIDs on the next iteration.
                if !skipAudioForChoiceProbe && machine.soundSwapRequest == nil { await Task.yield() }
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
                    let fifthLogo = fifthTitle != nil &&
                        status.currentLocation?.sourceFile == "data7.pack/script/makerlogo/main.s" &&
                        status.currentLocation?.sourceSHA256 == "3857a5781b82dabaf8e845959de233d1a113b801e32b49d9ac483d37e36d6818" &&
                        status.currentLocation?.lineNumber == 30
                    let secondLogo = secondTitle && status.currentLocation?.sourceSHA256 ==
                        "a41ba7dc86dfbefbbe0d34e1e175cf75876ff07580d5069dfbadb9a3482bd7a3" && status.currentLocation?.lineNumber == 30
                    if remaining == duration, machine.isMakerLogoPlaybackWait || fifthLogo || secondLogo {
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
                let frameStart = !accelerated && (firstTitle || secondTitle || fifthTitle != nil || isTitleEntranceWait || isTitleExitWait)
                    ? ProcessInfo.processInfo.systemUptime : nil
                let sample = samplesAcceleratedVisualWait
                if !accelerated || sample || sampledPreviousWait { await presentTimedFrame(playbackSnapshot()) }
                sampledPreviousWait = sample
                let ticks = try await waitTicks(remaining, sampleAccelerated: sample, frameStart: frameStart)
                let elapsed = firstTitle ? try machine.consumeResearchSkipTime(hostTicks: ticks,
                    allowHeadlessStreams: true, allowObservedDirectSounds: true, allowHeadlessMovies: true) : ticks
                try machine.advanceClickWait(ticks: elapsed)
                try machine.advancePlacementClock(ticks: elapsed)
                continue
            }
            if firstTitle && machine.phase == .waitingForEvent && machine.pendingResearchSkipTime > 0 {
                try machine.consumePendingEventWaitSkipTime(allowHeadlessMovies: true)
            }
            if machine.phase == .waitingForEvent, let request = machine.timedStopRequest, request.duration >= 0 {
                let frameStart = !accelerated && (secondTitle || fifthTitle != nil || isDialoguePresentationWait)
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
                    await presentTimedFrame(playbackSnapshot())
                }
                sampledPreviousWait = sample
                let wallTicks = try await waitTicks(request.duration, sampleAccelerated: sample, frameStart: frameStart)
                let ticks = try machine.sampleLiveDialogueSkipClock(ticks: wallTicks)
                try machine.advanceTimedStop(ticks: ticks)
                try machine.advancePlacementClock(ticks: ticks)
                continue
            }
            if fifthTitle != nil, let channel = machine.dialogueVoiceWaitChannel,
               !machine.liveDialogueSkipIsActive {
                try await awaitSpokenLine(channel, kind: "callback", present: presentTimedFrame)
                try machine.dispatchStopCallback()
                continue
            }
            if firstTitle || fifthTitle != nil, !accelerated, !machine.isWaitingForStoryChoice,
               let projection = try FifthTextPresentation(machine: machine) {
                try await showPendingDialogue(projection, present: presentTimedFrame)
            }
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
            if secondTitle, machine.isWaitingForStoryChoice || machine.canStartFromTitle {
                machine.stopDialoguePlaybackMode()
                autoAnchor = nil
            }
            let movie: PlayerMovie?
            if firstTitle, let request = machine.moviePlaybackRequest,
               request.resource.sourceFile.hasPrefix("data1.pack/image/") || request.resource.sourceFile == "movie/万華鏡.ogv" {
                // First-title scene objects are advanced by the VM while
                // dialogue, clicks and other script commands continue.
                let source = request.resource
                let stream = try FifthSceneStream(source, assets:assets, ffmpeg:ffmpeg, firstTitle:true)
                let duration = Int32(stream.frames * 1000 / stream.frameRate)
                try machine.acknowledgeMoviePlayback(durationTicks: duration)
                let objects = machine.theoraObjectSnapshots.filter { $0.playing && $0.sourceFile == source.sourceFile }
                guard objects.count == 1, let object = objects.first,
                      object.loop != (source.sourceSHA256 == FirstSceneAudio.sourceDigest) else {
                    throw ResourceError.rejected("first_scene_video_instance")
                }
                if !object.loop {
                    guard let volume = request.volume, (0...256).contains(volume) else {
                        throw ResourceError.rejected("first_scene_video_volume")
                    }
                    firstSceneAudio = try FirstSceneAudio(id:UUID(),handle:object.id,
                        bytes:convertedAudio(source),volume:volume)
                } else { firstSceneAudio = nil }
                sceneVideos[source]?.close()
                sceneVideos[source] = SceneVideo(movie:nil,asset:nil,frames:stream.frames,original:stream)
                continue
            }
            if let request = machine.moviePlaybackRequest {
                if let chinese, request.resource.sourceSHA256 == SecondLocalization.originalMovie {
                    movie = try await PlayerMovie.prepare(resource:chinese.ending,assets:chinese.game,ffmpeg:ffmpeg)
                } else {
                    movie = try await PlayerMovie.prepare(request, assets: assets, ffmpeg: ffmpeg)
                }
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
            let filter: FifthAudioFilter = fifthTitle != nil ? .current(in: preflight, channel: channel) : .dry
            let data = try convertedAudio(source, filter: filter)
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
                for video in restoredVideos.values { video.close() }
            }
        }
        let display = try capturedDisplay.map { try ResourceImage.decode($0).image }
        try Task.checkCancellation()
        // Fifth-title save restoration can still spend time preparing the
        // first committed visual snapshot. The audio players are ready and
        // positioned, but their clocks must not run during that handoff.
        if fifthTitle == nil {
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
        }
        var committed = restored
        if let issue = committed.synchronizeSystemDataAfterRestore(from: machine) {
            FileHandle.standardError.write(Data("player_restore_system_writeback_issue=\(issue)\n".utf8))
        }
        preparedSaveAudio = prepared
        machine = committed
        hostedAudioIDs.removeAll()
        restoredDisplay = display
        playbackIdentity = UUID()
        fifthVideo?.close()
        fifthVideo = nil
        for video in sceneVideos.values { video.close() }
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

    func convertedAudio(_ source: ScriptLocation, filter: FifthAudioFilter = .dry) throws -> Data {
        if filter.active {
            audioConversions += 1
            return try PlayerMovie.filteredAudio(source, assets: assets, ffmpeg: ffmpeg, filter: filter)
        }
        if let cached = audioCache.value(for: source) {
            audioCacheHits += 1
            return cached
        }
        let directory: SafeDirectory
        if let fifthTitle, source.sourceFile == FifthTitle.testSound, source.sourceSHA256 == FifthTitle.testSoundSHA {
            directory = fifthTitle.supplemental
        } else { directory = assets }
        let prepared = try PlayerMovie.prepareAudio(source, assets: directory, ffmpeg: ffmpeg,
                                                     preserveFloat: fifthTitle != nil)
        defer { prepared.remove() }
        let data = try Data(contentsOf: prepared.url)
        try Task.checkCancellation()
        audioConversions += 1
        // Large tracks should not displace the cached shorter clips.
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

    private func playbackSnapshot(movie: PlayerMovie? = nil) async -> PlayerState {
        if titleCheckpoint == nil, machine.canStartFromTitle {
            titleCheckpoint = machine
            if let route = FifthRoute.selected {
                routeTiming.report()
                do { try route.title(machine, stage: "start") }
                catch { FifthRoute.record("error",["kind":"initial_title","issue":String(describing:error)]) }
            }
        }
        if fifthTitle != nil, let background = machine.staticImageLayers.first(where: isTitleSceneMotion) {
            await sampleFifthMovie(background)
        } else if fifthTitle != nil {
            // A paused title should not leave a decoder blocked on a full
            // output pipe during the story. Its last frame is in the exit layer.
            preparingButterflies?.cancel()
            preparingButterflies = nil
            fifthVideo?.close()
            fifthVideo = nil
        }
        let candidates = movie == nil ? machine.staticImageLayers.filter {
            if firstTitle && $0.resource.sourceSHA256 == Self.makerLogoMovieDigest { return false }
            if fifthTitle != nil, FifthMotionVideo($0) != nil { return true }
            if secondClips[$0.resource.sourceSHA256] != nil, $0.selectedMember == 0,
               $0.motionElapsedTicks != nil, !$0.unappliedTransform { return true }
            return $0.isTheoraResource && $0.selectedMember == 0 && $0.motionElapsedTicks != nil &&
                (!$0.unappliedTransform || (fifthTitle != nil && $0.fractionalScalePercent != nil &&
                    $0.unappliedTransformReasons == ["placement_scale_transition"])) && $0.boundRasterPreview == nil
        } : []
        let layers = candidates.filter { $0.opacity > 0 } + candidates.filter { $0.opacity == 0 }
        let admittedLayers = layers.prefix(2)
        let nextSceneVideos = Dictionary(uniqueKeysWithValues: admittedLayers.map { ($0.id, sceneSource($0)) })
        sceneVideoCycles = sceneVideoCycles.filter { id, _ in
            nextSceneVideos[id] != nil && nextSceneVideos[id] == activeSceneVideos[id]
        }
        activeSceneVideos = nextSceneVideos
        let activeSources = Set(activeSceneVideos.values)
        sceneVideoFailures = sceneVideoFailures.filter { activeSources.contains($0.key) }
        for key in sceneVideoOrder where !activeSources.contains(key) {
            if sceneVideos[key]?.lastImage != nil { sceneVideos[key]?.original?.stop() }
            sceneVideos[key]?.lastImage = nil
            sceneVideos[key]?.lastIndex = nil
        }
        while sceneVideoOrder.count + activeSources.subtracting(sceneVideoOrder).count > 4,
              let evicted = sceneVideoOrder.firstIndex(where: { !activeSources.contains($0) }) {
            let key = sceneVideoOrder.remove(at: evicted)
            sceneVideos.removeValue(forKey: key)?.close()
        }
        var frames: [UInt64: CGImage] = [:]
        var issues: [UInt64: String] = [:]
        for layer in layers.dropFirst(admittedLayers.count) {
            issues[layer.id] = "scene_video_layer_budget_exceeded"
        }
        for layer in admittedLayers {
            let source = sceneSource(layer)
            if let issue = sceneVideoFailures[source] {
                issues[layer.id] = issue
                continue
            }
            do {
                frames[layer.id] = try await sceneFrame(layer)
            } catch {
                let issue = String(describing: error)
                issues[layer.id] = issue
                if !Task.isCancelled, !(error is CancellationError) { sceneVideoFailures[source] = issue }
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
        if let clip = secondClips[source.sourceSHA256] {
            let stream = try FifthSceneStream(source,assets:assets,ffmpeg:ffmpeg,second:clip)
            return SceneVideo(movie:nil,asset:nil,frames:stream.frames,original:stream)
        }
        if firstTitle || fifthTitle != nil {
            let original = try FifthSceneStream(source,assets:assets,ffmpeg:ffmpeg,firstTitle:firstTitle)
            if FifthRoute.selected != nil {
                FifthRoute.record("sequence",["source":source.sourceSHA256, "frames":original.frames,
                    "width":original.width,"height":original.height,"mode":"theora-rgba"])
            }
            return SceneVideo(movie:nil,asset:nil,frames:original.frames,original:original)
        }
        let movie = try PlayerMovie.prepareSceneVideo(source, assets:assets, ffmpeg:ffmpeg)
        do {
            let asset = AVURLAsset(url: movie.url)
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                throw ResourceError.rejected("scene_video_track_missing")
            }
            let cadence = try await track.load(.minFrameDuration)
            let duration = try await asset.load(.duration).seconds
            guard CMTimeCompare(cadence, CMTime(value: 1, timescale: 30)) == 0,
                  duration.isFinite, duration >= 1,
                  duration <= PlayerMovie.maximumSceneDuration else {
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

    private func sceneSource(_ layer: ScriptMachine.StaticImageLayer) -> ScriptLocation {
        if fifthTitle != nil, let binding = FifthMotionVideo(layer) { return binding.movie }
        return layer.resource
    }

    private func sceneFrame(_ layer: ScriptMachine.StaticImageLayer) async throws -> CGImage {
        let binding = fifthTitle != nil ? FifthMotionVideo(layer) : nil
        let source = binding?.movie ?? layer.resource
        if sceneVideos[source] == nil {
            sceneVideos[source] = try await prepareSceneVideo(source)
        }
        sceneVideoOrder.removeAll { $0 == source }
        sceneVideoOrder.append(source)
        guard var video = sceneVideos[source], let elapsed = layer.motionElapsedTicks, elapsed >= 0 else {
            throw ResourceError.rejected("scene_video_clock_missing")
        }
        let rate = video.original?.frameRate ?? 30
        let absoluteFrame = Int64(binding?.childTime ?? elapsed) * rate / 1000
        let ticks = binding?.childTime ?? layer.standaloneVideoLayerTicks ?? elapsed
        let sample = secondClips[source.sourceSHA256]?.sample(at: ticks)
        let cycle = sample?.cycle ?? (absoluteFrame / video.frames)
        let index = sample?.index ?? ((Int64(ticks) * rate / 1000) % video.frames)
        let image = try await video.frame(at: index)
        sceneVideos[source] = video
        if let previous = sceneVideoCycles.updateValue(cycle, forKey: layer.id) {
            if previous < cycle {
                FileHandle.standardError.write(Data("player_scene_video_wrap=\(source.sourceSHA256) ticks=\(ticks) frame=\(index) layer=\(layer.id)\n".utf8))
            }
        } else {
            if let binding, FifthRoute.selected != nil {
                FifthRoute.record("boundVideo",["track":binding.track.rawValue,"owner":layer.resource.sourceSHA256,
                    "source":source.sourceSHA256,"time":elapsed,"childTime":ticks,"frame":index,
                    "id":String(layer.id),"step":machine.playbackStatus.steps])
            }
            FileHandle.standardError.write(Data("player_scene_video_first_frame=\(source.sourceSHA256) ticks=\(ticks) frame=\(index) layer=\(layer.id)\n".utf8))
        }
        return image
    }

    private static let dialogueFrameDigest = "4cc07581ee78126b0bbbafb7dfd9dbbcdb78d025ec687f0d910e22f79fea9b5b"
    private static let selectionTransitionDigest = ChoiceGroupMotion.source

    private func dialogueSurfaceOrigin(_ layer: ScriptMachine.StaticImageLayer) -> CGPoint? {
        let secondWindow = secondTitle && layer.resource.sourceSHA256 == SecondLocalLaunch.windowFrame
        guard layer.resource.sourceSHA256 == Self.dialogueFrameDigest || secondWindow,
              let member = layer.selectedMember ?? (secondWindow ? 0 : nil),
              let ticks = layer.motionElapsedTicks ?? (secondWindow ? 0 : nil),
              let keys = recipe.motionKeys(layer.resource, selectedMember: member, time: ticks),
              let entry = recipe.scopedTextureKeys(keys)?.first(where: {
                  $0.texture.texture_numbers?.first == 1 && $0.states.isEmpty
              }),
              recipe.embeddedTexture(layer.resource, slot: 1)?.name.hasPrefix("*MesSurface") == true,
              let bounds = recipe.fullTextureRectangle(entry.texture, size: CGSize(width: 300, height: 50),
                  host: CGAffineTransform(translationX: CGFloat(layer.x), y: CGFloat(layer.y))) else { return nil }
        return bounds.origin
    }

    private func dialogueFrameTextures(_ layer: ScriptMachine.StaticImageLayer) throws -> [DialogueFrameTexture]? {
        let selectionTransition = layer.resource.rangeSHA256 == Self.selectionTransitionDigest
        let opacityPreview = firstTitle && layer.resource.sourceSHA256 == ScriptMachine.firstConfigurationOpacityPreview ||
            layer.resource.sourceSHA256 == ScriptMachine.configurationOpacityPreviewDigest ||
            fifthTitle != nil && layer.resource.sourceSHA256 == FifthTitleScene.opacityPreview
        let configurationPreview = opacityPreview ||
            firstTitle && layer.resource.sourceSHA256 == ScriptMachine.firstConfigurationFontPreview ||
            layer.resource.sourceSHA256 == ScriptMachine.configurationFontPreviewDigest ||
            fifthTitle != nil && layer.resource.sourceSHA256 == FifthTitleScene.fontPreview
        let secondWindow = secondTitle && layer.resource.sourceSHA256 == SecondLocalLaunch.windowFrame
        let alphaOnly = (fifthTitle != nil || secondWindow) && layer.unappliedTransformReasons == ["config_message_alpha_pending"] &&
            (configurationPreview || secondWindow || layer.resource.sourceSHA256 == Self.dialogueFrameDigest)
        guard layer.resource.sourceSHA256 == Self.dialogueFrameDigest || secondWindow || selectionTransition || configurationPreview,
              !layer.unappliedTransform || alphaOnly,
              layer.alignmentXPercent == 0, layer.alignmentYPercent == 0,
              layer.scaleXPercent == 100, layer.scaleYPercent == 100 else { return nil }
        let defaultTime: Int32? = configurationPreview || secondWindow ? 0 : nil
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
                (texture.name.hasPrefix("*MesAlpha") || texture.name.hasPrefix("*MesSurface")) { continue }
            // WindowFrame_Window's *MesSurface is a script-owned text
            // surface. Its embedded sample contains placeholder squares.
            // The canvas draws live text when the next message is committed.
            if (secondWindow || layer.resource.sourceSHA256 == Self.dialogueFrameDigest) &&
                texture.name.hasPrefix("*MesSurface") { continue }
            guard texture.hasZeroAnchorOffset else { return nil }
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
            let previewAlpha: UInt8?
            if opacityPreview && slot == (firstTitle ? 1 : 0) {
                previewAlpha = machine.configurationMessageAlpha
            } else if (fifthTitle != nil && layer.resource.sourceSHA256 == Self.dialogueFrameDigest) || secondWindow,
                      texture.name == "*MesAlpha.png", let setting = machine.researchMessageAlphaSettings["MessageAlpha"] {
                previewAlpha = UInt8(clamping: (Int(setting) * Int(alpha) + 127) / 255)
            } else { previewAlpha = nil }
            result.append(.init(image: image, bounds: pixelBounds, alpha: previewAlpha ?? alpha,
                                usesBoundSource: layer.boundTextureLocations[slot] != nil))
        }
        return result.isEmpty ? nil : result
    }

    private func prepareRestoredScene(_ restored: ScriptMachine, through priority: Int32 = .max) async throws
        -> (videos: [ScriptLocation: SceneVideo], frame: PlayerState) {
        try Task.checkCancellation()
        let visible = restored.staticImageLayers.filter { $0.opacity > 0 && $0.priority <= priority }
        let videoLayers = visible.filter {
            $0.isTheoraResource || (fifthTitle != nil && FifthMotionVideo($0) != nil) ||
                secondClips[$0.resource.sourceSHA256] != nil
        }
        guard videoLayers.count <= 2 else { throw ResourceError.rejected("scene_video_layer_budget_exceeded") }
        var prepared: [ScriptLocation: SceneVideo] = [:]
        var frames: [UInt64: CGImage] = [:]
        var validated = false
        defer {
            if !validated {
                for video in prepared.values { video.close() }
            }
        }
        for layer in videoLayers {
            let binding = fifthTitle != nil ? FifthMotionVideo(layer) : nil
            let source = binding?.movie ?? layer.resource
            guard layer.selectedMember == 0, !layer.unappliedTransform,
                  layer.boundRasterPreview == nil || binding != nil,
                  let ticks = binding?.childTime ?? layer.standaloneVideoLayerTicks ??
                    (secondClips[source.sourceSHA256] == nil ? nil : layer.motionElapsedTicks) else {
                throw ResourceError.rejected("saved_scene_video_layer_outside_profile")
            }
            if prepared[source] == nil {
                let bytes = try assets.read(source.sourceFile, limit: fifthTitle == nil && !firstTitle ? 16 * 1024 * 1024 :
                    ScriptMovieHeader.standaloneVideoByteLimit)
                guard source.byteOffset == 0, bytes.count == source.byteLength,
                      source.rangeSHA256 == source.sourceSHA256, bytes.sha256Hex == source.sourceSHA256 else {
                    throw ResourceError.rejected("saved_scene_video_source_changed")
                }
                let video = try await prepareSceneVideo(source)
                prepared[source] = video
                if video.original == nil {
                    let period = try ScriptMovieHeader.standaloneTheoraDuration(bytes)
                    guard video.frames == Int64((Double(period) * 30 / 1000).rounded()) else {
                        throw ResourceError.rejected("saved_scene_video_period_mismatch")
                    }
                }
            }
            guard var video = prepared[source] else { throw ResourceError.rejected("saved_scene_video_missing") }
            let index = secondClips[source.sourceSHA256]?.sample(at:ticks).index ?? Int64(ticks) * (video.original?.frameRate ?? 30) / 1000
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
              layer.alignmentXPercent == 0, layer.alignmentYPercent == 0, !layer.unappliedTransform,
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

    private func firstPortrait(_ layer: ScriptMachine.StaticImageLayer) throws -> PlayerLayer? {
        guard !layer.clearedBoundTextureSlots.contains(0),
              let reference = layer.boundTextureLocations[0] ?? layer.boundRasterPreview else { return nil }
        guard let member = layer.selectedMember, let ticks = layer.motionElapsedTicks,
              let keys = recipe.motionKeys(layer.resource, selectedMember: member, time: ticks),
              keys.count <= 1 else { throw ResourceError.rejected("first_portrait_motion") }
        guard let key = keys.first, key.type != 0 else { return nil }
        guard key.type == 4, key.texture_numbers?.first == 0,
              key.literalAnchorRatio.map({ $0.x == 0.5 && $0.y == 1 }) == true,
              let transform = recipe.axisAlignedState([key]),
              let alpha = recipe.composedOpacity(texture:key,states:[]),
              let modes = recipe.composedRasterModes(texture:key,states:[]), modes.blend == 1,
              !layer.unappliedTransform || (layer.fractionalScalePercent != nil &&
                layer.unappliedTransformReasons == ["placement_scale_transition"])
        else { throw ResourceError.rejected("first_portrait_transform:" + layer.unappliedTransformReasons.joined(separator:",")) }
        let image = try staticRaster(reference, selectedMember:nil).image
        let sx = layer.fractionalScalePercent.map { Double($0.x) } ?? Double(layer.scaleXPercent)
        let sy = layer.fractionalScalePercent.map { Double($0.y) } ?? Double(layer.scaleYPercent)
        return PlayerLayer(id:layer.id, image:image, hoverImage:nil, x:layer.x, y:layer.y,
            priority:layer.priority, opacity:UInt8((Int(layer.opacity)*Int(alpha)+127)/255),
            scaleXPercent:layer.scaleXPercent, scaleYPercent:layer.scaleYPercent,
            motionOffset:CGPoint(x:transform.x*sx/100,y:transform.y*sy/100),
            sampledScale:SIMD2(Float(sx*transform.scaleX),Float(sy*transform.scaleY)), isSampledPortrait:true,
            alignmentXPercent:50, alignmentYPercent:100, textureFilter:Int32(modes.sampling),
            usesVolumeButtonOffsets:false, isWindowControl:false)
    }

    private var firstIntro: FirstTitleIntro?
    private var firstLastFrame: (tick: Int32, image: CGImage)?

    // The 01 player uses the original layered assets. A non-drawing
    // controller or an explicitly cleared slot must not show its sample CG.
    private func firstTitleLayer(_ layer: ScriptMachine.StaticImageLayer, surface: FirstTitleSurface) throws -> PlayerLayer? {
        let source = layer.resource
        let member = layer.selectedMember ?? 0
        let ticks = max(0, layer.motionElapsedTicks ?? 0)
        func texture(_ slot: Int32) throws -> CGImage {
            if let bound = layer.boundTextureLocations[slot] {
                return try staticRaster(bound, selectedMember: nil).image
            }
            guard let ref = recipe.embeddedTexture(source, slot: slot) else {
                throw ResourceError.rejected("first_texture_slot_missing")
            }
            return try staticRaster(ref.location, selectedMember: nil).image
        }
        func still(_ image: CGImage, x: Int32, y: Int32, anchor: (Int32,Int32) = (0,0),
                   hover: CGImage? = nil, opacity: UInt8? = nil) -> PlayerLayer {
            PlayerLayer(id: layer.id, image: image, hoverImage: hover, x: x, y: y,
                priority: layer.priority, opacity: opacity ?? layer.opacity, scaleXPercent: layer.scaleXPercent,
                scaleYPercent: layer.scaleYPercent, alignmentXPercent: anchor.0, alignmentYPercent: anchor.1,
                textureFilter: layer.textureFilter, usesVolumeButtonOffsets: false,
                isWindowControl: [.window, .button, .face, .cursor, .upperBar].contains(surface))
        }
        switch surface {
        case .albumBack:
            return still(try texture(0), x: layer.x, y: layer.y, anchor: (50, 50), hover: try texture(1))
        case .albumCounter:
            // *MesSurface is filled by the current script's message renderer.
            return nil
        case .albumView:
            guard layer.boundTextureLocations[0] != nil else { throw ResourceError.rejected("first_view_icon") }
            return still(try texture(0), x: layer.x, y: layer.y, anchor: (50, 50),
                         hover: try texture(0), opacity: UInt8((Int(layer.opacity) * 95 + 127) / 255))
        case .albumThumb, .memoryThumb:
            // Always use the image selected by the guest. Its locked state
            // selects the unearned thumbnail and cannot be overridden here.
            let image = try texture(0), frame = try texture(1), focus = try texture(2)
            let cg = surface == .albumThumb
            let canSelect = layer.researchButtonLocked == false
            var result = still(image, x: layer.x, y: layer.y, hover: canSelect ? image : nil)
            result.firstHitSize = cg ? CGSize(width:160,height:90) : CGSize(width:206,height:116)
            result.firstThumbnail = (frame,focus, cg ? CGPoint(x:-7,y:-19) : CGPoint(x:-9,y:-22),
                                     cg ? .zero : CGPoint(x:-1,y:-6))
            return result
        case .soundBack:
            return still(try texture(0), x: layer.x, y: layer.y,
                         opacity: UInt8((Int(layer.opacity) * 127 + 127) / 255))
        case .soundPlay:
            let active = layer.researchButtonChecked == true
            return still(try texture(active ? 2 : 0), x: layer.x, y: layer.y,
                         anchor:(50,50), hover:try texture(active ? 3 : 1))
        case .soundTrack:
            let locked = layer.researchButtonLocked != false
            let slot: Int32 = locked ? 2 : (layer.researchButtonChecked == true ? 1 : 0)
            var line = still(try texture(slot), x: layer.x, y: layer.y, anchor:(50,50),
                             hover: locked ? nil : try texture(1))
            if !locked, let label = machine.researchButtonTextLayer(layer.id), !label.layer.text.isEmpty {
                // Only the button background changes during playback. Avoid
                // rasterizing the same sixteen labels on every seek sample.
                let name = label.layer.text
                if let saved = firstTrackCaptions[layer.id], saved.text == name {
                    line.firstCaption = saved.image
                } else {
                    let (context, _) = try buttonTextSurface(label, textWidthLimit: 298)
                    let caption = try firstTrackInk(context)
                    firstTrackCaptions[layer.id] = (name, caption)
                    line.firstCaption = caption
                }
            }
            return line
        case .logLine:
            return still(try texture(0), x: layer.x, y: layer.y, anchor: (50, 50))
        case .logBack, .logVoice:
            return still(try texture(0), x: layer.x, y: layer.y, anchor: (50, 50), hover: try texture(1))
        case .settingButtonLarge, .settingButtonMedium:
            if source.sourceFile == "data7.pack/script/replaymode/button_l.b" {
                return still(try texture(0), x: layer.x, y: layer.y, anchor:(50,50), hover:try texture(1))
            }
            guard layer.boundTextureLocations[0] != nil, layer.boundTextureLocations[1] != nil,
                  let checked = layer.researchButtonChecked else {
                throw ResourceError.rejected("first_settings_button_binding")
            }
            let on = try texture(1)
            return still(checked ? on : try texture(0), x: layer.x, y: layer.y,
                         anchor: (50, 50), hover: on)
        case .titleButton:
            // Display the selected page's own pair. The menu changes pages
            // after 500 ms, while the type-6 hit key first appears at 750 ms.
            guard layer.boundTextureLocations[0] != nil, layer.boundTextureLocations[1] != nil else {
                throw ResourceError.rejected("first_title_label_binding")
            }
            let normal = try texture(0), hover = try texture(1)
            // The accelerated menu probe has no idle display timer. At the
            // input boundary use the entrance endpoint for presentation only.
            let labelTime = accelerated && member == 0 && machine.phase == .waitingForEvent
                ? max(ticks, 750) : ticks
            let locked = member == 6
            var result = still(normal, x: layer.x, y: layer.y, anchor: (50, 50),
                               hover: locked ? nil : hover)
            result.firstTimed = true
            result.firstTitleHit = true
            result.firstTitleEntering = locked || member == 1 || (member == 0 && labelTime < 750)
            if member == 0 || member == 1 || locked {
                let end: Int32 = member == 0 ? 750 : 500
                if member == 1 && labelTime >= end { return nil }
                guard let key = recipe.motionKeys(source, selectedMember: member, time: min(labelTime, end))?
                        .first(where: { $0.type == 4 }),
                      let alpha = recipe.composedOpacity(texture: key, states: []) else {
                    throw ResourceError.rejected("first_title_label_motion")
                }
                let t = Float(min(labelTime, end)) / Float(end)
                let scale: SIMD2<Float>
                switch member {
                case 0:
                    let rest = pow(1 - t, 2.4)
                    scale = SIMD2(100 + 300 * rest, 100 - 100 * rest)
                case 1:
                    scale = SIMD2(100 + 60 * pow(t, 2.4), 100)
                default:
                    scale = SIMD2(100 + 60 * pow(1 - t, 1.7), 100)
                }
                result.sampledScale = scale
                result.opacity = UInt8((Int(layer.opacity) * Int(alpha) + 127) / 255)
            }
            return result
        case .shake, .shakeShort, .shakeLong:
            // The controller brackets an inactive sample bitmap with state
            // stack commands. Do not composite the embedded test texture.
            guard recipe.motionLayerFlags(source, selectedMember: member) == [1, 0, 1],
                  let keys = recipe.motionKeys(source, selectedMember: member, time: ticks),
                  let active = recipe.scopedTextureKeys(keys), active.isEmpty else {
                throw ResourceError.rejected("first_shake_draw_state")
            }
            return nil
        case .speedLines:
            // The literal loop runs from the first key at 6 ms to 150 ms.
            let time = ticks < 150 ? ticks : 6 + (ticks - 150) % 144
            guard let keys = recipe.motionKeys(source, selectedMember: member, time: time) else {
                throw ResourceError.rejected("first_lines_motion")
            }
            guard let key = keys.first else { return nil }
            guard key.type == 9, key.texture_numbers == [0, 1],
                  let transfer = key.sampledDualTransferValue.flatMap(UInt8.init(exactly:)),
                  let alpha = recipe.composedOpacity(texture: key, states: []) else {
                throw ResourceError.rejected("first_lines_binding")
            }
            let a = try texture(0), b = try texture(1)
            guard a.width == 1280, a.height == 720, a.width == b.width, a.height == b.height else {
                throw ResourceError.rejected("first_lines_geometry")
            }
            var result = still(a, x: layer.x, y: layer.y, anchor: (50, 50),
                               opacity: UInt8((Int(layer.opacity) * Int(alpha) + 127) / 255))
            result.firstCrossfade = (b, transfer)
            result.firstTimed = true
            return result
        case .selectButton:
            var result = still(try texture(0), x:layer.x, y:layer.y, anchor:(50,50), hover:try texture(1))
            result.firstSelection = true
            return result
        case .selectBack:
            let image = try texture(0)
            var result = still(image, x:layer.x, y:layer.y, anchor:(50,50))
            if let key = recipe.motionKeys(source, selectedMember: member, time: ticks)?.first,
               let transform = recipe.axisAlignedState([key]) {
                result.sampledScale = SIMD2(Float(transform.scaleX*100),Float(transform.scaleY*100))
            }
            return result
        case .logo:
            guard let key = recipe.motionKeys(source, selectedMember:member, time:ticks)?.first,
                  key.type == 9, key.texture_numbers == [0,0],
                  let alpha = recipe.composedOpacity(texture:key,states:[]) else { return nil }
            return still(try texture(0),x:layer.x,y:layer.y,opacity:UInt8((Int(layer.opacity)*Int(alpha)+127)/255))
        case .newSave:
            return still(try texture(0), x:layer.x, y:layer.y)
        case .cursor:
            var marker = still(try texture(1), x:layer.x, y:layer.y, anchor:(50,50))
            marker.isDialogueCursor = true
            return marker
        case .petals:
            let values = try FirstTitlePetals(source: source, ticks: ticks, recipe: recipe,
                                              first: texture(1), second: texture(2))
            var result = still(try texture(1), x: 0, y: 0)
            result.firstPetals = values
            return result
        case .intro:
            if ticks >= 5000 { return still(try texture(1), x: 0, y: 0) }
            if firstIntro == nil {
                firstIntro = try FirstTitleIntro(recipe: recipe, source: source, container: rasterPayload(source))
            }
            let tick = min(116, ticks * 24 / 1000)
            if let cached = firstLastFrame, cached.tick == tick { return still(cached.image, x: 0, y: 0) }
            guard let firstIntro else { throw ResourceError.rejected("first_intro_unavailable") }
            let image = try ResourceImage.decode(firstIntro.jpeg(at: ticks)).image
            firstLastFrame = (tick, image)
            return still(image, x: 0, y: 0)
        case .illustration:
            return still(try texture(0), x: 0, y: 0)
        case .dialogSurface:
            // The text renderer owns this script-provided message surface.
            return nil
        case .dialogFrame:
            return still(try texture(0), x:layer.x, y:layer.y, anchor:(50,50))
        case .yes, .no:
            return still(try texture(0), x:layer.x, y:layer.y, anchor:(50,50), hover:try texture(1))
        case .controller, .dialogController, .saveController, .selectController:
            // The only raster layer in the window controller is disabled.
            return nil
        case .face:
            guard !layer.clearedBoundTextureSlots.contains(0), layer.boundTextureLocations[0] != nil else { return nil }
            return still(try texture(0), x: layer.x, y: layer.y, anchor: (50,100))
        case .window:
            let alpha = machine.configurationMessageAlpha ?? 255
            return still(try texture(0), x: layer.x, y: layer.y, anchor: (0,100),
                         opacity: UInt8(clamping: (Int(layer.opacity) * Int(alpha) + 127) / 255))
        case .upperBar:
            var result = still(try texture(0), x: layer.x, y: layer.y)
            result.isUpperDialogueMenu = true
            return result
        case .button:
            guard let bound = layer.boundTextureLocations[0], layer.boundTextureLocations[1] != nil else {
                throw ResourceError.rejected("first_window_button_unbound")
            }
            let skip = bound.sourceFile.hasSuffix("/スキップ_off.png")
            let active = (skip && machine.liveDialogueSkipIsActive) ||
                (bound.sourceFile.hasSuffix("/オートプレイ_off.png") && machine.isDialogueAutoActive)
            var button = still(try texture(active ? 1 : 0), x: layer.x, y: layer.y,
                               anchor:(50,50), hover:try texture(1))
            button.isFastForwardButton = skip
            return button
        case .flash:
            let keys = recipe.motionKeys(source, selectedMember: member, time: ticks) ?? []
            guard let key = keys.first(where: { $0.type == 1 }),
                  let flash = recipe.topLeftWhiteFlashPreview(key, container: source),
                  let white = Self.whitePixel else { return nil }
            var result = still(white, x: layer.x, y: layer.y, opacity: flash.alpha)
            result.scaleXPercent = Int32(flash.size.x * 100)
            result.scaleYPercent = Int32(flash.size.y * 100)
            result.isWhiteFlash = true
            result.isAdditiveFlash = flash.additive
            return result
        case .zoomInAlt, .zoomOutAlt:
            // Both pinned tracks have a 1000 ms linear segment. The variable
            // endpoint indexes exv[0...4] for geometry, raw alpha 0x105
            // selects exv[5]. Read the live script bindings, never defaults
            // from another scene or the embedded preview.
            let entering = surface == .zoomInAlt
            let endpoint: Int32 = entering ? 0 : 1_000
            let values = layer.extendedMotionValues
            guard member == 0,
                  let key = recipe.motionKeys(source, selectedMember: member, time: endpoint)?.first,
                  key.type == 4, key.texture_numbers?.first == 0,
                  let fields = key.transform_fields,
                  ["0x84","0x88","0x90","0x94","0xa4"].enumerated().allSatisfy({
                      fields[$0.element] == 0x10000000 + Int32($0.offset)
                  }), key.literal_opacity_input == nil, !layer.clearedBoundTextureSlots.contains(0),
                  let x = values[0], let y = values[1], let sx = values[2], let sy = values[3],
                  values[4] == 0, let opacity = values[5], (0...255).contains(opacity),
                  (-32768...32767).contains(x), (-32768...32767).contains(y),
                  (1...400).contains(sx), (1...400).contains(sy) else {
                throw ResourceError.rejected("first_zoom_arguments")
            }
            let image = try texture(0)
            let t = CGFloat(min(1_000, ticks)) / 1_000
            let p = entering ? 1 - t : t
            func sample(_ plain: CGFloat, _ extended: Int32) -> CGFloat {
                plain + (CGFloat(extended) - plain) * p
            }
            let w = CGFloat(image.width) * sample(100, sx) / 100
            let h = CGFloat(image.height) * sample(100, sy) / 100
            let bounds = CGRect(x: CGFloat(layer.x) + sample(640, x) - w / 2,
                                y: CGFloat(layer.y) + sample(360, y) - h / 2, width: w, height: h)
            var result = still(image, x: layer.x, y: layer.y)
            result.dialogueFrameTextures = [.init(image: image, bounds: bounds,
                alpha: UInt8(clamping: Int(sample(255, opacity).rounded())))]
            result.firstTimed = true
            return result
        case .caution, .wander, .eyeCatch, .zoomOut, .zoomIn:
            break
        }
        guard let keys = recipe.motionKeys(source, selectedMember: member, time: ticks) else {
            throw ResourceError.rejected("first_motion_sample_unavailable")
        }
        var textures: [DialogueFrameTexture] = []
        let origin = CGAffineTransform(translationX: CGFloat(layer.x), y: CGFloat(layer.y))
        for key in keys where key.type == 4 {
            guard let slot = key.texture_numbers?.first, !layer.clearedBoundTextureSlots.contains(slot) else { continue }
            if surface == .eyeCatch && (1...2).contains(slot) { continue } // 3D tracks are drawn together below.
            guard let alpha = recipe.composedOpacity(texture: key, states: []) else {
                throw ResourceError.rejected("first_texture_opacity_unavailable")
            }
            guard alpha > 0 else { continue }
            let image = try texture(slot)
            let size = CGSize(width: image.width, height: image.height)
            let rotated = surface == .zoomIn && key.offset == 210
            let rectangle = rotated
                ? recipe.firstZoomRectangle(key, source: source, size: size, host: origin)
                : recipe.fullTextureRectangle(key, size: size, host: origin)
            guard let rectangle else { throw ResourceError.rejected("first_texture_rectangle_unavailable") }
            textures.append(.init(image: image, bounds: rectangle, alpha: alpha,
                                  rotation: rotated ? key.sampledRotationZ ?? 0 : 0,
                                  beforePetals: surface == .eyeCatch && slot == 0))
        }
        guard let image = textures.first?.image else { return nil }
        var result = still(image, x: layer.x, y: layer.y)
        if surface == .eyeCatch {
            result.firstPetals = try FirstTitlePetals(source: source, ticks: ticks, recipe: recipe,
                                                       first: texture(1), second: texture(2))
        }
        result.firstTimed = surface.sampleDuration != nil
        result.dialogueFrameTextures = textures
        return result
    }

    private func snapshot(movie: PlayerMovie? = nil, isSystemLoadFrame: Bool = false,
                          isSystemSaveTask: Bool = false,
                          sceneFrames: [UInt64: CGImage] = [:], sceneIssues: [UInt64: String] = [:]) -> PlayerState {
        // A restored session initially waits for saved audio to start. Check
        // its actual live controls when it reaches the first interactive stop.
        if pendingFirstInputCheck, !isSystemLoadFrame, machine.phase == .waitingForEvent {
            pendingFirstInputCheck = false
            let log = machine.canDispatchDialogueLogShortcut(keyCode: Self.dialogueLogKey)
            writeDisplayConfigurationTrace("player_first_restored_controls hide=\(machine.firstCanHideWindow) log=\(log) config=\(machine.firstCanOpenConfiguration)")
        }
        let choiceButtons = machine.storyChoiceButtons
        let visibleChoiceButtons = machine.visibleStoryChoiceButtons
        let loadMenuButtons = machine.loadMenuButtons
        let saveMenuButtons = machine.saveMenuButtons
        let fileMenuButtons = firstTitle ? loadMenuButtons.union(saveMenuButtons) : loadMenuButtons
        let systemTaskMenuButtons = machine.systemTaskMenuButtons
        let confirmationButtons = machine.loadConfirmationButtons
        var reducedResolution = firstTitle && machine.takeFirstRenderQuality()
        if secondTitle { reducedResolution = machine.secondRenderQuality() }
        #if TITLE05_DESKTOP
        if fifthTitle != nil { reducedResolution = machine.takeFifthRenderQuality() }
        #endif
        let current = machine.playbackStatus.currentLocation?.sourceSHA256
        let firstAlbum = firstTitle && current == ScriptMachine.firstAlbumPage
        if !firstTrackCaptions.isEmpty, current != ScriptMachine.firstMusicPage {
            firstTrackCaptions.removeAll()
        }
        let layers = firstTitle ? machine.firstTitleDisplayLayers.filter {
            !firstAlbum || machine.isVisibleInActiveOutputMask($0.id)
        } : machine.staticImageLayers
        if FifthRoute.selected?.stage == "compare", machine.isWaitingForStoryChoice, machine.playbackStatus.steps == 0 {
            let metadata: [[String:Any]] = layers.map { layer in
                ["id":String(layer.id),"priority":layer.priority,"sha":layer.resource.sourceSHA256,
                 "member":layer.selectedMember ?? -1,"tick":layer.motionElapsedTicks ?? -1,
                 "template":isUnboundFifthPortrait(layer),"preview":layer.boundRasterPreview?.rangeSHA256 ?? "",
                 "bound":layer.boundTextureLocations.values.map(\.rangeSHA256).sorted(),
                 "anchor":[layer.alignmentXPercent,layer.alignmentYPercent]]
            }
            FifthRoute.record("objects",["layers":metadata])
        }
        let loadPageButtonPoints: [UInt64: CGPoint] = fileMenuButtons.reduce(into: [:]) { points, handle in
            guard machine.loadPageIndex(handle) != nil,
                  let layer = layers.first(where: { $0.id == handle }) else { return }
            let x = layer.alignmentXPercent == 100 ? layer.x - 1 : layer.x + (layer.alignmentXPercent == 0 ? 1 : 0)
            let y = layer.alignmentYPercent == 100 ? layer.y - 1 : layer.y + (layer.alignmentYPercent == 0 ? 1 : 0)
            points[handle] = CGPoint(x: CGFloat(x), y: CGFloat(y))
        }
        #if TITLE05_DESKTOP
        let messages = firstTitle ? machine.firstDisplayMessages : secondTitle ? machine.secondDisplayMessages :
            (fifthTitle == nil ? machine.messageTextLayers : machine.fifthDisplayMessages)
        let selectedFont = firstTitle ? machine.firstDialogueFont : secondTitle ? machine.secondDialogueFont : (fifthTitle == nil ? nil : machine.fifthDialogueFont)
        #else
        let messages = (firstTitle ? machine.firstDisplayMessages : secondTitle ? machine.secondDisplayMessages : machine.messageTextLayers)
            .filter { !firstAlbum || machine.isVisibleInActiveOutputMask($0.id) }
        let selectedFont: String? = firstTitle ? machine.firstDialogueFont : secondTitle ? machine.secondDialogueFont : nil
        #endif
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
        let useChoiceGroup = secondTitle || fifthTitle != nil
        let selectionMotion = useChoiceGroup ? layers.compactMap { ChoiceGroupMotion($0, second: secondTitle) }.first : nil
        var unavailableLayers: [String] = []
        let camera: V11CameraSaveState.RenderSample?
        do { camera = fifthTitle != nil && !isSystemLoadFrame ? try machine.sampleFifthTitleCameraForDrawing() : nil }
        catch {
            camera = nil
            unavailableLayers.append("相机变换无法采样 · \(error)")
        }
        var unavailableLayerFailures: [UInt64: String] = [:]
        var unimplementedAnimationCount = 0
        var cutin: PlayerCutin?
        var visibleSaveThumbnails = 0
        let fullTextAlphas = sampledFullTextAlphas(layers)
        let centerTextMasks = sampledCenterTextMasks(layers, messages: messages)
        var rendered: [PlayerLayer] = []
        func resolveLayer(_ layer: ScriptMachine.StaticImageLayer) -> PlayerLayer? {
            let path = (fifthTitle?.displayRecipePath(layer.resource) ?? layer.resource.sourceFile).lowercased()
            let upperDialogueMenu = path.contains("/avg/uppermenu/") || (firstTitle && path.contains("/library/uppermenu/"))
            if firstTitle {
                if layer.isTheoraResource && (movie != nil || layer.resource.sourceSHA256 == Self.makerLogoMovieDigest) {
                    // The dedicated video view already owns the maker logo.
                    return nil
                }
                if FirstTitleSurface.portraits.contains(layer.resource.sourceSHA256) {
                    do { return try firstPortrait(layer) }
                    catch {
                        let detail = layerIssue(layer.resource, String(describing:error))
                        unavailableLayers.append(detail)
                        unavailableLayerFailures[layer.id] = detail
                        return nil
                    }
                }
                if let surface = FirstTitleSurface(rawValue: layer.resource.sourceSHA256) {
                    do { return try firstTitleLayer(layer, surface: surface) }
                    catch {
                        let detail = layerIssue(layer.resource, String(describing:error))
                        unavailableLayers.append(detail)
                        unavailableLayerFailures[layer.id] = detail
                        return nil
                    }
                }
            }
            if useChoiceGroup, ChoiceGroupMotion(layer, second: secondTitle) != nil,
               let ref = recipe.embeddedTexture(layer.resource,slot:0),
               ref.location.rangeSHA256 == "61ae34b4f81013fb72105d737736d5326b5a29848df4e2690be17f8e4d7b00c5" {
                // This member controls the transform of the live option buttons.
                // Its embedded editor sample is not an independent game layer.
                return nil
            }
            if fifthTitle != nil || secondTitle {
                // A prepared movie has its own video view. Only exclude the matching
                // movie object from raster decoding, never other Theora image layers.
                if movie != nil, layer.isTheoraResource,
                   let request = machine.moviePlaybackRequest, layer.resource == request.resource {
                    let owners = machine.theoraObjectSnapshots.filter {
                        $0.enabled && $0.sourceFile == request.resource.sourceFile && $0.placement == request.placement
                    }
                    if owners.count == 1, owners[0].id == layer.id { return nil }
                }
            }
            if fifthTitle != nil {
                // A default text effect with no bound message exposes a sample
                // JPEG. V11 thumbnails and the compositor both omit that sample.
                if textEffectTime(layer) != nil, layer.priority == 1109,
                   layer.boundTextureLocations.isEmpty, layer.boundRasterPreview == nil,
                   !messages.contains(where: { $0.id == layer.id && $0.isVisible }) {
                    return nil
                }
                do {
                    if isUnboundFifthPortrait(layer) { return nil }
                    if let effect = FifthEffect(layer) { return try fifthEffectLayer(effect, layer) }
                    if let frame = try fifthInterfaceLayer(layer) { return frame }
                    if layer.resource.sourceSHA256 == Self.fifthPortraitDigest,
                       let action = layer.selectedMember, let tick = layer.motionElapsedTicks,
                       !layer.boundTextureLocations.isEmpty, FifthRoute.selected != nil {
                        notePortraitFallback(layer,member:action,tick:tick)
                    }
                } catch {
                    let detail = layerIssue(layer.resource, String(describing: error))
                    unavailableLayers.append(detail)
                    unavailableLayerFailures[layer.id] = detail
                    unimplementedAnimationCount += 1
                    return nil
                }
            }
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
            let isDialogueCursor = layer.resource.sourceSHA256 == Self.dialogueCursorDigest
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
                           !layer.unappliedTransform, layer.alignmentXPercent == 0, layer.alignmentYPercent == 0,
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
            if secondTitle {
                let sha = layer.resource.sourceSHA256
                if sha == SecondLocalLaunch.dialogText, messages.contains(where: { $0.id == layer.id }) {
                    // The message surface replaces slot 0, including its example graphic.
                    return nil
                }
                if secondEffectApplies(layer) || sha == FifthInterlude.secondSHA || sha == SecondLocalLaunch.caution ||
                   sha == SecondLocalLaunch.titleButton || sha == SecondLocalLaunch.titleFrame ||
                   sha == SecondLocalLaunch.dialogFrame || sha == SecondLocalLaunch.portrait {
                    do { return try secondInterfaceLayer(layer) }
                    catch {
                        let detail = layerIssue(layer.resource, String(describing: error))
                        unavailableLayers.append(detail)
                        unavailableLayerFailures[layer.id] = detail
                        unimplementedAnimationCount += 1
                        return nil
                    }
                }
            }
            if let windowAnimation, recipe.windowTextureIsOffCanvas(layer, offsetY: windowAnimation.y, canvasHeight: Int(PlayerViewport.height)) {
                if fifthTitle == nil && !(secondTitle && layer.resource.sourceSHA256 == SecondLocalLaunch.windowMotion) {
                    unavailableLayers.append(layerIssue(layer.resource, "窗口纹理位于画布外，跨图层合成仅应用于已核对的控件"))
                }
                return nil
            }
            if let frame = sceneFrames[layer.id] {
                if fifthTitle != nil, let binding = FifthMotionVideo(layer) {
                    do { return try boundMovieLayer(binding,layer:layer,frame:frame) }
                    catch {
                        let detail = layerIssue(layer.resource,String(describing:error))
                        unavailableLayerFailures[layer.id] = detail
                        unavailableLayers.append(detail)
                        unimplementedAnimationCount += 1
                        return nil
                    }
                }
                return PlayerLayer(id: layer.id, image: frame, hoverImage: nil, x: layer.x, y: layer.y,
                    priority: layer.priority, opacity: layer.opacity, scaleXPercent: layer.scaleXPercent,
                    scaleYPercent: layer.scaleYPercent, sampledScale: fifthTitle == nil ? nil : layer.fractionalScalePercent,
                    alignmentXPercent: layer.alignmentXPercent, alignmentYPercent: layer.alignmentYPercent,
                    textureFilter: layer.textureFilter, usesVolumeButtonOffsets: false, isWindowControl: false)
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
            if secondTitle, layer.resource.sourceSHA256 != SecondLocalLaunch.windowFrame,
               isTitleSceneMotion(layer) || ScriptImageRecipe.hasSecondSceneLayer(layer) {
                do {
                    return try isTitleSceneMotion(layer) ? titleSceneFrame(layer) : secondStoryLayer(layer)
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
                   !(fifthTitle != nil && member == 0 && machine.isButtonLayer(layer.id)),
                   recipe.hasNoActiveDrawKey(layer.resource, selectedMember: member, time: time) {
                    return nil
                }
                let isChoiceRaster = layer.resource.sourceFile.lowercased().hasSuffix("/select/selectbutton.b")
                let raster: Raster
                var usesBoundRaster = false
                var boundMotion: (offset: CGPoint, sampling: Int32?)?
                let dialogButtonTexture = dialogButtonBaseRasterSource(layer)
                let voiceControl = layer.resource.sourceSHA256 == Self.configurationVoiceCheckDigest ||
                    fifthTitle != nil && layer.resource.sourceSHA256 == FifthTitleScene.voiceCheck
                let voiceCheckAction: Int32? = voiceControl
                    ? layer.researchButtonChecked.map { $0 ? 5 : 0 } : nil
                let imageFilter: String?
                if fifthTitle != nil {
                    imageFilter = try FifthImageFilters.background(layer)
                } else if !layer.isTheoraResource,
                   (layer.selectedMember == nil && layer.motionElapsedTicks == nil) || layer.selectedMember == 0,
                   layer.boundTextureLocations.isEmpty, layer.filterOverrides.count == 1,
                   let descriptor = layer.filterOverrides[0], BlurFilterCandidate.parameters(descriptor) != nil {
                    imageFilter = descriptor
                } else {
                    imageFilter = nil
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
                                                  choiceHover: isChoiceRaster ? false : nil, imageFilter: imageFilter)
                    }
                } catch ResourceError.rejected(let reason) where [
                    "abmp_raster_requires_motion", "abmp_raster_requires_composition", "abmp_raster_recipe_missing"
                ].contains(reason) && !isChoiceRaster {
                    if let buttonRaster = try composedButtonRasterCandidate(layer) {
                        raster = buttonRaster
                    } else if let embedded = embeddedPortraitRaster(layer) {
                        raster = try staticRaster(embedded.source, selectedMember: nil)
                        boundMotion = embedded.motion
                    } else {
                        guard let preview = layer.boundRasterPreview else { throw ResourceError.rejected(reason) }
                        do {
                            raster = try staticRaster(preview, selectedMember: nil)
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
                let sampledScale = firstTitle || fifthTitle != nil ? layer.fractionalScalePercent : nil
                let hasScaleOnly = sampledScale != nil && layer.unappliedTransformReasons == ["placement_scale_transition"]
                if layer.unappliedTransform && !hasScaleOnly {
                    unavailableLayers.append(layerIssue(layer.resource, "图层含尚未应用的变换 · " +
                        layer.unappliedTransformReasons.joined(separator: ", ")))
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
                        let hoverAction: Int32 = layer.resource.sourceSHA256 == FifthTitleScene.voiceCheck
                            ? (voiceCheckAction == 5 ? 7 : 2) : (voiceCheckAction == 5 ? 3 : 8)
                        if let candidate = try composedButtonRasterCandidate(layer, timeOverride: 0,
                            memberOverride: hoverAction), candidate.originOffset == raster.originOffset,
                            candidate.image.width == raster.image.width, candidate.image.height == raster.image.height {
                            hoverImage = candidate.image
                        }
                    } catch {
                        unavailableLayers.append(layerIssue(layer.resource, "悬停图层 · \(error)"))
                    }
                } else if fifthTitle != nil || secondTitle, dialogButtonTexture != nil, layer.researchButtonLocked != true,
                          let hover = layer.boundTextureLocations[1] {
                    do { hoverImage = try staticRaster(hover, selectedMember: nil).image }
                    catch { unavailableLayers.append(layerIssue(hover, "悬停图层 · \(error)")) }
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
                let fifthSelection = fifthTitle != nil && isChoiceRaster &&
                    layer.resource.sourceSHA256 == "7cbf1ca856c1e8718daed56cebd044adf3e3b132b440130a638462565510d401"
                let secondSelection = secondTitle && isChoiceRaster &&
                    layer.resource.sourceSHA256 == "65158f5c7c6854bdf90fba7d96f562b7231511c0837464bebf7b24412b3549e9"
                if fifthSelection || secondSelection || usesBoundRaster && dialogButtonTexture != nil ||
                    (secondTitle && SecondLocalLaunch.dialogButtons.contains(layer.resource.sourceSHA256)) ||
                    isSystemLoadFrame && raster.originOffset == .zero &&
                        (layer.resource.sourceSHA256 == Self.saveSlotFrameDigest ||
                         (firstTitle && layer.resource.sourceSHA256 == Self.firstSlotFrameDigest) ||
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
                    "fbdc9326ec004de7c81fe0e38724ab16ec1564349a01543444d8773bddd35e7a" ||
                    (fifthTitle != nil && layer.resource.sourceSHA256 == Self.fifthWindowControl)
                if systemButton || volumeButton {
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
                if fifthTitle != nil || secondTitle, dialogButtonTexture != nil, layer.researchButtonLocked == true,
                   let action = layer.selectedMember,
                   let key = recipe.motionKeys(layer.resource, selectedMember: action, time: 0)?
                        .first(where: { $0.type == 4 }),
                   let lockedAlpha = recipe.composedOpacity(texture: key, states: []) {
                    opacity = UInt8(clamping: (Int(opacity) * Int(lockedAlpha) + 127) / 255)
                }
                if (systemButton || volumeButton), layer.priority == 1550, let windowAnimation {
                    motionOffset.y += windowAnimation.y
                    opacity = UInt8(Int(opacity) * Int(windowAnimation.alpha) / 255)
                }
                let rasterX = Int32(clamping: Int64(layer.x) + Int64(raster.originOffset.x))
                let rasterY = Int32(clamping: Int64(layer.y) + Int64(raster.originOffset.y))
                let renderedLayer = PlayerLayer(id: layer.id, image: raster.image, hoverImage: hoverImage, x: rasterX, y: rasterY, priority: layer.priority, opacity: opacity,
                                   scaleXPercent: layer.scaleXPercent, scaleYPercent: layer.scaleYPercent,
                                   motionOffset: motionOffset, sampledScale: sampledScale,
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
                                   fifthSelection: fifthSelection, secondSelection: secondSelection,
                                   choiceTransition: (fifthSelection || secondSelection) ? selectionMotion : nil)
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
            if var resolved = resolveLayer(layer) {
                if fifthTitle != nil, let shift = layer.generatorPositionOffset {
                    resolved.generatorOffset = CGPoint(x:CGFloat(shift.x),y:CGFloat(shift.y))
                }
                rendered.append(resolved)
            }
        }
        let barControls = machine.soundmodeBarControls
        for bar in barControls where bar.knob != nil || secondTitle || fifthTitle != nil ||
                (firstTitle && current == ScriptMachine.firstMusicPage) {
            do {
                if bar.knob == nil {
                    rendered.append(contentsOf: try musicBarLayers(bar))
                } else {
                    rendered.append(contentsOf: try configurationBarLayers(bar))
                }
            } catch {
                unavailableLayers.append("设置滑杆 · \(bar.callbackName) · \(error)")
            }
        }
        if !isSystemLoadFrame, isTitleExitWait, let remaining = machine.clickWaitRemaining,
           let black = Self.blackPixel,
           !titleExitLayers.isEmpty {
            let opacity = secondTitle ? UInt8(clamping: (2500 - Int(remaining)) * 255 / 2000)
                : UInt8(clamping: (1100 - Int(remaining)) * 255 / 1000)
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
                let slots = layer.boundTextureLocations.keys.sorted().map {
                    "\($0)=\(layer.boundTextureLocations[$0]?.sourceFile ?? "-")"
                }.joined(separator: ",")
                let messageAlpha = layer.resource.sourceSHA256 == Self.centerTextDigest
                    ? " centerTextMask=\(centerTextMasks[layer.id] != nil) messageSurfaceAlpha=\(fullTextAlphas[layer.id].map(String.init) ?? (centerTextMasks[layer.id] == nil ? "unsupported" : "masked"))" : ""
                return "id=\(layer.id) resource=\(layer.resource.sourceFile)#\(layer.resource.sourceSHA256) offset=\(layer.resource.byteOffset) length=\(layer.resource.byteLength) load=\(loadLocation) member=\(member) origin=\(layer.x),\(layer.y) priority=\(layer.priority) opacity=\(layer.opacity) scale=\(layer.scaleXPercent),\(layer.scaleYPercent) alignment=\(layer.alignmentXPercent),\(layer.alignmentYPercent) motionTicks=\(motionTicks) sampledTypes=\(sampledTypes) noActiveDraw=\(noActiveDraw) motionAdvancing=\(layer.motionIsAdvancing) unapplied=\(layer.unappliedTransform) raster=\(raster) bounds=\(bounds.origin.x),\(bounds.origin.y),\(bounds.width),\(bounds.height) boundRaster=\(boundRaster) drawnOpacity=\(visual?.opacity ?? 0)\(messageAlpha) textures=[\(slots)]"
            }
            : []
        var scrollbar: ScriptMachine.DialogueLogScrollbar?
        if isSystemLoadFrame, let bar = machine.dialogueLogScrollbar {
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
            $0.priority == 3010 && (fifthTitle?.displayRecipePath($0.resource) ?? $0.resource.sourceFile).lowercased().contains("/avg/uppermenu/")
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
            $0.priority == 1550 && (fifthTitle?.displayRecipePath($0.resource) ?? $0.resource.sourceFile).lowercased().contains("/avg/window/") &&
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
            case "@@!extra", "@@!album_mode": labels[handle] = "相册"
            case "@@!config": labels[handle] = "设置"
            case "@@!quit": labels[handle] = "退出"
            case "@@!albummode", "@@!album": labels[handle] = "CG 鉴赏"
            case "@@!memorymode", "@@!replay": labels[handle] = "回想"
            case "@@!soundmode": labels[handle] = "音乐鉴赏"
            case "@@!sound" where firstTitle: labels[handle] = "音乐鉴赏"
            case "@@!back_title" where firstTitle: labels[handle] = "返回"
            case "@@!back": labels[handle] = "返回"
            default: break
            }
        }
        if FirstLocalLaunch.isChecking, firstTitle, !titleButtons.isEmpty {
            let entries = layers.compactMap { layer -> String? in
                guard let index = titleButtons[layer.id] else { return nil }
                return "\(index)/\(layer.selectedMember ?? -1)/\(layer.motionElapsedTicks ?? -1)/\(layer.opacity)"
            }
            writeDisplayConfigurationTrace("player_first_menu_buttons=\(entries.sorted().joined(separator: ","))")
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
        var buttonSounds: [UInt64: [Int32: PlayerButtonAudio]] = [:]
        let hoverableLayers = rendered.filter { $0.hoverImage != nil }.map(\.id)
        var stopCallbackButtons = (firstTitle || secondTitle || fifthTitle != nil) && machine.isWaitingForLoadConfirmation
            ? [:] : machine.stopCallbackButtons
        let firstCollections = firstTitle && (firstAlbum || current == ScriptMachine.firstReplayPage ||
                                                current == ScriptMachine.firstMusicPage)
        if firstCollections || secondTitle || fifthTitle != nil, !machine.isWaitingForLoadConfirmation, !isSystemLoadFrame,
           let script = machine.playbackStatus.currentLocation?.sourceFile.lowercased(),
           ["/script/memorymode/", "/script/replaymode/", "/script/albummode/", "/script/soundmode/"].contains(where: script.contains) {
            // Index-only callback tables carry their array and row in the
            // input record. Keep their real handles, including locked cells.
            for (handle, binding) in machine.stopCallbackUserInputButtons
                where ["thumbutton", "soundbutton", "pagebutton", "viewbutton"].contains(binding.array) {
                if stopCallbackButtons[handle] == nil { stopCallbackButtons[handle] = binding }
            }
        }
        for handle in Set(choiceButtons.keys).union(titleButtons.keys).union(stopCallbackButtons.keys)
            .union(systemTaskMenuButtons).union(machine.loadConfirmationButtons.keys).union(hoverableLayers) {
            let sounds = [Int32(0), 1].reduce(into: [Int32: PlayerButtonAudio]()) { sounds, slot in
                guard let source = machine.buttonSound(handle, slot: slot) else { return }
                let bus = fifthTitle != nil || secondTitle ? try? machine.researchButtonSound(handle, slot: slot) : nil
                sounds[slot] = PlayerButtonAudio(source: source, gain: Float(bus?.categoryGain ?? 256) / 256)
            }
            if !sounds.isEmpty { buttonSounds[handle] = sounds }
        }
        let channelMix: [UInt64: Int32]
        do { channelMix = fifthTitle != nil || secondTitle ? try machine.soundCategoryGains() : [:] }
        catch {
            channelMix = Dictionary(uniqueKeysWithValues: machine.activeSoundChannels.map { ($0, 0) })
            unavailableLayers.append("声道音量无法确认 · \(error)")
        }
        let channelFilter: FifthAudioFilter = fifthTitle != nil || secondTitle
            ? .current(in: machine, channel: machine.soundPlaybackChannel) : .dry
        let choiceText = Dictionary(uniqueKeysWithValues: visibleChoiceButtons.values.compactMap { index in
            machine.storyChoiceText(index).map { (index, $0) }
        })
        let choiceTextSizes = visibleChoiceButtons.keys.reduce(into: [UInt64: CGSize]()) { sizes, handle in
            if let size = machine.storyChoiceTextSize(handle) {
                sizes[handle] = CGSize(width: CGFloat(size.width), height: CGFloat(size.height))
            }
        }
        if let sound = firstSceneAudio, !isSystemLoadFrame,
           !machine.theoraObjectSnapshots.contains(where: { $0.id == sound.handle && $0.playing }) {
            firstSceneAudio = nil
        }
        // The music rooms ask for the cursor after issuing a fade.
        // The host applies mixer changes only on a published frame.
        let queryingCursor = (secondTitle || (firstTitle && current == ScriptMachine.firstMusicPage)) &&
            (machine.phase == .waitingForSoundPosition || machine.phase == .waitingForSoundSeek)
        return PlayerState(first: firstTitle, firstChinese: firstTranslation != nil,
                           second: secondTitle, secondChinese: secondTitle && chinese != nil,
                           firstMenuKeys: firstTitle ? machine.firstMenuKeys : nil,
                           firstAlbumViewer: firstTitle && machine.isFirstAlbumViewer,
                           canHideFirstWindow: firstTitle && !isSystemLoadFrame && machine.firstCanHideWindow,
                           canOpenFirstConfig: firstTitle && !isSystemLoadFrame && machine.firstCanOpenConfiguration,
                           sceneAudio:firstSceneAudio, fifth: fifthTitle != nil, fifthFont: selectedFont, reducedResolution: reducedResolution,
                           camera: camera, textInput: machine.textInputRequest,
                           playbackIdentity: playbackIdentity, cutinSource: cutinSource, cutin: cutin, status: machine.playbackStatus, buttonSounds: buttonSounds,
                           channelMix: channelMix, channelFilter: channelFilter, choiceButtons: choiceButtons, visibleChoiceButtons: visibleChoiceButtons, choiceText: choiceText, choiceTextSizes: choiceTextSizes,
                           choiceTextStyles: visibleChoiceButtons.keys.reduce(into: [:]) { $0[$1] = machine.storyChoiceTextStyle($1) },
                           waitingForChoice: machine.isWaitingForStoryChoice,
                           secondCanAdvance: secondTitle && !isSystemLoadFrame && machine.isResearchMessageAutoWait &&
                                !machine.isDialogueWindowHidden && !machine.isWaitingForLoadConfirmation,
                           secondOnlyRead: secondTitle && (try? machine.value(named:"#SkipMode").integer) == 1,
                           secondAutoAvailable: secondTitle && machine.researchWindowAutoButton != nil,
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
                           isWaitingForFirstDefaultsConfirmation: firstTitle && isSystemLoadFrame &&
                                isConfigurationTask && machine.isWaitingForLoadConfirmation,
                           titleQuitCompleted: titleQuitCompleted,
                           titleQuitCleanupIssue: titleQuitCleanupIssue,
                           displayConfigurationHostRequest: machine.displayConfigurationHostRequest,
                           isWaitingForSaveDeletionConfirmation: isSystemLoadFrame && machine.isWaitingForSaveDeletionConfirmation,
                           visibleSaveThumbnails: visibleSaveThumbnails, loadMenuButtons: loadMenuButtons, saveMenuButtons: saveMenuButtons,
                           dialogueLogButtons: machine.dialogueLogButtons, isDialogueLogFrame: machine.isWaitingInDialogueLog,
                           dialogueLogScrollbar: scrollbar,
                           canOpenDialogueLog: !isSystemLoadFrame && machine.canDispatchDialogueLogShortcut(keyCode: Self.dialogueLogKey),
                           systemTaskSlotAccessibilityLabels: machine.isWaitingForLoadConfirmation
                                ? [:] : machine.systemTaskSlotAccessibilityLabels,
                           saveWriteWarning: saveWriteWarning,
                           loadCancelButton: fileMenuButtons.sorted().first(where: machine.isLoadMenuCancelButton),
                           loadPageIndices: fileMenuButtons.reduce(into: [:]) { $0[$1] = machine.loadPageIndex($1) },
                           loadPageButtonPoints: loadPageButtonPoints,
                           checkedLoadPageButtons: Set(fileMenuButtons.filter(machine.isLoadPageChecked)),
                           titleButtons: titleButtons, stopCallbackButtons: stopCallbackButtons,
                           soundmodeBarControls: firstTitle && machine.isWaitingForLoadConfirmation ? [] : barControls,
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
                           canDispatchQuickSave: machine.canDispatchQuickSave,
                           canDispatchQuickLoad: machine.canDispatchQuickLoad,
                           hasQuickSlot: machine.registeredSaveSlotSHA256(named: "SelectSaveData.svd") != nil,
                           soundChannel: machine.soundPlaybackChannel,
                           soundSource: machine.soundPlaybackRequest,
                           soundPreservesPosition: machine.soundPlaybackPreservesPosition,
                           soundRepeatCount: machine.soundPlaybackRepeatCount, soundInitialVolume: machine.soundPlaybackInitialVolume, activeSoundChannels: machine.activeSoundChannels,
                           immediateSoundVolumes: machine.immediateSoundVolumes,
                           soundVolumeChanges: queryingCursor ? [:] : machine.takeSoundVolumeChanges(),
                           immediateSoundPans: machine.immediateSoundPans,
                           soundPanChanges: queryingCursor ? [:] : machine.takeSoundPanChanges(),
                           soundSeeks: queryingCursor ? [:] : machine.takeActiveSoundSeeks(),
                           soundSeekSeconds: queryingCursor ? [:] : machine.takeActiveSoundSeekSeconds(),
                           audioCacheHits: audioCacheHits, audioConversions: audioConversions)
    }

    private func musicBarLayers(_ bar: ScriptMachine.SoundmodeBarControl) throws -> [PlayerLayer] {
        guard bar.maximum > 0, (0...bar.maximum).contains(bar.value), let progress = bar.progress,
              SoundmodeBarPointerCandidate.supports(callback: bar.callbackName,
                trackSHA256: bar.track.sourceSHA256, trackSize: bar.trackSize),
              let trackRef = recipe.embeddedTexture(bar.track, slot: 0),
              let progressRef = recipe.embeddedTexture(progress, slot: 0) else {
            throw ResourceError.rejected("fifth_music_bar_profile")
        }
        let track = try staticRaster(trackRef.location, selectedMember: nil).image
        let fill = try staticRaster(progressRef.location, selectedMember: nil).image
        let seek = bar.callbackName == "@@!seek"
        guard track.width == Int(bar.trackSize.x), track.height == 32,
              fill.width == (seek ? 400 : 192), fill.height == 16 else {
            throw ResourceError.rejected("fifth_music_bar_dimensions")
        }
        func make(_ id: UInt64, _ image: CGImage, dx: Int32, dy: Int32, z: Int32) -> PlayerLayer {
            PlayerLayer(id: id, image: image, hoverImage: nil, x: bar.origin.x + dx, y: bar.origin.y + dy,
                priority: bar.priority + z, opacity: bar.locked ? 120 : 255, scaleXPercent: 100, scaleYPercent: 100,
                alignmentXPercent: 0, alignmentYPercent: 0, usesVolumeButtonOffsets: false, isWindowControl: false)
        }
        var layers = [make(bar.handle, track, dx: seek ? 0 : -6, dy: seek ? -6 : -8, z: 0)]
        let count = Int((Double(fill.width) * Double(bar.value) / Double(bar.maximum)).rounded(.toNearestOrEven))
        if count > 0, let part = fill.cropping(to: CGRect(x: 0, y: 0, width: count, height: fill.height)) {
            layers.append(make(UInt64.max / 2 + bar.handle, part, dx: seek ? 0 : 2, dy: seek ? 2 : 0, z: 1))
        }
        return layers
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
        var origin = bar.origin
        if firstTitle || fifthTitle != nil || secondTitle {
            // Placement stores the start of the visible rail.
            // Its texture also contains transparent margins and a shadow.
            guard track.width == Int(bar.trackSize.x), track.height == Int(bar.trackSize.y),
                  thumb.width == 32, thumb.height == 32,
                  let key = recipe.motionKeys(bar.track,selectedMember:0,time:0)?.first(where: {
                      $0.type == 4 && $0.texture_numbers?.first == 0
                  }), key.literalAnchorRatio?.x == 0, key.literalAnchorRatio?.y == 0,
                  let shift = recipe.axisAlignedState([key]), shift.scaleX == 1, shift.scaleY == 1,
                  let dx = Int32(exactly:shift.x), let dy = Int32(exactly:shift.y),
                  dx == (firstTitle ? (bar.trackSize.x == 480 ? -8 : -6) : (bar.trackSize.x == 480 ? -10 : -8)),
                  dy == ((firstTitle || secondTitle) && bar.trackSize.x == 256 ? -10 : -11) else {
                throw ResourceError.rejected("control_track_geometry")
            }
            origin = SIMD2(Int32(clamping:Int64(origin.x)+Int64(dx)), Int32(clamping:Int64(origin.y)+Int64(dy)))
        }
        let offset = Int32((Double(bar.trackSize.x - 32) * Double(bar.value) / Double(bar.maximum))
            .rounded(.toNearestOrEven))
        func layer(_ id: UInt64, _ image: CGImage, x: Int32, priority: Int32) -> PlayerLayer {
            PlayerLayer(id: id, image: image, hoverImage: nil, x: x, y: origin.y,
                        priority: priority, opacity: 255, scaleXPercent: 100, scaleYPercent: 100,
                        alignmentXPercent: 0, alignmentYPercent: 0, usesVolumeButtonOffsets: false,
                        isWindowControl: false)
        }
        return [layer(bar.handle, track, x:origin.x, priority:bar.priority),
                layer(UInt64.max / 2 + bar.handle, thumb, x:Int32(clamping:Int64(origin.x) + Int64(offset)),
                      priority:bar.priority + 1)]
    }

    private func dialogueLogScrollbarLayers(_ bar: ScriptMachine.DialogueLogScrollbar) throws -> [PlayerLayer] {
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
        if firstTitle && bar.track.sourceSHA256 == ScriptMachine.firstLogTrack {
            return try [
                layer(UInt64.max - 4, raster(bar.track, slot: 0), x: bar.x - 8, y: bar.y - 6, priority: bar.priority),
                layer(PlayerLayer.logScrollbarThumbID, raster(bar.knob, slot: 0), x: knobX - 4,
                      y: bar.y + bar.knobOffset - 9, priority: bar.priority + 10, alpha: bar.locked ? 110 : 255)
            ]
        }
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
              !layer.unappliedTransform,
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
              layer.filterOverrides.isEmpty, let time = layer.motionElapsedTicks,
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

    private func boundMovieLayer(_ binding: FifthMotionVideo, layer: ScriptMachine.StaticImageLayer,
                                 frame: CGImage) throws -> PlayerLayer? {
        let draws = try binding.display(frame,layer:layer)
        if draws.isEmpty { return nil }
        return PlayerLayer(id:layer.id,image:frame,hoverImage:nil,x:layer.x,y:layer.y,priority:layer.priority,
            opacity:layer.opacity,scaleXPercent:100,scaleYPercent:100,fifthDraws:draws,
            alignmentXPercent:0,alignmentYPercent:0,usesVolumeButtonOffsets:false,isWindowControl:false)
    }

    private var hasActiveBoundMotion: Bool {
        if fifthTitle != nil, let camera = try? machine.sampleFifthTitleCameraForDrawing(),
           camera.elapsed < camera.duration || (1...254).contains(camera.colorAlpha) { return true }
        if let motion = machine.dialogueWindowMotion, motion.advancing,
           motion.closing || motion.ticks < 250 { return true }
        let layers = machine.staticImageLayers
        let otherEndpoints: [Int32: Int32] = [4: .max, 16: .max, 26: 400]
        return layers.contains { layer in
            if firstTitle && layer.isTheoraResource && layer.motionIsAdvancing { return true }
            if firstTitle, layer.motionIsAdvancing,
               let duration = FirstTitleSurface(rawValue: layer.resource.sourceSHA256)?.sampleDuration,
               (layer.motionElapsedTicks ?? .max) < duration { return true }
            if firstTitle, layer.motionIsAdvancing, (layer.motionElapsedTicks ?? .max) < 1000,
               FirstTitleSurface.portraits.contains(layer.resource.sourceSHA256) { return true }
            if layer.motionIsAdvancing, isTitleSceneMotion(layer) { return true }
            if secondTitle, layer.motionIsAdvancing, secondEffectApplies(layer) || ScriptImageRecipe.isSecondTimedLayer(layer) ||
                layer.resource.sourceSHA256 == FifthInterlude.secondSHA { return true }
            if fifthTitle != nil || secondTitle, layer.motionIsAdvancing, ChoiceGroupMotion(layer, second: secondTitle) != nil,
               (layer.motionElapsedTicks ?? .max) < 200 { return true }
            if fifthTitle != nil, layer.motionIsAdvancing, let effect = FifthEffect(layer),
               effect != .bars { return true }
            if fifthTitle != nil, layer.resource.sourceSHA256 == Self.fifthPortraitDigest,
               layer.motionIsAdvancing, layer.selectedMember != 0 { return true }
            if layer.resource.sourceSHA256 == Self.dialogueFrameDigest {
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
            if layer.motionIsAdvancing, sampleWhiteFlash(layer) != nil { return true }
            if layer.motionIsAdvancing, let source = activeSceneVideos[layer.id], source == sceneSource(layer),
               sceneVideos[source] != nil, sceneVideoFailures[source] == nil { return true }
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

    private var preparingButterflies: Task<SceneVideo, Error>?
    private var fifthVideo: SceneVideo?
    private var fifthVideoIssue: String?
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
        if secondTitle {
            return location.sourceSHA256 == SecondTitleProfile.titleSHA256 && location.lineNumber == 24
        }
        if fifthTitle != nil, location.sourceSHA256 == FifthTitleScene.script {
            return [27, 32].contains(location.lineNumber)
        }
        return location.sourceFile == "data8.pack/script/title/main.s" &&
            location.sourceSHA256 == "affc85eb52bd090afa48af71c74910eb4bf11f13ac8123de3957a5dc2c3e141c" &&
            location.lineNumber == 26
    }

    private var isTitleExitWait: Bool {
        guard let location = machine.playbackStatus.currentLocation else { return false }
        if secondTitle {
            return location.sourceSHA256 == SecondTitleProfile.titleSHA256 && location.lineNumber == 64
        }
        if fifthTitle != nil, location.sourceSHA256 == FifthTitleScene.script {
            return [91].contains(location.lineNumber)
        }
        return location.sourceFile == "data8.pack/script/title/main.s" &&
            location.sourceSHA256 == "affc85eb52bd090afa48af71c74910eb4bf11f13ac8123de3957a5dc2c3e141c" &&
            location.lineNumber == 76
    }

    private func prepareTitleExit() {
        guard !accelerated, !machine.titleButtons.isEmpty else { return }
        // The start handler clears the title objects before its 1000 ms fade.
        // Keep the outgoing surfaces available until that fade has finished.
        titleExitLayers = snapshot().layers
        openingPresentationPending = !secondTitle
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

    private static let secondScreenEffect = "2f1b5f23d5addc9e3443d6d6cff8aa7f46b7755d4ea06ba6355f4ba1cc90d6f5"
    private func secondEffectApplies(_ layer: ScriptMachine.StaticImageLayer) -> Bool {
        let ref = layer.resource
        return secondTitle && ref.byteOffset == 0 && ref.sourceSHA256 == ref.rangeSHA256 &&
            ((ref.sourceSHA256 == Self.secondScreenEffect && ref.byteLength == 67_338) ||
             (ref.sourceSHA256 == Self.whiteFlashDigest && ref.byteLength == 766))
    }

    private func secondEffect(_ layer: ScriptMachine.StaticImageLayer) throws -> PlayerLayer? {
        let source = layer.resource
        guard secondEffectApplies(layer), let member = layer.selectedMember, let time = layer.motionElapsedTicks,
              let keys = recipe.motionKeys(source,selectedMember:member,time:time),
              layer.filterOverrides.isEmpty, !layer.unappliedTransform else {
            throw ResourceError.rejected("second_effect_binding")
        }
        let sx = CGFloat(layer.scaleXPercent) / 100
        let sy = CGFloat(layer.scaleYPercent) / 100
        let left = CGFloat(layer.x) - CGFloat(layer.alignmentXPercent) * 12.8 * sx
        let top = CGFloat(layer.y) - CGFloat(layer.alignmentYPercent) * 7.2 * sy
        let host = CGAffineTransform(translationX:left,y:top).scaledBy(x:sx,y:sy)
        var commands = [(Int32,FifthDraw)]()
        var stack = [ScriptImageRecipe.MotionKey]()
        for key in keys {
            let z = key.transform_fields?["0xa8"] ?? 0
            switch key.type {
            case 0: continue
            case 15: stack.removeAll(keepingCapacity:true)
            case 16: stack.append(key)
            case 17: _ = stack.popLast()
            case 4:
                if recipe.isEmptyFlashTexture(key,layer:layer) { continue }
                guard key.texture_numbers?.first == 0,
                      let texture = layer.boundTextureLocations[0] ?? layer.boundRasterPreview ??
                          recipe.embeddedTexture(source,slot:0)?.location,
                      let alpha = recipe.composedOpacity(texture:key,states:stack),
                      let modes = recipe.composedRasterModes(texture:key,states:stack),
                      [1,3,4,5].contains(modes.blend) else {
                    throw ResourceError.rejected("second_effect_texture")
                }
                let image = try staticRaster(texture,selectedMember:nil).image
                let size = CGSize(width:image.width,height:image.height)
                guard let raw = recipe.fullTextureRectangle(key,size:size,host:.identity),
                      let box = recipe.applyingAxisAlignedState(stack,to:raw,target:CGSize(width:1280,height:720)) else {
                    throw ResourceError.rejected("second_effect_geometry")
                }
                commands.append((z,.init(image:image,rect:box.applying(host),alpha:alpha,
                    blend:modes.blend,sampling:Int32(modes.sampling))))
            case 1:
                guard let alpha = recipe.composedOpacity(texture:key,states:stack),
                      key.transform_fields?["0x90"] == 0x10000107,
                      key.transform_fields?["0x94"] == 0x10000108 else {
                    throw ResourceError.rejected("second_effect_solid")
                }
                let rect = CGRect(x:0,y:0,width:1280,height:720).applying(host)
                if source.sourceSHA256 == Self.whiteFlashDigest, let pixel = Self.whitePixel,
                   recipe.whiteFlashPreview(key,container:source) != nil {
                    commands.append((z,.init(image:pixel,rect:rect,alpha:alpha,blend:3)))
                } else if source.sourceSHA256 == Self.secondScreenEffect && member == 10 {
                    // The second-title flash has black and white end colors.
                    let pixel = try SecondLocalLaunch.image((0..<256).map { row in
                        [SIMD4<UInt8>(UInt8(row),UInt8(row),UInt8(row),255)]
                    })
                    commands.append((z,.init(image:pixel,rect:rect,alpha:alpha,blend:4)))
                } else { throw ResourceError.rejected("second_effect_style") }
            default: throw ResourceError.rejected("second_effect_key")
            }
        }
        let draws = commands.sorted { $0.0 < $1.0 }.map { $0.1 }
        guard let first = draws.first else { return nil }
        return PlayerLayer(id:layer.id,image:first.image,hoverImage:nil,x:layer.x,y:layer.y,
            priority:layer.priority,opacity:layer.opacity,scaleXPercent:100,scaleYPercent:100,
            fifthDraws:draws,alignmentXPercent:0,alignmentYPercent:0,
            usesVolumeButtonOffsets:false,isWindowControl:false,isSecondMotion:true)
    }

    private let secondInterlude = FifthInterlude()
    private var observedInterlude = Set<Int32>()

    private func secondInterfaceLayer(_ layer: ScriptMachine.StaticImageLayer) throws -> PlayerLayer? {
        let ref = layer.resource
        if secondEffectApplies(layer) { return try secondEffect(layer) }
        if ref.sourceSHA256 == FifthInterlude.secondSHA {
            let draws = try secondInterlude.secondDraws(layer,recipe:recipe,
                texture:{ try fifthTexture(ref,$0) },raster:{ try staticRaster($0,selectedMember:nil).image })
            guard let first = draws.first else { return nil }
            if SecondLocalLaunch.checking, let time = layer.motionElapsedTicks,
               observedInterlude.insert(time / 500).inserted {
                let count = draws.filter { $0.blend == 5 }.count
                FileHandle.standardError.write(Data("second_interlude time=\(time) draws=\(draws.count) film=\(count)\n".utf8))
            }
            return PlayerLayer(id:layer.id, image:first.image, hoverImage:nil, x:layer.x, y:layer.y,
                priority:layer.priority,opacity:layer.opacity,scaleXPercent:100,scaleYPercent:100,fifthDraws:draws,
                alignmentXPercent:0,alignmentYPercent:0,usesVolumeButtonOffsets:false,isWindowControl:false)
        }
        if ref.sourceSHA256 == SecondLocalLaunch.caution {
            guard layer.selectedMember == 0, let time = layer.motionElapsedTicks, layer.x == 0, layer.y == 0,
                  let sprite = recipe.embeddedTexture(ref, slot:0), sprite.size == CGSize(width:1280,height:720) else {
                throw ResourceError.rejected("second_caution_binding")
            }
            guard time < 4000 else { return nil }
            let image = try staticRaster(sprite.location, selectedMember:nil).image
            return PlayerLayer(id:layer.id, image:image, hoverImage:nil, x:0,y:0, priority:layer.priority,
                opacity:layer.opacity,scaleXPercent:100,scaleYPercent:100,alignmentXPercent:0,alignmentYPercent:0,
                usesVolumeButtonOffsets:false,isWindowControl:false)
        }
        let title = ref.sourceSHA256 == SecondLocalLaunch.titleButton
        let portrait = ref.sourceSHA256 == SecondLocalLaunch.portrait
        if portrait && recipe.isUnusedSecondPortrait(layer) { return nil }
        let disabled = title && layer.researchButtonLocked == true
        let member = disabled ? Int32(6) : (layer.selectedMember ?? 0)
        let time = layer.motionElapsedTicks ?? 0
        let sample = portrait ? time : min(time,ref.sourceSHA256 == SecondLocalLaunch.dialogFrame ? 250 : 500)
        guard let keys = recipe.motionKeys(ref, selectedMember: member, time: sample),
              let scoped = recipe.scopedTextureKeys(keys.filter { $0.type != 6 }) else {
            throw ResourceError.rejected("second_interface_timeline")
        }
        guard !scoped.isEmpty else { return nil }
        guard scoped.count == 1, let draw = scoped.first,
              draw.texture.texture_numbers?.first == 0, draw.texture.source_areas?.first == [0,0,0,0],
              let transform = recipe.axisAlignedState(draw.states + [draw.texture]),
              let alpha = recipe.composedOpacity(texture: draw.texture, states: draw.states),
              let modes = recipe.composedRasterModes(texture: draw.texture, states: draw.states),
              modes.blend == 1, let anchor = draw.texture.literalAnchorRatio,
              !layer.unappliedTransform || (layer.fractionalScalePercent != nil &&
                  layer.unappliedTransformReasons == ["placement_scale_transition"]) else {
            throw ResourceError.rejected("second_interface_transform")
        }
        let bound = layer.boundTextureLocations[0] ?? layer.boundRasterPreview
        guard let origin = bound ?? recipe.embeddedTexture(ref,slot:0)?.location, !title || bound != nil else {
            throw ResourceError.rejected("second_interface_texture")
        }
        let image = try staticRaster(origin,selectedMember:nil).image
        let sx = Double(layer.fractionalScalePercent?.x ?? Float(layer.scaleXPercent))
        let sy = Double(layer.fractionalScalePercent?.y ?? Float(layer.scaleYPercent))
        var hover: CGImage?
        var mark: CGImage?
        if title && !disabled {
            guard let lit = layer.boundTextureLocations[1], let flower = recipe.embeddedTexture(ref,slot:2) else {
                throw ResourceError.rejected("second_title_hover")
            }
            hover = try staticRaster(lit, selectedMember:nil).image
            mark = try staticRaster(flower.location, selectedMember:nil).image
        }
        return PlayerLayer(id: layer.id, image: image, hoverImage: hover, x: layer.x, y: layer.y,
            priority: layer.priority, opacity: UInt8(clamping: Int(layer.opacity) * Int(alpha) / 255),
            scaleXPercent: layer.scaleXPercent, scaleYPercent: layer.scaleYPercent,
            motionOffset: CGPoint(x:transform.x*sx/100,y:transform.y*sy/100),
            sampledScale: SIMD2(Float(transform.scaleX*sx),Float(transform.scaleY*sy)),
            alignmentXPercent: Int32((anchor.x * 100).rounded()), alignmentYPercent: Int32((anchor.y * 100).rounded()),
            textureFilter:Int32(modes.sampling), usesVolumeButtonOffsets:false, isWindowControl:false,
            isSecondMotion:portrait, secondTitleButton:title, titleHoverMark:mark)
    }

    private var secondSceneSources: [ScriptLocation:Data] = [:]
    private func secondStoryLayer(_ layer: ScriptMachine.StaticImageLayer) throws -> PlayerLayer? {
        let bytes: Data
        if let cached = secondSceneSources[layer.resource] { bytes = cached }
        else {
            bytes = try rasterPayload(layer.resource)
            if secondSceneSources.count < 4 { secondSceneSources[layer.resource] = bytes }
        }
        guard let sample = try recipe.secondPresentation(layer, data: bytes, table: machine.particleRandomTable())
            else { return nil }
        return PlayerLayer(id: layer.id, image: try SecondLocalLaunch.image(sample.pixels), hoverImage: nil,
            x: sample.x, y: sample.y, priority: layer.priority, opacity: 255, scaleXPercent: 100, scaleYPercent: 100,
            alignmentXPercent: 0, alignmentYPercent: 0, usesVolumeButtonOffsets: false, isWindowControl: false,
            isScreenParticleOverlay: sample.screen, isSecondMotion: true)
    }

    private func isTitleSceneMotion(_ layer: ScriptMachine.StaticImageLayer) -> Bool {
        if secondTitle { return ScriptImageRecipe.isSecondTitleBackdrop(layer.resource) }
        if fifthTitle != nil { return layer.resource.sourceSHA256 == FifthTitleScene.background }
        return layer.resource.sourceSHA256 == "e3ef4e84d81ebcb0b3d2c3e9773146d034111937c9f3a66d4a8fbe1533eaf4bc" &&
            layer.selectedMember == 0 && layer.x == 0 && layer.y == 0 &&
            layer.opacity == 255 && layer.scaleXPercent == 100 && layer.scaleYPercent == 100 &&
            recipe.hasDirectNestedMotion(layer.resource)
    }

    private func titleSceneFrame(_ layer: ScriptMachine.StaticImageLayer) throws -> PlayerLayer? {
        guard let elapsed = layer.motionElapsedTicks else { return nil }
        if fifthTitle != nil, layer.resource.sourceSHA256 == FifthTitleScene.background {
            let tick = Int32(Int64(elapsed) * 30 / 1000)
            if let sample = titleSceneSample, sample.id == layer.id, sample.tick == tick { return sample.frame }
            let image = try FifthTitleScene.compose(at: elapsed, overlay: fifthVideo?.lastImage) { name in
                try fifthTexture(layer.resource, name)
            }
            let frame = PlayerLayer(id: layer.id, image: image, hoverImage: nil, x: layer.x, y: layer.y,
                priority: layer.priority, opacity: layer.opacity, scaleXPercent: layer.scaleXPercent,
                scaleYPercent: layer.scaleYPercent, alignmentXPercent: 0, alignmentYPercent: 0,
                usesVolumeButtonOffsets: false, isWindowControl: false, titleSceneTick: elapsed)
            titleSceneSample = (layer.id, tick, frame)
            return frame
        }
        let tick = elapsed / (secondTitle ? 33 : Self.titleFrameInterval)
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
        if secondTitle {
            let canvas = try recipe.secondTitleBackdrop(layer, data: payload,
                table: machine.particleRandomTable(), cache: titleTexturePixels, localization:chinese)
            let frame = PlayerLayer(id: layer.id, image: try SecondLocalLaunch.image(canvas), hoverImage: nil,
                x: 0, y: 0, priority: layer.priority, opacity: 255, scaleXPercent: 100, scaleYPercent: 100,
                alignmentXPercent: 0, alignmentYPercent: 0, usesVolumeButtonOffsets: false, isWindowControl: false,
                titleSceneTick: elapsed)
            titleSceneSample = (layer.id, tick, frame)
            return frame
        }
        let renderStart = trace ? ProcessInfo.processInfo.systemUptime : 0
        let image = try recipe.particleOverlay(layer, data: payload,
            screen: true, particleTable: machine.particleRandomTable,
            textureCache: titleTexturePixels) { preview in
            if trace {
                let summary = preview.children.map {
                    "\($0.slot):\($0.compositedDrawKeyOffsets):\($0.unresolvedReasons)"
                }.joined(separator: " ")
                FileHandle.standardError.write(Data(
                    "player_title_scene tick=\(elapsed) complete=\(preview.isComplete) coverage=\(preview.hasCoverage) \(summary)\n".utf8))
            }
            guard preview.isComplete else { throw ResourceError.rejected("title_scene_motion_incomplete") }
        }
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

    private func sampleFifthMovie(_ layer: ScriptMachine.StaticImageLayer) async {
        guard fifthVideoIssue == nil, let ticks = layer.motionElapsedTicks else { return }
        do {
            if fifthVideo == nil && preparingButterflies == nil {
                guard let range = try recipe.member(layer.resource, FifthTitleScene.film) else {
                    throw ResourceError.rejected("fifth_title_movie_missing")
                }
                let resource = layer.resource, directory = assets, decoder = ffmpeg
                preparingButterflies = Task.detached(priority: .utility) {
                    let original = try FifthSceneStream(resource,assets:directory,ffmpeg:decoder,embedded:range)
                    var video = SceneVideo(movie:nil,asset:nil,frames:original.frames,original:original)
                    _ = try await video.frame(at:0)
                    return video
                }
            }
            guard ticks >= 9000 else { return }
            if let pending = preparingButterflies {
                fifthVideo = try await pending.value
                preparingButterflies = nil
                FifthRoute.record("titleVideo",["source":layer.resource.sourceSHA256,
                    "frames":fifthVideo?.frames ?? 0,"mode":"theora-rgba"])
            }
            if var video = fifthVideo {
                let index = (Int64(ticks) - 9000) * 30 / 1000 % video.frames
                _ = try await video.frame(at: index)
                fifthVideo = video
            }
        } catch is CancellationError {
            return
        } catch {
            fifthVideoIssue = String(describing: error)
            FileHandle.standardError.write(Data("player_title_movie_issue=\(error)\n".utf8))
        }
    }

    private func fifthTexture(_ source: ScriptLocation, _ name: String) throws -> CGImage {
        guard let ref = try recipe.memberLocation(source, named: name) else {
            throw ResourceError.rejected("fifth_texture_not_in_profile")
        }
        return try staticRaster(ref, selectedMember: nil).image
    }

    private let fifthEffects = FifthEffectCache()
    private var recordedEffects = Set<String>()
    private var portraitAuditKeys = Set<String>()
    private func notePortraitFallback(_ layer: ScriptMachine.StaticImageLayer, member:Int32, tick:Int32) {
        let mark = String(layer.id) + "-" + String(member)
        guard portraitAuditKeys.count < 2048, portraitAuditKeys.insert(mark).inserted else { return }
        FifthRoute.record("portraitState",["id":String(layer.id),"action":member,"time":tick,
            "reason":layer.unappliedTransformReasons,"binding":layer.boundTextureLocations[0]?.rangeSHA256 ?? "",
            "filters":layer.filterOverrides.values.map { Data($0.utf8).sha256Hex },
            "scale":[layer.scaleXPercent,layer.scaleYPercent],"priority":layer.priority])
    }

    private func fifthEffectLayer(_ effect: FifthEffect, _ layer: ScriptMachine.StaticImageLayer) throws -> PlayerLayer? {
        // The bitmap filter belongs to the bound texture. A K05 switch
        // from the neutral action to action 35 retains that binding.
        let filter = effect == .portrait ? try FifthImageFilters.portrait(layer) : nil
        let draws = try fifthEffects.resolve(effect, layer:layer, recipe:recipe, assets:assets, ffmpeg:ffmpeg,
            pixel:{ $0 ? Self.whitePixel : Self.blackPixel },
            texture:{ try fifthTexture(layer.resource, $0) },
            raster:{ try staticRaster($0, selectedMember:nil, imageFilter:filter).image },
            bytes:{ try rasterPayload($0) }, table:{ try machine.particleRandomTable() },portraitFilter:filter)
        if let filter, FifthRoute.selected != nil, let binding = layer.boundTextureLocations[0] {
            let signature = "filtered-" + String(layer.id)
            if recordedEffects.insert(signature).inserted {
                FifthRoute.record("filteredAction",["source":binding.sourceSHA256,
                    "descriptor":Data(filter.utf8).sha256Hex,"member":layer.selectedMember ?? -1,
                    "time":layer.motionElapsedTicks ?? -1,"step":machine.playbackStatus.steps])
            }
        }
        if FifthRoute.selected != nil, let ticks = layer.motionElapsedTicks {
            let sample = effect == .interlude ? min(10,ticks/500) : 0
            let signature = effect.rawValue + "-" + String(layer.selectedMember ?? -1) + "-" + String(sample)
            if !draws.isEmpty, recordedEffects.insert(signature).inserted {
                FifthRoute.record("effect",["kind":String(describing:effect),"source":effect.rawValue,
                    "member":layer.selectedMember ?? -1,"time":ticks,"draws":draws.count,
                    "step":machine.playbackStatus.steps,"rects":draws.prefix(3).map {
                        [$0.rect.minX,$0.rect.minY,$0.rect.width,$0.rect.height] }])
            }
        }
        guard let first = draws.first else { return nil }
        return PlayerLayer(id:layer.id, image:first.image, hoverImage:nil, x:layer.x, y:layer.y,
            priority:layer.priority, opacity:layer.opacity, scaleXPercent:100, scaleYPercent:100, fifthDraws:draws,
            alignmentXPercent:0, alignmentYPercent:0, usesVolumeButtonOffsets:false, isWindowControl:false)
    }

    private static let fifthPortraitDigest =
        "52d65f9113d5c32e62800398ffcda3a3046a248e9c6098fa5cb583dfc86fdc11"

    // Original V11 slots keep the unused portrait objects allocated. Their
    // 444 × 379 sample texture is absent from the corresponding backgrounds,
    // including slots with several idle objects over a real bound character.
    private func isUnboundFifthPortrait(_ layer: ScriptMachine.StaticImageLayer) -> Bool {
        guard layer.resource.sourceSHA256 == Self.fifthPortraitDigest,
              layer.resource.rangeSHA256 == Self.fifthPortraitDigest, layer.selectedMember == 0,
              layer.boundTextureLocations.isEmpty, layer.boundRasterPreview == nil,
              layer.resource.byteOffset == 0, layer.resource.byteLength == 34_183,
              let sample = recipe.embeddedTexture(layer.resource,slot:0) else { return false }
        return sample.location.rangeSHA256 == "1dcb770069825256418412db3817754705a51bd23f44c97809adacb7705d793d" &&
            sample.size == CGSize(width:444,height:379) && sample.hasZeroAnchorOffset
    }

    private func fifthInterfaceLayer(_ layer: ScriptMachine.StaticImageLayer) throws -> PlayerLayer? {
        let source = layer.resource
        var x: Int32 = 0, y: Int32 = 0
        var alpha = Int(layer.opacity)
        var hover: CGImage?
        var disabled = false
        let image: CGImage
        switch source.sourceSHA256 {
        case FifthTitleScene.background:
            return try titleSceneFrame(layer)
        case Self.fifthPortraitDigest:
            guard let action = layer.selectedMember, let clock = layer.motionElapsedTicks else { return nil }
            #if TITLE05_DESKTOP
            let sampled = recipe.fifthMotionKeys(source, member:action, ticks:clock)
            #else
            let sampled = recipe.motionKeys(source, selectedMember:action, time:clock)
            #endif
            guard let keys = sampled, let entries = recipe.scopedTextureKeys(keys), entries.count == 1,
                  let entry = entries.first, entry.texture.texture_numbers?.first == 0,
                  entry.texture.literalAnchorRatio?.x == 0.5, entry.texture.literalAnchorRatio?.y == 1,
                  entry.texture.source_areas?.first == [0, 0, 0, 0],
                  let transform = recipe.axisAlignedState(entry.states + [entry.texture]),
                  let opacity = recipe.composedOpacity(texture: entry.texture, states: entry.states),
                  let modes = recipe.composedRasterModes(texture: entry.texture, states: entry.states),
                  modes.blend == 1,
                  !layer.unappliedTransform || (layer.fractionalScalePercent != nil &&
                    layer.unappliedTransformReasons == ["placement_scale_transition"]) else { return nil }
            guard let ref = layer.boundTextureLocations[0] ?? layer.boundRasterPreview else { return nil }
            let filter = try FifthImageFilters.portrait(layer)
            image = try staticRaster(ref, selectedMember: nil, imageFilter:filter).image
            let sx = layer.fractionalScalePercent.map { Double($0.x) } ?? Double(layer.scaleXPercent)
            let sy = layer.fractionalScalePercent.map { Double($0.y) } ?? Double(layer.scaleYPercent)
            guard let scaleX = Int32(exactly: (sx * transform.scaleX).rounded()),
                  let scaleY = Int32(exactly: (sy * transform.scaleY).rounded()) else { return nil }
            return PlayerLayer(id: layer.id, image: image, hoverImage: nil, x: layer.x, y: layer.y,
                priority: layer.priority, opacity: UInt8(clamping: (alpha * Int(opacity) + 127) / 255),
                scaleXPercent: scaleX, scaleYPercent: scaleY,
                motionOffset: CGPoint(x: transform.x * sx / 100, y: transform.y * sy / 100),
                sampledScale: SIMD2(Float(sx * transform.scaleX), Float(sy * transform.scaleY)), isSampledPortrait: true,
                alignmentXPercent: 50, alignmentYPercent: 100, textureFilter: Int32(modes.sampling),
                usesVolumeButtonOffsets: false, isWindowControl: false)
        case "b1a61b289885d5ccb9d64ea6174adec53a0afddf2d317d87751b4fdbd9057d23":
            image = try fifthTexture(source, "仕切り線.png")
            x = 50
            y = 50
            alpha = (alpha * 63 + 127) / 255
        case FifthTitleScene.dialog:
            image = try fifthTexture(source, "確認_フレーム.png")
            x = 50
            y = 50
        case FifthTitleScene.caution:
            image = try fifthTexture(source, "警告文.png")
        case FifthTitleScene.frame:
            image = try fifthTexture(source, "frame.png")
            alpha = alpha * 102 / 255
        case FifthTitleScene.button, FifthTitleScene.quit:
            let quit = source.sourceSHA256 == FifthTitleScene.quit
            x = quit ? 50 : 0
            y = 50
            disabled = layer.researchButtonLocked == true
            if let idle = layer.boundTextureLocations[0] {
                image = try staticRaster(idle, selectedMember: nil).image
            } else {
                image = try fifthTexture(source, quit ? "quit_off.png" : "album_off.png")
            }
            if disabled {
                hover = nil
            } else if let active = layer.boundTextureLocations[1] {
                hover = try staticRaster(active, selectedMember: nil).image
            } else {
                hover = try fifthTexture(source, quit ? "quit_on.png" : "album_on.png")
            }
        default:
            return nil
        }
        return PlayerLayer(id: layer.id, image: image, hoverImage: hover, x: layer.x, y: layer.y,
            priority: layer.priority, opacity: UInt8(clamping: alpha), scaleXPercent: layer.scaleXPercent,
            scaleYPercent: layer.scaleYPercent, alignmentXPercent: x, alignmentYPercent: y,
            textureFilter: layer.textureFilter, usesVolumeButtonOffsets: false, isWindowControl: false,
            isLockedTitleLabel: disabled)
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
                  let time = layer.motionElapsedTicks, !layer.unappliedTransform,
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
              (layer.imageBlendMode ?? 0) == 0, !layer.unappliedTransform,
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
              layer.selectedMember == 0, layer.boundRasterPreview == nil, !layer.unappliedTransform,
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
        let historyShade = fifthTitle != nil && layer.resource.sourceSHA256 ==
            "da37e8105ec5059b12fbc94c812a6e5b897891bcbf2e2a36275f080ee7484168"
        let firstBackdrop = firstTitle && layer.resource.sourceSHA256 ==
            "1c77971ab0c6952b111e0109919b93d4461fe8d9e623edf646845c3c82bc0606" &&
            ["config", "log", "albummode", "replaymode"].contains {
                layer.resource.sourceFile.hasPrefix("data7.pack/script/\($0)/")
            }
        guard layer.resource.sourceSHA256 == Self.dialogBlackDigest || historyShade || firstBackdrop,
              let member = layer.selectedMember ?? (firstBackdrop ? 0 : nil),
              let time = layer.motionElapsedTicks ?? (firstBackdrop ? 0 : nil),
              let keys = recipe.motionKeys(layer.resource, selectedMember: member, time: time),
              keys.count == 1, let key = keys.first, key.type == 1,
              let opacity = recipe.composedOpacity(texture: key, states: []) else { return nil }
        return UInt8((Int(opacity) * Int(layer.opacity) + 127) / 255)
    }

    private func cutinLayer(_ layer: ScriptMachine.StaticImageLayer) -> PlayerCutin? {
        guard layer.resource.sourceSHA256 == PlayerCutinSource.sha256,
              layer.selectedMember == 0, !layer.unappliedTransform,
              layer.scaleXPercent == 100, layer.scaleYPercent == 100,
              (try? recipe.member(layer.resource, "万華鏡.ogv")) != nil else { return nil }
        let x = Double(layer.x) - (1280 * Double(layer.alignmentXPercent) / 100).rounded()
        let y = Double(layer.y) - (720 * Double(layer.alignmentYPercent) / 100).rounded()
        return PlayerCutin(id: layer.id, priority: layer.priority,
                           bounds: CGRect(x: x, y: y, width: 1280, height: 720), opacity: layer.opacity)
    }

    private static let portraitTransitionDigest = "314b88ba61c071017ab1fc3494dc5e8eb4bfbbff03e040c6e8ab93b18465e1c5"

    private func screenParticleLayer(_ layer: ScriptMachine.StaticImageLayer) throws -> PlayerLayer? {
        guard layer.selectedMember == 0, !layer.unappliedTransform, layer.fractionalScalePercent == nil,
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
              !layer.unappliedTransform, layer.fractionalScalePercent == nil,
              layer.filterOverrides.isEmpty, [0, 1].contains(layer.imageBlendMode ?? 0),
              let color = layer.imageColor, color.multiply == 0x00ff_ffff, color.add == 0, color.duration == 0 else {
            throw ResourceError.rejected("portrait_transition_outside_profile")
        }
        guard ticks < 4000 else { return nil }
        let transfer = UInt8(clamping: (ticks - 1000) * 255 / 2000)
        let key = RasterKey(source: layer.resource, selectedMember: 0, choiceHover: nil, imageFilter: nil, motionTime: Int32(transfer >> 1))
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

    private var linearFrames: [Int:FifthLinearLight] = [:]

    private func noiseMovieLayer(_ layer: ScriptMachine.StaticImageLayer) throws -> PlayerLayer? {
        guard layer.selectedMember == 0, let ticks = layer.motionElapsedTicks else {
            throw ResourceError.rejected("imoavi_noise_motion_outside_profile")
        }
        let blend = layer.imageBlendMode ?? 0
        guard [0, 1, 7].contains(blend) || (fifthTitle != nil && blend == 13),
              !layer.unappliedTransform, layer.fractionalScalePercent == nil,
              layer.boundTextureLocations.isEmpty, layer.filterOverrides.isEmpty,
              [0, 2].contains(layer.textureFilter ?? 0),
              let color = layer.imageColor, color.multiply == 0x00ff_ffff, color.add == 0, color.duration == 0 else {
            throw ResourceError.rejected("imoavi_noise_composition_outside_profile")
        }
        guard !recipe.hasNoActiveDrawKey(layer.resource, selectedMember: 0, time: ticks) else { return nil }
        let frameIndex = try recipe.noiseMovieFrameIndex(layer.resource, time: ticks)
        let key = RasterKey(source: layer.resource, selectedMember: 0, choiceHover: nil, imageFilter: nil, motionTime: Int32(frameIndex))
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
        var linear: FifthLinearLight?
        if blend == 13 {
            if let cached = linearFrames[frameIndex] { linear = cached }
            else {
                let split = try FifthLinearLight(image)
                linearFrames[frameIndex] = split
                linear = split
                FifthRoute.record("linearLight",["source":layer.resource.sourceSHA256,
                    "frame":frameIndex,"time":ticks,"step":machine.playbackStatus.steps])
            }
        }
        return PlayerLayer(id: layer.id, image: image, hoverImage: nil, x: layer.x, y: layer.y,
            priority: layer.priority, opacity: UInt8(Int(layer.opacity) * 153 / 255),
            scaleXPercent: Int32(clamping: Int64(layer.scaleXPercent) * 16 / 5),
            scaleYPercent: Int32(clamping: Int64(layer.scaleYPercent) * 12 / 5),
            alignmentXPercent: layer.alignmentXPercent, alignmentYPercent: layer.alignmentYPercent,
            textureFilter: layer.textureFilter, usesVolumeButtonOffsets: false, isWindowControl: false,
            isAdditiveFlash: blend == 0 || blend == 7, noiseMovieFrameIndex: frameIndex,
            noiseMovieTicks: ticks, linearNoise:linear)
    }

    private var isAutomaticDialogueWait: Bool {
        fifthTitle != nil ? machine.dialoguePlaybackClockActive :
            (machine.isResearchMessageAutoWait && (2...5).contains(machine.researchMessageWaitPlayMode))
    }

    func stopDialogueFastForward() {
        machine.cancelLiveDialogueSkip()
    }

    func advanceIdleVisuals(ticks: Int32, cutinID: UInt64?, pointer: CGPoint?) async -> (sceneFrames: [UInt64: CGImage], sceneIssues: [String], dialogueFrames: [UInt64: [DialogueFrameTexture]], layers: [UInt64: ScriptMachine.StaticImageLayer], motions: [UInt64: (offset: CGPoint, sampling: Int32?)], dialogBlackAlphas: [UInt64: UInt8], fullTextAlphas: [UInt64: UInt8], centerTextMasks: [UInt64: CGImage], whiteFlashes: [UInt64: UInt8], windowAnimation: (y: CGFloat, alpha: UInt8)?, pendingOpacity: Set<UInt64>, expiredTextEffects: Set<UInt64>, cutin: PlayerCutin?, savedCaptureOpacity: UInt8?, openingOverlapOpacity: UInt8?, timerDue: Bool, automaticDialogue: Bool, timedImageLayers: [PlayerLayer], camera: V11CameraSaveState.RenderSample?)? {
        // The load screen is rendered by a separate machine with its own layer IDs.
        guard !Task.isCancelled, !accelerated, systemLoadTask == nil, machine.moviePlaybackRequest == nil,
              machine.phase == .waitingForEvent || (machine.phase == .waiting && machine.clickWaitRemaining == -1),
              ticks > 0 else { return nil }
        guard hasActiveBoundMotion || machine.ticksUntilOpacityEndpoint != nil ||
                machine.ticksUntilPlacementEndpoint != nil || machine.ticksUntilTimer != nil ||
                machine.savedCaptureFade != nil || isAutomaticDialogueWait ||
                (fifthTitle != nil && machine.isDialogueAutoActive && machine.dialogueVoiceWaitChannel != nil) ||
                (openingPresentationPending && machine.linearSceneOverlap != nil) else { return nil }
        if secondTitle, let pointer {
            machine.updateSecondTitlePointer(x: Int32(pointer.x), y: Int32(pointer.y))
        }
        machine.advanceTimerClock(ticks: ticks)
        machine.advanceVisualClock(ticks: ticks)
        let layers = (firstTitle ? machine.firstTitleDisplayLayers : machine.staticImageLayers)
            .filter { !portraitExitIsFinished($0) }
        let motions = layers.compactMap { layer in boundMotionSample(layer).map { (layer.id, $0) } }
        let dialogBlackAlphas = layers.compactMap { layer in dialogBlackOpacity(layer).map { (layer.id, $0) } }
        var sceneFrames: [UInt64: CGImage] = [:]
        var sceneIssues: [String] = []
        var timedImageLayers: [PlayerLayer] = []
        if firstTitle {
            for layer in layers {
                do {
                    if FirstTitleSurface.portraits.contains(layer.resource.sourceSHA256) {
                        if let frame = try firstPortrait(layer) { timedImageLayers.append(frame) }
                    } else if let surface = FirstTitleSurface(rawValue: layer.resource.sourceSHA256),
                              surface.sampleDuration != nil,
                              let frame = try firstTitleLayer(layer, surface: surface) {
                        timedImageLayers.append(frame)
                    }
                } catch { sceneIssues.append("动作采样失败 · \(error)") }
            }
        }
        if fifthTitle != nil {
            for layer in layers {
                do {
                    if let effect = FifthEffect(layer) {
                        if let frame = try fifthEffectLayer(effect, layer) { timedImageLayers.append(frame) }
                    } else if layer.resource.sourceSHA256 == Self.fifthPortraitDigest {
                        if let frame = try fifthInterfaceLayer(layer) { timedImageLayers.append(frame) }
                    }
                } catch {
                    sceneIssues.append("动态图层无法绘制 · \(layer.resource.sourceFile) · \(error)")
                }
            }
        }
        for layer in layers where isTitleSceneMotion(layer) {
            if fifthTitle != nil { await sampleFifthMovie(layer) }
            do {
                if let frame = try titleSceneFrame(layer) { timedImageLayers.append(frame) }
            } catch {
                sceneIssues.append("标题背景无法绘制 · \(error)")
            }
        }
        if secondTitle {
            for layer in layers where ScriptImageRecipe.isSecondTimedLayer(layer) || secondEffectApplies(layer) ||
                layer.resource.sourceSHA256 == FifthInterlude.secondSHA {
                do {
                    let frame = try (layer.resource.sourceSHA256 == FifthInterlude.secondSHA || secondEffectApplies(layer))
                        ? secondInterfaceLayer(layer) : secondStoryLayer(layer)
                    if let frame { timedImageLayers.append(frame) }
                } catch {
                    sceneIssues.append("第二作动态图层无法绘制 · \(error)")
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
        for layer in layers {
            guard let source = activeSceneVideos[layer.id], source == sceneSource(layer),
                  sceneVideos[source] != nil, sceneVideoFailures[source] == nil else { continue }
            let binding = fifthTitle != nil ? FifthMotionVideo(layer) : nil
            guard layer.motionIsAdvancing || binding != nil else { continue }
            do {
                let frame = try await sceneFrame(layer)
                if let binding {
                    if let item = try boundMovieLayer(binding,layer:layer,frame:frame) { timedImageLayers.append(item) }
                } else {
                    sceneFrames[layer.id] = frame
                }
            } catch is CancellationError {
                return nil
            } catch {
                guard !Task.isCancelled else { return nil }
                let reason = String(describing: error)
                sceneVideoFailures[source] = reason
                sceneIssues.append("动态 CG 停在最后可用帧 · \(layer.resource.sourceFile) · \(reason)")
                FileHandle.standardError.write(Data("player_idle_scene_error=\(reason)\n".utf8))
            }
        }
        var dialogueFrames: [UInt64: [DialogueFrameTexture]] = [:]
        for layer in layers where layer.resource.sourceSHA256 == Self.dialogueFrameDigest ||
            layer.resource.rangeSHA256 == Self.selectionTransitionDigest {
            if fifthTitle != nil || secondTitle, ChoiceGroupMotion(layer, second: secondTitle) != nil { continue }
            do {
                dialogueFrames[layer.id] = try dialogueFrameTextures(layer)
            } catch {
                sceneIssues.append("对白边框无法采样 · \(layer.resource.sourceFile) · \(error)")
            }
        }
        return (sceneFrames, sceneIssues, dialogueFrames, Dictionary(uniqueKeysWithValues: layers.map { ($0.id, $0) }),
                Dictionary(uniqueKeysWithValues: motions), Dictionary(uniqueKeysWithValues: dialogBlackAlphas),
                sampledFullTextAlphas(layers), sampledCenterTextMasks(layers, messages: machine.messageTextLayers),
                Dictionary(uniqueKeysWithValues: layers.compactMap { layer in
                    sampleWhiteFlash(layer).map { (layer.id, $0.alpha) }
                }), windowControlState, machine.pendingOpacityImages,
                Set(layers.filter { (textEffectTime($0) ?? 0) >= 1000 }.map(\.id)),
                cutinID.flatMap { id in layers.first { $0.id == id }.flatMap(cutinLayer) },
                machine.savedCaptureFade?.opacity, openingPresentationPending ? machine.linearSceneOverlap?.opacity : nil,
                machine.ticksUntilTimer == 0, isAutomaticDialogueWait, timedImageLayers,
                fifthTitle != nil ? try? machine.sampleFifthTitleCameraForDrawing() : nil)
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

    func secondWaitsForSpeech() -> Bool {
        secondTitle && (try? machine.value(named:"#AutoPlayVoiceWait").integer) == 1
    }

    func checkSecondReturnImages(_ layer: PlayerLayer) throws {
        guard let chinese, let hover = layer.hoverImage else {
            throw ResourceError.rejected("second_config_return_hover")
        }
        func pixels(_ image: CGImage) throws -> Data {
            guard image.width == 128, image.height == 48, let data=image.dataProvider?.data else {
                throw ResourceError.rejected("second_config_return_dimensions")
            }
            return data as Data
        }
        for (state,rendered) in [("off",layer.image),("on",hover)] {
            let file="data7.pack/script/config/戻る_"+state+".png"
            guard let expected=try chinese.picture(file:file,offset:0,hash:""),
                  try pixels(rendered)==pixels(ResourceImage.decode(expected).image) else {
                throw ResourceError.rejected("second_config_return_mismatch_"+state)
            }
            FileHandle.standardError.write(Data("second_return_texture state=\(state) image=\(expected.sha256Hex)\n".utf8))
        }
    }

    func secondMusicLoopFlag() throws -> Bool {
        guard secondTitle, let key = machine.stopCallbackButtons.first(where: {
            $0.value.array == "controlbutton" && $0.value.index == 3
        })?.key, let row = machine.staticImageLayers.first(where: { $0.id == key }) else {
            throw ResourceError.rejected("second_music_loop_button")
        }
        return row.researchButtonChecked == true
    }

    func verifySecondAlbumMotion() async throws -> String {
        guard secondTitle, let (handle,source) = activeSceneVideos.first(where: {
            $0.value.sourceFile.hasPrefix("data3.pack/image/ev/") && secondClips[$0.value.sourceSHA256] != nil
        }), let first = sceneVideos[source]?.lastIndex,
           let sample = await advanceIdleVisuals(ticks:125,cutinID:nil,pointer:nil),
           sample.sceneIssues.isEmpty, let decoded = sample.sceneFrames[handle],
           decoded.width == 1280, decoded.height == 720,
           let second = sceneVideos[source]?.lastIndex, first != second else {
            throw ResourceError.rejected("second_motion_sample")
        }
        return "clip=\(source.sourceSHA256) first=\(first) second=\(second)"
    }

    func historyForReader() -> [ScriptMachine.DialogueHistoryLine] {
        secondTitle ? machine.secondReadingHistory : machine.recentDialogueHistory
    }

    func secondHistoryAudio(_ voice: String) throws -> (Data,Float) {
        let path = voice.replacingOccurrences(of:"\\",with:"/").lowercased()
        guard secondTitle, path.hasPrefix("voice/"), path.hasSuffix(".ogg"),
              (try SafeDirectory.components(path)).count == 2,
              let line = machine.secondReadingHistory.last(where: { $0.voice == voice }),
              var repository = machine.repositoryForPreparation else {
            throw ResourceError.rejected("second_history_voice_binding")
        }
        let (entry,data) = try repository.readResource(path,byteLimit:16*1024*1024)
        let source = entry.wholeFileLocation(byteLength:data.count)
        guard source.rangeSHA256 == data.sha256Hex else { throw ResourceError.rejected("second_history_voice_identity") }
        return (try convertedAudio(source), try machine.secondHistoryGain(speaker:line.speaker))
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

    private var menuPreview: (id: UUID, player: AVAudioPlayer, completion: PlayerAudioCompletion, gain: Float)?

    func refreshMenuVolume() {
        guard let preview = menuPreview else { return }
        let preferences = UserDefaults.standard
        let muted = SecondLocalLaunch.checking || preferences.bool(forKey: "player.isMuted")
        let master = preferences.object(forKey: "player.masterVolume") as? Double ?? 1
        preview.player.volume = muted ? 0 : min(1, Float(min(1, max(0, master))) * preview.gain)
    }

    private func stopMenuPreview() {
        #if TITLE05_CHECKS
        if menuPreview != nil { FileHandle.standardError.write(Data("audit_menu_audio_end=stopped\n".utf8)) }
        #endif
        menuPreview?.player.stop()
        menuPreview = nil
    }

    private func menuSoundEnded(_ id: UUID, channel: UInt64, step: Int, failed: Bool) {
        guard menuPreview?.id == id else { return }
        menuPreview = nil
        if failed {
            FileHandle.standardError.write(Data("player_menu_audio_decode_error=1\n".utf8))
        } else {
            #if TITLE05_CHECKS
            FileHandle.standardError.write(Data("audit_menu_audio_end=finished\n".utf8))
            #endif
            systemLoadTask?.acknowledgeSoundCompletion(channel: channel, playbackStartStep: step)
        }
    }

    private func playMenuSound(_ sound: FifthMenuSound, in task: inout ScriptMachine) async throws {
        let id = UUID()
        let step = task.playbackStatus.steps
        let channel = sound.channel
        let completion = await MainActor.run {
            PlayerAudioCompletion { [weak self] _, error in
                Task { await self?.menuSoundEnded(id, channel: channel, step: step, failed: error != nil) }
            }
        }
        try Task.checkCancellation()
        let player = try AVAudioPlayer(data: convertedAudio(sound.source, filter: sound.filter))
        try PlayerMovie.validateDuration(player.duration)
        try Task.checkCancellation()
        player.delegate = completion
        player.pan = sound.pan
        stopMenuPreview()
        menuPreview = (id, player, completion, sound.gain)
        refreshMenuVolume()
        guard player.play() else {
            stopMenuPreview()
            throw ResourceError.rejected("menu_audio_start_failed")
        }
        try task.acknowledgeSoundPlayback(durationMilliseconds: Int32((player.duration * 1000).rounded()))
        if firstTitle, ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_DISPLAY_CONFIGURATION"] == "1" {
            writeDisplayConfigurationTrace("first_menu_playback voice=\(sound.isVoice) playing=\(player.isPlaying) muted=\(player.volume == 0) duration_ms=\(Int(player.duration * 1000))")
        }
        #if TITLE05_CHECKS
        FileHandle.standardError.write(Data("audit_menu_audio voice=\(sound.isVoice) step=\(step) playing=\(player.isPlaying) muted=\(player.volume == 0) filtered=\(sound.filter.active) source=\(sound.source.rangeSHA256)\n".utf8))
        #endif
    }

    func runSystemLoadWaits(_ initial: SystemLoadStatus,
                            presentTimedFrame: @MainActor @Sendable (PlayerState) -> Void,
                            captureScene: @MainActor @Sendable (PlayerState, Int32) throws -> Data,
                            pauseStoryVoice: @MainActor @Sendable (UInt64) -> Void) async throws -> SystemLoadStatus {
        var status = initial
        var remainingCaptures = 8 - systemCaptures.count
        let clock = ContinuousClock()
        var deadline = clock.now
        while true {
            try Task.checkCancellation()
            if firstTitle || secondTitle || fifthTitle != nil, var task = systemLoadTask,
               let sound = try FifthMenuSound(task, entry: systemLoadTaskEntryLabel, secondTitle: secondTitle) {
                if sound.isVoice {
                    if firstTitle, let index = try? machine.value(named: "#VoicePlaySoundChannel").integer,
                       let story = machine.activeStreamPlaybackSnapshots.keys.first(where: {
                           ScriptMachine.streamSaveChannelIndex($0) == index
                       }) {
                        await pauseStoryVoice(story)
                    } else if !firstTitle {
                        await pauseStoryVoice(sound.channel)
                    }
                }
                try await playMenuSound(sound, in: &task)
                status = try advanceSystemLoadTask(task)
                deadline = clock.now
                continue
            }
            if let task = systemLoadTask, let request = task.screenCaptureRequest,
               request.scene == .restoredCheckpoint {
                guard remainingCaptures > 0 else { throw ResourceError.rejected("game_thread_capture_request_limit") }
                let restored = try machine.systemTaskCaptureScene(for: task)
                let scene = try await prepareRestoredScene(restored, through: request.priority)
                defer { for video in scene.videos.values { video.close() } }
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
                             streamRepeats: [Int32: ScriptMachine.SavedFiniteRepeatSample]) throws -> SystemLoadStatus {
        guard systemLoadTask == nil else { throw ResourceError.rejected("system_load_task_already_started") }
        streamPositionsForSave = streamPositions
        streamPansForSave = streamPans
        streamVolumesForSave = streamVolumes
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
            task = try machine.startSystemLoadTask(interactiveFirstMenu: firstTitle)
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
            let observation: (@Sendable (ScriptMachine) -> SystemSaveAudioObservation)?
            if firstTitle || secondTitle || fifthTitle != nil, let sampler = fifthSampler {
                let directory = assets
                observation = { snapshot in sampler.observe(snapshot, assets: directory) }
            } else {
                observation = nil
            }
            try machine.runSystemLoadTask(&task, streamPositions: streamPositionsForSave,
                                          streamPans: streamPansForSave,
                                          streamVolumes: streamVolumesForSave,
                                          streamRepeats: streamRepeatsForSave,
                                          thumbnail: systemCaptureThumbnail, saveAudioSampler: observation)
            #if TITLE05_DESKTOP
            if fifthTitle != nil { try task.registerFifthVoiceButtons() }
            #endif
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
        if FirstLocalLaunch.isChecking, let request = task.soundPlaybackRequest {
            let channel = task.soundPlaybackChannel
            writeDisplayConfigurationTrace(
                "player_first_menu_sound entry=\(systemLoadTaskEntryLabel ?? "-") source=\(request.sourceFile) direct=\(channel.flatMap(ScriptMachine.directSoundChannelIndex) ?? -1) stream=\(channel.flatMap(ScriptMachine.streamSaveChannelIndex) ?? -1) loops=\(task.soundPlaybackRepeatCount) preserve=\(task.soundPlaybackPreservesPosition)")
        }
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
        stopMenuPreview()
        requestedAutosaveSlot = nil
        systemLoadTask = nil
        systemLoadTaskEntryLabel = nil
        systemCaptures.removeAll()
        systemCaptureThumbnail = nil
        return true
    }

    private static func openConfigurationDirectory(saveDirectory: SafeDirectory?,
                                                    readOnlyRoots: [URL]) throws -> SafeDirectory {
        if let saveDirectory {
            return try saveDirectory.ensureSubdirectory("FourthTitleConfiguration")
        }
        let support = try FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: false)
        let name = "MangekyouFourthTitleConfiguration"
        let destination = support.appendingPathComponent(name, isDirectory: true)
            .resolvingSymlinksInPath().standardizedFileURL.pathComponents.map { $0.lowercased() }
        for root in readOnlyRoots {
            let input = root.resolvingSymlinksInPath().standardizedFileURL.pathComponents.map { $0.lowercased() }
            guard !destination.starts(with: input), !input.starts(with: destination) else {
                throw ResourceError.rejected("player_configuration_directory_overlaps_input")
            }
        }
        return try SafeDirectory(support).ensureSubdirectory(name)
    }

    var isTitleQuitTask: Bool { systemLoadTaskEntryLabel?.lowercased() == "@@!quit" }
    var isConfigurationTask: Bool { systemLoadTaskEntryLabel?.lowercased() == "@@!config" }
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
        if !firstTitle || task.isLinkedLogTask { stopMenuPreview() }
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
            try machine.restartAfterLinkedTitleReset(task, titleCheckpoint: titleCheckpoint, firstStartup: firstStartup)
            if firstTitle {
                self.titleCheckpoint = nil
                firstSceneAudio = nil
                for stream in sceneVideos.values { stream.close() }
                sceneVideos.removeAll()
                activeSceneVideos.removeAll()
                sceneVideoOrder.removeAll()
                sceneVideoCycles.removeAll()
                sceneVideoFailures.removeAll()
                completedMakerLogoDuration = nil
                revealStep = nil
            }
            hostedAudioIDs.removeAll()
            lastSafeMacExceptionBackupMachine = nil
            lastSafeMacExceptionBackupSample = nil
            restoredDisplay = nil
            playbackIdentity = UUID()
            openingPresentationPending = false
            titleExitLayers.removeAll()
        } else if isConfigurationTask, fifthTitle == nil {
            guard let configurationDirectory else {
                throw ResourceError.rejected(configurationRestoreIssue ?? "player_configuration_directory_unavailable")
            }
            configurationDigest = try machine.finishDesktopConfiguration(
                task, in: configurationDirectory, expectedSHA256: configurationDigest)
            saveWriteWarning = machine.lastSaveWriteIssue.flatMap {
                $0.hasPrefix("configuration_committed_directory_sync_unconfirmed_errno_") ? $0 : nil
            }
        } else {
            #if TITLE05_DESKTOP
            if fifthTitle != nil, let saveDirectory, isConfigurationTask {
                preferencesSHA = try machine.finishFifthPreferences(task, in: saveDirectory, expected: preferencesSHA)
                #if TITLE05_CHECKS
                FileHandle.standardError.write(Data("audit_preferences=\(preferencesSHA ?? "-")\n".utf8))
                #endif
            } else {
                try machine.finishSystemLoadTask(task)
            }
            #else
            try machine.finishSystemLoadTask(task)
            #endif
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
        let engine = try SaveEngineState(state: state, at: engineOffset, slotHeaderVersion: slot.headerVersion)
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
            let controls = machine.stopCallbackButtons.values
                .sorted { ($0.array, $0.index) < ($1.array, $1.index) }
                .map { "\($0.array)[\($0.index)]" }.joined(separator: ",")
            writeDisplayConfigurationTrace(
                "player_system_task_frame entry:\(systemLoadTaskEntryLabel ?? "nil") phase:\(machine.phase.rawValue) stop_callback_buttons:\(machine.stopCallbackButtons.count) controls:[\(controls)] title_buttons:\(machine.titleButtons.count)")
        }
        return snapshot(isSystemLoadFrame: true,
                        isSystemSaveTask: systemLoadTaskEntryLabel?.lowercased() == "@@!save")
    }

    func takeSaveStreamChannelTransitions() -> ([StreamChannelTransition], Int) {
        machine.takeStreamChannelTransitions()
    }

    func activeSavePlayback(for identity: UUID, includingDirect: Bool) throws -> [UInt64: (source: ScriptLocation?, step: Int?)] {
        guard identity == playbackIdentity else { throw ResourceError.rejected("player_save_audio_session_changed") }
        let streams = machine.activeStreamPlaybackSnapshots
        return includingDirect ? streams.merging(machine.activeDirectPlaybackSnapshots) { stream, _ in stream } : streams
    }

    func streamExtents(for identity: UUID) throws -> FifthSaveAudio.Extents? {
        guard firstTitle || fifthTitle != nil else { return nil }
        guard identity == playbackIdentity else { throw ResourceError.rejected("player_save_audio_session_changed") }
        let sources = machine.activeStreamPlaybackSnapshots.values.compactMap(\.source)
        activeExtents = try FifthSaveAudio.extents(for: sources, in: assets, cached: activeExtents)
        return activeExtents
    }

    struct PrimarySaveSample: Sendable {
        let thumbnail: Data
        let streamPositions: [Int32: Int32]
        let streamSeeks: [Int32: ScriptMachine.SavedStreamSeekSample]
        let streamPans: [Int32: ScriptMachine.SavedStreamPanSample]
        let streamVolumes: [Int32: ScriptMachine.SavedDelayedVolumeSample]
        let streamRepeats: [Int32: ScriptMachine.SavedFiniteRepeatSample]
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
            try machine.publishPrimarySave(streamPositions: sample.streamPositions, streamSeeks: sample.streamSeeks,
                                           streamPans: sample.streamPans,
                                           streamVolumes: sample.streamVolumes, streamRepeats: sample.streamRepeats,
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
        if let active = machine.activeStreamPlaybackSnapshots[channel], let step = active.step,
           step != playbackStartStep {
            // A replacement is already committed by the script while its
            // bytes are being decoded. The old player's notification cannot
            // acknowledge, or supply the voice-wait receipt of, that instance.
            if machine.phase == .waitingForMedia, step == machine.playbackStatus.steps,
               playbackStartStep < step, machine.soundPlaybackChannel == channel,
               let source = active.source, source == machine.soundPlaybackRequest {
                FifthRoute.record("replaced",["channel":String(channel),"playback":playbackStartStep,
                    "pending":step,"source":source.sourceSHA256])
            } else {
                FifthRoute.record("mismatch",["kind":"completion","channel":String(channel),
                    "playback":playbackStartStep,"expected":step])
            }
            return
        }
        lastVoiceReceipt[channel] = playbackStartStep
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
        // The first title binds Vorbis files to buttons. The native
        // player expects decoded audio, just as it does for story streams.
        let playable = firstTitle && data.starts(with: Data("OggS".utf8))
            ? try convertedAudio(source) : data
        buttonAudioCache.insert(playable, for: source, cost: playable.count)
        return playable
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
        } else if let fifthTitle {
            data = try fifthTitle.read(source, from: assets)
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
        if let localized = firstTranslation?.raster(source) {
            if FirstLocalLaunch.isChecking && seenChineseRasters.insert(source.rangeSHA256).inserted {
                writeDisplayConfigurationTrace("player_first_zh_raster=\(source.rangeSHA256) mapped=\(localized.sha256Hex)")
            }
            return localized
        }
        if let chinese {
            if let overlay = try chinese.picture(file:source.sourceFile,
                offset:source.byteOffset,hash:source.rangeSHA256) { return overlay }
            // This button's li resolves its own embedded 戻る textures before
            // the identically named sibling files. 1.03 supplies the siblings.
            // Bind only a verified member of this container in the same folder.
            if source.sourceSHA256 == SecondLocalLaunch.configButton, source.byteOffset > 0,
               let slash = source.sourceFile.lastIndex(of:"/") {
                let container = ScriptLocation(sourceFile:source.sourceFile,sourceSHA256:source.sourceSHA256,
                    byteOffset:0,byteLength:data.count,rangeSHA256:source.sourceSHA256,lineNumber:1)
                for slot: Int32 in [0,1] {
                    guard let entry = recipe.embeddedTexture(container,slot:slot), entry.location==source,
                          entry.name == (slot==0 ? "戻る_off.png" : "戻る_on.png") else { continue }
                    let sibling = String(source.sourceFile[...slash]) + entry.name
                    guard let overlay = try chinese.picture(file:sibling,offset:0,hash:source.rangeSHA256),
                          payload.count >= 24, overlay.count >= 24, overlay[16..<24] == payload[16..<24] else {
                        throw ResourceError.rejected("second_config_return_texture")
                    }
                    return overlay
                }
            }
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
                              imageFilter: String? = nil) throws -> Raster {
        if let capture = systemCaptures[source] {
            return Raster(image: capture, isInterfaceBackgroundPreview: false)
        }
        let key = RasterKey(source: source, selectedMember: selectedMember, choiceHover: choiceHover, imageFilter: imageFilter)
        if let cached = rasterCache.value(for: key) { return try cached.get() }
        let payload = try rasterPayload(source)
        // Memoize unsupported recipes only after verifying the resource bytes.
        // Read, identity and decoder failures remain retryable.
        let result = Result {
            if let imageFilter, fifthTitle != nil {
                let image = try FifthImageFilters.render(payload,source:source,descriptor:imageFilter)
                return Raster(image:image,isInterfaceBackgroundPreview:false)
            }
            if let blur = imageFilter, ["DPNG", "JPEG"].contains(InventoryScanner.signature(payload)) {
                let filtered = try ResourceImage.savedBlurRaster(payload, source: source, descriptor: blur)
                return Raster(image: filtered.raster.image, isInterfaceBackgroundPreview: false)
            }
            let recipePath = fifthTitle?.displayRecipePath(source) ?? source.sourceFile
            let output = try decodeRaster(payload,sourceFile:recipePath,selectedMember:selectedMember,choiceHover:choiceHover)
            if FifthRoute.selected != nil, recipePath != source.sourceFile {
                FifthRoute.record("windowSkin",["source":source.sourceSHA256,"member":selectedMember ?? -1,
                    "path":source.sourceFile,"width":output.image.width,"height":output.image.height])
            }
            return output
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

    private static let fifthWindowControl = "b5fc319a125f6b956448c68b9ed0c9bdcc9e6c36a921e99dc761940413f8e5b8"
    private static let fifthUpperControl = "8b6f871a0a54047558bd8c4c3d8da41c3bffe4acd71823a33763ab95080c7b4e"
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
        guard let member = try? recipe.member(container, "Mark.png") else { return nil }
        let source = ScriptLocation(sourceFile: container.sourceFile, sourceSHA256: container.sourceSHA256,
                                    byteOffset: member.offset, byteLength: member.length,
                                    rangeSHA256: member.sha256, lineNumber: 1)
        return try? staticRaster(source, selectedMember: nil).image
    }
    private static let configurationVoiceCheckDigest = "db4cda561f0d14d721ee33960eda53b9c1840fb91cbfee8059a2ad88442edda5"

    private static let composedButtonRasterHashes: Set<String> = [
        // First-title buttons combine a type-4 raster with a type-6 hit region.
        "5d6b0bb46f7cb15e04705d2fc00b50d716119fcf72874f244efcf41c9bec2778",
        "5a5fefc836d3fe21cbedd8894500b6913bc4f9d2fb32d373229756a3dc241faf",
        titleButtonContainerDigest,
        configurationVoiceCheckDigest, FifthTitleScene.voiceCheck, FifthTitleScene.trackButton, SecondTitleProfile.trackSHA,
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

    private func firstTrackInk(_ context: CGContext) throws -> CGImage {
        // The script's text buffer has asymmetric line padding. Centre the
        // visible rows, preserving the authored left inset and track bounds.
        guard let image = context.makeImage(), let data = context.data else {
            throw ResourceError.rejected("first_track_surface")
        }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        func hasInk(_ y: Int) -> Bool {
            let row = bytes.advanced(by: context.bytesPerRow * y)
            return (0..<context.width).contains { row[$0 * 4 + 3] != 0 }
        }
        let rows = 0..<context.height
        guard let top = rows.first(where: hasInk), let bottom = rows.last(where: hasInk),
              let ink = image.cropping(to: CGRect(x: 0, y: top, width: image.width, height: bottom - top + 1))
        else { throw ResourceError.rejected("first_track_label_empty") }
        return ink
    }

    private func buttonTextSurface(
        _ candidate: (layer: ScriptMachine.MessageTextLayer, leadingVerticalOffset: Int32),
        textWidthLimit: Int? = nil
    ) throws -> (context: CGContext, notes: [String]) {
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
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ResourceError.rejected("player_button_text_surface_allocation")
        }
        // Rasterize at the script surface's full width to retain the complete label, then
        // scale it into the fitted soundmode face without changing the bound texture size.
        let text = try ResourceImage.textPreview(candidate.layer.unscaledSurface, width: width, height: height)
        context.clear(CGRect(x: 0, y: 0, width: surfaceWidth, height: surfaceHeight))
        context.draw(text.image, in: CGRect(x: marginX,
            y: surfaceHeight - marginY - height - Int(candidate.leadingVerticalOffset),
            width: textWidth, height: height))
        return (context, text.notes)
    }

    private func buttonTextSurfacePNG(
        _ candidate: (layer: ScriptMachine.MessageTextLayer, leadingVerticalOffset: Int32),
        textWidthLimit: Int? = nil
    ) throws -> (data: Data, notes: [String]) {
        let (context, notes) = try buttonTextSurface(candidate, textWidthLimit: textWidthLimit)
        guard let image = context.makeImage(),
              let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw ResourceError.rejected("player_button_text_surface_png")
        }
        return (png, notes)
    }

    /// Host raster candidate for the fixed album, memory, and title ABMP button layouts.
    /// Type-6 hit records are excluded; tiny anchor offsets and script text surfaces remain inferred host candidates.
    private func composedButtonRasterCandidate(_ layer: ScriptMachine.StaticImageLayer,
                                                timeOverride: Int32? = nil,
                                                memberOverride: Int32? = nil) throws -> Raster? {
        // A fifth-title button remains enabled across script waits. Use
        // the steady Enable keys after the first cycle, including when
        // an audio preview advances the host clock by a full second.
        let steady = (fifthTitle != nil || (secondTitle && layer.resource.sourceSHA256 == SecondTitleProfile.trackSHA))
            && layer.selectedMember == 0 && machine.isButtonLayer(layer.id)
        let motionTime = timeOverride ?? (steady ? 0 : layer.motionElapsedTicks)
        // The fifth title's log enables this motion button only when older rows remain.
        // Keep its centered, scaled type-4 texture separate from the type-6 hit key.
        let logExtend = steady && machine.isLinkedLogTask &&
            layer.resource.sourceSHA256 == FifthTitleScene.logExtend
        guard logExtend || Self.composedButtonRasterHashes.contains(layer.resource.sourceSHA256),
              let member = memberOverride ?? layer.selectedMember, let time = motionTime,
              layer.boundRasterPreview == nil, !layer.unappliedTransform,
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
                            choiceHover: nil, imageFilter: nil, motionTime: time, objectID: layer.id,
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
                let textWidthLimit = layer.resource.sourceSHA256 == SecondTitleProfile.trackSHA ? 298 :
                    layer.resource.sourceSHA256 == FifthTitleScene.trackButton ? 316 :
                    (isSoundModeTrackButton ? 220 : nil)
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
            // The log key scales its embedded texture to 60% with bilinear sampling.
            let sampling = logExtend ? drawable.first.flatMap {
                recipe.composedRasterModes(texture: $0.texture, states: $0.states)?.sampling
            } : nil
            guard try recipe.drawScopedTexturePreview(drawable, container: payload,
                boundTextures: boundTextures, origin: origin,
                hostScale: SIMD2(1, 1), anchorOverride: nil, layerOpacity: 255,
                allowTinyAnchorCandidate: tinyAnchorCandidate, projectionSampling: sampling, canvas: &canvas) else {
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
    // Title 01 Button_Data.b has two 624 × 128 rasters with a (50, 50) anchor.
    private static let firstSlotFrameDigest =
        "f5d0f737188e3737d763e9c9a48ba38d96625e85c45d723c68d31fd457208f45"
    private static let saveFooterButtonDigests: Set<String> = [
        FifthTitleScene.saveFooter,
        "7e647f05361c5f4d828dc1c094ceb5da792c3d0f165d52fd2721ae45d775f7e4",
        "223df70710c923c12451f1e4a17681dd285147eb2e07c40d95ec26499005e62d"
    ]

    private func dialogButtonBaseRasterSource(_ layer: ScriptMachine.StaticImageLayer) -> ScriptLocation? {
        if secondTitle, SecondLocalLaunch.dialogButtons.contains(layer.resource.sourceSHA256) {
            return recipe.embeddedTexture(layer.resource,slot:0)?.location
        }
        if secondTitle, layer.resource.sourceSHA256 == SecondLocalLaunch.configButton {
            let checked = layer.researchButtonChecked == true && layer.researchButtonLocked != true
            return layer.boundTextureLocations[checked ? 1 : 0]
        }
        if fifthTitle != nil {
            let sha = layer.resource.sourceSHA256
            if sha == Self.fifthWindowControl || sha == Self.fifthUpperControl ||
                sha == FifthTitleScene.option || sha == FifthTitleScene.saveFooter ||
                sha == FifthTitleScene.extraControl || sha == FifthTitleScene.trackPage ||
                sha == FifthTitleScene.yes || sha == FifthTitleScene.no {
                let selected = layer.researchButtonChecked == true && layer.researchButtonLocked != true
                let slot: Int32 = selected ? 1 : 0
                return layer.boundTextureLocations[slot] ??
                    recipe.embeddedTexture(layer.resource, slot: slot)?.location
            }
        }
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
        let visible = try chinese?.staticMember(file:sourceFile,container:payload,member:bytes) ?? bytes
        return Raster(image: try ResourceImage.decode(visible).image, isInterfaceBackgroundPreview: preview != nil)
    }

    private var samplesAcceleratedVisualWait: Bool {
        if skipAudioForChoiceProbe && hasActiveBoundMotion { return true }
        guard accelerated else { return false }
        if FifthRoute.selected?.scout == true {
            // Retain timed-only objects such as chapter cards and short
            // flash effects in development diagnostics as well.
            return true
        }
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

    private func waitTicks(_ remaining: Int32, sampleAccelerated: Bool = false,
                           frameStart: Double? = nil) async throws -> Int32 {
        // A zero-period ViewScroll timer samples each delivered frame. Do
        // not turn a five-second cinematic into 5,000 separately drawn frames.
        let sampleOnFrame = secondTitle && !accelerated && machine.secondTitleViewTimerActive
        let ticks = sampleOnFrame ? remaining : min(remaining, machine.ticksUntilTimer ?? remaining)
        if FifthRoute.selected?.stage == "strict" {
            guard machine.pendingResearchSkipTime == 0 && !machine.liveDialogueSkipIsActive else {
                throw ResourceError.rejected("fifth_route_skip_active")
            }
            return try await routeQuantum(ticks, source: machine.timedStopRequest == nil ? "wait" : "timed")
        }
        if accelerated && FifthRoute.selected?.scout == true && sampleAccelerated {
            return min(125,ticks)
        }
        guard !accelerated else { return sampleAccelerated ? min(16, ticks) : ticks }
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
                try await Task.sleep(for: .seconds(remainingSleep))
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
    var simplifiedChineseSaves: URL?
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
    @AppStorage("player.fifth.useImportedSaves") private var preferImported = false
    private struct ReplayConfiguration: Sendable {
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
    @State private var routeInteractions = 0
    @State private var launched = false
    @State private var startedFromLaunch = false
    private enum DeferredSecondControl {
        case history, forward(Bool), stopAuto
    }
    @State private var deferredSecondControl: DeferredSecondControl?
    @State private var secondAdvancing = false
    @State private var pendingForward: Bool?
    @State private var stopRequested = false
    @State private var secondMessageCount = 0
    @State private var secondCaption = ""
    @State private var secondInfo: String?
    @State private var secondRouteIndex = 0
    @State private var secondInterruptObserved = false
    @State private var secondGalleryStep = 0
    @State private var secondAutoTest = 0
    @State private var secondAutoBodies = [String]()
    @State private var secondAutoStart: Double = 0
    @State private var secondVoiceAutoLine = 0
    @State private var secondVoiceRemaining: Double = 0
    @State private var namedAutosaveRouteAdopted = false
    @State private var requestedLaunchAutosave = false
    @State private var reportedRouteReturn = false
    @State private var revealedFirstReturnMenu = false
    @State private var startedDialogueLoadProbe = false
    @State private var startedDialogueLogProbe = false
    @State private var pendingLogWheel: Int32 = 0
    @State private var pendingLogDrag: Int32?
    #if TITLE05_CHECKS
    @State private var auditFrames = 0
    @State private var auditNames = 0
    @State private var auditMenuSent = false
    @State private var auditInputIndex = 0
    @State private var auditInputScheduled = false
    @State private var auditSkipCheckpoints = 0
    @State private var auditTaskFrames = 0
    @State private var auditSettledSteps: Set<Int> = []
    #endif
    @State private var settingsPanel: FifthSettingsPanel?
    @State private var titleMenuVisible: Bool?
    @State private var checkedText = Set<String>()
    @State private var lastFirstLanguage: PlayerLanguage?
    @State private var pendingSecondLanguage: PlayerLanguage?
    @State private var titleButtonGroup: UInt64?
    @State private var launchClicks = 0
    @State private var observedOpacity = false
    @State private var loggedLayerIssues: Set<String> = []
    @State private var loggedLayerTraceSteps: Set<Int> = []
    @State private var loggedCenterTextAlphas: Set<UInt8> = []
    @State private var choiceCursor = 0
    @State private var session: PlayerSession?
    @State private var history: [ScriptMachine.DialogueHistoryLine] = []
    @State private var showingHistory = false
    @State private var historySpeech: (UInt64,AVAudioPlayer,UUID)?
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
    @State private var firstKeyFocus: UInt64?
    @State private var firstKeyMouseLocation = CGPoint.zero
    @State private var pendingFirstDisplay: DisplayConfigurationHostRequest?
    @State private var canvasPointer: CGPoint?
    @State private var soundBarSliderDrafts: [UInt64: Double] = [:]
    @FocusState private var loadMenuFocused: Bool
    @State private var buttonAudioTask: Task<Void, Never>?
    @State private var sceneAudioPlayer: AVAudioPlayer?
    @State private var sceneAudioID: UUID?
    @State private var buttonAudioPlayer: AVAudioPlayer?
    @State private var buttonGain: Float = 1
    @State private var buttonAudioCompletion: PlayerAudioCompletion?
    @State private var video: AVPlayer?
    @State private var movieStartedNS: UInt64?
    @State private var cutinVideo: AVPlayer?
    @State private var cutinPausedForLoad = false
    @State private var cutinObservedOpacity: UInt8?
    @State private var cutinMovie: PlayerMovie?
    @State private var cutinWork: Task<Void, Never>?
    @State private var cutinStatus: NSKeyValueObservation?
    @State private var cutinFailure: String?
    @State private var videoPaused = false
    @State private var pendingMovieCompletion: Int32?
    @State private var videoStatus: NSKeyValueObservation?
    @State private var displayedPlaybackIdentity: UUID?
    @State private var audio: [UInt64: AVAudioPlayer] = [:]
    @State private var firstPausedTrack: UUID?
    @State private var pausedStoryVoice: (channel: UInt64, player: AVAudioPlayer)?
    @State private var audioSources: [UInt64: ScriptLocation] = [:]
    @State private var audioPlaybackSteps: [UInt64: Int] = [:]
    @State private var audioCompletions: [UInt64: PlayerAudioCompletion] = [:]
    @State private var audioGains: [UInt64: Float] = [:]
    @State private var categoryGains: [UInt64: Float] = [:]
    @State private var audioFilters: [UInt64: FifthAudioFilter] = [:]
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
        var appliedVolumeSample: (start: Float, elapsed: Double)?
    }
    @State private var soundFades: [SoundFade: RunningSoundFade] = [:]

    private var playerMenuContext: PlayerMenuContext {
        var titleItems: [PlayerMenuItem] = []
        var playbackItems: [PlayerMenuItem] = []
        var loadPages: [PlayerMenuItem] = []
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
            if frame.fifth || frame.second, !frame.isSystemLoadFrame, frame.windowSaveButton != nil,
               frame.status.phase == .waitingForEvent, !frame.isWaitingForLoadConfirmation {
                playbackItems.append(.init(id: "player.quickSave", title: "快速保存",
                    enabled: work == nil && frame.canDispatchQuickSave) { send(.quickSave) })
                playbackItems.append(.init(id: "player.quickLoad", title: "快速读取",
                    enabled: work == nil && frame.canDispatchQuickLoad && frame.hasQuickSlot) { send(.quickLoad) })
            }
            if frame.first, !frame.isSystemLoadFrame, frame.canHideFirstWindow || frame.dialogueWindowHidden {
                playbackItems.append(.init(id: "player.first.view",
                    title: frame.dialogueWindowHidden ? "恢复对话窗口" : "隐藏对话窗口",
                    enabled: work == nil || runningIdleTimer) { send(.toggleFirstWindow) })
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
            if frame.secondCanAdvance, frame.secondAutoAvailable, !secondAdvancing {
                playbackItems.append(.init(id:"player.second.auto",title:frame.dialogueAutoActive ? "停止自动播放" : "自动播放",
                    enabled:work == nil || runningIdleTimer, isSelected:frame.dialogueAutoActive) { send(.secondAuto) })
            }
            if SecondLocalLaunch.isBundled, secondAdvancing {
                playbackItems.append(.init(id:"player.forward.stop",title:"停止快进",enabled:true, perform:cancelSecondForward))
            } else if frame.secondCanAdvance {
                playbackItems.append(.init(id:"player.forward.all",title:"快进全部",enabled:work == nil || runningIdleTimer) {
                    requestSecondForward(readOnly:false)
                })
                playbackItems.append(.init(id:"player.forward.read",title:"仅快进已读",enabled:work == nil || runningIdleTimer) {
                    requestSecondForward(readOnly:true)
                })
            }
            if frame.dialogueFastForwardActive {
                playbackItems.append(.init(id: "player.stopFastForward", title: "停止快进", enabled: true) {
                    Task { await session?.stopDialogueFastForward() }
                })
            }
            if frame.isSystemLoadFrame, !frame.isWaitingForLoadConfirmation {
                if let cancel = frame.layers.first(where: { frame.loadCancelButton == $0.id }) {
                    playbackItems.append(.init(id: "player.load.back", title: frame.first || frame.fifth ? "返回" : "返回标题", enabled: work == nil) {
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
        if (FifthLocalLaunch.isBundled || SecondLocalLaunch.isBundled) && !FifthLocalLaunch.selfCheck && !SecondLocalLaunch.checking, let active = currentReplay?.saveURL {
            if state?.fifthTitleMenu == true && state?.canStartFromTitle == true {
                if let chinese = launch?.simplifiedChineseSaves {
                    let onChinese = active == chinese
                    playbackItems.append(.init(id: "player.story.zh", title: "简体中文（独立进度）",
                        enabled: work == nil && !onChinese, isSelected: onChinese) {
                        switchPlayback(to: .fifthBank(.chinese))
                    })
                    playbackItems.append(.init(id: "player.story.ja", title: "日本語（独立进度）",
                        enabled: work == nil && onChinese, isSelected: !onChinese) {
                        switchPlayback(to: .fifthBank(.local))
                    })
                } else {
                    let onCopy = active.lastPathComponent == "OriginalProgress"
                    playbackItems.append(.init(id: "player.saveBank.local", title: "本机独立进度",
                        enabled: work == nil && onCopy, isSelected: !onCopy) {
                        if onCopy { switchPlayback(to: .fifthBank(.local)) }
                    })
                    playbackItems.append(.init(id: "player.saveBank.copy", title: "原版进度副本",
                        enabled: work == nil && !onCopy, isSelected: onCopy) {
                        if !onCopy { switchPlayback(to: .fifthBank(.imported)) }
                    })
                }
            }
            playbackItems.append(.init(id: "player.saveFolder", title: "在访达中显示当前存档", enabled: true) {
                NSWorkspace.shared.open(active)
            })
        }
        playbackItems.append(.init(id: "player.history", title: "对话记录",
                                   enabled: (work == nil || SecondLocalLaunch.isBundled && runningIdleTimer) &&
                                    !secondAdvancing && session != nil && video == nil, perform: openHistory))
        if let video {
            playbackItems.append(.init(id: "player.movie", title: videoPaused ? "继续影片" : "暂停影片", enabled: true) {
                if videoPaused { video.play() } else { video.pause() }
                videoPaused.toggle()
            })
        }
        playbackItems.append(.init(id: "player.diagnostics", title: "运行诊断", enabled: state != nil) {
            showingDiagnostics = true
        })
        if !BundledPlayer.active {
            playbackItems.append(.init(id: "player.stop", title: "停止试玩",
                                       enabled: work != nil || session != nil, perform: stopSession))
        }
        var languages: [PlayerMenuItem] = []
        if let frame = state, (FirstLocalLaunch.isBundled && FirstLocalLaunch.offersChinese && frame.first) ||
            (SecondLocalLaunch.isBundled && frame.second) {
            let selected: PlayerLanguage = frame.firstChinese || frame.secondChinese ? .chinese : .japanese
            let prefix = frame.first ? "player.first.language." : "player.second.language."
            for choice in PlayerLanguage.allCases {
                languages.append(.init(id: prefix + choice.rawValue,
                    title: choice.label, enabled: frame.canStartFromTitle && !frame.isSystemLoadFrame &&
                    !frame.isWaitingForLoadConfirmation && work == nil && selected != choice,
                    isSelected: selected == choice) {
                    switchPlayback(to: .language(choice))
                })
            }
        }
        return .init(titleItems: titleItems, playbackItems: playbackItems, loadPages: loadPages, languages: languages)
    }

    var body: some View {
        let bundledPlayer = BundledPlayer.active
        VStack(spacing: 8) {
            if session == nil, !bundledPlayer {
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
            if state == nil, work != nil || (bundledPlayer && issue == nil) {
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
                            state.dialogueFastForwardActive || state.canHideFirstWindow || state.firstAlbumViewer ||
                            (state.first && state.canOpenDialogueLog) || state.firstMenuCancel != nil {
                            let dragTarget = state.dialogueLogScrollbar.flatMap { bar -> PlayerCanvasPointerInput.DragTarget? in
                                guard !bar.locked, bar.maximum > 0 else { return nil }
                                let track = CGRect(x: Int(bar.x), y: Int(bar.y),
                                    width: Int(ScriptMachine.DialogueLogScrollbar.trackWidth),
                                    height: Int(bar.railHeight))
                                guard let thumb = state.layers.first(where: { $0.id == PlayerLayer.logScrollbarThumbID }) else { return nil }
                                return .init(track: track, thumb: thumb.bounds)
                            }
                            PlayerCanvasPointerInput(dragTarget: dragTarget,
                                onWheel: wheelHandler(for: state),
                                onDrag: state.isDialogueLogFrame ? { send(.dragDialogueLogScrollbar($0)) } : nil,
                                onSecondaryClick: secondaryHandler(for: state),
                                onDialogueTab: firstLogHandler(for: state),
                                stopFastForwardTarget: state.layers.first(where: { $0.isFastForwardButton })?.bounds,
                                onStopFastForward: state.dialogueFastForwardActive
                                    ? { Task { await session?.stopDialogueFastForward() } } : nil)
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
                                        finishMoviePlayback(item, natural:false)
                                    } else {
                                        Task { await session.requestStartupSkip(steps: result.steps) }
                                    }
                                }
                        }
                    }
                    .overlay {
                        if state.canRevealLine, let session {
                            Button {
                                Task { await session.revealCurrentLine(step: result.steps) }
                            } label: {
                                Color.clear.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .keyboardShortcut(.space, modifiers: [])
                            .accessibilityLabel("显示整句对白")
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if state.fifth, state.waitingForClick,
                           result.currentLocation?.sourceFile == "data9.pack/scenario/name/name.s",
                           result.currentLocation?.lineNumber == 142 {
                            Text("点击画面或按空格键输入姓名")
                                .font(.callout)
                                .foregroundStyle(.white.opacity(0.85))
                                .padding(.bottom, 50)
                                .allowsHitTesting(false)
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
                                                if state.first, state.choicesOnCanvas {
                                                    ForEach(state.choices, id: \.self) { choice in
                                                        if let label = state.choiceText[choice],
                                                           let layer = state.layers.first(where: { state.choiceButtons[$0.id] == choice }) {
                                                            let rect = PlayerViewport(accessibilityGeometry.size).displayRect(layer.bounds)
                                                            Button(label) {
                                                                playButtonAudio(state.buttonSounds[layer.id]?[1])
                                                                send(.choice(choice))
                                                            }
                                                            .accessibilityIdentifier("player.choice.\(choice)")
                                                            .frame(width: rect.width, height: rect.height)
                                                            .position(x: rect.midX, y: rect.midY)
                                                        }
                                                    }
                                                }
                                                if state.dialogOnCanvas {
                                                    ForEach(state.loadConfirmationButtons.keys.sorted(), id: \.self) { id in
                                                        if let yes = state.loadConfirmationButtons[id],
                                                           let layer = state.layers.first(where: { $0.id == id }) {
                                                            let bounds = PlayerViewport(accessibilityGeometry.size)
                                                                .displayRect(layer.bounds)
                                                            Button(yes ? "是" : "否") {
                                                                playButtonAudio(state.buttonSounds[id]?[1])
                                                                send(.loadConfirmation(yes))
                                                            }
                                                            .accessibilityIdentifier(yes ? "player.answer.yes" : "player.answer.no")
                                                            .frame(width: bounds.width, height: bounds.height)
                                                            .position(x: bounds.midX, y: bounds.midY)
                                                        }
                                                    }
                                                }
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
                                                    let bounds = PlayerViewport(accessibilityGeometry.size)
                                                        .displayRect(state.interactiveTrack(bar))
                                                    Slider(value: soundBarSliderBinding(bar), in: 0...Double(bar.maximum),
                                                           onEditingChanged: { editing in
                                                        if !editing { commitSoundBarSlider(bar) }
                                                    }) {
                                                        Text(label)
                                                    }
                                                    .accessibilityLabel(Text(label))
                                                    .accessibilityIdentifier("player.soundmodeBar.\(bar.handle)")
                                                    .disabled((work != nil && !(state.first && state.musicRoom && runningIdleTimer)) ||
                                                              bar.locked || bar.maximum <= 0)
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
                                            ForEach(state.soundmodeBarControls.filter { ($0.knob != nil || state.musicRoom) && !$0.locked }) { bar in
                                                let bounds = PlayerViewport(hitGeometry.size)
                                                    .displayRect(state.interactiveTrack(bar))
                                                Color.clear
                                                    .contentShape(Rectangle())
                                                    .gesture(DragGesture(minimumDistance: 0).onEnded { event in
                                                        guard bounds.width > 0, event.location.x.isFinite else { return }
                                                        let localX = min(max(0, event.location.x), bounds.width)
                                                        let x = Int32((localX / bounds.width * CGFloat(bar.trackSize.x)).rounded())
                                                        guard let geometry = BarPointerGeometry(
                                                            knobLength: bar.knob == nil ? 0 : 32, trackLength: bar.trackSize.x,
                                                            maximum: bar.maximum),
                                                            let value = geometry.value(pointer: x, origin: 0, rounding: .nearestEven),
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
                                                   layer.opacity > 0, !layer.firstTitleEntering,
                                                   !state.dialogueWindowHidden || !layer.isWindowControl,
                                                   !layer.isUpperDialogueMenu || upperDialogueMenuVisible(state) {
                                                    let hitBounds = layer.bounds.intersection(canvasBounds)
                                                    if !hitBounds.isNull, !hitBounds.isEmpty {
                                                        let bounds = PlayerViewport(hitGeometry.size).displayRect(hitBounds)
                                                        let label: String = {
                                                            if let title = state.titleButtonLabels[handle] { return title }
                                                            switch target.array {
                                                            case "screenbutton": return target.index == (state.first ? 0 : 1) ? "全屏模式" : "窗口模式"
                                                            case "qualitybutton": return target.index == (state.hasGameControls ? 0 : 1) ? "高画质" : "低画质"
                                                            case "voicebutton" where state.first && state.isDialogueLogFrame:
                                                                return "重播第 \(target.index + 1) 条语音"
                                                            case "voicebutton": return "角色语音 \(target.index + 1)"
                                                            case "soundtestbutton": return "试听 \(target.index + 1)"
                                                            case "button" where state.first && target.index == 2: return "返回"
                                                            case "button" where (state.hasGameControls) && target.index == 0: return "返回"
                                                            case "button" where state.first && target.index == 1 &&
                                                                state.status.currentLocation?.sourceFile.contains("/script/config/") == true:
                                                                return "恢复默认设置"
                                                            case "button" where (state.fifth || state.second) && !state.isSystemLoadFrame:
                                                                switch target.index {
                                                                case 1: return "音乐鉴赏"
                                                                case 2: return "回想"
                                                                case 3: return "CG 鉴赏"
                                                                default: return "界面按钮 \(target.index + 1)"
                                                                }
                                                            case "soundbutton": return "曲目 \(target.index + 1)"
                                                            case "controlbutton":
                                                                switch target.index {
                                                                case 0: return "上一曲"
                                                                case 1: return SecondLocalLaunch.isBundled ? "播放或停止" : "播放或暂停"
                                                                case 2: return "下一曲"
                                                                case 3: return "循环模式"
                                                                default: return "播放控制"
                                                                }
                                                            case "thumbutton":
                                                                return state.status.currentLocation?.sourceFile.contains("/memorymode/") == true ||
                                                                    state.status.currentLocation?.sourceSHA256 == ScriptMachine.firstReplayPage
                                                                    ? "回想 \(target.index + 1)" : "CG 缩略图 \(target.index + 1)"
                                                            case "viewbutton" where state.first && (0...3).contains(target.index):
                                                                return ["上一张", "缩放", "返回图册", "下一张"][Int(target.index)]
                                                            case "viewbutton": return "查看器按钮 \(target.index + 1)"
                                                            case "pagebutton":
                                                                return state.isSystemLoadFrame ? "存档第 \(target.index + 1) 页" :
                                                                    "CG 第 \(target.index + 1) 页"
                                                            case "font_configbutton": return "选择字体"
                                                            case "systembutton": return "系统信息"
                                                            case "clickvoicebutton": return target.index == (state.first || state.second ? 1 : 0) ? "点击时停止语音" : "点击时继续语音"
                                                            case "voicestaybutton": return target.index == (state.second ? 1 : 0) ? "等待语音播放完毕" : "不等待语音播放完毕"
                                                            case "extendbutton" where state.fifth && state.isDialogueLogFrame:
                                                                return "加载更早的对白"
                                                            case "button" where state.isDialogueLogFrame:
                                                                return target.index == 2 ? "返回剧情" : "记录按钮 \(target.index + 1)"
                                                            case "button" where state.isSystemLoadFrame && (state.fifth || SecondLocalLaunch.isBundled):
                                                                if target.index == 0 { return "返回" }
                                                                if state.status.currentLocation?.sourceFile.contains("/config/") == true {
                                                                    switch target.index {
                                                                    case 1: return "恢复默认设置"
                                                                    case 2: return "返回标题"
                                                                    case 3: return "退出游戏"
                                                                    default: break
                                                                    }
                                                                }
                                                                return target.index == 1 ? "返回标题" : "退出游戏"
                                                            case "textskipbutton": return target.index == 1 ? "仅快进已读文字" : "快进全部文字"
                                                            case "sysbutton":
                                                                if state.first {
                                                                    switch target.index {
                                                                    case 0: return "设置"
                                                                    case 1: return "自动模式"
                                                                    case 2: return "快进"
                                                                    case 3: return "读取存档"
                                                                    case 4: return "保存存档"
                                                                    default: break
                                                                    }
                                                                }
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
                                                            if state.first, let index = state.titleButtons[handle] {
                                                                send(.canvasClick(x: x, y: y, titleButton: index))
                                                            } else {
                                                                send(.scriptButtonClick(x: x, y: y,
                                                                    array: target.array, index: target.index))
                                                            }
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
                                    .overlay {
                                        if let handle = firstKeyFocus, state.firstKeyAction(handle) != nil,
                                           let layer = state.layers.last(where: { $0.id == handle }) {
                                            let bounds = PlayerViewport(geometry.size).displayRect(layer.bounds)
                                            RoundedRectangle(cornerRadius: 4)
                                                .stroke(.white, lineWidth: 2)
                                                .shadow(color: .black, radius: 2)
                                                .frame(width: bounds.width + 4, height: bounds.height + 4)
                                                .position(x: bounds.midX, y: bounds.midY)
                                                .allowsHitTesting(false).accessibilityHidden(true)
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
                                        if pendingFirstDisplay == nil { firstKeyFocus = nil }
                                    }
                                    .focusable(state.hasGameControls || state.acceptsLoadEscape || state.canOpenDialogueLog)
                                    .focusEffectDisabled(state.hasGameControls)
                                    .focused($loadMenuFocused)
                                    .onChange(of: state.hasGameControls || state.acceptsLoadEscape || state.canOpenDialogueLog, initial: true) { _, active in
                                        loadMenuFocused = active
                                    }
                                    .onKeyPress(keys: [.space, .return]) { press in
                                        guard state.hasGameControls else { return .ignored }
                                        if press.key == .return, let handle = firstKeyFocus,
                                           let action = state.firstKeyAction(handle) {
                                            playButtonAudio(state.buttonSounds[handle]?[1])
                                            send(action)
                                            return .handled
                                        }
                                        if state.first, press.key == .space, state.canHideFirstWindow || state.dialogueWindowHidden {
                                            send(.toggleFirstWindow)
                                            return .handled
                                        }
                                        #if TITLE05_LOG
                                        if state.isDialogueLogFrame, press.key == .return, !state.isWaitingForLoadConfirmation {
                                            send(.navigateDialogueLog(.voice))
                                            return .handled
                                        }
                                        #endif
                                        if state.isWaitingForLoadConfirmation {
                                            if press.key == .return { send(.loadConfirmation(true)) }
                                        } else if !state.isSystemLoadFrame, !state.waitingForChoice,
                                                  state.titleButtons.isEmpty, !state.isTerminal,
                                                  state.waitingForClick || state.status.phase == .waitingForEvent {
                                            send(.click)
                                        } else { return .ignored }
                                        return .handled
                                    }
                                    .onKeyPress(characters: .decimalDigits) { press in
                                        guard state.choicesOnCanvas, let n = Int32(press.characters),
                                              n > 0, state.choices.contains(n - 1) else { return .ignored }
                                        send(.choice(n - 1))
                                        return .handled
                                    }
                                    .onKeyPress(.tab) {
                                        if SecondLocalLaunch.isBundled, state.secondCanAdvance {
                                            openHistory()
                                            return .handled
                                        }
                                        if state.first { return .ignored }
                                        if state.fifth, state.isDialogueLogFrame, !state.isWaitingForLoadConfirmation {
                                            send(.loadMenuEscape)
                                            return .handled
                                        }
                                        guard state.canOpenDialogueLog else { return .ignored }
                                        send(.openDialogueLog(playback: state.playbackIdentity, steps: state.status.steps))
                                        return .handled
                                    }
                                    .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .pageUp, .pageDown]) { press in
                                        let horizontal = press.key == .leftArrow || press.key == .rightArrow
                                        if !horizontal, state.firstAlbumViewer || state.albumViewer {
                                            send(.albumViewerKey(press.key == .upArrow || press.key == .pageUp ? 0x400f0 : 0x400f1))
                                            return .handled
                                        }
                                        if state.first, horizontal || !state.isDialogueLogFrame,
                                           moveFirstFocus(press.key, in: state) { return .handled }
                                        guard state.isDialogueLogFrame else { return .ignored }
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
                                        if let cancel = state.firstMenuCancel {
                                            send(cancel)
                                            return .handled
                                        }
                                        if state.first && state.dialogueWindowHidden {
                                            send(.toggleFirstWindow)
                                            return .handled
                                        }
                                        if state.canOpenFirstConfig, let pair = state.stopCallbackButtons.first(where: {
                                            $0.value.array == "sysbutton" && $0.value.index == 0
                                        }), let control = state.layers.first(where: { $0.id == pair.key }) {
                                            send(.scriptButtonClick(x: Int32(control.bounds.midX), y: Int32(control.bounds.midY),
                                                                    array: pair.value.array, index: 0))
                                            return .handled
                                        }
                                        if state.firstAlbumViewer || state.albumViewer {
                                            send(.albumViewerKey(0x1001b))
                                            return .handled
                                        }
                                        if state.hasGameControls, !state.canStartFromTitle, !state.titleButtons.isEmpty,
                                           let item = state.titleButtonLabels.first(where: { $0.value == "返回" }),
                                           let index = state.titleButtons[item.key],
                                           let layer = state.layers.first(where: { $0.id == item.key }) {
                                            send(.canvasClick(x: Int32(layer.bounds.midX), y: Int32(layer.bounds.midY),
                                                              titleButton: index))
                                            return .handled
                                        }
                                        if state.fifth || SecondLocalLaunch.isBundled, !state.acceptsLoadEscape,
                                           let source = state.status.currentLocation?.sourceFile.lowercased(),
                                           ["/script/config/", "/script/memorymode/", "/script/replaymode/", "/script/albummode/", "/script/soundmode/"]
                                             .contains(where: source.contains),
                                           let target = state.stopCallbackButtons.first(where: {
                                               $0.value.array == "button" && $0.value.index == 0
                                           }), let layer = state.layers.first(where: { $0.id == target.key }) {
                                            send(.scriptButtonClick(x: Int32(layer.bounds.midX), y: Int32(layer.bounds.midY),
                                                                    array: target.value.array, index: target.value.index))
                                            return .handled
                                        }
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
                }
                let unpositioned = state.dialogueWindowHidden ? [] : state.messageLayers.filter { $0.isVisible && $0.canvasBounds == nil }.map(\.text)
                if !state.choicesOnCanvas && !unpositioned.isEmpty && !(state.fifth && state.messageLayers.contains(where: { $0.canvasBounds != nil && $0.isVisible })) {
                    ScrollView {
                        Text(unpositioned.joined(separator: "\n"))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 220)
                }
                if state.isWaitingForLoadConfirmation && !state.dialogOnCanvas {
                    HStack {
                        Button(state.isWaitingForFirstDefaultsConfirmation ? "恢复默认设置" :
                            state.isWaitingForTitleResetConfirmation ? "返回标题" :
                            state.isWaitingForTitleQuitConfirmation ? "退出" :
                            (state.isWaitingForSaveDeletionConfirmation ? "删除此存档" :
                                (state.isSystemSaveTask ? "覆盖此存档" : "读取此存档"))) {
                            send(.loadConfirmation(true))
                        }
                        Button(state.isWaitingForFirstDefaultsConfirmation || state.isWaitingForTitleResetConfirmation ? "取消" :
                            state.isWaitingForTitleQuitConfirmation ? "取消退出" :
                            (state.isWaitingForSaveDeletionConfirmation ? "取消删除" :
                                (state.isSystemSaveTask ? "取消保存" : "取消读取"))) {
                            send(.loadConfirmation(false))
                        }
                    }
                    .disabled(work != nil)
                }
                if !state.isSystemLoadFrame, !state.choices.isEmpty, !state.choicesOnCanvas {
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
                } else if !state.fifth && !state.second && !state.isWaitingForLoadConfirmation && !state.waitingForChoice && state.titleButtons.isEmpty && state.stopCallbackButtons.isEmpty &&
                            (result.phase == .waitingForEvent || state.waitingForClick) {
                    Button(state.dialogueWindowHidden ? "恢复对话窗口" : "继续") { send(.click) }
                        .keyboardShortcut(.space, modifiers: [])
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
        .overlay { secondForwardView }
        .padding(bundledPlayer || state?.fifth == true ? 0 : 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(bundledPlayer ? Color.black : Color.clear)
        .preferredColorScheme(bundledPlayer ? .dark : nil)
        .playerTitle(chinese: state?.firstChinese == true || state?.secondChinese == true)
        .focusedSceneValue(\.playerMenu, playerMenuContext)
        .sheet(item: $settingsPanel) { panel in
            FifthSettings(panel: panel, initial: state?.fifthFont, first: state?.first == true,
                          chinese: state?.firstChinese == true || state?.secondChinese == true) { font in
                send(.chooseFont(font))
            }
        }
        .sheet(isPresented: Binding(get: { state?.textInput != nil }, set: { _ in })) {
            if let request = state?.textInput {
                FifthNameDialog(request: request) { text, confirmed in
                    send(.submitText(text, confirmed))
                }
            }
        }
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
        .frame(minWidth: 640, minHeight: bundledPlayer || FifthRoute.selected != nil ? 360 : 400)
        .task {
            guard let launch, !launched else { return }
            launched = true
            do {
                let assets = try SafeDirectory(launch.assets)
                var bank = launch.simplifiedChineseSaves ?? launch.saveURL
                if launch.simplifiedChineseSaves == nil, FifthLocalLaunch.isBundled, !FifthLocalLaunch.selfCheck,
                   FifthRoute.selected == nil, preferImported, let local = bank {
                    do {
                        let folders = FifthSaveLibrary(game: launch.game, local: local)
                        if let previous = try folders.existingCopy() { bank = previous }
                        else { preferImported = false }
                    } catch {
                        preferImported = false
                        FileHandle.standardError.write(Data("player_copy_selection_issue=\(error)\n".utf8))
                    }
                }
                openReplay(assets: assets, replayURL: launch.replay, gameURL: launch.game,
                           ffmpeg: launch.ffmpeg, saveURL: bank)
            } catch {
                issue = String(describing: error)
                FileHandle.standardError.write(Data("player_error=\(String(describing: error))\n".utf8))
            }
        }
        .task(id: state?.firstAlbumViewer == true) {
            var last: CGPoint?
            while state?.firstAlbumViewer == true && !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(34)) } catch { return }
                guard state?.firstAlbumViewer == true, issue == nil else { return }
                guard work == nil, !showingHistory, let point = canvasPointer, point != last,
                      state?.layers.contains(where: { $0.scaleXPercent > 100 && $0.image.width >= 640 }) == true
                else { continue }
                last = point
                send(.albumPointer(x: Int32(point.x), y: Int32(point.y)))
            }
        }
        .task(id: state?.musicRoom == true) {
            // The script refreshes the seek caption every fourth idle event,
            // and checks for the real end of the active track in that callback.
            #if TITLE05_CHECKS
            if ProcessInfo.processInfo.environment["MANGEKYOU_GUI_ACTIONS"]?.contains("fast") == true { return }
            #endif
            while state?.musicRoom == true, !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(125)) } catch { return }
                guard state?.musicRoom == true, issue == nil else { return }
                if work == nil && !showingHistory {
                    #if TITLE05_CHECKS
                    if auditInputScheduled { continue }
                    #endif
                    let point = canvasPointer ?? CGPoint(x: 640, y: 360)
                    send(.musicRefresh(x: Int32(point.x), y: Int32(point.y)))
                }
            }
        }
        .sheet(isPresented: $showingHistory, onDismiss: {
            history = []
            resumeHistorySpeech()
        }) {
            if SecondLocalLaunch.isBundled {
                SecondHistoryView(lines:history,gain:masterGain) { voice in
                    guard let session else { throw ResourceError.rejected("second_history_session") }
                    return try await session.secondHistoryAudio(voice)
                }
            } else {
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
        }
        .background {
            PlayerWindowCloseHook(applicationExit: applicationExit,
                                  managedSaveRoot: currentReplay?.saveURL?.resolvingSymlinksInPath().standardizedFileURL.path.lowercased(),
                                  probeClose: shouldProbeExit(launch?.checkWindowClose),
                                  probeApplicationQuit: shouldProbeExit(launch?.checkApplicationQuit),
                                  prepareClose: prepareWindowClose,
                                  displayConfigurationRequest: pendingFirstDisplay ?? state?.displayConfigurationHostRequest,
                                  displayConfigurationApplied: { revision, fullScreenValue, refreshed in
                                      guard let session else { return }
                                      Task { @MainActor in
                                          do {
                                              let applied = try await session.acknowledgeDisplayConfigurationHost(
                                                  revision: revision, fullScreenValue: fullScreenValue,
                                                  refreshed: refreshed)
                                              if pendingFirstDisplay?.revision == revision {
                                                  pendingFirstDisplay = nil
                                                  firstKeyMouseLocation = NSEvent.mouseLocation
                                                  guard applied.displayConfigurationHostRequest == nil else {
                                                      throw ResourceError.rejected("first_display_not_applied")
                                                  }
                                                  show(applied)
                                              } else {
                                                  state = applied
                                              }
                                          } catch {
                                              if pendingFirstDisplay?.revision == revision { pendingFirstDisplay = nil }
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
        .onChange(of: masterVolume) { _, _ in masterVolumeChanged() }
        .onChange(of: isMuted) { _, _ in masterVolumeChanged() }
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
            if let item = notification.object as? AVPlayerItem { finishMoviePlayback(item, natural:true) }
        }
    }

    private func finishMoviePlayback(_ item: AVPlayerItem, natural: Bool) {
            guard item === video?.currentItem, let movie = state?.movie else { return }
            let seconds = item.duration.seconds
            guard seconds.isFinite, seconds > 0, seconds <= PlayerMovie.maximumDuration else {
                failVideo("影片时长无法确认")
                return
            }
            if let source = state?.movieRequest?.resource, FifthRoute.selected != nil {
                let now = DispatchTime.now().uptimeNanoseconds
                let interval = movieStartedNS.map { Double(now - $0) / 1_000_000_000 } ?? -1
                let point = item.currentTime().seconds
                FifthRoute.record("movieEnd",["source":source.sourceSHA256,"natural":natural,
                    "duration":seconds,"wall":interval,"position":point.isFinite ? point : -1,
                    "ready":item.status == .readyToPlay, "muted":video?.volume == 0])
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

    private func moveFirstFocus(_ key: KeyEquivalent, in frame: PlayerState) -> Bool {
        let code: Int32
        switch key {
        case .leftArrow: code = 0x25
        case .upArrow: code = 0x26
        case .rightArrow: code = 0x27
        case .downArrow: code = 0x28
        default: return false
        }
        guard !showingHistory, settingsPanel == nil, !frame.dialogueWindowHidden, pendingFirstDisplay == nil
        else { return false }
        if frame.canStartFromTitle && titleMenuVisible != true {
            titleMenuVisible = true
            send(.titlePointer(x: 1100, y: 360))
            return true
        }
        guard let handle = frame.firstKeyTarget(code, from: firstKeyFocus) else { return false }
        firstKeyFocus = handle
        firstKeyMouseLocation = NSEvent.mouseLocation
        if FirstLocalLaunch.isChecking {
            writeDisplayConfigurationTrace("player_first_key_focus key=\(code) handle=\(handle) tab=\(frame.firstMenuKeys?.order[handle] ?? -1)")
        }
        if hoveredButton != handle {
            hoveredButton = handle
            playButtonAudio(frame.buttonSounds[handle]?[0])
        }
        return true
    }

    private func updateHoveredButton(_ point: CGPoint?, state: PlayerState) {
        if let handle = firstKeyFocus, state.firstKeyAction(handle) != nil { return }
        let hovered = (state.dialogueWindowHidden ? nil : point).flatMap { location in
            state.layers.last {
                (!state.isSystemLoadFrame || (state.isWaitingForLoadConfirmation
                    ? state.loadConfirmationButtons[$0.id] != nil :
                        state.systemTaskMenuButtons.contains($0.id) || state.stopCallbackButtons[$0.id] != nil)) &&
                    (!$0.isUpperDialogueMenu || upperDialogueMenuVisible(state)) &&
                    ($0.hoverImage != nil || state.buttonSounds[$0.id] != nil) && $0.containsInteractivePoint(location)
            }?.id
        }
        if hovered != hoveredButton {
            hoveredButton = hovered
            if let hovered { playButtonAudio(state.buttonSounds[hovered]?[0]) }
        }
    }

    private func firstLogHandler(for frame: PlayerState) -> (() -> Void)? {
        guard frame.first, !frame.isWaitingForLoadConfirmation, !showingHistory,
              frame.isDialogueLogFrame || frame.canOpenDialogueLog else { return nil }
        return {
            if FirstLocalLaunch.isChecking {
                writeDisplayConfigurationTrace("player_first_log_tab closing=\(frame.isDialogueLogFrame) steps=\(frame.status.steps)")
            }
            if frame.isDialogueLogFrame { send(.loadMenuEscape) }
            else { send(.openDialogueLog(playback: frame.playbackIdentity, steps: frame.status.steps)) }
        }
    }

    private func wheelHandler(for state: PlayerState) -> ((Int32) -> Void)? {
        if state.isDialogueLogFrame { return { send(.scrollDialogueLog($0)) } }
        if state.firstAlbumViewer {
            return { delta in
                if work == nil { send(.albumViewerKey(delta > 0 ? 0x400f0 : 0x400f1)) }
            }
        }
        guard state.first, state.canOpenDialogueLog else { return nil }
        return { delta in
            if delta > 0 { send(.openDialogueLog(playback: state.playbackIdentity, steps: state.status.steps)) }
        }
    }

    private func secondaryHandler(for state: PlayerState) -> (() -> Void)? {
        if let cancel = state.firstMenuCancel { return { send(cancel) } }
        if (state.first || state.fifth) && state.isDialogueLogFrame && !state.isWaitingForLoadConfirmation {
            return { send(.loadMenuEscape) }
        }
        if (state.dialogueWindowHidden || state.dialogueAutoActive) && !state.isSystemLoadFrame {
            return { send(.restoreDialogueWindow) }
        }
        if state.canHideFirstWindow { return { send(.toggleFirstWindow) } }
        return nil
    }

    private func upperDialogueMenuVisible(_ state: PlayerState) -> Bool {
        guard let point = canvasPointer, (0..<100).contains(point.y) else { return false }
        return !state.dialogueWindowHidden && !state.isSystemLoadFrame &&
            state.messageLayers.contains { $0.isVisible && $0.canvasBounds != nil }
    }

    private func updatePointer(_ point: CGPoint?, state: PlayerState) {
        if FifthRoute.selected != nil { return }
        #if TITLE05_CHECKS
        // A physical pointer parked over the test window must not race the
        // scripted UI checks. Manual window verification still uses hover.
        if ProcessInfo.processInfo.environment["MANGEKYOU_GUI_ACTIONS"]?.contains("do=") == true { return }
        #endif
        // Resizing or switching spaces changes the local coordinates under a
        // stationary cursor. Only genuine pointer motion ends key navigation.
        if firstKeyFocus != nil, pendingFirstDisplay == nil, NSEvent.mouseLocation != firstKeyMouseLocation {
            firstKeyFocus = nil
        }
        canvasPointer = point
        updateHoveredButton(point, state: state)
        guard !SecondLocalLaunch.isBundled, state.canStartFromTitle || state.fifthTitleMenu else { return }
        let x = Int32(point?.x ?? 0)
        let y = Int32(point?.y ?? 0)
        // Match the title script's two thresholds, retaining the current state between them.
        guard state.fifth ? (y > 520 || y < 470) : (x > 980 || x < 930) else { return }
        let reveal = state.fifth ? y > 520 : x > 980
        guard titleMenuVisible != reveal, work == nil else { return }
        titleMenuVisible = reveal
        send(.titlePointer(x: x, y: y))
    }

    private func playButtonAudio(_ sound: PlayerButtonAudio?) {
        guard let sound, let session else { return }
        let source = sound.source
        buttonAudioTask?.cancel()
        buttonAudioTask = Task {
            do {
                let bytes = try await session.buttonAudio(source)
                try Task.checkCancellation()
                let player = try AVAudioPlayer(data: bytes)
                buttonGain = sound.gain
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
                if FifthRoute.selected != nil {
                    FifthRoute.record("buttonSound",["source":source.rangeSHA256,"playing":player.isPlaying,
                        "duration":player.duration,"muted":player.volume == 0])
                }
                buttonAudioPlayer?.stop()
                buttonAudioPlayer = player
                buttonAudioCompletion = completion
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, self.session === session else { return }
                FifthRoute.record("error",["kind":"button_playback","issue":String(describing:error)])
                issue = "按钮音效 · \(error)"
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
        guard pendingFirstDisplay == nil else { return }
        if secondAdvancing { cancelSecondForward(); return }
        if SecondLocalLaunch.isBundled, case .click = input, runningIdleTimer, state?.dialogueAutoActive == true {
            deferredSecondControl = .stopAuto
            return
        }
        if SecondLocalLaunch.isBundled, case .openDialogueLog = input { openHistory(); return }
        if SecondLocalLaunch.isBundled, state?.secondCanAdvance == true, state?.secondAutoAvailable == true,
           case .scriptButtonClick(_,_,let buttonGroup,2) = input, buttonGroup.lowercased() == "sysbutton" {
            send(.secondAuto)
            return
        }
        if SecondLocalLaunch.isBundled, state?.secondCanAdvance == true,
           case .scriptButtonClick(_,_,let array,3) = input, array.lowercased() == "sysbutton" {
            requestSecondForward(readOnly: state?.secondOnlyRead == true)
            return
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
        if let state, state.first, state.isSystemLoadFrame, !state.isWaitingForLoadConfirmation,
           state.status.currentLocation?.sourceSHA256 == ScriptMachine.firstConfigurationPage,
           case .scriptButtonClick(_, _, let array, 0) = input,
           state.stopCallbackButtons.values.contains(where: { $0.array == array && $0.index == 0 }) {
            if array == "font_configbutton" { settingsPanel = .typeface; return }
            if array == "systembutton" { settingsPanel = .system; return }
        }
        #if TITLE05_DESKTOP || TITLE02_DESKTOP
        if let state, state.isSystemLoadFrame, !state.isWaitingForLoadConfirmation,
           ((state.fifth && state.status.currentLocation?.sourceSHA256 == "8683107c6c64219d222e04402d635b4d366b3968b7fb9d0b3fd0769e9729e462") ||
            (SecondLocalLaunch.isBundled && state.status.currentLocation?.sourceSHA256 == SecondTitleProfile.configScriptSHA)),
           case .scriptButtonClick(_, _, let array, 0) = input {
            if array == "font_configbutton" { settingsPanel = .typeface; return }
            if array == "systembutton" { settingsPanel = .system; return }
        }
        #endif
        if let work {
            if (runningIdleTimer || (state?.isSystemLoadFrame == true && state?.status.phase == .waitingForEvent)),
               inputDuringIdleTimer == nil {
                switch input {
                case .secondAuto, .scriptButtonClick, .scriptBarValueChange, .canvasClick, .windowViewButton, .restoreDialogueWindow,
                     .toggleFirstWindow, .openDialogueLog, .windowTask,
                     .loadMenuButton, .loadConfirmation, .loadMenuEscape, .firstMenuEscape, .albumViewerKey:
                    inputDuringIdleTimer = input
                    if traceDisplayConfiguration, case .canvasClick(let x, let y, let titleButton) = input {
                        traceDisplayConfigurationEvent(
                            "player_canvas_click_queued=\(x),\(y) title_button:\(titleButton.map(String.init) ?? "nil")")
                    }
                    if traceDisplayConfiguration, case .scriptButtonClick(let x, let y, let array, let index) = input {
                        FileHandle.standardError.write(Data(
                            "player_script_button_queued=\(array):\(index) pointer:\(x),\(y)\n".utf8))
                    }
                    // A music refresh may own a suspended ?sk callback. Let
                    // that short event complete before replaying the input,
                    // or the next click would run inside the old callback.
                    if state?.first != true || (state?.musicRoom != true && state?.firstAlbumViewer != true) {
                        work.cancel()
                    }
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
        case .loadMenuButton, .loadMenuEscape, .chooseFont:
            guard state?.isSystemLoadFrame == true else { return }
        case .firstMenuEscape:
            guard case .firstMenuEscape = state?.firstMenuCancel else { return }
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
        case .timerTick, .dialogueClock, .musicRefresh, .albumPointer:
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
            let configuration = await session.isConfigurationTask
            let dialogueLog = await session.isDialogueLogTask
            if ProcessInfo.processInfo.environment["MANGEKYOU_TRACE_DISPLAY_CONFIGURATION"] == "1",
               case .canvasClick(_, _, let titleButton) = input {
                traceDisplayConfigurationEvent(
                    "player_canvas_click_recovered title_button:\(titleButton.map(String.init) ?? "nil") error:\(String(describing: error)) title_quit:\(titleQuit) dialogue_log:\(dialogueLog)")
            }
            guard await session.recoverFailedSaveLoad() else { throw error }
            if configuration || launch?.checkLoadRecovery == true || launch?.checkExperimentalSaveAdoption == true ||
                launch?.timedWaitSourceSlot != nil || launch?.checkQuickLoadConfirmation != nil ||
                launch?.checkAutosaveRecoveryResponse != nil || (launch != nil && dialogueLog) {
                FileHandle.standardError.write(Data("player_load_recovery_cause=\(error)\n".utf8))
            }
            try Task.checkCancellation()
            try await drive(session)
            try Task.checkCancellation()
            let reason = Self.playbackMessage(String(describing: error))
            if state?.isTerminal == false {
                let message: String
                if configuration {
                    message = state?.fifth == true ? "设置未能应用，已返回游戏。" : "设置未能保存，已返回上一画面。"
                } else if titleQuit {
                    message = "退出失败，已返回标题。"
                } else if dialogueLog {
                    message = "回跳失败，已返回游戏。"
                } else {
                    message = "读取存档失败，已返回游戏。"
                }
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

    #if TITLE05_CHECKS
    private func logProbe(_ command: String, frame: PlayerState) -> PlayerSession.Input? {
        guard frame.isDialogueLogFrame, let bar = frame.dialogueLogScrollbar else { return nil }
        switch command {
        case "logtop": return .dragDialogueLogScrollbar(bar.y)
        case "logbottom": return .dragDialogueLogScrollbar(bar.y + ScriptMachine.DialogueLogScrollbar.trackHeight)
        case "logup": return .navigateDialogueLog(.pageUp)
        case "logdown": return .navigateDialogueLog(.pageDown)
        case "logwheel": return .scrollDialogueLog(-120)
        #if TITLE05_LOG
        case "logreturn": return .navigateDialogueLog(.voice)
        #endif
        case "logvoice":
            let canvas = CGRect(x: 0, y: 0, width: PlayerViewport.width, height: PlayerViewport.height)
            guard let button = frame.layers.first(where: {
                frame.dialogueLogButtons.contains($0.id) && frame.systemTaskSlotAccessibilityLabels[$0.id] == "重播语音" &&
                    canvas.contains($0.bounds) && $0.containsInteractivePoint(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY))
            }) else { return nil }
            return .loadMenuButton(button.id, x: Int32(button.bounds.midX), y: Int32(button.bounds.midY))
        default: return nil
        }
    }

    // The QA build resolves visible handles and sends normal player inputs.
    // There is no direct state mutation or scene jump in this path.
    private func checkFifthControls(_ current: PlayerState) {
        guard current.fifth, !auditInputScheduled,
              current.status.phase == .waitingForEvent || current.waitingForClick,
              let options = ProcessInfo.processInfo.environment["MANGEKYOU_GUI_ACTIONS"],
              let actions = options.components(separatedBy: "do=").dropFirst().first else { return }
        let sequence = actions.split(separator: "|").map(String.init)
        let step = auditInputIndex
        guard sequence.indices.contains(step), step < 100 else { return }
        let command = sequence[step]
        let parts = command.split(separator: ".").map(String.init)
        guard let name = parts.first else { return }
        if options.hasPrefix("logcheck ") {
            let text = current.messageLayers.filter(\.isVisible).map(\.text)
            let digest = (try? JSONEncoder().encode(text))?.sha256Hex ?? "-"
            let more = current.stopCallbackButtons.values.contains { $0.array == "extendbutton" }
            let voice = audio.contains { ScriptMachine.streamSaveChannelIndex($0.key) == 16 && $0.value.isPlaying }
            let row = "audit_log command=\(command) step=\(current.status.steps) log=\(current.isDialogueLogFrame) rows=\(current.messages.count) more=\(more) scroll=\(current.dialogueLogScrollbar?.value ?? -1) max=\(current.dialogueLogScrollbar?.maximum ?? -1) quick=\(current.hasQuickSlot) text=\(digest) storyVoice=\(voice)"
            FileHandle.standardError.write(Data("\(row)\n".utf8))
            if name == "finish" {
                let ok = masterGain == 0 && issue == nil && !current.isSystemLoadFrame && current.canOpenDialogueLog
                FileHandle.standardError.write(Data("audit_log_finished=\(ok)\n".utf8))
                auditInputIndex += 1
                DispatchQueue.main.async { NSApp.terminate(nil) }
                return
            }
        }
        if (name == "copybank" || name == "localbank" || name == "chinesebank"), current.canStartFromTitle {
            auditInputIndex += 1
            let bank: FifthSaveLibrary.Bank = name == "copybank" ? .imported : (name == "chinesebank" ? .chinese : .local)
            switchPlayback(to: .fifthBank(bank))
            return
        }
        let input: PlayerSession.Input?
        if let action = logProbe(command, frame: current) {
            input = action
        } else if name == "click", !current.isSystemLoadFrame, !current.canStartFromTitle,
           !current.waitingForChoice {
            input = .click
        } else if name == "choice", parts.count == 2, let index = Int32(parts[1]),
                  current.choicesOnCanvas, current.choices.contains(index) {
            input = .choice(index)
        } else if name == "slot", parts.count == 2, let index = Int32(parts[1]),
                  let target = current.systemTaskSlotAccessibilityLabels.first(where: {
                      $0.value == "读取存档槽 \(index + 1)" || $0.value == "保存存档槽 \(index + 1)"
                  }), let layer = current.layers.first(where: { $0.id == target.key }) {
            input = .loadMenuButton(target.key, x: Int32(layer.bounds.midX), y: Int32(layer.bounds.midY))
        } else if name == "escape", current.acceptsLoadEscape {
            input = .loadMenuEscape
        } else if (name == "yes" || name == "no"), current.isWaitingForLoadConfirmation {
            input = .loadConfirmation(name == "yes")
        } else if name == "quicksave", current.canDispatchQuickSave {
            input = .quickSave
        } else if name == "quickload", current.hasQuickSlot, current.canDispatchQuickLoad {
            input = .quickLoad
        } else if name == "save", let handle = current.windowSaveButton {
            input = current.windowTaskInput(.save, handle: handle)
        } else if name == "load", let handle = current.windowLoadButton {
            input = current.windowTaskInput(.load, handle: handle)
        } else if name == "log", current.canOpenDialogueLog {
            input = .openDialogueLog(playback: current.playbackIdentity, steps: current.status.steps)
        } else if parts.count == 2, let index = Int32(parts[1]),
                  let bar = current.soundmodeBarControls.first(where: { $0.callbackName == "@@!" + name }),
                  !bar.locked, (0...bar.maximum).contains(index) {
            input = .scriptBarValueChange(handle: bar.handle, value: index)
        } else if parts.count == 2, let index = Int32(parts[1]), let item = current.stopCallbackButtons.first(where: {
            $0.value.array == name && $0.value.index == index
        }), let layer = current.layers.first(where: { $0.id == item.key }), layer.opacity != 0,
                  layer.bounds.intersects(CGRect(x: 0, y: 0, width: 1280, height: 720)) {
            input = .scriptButtonClick(x: Int32(layer.bounds.midX), y: Int32(layer.bounds.midY),
                                       array: name, index: index)
        } else if name == "title", current.canStartFromTitle, parts.count == 2,
                  let index = Int32(parts[1]), let handle = current.titleButtons.first(where: { $0.value == index })?.key,
                  let layer = current.layers.first(where: { $0.id == handle }), layer.opacity > 0 {
            input = .canvasClick(x: Int32(layer.bounds.midX), y: Int32(layer.bounds.midY), titleButton: index)
        } else {
            input = nil
        }
        let bars = current.soundmodeBarControls.map { "\($0.callbackName)=\($0.value)/\($0.maximum)" }
        FileHandle.standardError.write(Data("audit_input=\(step) command=\(command) resolved=\(input != nil) bars=\(bars.joined(separator: ","))\n".utf8))
        guard let input else {
            if options.hasPrefix("logcheck ") { DispatchQueue.main.async { NSApp.terminate(nil) } }
            return
        }
        auditInputIndex += 1
        auditInputScheduled = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(420))
            auditInputScheduled = false
            guard work == nil, state?.playbackIdentity == current.playbackIdentity,
                  state?.status.steps == current.status.steps else { return }
            send(input)
        }
    }
    #endif

    private func finishWork(_ id: UUID) {
        guard workID == id else { return }
        work = nil
        workID = nil
        runningIdleTimer = false
        let queuedInput = inputDuringIdleTimer
        inputDuringIdleTimer = nil
        let secondControl = deferredSecondControl
        deferredSecondControl = nil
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
        if let secondControl, state?.secondCanAdvance == true, !showingHistory, issue == nil {
            switch secondControl {
            case .history: openHistory()
            case .forward(let read): requestSecondForward(readOnly:read); return
            case .stopAuto:
                if state?.dialogueAutoActive == true { send(.click); return }
            }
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
            #if TITLE05_CHECKS
            if let frame = state { checkFifthControls(frame) }
            if let frame = state, frame.fifth, frame.status.phase == .waitingForEvent,
               let folder = ProcessInfo.processInfo.environment["MANGEKYOU_WINDOW_AUDIT"],
               let ops = ProcessInfo.processInfo.environment["MANGEKYOU_GUI_ACTIONS"],
               ops.contains("settled"), auditSettledSteps.count < 8,
               auditSettledSteps.insert(frame.status.steps).inserted {
                let step = frame.status.steps
                Task { @MainActor in
                    do {
                        try await Task.sleep(for: .milliseconds(2100))
                        guard let current = state, current.status.steps == step, current.fifth else { return }
                        let png = try captureScenePNG(current, through: .max, showPointerHover: false)
                        try SafeDirectory(URL(fileURLWithPath: folder, isDirectory: true))
                            .writeNew("settled-\(step).png", data: png)
                        FileHandle.standardError.write(Data("audit_settled=\(step) sha256=\(png.sha256Hex)\n".utf8))
                    } catch {
                        FileHandle.standardError.write(Data("audit_settled_error=\(error)\n".utf8))
                    }
                }
            }
            #endif
            idleVisuals?.cancel()
            idleVisuals = Task {
                let clock = ContinuousClock()
                var lastTick = clock.now
                var loggedFrames = 0
                var loggedSceneFrames = 0
                var loggedMotionFrames = 0
                var dialogueTicks: Int32 = 0
                while !Task.isCancelled {
                    do {
                        if state?.canStartFromTitle == true {
                            try await clock.sleep(until: lastTick.advanced(by: .milliseconds(16)))
                        } else {
                            try await Task.sleep(for: .milliseconds(16))
                        }
                    }
                    catch { return }
                    let elapsed = min(lastTick.duration(to: clock.now), .milliseconds(Int64(Int32.max)))
                    let parts = elapsed.components
                    let ticks = Int32(parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000)
                    lastTick = lastTick.advanced(by: .milliseconds(Int64(ticks)))
                    guard let values = await session.advanceIdleVisuals(ticks: ticks, cutinID: state?.cutin?.id, pointer: canvasPointer),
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
                        frame.titleSceneTick != nil || frame.isSampledPortrait || frame.isSecondMotion ? frame.id : nil
                    })
                    let firstFrame = next.first
                    next.layers.removeAll { layer in
                        if layer.firstTimed || (firstFrame && layer.isSampledPortrait) || layer.fifthDraws != nil || refreshedTitleLayers.contains(layer.id) {
                            return true
                        }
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
                        if next.layers[index].groupedSelection {
                            let isSecond = next.second
                            next.layers[index].choiceTransition = values.layers.values.lazy.compactMap {
                                ChoiceGroupMotion($0, second: isSecond)
                            }.first
                        }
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
                            if next.fifth { next.layers[index].sampledScale = layer.fractionalScalePercent }
                            next.layers[index].scaleXPercent = layer.scaleXPercent
                            next.layers[index].scaleYPercent = layer.scaleYPercent
                        }
                    }
                    next.camera = values.camera
                    next.layers.append(contentsOf: values.timedImageLayers)
                    if next.fifth {
                        for i in next.layers.indices {
                            let shift = values.layers[next.layers[i].id]?.generatorPositionOffset ?? .zero
                            next.layers[i].generatorOffset = CGPoint(x:CGFloat(shift.x),y:CGFloat(shift.y))
                        }
                    }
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
                    if SecondLocalLaunch.checking { observeSecondWindow(next) }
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
        movieStartedNS = nil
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
        if let cutinFailure {
            if next.cutin != nil { issue = cutinFailure }
            return
        }
        if next.cutin == nil || next.movie != nil {
            stopCutinVideo()
        } else if cutinVideo == nil, let movie = cutinMovie {
            let item = AVPlayerItem(url: movie.url)
            let player = AVPlayer(playerItem: item)
            player.isMuted = true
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
            player.play()
            if launch != nil { FileHandle.standardError.write(Data("player_cutin_started=1\n".utf8)) }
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
                guard !Task.isCancelled, let latest = state else {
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
        "player_resource_copy_not_in_replay": "缺少脚本请求的本地资源记录。",
        "fifth_media_tool_identity": "本机媒体工具与已验证版本不符。",
        "fifth_decoder_dependency_changed": "媒体工具依赖已发生变化，请重新核对本机配置。",
        "fifth_title_profile_mismatch": "第五作的资源清单或原作版本与本机播放配置不一致。",
        "fifth_chinese_story_profile": "当前版本不支持这套简体中文剧情，请检查播放配置。",
        "fifth_chinese_story_unavailable": "简体中文剧本缺失或版本不匹配，请检查 data9.pack。",
        "research_config_overlay_identity_or_bounds": "本机设置与当前游戏配置不一致。",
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
        "save_header_template_exe_identity": "此存档需要匹配的原版程序文件才能校验。",
        "save_header_verification_mismatch": "存档头与当前作品的格式不匹配。",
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
        }
    }

    nonisolated fileprivate static func playbackMessage(_ reason: String) -> String {
        let code = reason.split(separator: ":", maxSplits: 1).first.map(String.init) ?? reason
        guard let explanation = playbackErrorMessages[code] else { return reason }
        return "\(explanation)\n\(reason)"
    }

    private var masterGain: Float { isMuted || FifthLocalLaunch.selfCheck || SecondLocalLaunch.checking || FifthRoute.selected != nil || launch?.dialogueLogProbe != nil ? 0 : Float(min(1, max(0, masterVolume))) }

    private func masterVolumeChanged() {
        applyMasterVolume()
        if state?.isSystemLoadFrame == true {
            Task { await session?.refreshMenuVolume() }
        }
    }

    private func applyMasterVolume() {
        let master = masterGain
        sceneAudioPlayer?.volume = normalizedVolume(state?.sceneAudio?.volume ?? 0) * master
        if let buttonAudioPlayer, buttonAudioPlayer.volume != master * buttonGain {
            buttonAudioPlayer.volume = master * buttonGain
        }
        if let video {
            let volume = normalizedVolume(state?.movieRequest?.volume ?? 256) * master
            if video.volume != volume { video.volume = volume }
        }
        for (channel, player) in audio {
            let volume = min(1, (audioGains[channel] ?? 1) * (categoryGains[channel] ?? 1) * master)
            if player.volume != volume { player.volume = volume }
        }
    }

    private func streamGain(_ value: Int32, on channel: UInt64) -> Float {
        // Preserve the authored 150% fade before applying the category gain.
        // AVAudioPlayer itself is clamped only at the final output.
        if ScriptMachine.streamSaveChannelIndex(channel) != nil {
            return Float(min(ScriptMachine.maximumNativeStreamVolume, max(0, value))) / 256
        }
        return normalizedVolume(value)
    }

    private func normalizedVolume(_ value: Int32) -> Float {
        Float(min(256, max(0, value))) / 256
    }

    private func normalizedPan(_ value: Int32) -> Float {
        // The native stream setter at 0x5a10be clamps to ±256.
        Float(min(256, max(-256, value))) / 256
    }

    private func pauseHistorySpeech() {
        guard SecondLocalLaunch.isBundled, historySpeech == nil, let id = state?.playbackIdentity,
              let handle = audioSources.first(where: { source in
                  source.value.sourceFile.lowercased().contains("/voice/") && audio[source.key]?.isPlaying == true
              })?.key, let player = audio[handle] else { return }
        player.pause()
        historySpeech = (handle,player,id)
    }

    private func resumeHistorySpeech() {
        guard let (handle,player,id) = historySpeech else { return }
        historySpeech = nil
        guard let frame = state, frame.playbackIdentity == id, !frame.isTerminal,
              frame.activeSoundChannels.contains(handle), audio[handle] === player, !player.isPlaying else { return }
        if !player.play() { issue = "无法继续播放当前对白的语音。" }
    }

    private func openHistory() {
        guard let session, video == nil, !showingHistory, !secondAdvancing else { return }
        if SecondLocalLaunch.isBundled, runningIdleTimer, state?.secondCanAdvance == true {
            deferredSecondControl = .history
            return
        }
        guard work == nil else { return }
        if SecondLocalLaunch.isBundled {
            // Hold the next automatic tick before awaiting the actor. Never
            // let a history sheet advance the line it was opened on.
            pauseHistorySpeech()
            showingHistory = true
        }
        Task {
            let entries = await session.historyForReader()
            guard self.session === session, work == nil, video == nil,
                  showingHistory == SecondLocalLaunch.isBundled else { return }
            history = entries
            showingHistory = true
        }
    }

    private enum PlaybackTarget: Sendable {
        case language(PlayerLanguage)
        case fifthBank(FifthSaveLibrary.Bank)
    }

    private func switchPlayback(to target: PlaybackTarget) {
        guard let session, let current = currentReplay, let frame = state, work == nil,
              frame.canStartFromTitle, !frame.isSystemLoadFrame, !frame.isWaitingForLoadConfirmation,
              !showingHistory, settingsPanel == nil else { return }

        // Resolve the new profile and bank before asking the running session to save.
        let prepare: @Sendable () throws -> (replay: URL, saves: URL)
        let chineseSaves = launch?.simplifiedChineseSaves
        switch target {
        case .language(let language):
            let first = FirstLocalLaunch.isBundled && frame.first && FirstLocalLaunch.offersChinese
            let second = SecondLocalLaunch.isBundled && frame.second
            guard first || second, (language == .chinese) != (frame.firstChinese || frame.secondChinese) else { return }
            let testSlots = FirstLocalLaunch.isChecking ? launch?.saveURL : nil
            prepare = {
                let next = try first ? FirstLocalLaunch.load(language: language, testSlots: testSlots)
                                     : SecondLocalLaunch.load(language: language)
                guard let saves = next.saveURL, next.assets.path == current.assets.root.path,
                      next.game.path == current.game.path, next.ffmpeg.path == current.ffmpeg.path else {
                    throw ResourceError.rejected(first ? "first_mount_changed" : "second_mount_changed")
                }
                if second {
                    guard try SecondLocalLaunch.language(at: saves) == language else {
                        throw ResourceError.rejected("second_language_invalid_bank")
                    }
                    if language == .chinese {
                        // Refuse a missing or changed patch before closing a working session.
                        _ = try SecondLocalization(game: SafeDirectory(next.game),
                            profile: SafeDirectory(next.replay.deletingLastPathComponent().appendingPathComponent("localization-103")))
                    }
                }
                return (next.replay, saves)
            }
        case .fifthBank(let bank):
            guard frame.fifthTitleMenu, let local = launch?.saveURL,
                  bank != .imported || chineseSaves == nil else { return }
            let folders = FifthSaveLibrary(game: current.game, local: local)
            prepare = { (current.replay, try folders.select(bank, chinese: chineseSaves)) }
        }

        let id = UUID()
        idleVisuals?.cancel()
        workID = id
        work = Task {
            defer { finishWork(id) }
            do {
                let request = Task.detached(priority: .userInitiated) {
                    try Task.checkCancellation()
                    return try prepare()
                }
                let next = try await withTaskCancellationHandler {
                    try await request.value
                } onCancel: { request.cancel() }
                try Task.checkCancellation()
                guard workID == id,
                      next.saves.standardizedFileURL.path != current.saveURL?.standardizedFileURL.path else { return }
                if let reason = try await session.cleanShutdownForWindowClose(identity: frame.playbackIdentity,
                                                                             steps: frame.status.steps) {
                    throw ResourceError.rejected(reason)
                }
                try Task.checkCancellation()
                guard workID == id else { return }
                if case .fifthBank(let bank) = target {
                    if chineseSaves == nil, FifthLocalLaunch.isBundled, !FifthLocalLaunch.selfCheck {
                        preferImported = bank == .imported
                    }
                    #if TITLE05_CHECKS
                    FileHandle.standardError.write(Data("audit_selected_copy=\(bank == .imported)\n".utf8))
                    #endif
                }
                work = nil
                stopSession()
                if case .language(let language) = target, frame.second {
                    pendingSecondLanguage = language
                }
                openReplay(assets: current.assets, replayURL: next.replay, gameURL: current.game,
                           ffmpeg: current.ffmpeg, saveURL: next.saves)
            } catch is CancellationError {
                return
            } catch {
                guard workID == id, !Task.isCancelled else { return }
                let detail = Self.playbackMessage(String(describing: error))
                switch target {
                case .language:
                    issue = "无法切换语言，请检查补丁和本机配置。\n\(detail)"
                case .fifthBank:
                    issue = "无法切换存档，原版文件保持不变。\n\(detail)"
                    FileHandle.standardError.write(Data("player_copy_switch_error=\(error)\n".utf8))
                }
            }
        }
    }

    private func stopSession() {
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
        pendingForward = nil
        pendingSecondLanguage = nil
        deferredSecondControl = nil
        secondAdvancing = false
        stopRequested = false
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
        sceneAudioPlayer?.stop()
        sceneAudioPlayer = nil
        sceneAudioID = nil
        historySpeech = nil
        pausedStoryVoice = nil
        firstPausedTrack = nil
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
        categoryGains.removeAll()
        audioFilters.removeAll()
        for fade in soundFades.values { fade.task.cancel() }
        soundFades.removeAll()
    }

    @MainActor private func playChoiceSection(_ session: PlayerSession) async throws {
        guard let selection = ProcessInfo.processInfo.environment["MANGEKYOU_ROUTE_OPTION"],
              let choice = Int32(selection), (0...2).contains(choice),
              let requested = ProcessInfo.processInfo.environment["MANGEKYOU_ROUTE_CLICKS"],
              let limit = Int(requested), (1...6000).contains(limit),
              let first = state, first.waitingForChoice, first.status.steps == 0, first.choicesOnCanvas,
              let button = first.layers.last(where:{ first.choiceButtons[$0.id] == choice }) else {
            throw ResourceError.rejected("fifth_section_start")
        }
        try await verifyButtonPress(button,in:first,kind:"choice")
        FifthRoute.record("sectionStart",["choices":first.choices,"selection":choice,"limit":limit])
        try await drive(session,input:.choice(choice))
        var clicks = 0
        while clicks < limit {
            guard let current = state, !current.isTerminal, !current.isSystemLoadFrame,
                  current.playbackIdentity == first.playbackIdentity, issue == nil else {
                throw ResourceError.rejected("fifth_section_interrupted")
            }
            if current.waitingForChoice || current.canStartFromTitle { break }
            if current.status.phase == .waitingForMedia, let playing = current.movie {
                // A section is already inside driveWithSaveRecovery. Consume
                // the queued AVPlayerItem completion here before the next
                // click. Never infer EOF from the declared asset duration.
                let limit = ContinuousClock.now.advanced(by:.seconds(620))
                while pendingMovieCompletion == nil {
                    guard video != nil, issue == nil, state?.movie?.url == playing.url,
                          ContinuousClock.now < limit else {
                        throw ResourceError.rejected("fifth_section_movie_interrupted")
                    }
                    try await Task.sleep(for:.milliseconds(40))
                }
                guard let actual = pendingMovieCompletion else {
                    throw ResourceError.rejected("fifth_section_movie_receipt")
                }
                pendingMovieCompletion = nil
                try await drive(session,input:.movieFinished(actual))
                continue
            }
            guard current.waitingForClick || current.status.phase == .waitingForEvent else {
                throw ResourceError.rejected("fifth_section_not_at_click")
            }
            try await drive(session,input:.click)
            guard let next = state, next.status.steps > current.status.steps else {
                throw ResourceError.rejected("fifth_section_stalled")
            }
            clicks += 1
        }
        guard let current = state, current.status.steps > 0, !current.isTerminal,
              !current.isSystemLoadFrame, issue == nil else { throw ResourceError.rejected("fifth_section_failed") }
        FifthRoute.record("sectionEnd",["choices":current.choices,"step":current.status.steps,"clicks":clicks,
            "title":current.canStartFromTitle,"phase":current.status.phase.rawValue])
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }

    private func finishSecondCheck(_ label: String) {
        guard SecondLocalLaunch.checking else { return }
        FileHandle.standardError.write(Data("second_check_completed=\(label)\n".utf8))
        DispatchQueue.main.async { NSApp.terminate(nil) }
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
                                             retryBudget: Duration = .milliseconds(150)) async throws
        -> StreamSamples {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: retryBudget)
        var attempts = 0
        while true {
            let streams = try await session.activeSavePlayback(for: identity, includingDirect: includingDirect)
            do {
                let extents = try await session.streamExtents(for: identity)
                let sample = try captureStreams(streams, extents: extents, captureRepeats: captureRepeats)
                if attempts > 0, launch != nil {
                    FileHandle.standardError.write(Data("player_save_stream_samples_retried=\(attempts) live=\(sample.positions.count)\n".utf8))
                }
                return sample
            } catch ResourceError.rejected(let reason) where ["player_stream_sample_identity_mismatch",
                "player_stream_sample_channel_unavailable", "player_stream_sample_outside_profile"].contains(reason) {
                guard clock.now < deadline else {
                    if retryBudget > .zero && FifthRoute.selected != nil {
                        for (id, entry) in streams {
                            FifthRoute.record("sampleFailure", ["reason":reason, "channel":String(id),
                                "voiceStep":entry.step ?? -1, "source":entry.source?.sourceSHA256 ?? "",
                                "position":audio[id]?.currentTime ?? -1, "duration":audio[id]?.duration ?? -1,
                                "playing":audio[id]?.isPlaying ?? false, "attempts":attempts])
                        }
                    }
                    throw ResourceError.rejected(reason)
                }
                // The main actor can remove a finished player before its
                // completion receipt reaches the session actor.
                attempts += 1
                try await Task.sleep(for: .milliseconds(5))
            }
        }
    }

    private struct StreamSamples {
        var positions: [Int32: Int32] = [:]
        var seeks: [Int32: ScriptMachine.SavedStreamSeekSample] = [:]
        var repeats: [Int32: ScriptMachine.SavedFiniteRepeatSample] = [:]
    }

    private func captureStreams(_ streams: [UInt64: (source: ScriptLocation?, step: Int?)],
                                extents: FifthSaveAudio.Extents?, captureRepeats: Bool) throws -> StreamSamples {
        var samples = StreamSamples()
        for (handle, playback) in streams {
            guard audioSources[handle] == playback.source, audioPlaybackSteps[handle] == playback.step else {
                throw ResourceError.rejected("player_stream_sample_identity_mismatch")
            }
            guard let index = ScriptMachine.streamSaveChannelIndex(handle) else { continue }
            guard let player = audio[handle], let step = playback.step else {
                throw ResourceError.rejected("player_stream_sample_channel_unavailable")
            }
            let seconds: Double
            if captureRepeats, let counter = audioCompletions[handle]?.repeats, counter.configuredRepeats > 0 {
                guard let checkpoint = counter.checkpoint(player),
                      let sample = ScriptMachine.SavedFiniteRepeatSample(playbackStep: step,
                          requested: checkpoint.requested, remaining: checkpoint.remaining,
                          positionSeconds: extents == nil ? checkpoint.seconds : Double(Float(checkpoint.seconds))) else {
                    throw ResourceError.rejected("player_stream_sample_outside_profile")
                }
                seconds = checkpoint.seconds
                samples.positions[index] = sample.positionMilliseconds
                samples.repeats[index] = sample
            } else {
                let sample = try sampledStreamPosition(player)
                seconds = sample.seconds
                samples.positions[index] = sample.milliseconds
            }
            if let extents {
                guard let source = playback.source, let extent = extents[source], player.isPlaying,
                      seconds < player.duration, let seek = ScriptMachine.SavedStreamSeekSample(
                        source: source, playbackStep: step, observedSeconds: seconds, extent: extent) else {
                    throw ResourceError.rejected("player_stream_sample_outside_profile")
                }
                samples.positions[index] = seek.milliseconds
                samples.seeks[index] = seek
            }
        }
        return samples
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

    private func sampledStreamVolumesForSave() -> [Int32: ScriptMachine.SavedDelayedVolumeSample] {
        let now = ContinuousClock().now
        var samples: [Int32: ScriptMachine.SavedDelayedVolumeSample] = [:]
        for (key, fade) in soundFades where key.control == .volume {
            guard let index = ScriptMachine.streamSaveChannelIndex(key.channel), let step = fade.playbackStep,
                  audioPlaybackSteps[key.channel] == step, audio[key.channel]?.isPlaying == true else { continue }
            if fade.change.delay > 0 {
                samples[index] = .init(playbackStep: step, change: fade.change,
                    elapsedMilliseconds: fade.issuedAt.duration(to: now) / .milliseconds(1),
                    baselineGain: fade.delayedVolumeBaselineGain, started: fade.delayedControlStarted)
            } else if let sampled = fade.appliedVolumeSample, let raw = audioGains[key.channel] {
                samples[index] = .init(playbackStep: step, change: fade.change, elapsedMilliseconds: sampled.elapsed,
                    initialGain: sampled.start, currentGain: raw)
            }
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

    private func sampledStreamPosition(_ player: AVAudioPlayer, held: Bool = false) throws -> (seconds: Double, milliseconds: Int32) {
        let position = player.currentTime
        let duration = player.duration
        // AVAudioPlayer can report the exact endpoint while it is still
        // playing. The stored millisecond must remain a valid seek on load.
        let lastMillisecond = (duration * 1000).rounded(.up) - 1
        guard (player.isPlaying || held), duration.isFinite, position >= 0, position <= duration,
              let milliseconds = Int32(exactly: min((position * 1000).rounded(.down), lastMillisecond)),
              milliseconds >= 0 else {
            throw ResourceError.rejected("player_stream_sample_outside_profile")
        }
        return (position, milliseconds)
    }

    private func drive(_ session: PlayerSession, input: PlayerSession.Input? = nil) async throws {
        let sampler = FifthSaveAudio { snapshot, extents in
            let sample = try self.captureStreams(snapshot.activeStreamPlaybackSnapshots,
                                                extents: extents, captureRepeats: true)
            return .init(machine: snapshot, positions: sample.positions, seeks: sample.seeks,
                         pans: self.sampledStreamPansForSave(), volumes: self.sampledStreamVolumesForSave(),
                         repeats: sample.repeats)
        }
        defer { withExtendedLifetime(sampler) {} }
        if launch?.checkDialogueSaveWrite == true, !dialogueSaveProbeCompleted,
           launch?.checkDialogueSaveOverwrite != true,
           let slot = launch?.checkLoadConfirmationSlot {
            try await session.requireSaveSlotAbsent(named: slot)
        }
        var pending = input
        var choiceAwaitingReceipt: Int32?
        var waitedForSecondWindow = false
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
        let pauseForLogReplay: @MainActor @Sendable (UInt64) -> Void = { channel in
            guard self.session === session, pausedStoryVoice == nil,
                  let player = audio[channel], player.isPlaying else { return }
            player.pause()
            pausedStoryVoice = (channel, player)
            #if TITLE05_CHECKS
            FileHandle.standardError.write(Data("audit_story_pause=\(player.currentTime)\n".utf8))
            #endif
        }
        let captureCheckpointScene: @MainActor @Sendable (PlayerState, Int32) throws -> Data = { scene, priority in
            try captureScenePNG(scene, through: priority, showPointerHover: false)
        }
        func run(input: PlayerSession.Input? = nil, streamPositions: [Int32: Int32] = [:],
                 streamPans: [Int32: ScriptMachine.SavedStreamPanSample] = [:],
                 streamVolumes: [Int32: ScriptMachine.SavedDelayedVolumeSample] = [:],
                 streamRepeats: [Int32: ScriptMachine.SavedFiniteRepeatSample] = [:]) async throws -> PlayerState {
            defer {
                if self.session === session { acceptsTimedWindowControl = false }
            }
            return try await session.run(input: input, streamPositions: streamPositions, streamPans: streamPans,
                streamVolumes: streamVolumes, streamRepeats: streamRepeats,
                fifthSampler: sampler, pauseStoryVoice: pauseForLogReplay,
                presentTimedFrame: presentTimedFrame, captureScene: captureCheckpointScene,
                updateFilter: replaceFilteredStream, exchangeStreams: exchangeStreams)
        }
        while true {
            let positions: [Int32: Int32]
            if let current = state, current.isSystemSaveTask {
                positions = (try? await sampledLiveStreamPositions(in: session, identity: current.playbackIdentity)) ?? [:]
            } else {
                positions = (try? sampledStreamPositions(for: Set(audio.keys))) ?? [:]
            }
            try Task.checkCancellation()
            if let readOnly = pendingForward {
                pendingForward = nil
                pending = nil
                try await performSecondForward(session,readOnly:readOnly)
            }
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
                let held = next.first && firstPausedTrack != nil &&
                    audioCompletions[request.channel]?.playbackID == firstPausedTrack
                let position = try sampledStreamPosition(player, held: held).milliseconds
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
            // A log jump or load can replace the entire playback. Resume only the original player.
            if let paused = pausedStoryVoice {
                pausedStoryVoice = nil
                if !next.isTerminal, next.activeSoundChannels.contains(paused.channel),
                   next.soundChannel != paused.channel, audio[paused.channel] === paused.player {
                    guard paused.player.play() else { throw ResourceError.rejected("fifth_story_voice_resume_failed") }
                    #if TITLE05_CHECKS
                    FileHandle.standardError.write(Data("audit_story_resume=\(paused.player.currentTime)\n".utf8))
                    #endif
                }
            }
            while let source = next.soundSource, let channel = next.soundChannel {
                if launch?.checkDialogueSaveWrite == true {
                    FileHandle.standardError.write(Data(
                        "player_save_audio_request channel=\(ScriptMachine.streamSaveChannelIndex(channel) ?? -1) kind=\(ScriptMachine.streamSaveChannelIndex(channel) == nil ? "direct" : "stream") source_sha256=\(source.rangeSHA256) preserve=\(next.soundPreservesPosition)\n".utf8))
                }
                let current = audio[channel]
                let held = next.first && firstPausedTrack != nil && audioCompletions[channel]?.playbackID == firstPausedTrack
                let reuse = next.soundPreservesPosition && (current?.isPlaying == true || held) &&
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
                    let sound = try await session.convertedAudio(source, filter: next.channelFilter)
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
                    gain = streamGain(next.soundInitialVolume ?? next.immediateSoundVolumes[channel] ?? 256, on: channel)
                    player.volume = min(1, gain * (categoryGains[channel] ?? 1) * masterGain)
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
                        FifthRoute.record("error",["kind":"audio_completion","step":playbackStartStep])
                    } else if FifthRoute.selected != nil {
                        FifthRoute.record("audioEnd",["step":playbackStartStep,"channel":String(channel)])
                    }
                    Task { await session.soundCompleted(playbackID, playbackStartStep: playbackStartStep, identity: playbackIdentity) }
                }
                player.delegate = completion
                if prepared == nil { completion.repeats.configure(next.soundRepeatCount, player: player) }
                let alreadyStarted = prepared != nil && !next.fifth
                guard alreadyStarted || (reuse && !held) || player.play() else { throw ResourceError.rejected("player_audio_start_failed") }
                if held {
                    firstPausedTrack = nil
                    if FirstLocalLaunch.isChecking {
                        writeDisplayConfigurationTrace("player_first_music_resumed reused=\(reuse) playing=\(player.isPlaying) at_ms=\(Int(player.currentTime * 1000))")
                    }
                }
                if launch?.checkExperimentalSaveAdoption == true,
                   let position = next.soundSeeks[channel] ?? next.soundSeekSeconds[channel].map({
                       Int32(($0 * 1000).rounded(.toNearestOrEven))
                   }) {
                    let requestedSeconds = next.soundSeekSeconds[channel] ?? Double(position) / 1000
                    guard let sampled = try? sampledStreamPosition(player),
                          let savedChannel = ScriptMachine.streamSaveChannelIndex(channel),
                          abs(Int64(sampled.milliseconds) - Int64(position)) <= 100 else {
                        if FifthRoute.selected != nil {
                            FifthRoute.record("error",["kind":"savedSeek","channel":String(channel),
                                "expected":requestedSeconds,"observed":player.currentTime,"duration":player.duration,
                                "playing":player.isPlaying,"prepared":prepared != nil])
                        }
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
                audioFilters[channel] = next.channelFilter
                #if TITLE05_CHECKS
                if !reuse {
                    let bus = next.channelMix[channel] ?? 256
                    FileHandle.standardError.write(Data("audit_audio_start=\(playbackStartStep) bus=\(bus) filter=\(next.channelFilter.active) playing=\(player.isPlaying) effective_gain=\(player.volume)\n".utf8))
                }
                #endif
                if launch?.checkDialogueSaveWrite == true {
                    FileHandle.standardError.write(Data(
                        "player_save_audio_host_started channel=\(ScriptMachine.streamSaveChannelIndex(channel) ?? -1) playing=\(player.isPlaying) audio_key_count=\(audio.count)\n".utf8))
                }
                if FifthRoute.selected != nil {
                    FifthRoute.record("audio",["channel":String(channel),"step":playbackStartStep,
                        "sha":source.sourceSHA256,"range":source.rangeSHA256,"length":source.byteLength,
                        "offset":source.byteOffset,"source":source.sourceFile,"duration":player.duration,
                        "rate":player.format.sampleRate,"width":player.numberOfChannels,"playing":player.isPlaying,
                        "muted":player.volume == 0,"reuse":reuse,"loops":completion.repeats.configuredRepeats,
                        "mix":next.channelMix[channel] ?? 256,"gain":gain,"filter":next.channelFilter.active,
                        "pan":player.pan,"format":player.format.commonFormat.rawValue,
                        "sourceFormat":next.channelFilter.active ? "pcm-s16" : "caf-f32"])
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
                if alreadyStarted, !player.isPlaying {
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
                    sample: .init(thumbnail: Data(), streamPositions: streams.positions, streamSeeks: streams.seeks,
                                  streamPans: sampledStreamPansForSave(), streamVolumes: sampledStreamVolumesForSave(),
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
            #if TITLE05_CHECKS
            if next.fifth, let folder = ProcessInfo.processInfo.environment["MANGEKYOU_WINDOW_AUDIT"] {
                let ops = ProcessInfo.processInfo.environment["MANGEKYOU_GUI_ACTIONS"] ?? ""
                if auditSkipCheckpoints >= 12, !next.dialogueFastForwardActive, !next.isSystemLoadFrame,
                   next.status.phase == .waitingForEvent {
                    FileHandle.standardError.write(Data("audit_skip_resumed=\(next.status.steps) choices=\(next.choices.count) messages=\(next.messages.count)\n".utf8))
                }
                if next.musicRoom, let seek = next.soundmodeBarControls.first(where: { $0.callbackName == "@@!seek" }) {
                    FileHandle.standardError.write(Data("audit_seek=\(seek.value) maximum=\(seek.maximum)\n".utf8))
                }
                if next.status.phase == .waitingForEvent, !next.isSystemLoadFrame {
                    let keys = next.stopCallbackButtons.values.map { "\($0.array).\($0.index)" }.sorted()
                    FileHandle.standardError.write(Data("audit_buttons=\(keys.joined(separator: ","))\n".utf8))
                }
                if ops.contains("frames"), next.status.phase == .waitingForEvent || next.waitingForClick,
                   auditFrames < 9 {
                    let image = try captureScenePNG(next, through: .max, showPointerHover: false)
                    try SafeDirectory(URL(fileURLWithPath: folder, isDirectory: true))
                        .writeNew("frame-\(auditFrames).png", data: image)
                    FileHandle.standardError.write(Data("audit_frame=\(auditFrames) sha256=\(image.sha256Hex) step=\(next.status.steps) source=\(next.status.currentLocation?.sourceFile ?? "-"):\(next.status.currentLocation?.lineNumber ?? 0)\n".utf8))
                    auditFrames += 1
                }
                if next.canStartFromTitle, titleMenuVisible == true, !auditMenuSent {
                    if let label = ["设置", "读取存档", "相册", "开始游戏"].first(where: ops.contains) {
                        guard let item = next.titleButtonLabels.first(where: { $0.value == label }),
                              let index = next.titleButtons[item.key],
                              let layer = next.layers.first(where: { $0.id == item.key }),
                              layer.containsInteractivePoint(CGPoint(x: layer.bounds.midX, y: layer.bounds.midY)),
                              layer.bounds.intersects(CGRect(x: 0, y: 0, width: 1280, height: 720)) else {
                            throw ResourceError.rejected("audit_title_hit_unavailable")
                        }
                        auditMenuSent = true
                        let point = layer.bounds
                        pending = .canvasClick(x: Int32(point.midX), y: Int32(point.midY), titleButton: index)
                        FileHandle.standardError.write(Data("audit_title_click=\(index) label=\(label)\n".utf8))
                        continue
                    }
                }
                if ops.contains("name"), let request = next.textInput, auditNames < 3 {
                    auditNames += 1
                    pending = .submitText(request.initialText.isEmpty ? "検証" : request.initialText, true)
                    FileHandle.standardError.write(Data("audit_name_confirmed=\(auditNames)\n".utf8))
                    continue
                }
            }
            #endif
            if let gate = FifthRoute.selected, next.status.phase == .waitingForEvent || next.waitingForClick {
                try await auditScene(next, plan: gate)
            }
            if let gate = FifthRoute.selected, gate.route, next.textInput != nil {
                FifthRoute.record("name",["step":next.status.steps])
                pending = .submitText("検証", true)
                continue
            }
            if next.titleQuitCompleted {
                if let plan = FifthRoute.selected {
                    FifthRoute.record("quit",["phase": next.status.phase.rawValue,
                        "choiceCount":choiceCursor,"step":next.status.steps,"mode":plan.stage,
                        "issue": next.titleQuitCleanupIssue ?? "","submitted":FifthCanvasCounter.shared.read().count,
                        "pendingAudio":soundFades.count, "channels":audio.count,"muted":masterGain==0])
                }
                if FifthLocalLaunch.selfCheck {
                    let clean = next.titleQuitCleanupIssue == nil && masterGain == 0
                    FileHandle.standardError.write(Data("player_standalone_verification=\(clean)\n".utf8))
                    if !clean { exit(65) }
                }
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
                    capture = .success(.init(thumbnail: thumbnail, streamPositions: streams.positions, streamSeeks: streams.seeks,
                                             streamPans: sampledStreamPansForSave(), streamVolumes: sampledStreamVolumesForSave(),
                                             streamRepeats: streams.repeats))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    capture = .failure(.rejected(String(describing: error)))
                }
                let saveIssue = try await session.completePrimarySave(identity: next.playbackIdentity,
                                                                       steps: next.status.steps, capture: capture)
                #if TITLE05_CHECKS
                if next.fifth, next.primarySaveIsMemoryCheckpoint, next.dialogueFastForwardActive,
                   ProcessInfo.processInfo.environment["MANGEKYOU_GUI_ACTIONS"]?.contains("stopskip") == true {
                    auditSkipCheckpoints += 1
                    if auditSkipCheckpoints == 12 {
                        await session.stopDialogueFastForward()
                        FileHandle.standardError.write(Data("audit_skip_stop=\(next.status.steps) checkpoints=12\n".utf8))
                    }
                }
                #endif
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
                let afterSkip = SecondLocalLaunch.checking && SecondLocalLaunch.checkMode == "skip-save"
                if afterSkip, !secondInterruptObserved, next.secondCanAdvance {
                    secondInterruptObserved = true
                    pendingForward = false
                    pending = nil
                    continue
                }
                if let before = beforeQuickSave {
                    let receipt = try await session.saveSlotWriteReceipt(named: "SelectSaveData.svd")
                    guard next.playbackIdentity == before.playbackIdentity, !next.isTerminal,
                          next.status.phase == before.status.phase, next.status.steps == before.status.steps,
                          receipt.thumbnailSize == [160, 90] else {
                        throw ResourceError.rejected("player_quick_save_probe_failed")
                    }
                    FileHandle.standardError.write(Data("player_quick_save_resumed=1 steps=\(next.status.steps) sha256=\(receipt.sha256)\n".utf8))
                    finishSecondCheck(afterSkip ? "skip-save" : "quick-save")
                    return
                }
                if next.windowSaveButton != nil, next.status.phase == .waitingForEvent, !next.messages.isEmpty,
                   !afterSkip || secondInterruptObserved {
                    if afterSkip {
                        let streams = try await sampledLiveStreamPositions(in:session,identity:next.playbackIdentity)
                        guard next.canDispatchQuickSave, next.secondCanAdvance, !streams.isEmpty else {
                            throw ResourceError.rejected("second_skip_not_savable")
                        }
                        FileHandle.standardError.write(Data("second_skip_save streams=\(streams.count)\n".utf8))
                        observeSecondWindow(next,override:"after-skip")
                    }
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
            if launch?.checkExperimentalSaveAdoption == true, FifthRoute.selected?.section != true, startedFromLaunch,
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
                    let positions = saveTask
                        ? ((try? await sampledLiveStreamPositions(in: session, identity: next.playbackIdentity)) ?? [:])
                        : ((try? sampledStreamPositions(for: Set(audio.keys))) ?? [:])
                    try Task.checkCancellation()
                    var status = try await session.startSystemLoadTask(
                        streamPositions: positions,
                        streamPans: sampledStreamPansForSave(), streamVolumes: sampledStreamVolumesForSave(),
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
                                                                 captureScene: captureCheckpointScene,
                                                                 pauseStoryVoice: pauseForLogReplay)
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
                        if SecondLocalLaunch.checking, SecondLocalLaunch.checkMode == "option" {
                            let bars = frame.soundmodeBarControls.filter { $0.knob != nil }
                            let available = bars.filter { bar in frame.layers.contains(where: { $0.id == bar.handle }) }
                            let fields = "bars=\(bars.count) drawn=\(available.count) controls=\(frame.stopCallbackButtons.count) missing=\(frame.unavailableLayers.count)"
                            FileHandle.standardError.write(Data("second_option \(fields)\n".utf8))
                            guard bars.count == 9, available.count == 9, frame.unavailableLayers.isEmpty,
                                  let speed = bars.first(where: { $0.callbackName == "@@!textspeed" }),
                                  let back = frame.stopCallbackButtons.first(where: {
                                      $0.value.array == "button" && $0.value.index == 0
                                  }), let layer = frame.layers.first(where: { $0.id == back.key }) else {
                                throw ResourceError.rejected("second_option_incomplete")
                            }
                            if frame.secondChinese { try await session.checkSecondReturnImages(layer) }
                            let value = speed.value == speed.maximum ? speed.value - 1 : speed.value + 1
                            let changed = try await run(input:.scriptBarValueChange(handle:speed.handle,value:value))
                            guard changed.soundmodeBarControls.first(where: { $0.handle == speed.handle })?.value == value
                                else { throw ResourceError.rejected("second_option_slider") }
                            show(changed)
                            let returned = try await run(input:.scriptButtonClick(x:Int32(layer.bounds.midX),
                                y:Int32(layer.bounds.midY),array:back.value.array,index:back.value.index))
                            guard returned.canStartFromTitle, !returned.isSystemLoadFrame else {
                                throw ResourceError.rejected("second_option_return")
                            }
                            show(returned)
                            FileHandle.standardError.write(Data("second_slider before=\(speed.value) after=\(value) title=1\n".utf8))
                            finishSecondCheck("option")
                            return
                        }
                        if let page = FifthRoute.selected?.manualPage {
                            let config = await session.isConfigurationTask
                            guard page == "option" ? config : !config && !frame.loadMenuButtons.isEmpty else {
                                throw ResourceError.rejected("fifth_manual_page_changed")
                            }
                            try await measureManual(page,frame:frame)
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
                        let finishingFirstRoute = FirstLocalLaunch.isChecking && reportedRouteReturn && launch?.replayRoute == true
                        if let accept = launch?.checkTitleQuitResponse ?? (FifthRoute.selected?.route == true || finishingFirstRoute ? true : nil),
                           frame.isWaitingForTitleQuitConfirmation {
                            guard Set(frame.loadConfirmationButtons.values) == [true, false] else {
                                throw ResourceError.rejected("player_title_quit_confirmation_unavailable")
                            }
                            if FifthRoute.selected != nil || (FirstLocalLaunch.isChecking && frame.first) {
                                guard let layer = frame.layers.last(where: { frame.loadConfirmationButtons[$0.id] == accept }) else {
                                    throw ResourceError.rejected("player_quit_confirm_missing")
                                }
                                try await verifyButtonPress(layer,in:frame,kind:"confirm")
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
                                    finishSecondCheck(SecondLocalLaunch.checking && SecondLocalLaunch.checkMode == "skip-load" ? "skip-load" : "quick-load")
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
                            if FirstLocalLaunch.isChecking { DispatchQueue.main.async { NSApp.terminate(nil) } }
                            finishSecondCheck("save")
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
                                    if FirstLocalLaunch.isChecking { DispatchQueue.main.async { NSApp.terminate(nil) } }
                                    finishSecondCheck("load-in-game")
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
                            finishSecondCheck("escape")
                        } else if let slot = launch?.timedWaitSourceSlot ?? launch?.checkLoadConfirmationSlot {
                            var slotFrame = frame
                            #if TITLE05_DESKTOP
                            if frame.fifth, slot.hasPrefix("SaveData"), slot.hasSuffix(".svd"),
                               let ordinal = Int32(slot.dropFirst(8).dropLast(4)), (0..<120).contains(ordinal),
                               let page = frame.loadPageIndices.first(where: { $0.value == ordinal / 8 })?.key,
                               !frame.checkedLoadPageButtons.contains(page),
                               let tab = frame.layers.first(where: { $0.id == page }) {
                                slotFrame = try await run(input: .loadMenuButton(page,
                                    x: Int32(tab.bounds.midX), y: Int32(tab.bounds.midY)))
                                show(slotFrame)
                                guard slotFrame.checkedLoadPageButtons.contains(page) else {
                                    throw ResourceError.rejected("fifth_load_probe_page_change_failed")
                                }
                                FileHandle.standardError.write(Data("audit_page=\(ordinal / 8 + 1)\n".utf8))
                            }
                            #endif
                            guard let handle = try await session.loadSlotButton(named: slot),
                                  let layer = slotFrame.layers.first(where: { $0.id == handle }) else {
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
                                if SecondLocalLaunch.checking {
                                    try await verifySaveAdoptionContinuation(in: session, clicks:3)
                                    finishSecondCheck("load")
                                }
                                if FifthRoute.selected?.section == true { try await playChoiceSection(session) }
                                if FirstLocalLaunch.isChecking { DispatchQueue.main.async { NSApp.terminate(nil) } }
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
                        case "@@!config": message = "设置操作失败，已返回上一画面。"
                        default:
                            message = saving ? "保存失败，已返回游戏。" :
                                (log ? "无法打开日志，已返回游戏。" : "无法打开读档菜单，已返回游戏。")
                        }
                        issue = restored.isTerminal ? reason : "\(message)\n\(reason)"
                        if launch != nil {
                            FileHandle.standardError.write(Data("player_load_startup_recovered phase=\(restored.status.phase) steps=\(restored.status.steps) cause=\(error) failed_at=\(failedAt?.sourceFile ?? "-"):\(failedAt?.lineNumber ?? 0):\(failedAt?.byteOffset ?? 0) save_write_issue=\(saveWriteIssue ?? "-")\n".utf8))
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
                        if FirstLocalLaunch.isChecking { DispatchQueue.main.async { NSApp.terminate(nil) } }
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
                if launch.checkChoiceCount > 0, choiceCursor >= launch.checkChoiceCount {
                    if FirstLocalLaunch.isChecking { DispatchQueue.main.async { NSApp.terminate(nil) } }
                    return
                }
            }
            let drivesReplay = launch?.replayRoute == true &&
                (launch?.recoverAutosaveSlot == nil || namedAutosaveRouteAdopted)
            if drivesReplay, startedFromLaunch, next.canStartFromTitle {
                if namedAutosaveRouteAdopted, choiceCursor != session.replayChoices.count {
                    throw ResourceError.rejected("player_autosave_route_choices_not_consumed")
                }
                guard !reportedRouteReturn else { return }
                if let gate = FifthRoute.selected {
                    guard choiceCursor == gate.choices.count else { throw ResourceError.rejected("fifth_choices_incomplete") }
                    if !next.layers.contains(where: { next.titleButtons[$0.id] != nil && $0.bounds.minY < 720 }) {
                        pending = .titlePointer(x: 640, y: 660)
                        continue
                    }
                    try await session.noteRouteTitle(stage: "returned")
                    FifthRoute.record("routeEnd",["choices":choiceCursor,"clicks":launchClicks,"step":next.status.steps])
                    reportedRouteReturn = true
                    pending = try await titlePress(next,label:"退出",kind:"quit")
                    continue
                }
                if next.first && FirstLocalLaunch.isChecking {
                    if !revealedFirstReturnMenu {
                        revealedFirstReturnMenu = true
                        pending = .titlePointer(x: 1100, y: 360)
                        continue
                    }
                    guard choiceCursor == session.replayChoices.count, choiceCursor == 8,
                          next.titleButtons.count >= 5 else {
                        throw ResourceError.rejected("first_route_incomplete")
                    }
                    let canvas = try await waitForCanvas(next)
                    guard canvas.step == next.status.steps, canvas.stamp == next.presentationStamp else {
                        throw ResourceError.rejected("first_return_canvas_not_submitted")
                    }
                    pending = try await titlePress(next, label: "退出", kind: "quit")
                }
                reportedRouteReturn = true
                FileHandle.standardError.write(Data("player_route_returned_to_title choices=\(choiceCursor) steps=\(next.status.steps)\n".utf8))
                if next.first && FirstLocalLaunch.isChecking { continue }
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
            if SecondLocalLaunch.checking, launch?.checkDialogueLoad == true,
               !startedDialogueLoadProbe, next.status.phase == .waitingForEvent,
               let handle = next.windowLoadButton, !next.messages.isEmpty,
               next.layers.contains(where: { $0.id == handle && $0.opacity == 0 }) {
                // Wait for the script's window entrance before testing a visible control.
                guard !waitedForSecondWindow else { throw ResourceError.rejected("second_load_button_hidden") }
                waitedForSecondWindow = true
                try await Task.sleep(for:.milliseconds(250))
                if await session.advanceIdleVisuals(ticks: 250, cutinID:next.cutin?.id, pointer:nil) != nil {
                    pending = .timerTick
                    continue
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
            if next.fifthTitleMenu, let first = next.titleButtons.keys.min(), first != titleButtonGroup {
                titleButtonGroup = first
                titleMenuVisible = next.layers.contains { next.titleButtons[$0.id] != nil && $0.bounds.minY < 720 } ? true : nil
            }
            if SecondLocalLaunch.checking, let section = SecondLocalLaunch.galleryMode,
               next.status.phase == .waitingForEvent, !next.isSystemLoadFrame {
                let target = secondGalleryStep == 0 ? "相册" : section
                if secondGalleryStep < 2 {
                    guard let handle = next.titleButtonLabels.first(where: { $0.value == target })?.key,
                          let index = next.titleButtons[handle],
                          let control = next.layers.first(where: { $0.id == handle }) else {
                        throw ResourceError.rejected("second_gallery_target_unavailable_\(secondGalleryStep)")
                    }
                    secondGalleryStep += 1
                    pending = .canvasClick(x:Int32(control.bounds.midX),y:Int32(control.bounds.midY),titleButton:index)
                    continue
                }
                if secondGalleryStep == 2 {
                    let targets = next.stopCallbackButtons.values.map { "\($0.array).\($0.index)" }.sorted()
                    let page = next.status.currentLocation?.sourceFile ?? "-"
                    let note = "second_gallery page=\(page) step=\(secondGalleryStep) controls=\(targets.joined(separator:",")) missing=\(next.unavailableLayers.count) bars=\(next.soundmodeBarControls.count)"
                    FileHandle.standardError.write(Data((note+"\n").utf8))
                    guard let current = currentReplay?.saveURL, let tag = CommandLine.arguments.last else {
                        throw ResourceError.rejected("second_gallery_save_dir")
                    }
                    let folder = current.deletingLastPathComponent().appendingPathComponent(tag)
                    let png = try captureScenePNG(next,through:.max,showPointerHover:false)
                    try png.write(to:folder.appendingPathComponent("gallery.png"),options:.withoutOverwriting)
                }
                if let action = try await verifySecondGalleryAction(next) {
                    secondGalleryStep += 1
                    pending = action
                    continue
                }
                finishSecondCheck(SecondLocalLaunch.checkMode)
                return
            }
            if SecondLocalLaunch.checking, startedFromLaunch, next.secondCanAdvance,
               SecondLocalLaunch.checkMode == "voice-auto" {
                let entries = await session.historyForReader()
                guard let line = entries.last, entries.count <= 24 else {
                    throw ResourceError.rejected("second_auto_voice_position")
                }
                if secondAutoTest == 0 {
                    if line.voice.isEmpty {
                        pending = .click
                        continue
                    }
                    let path = line.voice.replacingOccurrences(of:"\\",with:"/").lowercased()
                    guard next.secondAutoAvailable, await session.secondWaitsForSpeech(),
                          let handle = audioSources.first(where: {
                              $0.value.sourceFile.lowercased().hasSuffix("/"+path)
                          })?.key,let voice = audio[handle],voice.isPlaying else {
                        throw ResourceError.rejected("second_auto_voice_not_playing")
                    }
                    pauseHistorySpeech()
                    let pausedTime = voice.currentTime
                    guard historySpeech?.0 == handle, !voice.isPlaying else {
                        throw ResourceError.rejected("second_history_pause")
                    }
                    try await Task.sleep(for:.milliseconds(150))
                    guard abs(voice.currentTime-pausedTime)<0.05 else { throw ResourceError.rejected("second_history_pause_drift") }
                    resumeHistorySpeech()
                    guard historySpeech == nil, voice.isPlaying else {
                        throw ResourceError.rejected("second_history_resume")
                    }
                    FileHandle.standardError.write(Data("second_history_pause stopped=1 resumed=1\n".utf8))
                    secondVoiceRemaining = voice.duration - voice.currentTime
                    secondVoiceAutoLine = entries.count
                    secondAutoStart = ProcessInfo.processInfo.systemUptime
                    secondAutoTest = 1
                    pending = .secondAuto
                    continue
                }
                if secondAutoTest == 1, next.dialogueAutoActive {
                    if entries.count == secondVoiceAutoLine { return }
                    let elapsed = ProcessInfo.processInfo.systemUptime - secondAutoStart
                    guard entries.count == secondVoiceAutoLine + 1, secondVoiceRemaining > 0,
                          elapsed + 0.12 >= secondVoiceRemaining else {
                        throw ResourceError.rejected("second_auto_cut_off_voice")
                    }
                    FileHandle.standardError.write(Data("second_auto_voice row=\(secondVoiceAutoLine) remaining=\(secondVoiceRemaining) elapsed=\(elapsed)\n".utf8))
                    secondAutoTest = 2
                    pending = .click
                    continue
                }
                guard secondAutoTest == 2, !next.dialogueAutoActive, entries.count == secondVoiceAutoLine + 1 else {
                    throw ResourceError.rejected("second_auto_cancel_advanced")
                }
                finishSecondCheck("voice-auto")
                return
            }
            if SecondLocalLaunch.checking, startedFromLaunch, next.secondCanAdvance,
               SecondLocalLaunch.checkMode == "automatic" {
                let entries = await session.dialogueHistory()
                guard let line = entries.last, !line.text.isEmpty,
                      next.messageLayers.contains(where: { $0.isVisible && $0.text.contains(line.text) }) else {
                    throw ResourceError.rejected("second_auto_missing_text")
                }
                let h = Data(line.text.utf8).sha256Hex
                if secondAutoBodies.last != h {
                    secondAutoBodies.append(h)
                    FileHandle.standardError.write(Data("second_auto row=\(entries.count) text=\(h) enabled=\(next.dialogueAutoActive)\n".utf8))
                }
                if secondAutoTest == 0 {
                    guard next.secondAutoAvailable else { throw ResourceError.rejected("second_auto_missing_button") }
                    secondAutoTest = 1
                    secondAutoStart = ProcessInfo.processInfo.systemUptime
                    pending = .secondAuto
                    continue
                }
                if secondAutoTest == 1 && next.dialogueAutoActive {
                    if secondAutoBodies.count < 4 { return }
                    secondAutoTest = 2
                    pending = .secondAuto
                    continue
                }
                guard secondAutoTest == 2, !next.dialogueAutoActive, secondAutoBodies.count == 4 else {
                    throw ResourceError.rejected("second_auto_not_stopped")
                }
                let dt = ProcessInfo.processInfo.systemUptime - secondAutoStart
                FileHandle.standardError.write(Data("second_auto_stopped elapsed=\(dt) lines=\(entries.count)\n".utf8))
                finishSecondCheck("automatic")
                return
            }
            if SecondLocalLaunch.checking, startedFromLaunch, next.secondCanAdvance,
               SecondLocalLaunch.checkMode == "history" {
                let entries = await session.historyForReader()
                if entries.count < 21 {
                    pending = .click
                    continue
                }
                guard entries.count == 21, let voiced = entries.first(where:{ !$0.voice.isEmpty }),
                      !voiced.speaker.isEmpty, SecondHistoryView.matches(voiced,query:voiced.speaker,voicedOnly:true),
                      !SecondHistoryView.matches(entries[0],query:"",voicedOnly:true) else {
                    throw ResourceError.rejected("second_history_binding")
                }
                let (bytes,gain) = try await session.secondHistoryAudio(voiced.voice)
                guard (0...1).contains(gain) else { throw ResourceError.rejected("second_history_mix") }
                let replay = try AVAudioPlayer(data:bytes)
                replay.volume = 0
                guard replay.play() else { throw ResourceError.rejected("second_history_play") }
                try await Task.sleep(for:.milliseconds(220))
                let played = replay.currentTime
                replay.stop()
                guard played > 0, state?.status.steps == next.status.steps else { throw ResourceError.rejected("second_history_seek") }
                FileHandle.standardError.write(Data("second_history lines=\(entries.count) voices=\(entries.filter{ !$0.voice.isEmpty }.count) seconds=\(played) gain=\(gain) preserved=1\n".utf8))
                finishSecondCheck("history")
                return
            }
            if SecondLocalLaunch.checking, next.canStartFromTitle, !startedFromLaunch,
               SecondLocalLaunch.checkMode.hasPrefix("cold-") {
                let flags = await session.secondFlags()
                FileHandle.standardError.write(Data("second_cold flags=\(flags.map(String.init).joined(separator:","))\n".utf8))
            }
            if SecondLocalLaunch.checking, let plan = SecondLocalLaunch.fastChoices, startedFromLaunch {
                if next.canStartFromTitle {
                    let flags = await session.secondFlags()
                    guard secondRouteIndex == plan.count else { throw ResourceError.rejected("second_fast_premature_return") }
                    let result = "second_route title=1 steps=\(next.status.steps) flags=\(flags.map(String.init).joined(separator:",")) choices=\(secondRouteIndex)"
                    FileHandle.standardError.write(Data((result+"\n").utf8))
                    finishSecondCheck(SecondLocalLaunch.checkMode)
                    return
                } else if next.waitingForChoice {
                    guard secondRouteIndex < plan.count, next.choices == [0,1],
                          next.choices.allSatisfy({ next.choiceText[$0]?.isEmpty == false }) else {
                        throw ResourceError.rejected("second_choice_binding")
                    }
                    let command = plan[secondRouteIndex]
                    let hashes = next.choices.map { Data((next.choiceText[$0] ?? "").utf8).sha256Hex }
                    let triggers = next.layers.filter { next.choiceButtons[$0.id] != nil && $0.opacity > 0 }
                    let receipt = "second_choice index=\(secondRouteIndex) value=\(command) labels=\(hashes.joined(separator:",")) drawn=\(triggers.count) missing=\(next.unavailableLayers.count)"
                    FileHandle.standardError.write(Data((receipt+"\n").utf8))
                    secondRouteIndex += 1
                    pending = .choice(command)
                    continue
                } else if next.secondCanAdvance {
                    pendingForward = false
                    pending = nil
                    continue
                } else if let entry = next.textInput {
                    pending = .submitText(entry.initialText.isEmpty ? "検証" : entry.initialText,true)
                    continue
                }
            }
            if SecondLocalLaunch.checking, ["interrupt","read-only"].contains(SecondLocalLaunch.checkMode),
               startedFromLaunch, next.secondCanAdvance {
                if !secondInterruptObserved {
                    secondInterruptObserved = true
                    pendingForward = SecondLocalLaunch.checkMode == "read-only"
                    pending = nil
                    continue
                }
                let positions = try await sampledLiveStreamPositions(in:session,identity:next.playbackIdentity)
                let current = await session.dialogueHistory()
                guard let body = current.last?.text, next.messageLayers.contains(where: { $0.isVisible && $0.text.contains(body) }) else {
                    throw ResourceError.rejected("second_skip_transfer_visibility")
                }
                FileHandle.standardError.write(Data("second_interrupt position=\(current.count) streams=\(positions.count) body=\(Data(body.utf8).sha256Hex)\n".utf8))
                finishSecondCheck(SecondLocalLaunch.checkMode)
                return
            }
            if SecondLocalLaunch.checking, SecondLocalLaunch.checkMode == "option",
               next.canStartFromTitle, !startedFromLaunch {
                guard let id = next.titleButtonLabels.first(where: { $0.value == "设置" })?.key,
                      let index = next.titleButtons[id], let button = next.layers.first(where: { $0.id == id }) else {
                    throw ResourceError.rejected("second_config_button_unavailable")
                }
                startedFromLaunch = true
                pending = .canvasClick(x:Int32(button.bounds.midX),y:Int32(button.bounds.midY),titleButton:index)
                continue
            }
            if !SecondLocalLaunch.isBundled, next.canStartFromTitle || next.fifthTitleMenu,
               (next.fifth && titleMenuVisible == nil ||
                (launch?.startAtTitle == true || launch?.openLoadMenu == true || launch?.checkTitleQuitResponse != nil || FirstLocalLaunch.checkSettings) &&
                    !startedFromLaunch && titleMenuVisible != true) {
                titleMenuVisible = true
                pending = next.fifth ? .titlePointer(x: 640, y: 660) : .titlePointer(x: 1100, y: 360)
            } else if let gate = FifthRoute.selected, launch?.checkTitleQuitResponse != nil,
                      next.canStartFromTitle, !startedFromLaunch {
                startedFromLaunch = true
                let label = gate.stage == "options" ? "设置" : gate.stage == "files" ? "读取存档" : "退出"
                pending = try await titlePress(next,label:label,kind:gate.manualPage ?? "quit")
            } else if FirstLocalLaunch.checkSettings, next.first, next.canStartFromTitle, !startedFromLaunch {
                startedFromLaunch = true
                pending = try await titlePress(next, label: "设置", kind: "settings")
            } else if FirstLocalLaunch.isChecking, next.first, launch?.checkTitleQuitResponse != nil,
                      next.canStartFromTitle, !startedFromLaunch {
                startedFromLaunch = true
                pending = try await titlePress(next, label: "退出", kind: "quit")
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
                if FifthRoute.selected?.route == true || (next.first && FirstLocalLaunch.isChecking && drivesReplay) {
                    pending = try await titlePress(next,label:"开始游戏",kind:"start")
                } else { pending = .start }
            } else if SecondLocalLaunch.checking, SecondLocalLaunch.checkMode == "story", startedFromLaunch,
                      next.status.phase == .waitingForEvent, !next.isSystemLoadFrame, !next.waitingForChoice,
                      next.windowSaveButton != nil, !next.messages.isEmpty {
                let visible = next.messageLayers.filter { $0.isVisible && $0.canvasBounds != nil }
                let history = await session.dialogueHistory()
                guard let text = history.last(where: { item in
                    !item.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
                        visible.contains(where: { $0.text.contains(item.text) })
                })?.text else { throw ResourceError.rejected("second_story_body_not_visible") }
                let digest = Data(text.utf8).sha256Hex
                FileHandle.standardError.write(Data("second_story input=\(launchClicks) step=\(next.status.steps) visible=\(visible.count) text=\(digest)\n".utf8))
                if launchClicks == 28 {
                    finishSecondCheck("story")
                    return
                }
                launchClicks += 1
                try await Task.sleep(for: .milliseconds(250))
                pending = .click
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
                if next.first && FirstLocalLaunch.isChecking {
                    guard next.choices == [0, 1], next.choicesOnCanvas else {
                        throw ResourceError.rejected("first_choice_presentation")
                    }
                    for option in next.choices {
                        guard let target = next.layers.last(where: { next.choiceButtons[$0.id] == option }),
                              target.firstSelection, next.visibleChoiceButtons[target.id] == option else {
                            throw ResourceError.rejected("first_choice_binding")
                        }
                        let point = CGPoint(x: target.bounds.midX, y: target.bounds.midY)
                        let hits = next.layers.filter { next.choiceButtons[$0.id] != nil && $0.containsInteractivePoint(point) }
                        guard CGRect(x: 0, y: 0, width: 1280, height: 720).contains(point),
                              hits.count == 1, hits.first?.id == target.id else {
                            throw ResourceError.rejected("first_choice_hit_test")
                        }
                    }
                    let canvas = try await waitForCanvas(next)
                    guard canvas.step == next.status.steps, canvas.stamp == next.presentationStamp else {
                        throw ResourceError.rejected("first_choice_canvas_not_submitted")
                    }
                    FileHandle.standardError.write(Data("player_first_choice_drawn=\(choiceCursor + 1) labels=2 hit_targets=2 steps=\(canvas.step)\n".utf8))
                }
                if FifthRoute.selected != nil {
                    guard let target = next.layers.last(where: { next.choiceButtons[$0.id] == choice }),
                          next.choicesOnCanvas, next.choiceText[choice]?.isEmpty == false else {
                        throw ResourceError.rejected("fifth_choice_presentation")
                    }
                    let point = CGPoint(x:target.bounds.midX,y:target.bounds.midY)
                    let hits = next.layers.filter { next.choiceButtons[$0.id] != nil && $0.containsInteractivePoint(point) }
                    guard hits.count == 1, hits.first?.id == target.id else {
                        throw ResourceError.rejected("fifth_choice_hit_test")
                    }
                    try await verifyButtonPress(target,in:next,kind:"choice")
                    FifthRoute.record("choice", ["ordinal":choiceCursor,"chosen":choice,"offered":next.choices,
                        "step":next.status.steps,"drawn":next.choicesOnCanvas,"point":[point.x,point.y],
                        "id":String(target.id),"centered":target.fifthSelection])
                }
                choiceCursor += 1
                pending = .choice(choice)
            } else if startedFromLaunch, next.status.phase == .waitingForEvent || next.waitingForClick,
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
        if layer.backgroundResource?.sourceSHA256 == "6bc736bafc4cd9201c690042ce31aab147a59d052a920212d6f043a4c673efc9" {
            let rect = CGRect(x: CGFloat(layer.x) - 212, y: CGFloat(layer.y) + (SecondLocalLaunch.isBundled ? 10 : 14), width: 440, height: 28)
            return (viewport.displayRect(rect), .identity)
        }
        if layer.backgroundResource?.sourceSHA256 == SecondLocalLaunch.dialogText {
            let rect = CGRect(x: CGFloat(layer.x) - 400, y: CGFloat(layer.y) - 25, width: 800, height: 50)
            return (viewport.displayRect(rect), .identity)
        }
        if layer.backgroundResource?.sourceSHA256 == FirstTitleSurface.dialogSurface.rawValue {
            let rect = CGRect(x:CGFloat(layer.x)-400, y:CGFloat(layer.y)-25, width:800, height:50)
            return (viewport.displayRect(rect), .identity)
        }
        if layer.backgroundResource?.sourceSHA256 == FifthTitleScene.dialog {
            // Layout_YesNo creates an 800 x 50 live surface. Both the frame
            // and the text use centered keys, with the text ten pixels higher.
            let rect = CGRect(x: CGFloat(layer.x) - 400, y: CGFloat(layer.y) - 35, width: 800, height: 50)
            return (viewport.displayRect(rect), .identity)
        }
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

    @MainActor private func waitForCanvas(_ frame: PlayerState) async throws -> (count: UInt64, step: Int, stamp: UInt64) {
        let canvas = FifthCanvasCounter.shared
        let attempt = ContinuousClock.now
        while canvas.read().stamp != frame.presentationStamp && attempt.duration(to:.now) < .milliseconds(450) {
            try await Task.sleep(for:.milliseconds(4))
        }
        return canvas.read()
    }

    @MainActor private func verifyButtonPress(_ item: PlayerLayer, in frame: PlayerState, kind: String) async throws {
        let box = item.bounds
        let point = CGPoint(x:box.midX,y:box.midY)
        guard CGRect(x:0,y:0,width:1280,height:720).contains(point),
              item.containsInteractivePoint(point) else { throw ResourceError.rejected("fifth_button_outside_view") }
        if FifthRoute.selected?.scout != true {
            let received = try await waitForCanvas(frame)
            guard received.stamp == frame.presentationStamp, received.step == frame.status.steps else {
                throw ResourceError.rejected("fifth_button_not_submitted")
            }
        }
        let sound = frame.buttonSounds[item.id]?[1]
        FifthRoute.record("button",["kind":kind,"step":frame.status.steps,"id":String(item.id),
            "rect":[box.minX,box.minY,box.width,box.height],"point":[point.x,point.y],
            "sound":sound?.source.rangeSHA256 ?? ""])
        if let sound {
            playButtonAudio(sound)
            await buttonAudioTask?.value
            try Task.checkCancellation()
        }
    }

    @MainActor private func titlePress(_ frame: PlayerState, label: String, kind: String) async throws -> PlayerSession.Input {
        guard let handle = frame.titleButtonLabels.first(where: { $0.value == label })?.key,
              let index = frame.titleButtons[handle], let layer = frame.layers.last(where: { $0.id == handle }) else {
            throw ResourceError.rejected("fifth_title_button_unavailable")
        }
        let point = CGPoint(x:layer.bounds.midX,y:layer.bounds.midY)
        guard frame.layers.last(where: { frame.titleButtons[$0.id] != nil && $0.containsInteractivePoint(point) })?.id == handle
        else { throw ResourceError.rejected("fifth_title_button_hit_test") }
        try await verifyButtonPress(layer, in:frame, kind:kind)
        return .canvasClick(x:Int32(point.x),y:Int32(point.y),titleButton:index)
    }

    @MainActor private func measureManual(_ page: String, frame: PlayerState) async throws {
        guard ["option","file"].contains(page), let game = currentReplay?.game,
              frame.isSystemLoadFrame, frame.status.phase == .waitingForEvent,
              frame.unavailableLayerCount == 0, frame.unimplementedAnimationCount == 0 else {
            throw ResourceError.rejected("fifth_reference_task")
        }
        let received = try await waitForCanvas(frame)
        let data = try SafeDirectory(game).read("html/\(page).jpg",limit:4*1024*1024)
        let reference = try ResourceImage.decode(data).image
        let renderer = ImageRenderer(content: sceneFrameCanvas(frame,showPointerHover:false,
            cursorUptime:0) { _,_ in true }.frame(width:1280,height:720).background(.black))
        guard received.stamp == frame.presentationStamp, received.step == frame.status.steps, let image = renderer.cgImage else {
            throw ResourceError.rejected("fifth_reference_render")
        }
        try FifthAVAudit.compare(image,to:reference,scene:page,step:frame.status.steps,evidence:"manual",
            referenceSHA:data.sha256Hex,independent:true)
        for bar in frame.soundmodeBarControls where bar.knob != nil {
            let rect = frame.interactiveTrack(bar)
            guard let thumb = frame.layers.first(where: { $0.id == UInt64.max / 2 + bar.handle }),
                  let geometry = BarPointerGeometry(knobLength:32,trackLength:bar.trackSize.x,maximum:bar.maximum),
                  geometry.value(pointer:0,origin:0,rounding:.nearestEven) == 0,
                  geometry.value(pointer:bar.trackSize.x,origin:0,rounding:.nearestEven) == bar.maximum,
                  rect.contains(thumb.bounds), thumb.bounds.midY == rect.midY else {
                throw ResourceError.rejected("fifth_manual_slider_mismatch")
            }
            FifthRoute.record("track",["name":bar.callbackName,"origin":[bar.origin.x,bar.origin.y],
                "rect":[rect.minX,rect.minY,rect.width,rect.height],
                "center":[thumb.bounds.midX,thumb.bounds.midY],"value":bar.value,"maximum":bar.maximum])
        }
        FifthRoute.record("layout",["page":page,"submitted":received.count,
            "controls":frame.stopCallbackButtons.count,"slots":frame.loadMenuButtons.count,
            "bands":try FifthAVAudit.bands(image,reference:reference)])
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }

    @MainActor private func auditScene(_ frame: PlayerState, plan: FifthRoute) async throws {
        routeInteractions += 1
        let step = frame.status.steps
        let position = frame.status.currentLocation
        let live = plan.scout ? FifthCanvasCounter.shared.read() : try await waitForCanvas(frame)
        let atTitle = frame.canStartFromTitle
        let match = plan.stage == "compare" && step == 0 && !atTitle && !frame.isSystemLoadFrame
        let take = atTitle || match || frame.waitingForChoice ||
            (!plan.scout && (routeInteractions < 16 || routeInteractions % 16 == 0))
        var sample = ""
        if take {
            let renderer = ImageRenderer(content: sceneFrameCanvas(frame, showPointerHover:false,
                cursorUptime:0) { _,_ in true }.frame(width:1280,height:720).background(.black))
            guard let picture = renderer.cgImage, picture.width == 1280, picture.height == 720 else {
                throw ResourceError.rejected("fifth_route_frame_unavailable")
            }
            sample = try FifthAVAudit.rgb(picture,width:160,height:90).sha256Hex
            if match, let name = launch?.checkLoadConfirmationSlot, let bank = currentReplay?.saveURL {
                let original = try SafeDirectory(bank).read(name, limit:SaveEnvelope.maxFileBytes)
                guard let reference = try ResourceImage.decodeSaveThumbnail(original)?.image else {
                    throw ResourceError.rejected("fifth_reference_thumbnail_missing")
                }
                let independent = !frame.layers.contains { $0.id == PlayerLayer.savedCaptureID }
                try FifthAVAudit.compare(picture,to:reference,scene:name,step:step,evidence:"v11-thumbnail",
                    referenceSHA:original.sha256Hex,independent:independent)
                // These V11 reference images precede the dialogue and
                // selection controls. Keep a second, fixed scene-only score.
                let scene = ImageRenderer(content:sceneFrameCanvas(frame,showPointerHover:false,cursorUptime:0) {
                    p,_ in p < 1000
                }.frame(width:1280,height:720).background(.black))
                guard let clean = scene.cgImage else { throw ResourceError.rejected("fifth_reference_scene") }
                try FifthAVAudit.compare(clean,to:reference,scene:name,step:step,evidence:"v11-before-ui",
                    referenceSHA:original.sha256Hex,independent:independent)
                let layers = frame.layers.filter { $0.opacity > 0 }
                let details: [[String:Any]] = layers.map { item in
                    let bounds = item.bounds
                    return ["priority":item.priority,"id":String(item.id),"alpha":item.opacity,
                            "choice":frame.visibleChoiceButtons[item.id] ?? -1,"frame":item.isWindowControl,
                            "menu":item.isUpperDialogueMenu, "cursor":item.isDialogueCursor,
                            "rect":[bounds.minX,bounds.minY,bounds.width,bounds.height]]
                }
                FifthRoute.record("composition",["scene":name,"layers":details,
                    "bands":try FifthAVAudit.bands(picture,reference:reference)])
                let boundaries = Set(layers.map(\.priority)).sorted()
                for priority in boundaries.prefix(32) {
                    let partial = ImageRenderer(content:sceneFrameCanvas(frame,showPointerHover:false,cursorUptime:0) {
                        p,_ in p <= priority
                    }.frame(width:1280,height:720).background(.black))
                    guard let layerImage = partial.cgImage else { throw ResourceError.rejected("fifth_layer_render") }
                    FifthRoute.record("prefix",["priority":priority,
                        "bands":try FifthAVAudit.bands(layerImage,reference:reference)])
                }
            }
            if atTitle, let game = currentReplay?.game {
                let bytes = try SafeDirectory(game).read("html/title.jpg",limit:4*1024*1024)
                let reference = try ResourceImage.decode(bytes).image
                try FifthAVAudit.compare(picture,to:reference,scene:"title",step:step,evidence:"manual",
                    referenceSHA:bytes.sha256Hex,independent:true)
            }
        }
        let text = frame.messageLayers.filter { $0.isVisible && $0.canvasBounds != nil }.map(\.text)
        let spoken = text.isEmpty ? "" : try JSONEncoder().encode(text).sha256Hex
        FifthRoute.record("scene",["id":routeInteractions,"step":step,"submitted":live.count,
            "onCanvas":live.step==step && live.stamp==frame.presentationStamp,
            "published":frame.presentationStamp,"drawn":live.stamp,"probe":sample,"text":spoken,"choice":frame.choices,
            "audio":frame.activeSoundChannels.count,"movie":frame.movieRequest != nil,
            "file":position?.sourceSHA256 ?? "", "line":position?.lineNumber ?? 0,
            "visible":frame.layers.filter { $0.opacity > 0 }.count, "missing":frame.unavailableLayerCount])
        if match {
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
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
            ($0.isDialogueCursor || $0.firstPetals != nil) && $0.opacity > 0 && includes($0.priority, $0.id)
        }) {
            // The wait marker follows display time even while the script's
            // placement clock is paused or an automatic callback is running.
            TimelineView(.animation(minimumInterval: 1.0 / (state.reducedResolution ? 30.0 : 60.0))) { _ in
                sceneFrameCanvas(state, showPointerHover: true, cursorUptime: ProcessInfo.processInfo.systemUptime,
                                 live:true, includes: includes)
            }
        } else {
            sceneFrameCanvas(state, showPointerHover: true, cursorUptime: 0, live:true, includes: includes)
        }
    }

    @ViewBuilder
    private func sceneFrameCanvas(_ state: PlayerState, showPointerHover: Bool, cursorUptime: TimeInterval,
                                  live: Bool = false, includes: @escaping (Int32, UInt64) -> Bool) -> some View {
        if state.reducedResolution {
            GeometryReader { geometry in
                canvasContent(state, showPointerHover: showPointerHover, cursorUptime: cursorUptime, live:live, includes: includes)
                    .frame(width: geometry.size.width * 0.5, height: geometry.size.height * 0.5)
                    .drawingGroup(opaque: false, colorMode: .nonLinear)
                    .scaleEffect(2, anchor: .topLeading)
            }
        } else {
            canvasContent(state, showPointerHover: showPointerHover, cursorUptime: cursorUptime, live:live, includes: includes)
        }
    }

    @ViewBuilder
    private func canvasContent(_ state: PlayerState, showPointerHover: Bool, cursorUptime: TimeInterval,
                               live: Bool, includes: @escaping (Int32, UInt64) -> Bool) -> some View {
        if let noise = state.layers.first(where: { $0.linearNoise != nil && includes($0.priority,$0.id) }) {
            // The normal opacity is applied to the result of the full
            // linear-light operation. Upper layers must not be tinted.
            let key = (noise.priority,noise.id)
            ZStack {
                rasterCanvas(state,showPointerHover:showPointerHover,cursorUptime:cursorUptime,live:false) {
                    includes($0,$1) && ($0,$1) < key
                }
                rasterCanvas(state,showPointerHover:showPointerHover,cursorUptime:cursorUptime,live:false) {
                    includes($0,$1) && ($0,$1) <= key
                }.opacity(Double(noise.opacity) / 255)
                rasterCanvas(state,showPointerHover:showPointerHover,cursorUptime:cursorUptime,live:live) {
                    includes($0,$1) && ($0,$1) > key
                }
            }
        } else {
            rasterCanvas(state,showPointerHover:showPointerHover,cursorUptime:cursorUptime,live:live,includes:includes)
        }
    }

    private func rasterCanvas(_ state: PlayerState, showPointerHover: Bool, cursorUptime: TimeInterval,
                              live: Bool, includes: @escaping (Int32, UInt64) -> Bool) -> some View {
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
            var cameraTint = state.camera.flatMap { camera -> V11CameraSaveState.RenderSample? in
                camera.colorAlpha > 0 && camera.blendMode == 0 &&
                    includes(camera.upperPriority, .max) ? camera : nil
            }
            func applyTint(before priority: Int32?) {
                guard let sample = cameraTint, priority.map({ $0 > sample.upperPriority }) ?? true else { return }
                let rgb = sample.colorRGB
                let color = Color(red: Double((rgb >> 16) & 255) / 255,
                                  green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255,
                                  opacity: Double(sample.colorAlpha) / 255)
                context.fill(Path(viewport.canvasBounds), with: .color(color))
                cameraTint = nil
            }
            func projectedContext(_ priority: Int32?) -> GraphicsContext {
                var local = context
                let projection = viewport.projection(state.camera, for: priority)
                if !projection.isIdentity { local.concatenate(projection) }
                return local
            }
            func drawMessage(_ layer: ScriptMachine.MessageTextLayer) {
                applyTint(before: layer.priority)
                let background = backgrounds[layer.id]
                // A message and its raster can share the same script image object.
                let opacity = state.fullTextAlphas[layer.id] ?? background?.opacity ?? 255
                guard opacity > 0, let geometry = messageGeometry(layer, background: background, viewport: viewport) else { return }
                // The number/date row sits only 20 design pixels above the preview.
                // Limit these adjustments to the eight title-02 slots in a save/load menu.
                let isSecondSlot = SecondLocalLaunch.isBundled && state.isSystemLoadFrame &&
                    (!state.loadMenuButtons.isEmpty || !state.saveMenuButtons.isEmpty) &&
                    layer.priority == 110 && layer.backgroundResource == nil &&
                    ((198...199).contains(layer.x) || (829...834).contains(layer.x)) &&
                    (133...561).contains(layer.y)
                let slotHeader = isSecondSlot && layer.text.hasPrefix("No.")
                let slotPreview = isSecondSlot && !slotHeader
                let slotX: Int32 = layer.x < 640 ? 198 : 834
                let slotY: Int32 = slotHeader ? 136 + ((layer.y - 133) / 135) * 135 : layer.y
                let frame = geometry.frame.offsetBy(
                    dx:slotHeader ? CGFloat(slotX - layer.x) * viewport.scale : 0,
                    dy:(slotPreview ? 8 : CGFloat(slotY - layer.y)) * viewport.scale)
                let text = NSMutableAttributedString()
                let musicCaption = (state.fifth || SecondLocalLaunch.isBundled) && layer.backgroundResource?.sourceSHA256 ==
                    "6bc736bafc4cd9201c690042ce31aab147a59d052a920212d6f043a4c673efc9"
                // The first room creates SeekText as a 200×50 empty surface
                // at (300,78) with a 14×14 font. Its periodic clear rewrites
                // only the digits. Retain the original size above the rail.
                let firstClock = state.first && state.musicRoom && layer.x == 300 && layer.y == 78 &&
                    layer.backgroundResource == nil
                let firstPrompt = state.first && layer.backgroundResource?.sourceSHA256 == ScriptMachine.firstDialogSurface
                let slotText = state.firstSlotTextSize(layer)
                let centered = firstClock || firstPrompt || musicCaption || state.fifth && layer.backgroundResource?.sourceSHA256 == FifthTitleScene.dialog ||
                    layer.backgroundResource?.sourceSHA256 == SecondLocalLaunch.dialogText
                for run in layer.runs {
                    if centered && run.horizontalAdvance != nil { continue }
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
                    let height: Int32
                    if firstClock { height = 14 }
                    else if musicCaption { height = 16 }
                    else if slotHeader { height = min(16,run.height) }
                    else if slotPreview { height = min(18,run.height) }
                    else { height = slotText?.height ?? run.height }
                    let fontSize = max(1, CGFloat(height) * viewport.scale)
                    let fontName = state.firstChinese && (run.fontName == nil || run.fontName == "黑体" ||
                        run.fontName?.applyingTransform(.fullwidthToHalfwidth, reverse: false)?.hasPrefix("MS ") == true)
                        ? "PingFangSC-Regular" : run.fontName
                    let baseFont = dialogueFont(fontName, size: fontSize)
                    let widthScale = CGFloat(slotText?.width ?? run.width) / CGFloat(slotText?.height ?? run.height)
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
                        appendDialogueText(run.text, to: text, baseFont: baseFont, size: fontSize,
                                           widthScale: widthScale, color: color)
                    }
                }
                if centered && text.length > 0 {
                    let paragraph = NSMutableParagraphStyle()
                    paragraph.alignment = .center
                    text.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.length))
                }
                let typesetter = CTFramesetterCreateWithAttributedString(text)
                let path = CGPath(rect: CGRect(origin: .zero, size: frame.size), transform: nil)
                let textFrame = CTFramesetterCreateFrame(typesetter, CFRange(), path, nil)
                if background?.messageSurfaceOrigin != nil, text.length > 0,
                   let lines = CTFrameGetLines(textFrame) as? [CTLine], let lastLine = lines.last {
                    var baseline = CGPoint.zero
                    CTFrameGetLineOrigins(textFrame, CFRange(location: lines.count - 1, length: 1), &baseline)
                    let lineWidth = CTLineGetTypographicBounds(lastLine, nil, nil, nil)
                    dialogueEnd = CGPoint(x: frame.minX + baseline.x + lineWidth,
                                          y: frame.maxY - baseline.y).applying(geometry.transform)
                }
                let textContext = projectedContext(layer.priority)
                textContext.withCGContext { graphics in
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
                        CTFrameDraw(textFrame, surfaceContext)
                        graphics.draw(surface, at: CGPoint(x: -marginX, y: -marginY))
                    } else {
                        graphics.textMatrix = .identity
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
                if state.dialogueWindowHidden &&
                    (layer.isWindowControl || layer.isDialogueCursor || dialogueIDs.contains(layer.id)) { continue }
                // Draw the message just above its own background, before later peers.
                while !descendingAlbumViewerOrder, nextMessage < messages.count,
                      (messages[nextMessage].priority, messages[nextMessage].layer.id) < (layer.priority, layer.id) {
                    drawMessage(messages[nextMessage].layer)
                    nextMessage += 1
                }
                applyTint(before: layer.priority)
                if let petals = layer.firstPetals, layer.dialogueFrameTextures == nil {
                    petals.draw(in: projectedContext(layer.priority), uptime: cursorUptime,
                                origin: viewport.origin, scale: viewport.scale, opacity: layer.opacity)
                    continue
                }
                if let mix = layer.firstCrossfade {
                    let rect = viewport.displayRect(layer.bounds)
                    var target = projectedContext(layer.priority)
                    target.opacity = Double(layer.opacity) / 255
                    target.drawLayer { group in
                        let weight = mix.transfer == 255 ? 1.0 : Double(mix.transfer >> 1) / 128
                        group.opacity = 1 - weight
                        group.draw(Image(decorative: layer.image, scale: 1), in: rect)
                        group.blendMode = .plusLighter
                        group.opacity = weight
                        group.draw(Image(decorative: mix.other, scale: 1), in: rect)
                    }
                    continue
                }
                if let draws = layer.fifthDraws {
                    for draw in draws where draw.alpha > 0 && !draw.rect.isEmpty {
                        var target = projectedContext(layer.priority)
                        target.opacity = Double(Int(draw.alpha) * Int(layer.opacity) / 255) / 255
                        if draw.blend == 3 { target.blendMode = .plusLighter }
                        if draw.blend == 4 { target.blendMode = .screen }
                        if draw.blend == 5 { target.blendMode = .multiply }
                        let box = viewport.displayRect(draw.rect.offsetBy(dx:layer.generatorOffset.x,dy:layer.generatorOffset.y))
                        if draw.rotation != 0 {
                            target.translateBy(x: box.midX, y: box.midY)
                            target.rotate(by: .degrees(draw.rotation))
                            target.translateBy(x: -box.midX, y: -box.midY)
                        }
                        let texture = Image(decorative: draw.image, scale: 1)
                        target.draw(texture.interpolation(draw.sampling == 1 ? .none : .low), in: box)
                    }
                    continue
                }
                if let textures = layer.dialogueFrameTextures {
                    var pendingPetals = layer.firstPetals
                    for texture in textures {
                        if let petals = pendingPetals, !texture.beforePetals {
                            petals.draw(in: projectedContext(layer.priority), uptime: cursorUptime,
                                        origin: viewport.origin, scale: viewport.scale, opacity: layer.opacity)
                            pendingPetals = nil
                        }
                        var textureContext = projectedContext(layer.priority)
                        let alpha = (Int(texture.alpha) * Int(layer.opacity) + 127) / 255
                        textureContext.opacity = Double(alpha) / 255
                        let rect = viewport.displayRect(texture.bounds)
                        if texture.rotation != 0 {
                            textureContext.translateBy(x: rect.midX, y: rect.midY)
                            textureContext.rotate(by: .degrees(texture.rotation))
                            textureContext.translateBy(x: -rect.midX, y: -rect.midY)
                        }
                        textureContext.draw(Image(decorative: texture.image, scale: 1)
                            .interpolation(layer.firstTimed ? .low : .none), in: rect)
                    }
                    pendingPetals?.draw(in: projectedContext(layer.priority), uptime: cursorUptime,
                                        origin: viewport.origin, scale: viewport.scale, opacity: layer.opacity)
                    continue
                }
                let isHovered = layer.id == hoveredButton && layer.hoverImage != nil
                if let card = layer.firstThumbnail {
                    var target = projectedContext(layer.priority)
                    target.opacity = Double(layer.opacity) / 255
                    let frame = isHovered ? card.hover : card.rest
                    for (texture, offset) in [(frame, card.frameOffset), (layer.image, card.artOffset)] {
                        let box = CGRect(x: CGFloat(layer.x) + offset.x, y: CGFloat(layer.y) + offset.y,
                                         width: CGFloat(texture.width), height: CGFloat(texture.height))
                        target.draw(Image(decorative: texture, scale: 1), in: viewport.displayRect(box))
                    }
                    continue
                }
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
                var layerContext = projectedContext(layer.priority)
                if layer.isAdditiveParticleOverlay || layer.isAdditiveFlash { layerContext.blendMode = .plusLighter }
                if layer.isScreenParticleOverlay { layerContext.blendMode = .screen }
                layerContext.opacity = Double(layer.opacity) / 255
                if let motion = layer.choiceTransition { layerContext.opacity *= Double(motion.alpha) / 255 }
                if layer.isLockedTitleLabel {
                    // Button.b's *OnLockEnable settles at 63, also the
                    // constant opacity of its *OnLockOffMouse action.
                    layerContext.opacity *= 63.0 / 255.0
                }
                var frame = viewport.displayRect(bounds)
                if layer.isDialogueCursor {
                    // Click and Auto use the authored 75% texture scale.
                    frame = frame.insetBy(dx: frame.width / 8, dy: frame.height / 8)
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
                if let split = layer.linearNoise {
                    split.draw(in:layerContext,rect:frame,smooth:layer.textureFilter == 2)
                    continue
                }
                layerContext.draw(image, in: frame)
                if let caption = layer.firstCaption {
                    let rect = CGRect(x: CGFloat(layer.x) - 150, y: CGFloat(layer.y) - CGFloat(caption.height) / 2,
                                      width: CGFloat(caption.width), height: CGFloat(caption.height))
                    layerContext.draw(Image(decorative: caption, scale: 1), in: viewport.displayRect(rect))
                }
                if isHovered, state.titleButtons[layer.id] != nil, let mark = layer.titleHoverMark {
                    let center = CGPoint(x: layer.secondTitleButton ? frame.midX - 100 * viewport.scale
                        : frame.minX - 30 * viewport.scale, y: frame.midY)
                    let width = CGFloat(mark.width) * viewport.scale
                    let height = CGFloat(mark.height) * viewport.scale
                    var markerContext = context
                    markerContext.opacity = layerContext.opacity
                    markerContext.translateBy(x: center.x, y: center.y)
                    let elapsed = ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: 3)
                    markerContext.rotate(by: .degrees(elapsed * 120))
                    markerContext.draw(Image(decorative: mark, scale: 1),
                                       in: CGRect(x: -width / 2, y: -height / 2, width: width, height: height))
                }
                if traceTitleCanvas, let tick = layer.titleSceneTick {
                    let uptime = ProcessInfo.processInfo.systemUptime
                    FileHandle.standardError.write(Data("player_title_canvas tick=\(tick) uptime=\(uptime)\n".utf8))
                }
                if let index = state.visibleChoiceButtons[layer.id], let label = state.choiceText[index] {
                    let size = state.choiceTextSizes[layer.id]
                    let textScale = viewport.scale * (layer.choiceTransition?.scale ?? 1)
                    let width = min(frame.width, size.map { $0.width * textScale } ?? frame.width)
                    let height = min(frame.height, size.map { $0.height * textScale } ?? frame.height)
                    let labelX = layer.groupedSelection ? frame.midX - 279 * frame.width / 576 : frame.midX - width / 2
                    let labelY = layer.groupedSelection ? frame.midY - 13 * frame.height / 64 : frame.midY - height / 2
                    let textFrame = CGRect(x:labelX,y:labelY,width:width,height:height)
                    var labelContext = projectedContext(layer.priority)
                    labelContext.opacity = layerContext.opacity
                    labelContext.clip(to: Path(textFrame))
                    let style = state.choiceTextStyles[layer.id]
                    let font = dialogueFont(style?.fontName,
                        size: max(1, CGFloat(style?.height ?? 24) * textScale), supporting: label)
                    let color = dialogueColor(style?.colorARGB ?? 0xffff_ffff)
                    let text = Text(label).font(Font(font)).foregroundColor(Color(nsColor: color))
                    if layer.firstSelection {
                        labelContext.draw(text, at:CGPoint(x:frame.midX,y:frame.midY), anchor:.center)
                    } else {
                        labelContext.draw(text, in:textFrame)
                    }
                }
            }
            for message in messages.dropFirst(nextMessage) { drawMessage(message.layer) }
            applyTint(before: nil)
            if live && (FifthRoute.selected != nil || FirstLocalLaunch.isChecking) {
                FifthCanvasCounter.shared.didDraw(state.status.steps,stamp:state.presentationStamp)
            }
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

    // Exchange a single active recording at its observed cursor. The backing
    // player changes, but script identity and completion ownership do not.
    private func replaceFilteredStream(_ request: ScriptMachine.SoundFilterRequest, id: UUID, data: Data) throws {
        let channel = request.channel
        guard let current = audio[channel], current.isPlaying, audioSources[channel] == request.source,
              audioPlaybackSteps[channel] == request.playbackStep,
              audioFilters[channel] == FifthAudioFilter(volume: request.previous, chain: request.previousChain),
              let delegate = audioCompletions[channel], delegate.playbackID == id,
              delegate.repeats.configuredRepeats <= 0,
              !soundFades.keys.contains(where: { $0.channel == channel }) else {
            throw ResourceError.rejected("player_filter_handoff_identity_mismatch")
        }
        let replacement = try AVAudioPlayer(data: data)
        guard abs(replacement.duration - current.duration) < 0.02, replacement.prepareToPlay(),
              current.isPlaying else { throw ResourceError.rejected("player_filter_handoff_extent") }
        replacement.volume = current.volume
        replacement.pan = current.pan
        replacement.numberOfLoops = current.numberOfLoops
        current.pause()
        let cursor = current.currentTime
        guard cursor.isFinite, cursor >= 0, cursor < replacement.duration else {
            _ = current.play()
            throw ResourceError.rejected("player_filter_handoff_cursor")
        }
        replacement.currentTime = cursor
        replacement.delegate = delegate
        guard replacement.play() else {
            replacement.delegate = nil
            _ = current.play()
            throw ResourceError.rejected("player_filter_handoff_start")
        }
        current.delegate = nil
        current.stop()
        audio[channel] = replacement
        audioFilters[channel] = FifthAudioFilter(volume: request.updated)
        #if TITLE05_CHECKS
        FileHandle.standardError.write(Data("audit_filter_swap=1 step=\(request.playbackStep) cursor=\(cursor) active=\(replacement.isPlaying)\n".utf8))
        #endif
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
            exchange(&categoryGains, first, second)
            exchange(&audioFilters, first, second)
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
        if let id = completion?.playbackID, firstPausedTrack == id { firstPausedTrack = nil }
        completion?.channel = nil
        if let player = audio.removeValue(forKey: channel) {
            if let completion { completion.repeats.stop(player) }
            else { player.stop() }
        }
        audioSources.removeValue(forKey: channel)
        audioPlaybackSteps.removeValue(forKey: channel)
        audioGains.removeValue(forKey: channel)
        categoryGains.removeValue(forKey: channel)
        audioFilters.removeValue(forKey: channel)
        cancelSoundFades(channel: channel)
    }

    private func applySoundState(_ next: PlayerState, excludingSeekFor replacement: UInt64? = nil) {
        if next.isTerminal {
            stopAudio()
            return
        }
        categoryGains = next.channelMix.mapValues(normalizedVolume)
        for channel in Set(audio.keys).subtracting(next.activeSoundChannels) {
            removeAudio(channel: channel)
        }
        for (channel, volume) in next.immediateSoundVolumes where audio[channel] != nil {
            audioGains[channel] = streamGain(volume, on: channel)
        }
        for (channel, pan) in next.immediateSoundPans {
            audio[channel]?.pan = normalizedPan(pan)
        }
        for (channel, change) in next.soundVolumeChanges where channel != replacement {
            let pause = next.first && next.musicRoom && change.target == 0 &&
                ScriptMachine.streamSaveChannelIndex(channel) == 0
            applySoundChange(change, channel: channel, control: .volume, identity: next.playbackIdentity,
                             pauseAfterFade: pause)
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
                                  control: SoundControl, identity: UUID, pauseAfterFade: Bool = false) {
        let key = SoundFade(channel: channel, control: control)
        let previous = soundFades.removeValue(forKey: key)
        previous?.task.cancel()
        guard let player = audio[channel], let completion = audioCompletions[channel] else { return }
        let playbackID = completion.playbackID
        let target = control == .volume ? streamGain(change.target, on: channel) : normalizedPan(change.target)
        func apply(_ value: Float, channel: UInt64) {
            switch control {
            case .volume:
                audioGains[channel] = value
                player.volume = min(1, value * (categoryGains[channel] ?? 1) * masterGain)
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
                    if control == .volume {
                        soundFades[currentKey]?.appliedVolumeSample = (start, elapsed / .milliseconds(1))
                    }
                    if change.delay > 0, elapsed >= delay,
                       soundFades[currentKey]?.delayedControlStarted == false {
                        soundFades[currentKey]?.delayedControlStarted = true
                    }
                    if sample.completed {
                        if pauseAfterFade && player.isPlaying {
                            player.pause()
                            firstPausedTrack = playbackID
                            if FirstLocalLaunch.isChecking {
                                writeDisplayConfigurationTrace("player_first_music_paused playing=\(player.isPlaying) at_ms=\(Int(player.currentTime * 1000))")
                            }
                        }
                        break
                    }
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
            titleMenuVisible = nil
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

    @State private var secondObservedFrames = Set<String>()
    private func observeSecondWindow(_ frame: PlayerState, override: String? = nil) {
        let label: String
        if let override { label = override }
        else if frame.isWaitingForLoadConfirmation { label = "confirm" }
        else if frame.status.steps == 0 && frame.status.phase == .waitingForEvent && !frame.isSystemLoadFrame {
            label = "restored"
        }
        else if frame.isSystemLoadFrame && frame.status.phase == .waitingForEvent { label = "menu" }
        else if frame.canStartFromTitle && frame.status.phase == .waitingForEvent { label = "title" }
        else if frame.status.phase == .waitingForEvent && frame.messageLayers.contains(where: { $0.isVisible && $0.canvasBounds != nil }) {
            let active = frame.layers.contains { $0.id == frame.windowSaveButton && $0.opacity == 255 }
            label = active ? "ready" : "dialogue"
        } else { return }
        guard secondObservedFrames.insert(label).inserted else { return }
        do {
            guard let slot = currentReplay?.saveURL, let mode = CommandLine.arguments.last, masterGain == 0 else {
                throw ResourceError.rejected("second_window_check_state")
            }
            let buttonRects = frame.layers.filter { frame.titleButtons[$0.id] != nil || frame.stopCallbackButtons[$0.id] != nil ||
                frame.loadConfirmationButtons[$0.id] != nil || $0.id == frame.windowSaveButton || $0.id == frame.windowLoadButton }
                .map { "\($0.id)@\(Int($0.bounds.midX)),\(Int($0.bounds.midY))" }
            let visible = frame.messageLayers.filter { $0.isVisible && $0.canvasBounds != nil }
            if label == "confirm" {
                let prompts = visible.filter { $0.backgroundResource?.sourceSHA256 == SecondLocalLaunch.dialogText }
                guard prompts.count == 1, prompts[0].text != "_", prompts[0].text.count > 1,
                      frame.loadConfirmationButtons.count == 2 else { throw ResourceError.rejected("second_prompt_missing") }
            }
            let digest = Data(visible.map(\.text).joined(separator: "\n").utf8).sha256Hex
            let pixels = try captureScenePNG(frame, through: .max, showPointerHover: false)
            let url = slot.deletingLastPathComponent().appendingPathComponent(mode)
                .appendingPathComponent(label + ".png")
            try pixels.write(to: url, options: .withoutOverwriting)
            let record = "second_window=\(label) language=\(frame.secondChinese ? "zh-Hans" : "ja") muted=1 visible=\(NSApp.windows.contains { $0.isVisible }) classes=\(frame.layers.count) rejected=\(frame.unavailableLayers.count) controls=\(buttonRects.joined(separator: "/")) messages=\(visible.count) text=\(digest) frame=\(pixels.sha256Hex)"
            FileHandle.standardError.write(Data((record + "\n").utf8))
        } catch {
            FileHandle.standardError.write(Data("second_window_error=\(error)\n".utf8))
        }
    }

    private func show(_ next: PlayerState) {
        if next.second, next.canStartFromTitle, !next.isSystemLoadFrame,
           let selected = pendingSecondLanguage, (selected == .chinese) == next.secondChinese {
            pendingSecondLanguage = nil
            if SecondLocalLaunch.checking {
                let bank = currentReplay?.saveURL?.lastPathComponent ?? "-"
                FileHandle.standardError.write(Data("second_language selected=\(selected.rawValue) bank=\(bank)\n".utf8))
            } else {
                SecondLocalLaunch.remember(selected)
            }
        }
        if next.first, FirstLocalLaunch.isBundled {
            let language: PlayerLanguage = next.firstChinese ? .chinese : .japanese
            if FirstLocalLaunch.isChecking {
                if next.isWaitingForLoadConfirmation,
                   let prompt = next.messageLayers.first(where: { $0.backgroundResource?.sourceSHA256 == ScriptMachine.firstDialogSurface }) {
                    writeDisplayConfigurationTrace("player_first_prompt lang=\(language.rawValue) length=\(prompt.text.count) digest=\(Data(prompt.text.utf8).sha256Hex)")
                }
                if !next.isSystemLoadFrame && next.titleButtons.isEmpty && next.status.phase == .waitingForEvent {
                    let lines = next.messages.filter { !$0.isEmpty }.map { Data($0.utf8).sha256Hex }
                    let choices = next.choiceText.sorted { $0.key < $1.key }.map { Data($0.value.utf8).sha256Hex }
                    let signature = (lines+choices).joined(separator: ",")
                    if !signature.isEmpty && (checkedText.count < 8 || !choices.isEmpty) &&
                        checkedText.insert(signature).inserted {
                        writeDisplayConfigurationTrace("player_first_visible lang=\(language.rawValue) lines=\(lines.joined(separator: ",")) choices=\(choices.joined(separator: ","))")
                    }
                }
            } else if next.canStartFromTitle, !next.isSystemLoadFrame, lastFirstLanguage != language,
                      let slots = currentReplay?.saveURL {
                lastFirstLanguage = language
                do { try FirstLocalLaunch.remember(language, slots: slots) }
                catch { issue = "语言已切换，未能记住下次启动的语言。" }
            }
        }
        // Keep the complete settings frame visible while AppKit changes the
        // window. The intermediate snapshot has pending display transforms.
        // Publish the newly resolved layers only after the host acknowledges.
        if next.first, next.isSystemLoadFrame, next.status.phase == .waitingForEvent,
           next.status.currentLocation?.sourceSHA256 == ScriptMachine.firstConfigurationPage,
           state?.status.currentLocation?.sourceSHA256 == ScriptMachine.firstConfigurationPage,
           let request = next.displayConfigurationHostRequest, request.refreshRequested,
           request.fullScreen != nil {
            pendingFirstDisplay = request
            return
        }
        if let handle = firstKeyFocus,
           next.playbackIdentity != state?.playbackIdentity ||
           next.status.currentLocation?.sourceSHA256 != state?.status.currentLocation?.sourceSHA256 ||
           next.isSystemLoadFrame != state?.isSystemLoadFrame || next.firstKeyAction(handle) == nil {
            firstKeyFocus = nil
            hoveredButton = nil
        }
        state = next
        if !next.isSystemLoadFrame && next.sceneAudio?.id != sceneAudioID {
            sceneAudioPlayer?.stop()
            sceneAudioPlayer = nil
            sceneAudioID = next.sceneAudio?.id
            if let sound = next.sceneAudio {
                do {
                    let player = try AVAudioPlayer(data:sound.bytes)
                    player.volume = normalizedVolume(sound.volume) * masterGain
                    guard player.prepareToPlay(), player.play() else {
                        throw ResourceError.rejected("first_scene_audio_start")
                    }
                    sceneAudioPlayer = player
                } catch { issue = "场景音频 · \(error)" }
            }
        }
        if SecondLocalLaunch.checking { observeSecondWindow(next) }
        #if TITLE05_CHECKS
        if next.fifth, next.isSystemLoadFrame, next.status.phase == .waitingForEvent,
           let folder = ProcessInfo.processInfo.environment["MANGEKYOU_WINDOW_AUDIT"],
           let ops = ProcessInfo.processInfo.environment["MANGEKYOU_GUI_ACTIONS"], auditTaskFrames < 9 {
            let controls = next.stopCallbackButtons.map { "\($0.key)=\($0.value.array)[\($0.value.index)]" }.sorted()
            let layers = next.layers.filter { next.stopCallbackButtons[$0.id] != nil }
                .map { "\($0.id)@\(Int($0.bounds.midX)),\(Int($0.bounds.midY))" }
            if next.isWaitingForLoadConfirmation {
                let prompts = next.messageLayers.filter { $0.backgroundResource?.sourceSHA256 == FifthTitleScene.dialog }
                let sizes = prompts.map { $0.text.count }
                let valid = !prompts.isEmpty && prompts.allSatisfy { $0.text != "_" && $0.text.count > 1 }
                FileHandle.standardError.write(Data("audit_dialog=\(valid) prompt_sizes=\(sizes) answers=\(next.loadConfirmationButtons.count) underlying=\(next.stopCallbackButtons.count)\n".utf8))
            }
            let status = "audit_task=\(auditTaskFrames) reduced=\(next.reducedResolution) controls=\(controls.joined(separator: ",")) centers=\(layers.joined(separator: ";"))"
            FileHandle.standardError.write(Data("\(status)\n".utf8))
            if ops.contains("tasks") {
                do {
                    let png = try captureScenePNG(next, through: .max, showPointerHover: false)
                    try SafeDirectory(URL(fileURLWithPath: folder, isDirectory: true))
                        .writeNew("task-\(auditTaskFrames).png", data: png)
                } catch { FileHandle.standardError.write(Data("audit_task_error=\(error)\n".utf8)) }
            }
            auditTaskFrames += 1
        }
        #endif
        if let warning = next.saveWriteWarning {
            if warning.hasPrefix("configuration_committed_directory_sync_unconfirmed_errno_") {
                issue = "设置已更新，目录持久性同步未确认。\n\(warning)"
            } else {
                issue = "存档内容已更新，但目录持久性同步未确认；断电后是否保留新档尚不确定。\n\(warning)"
            }
        } else if issue?.hasPrefix("存档内容已更新，但目录持久性同步未确认；") == true ||
                    issue?.hasPrefix("设置已更新，目录持久性同步未确认。") == true {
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
            if FifthRoute.selected != nil {
                FifthRoute.record("terminal",["phase":next.status.phase.rawValue,"step":next.status.steps,
                    "source":next.status.currentLocation?.sourceFile ?? "-","line":next.status.currentLocation?.lineNumber ?? -1,
                    "quit":next.titleQuitCompleted,"reason":next.status.stopReason ?? ""])
            }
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
        if launch != nil && (!SecondLocalLaunch.isBundled || SecondLocalLaunch.checking) {
            if FifthRoute.selected != nil, next.status.phase == .waiting, next.unavailableLayers.isEmpty,
               next.unavailableLayerCount == 0 && next.unimplementedAnimationCount == 0 { return }
            let canvas = CGRect(x: 0, y: 0, width: PlayerViewport.width, height: PlayerViewport.height)
            let positioned = next.messageLayers.filter { $0.canvasBounds != nil }.count
            let viewport = PlayerViewport(canvas.size)
            let messagesOnCanvas = next.messageLayers.filter { message in
                let background = next.layers.first { $0.id == message.id }
                guard let geometry = messageGeometry(message, background: background, viewport: viewport) else { return false }
                return geometry.frame.applying(geometry.transform).intersects(canvas)
            }.count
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
            if let source = next.movieRequest?.resource, FifthRoute.selected != nil {
                movieStartedNS = DispatchTime.now().uptimeNanoseconds
                FifthRoute.record("movieStart",["source":source.sourceSHA256,"step":next.status.steps,
                    "muted":player.volume == 0])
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
            let simplifiedChinese = saveURL != nil && saveURL == launch?.simplifiedChineseSaves
            #if TITLE05_CHECKS
            let probeFast = ProcessInfo.processInfo.environment["MANGEKYOU_GUI_ACTIONS"]?.contains("fast") == true
            #else
            let probeFast = false
            #endif
            let firstSlotCheck = FirstLocalLaunch.isBundled && ProcessInfo.processInfo.environment["MANGEKYOU_FIRST_CHECK"] == "1" &&
                (launch?.checkDialogueSaveWrite == true || launch?.openLoadMenu == true)
            let accelerated = !SecondLocalLaunch.checking && (firstSlotCheck || FirstLocalLaunch.checkSettings || FirstLocalLaunch.fastPreview || probeFast || skipAudioForChoiceProbe || launch?.checkLoadRecovery == true || launch?.checkDialogueLoad == true ||
                launch?.checkExperimentalSaveAdoption == true || launch?.checkQuickSave == true ||
                launch?.checkQuickLoadConfirmation != nil || launch?.checkStartupBackupResponse != nil ||
                (launch?.checkTitleQuitResponse != nil && !FifthLocalLaunch.selfCheck && !SecondLocalLaunch.checking && FifthRoute.selected == nil) || launch?.checkAutosaveRecoveryResponse != nil ||
                launch?.checkWindowClose != nil ||
                launch?.checkMacExceptionBackup == true ||
                launch?.checkApplicationQuit != nil ||
                (launch?.replayRoute == true && launch?.realtimeRoute != true))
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
                                             resourceProvider: launch?.resourceProvider,
                                             simplifiedChinese: simplifiedChinese)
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
                revealedFirstReturnMenu = false
                timedWaitSaveProbeTriggered = false
                dialogueSaveProbeCompleted = false
                startedDialogueLoadProbe = false
                startedDialogueLogProbe = false
                titleMenuVisible = nil
                titleButtonGroup = nil
                launchClicks = 0
                observedOpacity = false
                loggedLayerIssues.removeAll()
                checkedText.removeAll()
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
                if let configurationIssue = opened.configurationRestoreIssue {
                    let message = "无法读取已保存的设置 · \(Self.playbackMessage(configurationIssue))"
                    if issue == nil { issue = message }
                    FileHandle.standardError.write(Data("player_configuration_restore_issue=\(configurationIssue)\n".utf8))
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

private struct SecondPulse: Sendable {
    let count: Int
    let caption: String
    let checkpoint: String
}

extension PlayerSession {
    fileprivate func secondFlags() -> [Int32] {
        ["A","B","C","D"].map { (try? machine.value(named:"#Game_" + $0 + "ClearFlag").integer) ?? -1 }
    }

    /// Remain in this session: commands and route decisions go through the
    /// same ScriptMachine that the player is using. Never choose a branch.
    fileprivate func forwardSecond(readOnly: Bool, positions: [UInt64:Double], limit: Int?,
        present: @MainActor @Sendable (SecondPulse) -> Bool) async throws -> SecondForward.Boundary {
        guard secondTitle, systemLoadTask == nil, saveDirectory != nil else {
            throw ResourceError.rejected("second_forward_context")
        }
        let previous = machine
        let oldID = playbackIdentity
        playbackIdentity = UUID()
        hostedAudioIDs.removeAll()
        lastSafeMacExceptionBackupMachine = nil
        lastSafeMacExceptionBackupSample = nil
        let clock = ContinuousClock()
        let start = clock.now
        var next = clock.now
        var cancel = false
        var last = -1
        do {
            var forward = try SecondForward(machine:&machine,directory:assets,onlyRead:readOnly,positions:positions)
            while true {
                try Task.checkCancellation()
                let render = clock.now >= next
                if let limit, forward.messages >= limit { cancel = true }
                guard let boundary = try forward.advance(&machine,stop:cancel,preview:render) else { continue }
                if boundary == .sample {
                    if last != forward.messages {
                        let caption = machine.visibleStoryDialogueBody ?? ""
                        let chapter = machine.researchCurrentStoryDialoguePosition?.sourceFile
                            .split(separator:"/").last.map(String.init) ?? ""
                        let pulse = SecondPulse(count:forward.messages,caption:caption,checkpoint:chapter)
                        if await present(pulse) { cancel = true }
                        last = forward.messages
                    }
                    next = clock.now.advanced(by:.milliseconds(110))
                    continue
                }
                try forward.handoff(&machine)
                if !forward.readKeys.isEmpty, let saveDirectory {
                    let keys = try ObservedDialogueReadHistory.recordBatch(forward.readKeys,in:saveDirectory)
                    machine.mergeObservedDialogueReadHistory(keys)
                }
                if SecondLocalLaunch.checking {
                    let seconds = start.duration(to:clock.now) / .seconds(1)
                    let visits = forward.visits.compactMap { s -> String? in
                        let file = String(s.split(separator:"/").last ?? "")
                        return file.hasPrefix("w17_") ? file : nil
                    }.sorted().joined(separator:",")
                    let line = "second_fast stop=\(boundary.rawValue) readOnly=\(readOnly) messages=\(forward.messages) steps=\(forward.commands) sources=\(forward.visits.count) finals=\(visits) movies=\(forward.movies.joined(separator:",")) starts=\(forward.starts) transitions=\(forward.transitions) time=\(seconds)"
                    FileHandle.standardError.write(Data((line+"\n").utf8))
                }
                return boundary
            }
        } catch {
            let whereAt = machine.playbackStatus.currentLocation
            if SecondLocalLaunch.checking {
                FileHandle.standardError.write(Data("second_fast_failure steps=\(machine.playbackStatus.steps) issue=\(error) source=\(whereAt?.sourceFile ?? "-") line=\(whereAt?.lineNumber ?? 0)\n".utf8))
            }
            machine = previous
            playbackIdentity = oldID
            throw error
        }
    }
}

extension PlayerWindow {
    private func verifySecondGalleryAction(_ frame: PlayerState) async throws -> PlayerSession.Input? {
        let mode = SecondLocalLaunch.checkMode
        let stage = secondGalleryStep
        let source = frame.status.currentLocation?.sourceSHA256 ?? ""
        let title = frame.titleButtonLabels.first { $0.value == "返回" }
        let controls = frame.stopCallbackButtons
        func press(_ group: String, _ index: Int32) throws -> PlayerSession.Input {
            guard let ref = controls.first(where: { $0.value.array==group && $0.value.index==index }),
                  let picture = frame.layers.first(where:{ $0.id==ref.key }), picture.opacity>0,
                  !picture.bounds.intersection(CGRect(x:0,y:0,width:1280,height:720)).isEmpty else {
                throw ResourceError.rejected("second_gallery_unavailable_\(group)_\(index)_\(stage)")
            }
            return .scriptButtonClick(x:Int32(picture.bounds.midX),y:Int32(picture.bounds.midY),array:group,index:index)
        }
        let marker = "second_gallery_action step=\(stage) source=\(source.prefix(9)) layers=\(frame.layers.count) missing=\(frame.unavailableLayers.count)"
        FileHandle.standardError.write(Data((marker+"\n").utf8))
        if let title, let index=frame.titleButtons[title.key], let back=frame.layers.first(where:{ $0.id==title.key }) {
            return .canvasClick(x:Int32(back.bounds.midX),y:Int32(back.bounds.midY),titleButton:index)
        }
        if frame.canStartFromTitle {
            guard stage>4 else { throw ResourceError.rejected("second_gallery_early_title") }
            return nil
        }
        if mode=="cg-motion" {
            switch stage {
            case 2: guard source==SecondTitleProfile.albumSHA else { break };return try press("pagebutton",1)
            case 3: guard source==SecondTitleProfile.albumSHA else { break };return try press("thumbutton",5)
            case 4,5,6:
                guard frame.albumViewer, let session else { break }
                let receipt=try await session.verifySecondAlbumMotion()
                FileHandle.standardError.write(Data("second_album_motion step=\(stage) \(receipt)\n".utf8))
                if stage==4 { return try press("viewbutton",1) }
                if stage==5 { return try press("viewbutton",3) }
                return .albumViewerKey(0x1001b)
            case 7: guard frame.albumViewer else { break };return .albumViewerKey(0x1001b)
            case 8: guard source==SecondTitleProfile.albumSHA else { break };return try press("button",0)
            default:break
            }
        } else if mode=="cg" {
            switch stage {
            case 2:
                guard source==SecondTitleProfile.albumSHA else { break }
                return try press("thumbutton",0)
            case 3: guard frame.albumViewer else { break };return try press("viewbutton",1)
            case 4: guard frame.albumViewer else { break };return try press("viewbutton",1)
            case 5: guard frame.albumViewer else { break };return try press("viewbutton",3)
            case 6: guard frame.albumViewer else { break };return try press("viewbutton",0)
            case 7: guard frame.albumViewer else { break };return .albumViewerKey(0x1001b)
            case 8: guard source==SecondTitleProfile.albumSHA else { break };return try press("pagebutton",1)
            case 9: guard source==SecondTitleProfile.albumSHA else { break };return try press("pagebutton",0)
            case 10: return try press("button",0)
            default:break
            }
        } else if mode=="music" {
            guard source==SecondTitleProfile.musicSHA else { throw ResourceError.rejected("second_music_control_lost") }
            if stage>=3 {
                try await Task.sleep(for:.milliseconds(300))
                let songs = audio.filter { audioSources[$0.key]?.sourceFile.lowercased().contains("/music/") == true }
                // The authored stop command fades the track to zero in 250 ms.
                // AVAudioPlayer may still run while the script is stopped.
                for _ in 0..<30 {
                    if !songs.keys.contains(where: { soundFades[SoundFade(channel:$0,control:.volume)] != nil }) { break }
                    try await Task.sleep(for:.milliseconds(40))
                }
                let playing = songs.filter { $0.value.isPlaying }.count
                let gain = songs.keys.compactMap { audioGains[$0] }.max() ?? 0
                let bus = songs.keys.compactMap { categoryGains[$0] }.max() ?? 0
                let loopState = try await session?.secondMusicLoopFlag() ?? false
                let mark = songs.keys.compactMap { audioSources[$0]?.sourceSHA256.prefix(12) }.sorted()
                let time = songs.values.map { $0.currentTime }.max() ?? 0
                let event = "second_music step=\(stage) playing=\(playing) streams=\(mark.joined(separator:",")) position=\(time) gain=\(gain) bus=\(bus) loop=\(loopState ? 1 : 0)"
                FileHandle.standardError.write(Data((event+"\n").utf8))
            }
            switch stage {
            case 2: return try press("soundbutton",0)
            case 3: return try press("controlbutton",2)
            case 4: return try press("controlbutton",1)
            case 5: return try press("controlbutton",1)
            case 6: return try press("controlbutton",3)
            case 7,8:
                let code = stage==7 ? "@@!seek" : "@@!volume"
                guard let bar = frame.soundmodeBarControls.first(where: { $0.callbackName==code && !$0.locked }) else {
                    throw ResourceError.rejected("second_music_slider_unavailable_\(stage)")
                }
                let value = bar.value == bar.maximum / 2 ? bar.maximum / 4 : bar.maximum / 2
                return .scriptBarValueChange(handle:bar.handle,value:value)
            case 9: return try press("controlbutton",0)
            case 10: return try press("button",0)
            default: break
            }
        } else if mode=="memory" || mode=="memory-choice" {
            switch stage {
            case 2: guard source==SecondTitleProfile.memorySHA else { break }; return try press("pagebutton",1)
            case 3: guard source==SecondTitleProfile.memorySHA else { break }; return try press("pagebutton",0)
            case 4: guard source==SecondTitleProfile.memorySHA else { break }; return try press("thumbutton",mode=="memory-choice" ? 5 : 0)
            case 5:
                guard frame.secondCanAdvance, frame.messageLayers.contains(where: { $0.isVisible && $0.canvasBounds != nil }) else {
                    throw ResourceError.rejected("second_memory_no_story")
                }
                pendingForward = false
                return .timerTick
            case 6 where mode=="memory-choice":
                let controls = frame.layers.filter { frame.choiceButtons[$0.id] != nil && $0.opacity > 0 }
                let hitCount = controls.filter { button in
                    let center = CGPoint(x:button.bounds.midX, y:button.bounds.midY)
                    return button.secondSelection && button.choiceTransition?.alpha == 255 &&
                        abs(center.x - 640) <= 1 && button.containsInteractivePoint(center) &&
                        controls.filter { $0.containsInteractivePoint(center) }.count == 1
                }.count
                guard frame.waitingForChoice, frame.choices == [0,1], controls.count == 2, hitCount == 2,
                      frame.choices.allSatisfy({ frame.choiceText[$0]?.isEmpty == false }) else {
                    throw ResourceError.rejected("second_replay_choice_missing")
                }
                let labels = frame.choices.map { Data((frame.choiceText[$0] ?? "").utf8).sha256Hex }
                FileHandle.standardError.write(Data("second_memory_choice value=1 centered=\(hitCount) labels=\(labels.joined(separator:",")) drawn=\(controls.count)\n".utf8))
                return .choice(1)
            case 7 where mode=="memory-choice":
                guard frame.secondCanAdvance else { throw ResourceError.rejected("second_replay_did_not_resume") }
                pendingForward = false
                return .timerTick
            case 6,8: guard source==SecondTitleProfile.memorySHA else { break };return try press("button",0)
            default: break
            }
        }
        throw ResourceError.rejected("second_gallery_unexpected_step_\(stage)")
    }

    private func requestSecondForward(readOnly: Bool) {
        guard SecondLocalLaunch.isBundled, session != nil, video == nil, !showingHistory, !secondAdvancing,
              let frame = state, frame.secondCanAdvance else { return }
        if runningIdleTimer {
            deferredSecondControl = .forward(readOnly)
            return
        }
        guard work == nil else { return }
        pendingForward = readOnly
        send(.timerTick)
    }

    private func cancelSecondForward() {
        if secondAdvancing { stopRequested = true }
    }

    private func performSecondForward(_ session: PlayerSession, readOnly: Bool) async throws {
        // Keep user-initiated work responsive when the window is covered.
        // Release the activity at the next choice, on cancel and on error.
        let process = ProcessInfo.processInfo
        let activity = process.beginActivity(options:.userInitiatedAllowingIdleSystemSleep,
                                             reason:"Second title interactive fast-forward")
        defer { process.endActivity(activity) }
        secondAdvancing = true
        stopRequested = false
        secondMessageCount = 0
        secondCaption = ""
        secondInfo = nil
        defer { secondAdvancing = false; secondCaption = ""; stopRequested = false }
        let positions = audio.mapValues { max(0,$0.currentTime) }
        stopAudio()
        let automaticStop = SecondLocalLaunch.checking && ["interrupt","skip-save"].contains(SecondLocalLaunch.checkMode) ? 17 : nil
        let outcome = try await session.forwardSecond(readOnly:readOnly,positions:positions,limit:automaticStop) { pulse in
            self.secondMessageCount = pulse.count
            self.secondCaption = pulse.caption
            return self.stopRequested || self.session !== session
        }
        if outcome == .unread {
            secondInfo = "已到未读内容"
            Task {
                try? await Task.sleep(for:.seconds(2))
                if self.secondInfo == "已到未读内容" { self.secondInfo = nil }
            }
        }
    }

    @ViewBuilder private var secondForwardView: some View {
        if secondAdvancing {
            ZStack {
                Color.black.opacity(0.48).contentShape(Rectangle()).onTapGesture { cancelSecondForward() }
                VStack(alignment:.leading,spacing:12) {
                    HStack(spacing:12) {
                        Image(systemName:"forward.fill").foregroundStyle(.cyan)
                        Text(stopRequested ? "正在停止…" : "快进中").font(.headline)
                        Spacer(minLength:24)
                        Text("已推进 \(secondMessageCount) 句").monospacedDigit().foregroundStyle(.secondary)
                        Button("停止",action:cancelSecondForward).keyboardShortcut(.cancelAction)
                    }
                    Text(secondCaption).lineLimit(2).font(.system(size:17)).frame(maxWidth:.infinity,minHeight:50,alignment:.leading)
                }
                .padding(20).frame(maxWidth:590)
                .background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:16)).padding()
            }
        } else if let secondInfo {
            Text(secondInfo).padding(.vertical,10).padding(.horizontal,18)
                .background(.regularMaterial,in:Capsule()).allowsHitTesting(false)
        }
    }
}
