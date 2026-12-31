import AVKit
import AVFoundation
import AppKit
import CoreText
import Combine
import SwiftUI
import MangekyouCore
import MangekyouMedia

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
    @State var thirdCheckFinishing = false
    @State private var thirdShelf: ThirdShelf?
    @State private var thirdPage = 0
    @State private var thirdNotice: String?
    @State var thirdTestStage = 0
    @State private var thirdClickWaits = 0
    @State private var thirdLastClickStep: Int?
    @State var thirdMusicStage = 0
    @State var thirdExtraPage = 0
    @State var thirdMusicFirst: String?
    @State var thirdMusicVolume: Int32?
    @State private var thirdRevealTapped = false
    @State private var thirdWheelTime: TimeInterval = 0
    @State private var thirdWheelEvent: TimeInterval = 0
    @State private var thirdWheelDelta: Int32 = 0
    @State private var thirdControlHeld = false
    @State private var forwardCheck = ThirdForwardCheck()
    @State var skipRun = ThirdSkipRun()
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
    @State var session: PlayerSession?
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
    @State var state: PlayerState?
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
    @State var audio: [UInt64: AVAudioPlayer] = [:]
    @State var audioSources: [UInt64: ScriptLocation] = [:]
    @State private var audioPlaybackSteps: [UInt64: Int] = [:]
    @State private var audioCompletions: [UInt64: PlayerAudioCompletion] = [:]
    @State private var audioGains: [UInt64: Float] = [:]
    @State var busLevels: [Int32: Int32] = [:]
    @State var channelTypes: [UInt64: Int32] = [:]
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
                playbackItems.append(.init(id: "player.forward.stop", title: "停止快进", enabled: true,
                                           perform: stopThirdForward))
            } else if ThirdDesktop.bundled, !frame.isSystemLoadFrame, !frame.messages.isEmpty,
                      !frame.waitingForChoice, !frame.dialogueWindowHidden {
                let read = frame.dialogueSkipReadOnly
                playbackItems.append(.init(id: read ? "player.forward.read" : "player.forward.all",
                                           title: read ? "仅快进已读文字" : "快进全部文字",
                                           enabled: (work == nil || runningIdleTimer) && thirdSkipInput(frame) != nil) {
                    guard let current = state, current.playbackIdentity == frame.playbackIdentity,
                          current.status.steps == frame.status.steps, let input = thirdSkipInput(current) else { return }
                    send(input)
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
                                    ? { stopThirdForward() } : nil,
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

    func thirdSkipInput(_ frame: PlayerState) -> PlayerSession.Input? {
        // Only the script's currently selectable SysButton[3] may start
        // skipping. In read-only mode the first unread stop blocks Ctrl.
        guard !frame.isSystemLoadFrame, !frame.waitingForChoice, !frame.textInProgress,
              !frame.dialogueWindowHidden, !frame.dialogueAutoActive, !frame.dialogueFastForwardActive,
              let button = frame.stopCallbackButtons.first(where: { $0.value.array == "sysbutton" && $0.value.index == 3 }),
              let layer = frame.layers.first(where: { $0.id == button.key && $0.isFastForwardButton && $0.opacity > 0 }),
              CGRect(x: 0, y: 0, width: 1280, height: 720).contains(layer.hitArea)
        else { return nil }
        return .scriptButtonClick(x: Int32(layer.bounds.midX), y: Int32(layer.bounds.midY),
                                  array: button.value.array, index: button.value.index)
    }

    private func stopThirdForward() {
        thirdControlHeld = false
        guard let session else { return }
        Task {
            await session.stopDialogueFastForward()
            guard self.session === session, !thirdControlHeld else { return }
            state?.dialogueFastForwardActive = false
        }
    }

    private func handleThirdControl(_ pressed: Bool) {
        guard pressed != thirdControlHeld else { return }
        if pressed {
            guard let state, work == nil || runningIdleTimer, thirdShelf == nil, !showingHistory,
                  !showingDiagnostics, video == nil, let input = thirdSkipInput(state) else { return }
            thirdControlHeld = true
            send(input)
        } else { stopThirdForward() }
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
        if key == .escape && frame.dialogueFastForwardActive {
            stopThirdForward()
            return true
        }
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

    nonisolated static func playbackMessage(_ reason: String) -> String {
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

    func sampledStreamPosition(_ player: AVAudioPlayer) throws -> (seconds: Double, milliseconds: Int32) {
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

    func drive(_ session: PlayerSession, input: PlayerSession.Input? = nil) async throws {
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
            if (ThirdDesktop.check == "journey" || ThirdDesktop.check == "skip"), startedFromLaunch, next.waitingForClick,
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
                if ["walk", "live", "config", "journey", "reveal", "history", "forward", "skip"].contains(check), next.canStartFromTitle, !startedFromLaunch {
                    let configuring = check == "skip" && !skipRun.configured
                    let target = (check == "config" || configuring) ? next.titleButtonLabels.first { $0.value == "设置" }?.key
                        : next.titleStartButton
                    guard let id = target, let index = next.titleButtons[id],
                          let button = next.layers.first(where: { $0.id == id }) else {
                        throw ResourceError.rejected("third_title_control_missing")
                    }
                    startedFromLaunch = !configuring
                    let point = button.bounds
                    guard point.width > 0, point.height > 0 else { throw ResourceError.rejected("third_start_hit_area") }
                    pending = .canvasClick(x: Int32(point.midX), y: Int32(point.midY), titleButton: index)
                    continue
                }
                if check == "forward", startedFromLaunch {
                    let history = await session.dialogueHistory()
                    let action = try forwardCheck.observe(next, button: thirdSkipInput(next), history: history)
                    switch action {
                    case .release:
                        await session.stopDialogueFastForward()
                        pending = .dialogueClock(50)
                    case .run(let input):
                        pending = input
                    case .finish:
                        thirdCheckFinishing = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            ThirdDesktop.inspectWindow("forward")
                        }
                        return
                    }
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
                if (check == "journey" || check == "skip"), startedFromLaunch, next.canStartFromTitle {
                    try await session.recordThirdEndpoint()
                    if check == "skip" { try skipRun.finish(frame: next, choices: choiceCursor) }
                    thirdCheckFinishing = true
                    ThirdDesktop.finishJourney(count: thirdTestStage, choices: choiceCursor, returned: true)
                    return
                }
                if (check == "journey" || check == "skip"), startedFromLaunch, next.waitingForChoice {
                    if check == "skip" {
                        let history = await session.dialogueHistory()
                        try skipRun.atChoice(next, index: choiceCursor, last: history.last?.text)
                    }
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
                if check == "skip", startedFromLaunch, !next.isSystemLoadFrame {
                    thirdTestStage += 1
                    let history = await session.dialogueHistory()
                    pending = try skipRun.advance(next, button: thirdSkipInput(next), last: history.last?.text)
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
                        if ThirdDesktop.check == "skip", !thirdCheckFinishing, task.entryLabel.lowercased() == "@@!config" {
                            try await configureThirdSkip(frame, session: session)
                            pending = nil
                            continue
                        }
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

    func seek(_ player: AVAudioPlayer, to milliseconds: Int32) {
        // 0x5a14d8 divides the stream seek operand by 1000.
        player.currentTime = min(player.duration, Double(max(0, milliseconds)) / 1000)
        if launch?.checkAudioResume == true {
            FileHandle.standardError.write(Data(
                "player_audio_seek requested_ms=\(milliseconds) actual_seconds=\(player.currentTime)\n".utf8))
        }
    }

    func seek(_ player: AVAudioPlayer, toSeconds seconds: Double) {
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
        if next.waitingForChoice || next.canStartFromTitle { thirdControlHeld = false }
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
                ThirdDesktop.check != "live") ||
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
