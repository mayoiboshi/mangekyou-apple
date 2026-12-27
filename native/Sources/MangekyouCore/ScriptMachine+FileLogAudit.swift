import Foundation

extension ScriptMachine {
    private struct FileLogAuditEvent: Encodable {
        let step: Int
        let root: ScriptLocation?
        let instruction: ScriptLocation
        let command: String?
        let action: String
        let resource: ScriptLocation?
        let logicalPathSHA256: String?
        let logKeySHA256: String?
        let previousValue: Int32?
        let candidateValue: Int32?
        let locked: Bool?
        let registeredPathCount: Int
        let imageLogOutcome: String?
        let boundSlot: Int32?
        let baseResource: ScriptLocation?
    }

    // Read-only, bounded diagnostic. The selected source ranges and key hashes
    // come from the caller. No changes are made to the instruction candidate.
    mutating func recordResearchFileLogAudit(_ step: ScriptStep) {
        guard !researchFileLogAuditSites.isEmpty || !researchFileLogAuditKeys.isEmpty,
              researchFileLogAuditCount < 256 else { return }
        func selected(_ location: ScriptLocation) -> Bool {
            researchFileLogAuditSites[location.sourceSHA256]?.contains(location.lineNumber) == true
        }
        var root: ScriptLocation? = selected(step.record.location) ? step.record.location : nil
        if root == nil {
            for frame in storage.frames.reversed() {
                guard let caller = frame.returnProgram, let next = frame.returnIndex, next > 0,
                      caller.document.records.indices.contains(next - 1) else { continue }
                let location = caller.document.records[next - 1].location
                if selected(location) { root = location; break }
            }
        }
        let command = step.record.command.map(asciiLower)
        let logWrite = step.action == "file_log_integer_write_candidate" ||
            step.action == "file_log_integer_query_candidate"
        let key: Data? = logWrite ? (try? step.callLabel()).map { Data(asciiLower($0).utf8) } :
            step.researchResourceLogicalPath.map {
                Data(asciiLower($0.replacingOccurrences(of: "/", with: "\\")).utf8)
            }
        let keyHash = key?.sha256Hex
        let matchesKey = keyHash.map { researchFileLogAuditKeys.contains($0) } ?? false
        guard root != nil || matchesKey else { return }
        let interesting = selected(step.record.location) || step.resourceLocation != nil ||
            logWrite || ["fexs", "ret", "draw"].contains(command ?? "")
        guard interesting else { return }
        var boundSlot: Int32?, base: ScriptLocation?
        if let resource = step.resourceLocation, let scope = step.storage.frames.last?.tableScope,
           scope.count == 1, let handle = scope.first, let image = step.storage.images[handle] {
            boundSlot = image.boundImages.first(where: { $0.value == resource })?.key
            base = image.resource
        }
        let event = FileLogAuditEvent(step: executedSteps + 1, root: root,
            instruction: step.record.location, command: command, action: step.action,
            resource: step.resourceLocation, logicalPathSHA256: step.researchResourceLogicalPath.map {
                Data($0.utf8).sha256Hex
            }, logKeySHA256: keyHash, previousValue: key.flatMap { storage.fileLogValues[$0] },
            candidateValue: key.flatMap { step.storage.fileLogValues[$0] }, locked: step.storage.fileLogLocked,
            registeredPathCount: step.storage.fileLogPaths.count, imageLogOutcome: step.imageFileLogOutcome?.rawValue,
            boundSlot: boundSlot, baseResource: base)
        guard let bytes = try? JSONEncoder().encode(event) else { return }
        FileHandle.standardError.write(Data("research_file_log_event=".utf8) + bytes + Data([10]))
        researchFileLogAuditCount += 1
    }
}
