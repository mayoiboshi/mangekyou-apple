import Foundation

// Only the desktop build includes this adapter. Keep the V5 CLI sources
// and its independently verified source manifest unchanged.
extension ScriptMachine {
    package func desktopStoryRestore(_ data: Data) throws -> (ScriptMachine, ExperimentalSaveAudio) {
        guard nativeCommandProfile == .title03,
              phase == .waitingForEvent, canStartFromTitle || windowLoadButton != nil,
              systemTaskRequest == nil, let directory = saveDirectory,
              let target = systemDataSaveTarget, let template = saveHeaderTemplate,
              template.count == 32 && target.headerTemplate.count == 32,
              activeLegacyV5DonorSourceName == nil else {
            throw ResourceError.rejected("third_progress_not_available")
        }
        var next = self
        let result = try next.restoreTitle03LocalResearchCheckpoint(data)
        guard next.currentStoryDialoguePosition != nil, next.phase == .waitingForEvent || next.phase == .waiting,
              next.activeDirectPlaybackSnapshots.isEmpty else {
            throw ResourceError.rejected("third_progress_unsupported_wait")
        }
        // A local slot never supplies the write destination, the system
        // directory or the current session's records of seen material.
        next.saveDirectory = directory
        next.systemDataSaveTarget = target
        next.saveHeaderTemplate = template
        next.saveSources = saveSources
        next.saveImageFilterValidator = saveImageFilterValidator
        next.allowTitleQuit = allowTitleQuit
        next.allowPrimarySave = allowPrimarySave
        next.inspectSaveRestoreBoundary = inspectSaveRestoreBoundary
        next.retainExperimentalSaveCandidate = retainExperimentalSaveCandidate
        next.savedMotionUpdateThreshold = savedMotionUpdateThreshold
        next.hasVerifiedUniformABMPCanvas = hasVerifiedUniformABMPCanvas
        next.captureTitle03LocalResearchCheckpoint = false
        let seeds = try next.researchRestoredStreamPlaybackSeeds()
        var audio = ExperimentalSaveAudio()
        audio.stagedStreams = seeds.count
        audio.scheduledStreams = seeds.count
        if !seeds.isEmpty {
            next.savedAudioStarts = seeds.map(\.channel)
            next.phaseAfterSavedAudioStarts = next.phase
            next.startNextSavedAudio()
        }
        if ProcessInfo.processInfo.environment["MANGEKYOU_THIRD_CHECK"] != nil {
            FileHandle.standardError.write(Data("third_restore_preflight=\(result) streams=\(seeds.count)\n".utf8))
        }
        return (next, audio)
    }
}
