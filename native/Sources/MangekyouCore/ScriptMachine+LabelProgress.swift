import Foundation

extension ScriptMachine {
    mutating func updateLabelProgress(_ step: inout ScriptStep) throws {
        let oldPC = pc
        let records = program.document.records
        let nextRecords = step.nextProgram.document.records
        if step.target == nil, (step.next != oldPC+1 || Data(step.nextProgram.document.source.relativePath.utf8) != Data(program.document.source.relativePath.utf8)), step.next < nextRecords.count { step.target = nextRecords[step.next].location }
        var labelProgressOutcome: String?
        var progressSource: (program: ScriptProgram, index: Int, returned: Bool)?
        if allowLabelProgressCandidate, phase == .ready {
            if step.next == oldPC + 1, step.next < records.count, step.storage.frames.count == storage.frames.count,
               step.action != "local_jump", step.action != "module_jump_candidate",
               step.nextProgram.document.source.relativePath == program.document.source.relativePath,
               step.nextProgram.document.source.sha256 == program.document.source.sha256 {
                progressSource = (program, oldPC, false)
            } else if let returned = step.labelProgressReturnedLine, step.next == returned.index + 1,
                      step.next < returned.program.document.records.count,
                      step.storage.frames.count + 1 == storage.frames.count,
                      step.nextProgram.document.source.relativePath == returned.program.document.source.relativePath,
                      step.nextProgram.document.source.sha256 == returned.program.document.source.sha256 {
                progressSource = (returned.program, returned.index, true)
            }
        }
        if let progress = progressSource {
            let trackedProgram = progress.program
            let trackedRecords = trackedProgram.document.records
            let trackedRecord = trackedRecords[progress.index]
            let following = trackedRecords[step.next]
            if ![ScriptRecordKind.bom, .include, .label].contains(trackedRecord.kind),
               (trackedRecord.kind != .empty || trackedRecord.lineCount == 1),
               following.location.sourceFile == trackedRecord.location.sourceFile,
               following.location.sourceSHA256 == trackedRecord.location.sourceSHA256,
               following.location.lineNumber > trackedRecord.location.lineNumber {
                // The reader callback is known, but local record-to-reader
                // correspondence is only a candidate. Prefix calls must
                // return before treating their caller's line as complete.
                if let anchorIndex = trackedProgram.labelProgressAnchors[progress.index],
                   let label = trackedRecords[anchorIndex].identifier, !label.isEmpty {
                    let anchorLocation = trackedRecords[anchorIndex].location
                    let relative = label.hasPrefix("!") ? nil :
                        trackedProgram.candidateLabelRelativeLine(anchor: anchorIndex, position: progress.index)
                    if label.hasPrefix("!") {
                        labelProgressOutcome = "internalLabel"
                    } else if relative == nil {
                        labelProgressOutcome = "includeOrForeignSpan"
                    } else if trackedProgram.labels[Data(asciiLower(label).utf8)] != [anchorIndex] {
                        labelProgressOutcome = "ambiguousLabel"
                    } else if let ref = step.repository?.catalog.reference(forPhysical: anchorLocation.sourceFile),
                              ref.sourceSHA256 == anchorLocation.sourceSHA256,
                              let resolved = try? step.repository?.catalog.resolve(ref.logicalPath),
                              resolved.sourceFile == ref.sourceFile, resolved.sourceSHA256 == ref.sourceSHA256,
                              let relative, let position = Int32(exactly: relative + 1),
                              position > 0 {
                        let name = asciiLower(ref.logicalPath.replacingOccurrences(of: "/", with: "\\") + "@@" + label)
                        let key = Data(name.utf8)
                        let previousValue = step.storage.lineLogValues[key]
                        if step.storage.lineLogLockTag == nil {
                            labelProgressOutcome = "lockUnknown"
                        } else if step.storage.lineLogLockTag != 0 {
                            labelProgressOutcome = "locked"
                        } else if key.count > 8192 || name.utf16.count > 4096 ||
                                    (step.storage.lineLogValues.count >= 4096 && step.storage.lineLogValues[key] == nil) {
                            labelProgressOutcome = "limit"
                        } else if (step.storage.lineLogValues[key] ?? -1) >= position {
                            labelProgressOutcome = trackedProgram.labelHistorySimpleSpans[progress.index]
                                ? "unchanged" : "includeUnchanged"
                        } else {
                            step.storage.lineLogValues[key] = position
                            recordResearchLabelWrite(key: key, previous: previousValue, value: position,
                                location: trackedRecord.location, kind: "completed_line")
                            labelProgressOutcome = trackedProgram.labelHistorySimpleSpans[progress.index]
                                ? "advanced" : "includeAdvanced"
                        }
                        if researchLabelLogLineageEnabled, let labelProgressOutcome {
                            let keySHA256 = key.sha256Hex
                            let valueAfter = step.storage.lineLogValues[key]
                            let applied = valueAfter != previousValue
                            let origin = researchLineLogValueOrigin(keySHA256: keySHA256, value: previousValue)
                            let frame = ResearchLineLogCallFrame(
                                depth: max(0, storage.frames.count - 1),
                                programSource: trackedProgram.document.source.location(0..<0, line: 1),
                                position: trackedRecord.location, nearestLabel: anchorLocation)
                            step.researchLineLogLineageEvents.append(.init(step: executedSteps + 1,
                                kind: "label_progress_candidate_evaluation", outcome: labelProgressOutcome,
                                location: trackedRecord.location, callDepth: storage.frames.count, frames: [frame],
                                normalizedKeySHA256: keySHA256, previousValue: previousValue,
                                valueAfterWrite: valueAfter, relativeLine: relative,
                                valueSourceBefore: origin.source,
                                valueSource: applied ? "label_progress_candidate" : origin.source,
                                sourceWriteStep: origin.step, sourceWriteEpoch: origin.epoch, applied: applied))
                        }
                    } else {
                        labelProgressOutcome = "unresolvedContext"
                    }
                } else {
                    labelProgressOutcome = "noLabel"
                }
                if let labelProgressOutcome {
                    labelProgressCandidateOutcomes[labelProgressOutcome, default: 0] += 1
                    if progress.returned { labelProgressReturnOutcomes[labelProgressOutcome, default: 0] += 1 }
                    if ["advanced", "includeAdvanced", "includeOrForeignSpan", "lockUnknown", "unresolvedContext"].contains(labelProgressOutcome),
                       labelProgressFirstContexts[labelProgressOutcome] == nil {
                        let anchor = trackedProgram.labelProgressAnchors[progress.index].map { trackedRecords[$0].location }
                        labelProgressFirstContexts[labelProgressOutcome] = .init(position: trackedRecord.location, anchor: anchor,
                            programSource: trackedProgram.document.source.location(0..<0, line: 1), callDepth: storage.frames.count)
                    }
                }
            }
        }
    }

    package struct LabelProgressContext: Encodable, Sendable {
        let position: ScriptLocation
        let anchor: ScriptLocation?
        let programSource: ScriptLocation
        let callDepth: Int
    }
}
