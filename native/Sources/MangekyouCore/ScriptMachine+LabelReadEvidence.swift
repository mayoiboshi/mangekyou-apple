import Foundation

extension ScriptMachine {
    mutating func recordResearchLabelWrite(key: Data, previous: Int32?, value: Int32?,
                                           location: ScriptLocation?, kind: String) {
        guard let target = researchLabelWriteTarget, researchLabelWriteTraceCount < 256,
              key.sha256Hex == target else { return }
        struct Evidence: Encodable {
            let kind: String
            let step: Int
            let location: ScriptLocation?
            let previous: Int32?
            let value: Int32?
            let systemTask: String?
        }
        let evidence = Evidence(kind: kind, step: executedSteps + 1, location: location,
            previous: previous, value: value, systemTask: systemTaskEntryLabel)
        guard let data = try? JSONEncoder().encode(evidence) else { return }
        researchLabelWriteTraceCount += 1
        FileHandle.standardError.write(Data("research_label_write_evidence=".utf8) + data + Data([10]))
    }

    mutating func recordResearchLabelPublication(_ task: ScriptStorage) {
        guard let target = researchLabelWriteTarget,
              let key = Set(storage.lineLogValues.keys).union(task.lineLogValues.keys).first(where: { $0.sha256Hex == target })
        else { return }
        recordResearchLabelWrite(key: key, previous: storage.lineLogValues[key], value: task.lineLogValues[key],
                                 location: playbackStatus.currentLocation, kind: "publish_primary_and_task")
    }

    mutating func recordResearchLabelRead(record: ScriptRecord, outcome: Int32?) {
        guard researchLabelReadTraceEnabled, researchLabelReadTraceCount < 512 else { return }
        let selected = labelHistoryProbe.frames.first {
            $0.readerEligibleLabel && $0.nearestLabel?.sourceFile == program.document.source.relativePath &&
                $0.nearestLabel?.sourceSHA256 == program.document.source.sha256
        }
        struct Evidence: Encodable {
            let step: Int
            let location: ScriptLocation
            let story: ScriptLocation?
            let observedRead: Bool
            let observedCount: Int
            let labelKeySHA256: String?
            let storedLine: Int32?
            let relativeLine: Int?
            let candidateStatus: Int32?
            let outcome: Int32?
        }
        let evidence = Evidence(step: executedSteps + 1, location: record.location,
            story: researchCurrentStoryDialoguePosition, observedRead: currentStoryDialogueWasRead,
            observedCount: observedReadDialogueKeys.count, labelKeySHA256: selected?.keyWithMarkerSHA256,
            storedLine: selected?.candidateStoredLine, relativeLine: selected?.relativeLine,
            candidateStatus: selected?.candidateReadStatus, outcome: outcome)
        guard let data = try? JSONEncoder().encode(evidence) else { return }
        researchLabelReadTraceCount += 1
        FileHandle.standardError.write(Data("research_label_read_evidence=".utf8) + data + Data([10]))
    }
}
