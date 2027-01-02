import CoreGraphics
import Foundation
import MangekyouCore
import MangekyouMedia

enum PadReadingMode: String, Sendable {
    case manual, automatic, skip
}

/// The script VM, original resources and render caches are owned by one
/// session. SwiftUI receives immutable frames and never opens the archives.
actor FirstPadRuntime {
    // The nested system-save serializer and Apple's JPEG encoder can exceed
    // the cooperative pool's thread stack. Share the dedicated VM executor.
    nonisolated var unownedExecutor: UnownedSerialExecutor {
        FifthPlayerExecutor.shared.asUnownedSerialExecutor()
    }
    enum Event: Sendable {
        case delay(FirstPadFrame, milliseconds: Int32, intro: Bool)
        case reveal(FirstPadFrame, milliseconds: Int32, canComplete: Bool)
        case display(FirstPadFrame)
        case clock(PadReadingMode)
        case stopVoice(UInt64)
        case resumeVoice(PadSound, step: Int)
        case movie(Data, ticks: Int32, gain: Float, intro: Bool)
        case sound(PadSound, duration: Int32?, step: Int)
        case swap(ScriptMachine.SoundSwapRequest)
        case finished
        case capture(FirstPadFrame)
        case restore
        case closeMenu
        case seek(ScriptMachine.SoundSeekRequest)
        case preview(PadSound, sourceChannel: UInt64, step: Int, session: UUID)
    }

    var vm: ScriptMachine
    var menu: PadMenuTask?
    let startup: ScriptMachine
    var titleCheckpoint: ScriptMachine?
    let configuration: SafeDirectory
    var configurationDigest: String?
    var lastQuality = false
    var lastWide: Bool?
    var pendingNotice: String?
    let assets: SafeDirectory
    let patch: FirstChinesePatch?
    let recipe: ScriptImageRecipe
    let renderer = FirstLayerRenderer()
    let transition = FirstSceneTransition()
    var textPresentation: (text: FifthTextPresentation, elapsed: Int32)?
    private let cache = NSCache<NSString, CGImage>()
    private let containers = NSCache<NSString, NSData>()
    var pendingMovie = false
    var atTitle = true
    let bank: SafeDirectory
    let white: CGImage?
    var streams: [String: ScriptMovieHeader.VorbisFrameExtent] = [:]
    var lastAutomaticLine: ScriptLocation?
    var sceneLoop: PadSceneLoop?
    var heldVoice: (sound: PadSound, step: Int)?
    var voiceChannel: UInt64?

    init(directory: SafeDirectory, chinese: Bool, bank: SafeDirectory) throws {
        guard let assets = try QliePackSet.open(gameRoot: directory) else {
            throw ResourceError.rejected("ipad_original_missing")
        }
        let runtime = try QlieRuntimeCatalog.build(game: directory, assets: assets)
        guard runtime.title == .title01 else { throw ResourceError.rejected("ipad_wrong_edition") }
        let settings = runtime.configurationData
        var catalog = runtime.catalog
        try FirstTitleProfile.validate(configuration: settings, modules: catalog.entries, externalProvider: nil)
        if chinese {
            catalog.firstChinese = try FirstChinesePatch(game: directory, assets: assets, runtime: runtime)
        }
        let provider = runtime.makeResourceSupplier(assets: assets)
        let repository = try ScriptRepository(directory: assets, catalog: catalog, supplyResource: provider)
        let recipe = ScriptImageRecipe(dynamicLoader: { try assets.read($0, limit: 32 * 1024 * 1024) })
        let path = "data0.pack/startup.s"
        let startup = try assets.read(path, limit: 16 * 1024 * 1024)
        guard startup.sha256Hex == catalog.reference(forPhysical: path)?.sourceSHA256 else {
            throw ResourceError.rejected("ipad_startup_changed")
        }
        let doc = try ScriptDocument(data: startup, relativePath: path)
        var machine = try ScriptMachine(
            program: ScriptProgram(doc), allowExperimental: true,
            maximumSteps: ScriptMachine.maximumSupportedSteps, repository: repository,
            configuration: ScriptTable(data: settings, relativePath: "GameData/System/config.txt"),
            imageLoader: recipe.dimensions, imageMemberLookup: recipe.member,
            imageExtendedValues: recipe.extendedValues, imageMotionNames: recipe.motionNames,
            imageMemoLines: recipe.memoLines, imageLayerFlags: recipe.motionLayerFlags,
            imageLayerClockAdvance: { ref, member, times, aux, delta in
                recipe.advanceSavedLayerClockCandidate(ref, selectedMember: member, layerTimes: times,
                                                       auxiliary: aux, delta: delta)
            }, saveTextureJPEGEncoder: ResourceImage.jpegRepresentation, retainFullTrace: false)
        let configFolder = try bank.ensureSubdirectory(FirstTitleProfile.settingsFolder)
        configuration = configFolder
        configurationDigest = try machine.restoreDesktopConfiguration(from: configFolder)
        try machine.configureHeadlessDirectSound(channelCount: 15, lockMilliseconds: 50)
        machine.savedMotionUpdateThreshold = recipe.motionUpdateThreshold
        machine.listNameLocale = Locale(identifier: "ja_JP")
        machine.allowTitleQuit = true
        machine.allowLiveSoundPositionQuery = true
        machine.allowLiveSoundSwapHandoff = true
        machine.inspectSaveRestoreBoundary = true
        machine.retainExperimentalSaveCandidate = true
        machine.allowLabelHistoryCandidate = true
        machine.allowLabelProgressCandidate = true
        machine.allowImageFileLogCandidate = true
        machine.allowAudioFileLogCandidate = true
        machine.initializeFreshFileLogLockIfUnset()
        machine.enableDeterministicSaveTextureCache()
        try machine.supplyInitialPointerSample((640, 360))
        try machine.configureFourthTitleSaveDirectory(bank, reference: directory,
                                                      executable: FirstTitleProfile.executable) {
            _ = try ResourceImage.decode($0)
        }
        self.bank = bank
        self.assets = assets
        self.patch = catalog.firstChinese
        self.recipe = recipe
        self.vm = machine
        self.startup = machine
        cache.totalCostLimit = 96 * 1024 * 1024
        cache.countLimit = 180
        containers.totalCostLimit = 32 * 1024 * 1024
        let pixel = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                              bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        pixel?.setFillColor(CGColor(gray: 1, alpha: 1))
        pixel?.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        white = pixel?.makeImage()
        PadDiagnostics.event("original", ["zh": chinese ? 1 : 0, "lazy": runtime.lazyResourceCount])
    }

    func next(positions: [UInt64: Double]) throws -> Event {
        do { return try processNext(positions: positions) }
        catch is CancellationError { throw CancellationError() }
        catch {
            guard recoverFileMenu() else { throw error }
            return .closeMenu
        }
    }

    private func processNext(positions: [UInt64: Double]) throws -> Event {
        for _ in 0..<2048 {
            try Task.checkCancellation()
            if menu == nil, !vm.liveDialogueSkipIsActive, let held = heldVoice {
                heldVoice = nil
                if vm.activeStreamPlaybackSnapshots[held.sound.channel]?.step == held.step {
                    return .resumeVoice(held.sound, step: held.step)
                }
            }
            switch vm.phase {
            case .ready:
                if menu != nil { try runMenu(positions: positions) }
                else { try transition.run(&vm) }
            case .waitingForSystemTask where menu == nil:
                try openRequestedMenu()
            case .waitingForScreenCapture where menu != nil:
                return .capture(try captureScene())
            case .finished where menu != nil:
                if let event = try finishMenu() { return event }
            case .stopped where menu != nil && vm.playbackStatus.stopReason == "save_restore_candidate_ready":
                return try restoreSlot()
            case .waitingForSoundPosition:
                guard let request = vm.soundPositionRequest else { throw ResourceError.rejected("ipad_missing_audio_clock") }
                let seconds = positions[request.channel] ?? 0
                let duration = streams[request.source.sourceSHA256]?.seconds
                let cursor = duration.map { seconds.truncatingRemainder(dividingBy: $0) } ?? seconds
                try vm.acknowledgeSoundPosition(Int32(clamping: Int((cursor * 1000).rounded())), for: request)
            case .waitingForSoundSeek:
                guard let request = vm.soundSeekRequest else { throw ResourceError.rejected("ipad_missing_seek") }
                return .seek(request)
            case .waitingForSoundSwap:
                guard let request = vm.soundSwapRequest else { throw ResourceError.rejected("ipad_swap_missing") }
                return .swap(request)
            case .waitingForFrame where vm.liveDialogueSkipIsActive:
                try vm.advanceLiveDialogueSkipDrawFrame(ticks: 16)
            case .waitingForMedia:
                if let source = vm.soundPlaybackRequest, let channel = vm.soundPlaybackChannel,
                   let step = vm.pendingSoundPlaybackStartStep {
                    let bytes = try payload(source, media: true)
                    let extent = try ScriptMovieHeader.vorbisFrameExtent(bytes)
                    if menu == nil, vm.soundPlaybackIsStream { streams[source.sourceSHA256] = extent }
                    guard extent.seconds.isFinite, extent.seconds > 0, extent.seconds <= 3600 else {
                        throw ResourceError.rejected("ipad_audio_length")
                    }
                    let volume = vm.soundPlaybackInitialVolume ?? vm.immediateSoundVolumes[channel] ?? 256
                    let category = try vm.soundCategoryGains(only: [channel])[channel] ?? 256
                    let sound = PadSound(data: bytes, channel: channel, repeats: Int(vm.soundPlaybackRepeatCount),
                                         seek: vm.takePendingPlaybackSeekSeconds() ?? 0,
                                         gain: Float(volume) * Float(category) / 65536,
                                         playback: .init(source: source, step: step),
                                         preserve: vm.soundPlaybackPreservesPosition, duration: extent.seconds)
                    let duration = Int32((extent.seconds * 1000).rounded())
                    if let task = menu {
                        let preview = PadSound(data: bytes, channel: PadMixer.previewChannel, repeats: 0,
                                               seek: sound.seek, gain: sound.gain)
                        menu?.previewChannel = channel
                        try vm.acknowledgeSoundPlayback(durationMilliseconds: vm.soundPlaybackIsStream ? duration : nil)
                        return .preview(preview, sourceChannel: channel, step: step, session: task.id)
                    }
                    if vm.soundPlaybackIsStream && source.sourceFile.hasPrefix("data1.pack/voice/") {
                        voiceChannel = channel
                        if vm.liveDialogueSkipIsActive {
                            // A fast-moving line rarely lasts a single audio buffer.
                            // Keep its original packet and start it only if the user
                            // stops on that line. BGM and effects still play normally.
                            retireVoice()
                            try vm.acknowledgeSoundPlayback(durationMilliseconds: duration)
                            heldVoice = (sound, step)
                            return .stopVoice(channel)
                        }
                    }
                    return .sound(sound, duration: vm.soundPlaybackIsStream ? duration : nil, step: step)
                }
                guard let request = vm.moviePlaybackRequest else { throw ResourceError.rejected("ipad_media_request") }
                let bytes = try payload(request.resource, media: true)
                let timing = try ScriptMovieHeader.theoraVideoTiming(bytes)
                if FirstSceneVideo.accepts(request.resource) {
                    // The interpreter owns the scene clock. Blocking here for
                    // the clip's full duration stalls auto and skip for 30 s.
                    var ready = vm
                    try ready.acknowledgeMoviePlayback(durationTicks: timing.durationTicks)
                    let owners = ready.theoraObjectSnapshots.filter {
                        $0.playing && $0.sourceFile == request.resource.sourceFile && $0.placement == request.placement
                    }
                    if owners.count == 1, owners[0].loop {
                        sceneLoop = try PadSceneLoop(handle: owners[0].id, source: request.resource, data: bytes)
                        vm = ready
                        PadDiagnostics.event("sceneLoop", ["duration": Int(timing.durationTicks)])
                        continue
                    }
                }
                return .movie(bytes, ticks: timing.durationTicks, gain: Float(request.volume ?? 256) / 256, intro: atTitle && menu == nil)
            case .waiting:
                guard let remaining = vm.clickWaitRemaining else { throw ResourceError.rejected("ipad_missing_wait") }
                if menu == nil && pendingMovie {
                    pendingMovie = false
                    if vm.isMakerLogoPlaybackWait {
                        try vm.advanceClickWait(ticks: remaining)
                        continue
                    }
                }
                if remaining < 0 {
                    if vm.liveDialogueSkipIsActive && vm.firstStoryClickWait {
                        try vm.completeIndefiniteClickWait()
                        continue
                    }
                    return try interactiveFrame()
                }
                if remaining == 0 {
                    try vm.advanceClickWait(ticks: 0)
                    continue
                }
                if vm.liveDialogueSkipIsActive, vm.ticksUntilTimer == nil,
                   vm.firstStoryClickWait || FirstTitleProfile.isDialogueFadeWait(vm.playbackStatus.currentLocation) {
                    let ticks = try vm.consumeResearchSkipTime(hostTicks: max(1, remaining - vm.pendingResearchSkipTime),
                        allowHeadlessStreams: true, allowObservedDirectSounds: true, allowHeadlessMovies: true)
                    try vm.advanceClickWait(ticks: ticks)
                    try vm.advancePlacementClock(ticks: ticks)
                    continue
                }
                return .delay(try frame(), milliseconds: remaining, intro: atTitle && menu == nil)
            case .waitingForEvent:
                if vm.pendingResearchSkipTime > 0 {
                    try vm.consumePendingEventWaitSkipTime(allowHeadlessMovies: true)
                }
                if let timed = vm.timedStopRequest, timed.duration >= 0 {
                    if timed.duration == 0 {
                        try vm.advanceTimedStop(ticks: 0)
                        continue
                    }
                    return .delay(try frame(), milliseconds: timed.duration, intro: atTitle && menu == nil)
                }
                if menu != nil {
                    if vm.isWaitingInDialogueLog, let ticks = vm.ticksUntilPlacementEndpoint, ticks > 0 {
                        try vm.advancePlacementClock(ticks: ticks)
                    }
                    if try sendLogStep() { continue }
                    return .display(try frame(interactive: true))
                }
                // The script switches title pages after 500 ms. Their own
                // hit keys appear at 750 ms. Finish only the pending motion,
                // without dispatching a click or advancing the script.
                if atTitle, !vm.titleButtons.isEmpty,
                   let duration = FirstTitleSurface.titleButton.sampleDuration,
                   let elapsed = vm.firstTitleDisplayLayers.compactMap({ layer -> Int32? in
                       guard layer.resource.sourceSHA256 == FirstTitleSurface.titleButton.rawValue,
                             (layer.selectedMember ?? 0) == 0 else { return nil }
                       return layer.motionElapsedTicks
                   }).min(), elapsed < duration {
                    return .delay(try frame(), milliseconds: duration - elapsed, intro: false)
                }
                if vm.isWaitingForStoryChoice {
                    vm.stopDialoguePlaybackMode()
                    retireVoice()
                    return try interactiveFrame()
                }
                if textPresentation == nil, !atTitle, let text = try FifthTextPresentation(machine: vm) {
                    textPresentation = (text, 0)
                }
                if let (text, elapsed) = textPresentation, elapsed < text.duration {
                    return .reveal(try frame(interactive: true), milliseconds: text.duration - elapsed,
                                   canComplete: text.canComplete)
                }
                textPresentation = nil
                if try vm.commitHeadlessMessageOutput() {
                    try vm.dispatchStopCallback()
                    continue
                }
                if vm.movieStopRemaining == 0 {
                    try vm.dispatchStopCallback()
                    continue
                }
                return try interactiveFrame()
            case .finished: return .finished
            default:
                throw ResourceError.rejected(vm.playbackStatus.stopReason ?? "ipad_phase_\(vm.phase)")
            }
        }
        throw ResourceError.rejected("ipad_event_budget")
    }

    private func interactiveFrame() throws -> Event {
        if menu == nil && vm.canStartFromTitle && titleCheckpoint == nil { titleCheckpoint = vm }
        let mode: PadReadingMode
        if vm.dialoguePlaybackClockActive && vm.isDialogueAutoActive {
            mode = .automatic
        } else if vm.dialoguePlaybackClockActive && vm.liveDialogueSkipIsActive {
            mode = .skip
        } else {
            mode = .manual
            if vm.isDialogueAutoActive || vm.liveDialogueSkipIsActive { vm.stopDialoguePlaybackMode() }
        }
        // A voice wait may tick hundreds of times on the same text object.
        // Do not reconstruct the entire scene just to advance its reader clock.
        let line = mode == .automatic ? vm.researchCurrentStoryDialoguePosition : nil
        if let line, line == lastAutomaticLine { return .clock(mode) }
        lastAutomaticLine = line
        var scene = try frame(interactive: true)
        scene.mode = mode
        return .display(scene)
    }

    private func retireVoice() {
        if let held = heldVoice {
            vm.acknowledgeSoundCompletion(channel: held.sound.channel, playbackStartStep: held.step)
            heldVoice = nil
        }
    }

    /// Resolve the live SysButton binding on the currently displayed line.
    /// Both the accessible menu and the original artwork use this path.
    func setReadingMode(_ mode: PadReadingMode) throws -> UInt64? {
        lastAutomaticLine = nil
        vm.stopDialoguePlaybackMode()
        guard mode != .manual, !vm.isWaitingForStoryChoice, !atTitle else { return nil }
        let handle = mode == .skip ? vm.researchWindowSkipButton : vm.researchWindowAutoButton
        guard let handle, let binding = vm.stopCallbackUserInputButtons[handle],
              binding.array.lowercased() == "sysbutton",
              let layer = vm.firstTitleDisplayLayers.first(where: { $0.id == handle }) else { return nil }
        try vm.dispatchStopCallback(pointer: (layer.x, layer.y), buttonIndex: binding.index,
                                    buttonArray: binding.array, click: false)
        if mode == .skip, let channel = voiceChannel, let voice = vm.activeStreamPlaybackSnapshots[channel],
           voice.source?.sourceFile.hasPrefix("data1.pack/voice/") == true, let step = voice.step {
            vm.acknowledgeSoundCompletion(channel: channel, playbackStartStep: step)
            return channel
        }
        return nil
    }

    func advanceReadingClock(_ ticks: Int32) throws {
        guard !vm.isWaitingForStoryChoice, vm.dialoguePlaybackClockActive else { return }
        if vm.liveDialogueSkipIsActive { retireVoice() }
        try vm.advanceDialoguePlaybackClock(ticks: ticks)
    }

    func advanceTime(_ ticks: Int32) throws {
        if vm.phase == .waiting { try vm.advanceClickWait(ticks: ticks) }
        else if vm.timedStopRequest != nil { try vm.advanceTimedStop(ticks: ticks) }
        else { vm.advanceVisualClock(ticks: ticks); return }
        try vm.advancePlacementClock(ticks: ticks)
    }

    func advanceText(ticks: Int32, complete: Bool) throws {
        guard let (text, elapsed) = textPresentation else { return }
        let spent = min(max(0, ticks), text.duration - elapsed)
        try vm.advancePlacementClock(ticks: spent)
        textPresentation?.elapsed = complete && text.canComplete ? text.duration : elapsed + spent
    }

    func idleTransition(step: Int, ticks: Int32) throws -> [PlayerLayer]? {
        guard menu == nil, transition.active, vm.playbackStatus.steps == step, vm.phase == .waitingForEvent,
              textPresentation == nil, !vm.liveDialogueSkipIsActive else { return nil }
        vm.advanceVisualClock(ticks: ticks)
        return try transition.sample(machine: vm, white: white)
    }

    func movieEnded(_ ticks: Int32) throws {
        try vm.acknowledgeMoviePlayback(durationTicks: ticks)
        pendingMovie = true
    }

    func soundStarted(duration: Int32?) throws { try vm.acknowledgeSoundPlayback(durationMilliseconds: duration) }
    func soundEnded(channel: UInt64, step: Int) {
        if menu != nil { menu?.primary.acknowledgeSoundCompletion(channel: channel, playbackStartStep: step) }
        else { vm.acknowledgeSoundCompletion(channel: channel, playbackStartStep: step) }
    }

    func swapped(_ request: ScriptMachine.SoundSwapRequest) throws {
        if voiceChannel == request.first { voiceChannel = request.second }
        else if voiceChannel == request.second { voiceChannel = request.first }
        if let held = heldVoice, let channel = voiceChannel, held.sound.channel != channel {
            let original = held.sound
            heldVoice = (PadSound(data: original.data, channel: channel, repeats: original.repeats,
                                  seek: original.seek, gain: original.gain), held.step)
        }
        try vm.acknowledgeSoundSwap(request)
    }

    func audioState() throws -> PadAudioState {
        if let menu {
            let gains = try menu.entry == "@@!config"
                ? menu.primary.soundCategoryGains(applying: vm) : menu.primary.soundCategoryGains()
            let preview = try menu.previewChannel.flatMap { channel in
                try vm.soundCategoryGains(only: [channel])[channel]
            }
            return PadAudioState(active: menu.primary.activeSoundChannels, categories: gains,
                                 levels: menu.primary.immediateSoundVolumes, volumes: [:], pans: [:],
                                 previewGain: preview)
        }
        var active = vm.activeSoundChannels
        if let heldVoice { active.remove(heldVoice.sound.channel) }
        return try PadAudioState(active: active, categories: vm.soundCategoryGains(),
                                 levels: vm.immediateSoundVolumes, volumes: vm.takeSoundVolumeChanges(only: active),
                                 pans: vm.takeSoundPanChanges(only: active), musicRoom: page == .music)
    }

    func controlEnded(_ change: ScriptMachine.SoundControlChange, channel: UInt64,
                      kind: ScriptMachine.SoundControlKind) {
        if menu != nil { menu?.primary.acknowledgeSoundControlChange(change, channel: channel, kind: kind) }
        else { vm.acknowledgeSoundControlChange(change, channel: channel, kind: kind) }
    }

    func start() throws {
        guard atTitle, let target = vm.titleStartButton, let index = vm.titleButtons[target],
              vm.titleButtonTarget(target) == "@@!start",
              let button = vm.firstTitleDisplayLayers.first(where: { $0.id == target }) else {
            throw ResourceError.rejected("ipad_start_not_ready")
        }
        try vm.dispatchStopCallback(pointer: (button.x, button.y), buttonIndex: index,
                                    buttonArray: vm.titleButtonArrayName, click: true)
        atTitle = false
    }

    func progress() throws {
        guard menu == nil, !atTitle, !vm.isWaitingForStoryChoice else { return }
        if vm.phase == .waiting { try vm.completeIndefiniteClickWait() }
        else { try vm.dispatchStopCallback(click: true) }
    }

    func select(_ index: Int32) throws {
        guard vm.isWaitingForStoryChoice, vm.availableStoryChoices.contains(index) else {
            throw ResourceError.rejected("ipad_invalid_choice")
        }
        try vm.dispatchStoryChoice(index)
    }

    func payload(_ ref: ScriptLocation, media: Bool = false) throws -> Data {
        let bytes: Data
        let key = ref.sourceSHA256 as NSString
        if !media, let cached = containers.object(forKey: key) {
            bytes = cached as Data
        } else {
            if !media, ref.sourceFile.hasPrefix("save-slot/") {
                let name = String(ref.sourceFile.dropFirst("save-slot/".count))
                guard try SafeDirectory.components(name).count == 1 else { throw ResourceError.rejected("ipad_slot_name") }
                bytes = try bank.read(name, limit: SaveEnvelope.maxFileBytes)
            } else if !media, let saved = vm.savedTextureBytes(ref) {
                bytes = saved
            } else if !media, let face = try vm.repositoryForPreparation?.firstFaceData(ref) {
                bytes = face
            } else {
                bytes = try assets.read(ref.sourceFile, limit: 64 * 1024 * 1024)
            }
            guard bytes.sha256Hex == ref.sourceSHA256 else { throw ResourceError.rejected("ipad_source_changed") }
            if !media, ref.byteLength != bytes.count { containers.setObject(bytes as NSData, forKey: key, cost: bytes.count) }
        }
        guard ref.byteOffset >= 0, ref.byteLength > 0, ref.byteLength <= bytes.count,
              ref.byteOffset <= bytes.count - ref.byteLength else { throw ResourceError.rejected("ipad_range") }
        let part = ref.byteLength == bytes.count ? bytes : bytes.subdata(in: ref.byteOffset..<(ref.byteOffset + ref.byteLength))
        if ref.byteLength == bytes.count {
            guard ref.rangeSHA256 == ref.sourceSHA256 else { throw ResourceError.rejected("ipad_payload_changed") }
        } else if part.sha256Hex != ref.rangeSHA256 { throw ResourceError.rejected("ipad_payload_changed") }
        return patch?.raster(ref) ?? part
    }

    func raster(_ source: ScriptLocation) throws -> CGImage {
        if let capture = menu?.captures[source] { return capture }
        let key = source.rangeSHA256 as NSString
        if let image = cache.object(forKey: key) { return image }
        let bytes = try payload(source)
        let image = try ResourceImage.decode(bytes).image
        cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
        return image
    }

    func render(_ layer: ScriptMachine.StaticImageLayer) throws -> PlayerLayer? {
        if layer.isTheoraResource {
            guard let loop = sceneLoop, layer.id == loop.handle, layer.resource == loop.source else { return nil }
            return PlayerLayer(id: layer.id, image: loop.poster, hoverImage: nil, x: layer.x, y: layer.y,
                priority: layer.priority, opacity: layer.opacity, scaleXPercent: layer.scaleXPercent,
                scaleYPercent: layer.scaleYPercent, alignmentXPercent: layer.alignmentXPercent,
                alignmentYPercent: layer.alignmentYPercent, usesVolumeButtonOffsets: false, isWindowControl: false)
        }
        if let special = try specialLayer(layer) { return special }
        if FirstTitleSurface.portraits.contains(layer.resource.sourceSHA256) {
            return try renderer.portrait(layer, recipe: recipe, raster: raster)
        }
        if let surface = FirstTitleSurface.surface(for: layer, in: vm) {
            return try renderer.render(layer, surface: surface, recipe: recipe, machine: vm, accelerated: false,
                raster: raster, payload: { try payload($0) }, labelSurface: padCaption, whitePixel: white)
        }
        if recipe.isNonDrawingMotion(layer.resource, selectedMember: layer.selectedMember) { return nil }
        let ref = layer.boundRasterPreview ?? layer.boundTextureLocations[0] ?? layer.resource
        return try PlayerLayer(id: layer.id, image: raster(ref), hoverImage: nil, x: layer.x, y: layer.y,
            priority: layer.priority, opacity: layer.opacity, scaleXPercent: layer.scaleXPercent,
            scaleYPercent: layer.scaleYPercent, sampledScale: layer.fractionalScalePercent,
            alignmentXPercent: layer.alignmentXPercent, alignmentYPercent: layer.alignmentYPercent,
            textureFilter: layer.textureFilter, usesVolumeButtonOffsets: false, isWindowControl: false)
    }

}
