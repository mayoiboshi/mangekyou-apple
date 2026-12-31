import AVKit
import AppKit
import SwiftUI
import MangekyouCore
import MangekyouMedia

struct PlayerVideoView: NSViewRepresentable {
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

final class PlayerAudioCompletion: NSObject, AVAudioPlayerDelegate {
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

struct PlayerViewport {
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

struct PlayerCanvasClip: Shape {
    func path(in rect: CGRect) -> Path {
        Path(PlayerViewport(rect.size).canvasBounds.offsetBy(dx: rect.minX, dy: rect.minY))
    }
}

struct PlayerCanvasPointerInput: NSViewRepresentable {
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
