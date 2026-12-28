import Foundation

extension ScriptMachine {
    private struct FileLogLifecycleReceipt: Encodable {
        let event: String
        let step: Int
        let location: ScriptLocation?
        let paths: [String]
        let locked: Bool?
        let values: Int
    }

    // Diagnostics only. Paths are hashed and never read from a saved payload.
    func recordFileLogLifecycle(_ event: String, state: ScriptStorage, location: ScriptLocation? = nil) {
        guard ProcessInfo.processInfo.environment["MANGEKYOU_FILE_LOG_LIFECYCLE"] == "1" else { return }
        let receipt = FileLogLifecycleReceipt(event: event, step: executedSteps, location: location,
            paths: state.fileLogPaths.map { Data($0.utf8).sha256Hex },
            locked: state.fileLogLocked, values: state.fileLogValues.count)
        guard let data = try? JSONEncoder().encode(receipt) else { return }
        FileHandle.standardError.write(Data("research_file_log_lifecycle=".utf8) + data + Data([10]))
    }
}
