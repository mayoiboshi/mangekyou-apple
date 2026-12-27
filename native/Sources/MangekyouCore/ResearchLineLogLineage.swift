import Foundation

package struct ResearchLineLogCallFrame: Encodable, Sendable {
    package let depth: Int
    package let programSource: ScriptLocation
    package let position: ScriptLocation
    package let nearestLabel: ScriptLocation?
}

/// Research-only, text-free evidence connecting candidate log writes and reads.
package struct ResearchLineLogLineageEvent: Encodable, Sendable {
    package let step: Int
    package var executionEpoch: Int
    package let kind: String
    package let outcome: String?
    package let location: ScriptLocation
    package let callDepth: Int
    package let frames: [ResearchLineLogCallFrame]
    package let normalizedKeySHA256: String?
    package let withMarkerKeySHA256: String?
    package let withoutMarkerKeySHA256: String?
    package let previousValue: Int32?
    package let valueAfterWrite: Int32?
    package let withMarkerValue: Int32?
    package let withoutMarkerValue: Int32?
    package let relativeLine: Int?
    package let candidateReadStatus: Int32?
    package var returnedValue: Int32?
    package let valueSourceBefore: String?
    package var valueSource: String?
    package var sourceWriteStep: Int?
    package var sourceWriteEpoch: Int?
    package let applied: Bool?
    package var committed: Bool
    package var failure: String?

    package init(step: Int, kind: String, outcome: String? = nil, location: ScriptLocation, callDepth: Int,
                 frames: [ResearchLineLogCallFrame], normalizedKeySHA256: String? = nil,
                 withMarkerKeySHA256: String? = nil, withoutMarkerKeySHA256: String? = nil,
                 previousValue: Int32? = nil, valueAfterWrite: Int32? = nil,
                 withMarkerValue: Int32? = nil, withoutMarkerValue: Int32? = nil,
                 relativeLine: Int? = nil, candidateReadStatus: Int32? = nil,
                 returnedValue: Int32? = nil, valueSourceBefore: String? = nil,
                 valueSource: String? = nil, sourceWriteStep: Int? = nil, sourceWriteEpoch: Int? = nil,
                 applied: Bool? = nil, committed: Bool = false, failure: String? = nil) {
        self.step = step
        self.executionEpoch = 0
        self.kind = kind
        self.outcome = outcome
        self.location = location
        self.callDepth = callDepth
        self.frames = Array(frames.prefix(Self.maximumFrames))
        self.normalizedKeySHA256 = normalizedKeySHA256
        self.withMarkerKeySHA256 = withMarkerKeySHA256
        self.withoutMarkerKeySHA256 = withoutMarkerKeySHA256
        self.previousValue = previousValue
        self.valueAfterWrite = valueAfterWrite
        self.withMarkerValue = withMarkerValue
        self.withoutMarkerValue = withoutMarkerValue
        self.relativeLine = relativeLine
        self.candidateReadStatus = candidateReadStatus
        self.returnedValue = returnedValue
        self.valueSourceBefore = valueSourceBefore
        self.valueSource = valueSource
        self.sourceWriteStep = sourceWriteStep
        self.sourceWriteEpoch = sourceWriteEpoch
        self.applied = applied
        self.committed = committed
        self.failure = failure
    }

    private static let maximumFrames = 8
}

package struct ResearchLineLogWriteOrigin: Sendable {
    package let source: String
    package let step: Int
    package let epoch: Int
    package let value: Int32
}

package struct ResearchLineLogLineageDiagnostics: Encodable, Sendable {
    package let status: EvidenceStatus = .inferred
    package let nativeSemantics: EvidenceStatus = .notTested
    package let scope = "Normalized key SHA-256, integer values and bounded frame locations only; no script text"
    package let eventLimit: Int
    package let events: [ResearchLineLogLineageEvent]
    package let eventsOmitted: Int
}

extension ScriptMachine {
    package static let researchLineLogLineageEventLimit = 4096

    package func researchLineLogFrames(from frames: [LabelHistoryProbe.Frame]) -> [ResearchLineLogCallFrame] {
        frames.prefix(8).map {
            ResearchLineLogCallFrame(depth: $0.depth, programSource: $0.programSource,
                position: $0.position, nearestLabel: $0.nearestLabel)
        }
    }

    package func researchLineLogValueOrigin(keySHA256: String?, value: Int32?) -> (source: String?, step: Int?, epoch: Int?) {
        guard let value else { return ("absent", nil, nil) }
        if let keySHA256, let origin = researchLabelLogLineageLastWrites[keySHA256], origin.value == value {
            return (origin.source, origin.step, origin.epoch)
        }
        if storage.importedLabelHistory { return ("system_data_import", nil, nil) }
        return ("unattributed_runtime_state", nil, nil)
    }

    package mutating func commitResearchLineLogEvents(_ events: [ResearchLineLogLineageEvent],
                                                        committed: Bool, failure: String? = nil) {
        guard researchLabelLogLineageEnabled else { return }
        for var event in events {
            event.executionEpoch = researchLabelLogLineageEpoch
            event.committed = committed
            if let failure { event.failure = failure }
            if committed {
                if event.kind == "clear_line_log" {
                    researchLabelLogLineageLastWrites.removeAll(keepingCapacity: true)
                } else if event.applied == true, let key = event.normalizedKeySHA256 {
                    let source = event.kind == "explicit_s_write" ? "explicit_s" : "label_progress_candidate"
                    if let value = event.valueAfterWrite {
                        researchLabelLogLineageLastWrites[key] = ResearchLineLogWriteOrigin(
                            source: source, step: event.step, epoch: event.executionEpoch, value: value)
                    }
                }
            }
            if researchLabelLogLineageEvents.count < Self.researchLineLogLineageEventLimit {
                researchLabelLogLineageEvents.append(event)
            } else {
                researchLabelLogLineageEventsOmitted += 1
            }
        }
    }
}
