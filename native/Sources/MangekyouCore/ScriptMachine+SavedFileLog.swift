import Foundation

extension ScriptMachine {
    /// Recreate the transient FileLog registration through the same verified
    /// initializer used by the scene header. The saved log values stay intact.
    func restoreFileLogRegistration(_ restored: inout ScriptMachine, staged: SavedExecutionCandidate) throws {
        guard restored.storage.fileLogPaths.isEmpty, restored.storage.fileLogLocked == nil,
              (try? restored.storage.read("Avg_InitFlag").integer) == 1,
              let create = try? staged.program.label("@@!Avg_Create"),
              let register = try? staged.program.label("@@!Avg_Create_FileLog"),
              staged.program.document.records.indices.contains(create),
              staged.program.document.records.indices.contains(register) else { return }
        let script = staged.program.document.records[create].location
        let registration = staged.program.document.records[register].location
        guard
              ["data7.pack/avg/avgsystem.s", "data8.pack/avg/avgsystem.s"].contains(asciiLower(script.sourceFile)),
              script.sourceSHA256 == "3fdfaa71b991d23d4b67b4c6809e27d63f3f28a2da2c0bce3da3790e9e24221d",
              registration.sourceSHA256 == script.sourceSHA256,
              let savedSetting = fileLogSetting(in: restored.storage),
              !savedSetting.isEmpty, let repository = staged.repository else { return }

        // Run the complete original initializer in a separate, fresh machine.
        // No saved flags or log entries are changed by this bootstrap.
        var bootstrap = try ScriptMachine(program: staged.program, allowExperimental: true,
            maximumSteps: 100_000, maximumFrames: maximumFrames,
            repository: repository, configuration: restored.storage.configuration,
            imageLoader: imageLoader, imageMemberLookup: imageMemberLookup,
            imageExtendedValues: imageExtendedValues, imageMotionNames: imageMotionNames,
            imageLayerFlags: imageLayerFlags, imageLayerClockAdvance: imageLayerClockAdvance,
            saveTextureJPEGEncoder: saveTextureJPEGEncoder, retainFullTrace: false)
        bootstrap.storage.readOnlySystemBank = restored.storage.readOnlySystemBank
        // System configuration is live host state, as on a title reset.
        for (key, binding) in restored.storage.system where key.first == 0x23 &&
            (binding.elements.allSatisfy { $0.integer != nil } ||
             binding.elements.allSatisfy { $0.typeName == "string" }) {
            bootstrap.storage.system[key] = binding
        }
        let returnIndex = bootstrap.pc
        let callerDepth = bootstrap.storage.frames.count
        guard callerDepth < maximumFrames else { throw ResourceError.rejected("call_frame_limit") }
        bootstrap.storage.frames.append(.init(returnIndex: returnIndex, returnProgram: staged.program,
            entryLabel: "@@!Avg_Create", parameterCount: 0,
            integerParameters: Array(repeating: 0, count: 16), stringParameters: Array(repeating: "", count: 16)))
        bootstrap.transferControl(to: staged.program, at: create)
        bootstrap.phase = .ready
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        while bootstrap.phase == .ready && bootstrap.storage.frames.count > callerDepth &&
              ContinuousClock.now < deadline && !Task.isCancelled {
            bootstrap.step()
        }
        let returned = bootstrap.phase == .ready && bootstrap.storage.frames.count == callerDepth &&
            bootstrap.pc == returnIndex
        let bootstrapSetting = fileLogSetting(in: bootstrap.storage)
        let matches = bootstrapSetting.map { Data($0.utf8) == Data(savedSetting.utf8) } ?? false
        recordFileLogLifecycle("bootstrap_" + bootstrap.phase.rawValue + "_setting_" + String(matches) +
            "_" + String((bootstrap.stopReason ?? "none").prefix(160)), state: bootstrap.storage,
            location: bootstrap.playbackStatus.currentLocation)
        guard returned,
              let initializedSetting = fileLogSetting(in: bootstrap.storage),
              Data(initializedSetting.utf8) == Data(savedSetting.utf8),
              !bootstrap.storage.fileLogPaths.isEmpty, bootstrap.storage.fileLogLocked != nil else {
            throw ResourceError.rejected("saved_file_log_initialization_unverified")
        }
        restored.storage.fileLogPaths = bootstrap.storage.fileLogPaths
        restored.storage.fileLogLocked = bootstrap.storage.fileLogLocked
        recordFileLogLifecycle("saved_file_log_initialized", state: restored.storage, location: registration)
    }

    private func fileLogSetting(in state: ScriptStorage) -> String? {
        guard case .object(let handle)? = try? state.read("Imo_Setting"),
              let table = state.tables[handle] else { return nil }
        return try? table.value(for: "FileLog")
    }
}
