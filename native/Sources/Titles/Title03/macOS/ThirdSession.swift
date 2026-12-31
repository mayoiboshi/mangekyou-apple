import AVKit
import AVFoundation
import AppKit
import CoreText
import SwiftUI
import MangekyouCore
import MangekyouMedia

actor PlayerSession {
    nonisolated var unownedExecutor: UnownedSerialExecutor {
        FifthPlayerExecutor.shared.asUnownedSerialExecutor()
    }

    static func startupWaitCanBeSkipped(_ location: ScriptLocation?) -> Bool {
        guard let location else { return false }
        switch (location.sourceFile, location.lineNumber) {
        case ("data8.pack/script/caution/main.s", 29), ("data8.pack/script/title/main.s", 26):
            return true
        default:
            return false
        }
    }

    static let makerLogoMovieDigest =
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
    private let thirdComposites = ThirdComposites(trace: ThirdDesktop.check == "journey")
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
            machine.captureSourceVisits = ThirdDesktop.check == "journey" || ThirdDesktop.check == "skip"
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
            try machine.advancePlacementClock(ticks: try hostWaitTicks(now - elapsed))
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
                let elapsed = try hostWaitTicks(ticks)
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
                    thirdTransition = try ThirdTransition(image: image, priority: capture.priority, trace: ThirdDesktop.check != nil)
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
                // swapChannels commits the script pointers in run(). Do not
                // admit a completion between that commit and the matching
                // exchange of hostedAudioIDs on the next iteration.
                if !skipAudioForChoiceProbe && machine.soundSwapRequest == nil { await Task.yield() }
                continue
            }
            if machine.phase == .waiting, let remaining = machine.clickWaitRemaining, remaining >= 0 {
                let status = machine.playbackStatus
                if startupSkipSteps == status.steps, Self.startupWaitCanBeSkipped(status.currentLocation) {
                    let elapsed = thirdTitle ? try hostWaitTicks(remaining) : remaining
                    if elapsed >= remaining { startupSkipSteps = nil }
                    try machine.advanceClickWait(ticks: elapsed)
                    try machine.advancePlacementClock(ticks: elapsed)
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
                let wallTicks = try await waitTicks(remaining, sampleAccelerated: sample, frameStart: frameStart)
                let ticks = thirdTitle ? try hostWaitTicks(wallTicks) : wallTicks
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
                let ticks = try hostWaitTicks(wallTicks)
                try machine.advanceTimedStop(ticks: ticks)
                try machine.advancePlacementClock(ticks: ticks)
                continue
            }
            #if TITLE03_DESKTOP
            if thirdTitle, !accelerated || ThirdDesktop.check == "reveal" || ThirdDesktop.check == "controls",
               !machine.isWaitingForStoryChoice, let track = try machine.desktopDialogue() {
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
            // Neither a held key nor the script's latched Skip mode should
            // carry a selection into the next branch.
            if thirdTitle, machine.liveDialogueSkipIsActive,
               machine.isWaitingForStoryChoice || machine.canStartFromTitle {
                machine.cancelLiveDialogueSkip()
                if ThirdDesktop.check != nil {
                    let reason = machine.isWaitingForStoryChoice ? "choice" : "title"
                    FileHandle.standardError.write(Data("third_skip_stopped=\(reason)\n".utf8))
                }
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
                let wallTicks = try await waitTicks(endpoint, frameStart: frameStart)
                let ticks = thirdTitle ? try hostWaitTicks(wallTicks) : wallTicks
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
                           dialogueSkipReadOnly: thirdTitle && (try? machine.value(named: "#SkipMode").integer) == 1,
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
    static let centerTextDigest = "97bb05fa8aaaff094f9ef12978d6fca0c7af6bd3081a01bbedd7ae5c02902a68"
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

    private func hostWaitTicks(_ ticks: Int32) throws -> Int32 {
        guard thirdTitle else { return try machine.sampleLiveDialogueSkipClock(ticks: ticks) }
        let count = machine.researchWaitZeroClockFrames
        let elapsed = try machine.thirdWaitTicks(ticks, observedAudio: Set(hostedAudioIDs.keys))
        if ThirdDesktop.check != nil && count != machine.researchWaitZeroClockFrames {
            FileHandle.standardError.write(Data("third_wait_reset=\(count + 1) host=\(ticks) elapsed=\(elapsed)\n".utf8))
        }
        return elapsed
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
            try machine.advancePlacementClock(ticks: try hostWaitTicks(delta))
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
        guard ThirdDesktop.check == "journey" || ThirdDesktop.check == "skip", machine.canStartFromTitle,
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
        let frame = await playbackSnapshot()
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
