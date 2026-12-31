import Foundation
import MangekyouCore
import MangekyouMedia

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
