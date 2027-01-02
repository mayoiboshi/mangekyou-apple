import MangekyouCore
import SwiftUI
import UIKit

struct FirstPadPlayer: View {
    let game: PadGame
    let chinese: Bool
    let leave: () -> Void
    @Environment(\.scenePhase) private var phase
    @StateObject private var player = FirstPadSession()

    var body: some View {
        GeometryReader { area in
            let scale = min(area.size.width / 1280, area.size.height / 720) * (player.wide == false ? 0.9 : 1)
            ZStack {
                Color.black.ignoresSafeArea()
                ZStack {
                    if let error = player.error {
                        Text(verbatim: error + "\n\n轻触返回游戏库").multilineTextAlignment(.center).foregroundStyle(.white)
                    } else if let video = player.video {
                        Image(decorative: video, scale: 1).resizable().interpolation(.medium).scaledToFit()
                    } else if let frame = player.frame {
                        FirstPadCanvas(frame: frame, hidden: player.hidden, pressed: player.pressed,
                            auto: player.automatic, upper: player.upper, hover: player.hover, highlight: player.highlight,
                            sliderPreview: player.sliderPreview, logPreview: player.logPreview, host: player.overlay,
                            fontText: player.fonts[player.selectedFont].0, fontPreview: player.fonts[player.selectedFont].1)
                            .accessibilityHidden(true)
                    }
                    PadTouchSurface(player: player, leave: leave)
                }
                .frame(width: 1280 * scale, height: 720 * scale)
                .clipped()
                .position(x: area.size.width / 2, y: area.size.height / 2)
            }
        }
        .background(.black).statusBarHidden().persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
        .task { player.begin(game, chinese: chinese) }
        .onDisappear { player.close() }
        .onChange(of: player.finished) { _, value in if value { leave() } }
        .onChange(of: phase) { _, phase in player.suspendIfNeeded(background: phase != .active) }
    }
}

private struct PadTouchSurface: UIViewRepresentable {
    @ObservedObject var player: FirstPadSession
    let leave: () -> Void
    func makeUIView(context: Context) -> PadTouchView { PadTouchView() }
    func updateUIView(_ view: PadTouchView, context: Context) {
        view.player = player
        view.leave = leave
        view.refresh()
    }
}

/// Visible pixels never grow. Only the touch boxes do. Resolve a small
/// button inside a larger hit region (delete inside a slot) first, then
/// resolve competing expanded targets by distance to their original boxes.
struct PadTargets {
    typealias Control = FirstPadFrame.Control
    enum Item {
        case button(Control), bar(FirstSlider), log(ScriptMachine.DialogueLogScrollbar)
        case answer(Bool), font(Int), canvas, upper, history, back
        var id: UInt64? {
            switch self {
            case .button(let c): c.id
            case .bar(let b): b.handle
            case .log: PlayerLayer.logScrollbarTrackID
            case .answer(let yes): yes ? PadHostDialog.yes : PadHostDialog.no
            default: nil
            }
        }
    }
    struct Target {
        let item: Item
        let rect: CGRect
        let label: String
        let identifier: String
    }
    var items: [Target] = []
    private let minSize: CGFloat
    init(frame: FirstPadFrame?, dialog: PadHostDialog?, hidden: Bool, upper: Bool, scale: CGFloat) {
        minSize = min(76, max(40, 44 / max(scale, 0.01)))
        if let dialog {
            for (id, rect) in dialog.buttons {
                let yes = id == PadHostDialog.yes
                items.append(.init(item: .answer(yes), rect: rect, label: yes ? "确定" : "取消",
                                   identifier: yes ? "host.yes" : "host.no"))
            }
            if dialog.kind == .font {
                for (dir, x) in [(-1, 360), (1, 640)] {
                    items.append(.init(item: .font(dir), rect: CGRect(x: x, y: 300, width: 280, height: 50),
                                       label: dir < 0 ? "上一字体" : "下一字体", identifier: dir < 0 ? "font.prev" : "font.next"))
                }
            }
            return
        }
        guard let frame, !hidden else { return }
        for c in frame.actions where upper == c.upper {
            items.append(.init(item: .button(c), rect: c.frame, label: c.label, identifier: c.identifier))
        }
        if frame.confirmation || upper { return }
        for bar in frame.sliders where !bar.locked {
            let name = frame.sliderNames[bar.handle] ?? String(bar.handle)
            let labels = ["mastervolume": "总音量", "bgmvolume": "音乐音量", "sevolume": "效果音量", "syssevolume": "系统音量",
                          "voicevolume": "语音音量", "movievolume": "动画音量", "windowalpha": "窗口透明度",
                          "textspeed": "文字速度", "autospeed": "自动速度", "seek": "播放进度", "volume": "音量"]
            items.append(.init(item: .bar(bar), rect: bar.track, label: labels[name] ?? name, identifier: "slider." + name))
        }
        if let bar = frame.logBar, !bar.locked {
            let rect = CGRect(x: Int(bar.x), y: Int(bar.y), width: Int(ScriptMachine.DialogueLogScrollbar.trackWidth),
                              height: Int(bar.railHeight))
            items.append(.init(item: .log(bar), rect: rect, label: "滚动历史记录", identifier: "log.scroll"))
        }
    }

    func hit(_ point: CGPoint) -> Item? {
        var best: (rank: Int, distance: CGFloat, target: Item)?
        for target in items {
            let r = target.rect
            let enlarged = r.insetBy(dx: min(0, (r.width - minSize) / 2), dy: min(0, (r.height - minSize) / 2))
            guard enlarged.contains(point) else { continue }
            let small = target.identifier.hasPrefix("delete.")
            let direct = r.contains(point)
            let distance = hypot(max(0, abs(point.x - r.midX) - r.width / 2),
                                 max(0, abs(point.y - r.midY) - r.height / 2))
            let rank = small ? 0 : direct ? 1 : 2
            if let best, (best.rank, best.distance) <= (rank, distance) { continue }
            best = (rank, distance, target.item)
        }
        return best?.target
    }
}

private final class PadAccessibleTarget: UIAccessibilityElement {
    var perform: ((Int) -> Void)?
    override func accessibilityActivate() -> Bool { perform?(0); return true }
    override func accessibilityIncrement() { perform?(1) }
    override func accessibilityDecrement() { perform?(-1) }
}

private final class PadTouchView: UIView {
    weak var player: FirstPadSession?
    var leave: (() -> Void)?
    private var down: (point: CGPoint, time: TimeInterval, page: PadPage?, confirm: Bool, dialog: Bool, item: PadTargets.Item)?
    private var pointer = FirstControlInput()
    private var logGrip: CGFloat = 0
    private var accessibilityKey: String?
    private var scale: CGFloat { max(0.01, bounds.width / 1280) }
    private var targets: PadTargets {
        PadTargets(frame: player?.frame, dialog: player?.overlay, hidden: player?.hidden == true,
                   upper: player?.upper == true, scale: scale)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isAccessibilityElement = false
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layoutSubviews() { super.layoutSubviews(); refresh() }

    private func point(_ value: CGPoint) -> CGPoint {
        CGPoint(x: value.x / scale, y: value.y / scale)
    }

    @objc private func hover(_ recognizer: UIHoverGestureRecognizer) {
        guard down == nil else { return }
        let active = recognizer.state == .began || recognizer.state == .changed
        let hit = active ? targets.hit(point(recognizer.location(in: self)))?.id : nil
        if hit != player?.hover { player?.hover = hit }
    }

    private func activate(_ item: PadTargets.Item, at point: CGPoint? = nil, direction: Int = 0) {
        guard let player else { return }
        if player.error != nil { leave?(); return }
        switch item {
        case .answer(let yes): player.hostAnswer(yes)
        case .font(let dir): player.cycleFont(dir)
        case .bar(let bar):
            guard direction != 0 else { return }
            player.commitSlider(bar, value: min(bar.maximum, max(0, bar.value + Int32(direction))))
        case .log: player.scrollLog(older: direction < 0)
        case .button(let button): player.perform(button, at: point)
        case .upper: player.toggleUpper()
        case .history: player.showLog()
        case .back: player.back()
        case .canvas: if player.overlay == nil { player.emptyTap() }
        }
    }

    func refresh() {
        guard let player, !bounds.isEmpty else { return }
        let frame = player.frame
        let key = "\(bounds.size)-\(frame?.page.rawValue ?? "")-\(frame?.step ?? -1)-\(player.hidden)-\(player.upper)-\(player.canTap)-\(player.overlay != nil)-\(player.error != nil)-\(player.selectedFont)"
        guard key != accessibilityKey else { return }
        accessibilityKey = key
        var list = targets.items
        if player.overlay == nil && frame?.confirmation != true && player.upper == false {
            if frame == nil || frame?.page == .story || player.hidden || player.error != nil {
                list.append(.init(item: .canvas, rect: CGRect(x: 160, y: 110, width: 960, height: 460),
                                  label: player.error != nil ? "返回游戏库" : player.hidden ? "恢复对白" :
                                    player.readingMode == .manual ? "继续" : "停止播放", identifier: "player.canvas"))
            }
            if frame?.page == .story, !player.hidden {
                list.append(.init(item: .upper, rect: CGRect(x: 120, y: 0, width: 1040, height: 50),
                                  label: "展开顶部菜单", identifier: "game.upper"))
                if frame?.canLog == true {
                    list.append(.init(item: .history, rect: CGRect(x: 120, y: 580, width: 850, height: 100),
                                      label: "对话记录", identifier: "game.log"))
                }
            }
        }
        accessibilityElements = list.map { entry -> PadAccessibleTarget in
            let target = PadAccessibleTarget(accessibilityContainer: self)
            target.isAccessibilityElement = true
            target.accessibilityIdentifier = entry.identifier
            target.accessibilityLabel = entry.label
            target.accessibilityFrameInContainerSpace = entry.rect.applying(CGAffineTransform(scaleX: scale, y: scale))
            target.accessibilityTraits = .button
            if case .bar(let slider) = entry.item {
                target.accessibilityTraits = .adjustable
                target.accessibilityValue = "\(slider.value * 100 / slider.maximum)%"
            } else if case .log = entry.item { target.accessibilityTraits = .adjustable }
            target.perform = { [weak self] in self?.activate(entry.item, direction: $0) }
            return target
        }
    }

    override func accessibilityPerformEscape() -> Bool { player?.back(); return true }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first, let player, down == nil else { return }
        let p = point(touch.location(in: self))
        let item = targets.hit(p) ?? .canvas
        down = (p, touch.timestamp, player.frame?.page, player.frame?.confirmation == true, player.overlay != nil, item)
        player.hover = nil
        player.pressed = item.id
        switch item {
        case .bar(let bar):
            // Snap only the perpendicular coordinate to the original rail so
            // a finger can grab its expanded hit area without losing offset.
            let hit = CGPoint(x: min(bar.track.maxX - 0.01, max(p.x, bar.track.minX)), y: bar.track.midY)
            _ = pointer.change(.down, at: hit, target: bar.handle, slider: bar)
            updateDrag(item, at: p)
        case .log(let bar):
            let y = CGFloat(bar.y + bar.knobOffset)
            logGrip = (y...(y + 47)).contains(p.y) ? p.y - y : 23
            updateDrag(item, at: p)
        default: break
        }
    }

    private func updateDrag(_ item: PadTargets.Item, at p: CGPoint) {
        guard let player else { return }
        switch item {
        case .bar(let bar):
            _ = pointer.change(.dragged, at: p, target: bar.handle, slider: bar)
            if let value = pointer.preview(for: bar.handle) { player.sliderPreview = (bar.handle, value) }
        case .log(let bar):
            let y = max(CGFloat(bar.y), min(CGFloat(bar.y + bar.railHeight - 47), p.y - logGrip))
            player.logPreview = Int32(y.rounded())
        default:
            let target = targets.hit(p)?.id
            player.pressed = target == item.id ? target : nil
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let down, let touch = touches.first else { return }
        let p = point(touch.location(in: self))
        if case .canvas = down.item, down.page == .viewer, player?.panViewer(p) == true { return }
        updateDrag(down.item, at: p)
    }

    private func clear() {
        down = nil
        pointer = FirstControlInput()
        player?.pressed = nil
        player?.sliderPreview = nil
        player?.logPreview = nil
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { clear() }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        defer { clear() }
        guard let down, let touch = touches.first, let player else { return }
        if player.error != nil { leave?(); return }
        let frame = player.frame
        guard down.page == frame?.page, down.confirm == (frame?.confirmation == true),
              down.dialog == (player.overlay != nil) else { return }
        let p = point(touch.location(in: self))
        switch down.item {
        case .bar(let bar):
            let current = frame?.sliders.first { $0.handle == bar.handle }
            if case .commit(_, let value) = pointer.change(.up, at: p, target: bar.handle, slider: current),
               let current { player.commitSlider(current, value: value) }
            return
        case .log:
            updateDrag(down.item, at: p)
            if let y = player.logPreview { player.dragLog(y + 23) }
            return
        default: break
        }
        let dx = p.x - down.point.x, dy = p.y - down.point.y
        let threshold = max(36, 24 / scale)
        let horizontal = abs(dx) > abs(dy)
        if horizontal, dx > threshold, down.point.x < 65 { player.back(); return }
        if !down.dialog && !down.confirm && !player.hidden && !player.upper, let frame {
            if frame.page == .viewer, max(abs(dx), abs(dy)) > threshold {
                if player.panViewer(p) { return }
                let id = (horizontal ? dx : dy) < 0 ? "viewer.next" : "viewer.prev"
                if let item = frame.actions.first(where: { $0.identifier == id }) { player.perform(item) }
                return
            }
            if !horizontal && abs(dy) > threshold {
                if frame.page == .log {
                    player.scrollLog(older: dy < 0, count: 1 + Int(abs(dy) / 112))
                    return
                }
                if frame.page == .story {
                    if dy < 0 { player.showLog() } else { player.toggleUpper() }
                    return
                }
            }
            if horizontal && abs(dx) > threshold, let current = frame.slotPage {
                let page = current + (dx < 0 ? 1 : -1)
                if let tab = frame.actions.first(where: { $0.identifier == "page.\(page)" }) { player.perform(tab) }
                return
            }
        }
        guard hypot(dx, dy) < threshold else { return }
        if case .canvas = down.item {
            guard !down.dialog && !down.confirm else { return }
            if frame?.page == .story && !player.hidden && !player.upper {
                if down.point.y < 60 { player.toggleUpper(); return }
                if touch.timestamp - down.time > 0.45 { player.activate(.hide); return }
            }
        } else {
            guard let hit = targets.hit(p), hit.id == down.item.id else { return }
        }
        activate(down.item, at: p)
    }
}
