import AVFoundation
import CoreText
import CryptoKit
import MangekyouCore
import MangekyouMedia
import SwiftUI
import UniformTypeIdentifiers

private let innSaveCheck = CommandLine.arguments.contains("--ipad-inn-save-check")

private struct ReplaySelection: Decodable {
    struct Source: Decodable { let source_file: String; let sha256: String }
    let corpus_report_sha256: String
    let configuration_source: Source
    let selected_sources: [Source]
    let image_resources: [ScriptModuleReference]
    let audio_resources: [ScriptModuleReference]
    let wave_resources: [ScriptModuleReference]
    let ipad_media_sha256: [String: String]?
}

private func sha256(_ bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}

private func exchange<Key: Hashable, Value>(_ first: Key, _ second: Key, in values: inout [Key: Value]) {
    guard first != second else { return }
    let old = values[first]
    values[first] = values[second]
    values[second] = old
}

private final class FourthSoundCompletion: NSObject, AVAudioPlayerDelegate {
    let playbackID: UUID
    let repeats = StreamRepeatCounter()
    let completed: @Sendable () -> Void

    init(playbackID: UUID, completed: @escaping @Sendable () -> Void) {
        self.playbackID = playbackID
        self.completed = completed
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard let result = repeats.finished(player, succeeded: flag) else { return }
        if result { completed() }
        else if innSaveCheck { print("ipad_inn_sound_completion unsuccessful=1") }
    }
}

private struct FourthInlineVideo: UIViewRepresentable {
    final class Surface: UIView {
        private var displayed: AVPlayerLayer?
        private var pending: AVPlayerLayer?
        private var readiness: NSKeyValueObservation?

        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            displayed?.frame = bounds
            pending?.frame = bounds
            CATransaction.commit()
        }

        func display(_ player: AVPlayer) {
            guard pending?.player !== player else { return }
            readiness?.invalidate()
            pending?.removeFromSuperlayer()
            pending = nil
            guard displayed?.player !== player else { return }
            let video = AVPlayerLayer(player: player)
            video.videoGravity = .resize
            video.frame = bounds
            layer.insertSublayer(video, at: 0)
            pending = video
            let identity = ObjectIdentifier(video)
            readiness = video.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                guard layer.isReadyForDisplay else { return }
                Task { @MainActor [weak self] in
                    self?.showReadyLayer(identity)
                }
            }
        }

        private func showReadyLayer(_ identity: ObjectIdentifier) {
            guard let video = pending, ObjectIdentifier(video) == identity, video.isReadyForDisplay else { return }
            displayed?.removeFromSuperlayer()
            displayed = video
            pending = nil
            readiness?.invalidate()
            readiness = nil
            if CommandLine.arguments.contains("--ipad-scene-video-check") {
                print("ipad_scene_video_first_frame_ready=1")
            }
        }
    }

    let player: AVPlayer

    func makeUIView(context: Context) -> Surface { Surface() }

    func updateUIView(_ view: Surface, context: Context) {
        view.display(player)
    }

}

private actor FourthRuntime {
    private static let choiceTransition = "fb5447fa373ecc9aef1718d2cb2ff5f4b44f77c5e302bf88ac526cadb38208bb"
    private static let textEffect = "cd20f60e0984abd828a5f8c8567335a385339372dd99c2731def35ac4b4e972b"
    private static let dialogueWindow = "4cc07581ee78126b0bbbafb7dfd9dbbcdb78d025ec687f0d910e22f79fea9b5b"
    private static let dialogueLogKey: Int32 = 0x10009
    private static let liveTextRasterPlaceholders: Set<String> = [
        "4b8c83118bbeee2e040b2c7ffab4d4704d134a373faa28e936b930207020a5c8",
        "6bc736bafc4cd9201c690042ce31aab147a59d052a920212d6f043a4c673efc9",
        "9ef439c55412a293de3c3651dec55077eafa6eebc6b268c6701d898aaa707800"
    ]
    private static let titleButton = "0f49b2d5f24def184da0c66b5facc9c4ee743e284fb4ef616d2fee6083ebdc77"
    private static let cautionImage = "21aecc464c87bd4fd1f4f8cfbe6d0efa3735e58ec447513ca22f5857192bf18e"
    private static let makerLogoMovie = "625776718ddb6f924876016ca263485f4681036df38703fc5e8120ec2dab17e7"
    private static let dialogueCursorDigest = "89f5846d3ab5b70e012456b625a27ddd9ae3146376651881b2d01082276e57e9"
    private static let openingWhite = "f367f2617668806504ae0ee370797a2adf39ba5afc72b78631bc249a09dcbbee"
    private static let openingBamboo = "e45b5d2102f9a311a035625a4b2448abbb86787e8e9b5835d3234c7295f27416"
    private static let whitePixel: CGImage? = {
        let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
            bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        context?.setFillColor(gray: 1, alpha: 1)
        context?.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return context?.makeImage()
    }()
    private static let cutinContainer = "06e44e46d8ba357eb49f61bfca45c320aa0f281f3ec3656e1717f648edc13050"
    private static let cutinMember = "73278542dd4389b874b3175ee2367f24d5c506f94adb4e219b7e716b68e3011c"
    private static let titleBackground = "e3ef4e84d81ebcb0b3d2c3e9773146d034111937c9f3a66d4a8fbe1533eaf4bc"
    private static let centeredInterfaceRasters: Set<String> = [
        "95d1f278b398031e26ae93d5a7c40774979a79ce2012010e9708b99bc455c60d",
        "7e647f05361c5f4d828dc1c094ceb5da792c3d0f165d52fd2721ae45d775f7e4",
        "223df70710c923c12451f1e4a17681dd285147eb2e07c40d95ec26499005e62d",
        "338cadc3ac13bb4910489793357c54a1c5ad49a49c3ebb70097984b33e89869c",
        "bf883fe2270eec13464517816f8c93b5606c457db1c08b97033a9ae5dc97e5d1",
        "b6d56d4bcac78361763b872a01d8b58fbc7b32e068545a6f7be03184ae918652",
        "63215beb5843f6cf52577c8202e350e80baaa8fc6b808255e093e125084383fa",
        "fbdc9326ec004de7c81fe0e38724ab16ec1564349a01543444d8773bddd35e7a"
    ]
    private static let centeredBoundButtons: Set<String> = [
        "400cb4180e929809d3597d64f3264e1b12cf3dfa234683634115e7d027b9152e",
        "02f7eb18b303fc76bf68c084933a8b8f18280965a91f899c16159ee704f1c7cd",
        "fb2b39825a60370717f447cba91a1c08289c94f2d395cdf04f76020d552e3352"
    ]
    private static let canvas = CGRect(x: 0, y: 0, width: 1280, height: 720)

    struct Layer: Sendable {
        let image: CGImage
        let bounds: CGRect
        let opacity: Double
        var dialogueCursor = false
    }

    struct SceneVideo: Sendable {
        let id: UInt64
        let source: ScriptLocation
        let bounds: CGRect
        let opacity: Double
        let fading: Bool
        var standaloneTicks: Int32?
        var advances = true
        var underlayCount = 0

        var key: Key { Key(id: id, source: source) }

        struct Key: Hashable {
            let id: UInt64
            let source: ScriptLocation
        }
    }

    struct Frame: Sendable {
        struct Choice: Sendable, Identifiable {
            let id: Int32
            let label: String
            let bounds: CGRect
            let image: CGImage?
            let textSize: CGSize
            let fontSize: CGFloat
            let colorARGB: UInt32
        }

        struct Message: Sendable {
            let text: String
            let bounds: CGRect
            let size: CGFloat
            let colorARGB: UInt32
            var fitsSingleLine = false
            var handle: UInt64?
            var positionsDialogueCursor = false
        }

        let layers: [Layer]
        let sceneVideo: SceneVideo?
        var blackout: Double = 0
        var captureIncomplete = false
        var messages: [Message]
        var pendingDialogueMessages: [Message] = []
        struct ButtonTarget: Sendable, Identifiable {
            enum Action: Sendable, Equatable {
                case script(array: String, index: Int32)
                case windowSave, windowLoad, windowView, confirm(Bool)
                case systemMenu(page: Int32?, cancel: Bool)
            }

            let id: UInt64
            let action: Action
            let label: String
            let bounds: CGRect
            var checked: Bool? = nil
        }

        let buttons: [ButtonTarget]
        struct ViewerImage: Sendable {
            let digest: String
            let bounds: CGRect
        }

        let viewerImage: ViewerImage?
        let galleryThumbnailDigest: String?
        let bars: [ScriptMachine.SoundmodeBarControl]
        let selectedSavePage: Int32?
        let blocksDialogueTap: Bool
        let dialogueHidden: Bool
        let dialogueAuto: Bool
        let dialogueSkip: Bool
        let dialogueClock: Bool
        let musicClock: Bool
        let memoryReplaying: Bool
        let canReturnToTitle: Bool
        let canOpenDialogueLog: Bool
        let isDialogueLog: Bool
        let logScrollbar: ScriptMachine.DialogueLogScrollbar?
        let openingOverlapAdvancing: Bool
        let controlBounds: [CGRect]
        let titleReady: Bool
        let titleAnimating: Bool
        let sceneLocation: ScriptLocation?
        let phase: String
        let steps: Int
        let choices: [Choice]
        let activeSoundChannels: Set<UInt64>
        let soundVolumes: [UInt64: Int32]
        let soundPans: [UInt64: Int32]
    }

    enum StartupStage: String, Sendable {
        case caution, makerLogo, titleLogo
    }

    enum OpeningWait: String, Sendable {
        case titleExit, dialogue
    }

    struct TextPresentation: Sendable {
        let frame: Frame
        let messages: [Frame.Message]
        let millisecondsPerStep: Int32
        let canCompleteWithTap: Bool
    }

    enum Event: Sendable {
        case frame(Frame)
        case opening(Frame, OpeningWait)
        case logScroll(Frame)
        case sceneVideoWait(Frame)
        case textPresentation(TextPresentation)
        case startup(Frame, StartupStage)
        case movie(URL, isMakerLogo: Bool, volume: Int32)
        case sound(URL, UInt64, Int, Double?, Int32?, UUID)
        case logVoice(URL, Float, UUID)
        case temporaryLogCheckpoint
        case primarySave(ScriptMachine.PrimarySaveRequest.Kind, snapshot: Frame?)
        case soundSwap(ScriptMachine.SoundSwapRequest)
        case soundPosition(ScriptMachine.SoundPositionRequest, UUID)
        case soundSeek(ScriptMachine.SoundSeekRequest, UUID)
        case restored(Int, inPlace: Bool)
        case returnedToTitle
        case capture(Frame)
    }

    private let assets: SafeDirectory
    private let root: SafeDirectory
    private let mediaSHA256: [String: String]?
    private var pendingMediaResourceIssue: ResourceError?
    private let recipe: ScriptImageRecipe
    private var primary: ScriptMachine
    private var systemTask: ScriptMachine?
    private var menuCheckpoint: ScriptMachine?
    private var captures: [ScriptLocation: CGImage] = [:]
    private let configurationDirectory: SafeDirectory
    private var configurationDigest: String?
    private var systemTaskEntry: String?
    private var saveDirectory: SafeDirectory?
    private var saveThumbnail: Data?
    private struct SoundStart {
        let id: UUID
        let step: Int
        let system: Bool
    }

    private var soundStarts: [UInt64: SoundStart] = [:]
    private var logVoiceStart: (channel: UInt64, playback: SoundStart)?
    struct StreamCheckpoint: Sendable {
        let id: UUID
        let positionMilliseconds: Int32
        var repeatState: (seconds: Double, requested: Int32, remaining: Int32)? = nil
        var pan: Control? = nil
        var volume: Control? = nil

        struct Control: Sendable {
            let change: ScriptMachine.SoundControlChange
            let value: Float
            let elapsedMilliseconds: Double
            let started: Bool
        }
    }

    private var saveStreamSamples: [UInt64: StreamCheckpoint] = [:]
    private var machine: ScriptMachine {
        _read {
            if systemTask != nil { yield systemTask! }
            else { yield primary }
        }
        _modify {
            if systemTask != nil { yield &systemTask! }
            else { yield &primary }
        }
    }
    private struct RasterKey: Hashable {
        let source: ScriptLocation
        let action: Int32?
    }
    private struct RasterEntry {
        let image: CGImage?
        let retryAfter: ContinuousClock.Instant?
    }

    private var images = PlaybackCache<RasterKey, RasterEntry>(byteLimit: 64 * 1024 * 1024, entryLimit: 96)
    private var choiceImages: [ScriptLocation: CGImage] = [:]
    private var revealedTitle = false
    private var pendingAlbumLayout = false
    private var memoryReplayActive = false
    private var memoryMenuCheckpoint: (script: ScriptMachine, sounds: [UInt64: SoundStart])?
    private var titleCheckpoint: (script: ScriptMachine, sounds: [UInt64: SoundStart])?
    private var completedMakerLogoDuration: Int32?
    private var startupBackupAccepted = false
    private var openingPending = false
    private var outgoingTitle: Frame?
    private let titleRenderer = ScriptImageRecipe.FourthTitleRenderer()
    private var titlePayload: Data?
    private var titleSample: (tick: Int32, image: CGImage)?
    private var reportedTitleError = false

    init(root: SafeDirectory) throws {
        let assets = try root.subdirectory("assets")
        let decoder = JSONDecoder()
        let selection = try decoder.decode(ReplaySelection.self, from: root.read("summary.json", limit: 32 * 1024 * 1024))
        let catalogData = try root.read("combined-catalog.json", limit: 32 * 1024 * 1024)
        guard sha256(catalogData) == selection.corpus_report_sha256 else {
            throw ResourceError.rejected("ipad_catalog_identity_mismatch")
        }
        let file = try decoder.decode(ScriptCatalogFile.self, from: catalogData)
        var catalog = try ScriptModuleCatalog(entries: file.items, indexedResourceNames: file.indexedResourceNames)
        for source in selection.selected_sources {
            guard catalog.reference(forPhysical: source.source_file)?.sourceSHA256 == source.sha256 else {
                throw ResourceError.rejected("ipad_module_selection_identity_mismatch")
            }
            try catalog.select(sourceFile: source.source_file)
        }
        let receipts = try (selection.image_resources + selection.audio_resources + selection.wave_resources)
            .reduce(into: [Data: ScriptModuleReference]()) { map, source in
                let key = try ScriptModuleCatalog.key(source.logicalPath)
                guard map[key] == nil || map[key] == source else {
                    throw ResourceError.rejected("ipad_resource_selection_conflict")
                }
                map[key] = source
            }
        var repository = try ScriptRepository(directory: assets, catalog: catalog) { logical in
            guard let source = receipts[try ScriptModuleCatalog.key(logical)] else {
                throw ResourceError.missingLocalResource(relativePath: logical, expectedSHA256: nil)
            }
            return source
        }
        repository.reportsMissingLocalResources = true
        let configurationBytes = try root.read("config.txt", limit: 1024 * 1024)
        guard sha256(configurationBytes) == selection.configuration_source.sha256 else {
            throw ResourceError.rejected("ipad_configuration_identity_mismatch")
        }
        let configuration = try ScriptTable(data: configurationBytes, relativePath: "config.txt")
        let recipe = try decoder.decode(ScriptImageRecipe.self,
            from: root.read("image-recipe.json", limit: 32 * 1024 * 1024))
        let startup = "data0.pack/startup.s"
        let startupDigest = catalog.reference(forPhysical: startup)?.sourceSHA256
        let bytes: Data
        do { bytes = try assets.read(startup) }
        catch ResourceError.system(_, ENOENT) {
            throw ResourceError.missingLocalResource(relativePath: "assets/" + startup, expectedSHA256: startupDigest)
        }
        guard sha256(bytes) == startupDigest else {
            throw ResourceError.rejected("ipad_startup_identity_mismatch")
        }
        let document = try ScriptDocument(data: bytes, relativePath: startup)
        self.root = root
        self.assets = assets
        self.mediaSHA256 = selection.ipad_media_sha256
        self.recipe = recipe
        primary = try ScriptMachine(program: ScriptProgram(document), allowExperimental: true,
            maximumSteps: ScriptMachine.maximumSupportedSteps, repository: repository,
            configuration: configuration, imageLoader: recipe.dimensions, imageMemberLookup: recipe.member,
            imageExtendedValues: recipe.extendedValues, imageMotionNames: recipe.motionNames,
            imageLayerFlags: recipe.motionLayerFlags,
            imageLayerClockAdvance: { resource, member, times, auxiliary, delta in
                recipe.advanceSavedLayerClockCandidate(resource, selectedMember: member,
                    layerTimes: times, auxiliary: auxiliary, delta: delta)
            },
            saveTextureJPEGEncoder: ResourceImage.jpegRepresentation,
            retainFullTrace: false)
        let gameSettings = try catalog.variants(for: "system/etc/game.txt")
        let directSoundSettings = gameSettings.count == 1 ? gameSettings.first :
            gameSettings.first { reference in
                selection.selected_sources.contains {
                    $0.source_file == reference.sourceFile && $0.sha256 == reference.sourceSHA256
                }
            }
        if let settings = directSoundSettings {
            let data = try assets.read(settings.sourceFile, limit: 1024 * 1024)
            guard sha256(data) == settings.sourceSHA256 else {
                throw ResourceError.rejected("ipad_game_settings_identity_mismatch")
            }
            let table = try ScriptTable(data: data, relativePath: settings.sourceFile)
            if let channels = try table.value(for: "DirectSoundChannel"),
               let delay = try table.value(for: "DirectSoundLockTime"),
               let count = Int32(channels.trimmingCharacters(in: .whitespacesAndNewlines)),
               let milliseconds = Int32(delay.trimmingCharacters(in: .whitespacesAndNewlines)) {
                try primary.configureHeadlessDirectSound(channelCount: count, lockMilliseconds: milliseconds)
            }
        }
        primary.allowLiveSoundSwapHandoff = true
        primary.allowLiveSoundPositionQuery = true
        let checks = ["--ipad-config-persist-check", "--ipad-config-reopen-check", "--ipad-text-reveal-check"]
        let configurationName: String
        if CommandLine.arguments.contains("--ipad-text-reveal-default-check") {
            configurationName = "FourthTitleTextDefaultCheck"
        } else if CommandLine.arguments.contains("--ipad-title-return-check") {
            configurationName = "FourthTitleResetConfigurationCheck"
        } else if CommandLine.arguments.contains("--ipad-gallery-check") {
            configurationName = "FourthTitleGalleryConfigurationCheck"
        } else if CommandLine.arguments.contains("--ipad-skip-all-check") {
            configurationName = "FourthTitleSkipAllCheck"
        } else if CommandLine.arguments.contains("--ipad-dialogue-controls-check") ||
            CommandLine.arguments.contains("--ipad-skip-read-check") {
            configurationName = "FourthTitleDialogueCheck"
        } else if innSaveCheck || CommandLine.arguments.contains("--ipad-dialogue-log-check") ||
                    CommandLine.arguments.contains(where: { $0.hasPrefix("--ipad-opening-lines=") }) ||
                    CommandLine.arguments.contains("--ipad-fourth-opening-check") {
            configurationName = "FourthTitleOpeningCheck"
        } else {
            configurationName = CommandLine.arguments.contains(where: checks.contains) ?
                "FourthTitleConfigurationCheck" : "FourthTitleConfiguration"
        }
        configurationDirectory = try SafeDirectory.appDocuments().ensureSubdirectory(configurationName)
        configurationDigest = try primary.restoreFourthTitleConfiguration(from: configurationDirectory)
        try primary.loadLocalDialogueHistory(from: configurationDirectory)
        let executable = "美少女万華鏡４.exe"
        if try root.entries().contains(where: { $0.name == executable }) {
            let checks = ["--ipad-save-write-check", "--ipad-save-resume-check"]
            let name: String
            if CommandLine.arguments.contains("--ipad-import-check") ||
                CommandLine.arguments.contains("--ipad-import-reopen-check") {
                name = "FourthTitleImportCheck"
            } else if CommandLine.arguments.contains("--ipad-title-return-check") {
                name = "FourthTitleResetCheck"
            } else if CommandLine.arguments.contains("--ipad-log-jump-check") {
                name = "FourthTitleLogJumpCheck"
            } else if CommandLine.arguments.contains("--ipad-save-delete-check") {
                name = "FourthTitleDeleteCheck"
            } else if CommandLine.arguments.contains("--ipad-gallery-check") {
                name = "FourthTitleGalleryCheck"
            } else if innSaveCheck {
                name = "FourthTitleInnSaveCheck"
            } else {
                name = CommandLine.arguments.contains(where: checks.contains) ? "FourthTitleSaveCheck" : "FourthTitleSaves"
            }
            let directory = try SafeDirectory.appDocuments().ensureSubdirectory(name)
            try primary.configureFourthTitleSaveDirectory(directory, reference: root, executable: executable) {
                _ = try ResourceImage.decode($0)
            }
            saveDirectory = directory
            primary.setFourthTitlePrimarySaveEnabled(true)
            primary.allowTemporaryLogCheckpoints = true
            print("ipad_save_directory_ready=1")
        }
    }

    func input(choice: Int32? = nil, button: Frame.ButtonTarget? = nil,
               streamSamples: [UInt64: StreamCheckpoint] = [:]) throws {
        if let choice {
            try machine.dispatchStoryChoice(choice)
        } else if let button {
            let confirmations = machine.loadConfirmationButtons
            if !confirmations.isEmpty {
                guard case .confirm(let accept) = button.action, confirmations[button.id] == accept else { return }
            }
            let x = Int32(button.bounds.midX), y = Int32(button.bounds.midY)
            switch button.action {
            case .windowView:
                guard machine.windowViewButton == button.id else { return }
                try machine.dispatchWindowViewButton(button.id)
            case .windowSave:
                guard machine.windowSaveButton == button.id else { return }
                menuCheckpoint = primary
                try machine.dispatchWindowSaveButton(button.id)
            case .windowLoad:
                guard machine.windowLoadButton == button.id else { return }
                menuCheckpoint = primary
                try machine.dispatchWindowLoadButton(button.id)
            case .systemMenu:
                guard machine.systemTaskMenuButtons.contains(button.id) else { return }
                if systemTaskEntry == "@@!save" { saveStreamSamples = streamSamples }
                try machine.dispatchSystemTaskMenuButton(button.id, x: x, y: y)
            case .confirm(let accept):
                if machine.loadConfirmationButtons[button.id] == accept {
                    let startupBackup = machine.isWaitingForStartupBackupConfirmation
                    if systemTaskEntry == "@@!save" || systemTaskEntry == "@@!reset" { saveStreamSamples = streamSamples }
                    if try machine.dispatchLoadConfirmation(accept: accept), startupBackup {
                        startupBackupAccepted = accept
                    }
                }
            case .script(let array, let index):
                let titleIndex = machine.titleButtons[button.id]
                let callback = machine.stopCallbackButtons[button.id]
                guard (array == "Button" && titleIndex == index) ||
                        (callback?.array == array && callback?.index == index) else { return }
                if array == "thumbutton", atMemoryList {
                    memoryMenuCheckpoint = (primary, soundStarts)
                    memoryReplayActive = true
                    machine.allowLabelHistoryCandidate = true
                    machine.setFourthTitlePrimarySaveEnabled(false)
                    machine.allowTemporaryLogCheckpoints = false
                }
                if albumViewerActive && machine.titleButtonTarget(button.id) == "@@!view_zoom" {
                    pendingAlbumLayout = true
                }
                if machine.titleButtonTarget(button.id) == "@@!cancel",
                   let location = machine.playbackStatus.currentLocation,
                   ["/script/albummode/", "/script/memorymode/", "/script/soundmode/"].contains(where: location.sourceFile.contains) {
                    revealedTitle = false
                }
                if titleIndex != nil {
                    if machine.titleButtonTarget(button.id) == "@@!start" {
                        prepareTitleExit()
                    } else {
                        menuCheckpoint = primary
                    }
                }
                try machine.dispatchStopCallback(pointer: (x, y), buttonIndex: index,
                                                 buttonArray: array, click: titleIndex != nil)
            }
        } else if machine.isDialogueWindowHidden || machine.liveDialogueSkipIsActive {
            machine.stopDialoguePlaybackMode()
        } else if machine.canStartFromTitle {
            prepareTitleExit()
            try machine.dispatchStopCallback(pointer: (1100, 360), buttonIndex: 0)
        } else if machine.phase == .waiting, machine.clickWaitRemaining == -1 {
            try machine.completeIndefiniteClickWait()
        } else if machine.phase == .waitingForEvent, !machine.isWaitingForStoryChoice {
            if !memoryReplayActive { try primary.recordLocalDialogueRead(in: configurationDirectory) }
            try machine.dispatchStopCallback(click: true)
        }
    }

    @inline(never)
    private func prepareTitleExit() {
        outgoingTitle = frame()
        openingPending = true
    }

    private var openingWait: OpeningWait? {
        guard openingPending, let location = machine.playbackStatus.currentLocation else { return nil }
        if machine.phase == .waiting, location.sourceFile == "data8.pack/script/title/main.s",
           location.sourceSHA256 == "affc85eb52bd090afa48af71c74910eb4bf11f13ac8123de3957a5dc2c3e141c",
           location.lineNumber == 76 {
            return .titleExit
        }
        if machine.phase == .waitingForEvent, machine.timedStopRequest != nil,
           location.sourceFile == "data8.pack/avg/imoscripter_custom.s",
           location.sourceSHA256 == "39791f66bf8989dce3216271a249a588fb2037215d6d1df626625097353c985a",
           location.lineNumber == 375 {
            return .dialogue
        }
        return nil
    }

    private func openingFrame(_ wait: OpeningWait) -> Frame {
        guard wait == .titleExit, var outgoingTitle, let remaining = machine.clickWaitRemaining else {
            return frame()
        }
        outgoingTitle.blackout = min(1, max(0, Double(1100 - remaining) / 1000))
        return outgoingTitle
    }

    func advanceOpening(_ wait: OpeningWait, ticks: Int32) throws -> Frame? {
        guard openingWait == wait else { return nil }
        let remaining = wait == .titleExit ? machine.clickWaitRemaining : machine.timedStopRequest?.duration
        guard let remaining, remaining >= 0 else { return nil }
        let elapsed = min(remaining, ticks)
        if wait == .titleExit {
            try machine.advanceClickWait(ticks: elapsed)
        } else {
            try machine.advanceTimedStop(ticks: elapsed)
        }
        try machine.advancePlacementClock(ticks: elapsed)
        if openingWait == wait { return openingFrame(wait) }
        if wait == .titleExit { outgoingTitle = nil }
        return nil
    }

    func advanceOpeningOverlapIdle(ticks: Int32) -> Frame? {
        guard systemTask == nil, openingPending, primary.phase == .waitingForEvent,
              primary.timedStopRequest == nil, primary.linearSceneOverlap != nil else { return nil }
        primary.advanceVisualClock(ticks: ticks)
        let result = frame()
        if primary.linearSceneOverlap == nil, !result.messages.isEmpty { openingPending = false }
        return result
    }

    func needsSaveStreamSamples(for button: Frame.ButtonTarget?) -> Bool {
        guard let button else { return false }
        if systemTaskEntry == "@@!reset" { return button.action == .confirm(true) }
        guard systemTaskEntry == "@@!save" else { return false }
        if button.action == .confirm(true) { return true }
        if case .systemMenu = button.action {
            return button.label.hasPrefix("保存存档槽")
        }
        return false
    }

    func activeSaveStreams() -> [UInt64: UUID?] {
        primary.activeSoundChannels.reduce(into: [:]) { result, channel in
            guard ScriptMachine.streamSaveChannelIndex(channel) != nil else { return }
            let start = soundStarts[channel]
            result.updateValue(start?.system == false ? start?.id : nil, forKey: channel)
        }
    }

    func dialogueTick(_ ticks: Int32) throws {
        guard systemTask == nil, primary.dialoguePlaybackClockActive else { return }
        if !memoryReplayActive { try primary.recordLocalDialogueRead(in: configurationDirectory) }
        primary.advanceVisualClock(ticks: ticks)
        try primary.advanceDialoguePlaybackClock(ticks: ticks)
    }

    func stopDialogueMode() {
        guard systemTask == nil else { return }
        primary.stopDialoguePlaybackMode()
    }

    func finishedMovie(_ duration: Int32, isMakerLogo: Bool) throws {
        try machine.acknowledgeMoviePlayback(durationTicks: duration)
        try machine.advancePlacementClock(ticks: duration)
        if isMakerLogo { completedMakerLogoDuration = duration }
    }

    private var startupStage: StartupStage? {
        guard machine.phase == .waiting, let location = machine.playbackStatus.currentLocation else { return nil }
        switch (location.sourceFile, location.lineNumber) {
        case ("data8.pack/script/caution/main.s", 29): return .caution
        case ("data8.pack/script/title/main.s", 26)
            where location.sourceSHA256 == "affc85eb52bd090afa48af71c74910eb4bf11f13ac8123de3957a5dc2c3e141c":
            return .titleLogo
        default: return nil
        }
    }

    func advanceStartupStage(_ stage: StartupStage, ticks: Int32, skip: Bool) throws -> Frame? {
        guard startupStage == stage, let remaining = machine.clickWaitRemaining, remaining >= 0 else { return nil }
        let elapsed = skip ? remaining : min(ticks, remaining)
        try machine.advanceClickWait(ticks: elapsed)
        try machine.advancePlacementClock(ticks: elapsed)
        if skip { print("ipad_startup_skip_stage=\(stage.rawValue)") }
        return machine.phase == .waiting ? frame() : nil
    }

    func startedSound(_ duration: Int32) throws {
        try machine.acknowledgeSoundPlayback(durationMilliseconds: duration)
    }

    func endedSound(id: UUID) {
        guard let (channel, start) = soundStarts.first(where: { $0.value.id == id }) else { return }
        soundStarts[channel] = nil
        if innSaveCheck, let index = ScriptMachine.streamSaveChannelIndex(channel) {
            print("ipad_inn_sound_ended_channel=\(index)")
        }
        if start.system {
            systemTask?.acknowledgeSoundCompletion(channel: channel, playbackStartStep: start.step)
        } else {
            primary.acknowledgeSoundCompletion(channel: channel, playbackStartStep: start.step)
        }
    }

    func endedLogVoice(id: UUID) {
        guard let start = logVoiceStart, start.playback.id == id else { return }
        systemTask?.acknowledgeSoundCompletion(channel: start.channel, playbackStartStep: start.playback.step)
        logVoiceStart = nil
    }

    func observeSoundPosition(_ position: Int32, request: ScriptMachine.SoundPositionRequest) throws {
        try machine.acknowledgeSoundPosition(position, for: request)
    }

    func completeSoundSeek(_ request: ScriptMachine.SoundSeekRequest) throws {
        try machine.acknowledgeSoundSeek(request)
    }

    private var musicClockActive: Bool {
        guard systemTask == nil, machine.phase == .waitingForEvent,
              let location = machine.playbackStatus.currentLocation,
              location.sourceFile == "data8.pack/script/soundmode/main.s", location.lineNumber == 15,
              let music = machine.soundmodeBarControls.first(where: { $0.callbackName == "@@!seek" }) else { return false }
        return !music.locked
    }

    private var atMemoryList: Bool {
        guard systemTask == nil, machine.phase == .waitingForEvent,
              let location = machine.playbackStatus.currentLocation else { return false }
        return location.sourceFile == "data8.pack/script/memorymode/main.s" && location.lineNumber == 16
    }

    private var albumViewerActive: Bool {
        guard systemTask == nil, machine.phase == .waitingForEvent,
              let location = machine.playbackStatus.currentLocation else { return false }
        return location.sourceFile == "data8.pack/script/albummode/viewfunction.s" &&
            location.sourceSHA256 == "bd2f6bd7af440ce72de0a34f11f1b6495279ca138dd1a246aa58f52e2bb84ad8" &&
            location.lineNumber == 199
    }

    func albumPointer(_ point: CGPoint, click: Bool) throws {
        guard albumViewerActive, point.x.isFinite, point.y.isFinite else { return }
        let x = Int32(min(Self.canvas.width, max(0, point.x)))
        let y = Int32(min(Self.canvas.height, max(0, point.y)))
        try machine.dispatchStopCallback(pointer: (x, y), click: click)
    }

    private var titleReturnTarget: ScriptMachine.StopCallbackButton? {
        guard systemTask == nil, !memoryReplayActive, titleCheckpoint != nil else { return nil }
        return primary.stopCallbackButtons.values.first { $0.array == "uppermenu_button" && $0.index == 1 }
    }

    private var canOpenDialogueLog: Bool {
        systemTask == nil && !memoryReplayActive && primary.canDispatchDialogueLogShortcut(keyCode: Self.dialogueLogKey)
    }

    func captureLogCheckpoint(_ samples: [UInt64: StreamCheckpoint]) throws {
        try primary.capturePendingLogCheckpoint(streamPositions: savePositions(samples))
    }

    func rejectLogCheckpoint(_ error: Error) throws {
        try primary.declinePendingLogCheckpoint(error)
    }

    func completePrimarySave(_ samples: [UInt64: StreamCheckpoint], thumbnail: Data) throws -> String? {
        try Task.checkCancellation()
        let expected = activeSaveStreams()
        guard expected.allSatisfy({ handle, identity in
            guard let identity else { return false }
            return samples[handle]?.id == identity
        }) else {
            let error = ResourceError.rejected("ipad_save_stream_sample_changed")
            try primary.declineFourthTitlePrimarySave(error)
            return String(describing: error)
        }
        var pans: [Int32: ScriptMachine.SavedStreamPanSample] = [:]
        var volumes: [Int32: ScriptMachine.SavedDelayedVolumeSample] = [:]
        var repeats: [Int32: ScriptMachine.SavedFiniteRepeatSample] = [:]
        for (channel, sample) in samples {
            guard let start = soundStarts[channel], start.id == sample.id, !start.system,
                  expected.keys.contains(channel), let index = ScriptMachine.streamSaveChannelIndex(channel) else { continue }
            if let pan = sample.pan {
                pans[index] = .init(playbackStep: start.step, controlToken: pan.change.token, normalizedPan: pan.value,
                    delay: pan.change.delay, elapsedMilliseconds: pan.elapsedMilliseconds, started: pan.started)
            }
            if let volume = sample.volume {
                volumes[index] = .init(playbackStep: start.step, change: volume.change,
                    elapsedMilliseconds: volume.elapsedMilliseconds, baselineGain: volume.value, started: volume.started)
            }
            if let repeatState = sample.repeatState {
                repeats[index] = .init(playbackStep: start.step, requested: repeatState.requested,
                    remaining: repeatState.remaining, positionSeconds: repeatState.seconds)
            }
        }
        return try primary.finishFourthTitlePrimarySave(streamPositions: savePositions(samples),
            streamPans: pans, streamVolumes: volumes, streamRepeats: repeats, thumbnail: thumbnail)
    }

    func rejectPrimarySave(_ error: Error) throws {
        try Task.checkCancellation()
        try primary.declineFourthTitlePrimarySave(error)
    }

    private func savePositions(_ samples: [UInt64: StreamCheckpoint]) -> [Int32: Int32] {
        let active = primary.activeSoundChannels
        return samples.reduce(into: [:]) { result, entry in
            guard active.contains(entry.key), soundStarts[entry.key]?.id == entry.value.id,
                  let index = ScriptMachine.streamSaveChannelIndex(entry.key) else { return }
            result[index] = entry.value.positionMilliseconds
        }
    }

    func openDialogueLog() throws {
        guard canOpenDialogueLog else { return }
        menuCheckpoint = primary
        try primary.dispatchDialogueLogShortcut(keyCode: Self.dialogueLogKey)
    }

    func advanceDialogueLogScroll(ticks: Int32) throws -> Frame? {
        guard machine.isWaitingInDialogueLog, let remaining = machine.ticksUntilPlacementEndpoint,
              remaining > 0 else { return nil }
        try machine.advancePlacementClock(ticks: min(ticks, remaining))
        return frame()
    }

    func scrollDialogueLog(to y: CGFloat) throws {
        guard y.isFinite, let task = systemTask, let bar = task.dialogueLogScrollbar else { return }
        let position = Int32(min(CGFloat(bar.y + ScriptMachine.DialogueLogScrollbar.trackHeight),
                                 max(CGFloat(bar.y), y)))
        _ = try machine.dispatchDialogueLogScrollbar(y: position)
    }

    func requestTitleReturn() throws {
        guard let target = titleReturnTarget else { return }
        menuCheckpoint = primary
        try primary.dispatchStopCallback(buttonIndex: target.index, buttonArray: target.array)
    }

    func cancelMemoryReplay() -> Bool {
        guard systemTask == nil, memoryReplayActive, let checkpoint = memoryMenuCheckpoint else { return false }
        primary = checkpoint.script
        soundStarts = checkpoint.sounds
        memoryReplayActive = false
        memoryMenuCheckpoint = nil
        return true
    }

    func musicTick() throws {
        guard musicClockActive else { return }
        // An idle sample has no hit target but still supplies the script's pointer context.
        try machine.dispatchStopCallback(pointer: (-1, -1))
    }

    func completedSoundSwap(_ request: ScriptMachine.SoundSwapRequest) throws {
        try machine.acknowledgeSoundSwap(request)
    }

    func currentSoundCategoryGains() throws -> [UInt64: Int32] {
        var gains = try primary.soundCategoryGains()
        if let systemTask, systemTaskEntry != "@@!log" {
            gains.merge(try systemTask.soundCategoryGains()) { _, task in task }
        }
        return gains
    }

    func takeAudioChanges() -> (volume: [UInt64: ScriptMachine.SoundControlChange],
                                pan: [UInt64: ScriptMachine.SoundControlChange]) {
        if systemTaskEntry == "@@!log" {
            return (primary.takeSoundVolumeChanges(), primary.takeSoundPanChanges())
        }
        return (machine.takeSoundVolumeChanges(), machine.takeSoundPanChanges())
    }

    func finishAudioChange(_ change: ScriptMachine.SoundControlChange, channel: UInt64,
                           kind: ScriptMachine.SoundControlKind) {
        if !primary.acknowledgeSoundControlChange(change, channel: channel, kind: kind) {
            _ = systemTask?.acknowledgeSoundControlChange(change, channel: channel, kind: kind)
        }
    }

    func advanceTitleFrame(ticks: Int32) -> Frame? {
        guard !machine.titleButtons.isEmpty else { return nil }
        machine.advanceVisualClock(ticks: ticks)
        return frame()
    }

    func changeBar(_ handle: UInt64, fraction: Double) throws {
        guard let bar = machine.soundmodeBarControls.first(where: { $0.handle == handle }),
              !bar.locked, fraction.isFinite,
              let geometry = BarPointerGeometry(knobLength: bar.knob == nil ? 0 : 32,
                                                trackLength: bar.trackSize.x, maximum: bar.maximum),
              let value = geometry.value(pointer: Int32((min(max(fraction, 0), 1) * Double(bar.trackSize.x)).rounded()),
                                         origin: 0, rounding: .nearestEven),
              value != bar.value else { return }
        try machine.dispatchSoundmodeBarValueChange(handle: handle, value: value)
    }

    func supplyCapture(_ data: Data) throws {
        guard var task = systemTask, captures.count < 8,
              (1...8 * 1024 * 1024).contains(data.count) else {
            throw ResourceError.rejected("invalid_game_thread_image_capture")
        }
        let image = try ResourceImage.decode(data).image
        let path = "system-capture.png"
        let source = ScriptModuleReference(logicalPath: path, sourceFile: path,
                                           sourceSHA256: sha256(data)).wholeFileLocation(byteLength: data.count)
        try task.supplyScreenCapture(source, width: image.width, height: image.height)
        captures[source] = image
        saveThumbnail = try ResourceImage.encodeSaveThumbnailJPEG(image)
        systemTask = task
    }

    var canRetryLocalResources: Bool {
        machine.retryableResourceIssue != nil || (machine.phase == .waitingForMedia && pendingMediaResourceIssue != nil)
    }

    func retryLocalResources() throws {
        guard canRetryLocalResources else { throw ResourceError.rejected("ipad_resource_retry_unavailable") }
        if machine.retryableResourceIssue != nil { try machine.retryLocalResourceLoad() }
    }

    func pendingLocalResourceIsReady() -> Bool {
        guard let resource = (machine.retryableResourceIssue ?? pendingMediaResourceIssue)?.localResourceRecovery else {
            return false
        }
        return (try? root.withFile(resource.relativePath) { fd, size in
            guard size > 0 else { return false }
            guard let expected = resource.expectedSHA256 else { return true }
            return try SafeDirectory.movieSHA256(fd: fd, size: size) == expected
        }) == true
    }

    func recoverMenu() -> Frame? {
        guard let menuCheckpoint else { return nil }
        primary = menuCheckpoint
        self.menuCheckpoint = nil
        systemTask = nil
        systemTaskEntry = nil
        logVoiceStart = nil
        pendingAlbumLayout = false
        memoryReplayActive = false
        memoryMenuCheckpoint = nil
        captures.removeAll()
        saveThumbnail = nil
        saveStreamSamples.removeAll()
        return frame()
    }

    @inline(never)
    private func finishRestoring(_ restored: ScriptMachine, soundCount: Int, inPlace: Bool = false) throws -> Event {
        var preflight = restored
        while let source = preflight.soundPlaybackRequest {
            try Task.checkCancellation()
            let player = try AVAudioPlayer(contentsOf: media(source, extension: "m4a"))
            guard player.duration.isFinite, player.duration > 0 else {
                throw ResourceError.rejected("ipad_saved_sound_duration")
            }
            if let seek = preflight.takePendingPlaybackSeekSeconds(),
               !seek.isFinite || seek < 0 || seek >= player.duration {
                throw ResourceError.rejected("ipad_saved_sound_seek_outside_clip")
            }
            try preflight.acknowledgeSoundPlayback()
        }
        primary = restored
        soundStarts.removeAll()
        systemTask = nil
        systemTaskEntry = nil
        logVoiceStart = nil
        menuCheckpoint = nil
        captures.removeAll()
        saveThumbnail = nil
        saveStreamSamples.removeAll()
        return .restored(soundCount, inPlace: inPlace)
    }

    func next() async throws -> Event {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(120))
        while clock.now < deadline {
            try Task.checkCancellation()
            switch machine.phase {
            case .waitingForPrimarySave:
                guard systemTask == nil, let request = primary.primarySaveRequest else {
                    throw ResourceError.rejected("ipad_primary_save_request_unavailable")
                }
                if request.kind == .temporaryLogCheckpoint { return .temporaryLogCheckpoint }
                let snapshot = request.needsThumbnail
                    ? renderFrame(primary, isSnapshot: false, pendingDialogue: [], capturePriority: request.priority)
                    : nil
                return .primarySave(request.kind, snapshot: snapshot)
            case .waitingForSoundPosition:
                guard let request = machine.soundPositionRequest,
                      let start = soundStarts[request.channel], start.step == request.playbackStep else {
                    throw ResourceError.rejected("ipad_sound_position_identity_unavailable")
                }
                return .soundPosition(request, start.id)
            case .waitingForSoundSeek:
                guard let request = machine.soundSeekRequest,
                      let start = soundStarts[request.channel], start.step == request.playbackStep else {
                    throw ResourceError.rejected("ipad_sound_seek_identity_unavailable")
                }
                return .soundSeek(request, start.id)
            case .waitingForSoundSwap:
                guard let request = machine.soundSwapRequest else {
                    throw ResourceError.rejected("ipad_sound_swap_request_missing")
                }
                exchange(request.first, request.second, in: &soundStarts)
                return .soundSwap(request)
            case .waitingForFrame:
                try await Task.sleep(for: .milliseconds(16))
                try machine.advanceLiveDialogueSkipDrawFrame(ticks: 16)
            case .ready:
                if var task = systemTask {
                    try primary.runSystemLoadTask(&task, streamPositions: savePositions(saveStreamSamples), thumbnail: saveThumbnail)
                    systemTask = task
                    if let issue = task.summary.saveWriteIssue {
                        throw ResourceError.rejected(issue)
                    }
                } else {
                    try primary.run()
                }
                await Task.yield()
            case .waitingForScreenCapture:
                guard let task = systemTask else {
                    throw ResourceError.rejected("game_thread_capture_scene_unavailable")
                }
                return .capture(frame(snapshot: try primary.systemTaskCaptureScene(for: task)))
            case .waitingForSystemTask where systemTask == nil:
                systemTaskEntry = primary.systemTaskRequest?.entryLabel.lowercased()
                systemTask = try primary.startSystemLoadTask()
            case .finished where systemTask?.systemTaskExitRequested == true:
                if let task = systemTask {
                    if task.completedLinkedLogJump {
                        var restored = primary
                        let count = try restored.resumeFourthTitleLogCheckpoint(from: task)
                        return try finishRestoring(restored, soundCount: count)
                    }
                    let reset = task.linkedTitleResetRequested
                    if reset {
                        guard let titleCheckpoint else { throw ResourceError.rejected("ipad_title_checkpoint_unavailable") }
                        try primary.restartAfterLinkedTitleReset(task, titleCheckpoint: titleCheckpoint.script)
                        soundStarts = titleCheckpoint.sounds
                        outgoingTitle = nil
                        openingPending = false
                    } else if systemTaskEntry == "@@!config" {
                        configurationDigest = try primary.finishFourthTitleConfiguration(
                            task, in: configurationDirectory, expectedSHA256: configurationDigest)
                        print("ipad_configuration_saved=1")
                    } else {
                        try primary.finishSystemLoadTask(task)
                    }
                    systemTask = nil
                    systemTaskEntry = nil
                    logVoiceStart = nil
                    menuCheckpoint = nil
                    captures.removeAll()
                    saveThumbnail = nil
                    saveStreamSamples.removeAll()
                    if reset { return .returnedToTitle }
                }
            case .stopped where machine.retryableResourceIssue != nil:
                if let issue = machine.retryableResourceIssue { throw issue }
            case .stopped where systemTask == nil && primary.pendingFourthTitleInPlaceRestore != nil:
                do {
                    if primary.pendingFourthTitleInPlaceRestore == .startupBackup {
                        guard startupBackupAccepted else {
                            throw ResourceError.rejected("ipad_startup_backup_confirmation_required")
                        }
                    }
                    var restored = primary
                    let count = try restored.resumeFourthTitleInPlaceSave()
                    let event = try finishRestoring(restored, soundCount: count, inPlace: true)
                    startupBackupAccepted = false
                    return event
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    let reason = primary.stopReason.flatMap { $0 == "save_restore_candidate_ready" ? nil : $0 }
                        ?? String(describing: error)
                    try primary.declineFourthTitleInPlaceSave()
                    startupBackupAccepted = false
                    print("ipad_primary_restore_issue=\(reason)")
                }
            case .stopped where systemTask?.stopReason == "save_restore_candidate_ready":
                guard let task = systemTask else {
                    throw ResourceError.rejected("system_load_task_required")
                }
                var restored = primary
                let count = try restored.resumeFourthTitleSlot(from: task)
                return try finishRestoring(restored, soundCount: count)
            case .waitingForMedia:
                if let sound = machine.soundPlaybackRequest, let channel = machine.soundPlaybackChannel {
                    let url = try media(sound, extension: "m4a")
                    guard let step = machine.pendingSoundPlaybackStartStep else {
                        throw ResourceError.rejected("ipad_sound_playback_identity_unavailable")
                    }
                    let id = UUID()
                    if systemTaskEntry == "@@!log", let task = systemTask {
                        logVoiceStart = (channel, .init(id: id, step: step, system: true))
                        let level = task.immediateSoundVolumes[channel] ?? 256
                        let gain = try task.soundCategoryGains(only: [channel])[channel] ?? 256
                        return .logVoice(url, Float(level) * Float(gain) / (256 * 256), id)
                    }
                    soundStarts[channel] = .init(id: id, step: step, system: systemTask != nil)
                    if innSaveCheck, let index = ScriptMachine.streamSaveChannelIndex(channel) {
                        print("ipad_inn_sound_started_channel=\(index)")
                    }
                    return .sound(url, channel, Int(machine.soundPlaybackRepeatCount),
                                  machine.takePendingPlaybackSeekSeconds(), machine.soundPlaybackInitialVolume, id)
                }
                guard let movie = machine.moviePlaybackRequest else {
                    throw ResourceError.rejected("ipad_movie_request_missing")
                }
                return .movie(try media(movie.resource, extension: "mp4"),
                              isMakerLogo: movie.resource.sourceSHA256 == Self.makerLogoMovie, volume: movie.volume ?? 256)
            case .waiting where (machine.clickWaitRemaining ?? -1) >= 0:
                let ticks = machine.clickWaitRemaining ?? 0
                if let duration = completedMakerLogoDuration {
                    completedMakerLogoDuration = nil
                    if ticks == duration,
                       machine.playbackStatus.currentLocation?.sourceFile == "data8.pack/script/makerlogo/main.s" {
                        try machine.advanceClickWait(ticks: ticks)
                        continue
                    }
                }
                if let stage = startupStage {
                    return .startup(frame(), stage)
                }
                if let videoFrame = currentSceneVideoWaitFrame() { return .sceneVideoWait(videoFrame) }
                if let wait = openingWait {
                    return .opening(openingFrame(wait), wait)
                }
                try await Task.sleep(for: .milliseconds(Int64(ticks)))
                try machine.advanceClickWait(ticks: ticks)
                try machine.advancePlacementClock(ticks: ticks)
            case .waitingForEvent where machine.timedStopRequest != nil:
                let ticks = machine.timedStopRequest?.duration ?? 0
                guard ticks >= 0 else { return .frame(frame()) }
                if let videoFrame = currentSceneVideoWaitFrame() { return .sceneVideoWait(videoFrame) }
                if let wait = openingWait {
                    return .opening(openingFrame(wait), wait)
                }
                try await Task.sleep(for: .milliseconds(Int64(ticks)))
                try machine.advanceTimedStop(ticks: ticks)
                try machine.advancePlacementClock(ticks: ticks)
            case .waitingForEvent where machine.isWaitingInDialogueLog &&
                (machine.ticksUntilPlacementEndpoint ?? 0) > 0:
                return .logScroll(frame())
            case .waitingForEvent where !revealedTitle &&
                machine.playbackStatus.currentLocation?.sourceFile == "data8.pack/script/title/main.s" &&
                machine.playbackStatus.currentLocation?.lineNumber == 32:
                revealedTitle = true
                try machine.dispatchStopCallback(pointer: (1100, 360))
            case .waitingForEvent where !machine.titleButtons.isEmpty:
                if let ticks = machine.ticksUntilPlacementEndpoint {
                    try machine.advancePlacementClock(ticks: ticks)
                }
                if titleCheckpoint == nil, machine.canStartFromTitle {
                    titleCheckpoint = (primary, soundStarts)
                }
                return .frame(frame())
            case .waitingForEvent where memoryReplayActive && atMemoryList:
                memoryReplayActive = false
                memoryMenuCheckpoint = nil
                primary.allowLabelHistoryCandidate = false
                primary.setFourthTitlePrimarySaveEnabled(saveDirectory != nil)
                primary.allowTemporaryLogCheckpoints = saveDirectory != nil
                return .frame(frame())
            case .waitingForEvent where albumViewerActive:
                if pendingAlbumLayout {
                    pendingAlbumLayout = false
                    try machine.dispatchStopCallback(pointer: (640, 360))
                    continue
                }
                if let ticks = machine.ticksUntilPlacementEndpoint {
                    try machine.advancePlacementClock(ticks: ticks)
                }
                return .frame(frame())
            case .waitingForEvent where !machine.canStartFromTitle && !machine.isWaitingForStoryChoice:
                if systemTask == nil, let presentation = try machine.pendingDialoguePresentation() {
                    var base = frame(pendingDialogue: presentation.messages)
                    if !base.pendingDialogueMessages.isEmpty {
                        let messages = base.pendingDialogueMessages
                        base.pendingDialogueMessages.removeAll()
                        return .textPresentation(.init(frame: base, messages: messages,
                            millisecondsPerStep: presentation.millisecondsPerStep,
                            canCompleteWithTap: presentation.canCompleteWithTap))
                    }
                }
                if try machine.commitHeadlessMessageOutput() {
                    try machine.dispatchStopCallback()
                } else {
                    if machine.liveDialogueSkipIsActive && machine.hidesUnreadDialogueSkipButton {
                        machine.stopDialoguePlaybackMode()
                    }
                    let result = frame()
                    if !result.messages.isEmpty && machine.linearSceneOverlap == nil { openingPending = false }
                    return .frame(result)
                }
            case .waiting, .waitingForEvent, .finished:
                return .frame(frame())
            default:
                let status = machine.playbackStatus
                let location = status.currentLocation.map { " · \($0.sourceFile):\($0.lineNumber)" } ?? ""
                throw ResourceError.rejected((status.stopReason ?? "ipad_host_unsupported_\(status.phase.rawValue)") + location)
            }
        }
        throw ResourceError.rejected("ipad_runtime_frame_timeout")
    }

    func completeTextPresentation() throws {
        if try machine.commitHeadlessMessageOutput() {
            try machine.dispatchStopCallback()
        }
    }

    private func currentSceneVideoWaitFrame() -> Frame? {
        guard systemTask == nil, primary.staticImageLayers.contains(where: { $0.isTheoraResource || $0.resource.sourceSHA256 == Self.cutinContainer })
        else { return nil }
        let current = frame()
        return current.sceneVideo == nil ? nil : current
    }

    func advanceSceneVideoWait(ticks: Int32) throws -> Frame? {
        if primary.phase == .waiting, let remaining = primary.clickWaitRemaining, remaining >= 0 {
            let elapsed = min(ticks, remaining)
            try primary.advanceClickWait(ticks: elapsed)
            try primary.advancePlacementClock(ticks: elapsed)
            return primary.phase == .waiting ? currentSceneVideoWaitFrame() : nil
        }
        if primary.phase == .waitingForEvent, let wait = primary.timedStopRequest, wait.duration >= 0 {
            let elapsed = min(ticks, wait.duration)
            try primary.advanceTimedStop(ticks: elapsed)
            try primary.advancePlacementClock(ticks: elapsed)
            return primary.timedStopRequest != nil ? currentSceneVideoWaitFrame() : nil
        }
        return nil
    }

    func preparedSceneVideo(_ video: SceneVideo) throws -> (url: URL, duration: Double) {
        let url = try media(video.source, extension: "mp4")
        guard video.standaloneTicks != nil else { return (url, 30) }
        let source = video.source
        let bytes = try assets.read(source.sourceFile, limit: 16 * 1024 * 1024)
        guard source.byteOffset == 0, source.byteLength == bytes.count,
              source.sourceSHA256 == source.rangeSHA256, sha256(bytes) == source.sourceSHA256,
              try ScriptMovieHeader.theoraDimensions(bytes) == (1280, 720) else {
            throw ResourceError.rejected("ipad_scene_video_source_identity")
        }
        let ticks = try ScriptMovieHeader.standaloneTheoraDuration(bytes)
        return (url, Double(ticks) / 1000)
    }

    func advanceSceneVideoFade(ticks: Int32) -> Frame? {
        guard systemTask == nil, primary.phase == .waitingForEvent,
              !primary.pendingOpacityImages.isEmpty else { return nil }
        primary.advanceVisualClock(ticks: ticks)
        return frame()
    }

    private func media(_ source: ScriptLocation, extension ext: String) throws -> URL {
        let name = "\(source.rangeSHA256).\(ext)"
        let path = "media/\(name)"
        let expected = mediaSHA256?[name]
        do {
            if mediaSHA256 != nil {
                guard let expected else {
                    throw ResourceError.missingLocalResource(relativePath: path, expectedSHA256: nil)
                }
                let data = try root.read(path, limit: 64 * 1024 * 1024)
                guard !data.isEmpty, sha256(data) == expected else {
                    let issue = ResourceError.localResourceDigestMismatch(relativePath: path, expectedSHA256: expected)
                    pendingMediaResourceIssue = issue
                    throw issue
                }
            } else {
                _ = try root.withFile(path) { _, size in
                    guard size > 0 && size <= 100 * 1024 * 1024 else {
                        throw ResourceError.rejected("ipad_prepared_media_size")
                    }
                }
            }
        } catch ResourceError.system(_, ENOENT) {
            let issue = ResourceError.missingLocalResource(relativePath: path, expectedSHA256: expected)
            pendingMediaResourceIssue = issue
            throw issue
        }
        pendingMediaResourceIssue = nil
        return root.root.appending(path: path)
    }

    private func frame(pendingDialogue: [ScriptMachine.MessageTextLayer] = []) -> Frame {
        renderFrame(machine, isSnapshot: false, pendingDialogue: pendingDialogue)
    }

    private func frame(snapshot: ScriptMachine) -> Frame {
        renderFrame(snapshot, isSnapshot: true, pendingDialogue: [])
    }

    private func renderFrame(_ machine: ScriptMachine, isSnapshot: Bool,
                             pendingDialogue: [ScriptMachine.MessageTextLayer], capturePriority: Int32? = nil) -> Frame {
        var scriptLayers = machine.staticImageLayers.sorted { ($0.priority, $0.id) < ($1.priority, $1.id) }
        var messageLayers = machine.messageTextLayers
        if let capturePriority {
            scriptLayers.removeAll { $0.priority > capturePriority }
            messageLayers.removeAll { ($0.priority ?? 0) > capturePriority }
        }
        let titleButtons = machine.titleButtons
        let storyChoiceButtons = machine.storyChoiceButtons
        let callbackButtons = machine.stopCallbackButtons
        let saveSlotLabels = machine.systemTaskSlotAccessibilityLabels
        let confirmationButtons = machine.loadConfirmationButtons
        var controls: [CGRect] = []
        var buttons: [Frame.ButtonTarget] = []
        var musicLabels: [Frame.Message] = []
        var viewerImage: Frame.ViewerImage?
        var sceneVideo: SceneVideo?
        var galleryThumbnailDigests: [String] = []
        var textOrigins: [UInt64: CGPoint] = [:]
        let liveTextHandles = Set(messageLayers.filter { $0.isVisible && $0.canvasBounds != nil }.map(\.id))
        let hasDialogue = !pendingDialogue.isEmpty ||
            messageLayers.contains { liveTextHandles.contains($0.id) && !$0.text.isEmpty }
        let showsDialogueControls = systemTask == nil && confirmationButtons.isEmpty && titleButtons.isEmpty &&
            !machine.isDialogueWindowHidden && (hasDialogue || machine.isWaitingForStoryChoice)
        let overlap = openingPending ? machine.linearSceneOverlap : nil
        let openingDialogue = openingPending && !isSnapshot && openingWait == .dialogue
        let isAlbumViewer = albumViewerActive
        let visibleLayers = scriptLayers.prefix(64)
        let standaloneVideoCount = visibleLayers.filter { $0.isTheoraResource && $0.opacity > 0 }.count
        var captureIncomplete = capturePriority != nil && scriptLayers.dropFirst(64).contains { $0.opacity > 0 }
        func rasterForFrame(_ source: ScriptLocation, action: Int32?) -> CGImage? {
            let image = raster(source, action: action)
            if image == nil && capturePriority != nil { captureIncomplete = true }
            return image
        }
        func renderLayer(_ layer: ScriptMachine.StaticImageLayer) -> [Layer] {
                if isAlbumViewer, machine.researchSceneOutputVisibility(layer.id) != true { return [] }
                let digest = layer.resource.sourceSHA256
                let path = layer.resource.sourceFile.lowercased()
                if storyChoiceButtons[layer.id] != nil && path.hasSuffix("/select/selectbutton.b") { return [] }
                // These effects share an embedded striped sample. The choice
                // transition must not present that sample as a static frame.
                if digest == Self.textEffect || digest == Self.choiceTransition,
                   layer.boundTexture(at: 0) == nil { return [] }
                if Self.liveTextRasterPlaceholders.contains(digest), liveTextHandles.contains(layer.id) { return [] }
                // The desktop rollover bar has no pointer on iPad.
                if path.contains("/avg/uppermenu/") { return [] }
                let isCursor = digest == Self.dialogueCursorDigest
                if isCursor && (layer.selectedMember == 0 || layer.selectedMember == 3) { return [] }
                if machine.isDialogueWindowHidden && (isCursor || path.contains("/avg/window/")) { return [] }
                if !showsDialogueControls && path.contains("/avg/window/") && digest != Self.dialogueWindow { return [] }
                if machine.hidesUnreadDialogueSkipButton,
                   layer.boundTexture(at: 0)?.sourceFile.hasSuffix("/スキップ_off.png") == true { return [] }
                if layer.isTheoraResource, standaloneVideoCount == 1, layer.opacity > 0,
                   layer.selectedMember == 0, layer.boundRasterPreview == nil, !layer.unappliedTransform,
                   layer.scaleXPercent == 100, layer.scaleYPercent == 100, layer.fractionalScalePercent == nil,
                   let ticks = layer.standaloneVideoLayerTicks ?? layer.motionElapsedTicks, ticks >= 0 {
                    let x = CGFloat(layer.x) - (1280 * CGFloat(layer.alignmentXPercent) / 100).rounded()
                    let y = CGFloat(layer.y) - (720 * CGFloat(layer.alignmentYPercent) / 100).rounded()
                    let bounds = CGRect(x: x, y: y, width: 1280, height: 720)
                    if capturePriority != nil {
                        guard bounds.intersects(Self.canvas) else { return [] }
                        if sceneVideo != nil { captureIncomplete = true }
                    }
                    sceneVideo = .init(id: layer.id, source: layer.resource, bounds: bounds,
                                       opacity: Double(layer.opacity) / 255,
                                       fading: machine.pendingOpacityImages.contains(layer.id),
                                       standaloneTicks: ticks, advances: layer.motionIsAdvancing)
                    return []
                }
                if digest == Self.cutinContainer, layer.selectedMember == 0, !layer.unappliedTransform,
                   layer.scaleXPercent == 100, layer.scaleYPercent == 100,
                   let source = try? recipe.memberLocation(layer.resource, named: "万華鏡.ogv"),
                   source.byteOffset == 385, source.byteLength == 22_228_003, source.rangeSHA256 == Self.cutinMember {
                    let bounds = CGRect(x: Double(layer.x) - (1280 * Double(layer.alignmentXPercent) / 100).rounded(),
                                        y: Double(layer.y) - (720 * Double(layer.alignmentYPercent) / 100).rounded(),
                                        width: 1280, height: 720)
                    if capturePriority != nil {
                        guard layer.opacity > 0, bounds.intersects(Self.canvas) else { return [] }
                        if sceneVideo != nil { captureIncomplete = true }
                    }
                    sceneVideo = .init(id: layer.id, source: source, bounds: bounds,
                                       opacity: Double(layer.opacity) / 255,
                                       fading: machine.pendingOpacityImages.contains(layer.id))
                    return []
                }
                if digest == Self.titleBackground, !titleButtons.isEmpty || startupStage == .titleLogo {
                    if let image = titleImage(layer) {
                        return [Layer(image: image, bounds: Self.canvas, opacity: 1)]
                    }
                }
                if path.hasSuffix("/script/soundmode/controlbutton_loop.b"),
                   let checked = layer.researchButtonChecked,
                   let texture = recipe.embeddedTexture(layer.resource, slot: checked ? 0 : 1),
                   let image = raster(texture.location, action: nil) {
                    let bounds = CGRect(x: CGFloat(layer.x) - CGFloat(image.width) / 2,
                                        y: CGFloat(layer.y) - CGFloat(image.height) / 2,
                                        width: CGFloat(image.width), height: CGFloat(image.height))
                    if let callback = callbackButtons[layer.id] {
                        buttons.append(.init(id: layer.id, action: .script(array: callback.array, index: callback.index),
                                             label: "循环", bounds: bounds, checked: checked))
                    }
                    return [Layer(image: image, bounds: bounds, opacity: Double(layer.opacity) / 255)]
                }
                if path.contains("/script/soundmode/"),
                   path.hasSuffix("/soundbutton.b") || path.contains("/controlbutton_"),
                   let composed = musicButtonLayers(layer, script: machine) {
                    let bounds = composed.layers.reduce(CGRect.null) { $0.union($1.bounds) }
                    if let label = composed.label { musicLabels.append(label) }
                    if let callback = callbackButtons[layer.id], !bounds.isEmpty, !bounds.isNull {
                        let label = composed.label?.text ?? dialogueButtonLabel(
                            array: callback.array, index: callback.index, target: machine.titleButtonTarget(layer.id))
                        buttons.append(.init(id: layer.id, action: .script(array: callback.array, index: callback.index),
                                             label: label, bounds: bounds))
                    }
                    return composed.layers
                }
                if digest == Self.dialogueWindow {
                    let rasterize = layer.opacity == 0 ? raster : rasterForFrame
                    guard let action = layer.selectedMember, let time = layer.motionElapsedTicks,
                          let keys = recipe.motionKeys(layer.resource, selectedMember: action, time: time),
                          let entries = recipe.scopedTextureKeys(keys) else { return [] }
                    let host = CGAffineTransform(translationX: CGFloat(layer.x), y: CGFloat(layer.y))
                    return entries.compactMap { entry in
                        guard entry.states.isEmpty, let slot = entry.texture.texture_numbers?.first,
                              let texture = recipe.embeddedTexture(layer.resource, slot: slot) else { return nil }
                        if texture.name.hasPrefix("*MesSurface") {
                            if let bounds = recipe.fullTextureRectangle(entry.texture, size: texture.size ?? CGSize(width: 300, height: 50), host: host) {
                                textOrigins[layer.id] = bounds.origin
                            }
                            return nil
                        }
                        guard let image = rasterize(layer.boundTexture(at: slot) ?? texture.location, nil),
                              let bounds = recipe.fullTextureRectangle(entry.texture,
                                  size: CGSize(width: image.width, height: image.height), host: host) else { return nil }
                        return Layer(image: image, bounds: bounds, opacity: Double(layer.opacity) / 255)
                    }
                }
                if let action = layer.selectedMember, let time = layer.motionElapsedTicks,
                   recipe.hasNoActiveDrawKey(layer.resource, selectedMember: action, time: time) { return [] }
                // Shared title button containers have sample labels. Use
                // only the label bound by the active title script.
                if digest == Self.titleButton, layer.boundTexture(at: 0) == nil { return [] }
                if path.hasSuffix("/script/saveload/thumimage.b"),
                   let thumbnail = layer.boundRasterPreview ?? layer.boundTexture(at: 0),
                   thumbnail.sourceFile.hasPrefix("save-slot/"),
                   let image = raster(thumbnail, action: nil) {
                    return [Layer(image: image, bounds: CGRect(x: Int(layer.x), y: Int(layer.y),
                                                            width: image.width, height: image.height),
                                  opacity: Double(layer.opacity) / 255)]
                }
                let cautionTexture = digest == Self.cautionImage ?
                    (try? recipe.memberLocation(layer.resource, named: "警告文.png")) : nil
                // The core exposes the checked page's bound texture as its resource.
                // Both states keep the centered anchor from Button_Page's draw key.
                let isSavePage = machine.loadPageIndex(layer.id) != nil
                let boundTexture = machine.isLoadPageChecked(layer.id) ? nil : layer.boundTexture(at: 0)
                let source = boundTexture ?? cautionTexture ?? layer.resource
                let rasterAction: Int32?
                if source != layer.resource {
                    rasterAction = nil
                } else {
                    rasterAction = isCursor && layer.selectedMember == 2 ? 1 : layer.selectedMember
                }
                guard layer.opacity > 0, let image = rasterForFrame(source, action: rasterAction) else { return [] }
                let width = CGFloat(image.width) * abs(CGFloat(layer.scaleXPercent)) / 100
                let height = CGFloat(image.height) * abs(CGFloat(layer.scaleYPercent)) / 100
                let windowButton = path.hasSuffix("/avg/window/button_i.b")
                let galleryFooter = path.hasSuffix("/button_l.b") &&
                    ["/script/albummode/", "/script/memorymode/", "/script/soundmode/"].contains(where: path.contains)
                let centerBound = layer.selectedMember == 0 && source != layer.resource &&
                    (Self.centeredBoundButtons.contains(digest) || galleryFooter ||
                     path.hasSuffix("/script/albummode/button_view.b"))
                let center = windowButton || centerBound || isSavePage || (systemTask != nil && !isSnapshot &&
                    (Self.centeredInterfaceRasters.contains(digest) ||
                     (!layer.hasExplicitAlignment && path.hasSuffix("/script/dialog/message.b"))))
                let anchorX = center ? 50 : layer.alignmentXPercent
                let anchorY = center ? 50 : layer.alignmentYPercent
                let bounds = CGRect(x: CGFloat(layer.x) - width * CGFloat(anchorX) / 100,
                                    y: CGFloat(layer.y) - height * CGFloat(anchorY) / 100,
                                    width: width, height: height)
                guard bounds.intersects(Self.canvas) else { return [] }
                if isAlbumViewer, path.contains("/画像/ev/") {
                    viewerImage = .init(digest: digest, bounds: bounds)
                }
                if source.sourceFile.lowercased().contains("/thumbnail/album/") ||
                    source.sourceFile.lowercased().contains("/thumbnail/memory/") {
                    galleryThumbnailDigests.append(source.rangeSHA256)
                }
                if windowButton { controls.append(bounds) }
                let target = machine.titleButtonTarget(layer.id)
                if !confirmationButtons.isEmpty {
                    if let confirm = confirmationButtons[layer.id] {
                        buttons.append(.init(id: layer.id, action: .confirm(confirm),
                                             label: confirm ? "确认" : "取消", bounds: bounds))
                    }
                } else if machine.windowViewButton == layer.id {
                    buttons.append(.init(id: layer.id, action: .windowView, label: "隐藏对白框", bounds: bounds))
                } else if machine.windowSaveButton == layer.id {
                    buttons.append(.init(id: layer.id, action: .windowSave, label: "保存存档", bounds: bounds))
                } else if machine.windowLoadButton == layer.id {
                    buttons.append(.init(id: layer.id, action: .windowLoad, label: "读取存档", bounds: bounds))
                } else if machine.systemTaskMenuButtons.contains(layer.id) {
                    let page = machine.loadPageIndex(layer.id)
                    let cancel = machine.isLoadMenuCancelButton(layer.id)
                    let label = page.map { "存档页 \($0 + 1)" } ?? (cancel ? "返回" : saveSlotLabels[layer.id] ?? "存档菜单按钮")
                    if label == "回到这条对白", !machine.canUseDialogueLogJump(layer.id) { return [] }
                    buttons.append(.init(id: layer.id, action: .systemMenu(page: page, cancel: cancel),
                                         label: label, bounds: bounds))
                } else if let index = titleButtons[layer.id] {
                    let labels = ["@@!start": "开始游戏", "@@!load": "读取存档", "@@!extra": "相册",
                                  "@@!config": "设置", "@@!quit": "退出",
                                  "@@!albummode": "CG 鉴赏", "@@!memorymode": "回想",
                                  "@@!soundmode": "音乐鉴赏", "@@!back": "返回标题"]
                    buttons.append(.init(id: layer.id, action: .script(array: "Button", index: index),
                                         label: labels[target ?? ""] ?? "菜单选项", bounds: bounds))
                } else if let callback = callbackButtons[layer.id] {
                    buttons.append(.init(id: layer.id, action: .script(array: callback.array, index: callback.index),
                                         label: dialogueButtonLabel(array: callback.array, index: callback.index,
                                                                    target: target), bounds: bounds))
                }
                var opacity = Double(layer.opacity) / 255
                if digest == Self.titleButton, machine.titleButtonTarget(layer.id) == "@@!extra",
                   titleButtons[layer.id] == nil { opacity *= 63.0 / 255.0 }
                if openingPending, digest == Self.openingWhite {
                    if let overlap { opacity *= 1 - Double(overlap.opacity) / 255 }
                    else if openingDialogue, let ticks = layer.motionElapsedTicks {
                        opacity *= min(1, max(0, Double(ticks) / 1500))
                    }
                }
                if openingPending, digest == Self.openingBamboo, let white = Self.whitePixel {
                    if let overlap {
                        return [Layer(image: image, bounds: bounds, opacity: opacity),
                                Layer(image: white, bounds: Self.canvas, opacity: Double(overlap.opacity) / 255)]
                    }
                    if openingDialogue, let ticks = layer.motionElapsedTicks {
                        return [Layer(image: white, bounds: Self.canvas, opacity: 1),
                                Layer(image: image, bounds: bounds,
                                      opacity: opacity * min(1, max(0, Double(ticks) / 750)))]
                    }
                }
                return [Layer(image: image, bounds: bounds, opacity: opacity, dialogueCursor: isCursor)]
            }
        var layers: [Layer] = []
        for layer in visibleLayers {
            let rendered = renderLayer(layer)
            if sceneVideo?.id == layer.id, capturePriority != nil || sceneVideo?.standaloneTicks != nil {
                sceneVideo?.underlayCount = layers.count
            }
            layers.append(contentsOf: rendered)
        }
        let bars = machine.soundmodeBarControls
        let logScrollbar = machine.dialogueLogScrollbar
        let logLayers = logScrollbar.map(dialogueLogScrollbarLayers) ?? []
        let barLayers = bars.flatMap { bar in
            bar.knob == nil ? musicBarLayers(bar) : configurationBarLayers(bar)
        }
        let choices = storyChoiceButtons.sorted { $0.value < $1.value }.compactMap { handle, index -> Frame.Choice? in
            guard let layer = scriptLayers.first(where: { $0.id == handle }),
                  let size = machine.storyChoiceTextSize(handle) else { return nil }
            let style = machine.storyChoiceTextStyle(handle)
            let textSize = CGSize(width: CGFloat(size.width), height: CGFloat(size.height))
            let image = layer.resource.sourceFile.lowercased().hasSuffix("/select/selectbutton.b") ?
                choiceImage(layer.resource) : nil
            let bounds: CGRect
            if let image {
                let width = CGFloat(image.width) * abs(CGFloat(layer.scaleXPercent)) / 100
                let height = CGFloat(image.height) * abs(CGFloat(layer.scaleYPercent)) / 100
                bounds = CGRect(x: CGFloat(layer.x) - (width * CGFloat(layer.alignmentXPercent) / 100).rounded(),
                                y: CGFloat(layer.y) - (height * CGFloat(layer.alignmentYPercent) / 100).rounded(),
                                width: width, height: height)
            } else {
                bounds = CGRect(origin: CGPoint(x: Int(layer.x), y: Int(layer.y)), size: textSize)
            }
            return Frame.Choice(id: index, label: machine.storyChoiceText(index) ?? "选项 \(index + 1)",
                                bounds: bounds, image: image, textSize: textSize, fontSize: CGFloat(style.height),
                                colorARGB: style.colorARGB)
        }
        func positionMessage(_ message: ScriptMachine.MessageTextLayer) -> Frame.Message? {
            let offset = textOrigins[message.id].map {
                CGPoint(x: $0.x - CGFloat(message.x), y: $0.y - CGFloat(message.y))
            } ?? .zero
            var result = dialogueMessage(message, offset: offset)
            result?.positionsDialogueCursor = textOrigins[message.id] != nil
            return result
        }
        let messages = machine.isDialogueWindowHidden ? [] : messageLayers.compactMap(positionMessage)
        let pending = pendingDialogue.compactMap(positionMessage)
        return Frame(layers: layers + barLayers + logLayers, sceneVideo: sceneVideo, captureIncomplete: captureIncomplete,
                     messages: messages + musicLabels,
                     pendingDialogueMessages: pending, buttons: buttons,
                     viewerImage: viewerImage,
                     galleryThumbnailDigest: galleryThumbnailDigests.isEmpty ? nil :
                        sha256(Data(galleryThumbnailDigests.joined().utf8)), bars: bars,
                     selectedSavePage: machine.systemTaskMenuButtons.first(where: machine.isLoadPageChecked)
                        .flatMap(machine.loadPageIndex),
                     blocksDialogueTap: systemTask != nil || !confirmationButtons.isEmpty || !titleButtons.isEmpty,
                     dialogueHidden: machine.isDialogueWindowHidden, dialogueAuto: machine.isDialogueAutoActive,
                     dialogueSkip: machine.liveDialogueSkipIsActive,
                     dialogueClock: systemTask == nil && machine.dialoguePlaybackClockActive,
                     musicClock: musicClockActive, memoryReplaying: memoryReplayActive,
                     canReturnToTitle: titleReturnTarget != nil, canOpenDialogueLog: canOpenDialogueLog,
                     isDialogueLog: machine.isWaitingInDialogueLog, logScrollbar: logScrollbar,
                     openingOverlapAdvancing: overlap != nil && !openingDialogue, controlBounds: controls,
                     titleReady: machine.canStartFromTitle, titleAnimating: !titleButtons.isEmpty,
                     sceneLocation: machine.playbackStatus.currentLocation, phase: machine.phase.rawValue,
                     steps: machine.playbackStatus.steps, choices: choices,
                     activeSoundChannels: systemTaskEntry == "@@!log" ? primary.activeSoundChannels :
                        machine.activeSoundChannels.union(primary.activeSoundChannels),
                     soundVolumes: systemTaskEntry == "@@!log" ? primary.immediateSoundVolumes : machine.immediateSoundVolumes,
                     soundPans: systemTaskEntry == "@@!log" ? primary.immediateSoundPans : machine.immediateSoundPans)
    }

    private func choiceImage(_ source: ScriptLocation) -> CGImage? {
        if let image = choiceImages[source] { return image }
        guard source.byteOffset == 0, let data = try? assets.read(source.sourceFile),
              data.count == source.byteLength, sha256(data) == source.sourceSHA256,
              let png = try? recipe.choiceButtonPayload(data, hovered: false),
              let image = try? ResourceImage.decode(png).image else { return nil }
        choiceImages[source] = image
        return image
    }

    private func dialogueMessage(_ message: ScriptMachine.MessageTextLayer, offset: CGPoint = .zero) -> Frame.Message? {
        guard message.isVisible, !message.text.isEmpty, let bounds = message.canvasBounds,
              let run = message.runs.first(where: { !$0.text.isEmpty }) else { return nil }
        let rect = CGRect(x: CGFloat(bounds[0]) + offset.x, y: CGFloat(bounds[1]) + offset.y,
                          width: CGFloat(bounds[2] - bounds[0]), height: CGFloat(bounds[3] - bounds[1]))
        guard rect.intersects(Self.canvas) else { return nil }
        return .init(text: message.text, bounds: rect, size: CGFloat(run.height), colorARGB: run.colorARGB,
                     handle: message.id)
    }

    private func dialogueButtonLabel(array: String, index: Int32, target: String?) -> String {
        switch target {
        case "@@!cancel": return "返回"
        case "@@!prev": return "上一首"
        case "@@!playpause": return "播放或暂停"
        case "@@!next": return "下一首"
        case "@@!loop": return "循环"
        case "@@!view_next": return "下一张"
        case "@@!view_prev": return "上一张"
        case "@@!view_zoom": return "缩放"
        case "@@!view_quit": return "返回缩略图"
        default: break
        }
        if array == "pagebutton" { return "鉴赏页 \(index + 1)" }
        if array == "thumbutton" { return "缩略图 \(index + 1)" }
        if array == "sysbutton", index == 2 { return "自动模式" }
        if array == "sysbutton", index == 3 { return "快进" }
        return "菜单按钮"
    }

    private func musicButtonLayers(_ layer: ScriptMachine.StaticImageLayer, script: ScriptMachine)
        -> (layers: [Layer], label: Frame.Message?)? {
        guard layer.opacity > 0, let action = layer.selectedMember,
              let tick = layer.motionElapsedTicks,
              let keys = recipe.motionKeys(layer.resource, selectedMember: action, time: tick),
              let entries = recipe.scopedTextureKeys(keys.filter { $0.type != 6 }) else { return nil }
        let host = CGAffineTransform(translationX: CGFloat(layer.x), y: CGFloat(layer.y))
        var label: Frame.Message?
        let layers = entries.compactMap { entry -> Layer? in
            guard entry.states.isEmpty, let slot = entry.texture.texture_numbers?.first,
                  let texture = recipe.embeddedTexture(layer.resource, slot: slot) else { return nil }
            if texture.name.lowercased().hasPrefix("*messurface"),
               let text = script.researchButtonTextLayer(layer.id), !text.layer.text.isEmpty,
               let size = texture.size,
               let original = recipe.fullTextureRectangle(entry.texture, size: size, host: host) {
                let line = text.layer.runs.first { !$0.text.isEmpty }
                let bounds = CGRect(x: original.minX, y: original.minY + CGFloat(text.leadingVerticalOffset),
                                    width: min(212, original.width), height: original.height)
                label = .init(text: text.layer.text, bounds: bounds, size: CGFloat(line?.height ?? 18),
                              colorARGB: line?.colorARGB ?? 0xffff_ffff, fitsSingleLine: true)
                return nil
            }
            guard let image = raster(layer.boundTexture(at: slot) ?? texture.location, action: nil),
                  let bounds = recipe.fullTextureRectangle(entry.texture, size: CGSize(width: image.width, height: image.height),
                                                           host: host) else { return nil }
            return Layer(image: image, bounds: bounds, opacity: Double(layer.opacity) / 255)
        }
        return layers.isEmpty ? nil : (layers, label)
    }

    private func dialogueLogScrollbarLayers(_ bar: ScriptMachine.DialogueLogScrollbar) -> [Layer] {
        func component(_ container: ScriptLocation, slot: Int32, x: Int32, y: Int32, opacity: Double = 1) -> Layer? {
            guard let texture = recipe.embeddedTexture(container, slot: slot), texture.hasZeroAnchorOffset,
                  let image = raster(texture.location, action: nil) else { return nil }
            return Layer(image: image, bounds: CGRect(x: Int(x), y: Int(y), width: image.width, height: image.height),
                         opacity: opacity)
        }
        typealias Bar = ScriptMachine.DialogueLogScrollbar
        let knobX = bar.x + (Bar.trackWidth - Bar.knobWidth) / 2
        return [
            component(bar.track, slot: 1, x: bar.x, y: bar.y - 10, opacity: 191.0 / 255),
            component(bar.track, slot: 0, x: bar.x - 8, y: bar.y - 16),
            component(bar.knob, slot: 0, x: knobX - 4, y: bar.y + bar.knobOffset - 9)
        ].compactMap { $0 }
    }

    private func musicBarLayers(_ bar: ScriptMachine.SoundmodeBarControl) -> [Layer] {
        guard let track = recipe.embeddedTexture(bar.track, slot: 0),
              let frame = raster(track.location, action: nil) else { return [] }
        let origin = CGPoint(x: Int(bar.origin.x), y: Int(bar.origin.y))
        var layers = [Layer(image: frame, bounds: CGRect(origin: origin,
                            size: CGSize(width: frame.width, height: frame.height)), opacity: 1)]
        if let progress = bar.progress,
           let entry = recipe.embeddedTexture(progress, slot: bar.callbackName == "@@!volume" ? 1 : 0),
           let raster = raster(entry.location, action: nil) {
            let fraction = Double(bar.value) / Double(bar.maximum)
            let width = Int((min(max(fraction, 0), 1) * Double(raster.width)).rounded(.down))
            if width > 0, let fill = raster.cropping(to: CGRect(x: 0, y: 0, width: width, height: raster.height)) {
                let x = origin.x + CGFloat(frame.width - raster.width) / 2
                let y = origin.y + CGFloat(frame.height - raster.height) / 2
                layers.append(Layer(image: fill, bounds: CGRect(x: x, y: y,
                                                               width: CGFloat(width), height: CGFloat(fill.height)), opacity: 1))
            }
        }
        return layers
    }

    private func configurationBarLayers(_ bar: ScriptMachine.SoundmodeBarControl) -> [Layer] {
        func member(_ source: ScriptLocation, _ name: String) -> CGImage? {
            guard let location = try? recipe.memberLocation(source, named: name) else { return nil }
            return raster(location, action: nil)
        }
        let trackName = bar.trackSize.x == 480 ? "音量_メーター_off.png" : "不透明度・フォント_メーター_off.png"
        guard let knob = bar.knob, let track = member(bar.track, trackName),
              let thumb = member(knob, "メーターつまみ_off.png") else { return [] }
        let offset = Int((Double(bar.trackSize.x - 32) * Double(bar.value) / Double(bar.maximum)).rounded(.toNearestOrEven))
        return [
            Layer(image: track, bounds: CGRect(x: Int(bar.origin.x), y: Int(bar.origin.y),
                                               width: track.width, height: track.height), opacity: 1),
            Layer(image: thumb, bounds: CGRect(x: Int(bar.origin.x) + offset, y: Int(bar.origin.y),
                                               width: thumb.width, height: thumb.height), opacity: 1)
        ]
    }

    private func raster(_ source: ScriptLocation, action: Int32?) -> CGImage? {
        if let image = captures[source] { return image }
        let key = RasterKey(source: source, action: action)
        if let entry = images.value(for: key) {
            if entry.retryAfter.map({ ContinuousClock.now < $0 }) ?? true {
                return entry.image
            }
            images.removeValue(for: key)
        }

        let image = loadRaster(source, action: action)
        let (cost, overflow) = (image?.bytesPerRow ?? 0).multipliedReportingOverflow(by: image?.height ?? 0)
        if !overflow {
            let retryAfter = image == nil ? ContinuousClock.now.advanced(by: .seconds(1)) : nil
            images.insert(RasterEntry(image: image, retryAfter: retryAfter), for: key, cost: cost)
        }
        return image
    }

    private func loadRaster(_ source: ScriptLocation, action: Int32?) -> CGImage? {
        let prefix = "save-slot/"
        let data: Data?
        if let embedded = machine.savedTextureBytes(source) {
            data = embedded
        } else if source.sourceFile.hasPrefix(prefix) {
            let name = String(source.sourceFile.dropFirst(prefix.count))
            data = try? saveDirectory?.read(name, limit: SaveEnvelope.maxFileBytes)
        } else {
            data = try? assets.read(source.sourceFile)
        }
        guard let data, sha256(data) == source.sourceSHA256,
              source.byteOffset >= 0, source.byteLength > 0, source.byteOffset <= data.count,
              source.byteLength <= data.count - source.byteOffset else { return nil }
        let payload = data.subdata(in: source.byteOffset..<(source.byteOffset + source.byteLength))
        guard sha256(payload) == source.rangeSHA256,
              let decoded = try? recipe.staticRasterPayload(payload, sourceFile: source.sourceFile, selectedMember: action),
              let image = try? ResourceImage.decode(decoded).image else { return nil }
        return image
    }

    private func titleImage(_ layer: ScriptMachine.StaticImageLayer) -> CGImage? {
        guard let tick = layer.motionElapsedTicks else { return nil }
        if let titleSample, titleSample.tick == tick { return titleSample.image }
        do {
            if titlePayload == nil { titlePayload = try assets.read(layer.resource.sourceFile) }
            guard let data = titlePayload,
                  let image = try titleRenderer.draw(layer, data: data, recipe: recipe, machine: machine) else {
                return titleSample?.image
            }
            if titleSample == nil { print("ipad_title_composed=1 tick=\(tick)") }
            titleSample = (tick, image)
            return image
        } catch {
            if !reportedTitleError { print("ipad_title_compose_issue=\(error) tick=\(tick)") }
            reportedTitleError = true
            return titleSample?.image
        }
    }
}

struct FourthTitle: View {
    private static let importCheckFlags = ["--ipad-import-check", "--ipad-import-reopen-check"]
    private static var importBookmarkKey: String {
        CommandLine.arguments.contains(where: importCheckFlags.contains)
            ? "ipad.fourthTitle.testResourceBookmark" : "ipad.fourthTitle.resourceBookmark"
    }

    @State private var picker = false
    @State private var showResourceActions = false
    @State private var runtime: FourthRuntime?
    @State private var frame: FourthRuntime.Frame?
    @State private var issue: String?
    @State private var resourceRetryAvailable = false
    @State private var resourceRetryGeneration = 0
    @State private var awaitingImportedTitle: (folder: URL, saveBookmark: Bool)?
    @State private var task: Task<Void, Never>?
    @State private var accessed: URL?
    @State private var video: AVPlayer?
    @State private var sceneVideoPlayer: AVPlayer?
    @State private var sceneVideoKey: FourthRuntime.SceneVideo.Key?
    @State private var sceneVideoLooper: AVPlayerLooper?
    @State private var startupStage: FourthRuntime.StartupStage?
    @State private var textRevealInProgress = false
    @State private var textRevealCanSkip = false
    @State private var textRevealSkipRequested = false
    @State private var textRevealStopModeRequested = false
    @State private var textRevealCheckStep = 0
    @State private var textRevealCheckLine: [String] = []
    @State private var startupSkipRequested = false
    private struct AudioControl: Hashable {
        let channel: UInt64
        let kind: ScriptMachine.SoundControlKind
    }

    private struct MenuSound {
        let url: URL
        let playbackID: UUID
        let position: TimeInterval
        let loops: Int32
        let remainingLoops: Int32?
        let level: Float
        let gain: Float
        let pan: Float
    }

    @State private var memoryMenuSounds: [UInt64: MenuSound] = [:]
    @State private var titleMenuSounds: [UInt64: MenuSound]?
    @State private var confirmMemoryExit = false
    @State private var showDialogueActions = false
    @State private var titleReturnCheckStep = 0
    @State private var logCheckStep = 0
    @State private var logCheckOrigin: String?
    @State private var logJumpFollowupClicks = 0
    @State private var logCheckInitial: [CGRect] = []
    @State private var titleReturnCheckText: String?
    @MainActor private final class AudioChange {
        let change: ScriptMachine.SoundControlChange
        let issuedAt = ContinuousClock().now
        let baselineGain: Float
        var began = false
        var task: Task<Void, Never>?

        init(_ change: ScriptMachine.SoundControlChange, baselineGain: Float) {
            self.change = change
            self.baselineGain = baselineGain
        }

        func cancel() { task?.cancel() }

        func checkpoint(value: Float, at now: ContinuousClock.Instant) -> FourthRuntime.StreamCheckpoint.Control {
            .init(change: change, value: value, elapsedMilliseconds: issuedAt.duration(to: now) / .milliseconds(1),
                  started: began)
        }
    }

    @State private var audioChanges: [AudioControl: AudioChange] = [:]
    @State private var soundLevels: [UInt64: Float] = [:]
    @State private var soundGains: [UInt64: Float] = [:]
    @State private var galleryProbeFirstTrack: String?
    @State private var galleryProbeTrack: String?
    @State private var galleryProbeLoop: Bool?
    @State private var galleryProbeLoopTrack: String?
    @State private var logVoicePlayer: AVAudioPlayer?
    @State private var logVoiceCompletion: FourthSoundCompletion?
    @State private var soundCompletions: [UInt64: FourthSoundCompletion] = [:]
    @State private var sounds: [UInt64: AVAudioPlayer] = [:]
    @State private var memoryCheckPage: String?
    @State private var memoryCheckClicks = 0
    @State private var memoryAbortVerified = false
    @State private var galleryCheckStep = 0
    @State private var albumCheckFirst: FourthRuntime.Frame.ViewerImage?
    @State private var albumCheckCentered: CGRect?
    @State private var albumCheckFirstPage: String?
    @State private var dialogueCheckStep = 0
    @State private var dialogueCheckText: String?
    @State private var checkedTextSpeed: Int32?
    @State private var windowSaveCheckStep = 0
    @State private var startupCheckRan = false
    @State private var openingCheckSteps = 0
    @State private var firstChoiceCheckStep = 0
    @State private var firstChoicePrecedingText: [String] = []
    @State private var secondChoiceAwaitingDialogue = false
    private static let firstChoiceOption = choiceCheckOption("--ipad-first-choice-option=") ?? 0
    private static let secondChoiceOption = choiceCheckOption("--ipad-second-choice-option=")

    private static func choiceCheckOption(_ prefix: String) -> Int32? {
        guard let argument = CommandLine.arguments.first(where: { $0.hasPrefix(prefix) }),
              let option = Int32(argument.dropFirst(prefix.count)), option > 0 else { return nil }
        return option - 1
    }
    private static let openingCheckLimit: Int = {
        let prefix = "--ipad-opening-lines="
        if let argument = CommandLine.arguments.first(where: { $0.hasPrefix(prefix) }),
           let lines = Int(argument.dropFirst(prefix.count)), (1...2400).contains(lines) {
            return lines
        }
        return CommandLine.arguments.contains("--ipad-fourth-opening-check") ? 14 : 0
    }()
    @State private var openingCaptureIndex = 0

    var body: some View {
        GeometryReader { geometry in
            let scale = min(geometry.size.width / 1280, geometry.size.height / 720)
            ZStack {
                Color.black
                if let video {
                    FourthInlineVideo(player: video)
                        .frame(width: 1280 * scale, height: 720 * scale)
                        .allowsHitTesting(false)
                } else if let frame {
                    gameCanvas(frame, scale: scale)
                        .frame(width: 1280 * scale, height: 720 * scale)
                        .clipped()
                } else if task != nil {
                    ProgressView("正在载入第四作")
                } else {
                    VStack(spacing: 16) {
                        Text("万華鏡").font(.largeTitle)
                        Button("导入第四作…") { picker = true }
                    }
                    .foregroundStyle(.white)
                }
                if startupStage != nil {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { startupSkipRequested = true }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel("跳过开场")
                        .accessibilityAction { startupSkipRequested = true }
                }
                if textRevealInProgress {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { if textRevealCanSkip { textRevealSkipRequested = true } }
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel("显示完整对白")
                        .accessibilityAction { if textRevealCanSkip { textRevealSkipRequested = true } }
                        .onLongPressGesture { requestStopDuringTextReveal() }
                        .accessibilityAction(named: Text("停止自动或快进")) { requestStopDuringTextReveal() }
                }
                if let issue {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(issue).textSelection(.enabled)
                        if resourceRetryAvailable {
                            Button("重试读取") { run(retryResources: true) }
                        }
                        if issue.hasPrefix("缺少资源") || issue.hasPrefix("资源校验失败") {
                            Button("重新选择资源目录") { picker = true }
                        }
                        Button("关闭") { self.issue = nil }
                    }
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding()
                }
            }
        }
        .ignoresSafeArea()
        .statusBarHidden(frame != nil || video != nil)
        .persistentSystemOverlays(frame != nil || video != nil ? .hidden : .automatic)
        .fileImporter(isPresented: $picker, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let folder): openSelectedFolder(folder, saveBookmark: true)
            case .failure(let error): issue = String(describing: error)
            }
        }
        .task { openInitialResources() }
        .task(id: resourceRetryGeneration) {
            guard resourceRetryAvailable, CommandLine.arguments.contains("--ipad-resource-retry-check"),
                  let runtime else { return }
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(45))
            while !Task.isCancelled, clock.now < deadline {
                if task == nil, await runtime.pendingLocalResourceIsReady() {
                    run(retryResources: true)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
        }
        .task(id: frame?.titleAnimating == true && task == nil) {
            guard frame?.titleAnimating == true, task == nil, let runtime else { return }
            let clock = ContinuousClock()
            let began = clock.now
            var previous = began
            let interval = Duration.milliseconds(33)
            var nextFrame = began.advanced(by: interval)
            var sampleTimes: [Double] = []
            var previousPublication = began
            let measureCadence = CommandLine.arguments.contains("--ipad-title-cadence-check")
            let sampleEffects = CommandLine.arguments.contains("--ipad-title-effects-check")
            var effectSample = 0
            var captureMotion = CommandLine.arguments.contains("--ipad-canvas-check")
            while !Task.isCancelled {
                do { try await clock.sleep(until: nextFrame, tolerance: .milliseconds(1)) }
                catch { return }
                let now = clock.now
                let elapsed = previous.duration(to: now).components
                previous = now
                let ticks = Int32(clamping: elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000)
                guard let fresh = await runtime.advanceTitleFrame(ticks: ticks),
                      !Task.isCancelled, task == nil else { return }
                frame = fresh
                let published = clock.now
                nextFrame = max(nextFrame.advanced(by: interval), published)
                if measureCadence, sampleTimes.count < 90 {
                    sampleTimes.append(previousPublication.duration(to: published) / .milliseconds(1))
                    previousPublication = published
                    if sampleTimes.count == 90 {
                        let measurements = sampleTimes.dropFirst().sorted()
                        print("ipad_title_frame_publication p50_ms=\(measurements[44]) p95_ms=\(measurements[84]) max_ms=\(measurements[88])")
                    }
                }
                if sampleEffects, effectSample < 8,
                   began.duration(to: now) >= .milliseconds(250 * (effectSample + 1)) {
                    effectSample += 1
                    try? captureCanvas(fresh, filename: "canvas-title-effect-\(effectSample).png")
                    if effectSample == 8 { print("ipad_title_effect_samples=8") }
                }
                if captureMotion, began.duration(to: now) >= .seconds(1) {
                    captureMotion = false
                    try? captureCanvas(fresh, filename: "canvas-title-later.png")
                }
            }
        }
        .task(id: frame?.openingOverlapAdvancing == true && task == nil) {
            guard frame?.openingOverlapAdvancing == true, task == nil, let runtime else { return }
            let clock = ContinuousClock()
            var previous = clock.now
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                let now = clock.now
                let ticks = Int32(min(120, max(1, previous.duration(to: now) / .milliseconds(1))).rounded(.down))
                previous = now
                guard let updated = await runtime.advanceOpeningOverlapIdle(ticks: ticks),
                      !Task.isCancelled, task == nil else { return }
                frame = updated
            }
        }
        .task(id: frame?.dialogueClock == true) {
            guard frame?.dialogueClock == true else { return }
            let clock = ContinuousClock()
            var previous = clock.now
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                guard frame?.dialogueClock == true else { return }
                guard task == nil else { continue }
                let now = clock.now
                let elapsed = previous.duration(to: now) / .milliseconds(1)
                previous = now
                run(dialogueTicks: Int32(min(100, max(1, elapsed)).rounded(.down)))
            }
        }
        .task(id: frame?.musicClock == true) {
            guard frame?.musicClock == true else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(125)) } catch { return }
                guard frame?.musicClock == true else { return }
                run(musicTick: true)
            }
        }
        .confirmationDialog("游戏资源", isPresented: $showResourceActions) {
            Button("更换资源目录") { picker = true }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("游戏操作", isPresented: $showDialogueActions) {
            if frame?.canReturnToTitle == true {
                Button("返回标题") { run(requestTitleReturn: true) }
            }
            if frame?.canOpenDialogueLog == true {
                Button("对白记录") { run(requestLog: true) }
            }
            Button("继续游戏", role: .cancel) {}
        }
        .confirmationDialog("退出回想？", isPresented: $confirmMemoryExit, titleVisibility: .visible) {
            Button("返回回想列表") { run(cancelMemory: true) }
            Button("继续回想", role: .cancel) {}
        }
        .task(id: frame?.sceneVideo?.key) {
            sceneVideoPlayer?.pause()
            guard let movie = frame?.sceneVideo, let runtime else {
                clearSceneVideo()
                return
            }
            if !canHoldStandaloneSceneVideo(for: movie) { clearSceneVideo() }
            do {
                let prepared = try await runtime.preparedSceneVideo(movie)
                let item = AVPlayerItem(url: prepared.url)
                let duration = try await item.asset.load(.duration).seconds
                guard duration.isFinite, abs(duration - prepared.duration) < 0.1 else {
                    throw ResourceError.rejected("ipad_scene_video_duration")
                }
                let player: AVPlayer
                var looper: AVPlayerLooper?
                if let ticks = movie.standaloneTicks {
                    let track = try await item.asset.loadTracks(withMediaType: .video).first
                    let cadence = try await track?.load(.minFrameDuration)
                    guard cadence == CMTime(value: 1, timescale: 30), duration > 0 else {
                        throw ResourceError.rejected("ipad_scene_video_cadence")
                    }
                    let queue = AVQueuePlayer()
                    looper = AVPlayerLooper(player: queue, templateItem: item)
                    let frameCount = max(1, Int64((duration * 30).rounded()))
                    let start = CMTime(value: (Int64(ticks) * 30 / 1000) % frameCount, timescale: 30)
                    guard await queue.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero) else {
                        throw ResourceError.rejected("ipad_scene_video_seek")
                    }
                    player = queue
                } else {
                    player = AVPlayer(playerItem: item)
                }
                try Task.checkCancellation()
                player.isMuted = true
                sceneVideoKey = movie.key
                sceneVideoLooper = looper
                sceneVideoPlayer = player
                if frame?.sceneVideo?.advances == true { player.play() }
                if CommandLine.arguments.contains("--ipad-scene-video-check") {
                    print("ipad_scene_video_started duration=\(duration)")
                    let clock = ContinuousClock()
                    let deadline = clock.now.advanced(by: .seconds(3))
                    while player.currentTime().seconds <= 0, clock.now < deadline {
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    print("ipad_scene_video_time_advancing=\(player.currentTime().seconds > 0)")
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, frame?.sceneVideo?.key == movie.key else { return }
                clearSceneVideo()
                issue = String(describing: error)
                print("ipad_scene_video_error=\(error)")
            }
        }
        .onChange(of: frame?.sceneVideo?.advances) { _, advances in
            guard frame?.sceneVideo?.key == sceneVideoKey else { return }
            if advances == true { sceneVideoPlayer?.play() }
            else { sceneVideoPlayer?.pause() }
        }
        .task(id: frame?.sceneVideo?.fading == true && task == nil) {
            guard frame?.sceneVideo?.fading == true, task == nil, let runtime else { return }
            let clock = ContinuousClock()
            var previous = clock.now
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                let now = clock.now
                let ticks = Int32(min(120, max(1, previous.duration(to: now) / .milliseconds(1))).rounded(.down))
                previous = now
                guard let updated = await runtime.advanceSceneVideoFade(ticks: ticks),
                      !Task.isCancelled, task == nil else { return }
                frame = updated
            }
        }
        .onDisappear {
            task?.cancel()
            video?.pause()
            sceneVideoPlayer?.pause()
            stopAllSounds()
            logVoicePlayer?.stop()
            audioChanges.values.forEach { $0.cancel() }
            accessed?.stopAccessingSecurityScopedResource()
            accessed = nil
        }
    }

    private func clearSceneVideo() {
        sceneVideoLooper = nil
        sceneVideoPlayer = nil
        sceneVideoKey = nil
    }

    private func canHoldStandaloneSceneVideo(for movie: FourthRuntime.SceneVideo) -> Bool {
        movie.standaloneTicks != nil && sceneVideoKey?.source.sourceFile.lowercased().hasSuffix(".ogv") == true
    }

    private func reportPrimarySaveIssue(_ saveIssue: String?, kind: ScriptMachine.PrimarySaveRequest.Kind) {
        if let saveIssue { print("ipad_primary_save_issue=\(saveIssue)") }
        guard kind == .diskSlot else { return }
        if let saveIssue, !saveIssue.hasPrefix("save_committed_") {
            issue = "自动保存失败。\n\(saveIssue)"
        } else {
            if issue?.hasPrefix("自动保存失败。") == true { issue = nil }
            if saveIssue == nil { print("ipad_primary_save_committed=1") }
        }
    }

    private func primarySaveThumbnail(_ snapshot: FourthRuntime.Frame) async throws -> Data {
        guard !snapshot.captureIncomplete, video == nil else {
            throw ResourceError.rejected("ipad_primary_save_scene_incomplete")
        }
        let captureVideo: CGImage?
        if let movie = snapshot.sceneVideo {
            guard let player = sceneVideoPlayer, movie.key == sceneVideoKey,
                  let item = player.currentItem, item.status == .readyToPlay,
                  player.currentTime().seconds.isFinite else {
                throw ResourceError.rejected("ipad_primary_save_video_frame_unavailable")
            }
            let generator = AVAssetImageGenerator(asset: item.asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1280, height: 720)
            let tolerance = CMTime(value: 1, timescale: 10)
            generator.requestedTimeToleranceBefore = tolerance
            generator.requestedTimeToleranceAfter = tolerance
            let requested = player.currentTime()
            let (image, actualTime) = try await generator.image(at: requested)
            let delta = CMTimeSubtract(actualTime, requested)
            guard delta.isNumeric, abs(delta.seconds) <= tolerance.seconds,
                  player === sceneVideoPlayer, item === player.currentItem, movie.key == sceneVideoKey,
                  image.width > 0, image.height > 0 else {
                throw ResourceError.rejected("ipad_primary_save_video_frame_changed")
            }
            captureVideo = image
        } else {
            captureVideo = nil
        }

        let renderer = ImageRenderer(content: gameCanvas(snapshot, scale: 1, captureVideo: captureVideo)
            .frame(width: 1280, height: 720).clipped().background(.black))
        renderer.scale = 1
        guard let image = renderer.cgImage, image.width == 1280, image.height == 720 else {
            throw ResourceError.rejected("ipad_primary_save_thumbnail_unavailable")
        }
        return try ResourceImage.encodeSaveThumbnailJPEG(image)
    }

    private func gameCanvas(_ frame: FourthRuntime.Frame, scale: CGFloat, captureVideo: CGImage? = nil) -> some View {
        ZStack(alignment: .topLeading) {
            let underlayCount = frame.sceneVideo?.underlayCount ?? 0
            if underlayCount > 0 {
                Canvas { context, _ in
                    drawSceneLayers(frame.layers.prefix(underlayCount), context: context, scale: scale)
                }
                .allowsHitTesting(false)
            }
            if let movie = frame.sceneVideo, let captureVideo {
                let bounds = scaled(movie.bounds, by: scale)
                Image(decorative: captureVideo, scale: 1)
                    .resizable()
                    .frame(width: bounds.width, height: bounds.height)
                    .offset(x: bounds.minX, y: bounds.minY)
                    .opacity(movie.opacity)
            } else if let movie = frame.sceneVideo, let player = sceneVideoPlayer,
                      movie.key == sceneVideoKey || canHoldStandaloneSceneVideo(for: movie) {
                let bounds = scaled(movie.bounds, by: scale)
                FourthInlineVideo(player: player)
                    .frame(width: bounds.width, height: bounds.height)
                    .offset(x: bounds.minX, y: bounds.minY)
                    .opacity(movie.opacity)
                    .allowsHitTesting(false)
            }
            Canvas { context, _ in
                drawSceneLayers(frame.layers.dropFirst(underlayCount), context: context, scale: scale)
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { tap in
                guard frame.choices.isEmpty, frame.phase != "finished", scale > 0 else { return }
                let point = CGPoint(x: tap.location.x / scale, y: tap.location.y / scale)
                if frame.viewerImage != nil {
                    run(albumPointer: point, albumClick: true)
                } else if !frame.titleReady && !frame.blocksDialogueTap && !frame.controlBounds.contains(where: { $0.contains(point) }) {
                    run()
                }
            })
            .simultaneousGesture(DragGesture(minimumDistance: 8).onEnded { event in
                guard scale > 0 else { return }
                if frame.viewerImage != nil {
                    run(albumPointer: CGPoint(x: event.location.x / scale, y: event.location.y / scale))
                } else if let bar = frame.logScrollbar, !bar.locked, bar.maximum > 0 {
                    typealias Bar = ScriptMachine.DialogueLogScrollbar
                    let travel = CGFloat(Bar.trackHeight - Bar.knobHeight)
                    let current = CGFloat(bar.y) + CGFloat(Bar.knobHeight / 2) +
                        travel * CGFloat(bar.value) / CGFloat(bar.maximum)
                    run(logY: current - event.translation.height / scale)
                }
            })
            .accessibilityAction(named: Text("更换资源目录")) {
                if frame.titleReady && task == nil { picker = true }
            }
            .accessibilityAction(named: Text("对白记录")) {
                if frame.canOpenDialogueLog { run(requestLog: true) }
            }
            .accessibilityAction(named: Text("返回标题")) {
                if frame.canReturnToTitle { run(requestTitleReturn: true) }
            }
            .accessibilityAction(named: Text("返回回想列表")) {
                if frame.memoryReplaying { confirmMemoryExit = true }
            }
            .simultaneousGesture(LongPressGesture().onEnded { _ in
                if frame.titleReady && task == nil {
                    showResourceActions = true
                } else if !frame.blocksDialogueTap && (frame.dialogueHidden || frame.dialogueAuto || frame.dialogueSkip) {
                    run(stopDialogueMode: true)
                } else if frame.memoryReplaying && !frame.blocksDialogueTap {
                    confirmMemoryExit = true
                } else if (frame.canReturnToTitle || frame.canOpenDialogueLog) && !frame.blocksDialogueTap {
                    showDialogueActions = true
                }
            })
            if let cursor = frame.layers.last(where: \.dialogueCursor) {
                let rect = scaled(cursor.bounds, by: scale)
                // Click and Auto draw at 75% of the texture's authored bounds.
                let flower = dialogueCursorBounds(rect, messages: frame.messages, scale: scale)
                TimelineView(.animation) { _ in
                    let period = 0.75
                    let phase = ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: period)
                    Image(decorative: cursor.image, scale: 1)
                        .resizable()
                        .frame(width: flower.width, height: flower.height)
                        .rotationEffect(.degrees(-360 * phase / period))
                        .hueRotation(.degrees(frame.dialogueAuto ? 75 : 0))
                        .opacity(cursor.opacity)
                }
                .offset(x: flower.minX, y: flower.minY)
                .allowsHitTesting(false)
            }
            ForEach(Array(frame.messages.enumerated()), id: \.offset) { _, message in
                let rect = scaled(message.bounds, by: scale)
                Text(message.text)
                    .font(.system(size: max(1, message.size * scale)))
                    .foregroundStyle(messageColor(message.colorARGB))
                    .lineLimit(message.fitsSingleLine ? 1 : nil)
                    .minimumScaleFactor(message.fitsSingleLine ? 0.55 : 1)
                    .frame(width: rect.width, height: rect.height, alignment: .topLeading)
                    .clipped()
                    .offset(x: rect.minX, y: rect.minY)
                    .allowsHitTesting(false)
            }
            if frame.blackout > 0 {
                Color.black.opacity(frame.blackout).allowsHitTesting(false)
            }
            ForEach(frame.buttons) { button in
                let rect = scaled(button.bounds, by: scale)
                Button(action: { run(button: button) }) {
                    Color.clear.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(button.label)
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
            }
            ForEach(frame.bars.filter { !$0.locked }) { bar in
                let rect = scaled(CGRect(x: Int(bar.origin.x), y: Int(bar.origin.y),
                                         width: Int(bar.trackSize.x), height: Int(bar.trackSize.y)), by: scale)
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onEnded { event in
                        guard rect.width > 0 else { return }
                        run(bar: (bar.handle, Double(event.location.x / rect.width)))
                    })
                    .accessibilityHidden(true)
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
            }
            if let bar = frame.logScrollbar, !bar.locked {
                let trackWidth = CGFloat(ScriptMachine.DialogueLogScrollbar.trackWidth)
                let trackHeight = CGFloat(ScriptMachine.DialogueLogScrollbar.trackHeight)
                Color.clear.contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onEnded { event in
                        guard scale > 0 else { return }
                        run(logY: CGFloat(bar.y) + event.location.y / scale)
                    })
                    .accessibilityHidden(true)
                    .frame(width: trackWidth * scale, height: trackHeight * scale)
                    .offset(x: CGFloat(bar.x) * scale, y: CGFloat(bar.y) * scale)
            }
            ForEach(frame.choices) { choice in
                let rect = scaled(choice.bounds, by: scale)
                Button { run(choice: choice.id) } label: {
                    ZStack {
                        if let image = choice.image {
                            Image(decorative: image, scale: 1).resizable()
                        }
                        Text(choice.label)
                            .font(.system(size: max(1, choice.fontSize * scale)))
                            .foregroundStyle(messageColor(choice.colorARGB))
                            .frame(width: min(rect.width, choice.textSize.width * scale),
                                   height: min(rect.height, choice.textSize.height * scale))
                            .clipped()
                    }
                    .frame(width: rect.width, height: rect.height)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(choice.label)
                .offset(x: rect.minX, y: rect.minY)
            }
        }
    }

    private func dialogueCursorBounds(_ rect: CGRect, messages: [FourthRuntime.Frame.Message], scale: CGFloat) -> CGRect {
        var bounds = rect.insetBy(dx: rect.width / 8, dy: rect.height / 8)
        guard let message = messages.last(where: \.positionsDialogueCursor) else { return bounds }
        let textBounds = scaled(message.bounds, by: scale)
        let font = UIFont.systemFont(ofSize: max(1, message.size * scale))
        let text = NSAttributedString(string: message.text, attributes: [.font: font])
        let typesetter = CTFramesetterCreateWithAttributedString(text)
        let path = CGPath(rect: CGRect(origin: .zero, size: textBounds.size), transform: nil)
        let textFrame = CTFramesetterCreateFrame(typesetter, CFRange(), path, nil)
        guard let lines = CTFrameGetLines(textFrame) as? [CTLine], let last = lines.last else { return bounds }
        var baseline = CGPoint.zero
        CTFrameGetLineOrigins(textFrame, CFRange(location: lines.count - 1, length: 1), &baseline)
        let endX = textBounds.minX + baseline.x + CGFloat(CTLineGetTypographicBounds(last, nil, nil, nil))
        bounds.origin = CGPoint(x: endX + 4 * scale, y: textBounds.maxY - baseline.y - bounds.height / 2)
        return bounds
    }

    private func drawSceneLayers(_ layers: ArraySlice<FourthRuntime.Layer>, context: GraphicsContext, scale: CGFloat) {
        for layer in layers where !layer.dialogueCursor {
            var draw = context
            draw.opacity = layer.opacity
            draw.draw(Image(decorative: layer.image, scale: 1), in: scaled(layer.bounds, by: scale))
        }
    }

    private func captureCanvas(_ frame: FourthRuntime.Frame, filename: String) throws {
        let capture = ImageRenderer(content: gameCanvas(frame, scale: 0.5)
            .frame(width: 640, height: 360).background(.black))
        if let png = capture.uiImage?.pngData() {
            try png.write(to: URL.documentsDirectory.appending(path: filename), options: .atomic)
        }
    }

    private func scaled(_ rect: CGRect, by scale: CGFloat) -> CGRect {
        rect.applying(CGAffineTransform(scaleX: scale, y: scale))
    }

    private func messageColor(_ value: UInt32) -> Color {
        Color(red: Double((value >> 16) & 255) / 255,
              green: Double((value >> 8) & 255) / 255,
              blue: Double(value & 255) / 255,
              opacity: Double(value >> 24) / 255)
    }

    private func openInitialResources() {
        guard task == nil, runtime == nil else { return }
        if CommandLine.arguments.contains("--ipad-import-check") {
            let prefix = "--ipad-import-folder="
            let name = CommandLine.arguments.first(where: { $0.hasPrefix(prefix) })
                .map { String($0.dropFirst(prefix.count)) } ?? "FourthTitle"
            if (try? SafeDirectory.components(name).count) == 1,
               let root = try? SafeDirectory.appDocuments().subdirectory(name) {
                openSelectedFolder(root.root, saveBookmark: true)
            } else {
                print("ipad_import_test_folder_unavailable")
            }
            return
        }
        if let bookmark = UserDefaults.standard.data(forKey: Self.importBookmarkKey) {
            do {
                var stale = false
                let folder = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI],
                                     relativeTo: nil, bookmarkDataIsStale: &stale)
                openSelectedFolder(folder, saveBookmark: stale)
                return
            } catch {
                issue = "无法重新打开上次导入的资源目录，请重新选择。"
                print("ipad_import_bookmark_error=\(error)")
                return
            }
        }
        if CommandLine.arguments.contains("--ipad-import-reopen-check") {
            print("ipad_import_bookmark_missing")
            return
        }
        if let root = try? SafeDirectory.appDocuments().subdirectory("FourthTitle") {
            open(root)
        }
    }

    private func openSelectedFolder(_ folder: URL, saveBookmark: Bool) {
        guard task == nil else { return }
        let scoped = folder.startAccessingSecurityScopedResource()
        do {
            let root = try SafeDirectory.selectedFilesDirectory(folder)
            let entries = try root.entries()
            guard entries.contains(where: { $0.name == "summary.json" && $0.kind == .regular }) else {
                if scoped { folder.stopAccessingSecurityScopedResource() }
                issue = "请选择包含播放清单和 assets 文件夹的第四作资源目录。"
                return
            }
            open(root, selectedFolder: folder, scoped: scoped, saveBookmark: saveBookmark)
        } catch {
            if scoped { folder.stopAccessingSecurityScopedResource() }
            issue = "无法打开所选资源目录。"
            print("ipad_import_open_error=\(error)")
        }
    }

    private func open(_ root: SafeDirectory, selectedFolder: URL? = nil,
                      scoped: Bool = false, saveBookmark: Bool = false) {
        guard task == nil else {
            if scoped { selectedFolder?.stopAccessingSecurityScopedResource() }
            return
        }
        issue = nil
        task = Task {
            var activated = false
            defer {
                if !activated && scoped { selectedFolder?.stopAccessingSecurityScopedResource() }
                task = nil
            }
            do {
                let loaded = try await Task.detached { try FourthRuntime(root: root) }.value
                try Task.checkCancellation()
                frame = nil
                titleMenuSounds = nil
                memoryMenuSounds.removeAll()
                audioChanges.values.forEach { $0.cancel() }
                audioChanges.removeAll()
                stopAllSounds()
                soundLevels.removeAll()
                soundGains.removeAll()
                logVoicePlayer?.stop()
                logVoicePlayer = nil
                logVoiceCompletion = nil
                accessed?.stopAccessingSecurityScopedResource()
                accessed = scoped ? selectedFolder : nil
                runtime = loaded
                activated = true
                awaitingImportedTitle = selectedFolder.map { ($0, saveBookmark) }
                resourceRetryAvailable = false
                try await drive()
                try saveImportedDirectoryIfReady()
            } catch {
                await presentPlaybackIssue(error, runtime: activated ? runtime : nil)
            }
        }
    }

    private func saveImportedDirectoryIfReady() throws {
        guard let pending = awaitingImportedTitle, frame?.titleReady == true else { return }
        if pending.saveBookmark {
            let bookmark = try pending.folder.bookmarkData(options: [.minimalBookmark],
                                                           includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(bookmark, forKey: Self.importBookmarkKey)
        }
        awaitingImportedTitle = nil
        if CommandLine.arguments.contains(where: Self.importCheckFlags.contains) {
            print("ipad_import_title_ready=1 folder=\(pending.folder.lastPathComponent) bookmark_saved=\(pending.saveBookmark)")
        }
    }

    private func presentPlaybackIssue(_ error: Error, runtime: FourthRuntime?) async {
        resourceRetryAvailable = await runtime?.canRetryLocalResources == true
        if resourceRetryAvailable { resourceRetryGeneration += 1 }
        if !resourceRetryAvailable, let recovered = await runtime?.recoverMenu() { frame = recovered }
        issue = String(describing: error)
        print("ipad_fourth_error=\(error)")
    }

    private func run(choice: Int32? = nil, button: FourthRuntime.Frame.ButtonTarget? = nil,
                     bar: (UInt64, Double)? = nil, dialogueTicks: Int32? = nil, stopDialogueMode: Bool = false,
                     musicTick: Bool = false, albumPointer: CGPoint? = nil, albumClick: Bool = false,
                     cancelMemory: Bool = false, requestTitleReturn: Bool = false,
                     requestLog: Bool = false, logY: CGFloat? = nil, retryResources: Bool = false) {
        guard task == nil else { return }
        task = Task {
            do {
                if retryResources {
                    try await runtime?.retryLocalResources()
                    issue = nil
                    resourceRetryAvailable = false
                    if CommandLine.arguments.contains("--ipad-resource-retry-check") {
                        print("ipad_resource_retry_started=1")
                    }
                } else if let bar { try await runtime?.changeBar(bar.0, fraction: bar.1) }
                else if let dialogueTicks { try await runtime?.dialogueTick(dialogueTicks) }
                else if stopDialogueMode { await runtime?.stopDialogueMode() }
                else if musicTick { try await runtime?.musicTick() }
                else if let albumPointer { try await runtime?.albumPointer(albumPointer, click: albumClick) }
                else if cancelMemory, let runtime { try await restoreMemoryMenu(using: runtime) }
                else if requestTitleReturn { try await runtime?.requestTitleReturn() }
                else if requestLog { try await runtime?.openDialogueLog() }
                else if let logY { try await runtime?.scrollDialogueLog(to: logY) }
                else if let runtime { try await dispatchInput(to: runtime, choice: choice, button: button) }
                try await drive()
                try saveImportedDirectoryIfReady()
            } catch {
                await presentPlaybackIssue(error, runtime: runtime)
            }
            task = nil
        }
    }

    private func dispatchInput(to runtime: FourthRuntime, choice: Int32? = nil,
                               button: FourthRuntime.Frame.ButtonTarget? = nil) async throws {
        if let button, case .script(let array, _) = button.action, array == "thumbutton",
           frame?.sceneLocation?.sourceFile == "data8.pack/script/memorymode/main.s" {
            memoryMenuSounds = snapshotMenuSounds()
        }
        let samples: [UInt64: FourthRuntime.StreamCheckpoint]
        if await runtime.needsSaveStreamSamples(for: button) {
            samples = try await liveStreamSamples(from: runtime)
        } else {
            samples = [:]
        }
        try await runtime.input(choice: choice, button: button, streamSamples: samples)
    }

    private func stopSound(on channel: UInt64) {
        let completion = soundCompletions.removeValue(forKey: channel)
        guard let player = sounds.removeValue(forKey: channel) else { return }
        if let completion { completion.repeats.stop(player) }
        else { player.stop() }
    }

    private func stopAllSounds() {
        for channel in Array(sounds.keys) { stopSound(on: channel) }
    }

    private func snapshotMenuSounds() -> [UInt64: MenuSound] {
        sounds.reduce(into: [:]) { saved, entry in
            guard entry.value.isPlaying, let url = entry.value.url,
                  let completion = soundCompletions[entry.key] else { return }
            let loops = completion.repeats.configuredRepeats
            let repeatState = completion.repeats.checkpoint(entry.value)
            if loops > 0 && repeatState == nil { return }
            saved[entry.key] = .init(url: url, playbackID: completion.playbackID,
                position: repeatState?.seconds ?? entry.value.currentTime, loops: loops,
                remainingLoops: repeatState?.remaining, level: soundLevels[entry.key, default: 1],
                gain: soundGains[entry.key, default: 1], pan: entry.value.pan)
        }
    }

    private func prepareMenuSounds(_ snapshot: [UInt64: MenuSound]) throws -> [UInt64: AVAudioPlayer] {
        try snapshot.mapValues { saved in
            let player = try AVAudioPlayer(contentsOf: saved.url)
            player.currentTime = saved.position
            player.volume = saved.level * saved.gain
            player.pan = saved.pan
            guard player.prepareToPlay() else { throw ResourceError.rejected("ipad_menu_audio_prepare_failed") }
            return player
        }
    }

    private func transferMenuSounds(_ prepared: [UInt64: AVAudioPlayer],
                                    snapshot: [UInt64: MenuSound], runtime: FourthRuntime) throws {
        audioChanges.values.forEach { $0.cancel() }
        audioChanges.removeAll()
        stopAllSounds()
        soundLevels.removeAll()
        soundGains.removeAll()
        for (channel, player) in prepared {
            guard let saved = snapshot[channel] else { continue }
            let completion = FourthSoundCompletion(playbackID: saved.playbackID) {
                Task { await runtime.endedSound(id: saved.playbackID) }
            }
            completion.repeats.configure(saved.loops, remaining: saved.remainingLoops, player: player)
            player.delegate = completion
            guard player.play() else { throw ResourceError.rejected("ipad_menu_audio_start_failed") }
            sounds[channel] = player
            soundCompletions[channel] = completion
            soundLevels[channel] = saved.level
            soundGains[channel] = saved.gain
        }
    }

    private func restoreMemoryMenu(using runtime: FourthRuntime) async throws {
        let prepared = try prepareMenuSounds(memoryMenuSounds)
        guard await runtime.cancelMemoryReplay() else { return }
        try transferMenuSounds(prepared, snapshot: memoryMenuSounds, runtime: runtime)
        if CommandLine.arguments.contains("--ipad-gallery-memory-exit-check") {
            print("ipad_memory_exit_menu_audio_restored=\(prepared.count)")
        }
        memoryMenuSounds.removeAll()
    }

    private func liveStreamSamples(from runtime: FourthRuntime,
                                   capturingControls: Bool = false) async throws -> [UInt64: FourthRuntime.StreamCheckpoint] {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .milliseconds(100))
        while true {
            try Task.checkCancellation()
            let expected = await runtime.activeSaveStreams()
            var samples: [UInt64: FourthRuntime.StreamCheckpoint] = [:]
            let now = clock.now
            for (channel, identity) in expected {
                guard let identity, let completion = soundCompletions[channel], completion.playbackID == identity,
                      let player = sounds[channel], player.isPlaying else { continue }
                let repeatState = capturingControls ? completion.repeats.checkpoint(player) : nil
                if capturingControls, completion.repeats.configuredRepeats > 0, repeatState == nil { continue }
                let seconds = repeatState?.seconds ?? player.currentTime
                guard seconds >= 0, seconds < player.duration,
                      let ticks = Int32(exactly: (seconds * 1000).rounded(.down)) else { continue }
                var sample = FourthRuntime.StreamCheckpoint(id: identity, positionMilliseconds: ticks, repeatState: repeatState)
                if capturingControls {
                    sample.pan = audioChanges[.init(channel: channel, kind: .pan)]?.checkpoint(value: player.pan, at: now)
                    if let volume = audioChanges[.init(channel: channel, kind: .volume)], volume.change.delay > 0 {
                        sample.volume = volume.checkpoint(value: volume.baselineGain, at: now)
                    }
                }
                samples[channel] = sample
            }
            if samples.count == expected.count, await runtime.activeSaveStreams() == expected { return samples }
            guard clock.now < deadline else { throw ResourceError.rejected("ipad_save_stream_sample_unavailable") }
            // A short clip may stop before the delegate receipt reaches the runtime.
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func prepareCheckpointAudio(_ runtime: FourthRuntime) async {
        let changes = await runtime.takeAudioChanges()
        for (kind, controls): (ScriptMachine.SoundControlKind, [UInt64: ScriptMachine.SoundControlChange])
            in [(.volume, changes.volume), (.pan, changes.pan)] {
            for (channel, change) in controls {
                if change.delay == 0, change.duration == 0, let player = sounds[channel] {
                    let key = AudioControl(channel: channel, kind: kind)
                    audioChanges.removeValue(forKey: key)?.cancel()
                    let target = Float(min(256, max(kind == .volume ? 0 : -256, change.target))) / 256
                    if kind == .volume {
                        soundLevels[channel] = target
                        player.volume = target * soundGains[channel, default: 1]
                    } else {
                        player.pan = target
                    }
                    await runtime.finishAudioChange(change, channel: channel, kind: kind)
                } else {
                    applyAudioChange(change, channel: channel, kind: kind, runtime: runtime)
                }
            }
        }
    }

    private func applyAudioChange(_ change: ScriptMachine.SoundControlChange, channel: UInt64,
                                  kind: ScriptMachine.SoundControlKind, runtime: FourthRuntime) {
        let key = AudioControl(channel: channel, kind: kind)
        audioChanges[key]?.cancel()
        guard let player = sounds[channel] else {
            audioChanges[key] = nil
            return
        }
        let control = AudioChange(change, baselineGain: soundLevels[channel, default: 1])
        audioChanges[key] = control
        let issuedAt = control.issuedAt
        control.task = Task { [weak control] in
            let volume = kind == .volume
            let target = Float(min(256, max(volume ? 0 : -256, change.target))) / 256
            let clock = ContinuousClock()
            let delay = Int64(max(0, change.delay))
            let waitsBeforeRamp = change.savedVolumeRampTarget == nil
            do {
                let delayEnd = issuedAt.advanced(by: .milliseconds(delay))
                if waitsBeforeRamp && delay > 0 { try await clock.sleep(until: delayEnd) }
                guard !Task.isCancelled, let channel = sounds.first(where: { $0.value === player })?.key else { return }
                let initial = volume ? soundLevels[channel, default: 1] : player.pan
                while !Task.isCancelled, let activeChannel = sounds.first(where: { $0.value === player })?.key {
                    let elapsed = issuedAt.duration(to: clock.now) / .milliseconds(1)
                    control?.began = elapsed >= Double(delay)
                    let sample = change.sample(initial: initial, target: target, elapsedMilliseconds: elapsed)
                    let value = sample.value
                    if volume {
                        soundLevels[activeChannel] = value
                        player.volume = value * soundGains[activeChannel, default: 1]
                    } else {
                        player.pan = value
                    }
                    if sample.completed {
                        await runtime.finishAudioChange(change, channel: activeChannel, kind: kind)
                        if let control, let channel = sounds.first(where: { $0.value === player })?.key {
                            let key = AudioControl(channel: channel, kind: kind)
                            if audioChanges[key] === control { audioChanges[key] = nil }
                        }
                        return
                    }
                    try await Task.sleep(for: .milliseconds(16))
                }
            } catch is CancellationError {
                return
            } catch {
                return
            }
        }
    }

    private func presentStartup(_ initial: FourthRuntime.Frame, stage: FourthRuntime.StartupStage,
                                runtime: FourthRuntime) async throws {
        frame = initial
        startupStage = stage
        startupSkipRequested = false
        defer { startupStage = nil; startupSkipRequested = false }
        let skipCheck = CommandLine.arguments.contains("--ipad-startup-skip-check")
        let motionCheck = CommandLine.arguments.contains("--ipad-startup-motion-check")
        if skipCheck || motionCheck {
            print("ipad_startup_presented_stage=\(stage.rawValue) layers=\(initial.layers.count)")
            try captureCanvas(initial, filename: "canvas-startup-\(stage.rawValue).png")
        }
        let clock = ContinuousClock()
        let began = clock.now
        var previous = began
        var motionSamples = [1, 4, 7, 9]
        while !Task.isCancelled {
            try await Task.sleep(for: .milliseconds(33))
            let now = clock.now
            let ticks = Int32(min(1000, max(1, previous.duration(to: now) / .milliseconds(1))).rounded(.down))
            previous = now
            if skipCheck, began.duration(to: now) >= .milliseconds(700) {
                startupSkipRequested = true
            }
            guard let updated = try await runtime.advanceStartupStage(stage, ticks: ticks, skip: startupSkipRequested) else {
                if skipCheck || motionCheck {
                    print("ipad_startup_finished_stage=\(stage.rawValue) milliseconds=\(Int(began.duration(to: now) / .milliseconds(1)))")
                }
                return
            }
            frame = updated
            if motionCheck, stage == .titleLogo, let second = motionSamples.first,
               began.duration(to: now) >= .seconds(second) {
                motionSamples.removeFirst()
                try captureCanvas(updated, filename: "canvas-startup-title-\(second).png")
            }
        }
    }

    private func presentOpening(_ initial: FourthRuntime.Frame, wait: FourthRuntime.OpeningWait,
                                runtime: FourthRuntime) async throws {
        frame = initial
        let changes = await runtime.takeAudioChanges()
        for (channel, change) in changes.volume {
            applyAudioChange(change, channel: channel, kind: .volume, runtime: runtime)
        }
        for (channel, change) in changes.pan {
            applyAudioChange(change, channel: channel, kind: .pan, runtime: runtime)
        }
        let check = CommandLine.arguments.contains("--ipad-opening-transition-check")
        let index = openingCaptureIndex
        openingCaptureIndex += 1
        if check {
            print("ipad_opening_wait=\(wait.rawValue) index=\(index) layers=\(initial.layers.count)")
            try captureCanvas(initial, filename: "canvas-opening-\(index)-first.png")
        }
        let clock = ContinuousClock()
        let began = clock.now
        var previous = began
        var captureMidpoint = check
        while !Task.isCancelled {
            try await Task.sleep(for: .milliseconds(16))
            let now = clock.now
            let ticks = Int32(min(120, max(1, previous.duration(to: now) / .milliseconds(1))).rounded(.down))
            previous = now
            guard let updated = try await runtime.advanceOpening(wait, ticks: ticks) else { return }
            frame = updated
            if captureMidpoint, began.duration(to: now) >= .milliseconds(325) {
                captureMidpoint = false
                try captureCanvas(updated, filename: "canvas-opening-\(index)-later.png")
            }
        }
    }

    private func requestStopDuringTextReveal() {
        guard frame?.dialogueAuto == true || frame?.dialogueSkip == true else { return }
        textRevealStopModeRequested = true
    }

    private func presentDialogueText(_ presentation: FourthRuntime.TextPresentation, runtime: FourthRuntime) async throws {
        var current = presentation.frame
        let preceding = Dictionary(uniqueKeysWithValues: current.messages.compactMap { message in
            message.handle.map { ($0, message.text) }
        })
        let changedHandles = Set(presentation.messages.compactMap(\.handle))
        let untouched = current.messages.filter { message in
            message.handle.map { !changedHandles.contains($0) } ?? true
        }
        let segments = presentation.messages.map { message in
            let previous = message.handle.flatMap { preceding[$0] } ?? ""
            let prefixLength = message.text.hasPrefix(previous) ? previous.count : 0
            return (message, prefixLength, message.text.count)
        }
        let count = segments.reduce(0) { $0 + $1.2 - $1.1 }
        guard count > 0 else {
            try await runtime.completeTextPresentation()
            return
        }
        textRevealInProgress = true
        textRevealCanSkip = presentation.canCompleteWithTap
        textRevealSkipRequested = presentation.canCompleteWithTap &&
            CommandLine.arguments.contains("--ipad-first-choice-check")
        defer {
            textRevealInProgress = false
            textRevealCanSkip = false
            textRevealSkipRequested = false
            textRevealStopModeRequested = false
        }
        let changes = await runtime.takeAudioChanges()
        for (channel, change) in changes.volume {
            applyAudioChange(change, channel: channel, kind: .volume, runtime: runtime)
        }
        for (channel, change) in changes.pan {
            applyAudioChange(change, channel: channel, kind: .pan, runtime: runtime)
        }
        let check = CommandLine.arguments.contains("--ipad-text-reveal-check") && textRevealCheckStep == 0
        let defaultCheck = CommandLine.arguments.contains("--ipad-text-reveal-default-check") && textRevealCheckStep == 0
        let clock = ContinuousClock()
        let started = clock.now
        while !Task.isCancelled {
            let elapsed = started.duration(to: clock.now) / .milliseconds(1)
            let shown = min(count, Int(elapsed / Double(presentation.millisecondsPerStep)))
            var remaining = shown
            current.messages = untouched + segments.compactMap { segment in
                let revealed = min(remaining, segment.2 - segment.1)
                remaining -= revealed
                guard revealed + segment.1 > 0 else { return nil }
                return .init(text: String(segment.0.text.prefix(revealed + segment.1)), bounds: segment.0.bounds,
                             size: segment.0.size, colorARGB: segment.0.colorARGB, handle: segment.0.handle,
                             positionsDialogueCursor: segment.0.positionsDialogueCursor)
            }
            frame = current
            if check, shown > 0, shown < count, textRevealCanSkip {
                print("ipad_text_reveal_speed=\(presentation.millisecondsPerStep) partial=\(shown) total=\(count)")
                textRevealCheckLine = current.messages.map(\.text)
                textRevealCheckStep = 1
                textRevealSkipRequested = true
            }
            if defaultCheck, shown == count {
                textRevealCheckStep = 1
                print("ipad_text_reveal_default_speed=\(presentation.millisecondsPerStep) elapsed_ms=\(Int(elapsed)) total=\(count)")
            }
            if textRevealStopModeRequested {
                textRevealStopModeRequested = false
                await runtime.stopDialogueMode()
            }
            if textRevealSkipRequested || shown == count { break }
            try await Task.sleep(for: .milliseconds(16))
        }
        try Task.checkCancellation()
        try await runtime.completeTextPresentation()
    }

    private func activatePlaybackAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        if session.category != .playback { try session.setCategory(.playback) }
        try session.setActive(true)
    }

    private func drive() async throws {
        guard let runtime else { return }
        while !Task.isCancelled {
            switch try await runtime.next() {
            case .sceneVideoWait(let initial):
                frame = initial
                let changes = await runtime.takeAudioChanges()
                for (channel, change) in changes.volume {
                    applyAudioChange(change, channel: channel, kind: .volume, runtime: runtime)
                }
                for (channel, change) in changes.pan {
                    applyAudioChange(change, channel: channel, kind: .pan, runtime: runtime)
                }
                let clock = ContinuousClock()
                var previous = clock.now
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(33))
                    let now = clock.now
                    let ticks = Int32(min(120, max(1, previous.duration(to: now) / .milliseconds(1))).rounded(.down))
                    previous = now
                    guard let updated = try await runtime.advanceSceneVideoWait(ticks: ticks) else { break }
                    frame = updated
                }
            case .textPresentation(let presentation):
                try await presentDialogueText(presentation, runtime: runtime)
            case .opening(let initial, let wait):
                try await presentOpening(initial, wait: wait, runtime: runtime)
            case .logScroll(let initial):
                frame = initial
                while !Task.isCancelled {
                    try await Task.sleep(for: .milliseconds(16))
                    guard let updated = try await runtime.advanceDialogueLogScroll(ticks: 16) else { break }
                    frame = updated
                }
            case .startup(let initial, let stage):
                try await presentStartup(initial, stage: stage, runtime: runtime)
            case .temporaryLogCheckpoint:
                do {
                    await prepareCheckpointAudio(runtime)
                    let samples = try await liveStreamSamples(from: runtime)
                    try await runtime.captureLogCheckpoint(samples)
                    if CommandLine.arguments.contains("--ipad-log-jump-check") { print("ipad_log_checkpoint_captured=1") }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try await runtime.rejectLogCheckpoint(error)
                    if CommandLine.arguments.contains("--ipad-log-jump-check") { print("ipad_log_checkpoint_capture_issue=\(error)") }
                }
            case .primarySave(let kind, let snapshot):
                let thumbnail: Data
                let samples: [UInt64: FourthRuntime.StreamCheckpoint]
                do {
                    if let snapshot {
                        thumbnail = try await primarySaveThumbnail(snapshot)
                    } else {
                        thumbnail = Data()
                    }
                    await prepareCheckpointAudio(runtime)
                    samples = try await liveStreamSamples(from: runtime, capturingControls: true)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try await runtime.rejectPrimarySave(error)
                    reportPrimarySaveIssue(String(describing: error), kind: kind)
                    continue
                }
                let saveIssue = try await runtime.completePrimarySave(samples, thumbnail: thumbnail)
                reportPrimarySaveIssue(saveIssue, kind: kind)
            case .capture(let snapshot):
                let renderer = ImageRenderer(content: gameCanvas(snapshot, scale: 1)
                    .frame(width: 1280, height: 720).background(.black))
                renderer.scale = 1
                guard let data = renderer.uiImage?.pngData() else {
                    throw ResourceError.rejected("game_thread_capture_image_unavailable")
                }
                try await runtime.supplyCapture(data)
            case .frame(let result):
                if !result.isDialogueLog, frame?.isDialogueLog == true {
                    logVoicePlayer?.stop()
                    logVoicePlayer = nil
                    logVoiceCompletion = nil
                }
                if !result.memoryReplaying, frame?.memoryReplaying == true { memoryMenuSounds.removeAll() }
                frame = result
                if result.titleReady && titleMenuSounds == nil { titleMenuSounds = snapshotMenuSounds() }
                for channel in Set(sounds.keys).subtracting(result.activeSoundChannels) {
                    stopSound(on: channel)
                    soundLevels.removeValue(forKey: channel)
                    soundGains.removeValue(forKey: channel)
                    for kind: ScriptMachine.SoundControlKind in [.volume, .pan] {
                        audioChanges.removeValue(forKey: AudioControl(channel: channel, kind: kind))?.cancel()
                    }
                }
                soundGains = try await runtime.currentSoundCategoryGains().mapValues { Float($0) / 256 }
                for (channel, value) in result.soundVolumes {
                    soundLevels[channel] = Float(min(256, max(0, value))) / 256
                }
                for (channel, player) in sounds {
                    player.volume = soundLevels[channel, default: 1] * soundGains[channel, default: 1]
                }
                for (channel, value) in result.soundPans {
                    sounds[channel]?.pan = Float(min(256, max(-256, value))) / 256
                }
                let changes = await runtime.takeAudioChanges()
                for (channel, change) in changes.volume {
                    applyAudioChange(change, channel: channel, kind: .volume, runtime: runtime)
                }
                for (channel, change) in changes.pan {
                    applyAudioChange(change, channel: channel, kind: .pan, runtime: runtime)
                }
                print("ipad_fourth_frame title=\(result.titleReady) phase=\(result.phase) layers=\(result.layers.count) messages=\(result.messages.count) buttons=\(result.buttons.count) steps=\(result.steps) choices=\(result.choices.count)")
                if CommandLine.arguments.contains("--ipad-canvas-check"),
                   !CommandLine.arguments.contains("--ipad-gallery-cg-check"),
                   !CommandLine.arguments.contains("--ipad-gallery-memory-check"),
                   result.titleReady || !result.messages.isEmpty || !result.buttons.isEmpty {
                    let filename: String
                    if let page = result.selectedSavePage, CommandLine.arguments.contains("--ipad-window-save-check") {
                        filename = "canvas-save-page-\(page + 1).png"
                    } else if CommandLine.arguments.contains("--ipad-save-resume-check"), !result.titleReady {
                        filename = "canvas-resume-step-\(windowSaveCheckStep).png"
                    } else {
                        filename = result.titleReady ? "canvas-title.png" :
                            (result.messages.isEmpty ? "canvas-menu.png" : "canvas-dialogue.png")
                    }
                    try captureCanvas(result, filename: filename)
                }
                if let bar = result.bars.first(where: { $0.callbackName == "@@!textspeed" }) {
                    if CommandLine.arguments.contains("--ipad-config-reopen-check") {
                        print("ipad_configuration_reopened_text_speed=\(bar.value)")
                    } else if CommandLine.arguments.contains("--ipad-config-persist-check") {
                        if let before = checkedTextSpeed {
                            if let back = result.buttons.first(where: { $0.label == "返回" }) {
                                print("ipad_configuration_text_speed before=\(before) after=\(bar.value)")
                                try await runtime.input(button: back)
                                continue
                            }
                        } else {
                            checkedTextSpeed = bar.value
                            try await runtime.changeBar(bar.handle, fraction: bar.value == 0 ? 1 : 0)
                            continue
                        }
                    }
                }
                if startupCheckRan, let bar = result.bars.first(where: { $0.callbackName == "@@!textspeed" }),
                   CommandLine.arguments.contains("--ipad-config-bar-check") {
                    if let before = checkedTextSpeed {
                        print("ipad_config_bar_check before=\(before) after=\(bar.value) visible=\(result.bars.count)")
                    } else {
                        checkedTextSpeed = bar.value
                        try await runtime.changeBar(bar.handle, fraction: bar.value == 0 ? 1 : 0)
                        continue
                    }
                }
                if result.titleReady, !startupCheckRan,
                   let option = CommandLine.arguments.first(where: { $0.hasPrefix("--ipad-title-button=") }),
                   let index = Int32(option.dropFirst("--ipad-title-button=".count)),
                   let button = result.buttons.first(where: { $0.action == .script(array: "Button", index: index) }) {
                    startupCheckRan = true
                    try await runtime.input(button: button)
                    continue
                }
                if result.titleReady, !startupCheckRan, CommandLine.arguments.contains("--ipad-fourth-smoke") {
                    startupCheckRan = true
                    try await runtime.input()
                    continue
                }
                if CommandLine.arguments.contains("--ipad-text-reveal-check"), !result.messages.isEmpty {
                    if textRevealCheckStep == 1 {
                        let full = result.messages.map(\.text)
                        print("ipad_text_reveal_completed_before_advance=\(full != textRevealCheckLine)")
                        textRevealCheckLine = full
                        textRevealCheckStep = 2
                        try await runtime.input()
                        continue
                    }
                    if textRevealCheckStep == 2 {
                        textRevealCheckStep = 3
                        print("ipad_text_reveal_next_dialogue=\(result.messages.map(\.text) != textRevealCheckLine)")
                    }
                }
                if CommandLine.arguments.contains("--ipad-dialogue-log-check"), !result.titleReady {
                    if logCheckStep == 0, result.canOpenDialogueLog, !result.messages.isEmpty {
                        if openingCheckSteps < 14 {
                            openingCheckSteps += 1
                            try await Task.sleep(for: .milliseconds(250))
                            try await runtime.input()
                        } else {
                            logCheckOrigin = result.messages.map(\.text).joined(separator: "\n")
                            logCheckStep = 1
                            try await runtime.openDialogueLog()
                        }
                        continue
                    }
                    if logCheckStep == 1, result.isDialogueLog {
                        logCheckInitial = result.messages.map(\.bounds)
                        print("ipad_dialogue_log_open messages=\(logCheckInitial.count)")
                        if CommandLine.arguments.contains("--ipad-log-jump-check"),
                           let jump = result.buttons.filter({ $0.label == "回到这条对白" })
                            .min(by: { $0.bounds.minY < $1.bounds.minY }) {
                            logCheckStep = 6
                            try await runtime.input(button: jump)
                            continue
                        }
                        if CommandLine.arguments.contains("--ipad-log-voice-check"),
                           let voice = result.buttons.first(where: { $0.label == "重播语音" }) {
                            logCheckStep = 5
                            try await runtime.input(button: voice)
                            continue
                        }
                        if let bar = result.logScrollbar, !bar.locked, bar.maximum > 0 {
                            logCheckStep = 2
                            let endpoint = bar.value > bar.maximum / 2 ? bar.y :
                                bar.y + ScriptMachine.DialogueLogScrollbar.trackHeight
                            try await runtime.scrollDialogueLog(to: CGFloat(endpoint))
                            continue
                        }
                    }
                    if logCheckStep == 6, let yes = result.buttons.first(where: { $0.action == .confirm(true) }) {
                        logCheckStep = 7
                        try await runtime.input(button: yes)
                        continue
                    }
                    if logCheckStep == 7, !result.isDialogueLog, !result.messages.isEmpty {
                        let text = result.messages.map(\.text).joined(separator: "\n")
                        print("ipad_dialogue_log_jump_moved=\(text != logCheckOrigin)")
                        logCheckOrigin = text
                        logCheckStep = 8
                        logJumpFollowupClicks = 1
                        try await runtime.input()
                        continue
                    }
                    if logCheckStep == 8, !result.isDialogueLog, !result.messages.isEmpty {
                        let changed = result.messages.map(\.text).joined(separator: "\n") != logCheckOrigin
                        if !changed, logJumpFollowupClicks < 4 {
                            logJumpFollowupClicks += 1
                            try await runtime.input()
                            continue
                        }
                        print("ipad_dialogue_log_jump_continued=\(changed) clicks=\(logJumpFollowupClicks)")
                        logCheckStep = 9
                    }
                    if logCheckStep == 5, result.isDialogueLog,
                       let back = result.buttons.first(where: { $0.label == "返回" }) {
                        logCheckStep = 3
                        try await runtime.input(button: back)
                        continue
                    }
                    if logCheckStep == 2, result.isDialogueLog,
                       let back = result.buttons.first(where: { $0.label == "返回" }) {
                        print("ipad_dialogue_log_scroll_changed=\(result.messages.map(\.bounds) != logCheckInitial)")
                        logCheckStep = 3
                        try await runtime.input(button: back)
                        continue
                    }
                    if logCheckStep == 3, !result.isDialogueLog {
                        logCheckStep = 4
                        print("ipad_dialogue_log_return_same_line=\(logCheckOrigin == result.messages.map(\.text).joined(separator: "\n"))")
                        if CommandLine.arguments.contains("--ipad-log-voice-check") {
                            print("ipad_dialogue_log_voice_released=\(logVoicePlayer == nil)")
                        }
                    }
                }
                if CommandLine.arguments.contains("--ipad-title-return-check") {
                    switch titleReturnCheckStep {
                    case 0 where result.canReturnToTitle && !result.messages.isEmpty:
                        titleReturnCheckText = result.messages.first?.text
                        titleReturnCheckStep = 1
                        try await runtime.requestTitleReturn()
                        continue
                    case 0 where !result.messages.isEmpty:
                        print("ipad_title_return_offer=false")
                    case 1, 3:
                        let accept = titleReturnCheckStep == 3
                        if let button = result.buttons.first(where: { $0.action == .confirm(accept) }) {
                            titleReturnCheckStep += 1
                            try await dispatchInput(to: runtime, button: button)
                            continue
                        }
                    case 2 where result.canReturnToTitle:
                        print("ipad_title_return_cancel_same_line=\(result.messages.first?.text == titleReturnCheckText)")
                        titleReturnCheckStep = 3
                        try await runtime.requestTitleReturn()
                        continue
                    case 4 where result.titleReady:
                        print("ipad_title_return_menu_ready=1")
                        titleReturnCheckStep = 5
                        try await runtime.input()
                        continue
                    case 5 where !result.messages.isEmpty:
                        titleReturnCheckStep = 6
                        print("ipad_title_return_started_again=\(result.messages.first?.text == titleReturnCheckText)")
                    default: break
                    }
                }
                if CommandLine.arguments.contains("--ipad-gallery-memory-check") {
                    let targets = ["相册", "回想", "缩略图 1"]
                    if galleryCheckStep < targets.count,
                       let button = result.buttons.first(where: { $0.label == targets[galleryCheckStep] }) {
                        if galleryCheckStep == 2 { memoryCheckPage = result.galleryThumbnailDigest }
                        galleryCheckStep += 1
                        try await dispatchInput(to: runtime, button: button)
                        continue
                    }
                    if galleryCheckStep == 3, memoryCheckClicks >= 2, result.memoryReplaying,
                       !memoryAbortVerified, CommandLine.arguments.contains("--ipad-gallery-memory-exit-check") {
                        galleryCheckStep = 5
                        try await restoreMemoryMenu(using: runtime)
                        continue
                    }
                    if galleryCheckStep == 5, !result.memoryReplaying {
                        galleryCheckStep = 6
                        let samePage = memoryCheckPage != nil && memoryCheckPage == result.galleryThumbnailDigest
                        print("ipad_memory_exit_same_page=\(samePage)")
                        if samePage, let replay = result.buttons.first(where: { $0.label == "缩略图 1" }) {
                            memoryAbortVerified = true
                            memoryCheckClicks = 0
                            galleryCheckStep = 3
                            try await dispatchInput(to: runtime, button: replay)
                            continue
                        }
                    }
                    if galleryCheckStep == 3, let location = result.sceneLocation {
                        if location.sourceFile.hasSuffix("/script/memorymode/main.s"), location.lineNumber == 16,
                           memoryCheckClicks > 0 {
                            galleryCheckStep = 4
                            print("ipad_memory_natural_return clicks=\(memoryCheckClicks) same_page=\(memoryCheckPage != nil && memoryCheckPage == result.galleryThumbnailDigest)")
                        } else if !result.messages.isEmpty, result.choices.isEmpty, memoryCheckClicks < 300 {
                            if memoryCheckClicks == 0 { print("ipad_memory_dialogue_presented=1") }
                            memoryCheckClicks += 1
                            try await runtime.input()
                            continue
                        }
                    }
                }
                if CommandLine.arguments.contains("--ipad-gallery-cg-check") {
                    let scene = result.sceneLocation.map { "\($0.sourceFile):\($0.lineNumber)" } ?? "-"
                    print("ipad_cg_check step=\(galleryCheckStep) scene=\(scene) buttons=\(result.buttons.count)")
                    let actions = ["相册", "CG 鉴赏", "鉴赏页 2", "鉴赏页 1", "缩略图 1",
                                   "下一张", "上一张", "缩放", "", "返回缩略图"]
                    if galleryCheckStep == 2 { albumCheckFirstPage = result.galleryThumbnailDigest }
                    if galleryCheckStep == 3 {
                        print("ipad_cg_page_changed=\(result.galleryThumbnailDigest != nil && result.galleryThumbnailDigest != albumCheckFirstPage)")
                    }
                    if galleryCheckStep == 4 {
                        print("ipad_cg_page_returned=\(result.galleryThumbnailDigest != nil && result.galleryThumbnailDigest == albumCheckFirstPage)")
                    }
                    if galleryCheckStep == 5 {
                        albumCheckFirst = result.viewerImage
                        let onlyViewerControls = result.buttons.count == 4 && result.buttons.allSatisfy {
                            if case .script(let array, _) = $0.action { return array == "viewbutton" }
                            return false
                        }
                        print("ipad_cg_viewer_isolated=\(onlyViewerControls)")
                    }
                    if galleryCheckStep == 6, let first = albumCheckFirst, let current = result.viewerImage {
                        print("ipad_cg_next_changed=\(first.digest != current.digest)")
                    }
                    if galleryCheckStep == 7, let first = albumCheckFirst, let current = result.viewerImage {
                        print("ipad_cg_previous_returned=\(first.digest == current.digest)")
                    }
                    if galleryCheckStep == 8, let first = albumCheckFirst, let current = result.viewerImage {
                        galleryCheckStep = 9
                        albumCheckCentered = current.bounds
                        print("ipad_cg_zoom_applied=\(current.bounds.width > first.bounds.width)")
                        try await runtime.albumPointer(CGPoint(x: 1000, y: 240), click: false)
                        continue
                    }
                    if galleryCheckStep == 9, let centered = albumCheckCentered, let current = result.viewerImage {
                        print("ipad_cg_pan_moved=\(current.bounds.origin != centered.origin)")
                    }
                    if galleryCheckStep == 10 {
                        print("ipad_cg_back_to_grid=\(result.viewerImage == nil && result.buttons.contains { $0.label == "缩略图 1" })")
                    }
                    if galleryCheckStep < actions.count,
                       let button = result.buttons.first(where: { $0.label == actions[galleryCheckStep] }) {
                        galleryCheckStep += 1
                        try await runtime.input(button: button)
                        continue
                    }
                }
                if CommandLine.arguments.contains("--ipad-gallery-check"),
                   !CommandLine.arguments.contains("--ipad-gallery-cg-check"),
                   !CommandLine.arguments.contains("--ipad-gallery-memory-check") {
                    let scene = result.sceneLocation.map { "\($0.sourceFile):\($0.lineNumber)" } ?? "-"
                    print("ipad_gallery_frame_scene=\(scene) step=\(galleryCheckStep)")
                    let targets = ["相册", "CG 鉴赏", "返回", "回想", "返回", "音乐鉴赏"]
                    if galleryCheckStep == 1 {
                        print("ipad_gallery_menu cg=\(result.buttons.contains { $0.label == "CG 鉴赏" }) memory=\(result.buttons.contains { $0.label == "回想" }) music=\(result.buttons.contains { $0.label == "音乐鉴赏" })")
                    }
                    if galleryCheckStep < targets.count,
                       let button = result.buttons.first(where: { $0.label == targets[galleryCheckStep] }) {
                        print("ipad_gallery_select_step=\(galleryCheckStep) buttons=\(result.buttons.count)")
                        galleryCheckStep += 1
                        try await runtime.input(button: button)
                        continue
                    }
                    if galleryCheckStep == targets.count {
                        let rows = result.buttons.filter {
                            if case .script(let array, _) = $0.action { return array == "soundbutton" }
                            return false
                        }
                        print("ipad_gallery_music_frame layers=\(result.layers.count) buttons=\(result.buttons.count) tracks=\(rows.count)")
                        if CommandLine.arguments.contains("--ipad-gallery-music-check"), let first = rows.first {
                            galleryCheckStep += 1
                            try await runtime.input(button: first)
                            continue
                        }
                    }
                    if CommandLine.arguments.contains("--ipad-gallery-music-check"),
                       galleryCheckStep == 7, result.musicClock,
                       let seek = result.bars.first(where: { $0.callbackName == "@@!seek" && !$0.locked }) {
                        galleryCheckStep = 8
                        try await runtime.changeBar(seek.handle, fraction: 0.5)
                        continue
                    }
                    if galleryCheckStep == 8, result.musicClock {
                        galleryCheckStep = 9
                        print("ipad_gallery_music_playback_wait=1")
                    }
                }
                if CommandLine.arguments.contains("--ipad-gallery-controls-check"), result.musicClock {
                    let control: FourthRuntime.Frame.ButtonTarget?
                    switch galleryCheckStep {
                    case 9:
                        if let bar = result.bars.first(where: { $0.callbackName == "@@!volume" }) {
                            galleryCheckStep = 10
                            try await runtime.changeBar(bar.handle, fraction: 0.5)
                            continue
                        }
                        control = nil
                    case 10:
                        let gain = soundGains.first { ScriptMachine.streamSaveChannelIndex($0.key) == 0 }?.value ?? -1
                        print("ipad_gallery_volume_host_gain=\(gain)")
                        control = result.buttons.first { $0.label == "播放或暂停" }
                    case 11:
                        try await Task.sleep(for: .milliseconds(350))
                        let volume = sounds.first { ScriptMachine.streamSaveChannelIndex($0.key) == 0 }?.value.volume ?? -1
                        print("ipad_gallery_paused_volume=\(volume)")
                        control = result.buttons.first { $0.label == "播放或暂停" }
                    case 12:
                        try await Task.sleep(for: .milliseconds(350))
                        let volume = sounds.first { ScriptMachine.streamSaveChannelIndex($0.key) == 0 }?.value.volume ?? -1
                        print("ipad_gallery_resumed_volume=\(volume)")
                        control = result.buttons.first { $0.label == "下一首" }
                    case 13:
                        print("ipad_gallery_next_changed_track=\(galleryProbeTrack != galleryProbeFirstTrack)")
                        control = result.buttons.first { $0.label == "上一首" }
                    case 14:
                        print("ipad_gallery_previous_restored_track=\(galleryProbeTrack == galleryProbeFirstTrack)")
                        control = result.buttons.first { $0.label == "循环" }
                        galleryProbeLoop = control?.checked
                    case 15:
                        let check = result.buttons.first { $0.label == "循环" }?.checked
                        print("ipad_gallery_loop_changed=\(check != nil && check != galleryProbeLoop)")
                        galleryCheckStep = 16
                        if check == true,
                           let seek = result.bars.first(where: { $0.callbackName == "@@!seek" && !$0.locked }) {
                            galleryProbeLoopTrack = galleryProbeTrack
                            try await runtime.changeBar(seek.handle, fraction: 0.99)
                            continue
                        }
                        control = nil
                    case 17:
                        control = result.buttons.first { $0.label == "循环" && $0.checked == true }
                    case 18:
                        if result.buttons.contains(where: { $0.label == "循环" && $0.checked == false }),
                           let seek = result.bars.first(where: { $0.callbackName == "@@!seek" && !$0.locked }) {
                            galleryProbeLoopTrack = galleryProbeTrack
                            galleryCheckStep = 19
                            try await runtime.changeBar(seek.handle, fraction: 0.99)
                            continue
                        }
                        control = nil
                    default: control = nil
                    }
                    if let control {
                        galleryCheckStep += 1
                        try await runtime.input(button: control)
                        continue
                    }
                }
                if CommandLine.arguments.contains("--ipad-skip-all-check") {
                    let next: FourthRuntime.Frame.ButtonTarget?
                    switch dialogueCheckStep {
                    case 0:
                        next = result.buttons.first { $0.action == .script(array: "textskipbutton", index: 0) }
                    case 1:
                        next = result.buttons.first { $0.label == "返回" }
                    case 2 where result.titleReady:
                        next = result.buttons.first { $0.label == "开始游戏" }
                    case 3 where !result.messages.isEmpty:
                        dialogueCheckText = result.messages.first?.text
                        next = result.buttons.first { $0.label == "快进" }
                    case 4 where result.dialogueSkip && !result.messages.isEmpty &&
                            result.messages.first?.text != dialogueCheckText:
                        print("ipad_dialogue_skip_all_advanced=1 button_visible=\(result.buttons.contains { $0.label == "快进" })")
                        dialogueCheckStep = 5
                        await runtime.stopDialogueMode()
                        continue
                    default:
                        next = nil
                    }
                    if let next {
                        dialogueCheckStep += 1
                        try await runtime.input(button: next)
                        continue
                    }
                }
                if CommandLine.arguments.contains("--ipad-skip-read-check") {
                    if dialogueCheckStep == 0, let current = result.messages.first?.text,
                       let button = result.buttons.first(where: { $0.label == "快进" }) {
                        dialogueCheckStep = 1
                        dialogueCheckText = current
                        print("ipad_dialogue_skip_read_offer=1")
                        try await runtime.input(button: button)
                        continue
                    }
                    if dialogueCheckStep == 1, let current = result.messages.first?.text,
                       current != dialogueCheckText {
                        dialogueCheckStep = 2
                        let visible = result.buttons.contains { $0.label == "快进" }
                        print("ipad_dialogue_skip_unread_stopped=\(!result.dialogueSkip) button_visible=\(visible)")
                    }
                }
                if CommandLine.arguments.contains("--ipad-dialogue-controls-check") {
                    let current = result.messages.first?.text
                    if dialogueCheckStep == 0, let current,
                       let button = result.buttons.first(where: { $0.action == .windowView }) {
                        dialogueCheckText = current
                        dialogueCheckStep = 1
                        if CommandLine.arguments.contains("--ipad-cursor-motion-check") {
                            try captureCanvas(result, filename: "canvas-cursor-normal.png")
                            try await Task.sleep(for: .milliseconds(137))
                            try captureCanvas(result, filename: "canvas-cursor-rotated.png")
                        }
                        try await runtime.input(button: button)
                        continue
                    }
                    if dialogueCheckStep == 1 && result.dialogueHidden {
                        print("ipad_dialogue_hidden=\(result.messages.isEmpty)")
                        dialogueCheckStep = 2
                        try await runtime.input()
                        continue
                    }
                    if dialogueCheckStep == 2, current == dialogueCheckText,
                       let button = result.buttons.first(where: { $0.label == "自动模式" }) {
                        print("ipad_dialogue_restored_same_line=1")
                        dialogueCheckStep = 3
                        try await runtime.input(button: button)
                        continue
                    }
                    if dialogueCheckStep == 3, result.dialogueAuto, let current, current != dialogueCheckText {
                        print("ipad_dialogue_auto_advanced=1")
                        if CommandLine.arguments.contains("--ipad-cursor-motion-check") {
                            try captureCanvas(result, filename: "canvas-cursor-auto.png")
                        }
                        dialogueCheckStep = 4
                        await runtime.stopDialogueMode()
                        continue
                    }
                    if dialogueCheckStep == 4, !result.dialogueAuto {
                        dialogueCheckStep = 5
                        print("ipad_dialogue_auto_stopped=1")
                    }
                }
                if CommandLine.arguments.contains("--ipad-save-delete-check"), !result.titleReady {
                    let deleting = result.buttons.first(where: { $0.label == "删除存档槽 1" })
                    let reading = result.buttons.contains(where: { $0.label == "读取存档槽 1" })
                    let next: FourthRuntime.Frame.ButtonTarget?
                    switch windowSaveCheckStep {
                    case 0:
                        next = deleting
                        if deleting == nil && !reading && result.selectedSavePage == 0 {
                            print("ipad_save_delete_reopened_empty=1")
                        }
                    case 1:
                        next = result.buttons.first(where: { $0.action == .confirm(false) })
                    case 2 where reading:
                        print("ipad_save_delete_cancel_preserved=1")
                        next = deleting
                    case 3:
                        next = result.buttons.first(where: { $0.action == .confirm(true) })
                    case 4 where result.selectedSavePage == 0:
                        print("ipad_save_delete_confirmed_absent=\(deleting == nil && !reading)")
                        next = nil
                    default:
                        next = nil
                    }
                    if let next {
                        windowSaveCheckStep += 1
                        try await runtime.input(button: next)
                        continue
                    }
                }
                if CommandLine.arguments.contains("--ipad-save-resume-check") {
                    if windowSaveCheckStep == 0,
                       let button = result.buttons.first(where: { $0.label == "读取存档槽 1" }) {
                        windowSaveCheckStep = 1
                        try await runtime.input(button: button)
                        continue
                    }
                    if windowSaveCheckStep == 1,
                       let button = result.buttons.first(where: { $0.action == .confirm(true) }) {
                        windowSaveCheckStep = 2
                        try await runtime.input(button: button)
                        continue
                    }
                    if windowSaveCheckStep == 3, !result.messages.isEmpty {
                        windowSaveCheckStep = 4
                        let digest = sha256(Data(result.messages.map(\.text).joined(separator: "\n").utf8))
                        print("ipad_save_resume_wait=1 text_sha256=\(digest)")
                        try await runtime.input()
                        continue
                    }
                    if windowSaveCheckStep == 4 {
                        windowSaveCheckStep = 5
                        let digest = sha256(Data(result.messages.map(\.text).joined(separator: "\n").utf8))
                        print("ipad_save_resume_advanced=\(!result.messages.isEmpty) text_sha256=\(digest)")
                    }
                }
                if CommandLine.arguments.contains("--ipad-save-write-check") {
                    if windowSaveCheckStep == 0, !result.messages.isEmpty,
                       (!innSaveCheck || openingCheckSteps >= 35),
                       let button = result.buttons.first(where: { $0.action == .windowSave }) {
                        windowSaveCheckStep = 1
                        if !CommandLine.arguments.contains("--ipad-inn-save-timing-check") {
                            try await Task.sleep(for: .milliseconds(2300))
                        }
                        try await dispatchInput(to: runtime, button: button)
                        continue
                    }
                    if windowSaveCheckStep == 1,
                       let button = result.buttons.first(where: { $0.label == "保存存档槽 1" }) {
                        windowSaveCheckStep = 2
                        try await dispatchInput(to: runtime, button: button)
                        continue
                    }
                    if windowSaveCheckStep == 2,
                       let confirm = result.buttons.first(where: { $0.action == .confirm(true) }) {
                        windowSaveCheckStep = 3
                        try await dispatchInput(to: runtime, button: confirm)
                        continue
                    }
                }
                if CommandLine.arguments.contains("--ipad-last-load-page-check"), let page = result.selectedSavePage {
                    if page == 0, let button = result.buttons.first(where: {
                        $0.action == .systemMenu(page: 14, cancel: false)
                    }) {
                        print("ipad_last_load_page_bounds=\(button.bounds)")
                        try await runtime.input(button: button)
                        continue
                    }
                    if page == 14 {
                        try captureCanvas(result, filename: "canvas-load-page-15.png")
                        print("ipad_last_load_page_selected=15")
                    }
                }
                if CommandLine.arguments.contains("--ipad-window-save-check") {
                    let nextAction: FourthRuntime.Frame.ButtonTarget.Action?
                    switch windowSaveCheckStep {
                    case 0 where !result.messages.isEmpty:
                        nextAction = .windowSave
                    case 1 where result.selectedSavePage == 0:
                        nextAction = .systemMenu(page: 1, cancel: false)
                    case 2 where result.selectedSavePage == 1:
                        print("ipad_window_save_check selected_page=2")
                        nextAction = .systemMenu(page: nil, cancel: true)
                    case 3 where result.buttons.contains(where: { $0.action == .windowSave }):
                        windowSaveCheckStep += 1
                        print("ipad_window_save_check returned_to_dialogue=1")
                        nextAction = nil
                    default: nextAction = nil
                    }
                    if let nextAction, let button = result.buttons.first(where: { $0.action == nextAction }) {
                        windowSaveCheckStep += 1
                        try await runtime.input(button: button)
                        continue
                    }
                }
                if CommandLine.arguments.contains("--ipad-first-choice-check") {
                    if firstChoiceCheckStep == 0, !result.choices.isEmpty {
                        guard let choice = result.choices.first(where: { $0.id == Self.firstChoiceOption }) else {
                            throw ResourceError.rejected("ipad_first_choice_option_unavailable")
                        }
                        firstChoiceCheckStep = 1
                        firstChoicePrecedingText = result.messages.map(\.text)
                        print("ipad_first_choice_visible count=\(result.choices.count) artwork=\(result.choices.filter { $0.image != nil }.count)")
                        try captureCanvas(result, filename: "canvas-first-choice.png")
                        try await runtime.input(choice: choice.id)
                        continue
                    }
                    if firstChoiceCheckStep == 1, result.choices.isEmpty,
                       !result.messages.isEmpty, result.messages.map(\.text) != firstChoicePrecedingText {
                        firstChoiceCheckStep = 2
                        print("ipad_first_choice_continued=1")
                        if Self.secondChoiceOption == nil,
                           !CommandLine.arguments.contains("--ipad-first-choice-continue") { return }
                    }
                    if firstChoiceCheckStep == 2, let option = Self.secondChoiceOption {
                        if !secondChoiceAwaitingDialogue, !result.choices.isEmpty {
                            guard let choice = result.choices.first(where: { $0.id == option }) else {
                                throw ResourceError.rejected("ipad_second_choice_option_unavailable")
                            }
                            secondChoiceAwaitingDialogue = true
                            firstChoicePrecedingText = result.messages.map(\.text)
                            print("ipad_second_choice_visible count=\(result.choices.count) artwork=\(result.choices.filter { $0.image != nil }.count)")
                            try captureCanvas(result, filename: "canvas-second-choice.png")
                            try await runtime.input(choice: choice.id)
                            continue
                        }
                        if secondChoiceAwaitingDialogue, result.choices.isEmpty, !result.messages.isEmpty,
                           result.messages.map(\.text) != firstChoicePrecedingText {
                            firstChoiceCheckStep = 3
                            print("ipad_second_choice_continued=1")
                            if !CommandLine.arguments.contains("--ipad-second-choice-continue") { return }
                        }
                    }
                }
                if Self.openingCheckLimit > 0, !result.choices.isEmpty {
                    print("ipad_opening_choice_count=\(result.choices.count) dialogues=\(openingCheckSteps)")
                }
                if Self.openingCheckLimit > 0, !result.titleReady, !result.messages.isEmpty,
                   result.choices.isEmpty, result.phase == "waitingForEvent" {
                    if openingCheckSteps >= Self.openingCheckLimit - 1 {
                        print("ipad_opening_dialogue_checks=\(openingCheckSteps + 1)")
                    } else {
                        openingCheckSteps += 1
                        let interval = CommandLine.arguments.contains("--ipad-first-choice-check") ? 32 : 250
                        try await Task.sleep(for: .milliseconds(interval))
                        try await runtime.input()
                        continue
                    }
                }
                return
            case .returnedToTitle:
                let snapshot = titleMenuSounds ?? [:]
                try transferMenuSounds(prepareMenuSounds(snapshot), snapshot: snapshot, runtime: runtime)
                if CommandLine.arguments.contains("--ipad-title-return-check") {
                    print("ipad_title_return_audio_restored=\(snapshot.count)")
                }
            case .restored(let count, let inPlace):
                logVoicePlayer?.stop()
                logVoicePlayer = nil
                logVoiceCompletion = nil
                audioChanges.values.forEach { $0.cancel() }
                audioChanges.removeAll()
                stopAllSounds()
                soundLevels.removeAll()
                soundGains.removeAll()
                if inPlace {
                    print("ipad_primary_restore_audio_scheduled=\(count)")
                } else if CommandLine.arguments.contains("--ipad-save-resume-check") {
                    windowSaveCheckStep = 3
                    print("ipad_save_resume_audio_scheduled=\(count)")
                }
                if !inPlace, CommandLine.arguments.contains("--ipad-log-jump-check") {
                    print("ipad_dialogue_log_jump_audio_scheduled=\(count)")
                }
            case .logVoice(let url, let gain, let id):
                let player = try AVAudioPlayer(contentsOf: url)
                let completion = FourthSoundCompletion(playbackID: id) {
                    Task { await runtime.endedLogVoice(id: id) }
                }
                player.delegate = completion
                player.volume = min(1, max(0, gain))
                logVoicePlayer?.stop()
                guard player.play() else { throw ResourceError.rejected("ipad_log_voice_start_failed") }
                logVoicePlayer = player
                logVoiceCompletion = completion
                if CommandLine.arguments.contains("--ipad-log-voice-check") {
                    print("ipad_dialogue_log_voice_playing=\(player.isPlaying) duration=\(player.duration)")
                }
                try await runtime.startedSound(Int32(clamping: Int(player.duration * 1000)))
            case .soundPosition(let request, let id):
                guard let player = sounds[request.channel], soundCompletions[request.channel]?.playbackID == id,
                      let ticks = Int32(exactly: (player.currentTime * 1000).rounded(.down)), ticks >= 0 else {
                    throw ResourceError.rejected("ipad_sound_position_sample_unavailable")
                }
                try await runtime.observeSoundPosition(ticks, request: request)
            case .soundSeek(let request, let id):
                guard let player = sounds[request.channel], soundCompletions[request.channel]?.playbackID == id else {
                    throw ResourceError.rejected("ipad_sound_seek_player_unavailable")
                }
                player.currentTime = min(max(0, Double(request.milliseconds) / 1000), player.duration)
                try await runtime.completeSoundSeek(request)
                if CommandLine.arguments.contains("--ipad-gallery-music-check") {
                    print("ipad_gallery_track_seek=\(player.currentTime)")
                }
            case .soundSwap(let request):
                exchange(request.first, request.second, in: &sounds)
                exchange(request.first, request.second, in: &soundCompletions)
                exchange(request.first, request.second, in: &soundLevels)
                exchange(request.first, request.second, in: &soundGains)
                for kind: ScriptMachine.SoundControlKind in [.volume, .pan] {
                    exchange(AudioControl(channel: request.first, kind: kind),
                             AudioControl(channel: request.second, kind: kind), in: &audioChanges)
                }
                try await runtime.completedSoundSwap(request)
                if innSaveCheck {
                    let first = ScriptMachine.streamSaveChannelIndex(request.first) ?? -1
                    let second = ScriptMachine.streamSaveChannelIndex(request.second) ?? -1
                    print("ipad_inn_sound_swap first=\(first) first_hosted=\(sounds[request.first] != nil) second=\(second) second_hosted=\(sounds[request.second] != nil)")
                }
            case .sound(let url, let channel, let repeats, let seek, let volume, let playbackID):
                try activatePlaybackAudioSession()
                let player = try AVAudioPlayer(contentsOf: url)
                let gains = try await runtime.currentSoundCategoryGains()
                let level = Float(min(256, max(0, volume ?? 256))) / 256
                let gain = Float(gains[channel] ?? 256) / 256
                player.volume = level * gain
                if let seek {
                    guard seek.isFinite, seek >= 0, seek < player.duration else {
                        throw ResourceError.rejected("ipad_saved_sound_seek_outside_clip")
                    }
                    player.currentTime = seek
                    if CommandLine.arguments.contains("--ipad-save-resume-check") {
                        print("ipad_saved_sound_seek_applied=1")
                    }
                }
                let completion = FourthSoundCompletion(playbackID: playbackID) {
                    Task { await runtime.endedSound(id: playbackID) }
                }
                completion.repeats.configure(Int32(repeats), player: player)
                player.delegate = completion
                guard player.play() else { throw ResourceError.rejected("ipad_sound_start_failed") }
                stopSound(on: channel)
                for kind: ScriptMachine.SoundControlKind in [.volume, .pan] {
                    audioChanges.removeValue(forKey: AudioControl(channel: channel, kind: kind))?.cancel()
                }
                sounds[channel] = player
                soundCompletions[channel] = completion
                soundLevels[channel] = level
                soundGains[channel] = gain
                if galleryCheckStep >= 7, ScriptMachine.streamSaveChannelIndex(channel) == 0 {
                    galleryProbeTrack = url.lastPathComponent
                    if galleryCheckStep == 7 { galleryProbeFirstTrack = galleryProbeTrack }
                    if galleryCheckStep == 16, let before = galleryProbeLoopTrack {
                        print("ipad_gallery_single_loop_restarted_same_track=\(before == galleryProbeTrack)")
                        galleryCheckStep = 17
                        galleryProbeLoopTrack = nil
                    }
                    if galleryCheckStep == 19, let before = galleryProbeLoopTrack {
                        print("ipad_gallery_all_loop_advanced_track=\(before != galleryProbeTrack)")
                        galleryCheckStep = 20
                        galleryProbeLoopTrack = nil
                    }
                }
                if CommandLine.arguments.contains("--ipad-gallery-music-check"), galleryCheckStep == 7 {
                    print("ipad_gallery_track_playing=\(player.isPlaying) duration=\(player.duration)")
                }
                try await runtime.startedSound(Int32(clamping: Int(player.duration * 1000)))
            case .movie(let url, let isMakerLogo, let volume):
                try activatePlaybackAudioSession()
                let item = AVPlayerItem(url: url)
                let player = AVPlayer(playerItem: item)
                player.volume = Float(min(256, max(0, volume))) / 256
                video = player
                if isMakerLogo { startupStage = .makerLogo; startupSkipRequested = false }
                defer {
                    player.pause()
                    video = nil
                    startupStage = nil
                    startupSkipRequested = false
                }
                let duration = try await item.asset.load(.duration).seconds
                guard duration.isFinite, duration > 0, duration < 600 else {
                    throw ResourceError.rejected("ipad_movie_duration")
                }
                player.play()
                let end = ContinuousClock.now.advanced(by: .seconds(duration + 15))
                if isMakerLogo, CommandLine.arguments.contains("--ipad-startup-skip-check") {
                    print("ipad_startup_presented_stage=makerLogo")
                }
                while true {
                    try Task.checkCancellation()
                    guard item.status != .failed, player.status != .failed, ContinuousClock.now < end else {
                        throw ResourceError.rejected("ipad_movie_playback_failed")
                    }
                    let current = player.currentTime().seconds
                    if current.isFinite, current >= duration - 0.04 { break }
                    if isMakerLogo, CommandLine.arguments.contains("--ipad-startup-skip-check"),
                       current >= 0.7 {
                        startupSkipRequested = true
                    }
                    if isMakerLogo && startupSkipRequested {
                        print("ipad_startup_skip_stage=makerLogo")
                        break
                    }
                    try await Task.sleep(for: .milliseconds(30))
                }
                if isMakerLogo, CommandLine.arguments.contains("--ipad-startup-motion-check") {
                    print("ipad_startup_maker_logo_played_seconds=\(player.currentTime().seconds)")
                }
                try await runtime.finishedMovie(Int32((duration * 1000).rounded()), isMakerLogo: isMakerLogo)
            }
        }
    }
}
