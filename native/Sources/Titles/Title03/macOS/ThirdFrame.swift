import AppKit
import AVFoundation
import SwiftUI
import MangekyouCore
import MangekyouMedia

struct DialogueFrameTexture: Sendable {
    let image: CGImage
    let bounds: CGRect
    let alpha: UInt8
    var usesBoundSource = false
}

struct PlayerLayer: Sendable, Identifiable {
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

struct PlayerCutinSource: Sendable {
    static let sha256 = "06e44e46d8ba357eb49f61bfca45c320aa0f281f3ec3656e1717f648edc13050"
    let resource: ScriptLocation
    let range: (offset: Int, length: Int, sha256: String)
}

struct PlayerCutin: Sendable {
    var elapsed: Int32 = 0
    let id: UInt64
    let priority: Int32
    let bounds: CGRect
    let opacity: UInt8
}

struct PlayerMenuSound: Sendable {
    let source: ScriptLocation
    let level: Int32
}

struct PlayerAudioBuses: Sendable {
    var levels: [Int32: Int32] = [:]
    var channels: [UInt64: Int32] = [:]
    var buttons: [UInt64: Int32] = [:]
    var system: Int32 { levels[3] ?? 256 }
    var movie: Int32 { levels[4] ?? 256 }
}

struct PlayerHistoryBar: Sendable {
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

struct PlayerState: Sendable {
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
    let dialogueSkipReadOnly: Bool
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

func writeDisplayConfigurationTrace(_ message: String) {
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
