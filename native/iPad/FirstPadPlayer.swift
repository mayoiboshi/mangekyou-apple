import AVFoundation
import MangekyouCore
import SwiftUI

@MainActor final class FirstPadSession: ObservableObject {
    @Published private(set) var frame: FirstPadFrame?
    @Published private(set) var video: CGImage?
    @Published private(set) var canTap = false
    @Published private(set) var progressing = false
    @Published private(set) var readingMode: PadReadingMode = .manual
    var automatic: Bool { readingMode == .automatic }
    var skipping: Bool { readingMode == .skip }
    @Published var hidden = false
    @Published private(set) var upper = false
    @Published private(set) var overlay: PadHostDialog?
    @Published private(set) var selectedFont = 0
    private(set) var highlight = FirstTitleHighlight()
    @Published var pressed: UInt64? {
        didSet {
            if let pressed, pressed != oldValue {
                let now = ProcessInfo.processInfo.systemUptime
                highlight.enter(at: now, from: oldValue)
                highlight.select(pressed, at: now)
            }
        }
    }
    @Published var hover: UInt64? {
        didSet {
            if hover != oldValue { highlight.enter(at: ProcessInfo.processInfo.systemUptime, from: oldValue) }
        }
    }
    @Published var sliderPreview: (handle: UInt64, value: Int32)?
    @Published var logPreview: Int32?
    @Published private(set) var wide: Bool?
    var fonts: [(String, String?)] = [("默认", nil), ("苹方", "PingFangSC-Regular"),
        ("宋体", "Songti SC"), ("楷体", "Kaiti SC"), ("黑体", "Heiti SC"),
        ("ゴシック", "HiraginoSans-W4"), ("明朝", "HiraMinProN-W3")]
    private var musicTimer: Task<Void, Never>?
    private var menuProbe: Task<Void, Never>?
    private var lastPage: PadPage = .startup
    @Published var error: String?
    @Published var finished = false
    let mixer = PadMixer()
    private var runtime: FirstPadRuntime?
    private var work: Task<Void, Never>?
    private var pendingMode: PadReadingMode?
    private var nextAction: FirstPadFrame.Action?
    private var lastPulse: TimeInterval?
    private var sceneWorker: Task<Void, Never>?
    private var skipDelay = false
    private var delayActive = false
    private var revealingText = false
    private var mayReveal = false
    private var finishText = false
    private var idleFade: Task<Void, Never>?
    private var background = false
    private var stopped = false
    private var seenFailures: Set<String> = []
    private var waitingSince: Double?
    private var timedWaitMS = 0
    #if DEBUG
    private var measuredTaps = 0
    private var restored = false
    private var lastLine: String?
    private(set) var lineChanges = 0
    private var modeCheck: Task<Void, Never>?
    var inputReady: Bool { !stopped && work == nil && canTap && !isPaused }
    var checkRuntime: FirstPadRuntime? { PadDiagnostics.enabled ? runtime : nil }
    #endif
    private var fastProbe: Bool {
        PadDiagnostics.enabled && CommandLine.arguments.contains("--pad-short-opening")
    }
    private var isPaused: Bool { background || error != nil }

    func begin(_ game: PadGame, chinese: Bool) {
        guard work == nil, runtime == nil else { return }
        stopped = false
        work = Task {
            do {
                let vm = try await Task.detached(priority: .userInitiated) {
                    let docs = try SafeDirectory.appDocuments()
                    let prefix = PadDiagnostics.enabled ? (CommandLine.arguments.contains("--pad-menus")
                        ? "PadMenuChecks" : "PadTestProgress") : "Mangekyou"
                    let bank = try docs.ensureSubdirectory(prefix).ensureSubdirectory(chinese ? "Title01-zh-Hans" : "Title01")
                    return try FirstPadRuntime(directory: game.directory, chinese: chinese, bank: bank)
                }.value
                try Task.checkCancellation()
                runtime = vm
                try await loop(vm)
            } catch is CancellationError {
            } catch { report(error) }
            work = nil
        }
    }

    private func report(_ cause: Error) {
        guard !stopped else { return }
        cancelModes()
        PadDiagnostics.event("error")
        if PadDiagnostics.enabled { print("pad_runtime_issue=\(String(describing: cause).prefix(150))") }
        error = "播放在此处暂停。请确认原版目录完整、文件已下载，并检查音频输出是否可用。"
        try? mixer.suspend(true)
    }

    private func awaitActive() async throws {
        while isPaused { try await Task.sleep(for: .milliseconds(65)) }
        try Task.checkCancellation()
    }

    private func wait(milliseconds: Int32) async throws -> Int32 {
        if milliseconds <= 0 { return 0 }
        let wall = ContinuousClock()
        let start = wall.now
        try await Task.sleep(for: .milliseconds(milliseconds))
        let parts = start.duration(to: wall.now).components
        return max(milliseconds, Int32(clamping: parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000))
    }

    private func traceTap() {
        guard PadDiagnostics.enabled else { return }
        waitingSince = ProcessInfo.processInfo.systemUptime
        timedWaitMS = 0
    }

    private func playMovie(_ bytes: Data, gain: Float) async throws {
        let movie = try PadMovie(bytes)
        var shown = 0
        var elapsed = 0.0
        skipDelay = false
        delayActive = true
        frame = nil
        defer {
            PadDiagnostics.event("videoEnd", ["frames": shown, "audio": movie.hasAudio ? 1 : 0,
                                                "skipped": skipDelay ? 1 : 0])
            mixer.stop(PadMixer.movieChannel)
            video = nil
            delayActive = false
            skipDelay = false
        }
        if movie.hasAudio {
            try await mixer.play(.init(data: bytes, channel: PadMixer.movieChannel, repeats: 0, seek: 0, gain: gain)) {
                [weak self] _, cause in if let cause { self?.report(cause) }
            }
        }
        var last = ProcessInfo.processInfo.systemUptime
        while !skipDelay {
            if isPaused { try await awaitActive(); last = ProcessInfo.processInfo.systemUptime }
            guard let image = try await movie.next() else { break }
            try Task.checkCancellation()
            video = image
            shown += 1
            if shown == 1 {
                PadDiagnostics.event("videoFrame", ["width": image.width, "height": image.height])
            }
            let now = ProcessInfo.processInfo.systemUptime
            elapsed += now - last
            last = now
            let interval = Double(shown) / movie.frameRate - elapsed
            if interval > 0 { try await Task.sleep(for: .seconds(interval)) }
        }
    }

    private func draw(_ scene: FirstPadFrame) {
        var next = scene
        if scene.sceneLoop?.token != frame?.sceneLoop?.token {
            sceneWorker?.cancel()
            sceneWorker = nil
            if let loop = scene.sceneLoop { playScene(loop) }
        } else if let id = scene.sceneLoop?.handle, let old = frame?.layers.first(where: { $0.id == id }),
                  let i = next.layers.firstIndex(where: { $0.id == id }) {
            next.layers[i].image = old.image
        }
        if next.page != lastPage || next.confirmation != frame?.confirmation {
            pressed = nil
            hover = nil
            sliderPreview = nil
            logPreview = nil
            upper = false
            lastPage = next.page
        }
        if next.wide != nil { wide = next.wide }
        if let dialog = next.hostDialog { overlay = dialog }
        frame = next
        #if DEBUG
        if PadDiagnostics.enabled && CommandLine.arguments.contains("--pad-fades") {
            let planes = next.layers.filter { FirstSceneTransition.owns($0.id) }
            if let front = planes.last {
                PadDiagnostics.event("transition", ["step": next.step, "planes": planes.count,
                    "z": Int(front.priority), "alpha": Int(front.opacity), "typing": revealingText ? 1 : 0,
                    "chars": next.messages.reduce(0) { $0 + $1.layer.text.count }])
            }
        }
        #endif
        for failure in scene.failures where seenFailures.insert(failure).inserted {
            PadDiagnostics.event("unavailableLayer", ["step": scene.step])
            if PadDiagnostics.enabled { print("pad_layer=\(failure.prefix(150))") }
        }
    }

    private func playScene(_ loop: PadSceneLoop) {
        sceneWorker = Task { @MainActor [weak self] in
            do {
                while !Task.isCancelled {
                    let movie = try PadMovie(loop.data)
                    var deadline = ContinuousClock.now
                    while let image = try await movie.next() {
                        guard let self else { return }
                        if self.isPaused {
                            try await self.awaitActive()
                            deadline = .now
                        }
                        try Task.checkCancellation()
                        guard self.frame?.sceneLoop?.token == loop.token,
                              let index = self.frame?.layers.firstIndex(where: { $0.id == loop.handle }) else { return }
                        self.frame?.layers[index].image = image
                        deadline = max(.now, deadline.advanced(by: .seconds(1 / movie.frameRate)))
                        try await Task.sleep(until: deadline, clock: .continuous)
                    }
                }
            } catch is CancellationError {} catch { self?.report(error) }
        }
    }

    private func play(_ sound: PadSound, step: Int, vm: FirstPadRuntime) async throws {
        try await mixer.play(sound) { [weak self] channel, cause in
            guard let self, !self.stopped else { return }
            if let cause { self.report(cause); return }
            Task { await vm.soundEnded(channel: channel, step: step) }
        }
    }

    private func loop(_ vm: FirstPadRuntime) async throws {
        canTap = false
        progressing = true
        defer {
            progressing = false
            revealingText = false
            finishText = false
        }
        while true {
            try await awaitActive()
            let started = ProcessInfo.processInfo.systemUptime
            let event = try await vm.next(positions: mixer.positions())
            try Task.checkCancellation()
            switch event {
            case .capture(let snapshot):
                try await vm.supplyCapture(capture(snapshot))
            case .closeMenu:
                mixer.stop(PadMixer.previewChannel)
                upper = false
            case .restore:
                resetReading()
                mixer.stopAll()
                sceneWorker?.cancel()
                sceneWorker = nil
                #if DEBUG
                lastLine = nil
                lineChanges = 0
                restored = true
                #endif
                hidden = false
                upper = false
                frame = nil
            case .seek(let request):
                try await mixer.seek(request)
                try await vm.seeked(request)
            case .preview(let preview, let source, let step, let id):
                try await mixer.play(preview) { [weak self] _, cause in
                    if let cause { self?.report(cause); return }
                    Task { await vm.finishedPreview(source, step: step, session: id) }
                }
            case .movie(let data, let ticks, let gain, let intro):
                if fastProbe && intro {
                    PadDiagnostics.event("movieSkippedByTest")
                } else if !skipping {
                    try await playMovie(data, gain: gain)
                }
                try await vm.movieEnded(ticks)
            case .sound(let sound, let duration, let step):
                try await play(sound, step: step, vm: vm)
                try await vm.soundStarted(duration: duration)
            case .resumeVoice(let sound, let step):
                try await play(sound, step: step, vm: vm)
            case .stopVoice(let channel):
                mixer.stop(channel)
            case .clock(let mode):
                guard try await tick(vm, active: mode) else { return }
            case .swap(let request):
                mixer.swapStreams(request.first, request.second)
                try await vm.swapped(request)
            case .reveal(let scene, let remaining, let canComplete):
                let first = !revealingText
                revealingText = true
                mayReveal = canComplete
                draw(scene)
                if first { mixer.update(try await vm.audioState(), runtime: vm) }
                let ticks = try await frameInterval(remaining, started: started, quantum: 16)
                try await vm.advanceText(ticks: ticks, complete: finishText)
                if waitingSince != nil { timedWaitMS += Int(ticks) }
                if finishText || ticks >= remaining {
                    PadDiagnostics.event("textComplete", ["tap": finishText ? 1 : 0])
                    revealingText = false
                    finishText = false
                }
            case .delay(let scene, let milliseconds, let intro):
                draw(scene)
                mixer.update(try await vm.audioState(), runtime: vm)
                delayActive = true
                let amount: Int32
                if skipping || skipDelay || (fastProbe && intro) {
                    amount = milliseconds
                } else {
                    let quantum: Int32 = scene.transitioning ? 16 : (intro ? 41 : 32)
                    let ticks = try await frameInterval(milliseconds, started: started, quantum: quantum)
                    amount = skipDelay ? milliseconds : ticks
                    if waitingSince != nil { timedWaitMS += Int(amount) }
                }
                skipDelay = false
                delayActive = false
                try await vm.advanceTime(amount)
            case .display(let scene):
                revealingText = false
                finishText = false
                draw(scene)
                mixer.update(try await vm.audioState(), runtime: vm)
                if let request = scene.displayRequest {
                    await Task.yield()
                    try await vm.acknowledgeDisplay(request.revision, wide: request.wide)
                }
                let hasChoice = !scene.choices.isEmpty
                if hasChoice { resetReading() }
                #if DEBUG
                if PadDiagnostics.enabled, scene.page == .story, !scene.messages.isEmpty {
                    let line = scene.messages.map { $0.layer.text }.joined(separator: " ")
                    if lastLine != line { lineChanges += 1; lastLine = line }
                }
                #endif
                let positions = mixer.positions()
                PadDiagnostics.event(scene.page == .story ? "dialogue" : scene.page.rawValue, [
                    "layers": scene.layers.count, "buttons": scene.controls.count, "messages": scene.messages.count,
                    "choices": scene.choices.count, "step": scene.step, "missing": scene.failures.count,
                    "activeAudio": positions.count, "movingAudio": positions.values.filter { $0 > 0 }.count,
                    "sliders": scene.sliders.count, "confirmation": scene.confirmation ? 1 : 0,
                    "filePage": scene.slotPage ?? 0, "cursor": scene.marker == nil ? 0 : 1, "auto": scene.mode == .automatic ? 1 : 0,
                    "skip": scene.mode == .skip ? 1 : 0
                ])
                if let start = waitingSince {
                    let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                    PadDiagnostics.event("tapToFrame", ["totalMS": ms, "scriptMS": timedWaitMS,
                                                        "hostMS": max(0, ms - timedWaitMS)])
                    waitingSince = nil
                }
                canTap = true
                #if DEBUG
                if PadDiagnostics.enabled, CommandLine.arguments.contains("--pad-geometry") {
                    for bar in scene.sliders where scene.page == .music {
                        print("pad_bar=\(scene.sliderNames[bar.handle] ?? "-") active=\(!bar.locked) value=\(bar.value)/\(bar.maximum)")
                    }
                    for c in scene.controls {
                        print("pad_hit=\(c.identifier) enabled=\(c.enabled) at=\(Int(c.frame.midX)),\(Int(c.frame.midY)) size=\(Int(c.frame.width)),\(Int(c.frame.height))")
                    }
                }
                if PadDiagnostics.enabled && scene.mode == .manual {
                    if CommandLine.arguments.contains("--pad-menus") || CommandLine.arguments.contains("--pad-load-check")
                        || CommandLine.arguments.contains("--pad-save-check") {
                        if menuProbe == nil {
                            menuProbe = Task { [weak self] in await self?.checkMenus() }
                        }
                    } else if scene.title && !CommandLine.arguments.contains("--pad-manual") {
                        try await Task.sleep(for: .milliseconds(750))
                        guard !Task.isCancelled, !stopped else { return }
                        canTap = false
                        try await vm.start()
                        continue
                    }
                }
                if PadDiagnostics.enabled, restored, scene.page == .story, !scene.messages.isEmpty {
                    PadDiagnostics.event("resumedDialogue", ["messages": scene.messages.count])
                    restored = false
                }
                if PadDiagnostics.enabled && !hasChoice && scene.page == .story && measuredTaps < 5 &&
                    CommandLine.arguments.contains("--pad-tap-check") {
                    canTap = false
                    try await Task.sleep(for: .milliseconds(850))
                    measuredTaps += 1
                    traceTap()
                    try await vm.progress()
                    continue
                }
                if PadDiagnostics.enabled, scene.page == .story, !scene.messages.isEmpty, modeCheck == nil, menuProbe == nil,
                   CommandLine.arguments.contains("--pad-reading-check") {
                    modeCheck = Task { [weak self] in
                        do { try await self?.testReading() }
                        catch is CancellationError {}
                        catch { PadDiagnostics.event("readingCheckFailed") }
                    }
                }
                #endif
                if scene.page == .music && !scene.confirmation { armMusic() }
                if scene.transitioning && scene.mode == .manual { finishIdleFade(scene.step, vm: vm) }
                guard try await tick(vm, active: scene.mode) else { return }
            case .finished:
                cancelModes()
                mixer.stopAll()
                finished = true
                return
            }
        }
    }

    // A tap can complete text before the accompanying non-blocking fade
    // reaches its end. Finish just that layer stack, never issue a click.
    private func finishIdleFade(_ step: Int, vm: FirstPadRuntime) {
        idleFade?.cancel()
        idleFade = Task { [weak self] in
            var last = ProcessInfo.processInfo.systemUptime
            do {
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(16))
                    guard let self, !self.stopped, self.work == nil, self.frame?.step == step else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    let ticks = Int32(max(1, min(250, ((now - last) * 1000).rounded())))
                    last = now
                    guard !self.isPaused else { continue }
                    let layers = try await vm.idleTransition(step: step, ticks: ticks) ?? []
                    guard !Task.isCancelled, self.work == nil, var frame = self.frame, frame.step == step else { return }
                    frame.layers.removeAll { FirstSceneTransition.owns($0.id) }
                    frame.layers.append(contentsOf: layers)
                    frame.layers.sort { ($0.priority, $0.id) < ($1.priority, $1.id) }
                    frame.transitioning = !layers.isEmpty
                    self.frame = frame
                    if layers.isEmpty { return }
                }
            } catch is CancellationError {} catch { self?.report(error) }
        }
    }

    private func frameInterval(_ remaining: Int32, started: Double, quantum: Int32) async throws -> Int32 {
        // Decoding and composition count towards the frame's time budget.
        let spent = Int32(min(500, max(0, (ProcessInfo.processInfo.systemUptime - started) * 1000)))
        let waitMS = max(0, min(remaining, quantum) - spent)
        let slept = try await wait(milliseconds: waitMS)
        return min(remaining, max(1, spent + slept))
    }

    func activate(_ action: FirstPadFrame.Action) {
        guard !stopped, error == nil, overlay == nil else { return }
        if revealingText {
            if mayReveal { finishText = true }
            let stopOnly = action == .next || (automatic && action == .auto) || (skipping && action == .skip)
            if !stopOnly { nextAction = action }
            cancelModes()
            return
        }
        if action == .auto || action == .skip {
            let mode: PadReadingMode = action == .auto ? .automatic : .skip
            if mode == readingMode { cancelModes(); return }
            guard let frame, frame.waitingForTap, frame.choices.isEmpty, !hidden, !isPaused else { return }
            if work != nil {
                guard readingMode != .manual else { return }
                pendingMode = mode
                readingMode = mode
            } else if canTap {
                readingMode = mode
                send { [weak self] vm in try await self?.apply(mode, to: vm) }
            }
            return
        }
        if readingMode != .manual {
            if action != .next { nextAction = action }
            cancelModes()
            return
        }
        if action == .next {
            if hidden { hidden = false; return }
            if delayActive { skipDelay = true; return }
        }
        guard canTap, let frame, !progressing else { return }
        switch action {
        case .start: guard frame.title else { return }; send { try await $0.start() }
        case .next:
            guard frame.waitingForTap, frame.choices.isEmpty else { return }
            traceTap()
            send { try await $0.progress() }
        case .hide: cancelModes(); hidden.toggle()
        case .log: if frame.canLog { send { try await $0.openLog() } }
        case .back: send { try await $0.buttonBack() }
        case .auto, .skip: break
        default:
            if let control = frame.actions.first(where: { $0.action == action }) { perform(control) }
        }
    }

    func perform(_ control: FirstPadFrame.Control, at point: CGPoint? = nil) {
        guard let frame, control.enabled, overlay == nil, !stopped else { return }
        let action = control.action
        if action == .auto || action == .skip || readingMode != .manual || revealingText {
            activate(action)
            return
        }
        guard (canTap && !progressing) || frame.page == .music else { return }
        guard !control.upper || upper else { return }
        upper = false
        send { [weak self] vm in
            guard let self else { return }
            if let cue = try? await vm.buttonCue(control) {
                do { try await self.mixer.play(cue) { _, _ in } }
                catch { PadDiagnostics.event("buttonSoundUnavailable") }
            }
            if action == .font || action == .info {
                let ios = UIDevice.current.systemVersion
                let text = frame.chinese ? "万華鏡 01   ·   iPadOS \(ios)   ·   1280 × 720" :
                    "美少女万華鏡   ·   iPadOS \(ios)   ·   1280 × 720"
                self.selectedFont = self.fonts.firstIndex(where: { $0.1 == frame.fontName }) ?? 0
                self.overlay = try await vm.hostDialog(action == .font ? .font : .info, text: text)
                return
            }
            try await vm.press(control, step: frame.step, point: point)
        }
    }

    func hostAnswer(_ yes: Bool) {
        guard let dialog = overlay else { return }
        overlay = nil
        if dialog.kind == .font && yes {
            let name = fonts[selectedFont].1
            send { try await $0.setFont(name) }
        }
    }

    func cycleFont(_ direction: Int) {
        selectedFont = (selectedFont + direction + fonts.count) % fonts.count
    }

    func emptyTap() {
        if upper { upper = false; return }
        if hidden { hidden = false; return }
        if frame?.page == .viewer { back(); return }
        activate(.next)
    }

    func toggleUpper() {
        guard frame?.page == .story, !hidden else { return }
        if readingMode != .manual { cancelModes() }
        upper.toggle()
    }

    func back() {
        if overlay != nil { hostAnswer(false); return }
        if upper { upper = false; return }
        guard let scene = frame else { return }
        if scene.page == .story && !scene.confirmation { activate(.hide) }
        else if scene.page == .title { activate(.exit) }
        else { activate(.back) }
    }

    func commitSlider(_ slider: FirstSlider, value: Int32) {
        guard !slider.locked, value != slider.value else { return }
        send { try await $0.changeBar(handle: slider.handle, value: value) }
    }

    func showLog() { activate(.log) }

    func scrollLog(older: Bool, count: Int = 1) {
        guard let frame, frame.page == .log, !frame.confirmation else { return }
        if !older, let bar = frame.logBar, bar.value >= bar.maximum {
            back()
            return
        }
        send { try await $0.scrollLog(older ? count : -count) }
    }

    func dragLog(_ y: Int32) { send { try await $0.scrollLog(to: y) } }

    func panViewer(_ point: CGPoint) -> Bool {
        guard let frame, frame.page == .viewer,
              frame.layers.contains(where: { $0.scaleXPercent > 100 && $0.image.width >= 640 }) else { return false }
        if canTap { send { try await $0.moveViewer(point) } }
        return true
    }

    private func armMusic() {
        musicTimer?.cancel()
        guard let frame, frame.page == .music, !frame.confirmation,
              frame.sliders.contains(where: { frame.sliderNames[$0.handle] == "seek" && !$0.locked }) else { return }
        musicTimer = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            guard let self, self.frame?.page == .music, !self.stopped else { return }
            if self.pressed != nil || self.sliderPreview != nil || self.isPaused || self.work != nil {
                self.armMusic()
            } else {
                self.send { try await $0.musicTick() }
            }
        }
    }

    private func capture(_ scene: FirstPadFrame) throws -> Data {
        let renderer = ImageRenderer(content: FirstPadCanvas(frame: scene, hidden: false, pressed: nil, auto: false)
            .frame(width: 1280, height: 720).background(.black))
        renderer.scale = 1
        renderer.isOpaque = true
        guard let data = renderer.uiImage?.pngData() else { throw ResourceError.rejected("ipad_capture") }
        return data
    }

    #if DEBUG
    /// Exercise the same session inputs as the two touch controls. Stop
    /// before any choice and never select a branch or write a player save.
    func testReading() async throws {
        func waitFor(_ seconds: Double, _ ready: () -> Bool) async throws {
            let expiry = ContinuousClock.now.advanced(by: .seconds(seconds))
            while !ready() {
                guard !stopped, error == nil, ContinuousClock.now < expiry else {
                    throw ResourceError.rejected("ipad_reading_probe_timeout")
                }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try await waitFor(3) { canTap && work == nil }
        let original = lineChanges
        activate(.auto)
        try await waitFor(25) { lineChanges >= original + 3 && frame?.mode == .automatic }
        activate(.next)
        try await waitFor(3) { work == nil && frame?.mode == .manual }
        let pause = frame?.step
        try await Task.sleep(for: .milliseconds(350))
        guard frame?.step == pause else { throw ResourceError.rejected("ipad_auto_advanced_after_stop") }
        PadDiagnostics.event("autoStopped", ["changes": lineChanges - original])
        let before = lineChanges
        let start = ProcessInfo.processInfo.systemUptime
        activate(.skip)
        try await waitFor(15) { lineChanges >= before + 60 && frame?.mode == .skip }
        let pressedAt = ProcessInfo.processInfo.systemUptime
        activate(.skip)
        try await waitFor(3) { work == nil && frame?.mode == .manual }
        let elapsed = ProcessInfo.processInfo.systemUptime - pressedAt
        let final = frame?.step
        try await Task.sleep(for: .milliseconds(400))
        guard frame?.step == final, frame?.marker != nil, frame?.failures.isEmpty == true else {
            throw ResourceError.rejected("ipad_skip_advanced_after_stop")
        }
        PadDiagnostics.event("readingCheckPassed", ["changes": lineChanges - before,
            "skipMS": Int(1000 * (pressedAt - start)), "stopMS": Int(1000 * elapsed)])
    }

    #endif

    private func send(_ action: @escaping @MainActor (FirstPadRuntime) async throws -> Void) {
        guard let runtime, work == nil, !isPaused else { return }
        idleFade?.cancel()
        idleFade = nil
        canTap = false
        work = Task {
            defer {
                work = nil
                if let queued = nextAction {
                    nextAction = nil
                    if !isPaused && !stopped && canTap { activate(queued) }
                }
            }
            do {
                try await action(runtime)
                try await loop(runtime)
            } catch is CancellationError {
            } catch { report(error) }
        }
    }

    private func apply(_ mode: PadReadingMode, to vm: FirstPadRuntime) async throws {
        lastPulse = ProcessInfo.processInfo.systemUptime
        if let channel = try await vm.setReadingMode(mode) { mixer.stop(channel) }
        PadDiagnostics.event("readingMode", ["auto": mode == .automatic ? 1 : 0, "skip": mode == .skip ? 1 : 0])
    }

    /// One driver owns a line from the button press to the next manual wait.
    /// Count work since the last pulse, so each frame does not incur another
    /// fixed delay. A cancellation is consumed before advancing the next line.
    private func tick(_ vm: FirstPadRuntime, active: PadReadingMode) async throws -> Bool {
        if active != .manual && pendingMode == nil {
            let interval = active == .automatic ? 0.05 : 1.0 / 60
            let now = ProcessInfo.processInfo.systemUptime
            let delay = interval - (now - (lastPulse ?? now))
            if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
            else { await Task.yield() }
        }
        try Task.checkCancellation()
        if let requested = pendingMode {
            pendingMode = nil
            try await apply(requested, to: vm)
            return true
        }
        guard active != .manual else { resetReading(); return false }
        let now = ProcessInfo.processInfo.systemUptime
        let ticks = min(250, max(1, ((now - (lastPulse ?? now)) * 1000).rounded()))
        lastPulse = now
        try await vm.advanceReadingClock(Int32(ticks))
        return true
    }

    private func resetReading() {
        if readingMode != .manual { readingMode = .manual }
        pendingMode = nil
        lastPulse = nil
    }

    func cancelModes() {
        if readingMode != .manual {
            pendingMode = .manual
            readingMode = .manual
        }
    }

    func suspendIfNeeded(background: Bool) {
        self.background = background
        if isPaused { cancelModes() }
        do { try mixer.suspend(isPaused) } catch { report(error) }
    }

    func close() {
        stopped = true
        idleFade?.cancel()
        idleFade = nil
        menuProbe?.cancel()
        musicTimer?.cancel()
        #if DEBUG
        modeCheck?.cancel()
        modeCheck = nil
        #endif
        resetReading()
        sceneWorker?.cancel()
        sceneWorker = nil
        nextAction = nil
        work?.cancel()
        work = nil
        mixer.stopAll()
        runtime = nil
        video = nil
        frame = nil
    }
}
